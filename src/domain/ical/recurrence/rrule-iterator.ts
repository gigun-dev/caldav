// =============================================================================
// RRuleIterator — RFC 5545 §3.3.10 の手順どおりに RRULE の回を列挙する
// =============================================================================
//
// 【2026-12-27 ical.js をやめて自前にした理由(docs/modeling/08 §6)】
// ical.js 2.2.1 は、存在しない日を翌月へずらす(2/29 からの毎年が平年の 3/1 に出る、4・5月の
// 31 日が 5/1 に出る)、毎年の BYSETPOS を月ごとに数える、来る日のない規則で next() から戻らない。
// 一部は本家の main で直っているが未公開で、日を書かない「毎年2月」「毎年4・5月」は main にも残る。
// ボツ案: 誤った回だけをアダプタで捨てる。COUNT を ical.js が数え終えた後なので回数が足りなくなり、
// 戻ってこない next() も止められない。
//
// 【計算の形】
// 周期(年・月・週・日)に入る「実在する日」だけを並べ、BYxxx の条件で絞る。日付の足し算で
// 候補を作らないので、2/30 のような日がそもそも現れない。RFC の表の Expand と Limit の違いも、
// 日については「周期の全日から絞る」にまとめて区別が要らなくなる(下の withImpliedDays が前提)。
// 時刻は「周期の起点 × 時刻のずれ」の組で持ち、BYSETPOS は並べずに番号から引く。
// =============================================================================

import { WEEKDAYS, type RecurrenceRule, type Weekday } from "../values/recurrence-rule";
import { type RecurrenceIterator, RecurrenceSearchLimitError, type RecurrenceWallClockFields } from "./iterator-port";

const DAY = 86_400;

/** 日付の値は4桁の年までしか書けない(§3.3.4)。END は書けない最初の日の秒。 */
const MAX_YEAR = 9999;
const END = dayNumber(MAX_YEAR + 1, 1, 1) * DAY;

/**
 * 1件も見つからないまま調べる周期の数。グレゴリオ暦は400年(146,097 日 = ちょうど 20,871 週)で
 * 曜日まで含めて元に戻るので、日以上の周期ではこれだけ調べて無ければ永遠に無い。INTERVAL が
 * あっても、400年の中で占める位置はこの数以下しかない。
 * 時・分・秒は「合わない日・時・分」をまとめて飛ばした後の回数で、証明ではなく打ち切り。
 * 時刻が1日ずつ・1秒ずつずれる INTERVAL(最大 86,400 通り)は一巡できるが、そこへ曜日や日付の条件が
 * 重なると、何百年も先に1度だけ来る回には届かない。無いとは言えないので、終わりではなく例外にする。
 */
const GIVE_UP_AFTER = { YEARLY: 400, MONTHLY: 4_800, WEEKLY: 20_871, DAILY: 146_097, HOURLY: 146_097, MINUTELY: 146_097, SECONDLY: 146_097 };

/**
 * 続けて捨ててよい「夏時間で存在しない時刻」の数。毎年3月の第2日曜の 2:30(ニューヨーク)のように、
 * 必ず消える時刻だけを指す規則がある。exists は1回ごとに Intl を呼んで重く、BYMINUTE・BYSECOND を
 * 並べた規則では1年に 3,600 回になるので、周期の数(GIVE_UP_AFTER)だけでは止めきれない。
 * 毎秒の規則が1時間の切り替わりを越えられる(3,600 より大きい)値にしてある。サモアが丸1日飛ばした
 * 2011-12-30 を毎秒の規則が越えるには足りないので、達したら終わりではなく例外にする。
 */
const MAX_GAPS = 10_000;

/** 1周期ぶんの候補。回は bases × offsets(どちらも昇順・重複なし、秒)で、展開せずに持つ。 */
interface Period {
	readonly bases: readonly number[];
	readonly offsets: readonly number[];
}

export class RRuleIterator implements RecurrenceIterator {
	*iterate(
		rule: RecurrenceRule,
		dtstart: RecurrenceWallClockFields,
		isDate: boolean,
		exists: (fields: RecurrenceWallClockFields) => boolean,
	): Iterable<RecurrenceWallClockFields> {
		rejectForbidden(rule, isDate);

		// DTSTART は規則に合わなくても最初の回で、COUNT にも数える(§3.3.10 COUNT、§3.8.5.3)。
		// 規則に合わない DTSTART の結果は「未定義」ともあるが、純正の画面とアプリは最初の回として出す。
		// 明示された日時なので、夏時間で存在しない時刻でも除かない(§3.3.5 の読み方に従う)。
		yield dtstart;
		let count = 1;
		if (rule.count === count) return;

		const start = secondsOf(dtstart);
		// 何も返せなかった周期を数える。候補の有無ではなく返したかで見るので、BYSETPOS で全部落ちた周期も、
		// 夏時間で全部消えた周期も入る。最初の周期は DTSTART より前の回しか無いことがあり、「400年に1度」が
		// ちょうど1つ足りずに切れるので数えない。
		let idle = -1;
		let gaps = 0;
		for (const period of periods(rule, dtstart, isDate)) {
			let found = false;
			for (const at of instances(period, rule.bySetPos, start)) {
				if (at >= END) return;
				const fields = fieldsOf(at);
				// 「invalid date や nonexistent local time の回は無視し、数えない」(§3.3.10)。
				if (!exists(fields)) {
					if (++gaps >= MAX_GAPS) throw new RecurrenceSearchLimitError();
					continue;
				}
				found = true;
				gaps = 0;
				yield fields;
				if (++count === rule.count) return;
			}
			idle = found ? 0 : idle + 1;
			if (idle >= GIVE_UP_AFTER[rule.freq]) {
				if (isSubDaily(rule)) throw new RecurrenceSearchLimitError();
				return;
			}
		}
	}
}

function isSubDaily({ freq }: RecurrenceRule): boolean {
	return freq === "HOURLY" || freq === "MINUTELY" || freq === "SECONDLY";
}

/** §3.3.10 の表の N/A と、終日には置けない頻度。意味が決まらないので推測せず断る。 */
function rejectForbidden(rule: RecurrenceRule, isDate: boolean): void {
	const { freq } = rule;
	const forbidden =
		(rule.byWeekNo !== undefined && freq !== "YEARLY" && "BYWEEKNO") ||
		(rule.byYearDay !== undefined && (freq === "DAILY" || freq === "WEEKLY" || freq === "MONTHLY") && "BYYEARDAY") ||
		(rule.byMonthDay !== undefined && freq === "WEEKLY" && "BYMONTHDAY") ||
		(isDate && isSubDaily(rule) && "a DATE value");
	if (forbidden) throw new Error(`RRULE: ${forbidden} cannot be used with FREQ=${freq}`);
}

/** 1周期の回のうち after より後を昇順に返す。BYSETPOS は1周期の全部の回に対する番号(after 以前の回も数える)。 */
function* instances({ bases, offsets }: Period, setPos: readonly number[] | undefined, after: number): Iterable<number> {
	if (setPos === undefined) {
		for (const base of bases) {
			// 年の途中から始まる「毎秒ぶんの時刻を持つ毎年」で、過ぎた日の時刻を1つずつ捨てない。
			if (base + offsets.at(-1)! <= after) continue;
			for (const offset of offsets) if (base + offset > after) yield base + offset;
		}
		return;
	}
	const size = bases.length * offsets.length;
	const indexes = setPos.map((p) => (p > 0 ? p - 1 : size + p)).filter((i) => i >= 0 && i < size);
	for (const i of sorted(indexes)) {
		const at = bases[Math.floor(i / offsets.length)]! + offsets[i % offsets.length]!;
		if (at > after) yield at;
	}
}

/** 調べた周期を順に返す。合う日時が無かった周期も、打ち切りを数えられるよう空のまま返す。 */
function periods(rule: RecurrenceRule, start: RecurrenceWallClockFields, isDate: boolean): Iterable<Period> {
	switch (rule.freq) {
		case "HOURLY":
			return clockPeriods(rule, start, 3_600);
		case "MINUTELY":
			return clockPeriods(rule, start, 60);
		case "SECONDLY":
			return clockPeriods(rule, start, 1);
		default:
			return dayPeriods(withImpliedDays(rule, start), start, isDate);
	}
}

// ---------------------------------------------------------------------------
// 日以上の周期(YEARLY / MONTHLY / WEEKLY / DAILY)
// ---------------------------------------------------------------------------

/**
 * 規則に書かれていない日の情報を DTSTART から補う(§3.3.10「derived from DTSTART」)。補った後は
 * 「周期の全日のうち条件に合う日」が答えになる。毎年2月(2/29 始まり)は BYMONTHDAY=29 になり、
 * 平年には合う日が無い。
 */
function withImpliedDays(rule: RecurrenceRule, start: RecurrenceWallClockFields): RecurrenceRule {
	const { freq } = rule;
	if (freq === "DAILY" || rule.byDay !== undefined || rule.byMonthDay !== undefined || rule.byYearDay !== undefined) return rule;
	if (freq === "WEEKLY" || rule.byWeekNo !== undefined) {
		return { ...rule, byDay: [{ weekday: WEEKDAYS[weekdayOf(dayNumber(start.year, start.month, start.day))]! }] };
	}
	const byMonthDay = [start.day];
	return freq === "MONTHLY" ? { ...rule, byMonthDay } : { ...rule, byMonthDay, byMonth: rule.byMonth ?? [start.month] };
}

function* dayPeriods(rule: RecurrenceRule, start: RecurrenceWallClockFields, isDate: boolean): Iterable<Period> {
	const matches = dayMatcher(rule);
	const offsets = isDate ? [0] : timesOfDay(rule, start);
	for (const [from, to] of dayRanges(rule, start)) {
		const bases: number[] = [];
		for (let day = from; day < to; ) {
			const date = dateOf(day);
			// 合わない月は月ごと飛ばす。毎年の誕生日で、1年につき 366 日を調べないため。
			if (rule.byMonth !== undefined && !rule.byMonth.includes(date.month)) {
				day += daysInMonth(date.year, date.month) - date.day + 1;
				continue;
			}
			if (matches(day, date)) bases.push(day * DAY);
			day++;
		}
		yield { bases, offsets };
	}
}

/** INTERVAL ごとの周期を、日の番号の半開区間 [from, to) で返す。 */
function* dayRanges(rule: RecurrenceRule, start: RecurrenceWallClockFields): Iterable<readonly [number, number]> {
	const interval = rule.interval ?? 1;
	const startDay = dayNumber(start.year, start.month, start.day);
	const wkst = weekStartOf(rule);
	switch (rule.freq) {
		case "YEARLY":
			if (rule.byWeekNo !== undefined) {
				// 週番号の年は暦の年とずれる(2024-12-30 は 2025 年の第1週)。暦の年で区切ると、第1週の
				// 12月側か最終週の1月側が、どちらかの年で抜ける。
				for (let year = weekYearOf(startDay, wkst); year <= MAX_YEAR; year += interval) {
					yield [firstWeekStart(year, wkst), firstWeekStart(year + 1, wkst)];
				}
				return;
			}
			for (let year = start.year; year <= MAX_YEAR; year += interval) yield [dayNumber(year, 1, 1), dayNumber(year + 1, 1, 1)];
			return;
		case "MONTHLY":
			for (let m = start.year * 12 + start.month - 1; ; m += interval) {
				const year = Math.floor(m / 12);
				if (year > MAX_YEAR) return;
				const from = dayNumber(year, (m % 12) + 1, 1);
				yield [from, from + daysInMonth(year, (m % 12) + 1)];
			}
		case "WEEKLY":
			for (let from = weekStart(startDay, wkst); from * DAY < END; from += 7 * interval) yield [from, from + 7];
			return;
		default:
			for (let from = startDay; from * DAY < END; from += interval) yield [from, from + 1];
	}
}

function timesOfDay(rule: RecurrenceRule, start: RecurrenceWallClockFields): number[] {
	const inHour = timesOfHour(rule, start);
	return (rule.byHour === undefined ? [start.hour] : sorted(rule.byHour)).flatMap((h) => inHour.map((t) => h * 3_600 + t));
}

function timesOfHour(rule: RecurrenceRule, start: RecurrenceWallClockFields): number[] {
	const seconds = secondsOfMinute(rule, start);
	return (rule.byMinute === undefined ? [start.minute] : sorted(rule.byMinute)).flatMap((m) => seconds.map((s) => m * 60 + s));
}

/** うるう秒の 60 は 59 と読む(wallFieldsOf・instant.ts と同じ。DTSTART の秒は wallFieldsOf が直して渡す)。 */
function secondsOfMinute(rule: RecurrenceRule, start: RecurrenceWallClockFields): number[] {
	return rule.bySecond === undefined ? [start.second] : sorted(rule.bySecond.map((s) => Math.min(s, 59)));
}

// ---------------------------------------------------------------------------
// 時・分・秒の周期(HOURLY / MINUTELY / SECONDLY)
// ---------------------------------------------------------------------------

/**
 * 壁時計のまま unit 秒 × INTERVAL ずつ進む。合わない日・時・分は、その終わりまで一度に飛ばす
 * (「毎秒、2月だけ」を1秒ずつ調べると終わらない)。
 */
function* clockPeriods(rule: RecurrenceRule, start: RecurrenceWallClockFields, unit: 3_600 | 60 | 1): Iterable<Period> {
	const matches = dayMatcher(rule);
	const offsets = unit === 3_600 ? timesOfHour(rule, start) : unit === 60 ? secondsOfMinute(rule, start) : [0];
	const step = unit * (rule.interval ?? 1);
	const seconds = rule.bySecond && secondsOfMinute(rule, start);
	let checkedDay: number | undefined;
	let dayOk = false;

	for (let at = Math.floor(secondsOf(start) / unit) * unit; at < END; ) {
		const day = Math.floor(at / DAY);
		if (day !== checkedDay) {
			checkedDay = day;
			dayOk = matches(day, dateOf(day));
		}
		const time = at - day * DAY;
		// 合わない最も大きい区切り。0 なら合っている。
		const skip = !dayOk
			? DAY
			: rule.byHour !== undefined && !rule.byHour.includes(Math.floor(time / 3_600))
				? 3_600
				: unit < 3_600 && rule.byMinute !== undefined && !rule.byMinute.includes(Math.floor(time / 60) % 60)
					? 60
					: unit === 1 && seconds !== undefined && !seconds.includes(time % 60)
						? 1
						: 0;
		if (skip === 0) {
			yield { bases: [at], offsets };
			at += step;
		} else {
			yield { bases: [], offsets };
			const next = (Math.floor(at / skip) + 1) * skip;
			at += Math.ceil((next - at) / step) * step;
		}
	}
}

// ---------------------------------------------------------------------------
// 日の条件(BYMONTH / BYWEEKNO / BYYEARDAY / BYMONTHDAY / BYDAY)
// ---------------------------------------------------------------------------

interface CalendarDate {
	readonly year: number;
	readonly month: number;
	readonly day: number;
}

function dayMatcher(rule: RecurrenceRule): (day: number, date: CalendarDate) => boolean {
	const { byMonth, byWeekNo, byYearDay, byMonthDay, byDay } = rule;
	const wkst = weekStartOf(rule);
	// 序数の範囲。MONTHLY と「BYMONTH のある YEARLY」は月の中、それ以外の YEARLY は年の中(§3.3.10)。
	const ordinalInMonth = rule.freq === "MONTHLY" || byMonth !== undefined;
	return (day, { year, month, day: monthDay }) => {
		if (byMonth !== undefined && !byMonth.includes(month)) return false;
		if (byWeekNo !== undefined) {
			const weekYear = weekYearOf(day, wkst);
			const first = firstWeekStart(weekYear, wkst);
			const weeks = (firstWeekStart(weekYear + 1, wkst) - first) / 7;
			if (!includesNth(byWeekNo, Math.floor((day - first) / 7) + 1, weeks)) return false;
		}
		const yearDay = day - dayNumber(year, 1, 1) + 1;
		const yearLength = isLeap(year) ? 366 : 365;
		if (byYearDay !== undefined && !includesNth(byYearDay, yearDay, yearLength)) return false;
		const monthLength = daysInMonth(year, month);
		if (byMonthDay !== undefined && !includesNth(byMonthDay, monthDay, monthLength)) return false;
		if (byDay === undefined) return true;
		const weekday = WEEKDAYS[weekdayOf(day)];
		const [nth, length] = ordinalInMonth ? [monthDay, monthLength] : [yearDay, yearLength];
		return byDay.some(
			(d) =>
				d.weekday === weekday &&
				(d.ordinal === undefined || d.ordinal === Math.ceil(nth / 7) || d.ordinal === -Math.ceil((length - nth + 1) / 7)),
		);
	};
}

/** 1 始まりの番号 nth が、正(前から)か負(後ろから)の指定に含まれるか。 */
function includesNth(wanted: readonly number[], nth: number, length: number): boolean {
	return wanted.includes(nth) || wanted.includes(nth - length - 1);
}

// ---------------------------------------------------------------------------
// 暦の計算。日は 1970-01-01 を 0 とする通し番号、日時はその秒。
// Date を使わないのは、Date.UTC が 0〜99 年を 1900 年代と読み、1日ごとに作ると遅いため。
// ---------------------------------------------------------------------------

/** 3月始まりの年で数え、閏日を年の最後に置く(Howard Hinnant の days_from_civil)。 */
function dayNumber(year: number, month: number, day: number): number {
	const y = month <= 2 ? year - 1 : year;
	const era = Math.floor(y / 400);
	const yearOfEra = y - era * 400;
	const dayOfYear = Math.floor((153 * ((month + 9) % 12) + 2) / 5) + day - 1;
	return era * 146_097 + yearOfEra * 365 + Math.floor(yearOfEra / 4) - Math.floor(yearOfEra / 100) + dayOfYear - 719_468;
}

/** dayNumber の逆(同じく civil_from_days)。 */
function dateOf(dayNumber: number): CalendarDate {
	const z = dayNumber + 719_468;
	const era = Math.floor(z / 146_097);
	const doe = z - era * 146_097;
	const yearOfEra = Math.floor((doe - Math.floor(doe / 1_460) + Math.floor(doe / 36_524) - Math.floor(doe / 146_096)) / 365);
	const dayOfYear = doe - (365 * yearOfEra + Math.floor(yearOfEra / 4) - Math.floor(yearOfEra / 100));
	const mp = Math.floor((5 * dayOfYear + 2) / 153);
	const month = mp < 10 ? mp + 3 : mp - 9;
	return {
		year: era * 400 + yearOfEra + (month <= 2 ? 1 : 0),
		month,
		day: dayOfYear - Math.floor((153 * mp + 2) / 5) + 1,
	};
}

function isLeap(year: number): boolean {
	return year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
}

function daysInMonth(year: number, month: number): number {
	return month === 2 ? (isLeap(year) ? 29 : 28) : month === 4 || month === 6 || month === 9 || month === 11 ? 30 : 31;
}

/** WEEKDAYS の添字(SU=0)。1970-01-01 は木曜。 */
function weekdayOf(day: number): number {
	return (((day + 4) % 7) + 7) % 7;
}

function weekStartOf(rule: RecurrenceRule): number {
	const wkst: Weekday = rule.weekStart ?? "MO";
	return WEEKDAYS.indexOf(wkst);
}

function weekStart(day: number, wkst: number): number {
	return day - ((weekdayOf(day) - wkst + 7) % 7);
}

/** その年の第1週の初日。第1週は「その年の日を4日以上含む最初の週」= 1月4日を含む週(§3.3.10 BYWEEKNO)。 */
function firstWeekStart(year: number, wkst: number): number {
	return weekStart(dayNumber(year, 1, 4), wkst);
}

function weekYearOf(day: number, wkst: number): number {
	// 週の4日目が入る年が、その週の年。
	return dateOf(weekStart(day, wkst) + 3).year;
}

function secondsOf(f: RecurrenceWallClockFields): number {
	return dayNumber(f.year, f.month, f.day) * DAY + f.hour * 3_600 + f.minute * 60 + f.second;
}

function fieldsOf(seconds: number): RecurrenceWallClockFields {
	const day = Math.floor(seconds / DAY);
	const time = seconds - day * DAY;
	return { ...dateOf(day), hour: Math.floor(time / 3_600), minute: Math.floor(time / 60) % 60, second: time % 60 };
}

function sorted(values: Iterable<number>): number[] {
	return [...new Set(values)].sort((a, b) => a - b);
}
