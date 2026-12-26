// =============================================================================
// RRuleIterator のテスト — RRULE が示す回の並び
// =============================================================================
// 前半は RFC 5545 §3.8.5.3 の例(docs/rfc/rfc5545.txt)をそのまま写したもの。期待値は原文の
// 「==>」の行から取り、実装の出力からは作らない。後半は 2026-12-27 に自前へ替えた理由になった誤りと、
// 原文に例が無い組み合わせ。
// =============================================================================

import { describe, expect, test } from "bun:test";
import { RecurrenceSearchLimitError, RRuleIterator, type RecurrenceWallClockFields } from "../../../../src/domain/ical/recurrence";
import { parseRecurrenceRule } from "../../../../src/domain/ical/values";

const pad = (n: number): string => String(n).padStart(2, "0");

/** "19970902" か "19970902T090000" から始まる回を、最大 limit 件、同じ書き方で返す。 */
function occurrences(dtstart: string, rrule: string, limit = 50): string[] {
	const at = (from: number, to: number): number => Number(dtstart.slice(from, to) || 0);
	const isDate = dtstart.length === 8;
	const start: RecurrenceWallClockFields = {
		year: at(0, 4), month: at(4, 6), day: at(6, 8), hour: at(9, 11), minute: at(11, 13), second: at(13, 15),
	};
	const out: string[] = [];
	for (const f of new RRuleIterator().iterate(parseRecurrenceRule(rrule), start, isDate, () => true)) {
		const date = `${f.year}${pad(f.month)}${pad(f.day)}`;
		out.push(isDate ? date : `${date}T${pad(f.hour)}${pad(f.minute)}${pad(f.second)}`);
		if (out.length >= limit) break;
	}
	return out;
}

/** "199709 2,9 199710 7" → ["19970902", "19970909", "19971007"]。 */
function dates(spec: string): string[] {
	const words = spec.split(" ");
	const out: string[] = [];
	for (let i = 0; i < words.length; i += 2) for (const d of words[i + 1]!.split(",")) out.push(`${words[i]}${pad(Number(d))}`);
	return out;
}

describe("RFC 5545 §3.8.5.3 の例(日付)", () => {
	const examples: [title: string, dtstart: string, rrule: string, expected: string][] = [
		["Daily for 10 occurrences", "19970902", "FREQ=DAILY;COUNT=10", "199709 2,3,4,5,6,7,8,9,10,11"],
		["Every other day", "19970902", "FREQ=DAILY;INTERVAL=2", "199709 2,4,6,8,10,12,14,16,18,20,22,24,26,28,30 199710 2,4,6"],
		["Every 10 days, 5 occurrences", "19970902", "FREQ=DAILY;INTERVAL=10;COUNT=5", "199709 2,12,22 199710 2,12"],
		["Weekly for 10 occurrences", "19970902", "FREQ=WEEKLY;COUNT=10", "199709 2,9,16,23,30 199710 7,14,21,28 199711 4"],
		["Every other week", "19970902", "FREQ=WEEKLY;INTERVAL=2;WKST=SU", "199709 2,16,30 199710 14,28 199711 11,25 199712 9,23 199801 6,20 199802 3,17"],
		["Tuesday and Thursday for five weeks", "19970902", "FREQ=WEEKLY;COUNT=10;WKST=SU;BYDAY=TU,TH", "199709 2,4,9,11,16,18,23,25,30 199710 2"],
		["Every other week on MO, WE, FR", "19970901", "FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=MO,WE,FR",
			"199709 1,3,5,15,17,19,29 199710 1,3,13,15,17,27,29,31 199711 10,12,14,24,26,28 199712 8,10,12,22"],
		["Every other week on TU, TH, for 8", "19970902", "FREQ=WEEKLY;INTERVAL=2;COUNT=8;WKST=SU;BYDAY=TU,TH", "199709 2,4,16,18,30 199710 2,14,16"],
		["Monthly on the first Friday", "19970905", "FREQ=MONTHLY;COUNT=10;BYDAY=1FR",
			"199709 5 199710 3 199711 7 199712 5 199801 2 199802 6 199803 6 199804 3 199805 1 199806 5"],
		["Every other month on the first and last Sunday", "19970907", "FREQ=MONTHLY;INTERVAL=2;COUNT=10;BYDAY=1SU,-1SU",
			"199709 7,28 199711 2,30 199801 4,25 199803 1,29 199805 3,31"],
		["Second-to-last Monday", "19970922", "FREQ=MONTHLY;COUNT=6;BYDAY=-2MO", "199709 22 199710 20 199711 17 199712 22 199801 19 199802 16"],
		["Third-to-the-last day of the month", "19970928", "FREQ=MONTHLY;BYMONTHDAY=-3", "199709 28 199710 29 199711 28 199712 29 199801 29 199802 26"],
		["2nd and 15th", "19970902", "FREQ=MONTHLY;COUNT=10;BYMONTHDAY=2,15", "199709 2,15 199710 2,15 199711 2,15 199712 2,15 199801 2,15"],
		["First and last day of the month", "19970930", "FREQ=MONTHLY;COUNT=10;BYMONTHDAY=1,-1",
			"199709 30 199710 1,31 199711 1,30 199712 1,31 199801 1,31 199802 1"],
		["Every 18 months on the 10th thru 15th", "19970910", "FREQ=MONTHLY;INTERVAL=18;COUNT=10;BYMONTHDAY=10,11,12,13,14,15",
			"199709 10,11,12,13,14,15 199903 10,11,12,13"],
		["Every Tuesday, every other month", "19970902", "FREQ=MONTHLY;INTERVAL=2;BYDAY=TU",
			"199709 2,9,16,23,30 199711 4,11,18,25 199801 6,13,20,27 199803 3,10,17,24,31"],
		["June and July", "19970610", "FREQ=YEARLY;COUNT=10;BYMONTH=6,7",
			"199706 10 199707 10 199806 10 199807 10 199906 10 199907 10 200006 10 200007 10 200106 10 200107 10"],
		["Every other year on January, February, and March", "19970310", "FREQ=YEARLY;INTERVAL=2;COUNT=10;BYMONTH=1,2,3",
			"199703 10 199901 10 199902 10 199903 10 200101 10 200102 10 200103 10 200301 10 200302 10 200303 10"],
		["Every third year on the 1st, 100th, and 200th day", "19970101", "FREQ=YEARLY;INTERVAL=3;COUNT=10;BYYEARDAY=1,100,200",
			"199701 1 199704 10 199707 19 200001 1 200004 9 200007 18 200301 1 200304 10 200307 19 200601 1"],
		["Every 20th Monday of the year", "19970519", "FREQ=YEARLY;BYDAY=20MO", "199705 19 199805 18 199905 17"],
		["Monday of week number 20", "19970512", "FREQ=YEARLY;BYWEEKNO=20;BYDAY=MO", "199705 12 199805 11 199905 17"],
		["Every Thursday in March", "19970313", "FREQ=YEARLY;BYMONTH=3;BYDAY=TH", "199703 13,20,27 199803 5,12,19,26 199903 4,11,18,25"],
		["Every Thursday during June, July, and August", "19970605", "FREQ=YEARLY;BYDAY=TH;BYMONTH=6,7,8",
			"199706 5,12,19,26 199707 3,10,17,24,31 199708 7,14,21,28 199806 4,11,18,25"],
		// 原文は DTSTART の 9/2(火)を EXDATE で除いている。規則に合わない DTSTART も回に含まれるため。
		["Every Friday the 13th", "19970902", "FREQ=MONTHLY;BYDAY=FR;BYMONTHDAY=13",
			"199709 2 199802 13 199803 13 199811 13 199908 13 200010 13"],
		["First Saturday that follows the first Sunday", "19970913", "FREQ=MONTHLY;BYDAY=SA;BYMONTHDAY=7,8,9,10,11,12,13",
			"199709 13 199710 11 199711 8 199712 13 199801 10 199802 7 199803 7 199804 11 199805 9 199806 13"],
		["U.S. Presidential Election day", "19961105", "FREQ=YEARLY;INTERVAL=4;BYMONTH=11;BYDAY=TU;BYMONTHDAY=2,3,4,5,6,7,8",
			"199611 5 200011 7 200411 2"],
		["Third instance of TU, WE, TH", "19970904", "FREQ=MONTHLY;COUNT=3;BYDAY=TU,WE,TH;BYSETPOS=3", "199709 4 199710 7 199711 6"],
		["Second-to-last weekday of the month", "19970929", "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-2",
			"199709 29 199710 30 199711 27 199712 30 199801 29 199802 26 199803 30"],
		["WKST=MO", "19970805", "FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=MO", "199708 5,10,19,24"],
		["WKST=SU", "19970805", "FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=SU", "199708 5,17,19,31"],
		["Invalid date (February 30) is ignored", "20070115", "FREQ=MONTHLY;BYMONTHDAY=15,30;COUNT=5", "200701 15,30 200702 15 200703 15,30"],
	];
	test.each(examples)("%s", (_title, dtstart, rrule, expected) => {
		const want = dates(expected);
		expect(occurrences(dtstart, rrule, rrule.includes("COUNT") ? 50 : want.length)).toEqual(want);
	});

	test("Every day in January は YEARLY でも DAILY でも同じ", () => {
		const yearly = occurrences("19980101", "FREQ=YEARLY;BYMONTH=1;BYDAY=SU,MO,TU,WE,TH,FR,SA", 93);
		expect(yearly).toEqual(occurrences("19980101", "FREQ=DAILY;BYMONTH=1", 93));
		expect([yearly[30], yearly[31], yearly[92]]).toEqual(["19980131", "19990101", "20000131"]);
	});
});

describe("RFC 5545 の例(時刻)", () => {
	const times = (rrule: string, limit = 50): string[] => occurrences("19970902T090000", rrule, limit).map((s) => s.slice(6, 13));

	test("Every 3 hours / Every 15 minutes / Every hour and a half", () => {
		expect(times("FREQ=HOURLY;INTERVAL=3", 3)).toEqual(["02T0900", "02T1200", "02T1500"]);
		expect(times("FREQ=MINUTELY;INTERVAL=15;COUNT=6")).toEqual(["02T0900", "02T0915", "02T0930", "02T0945", "02T1000", "02T1015"]);
		expect(times("FREQ=MINUTELY;INTERVAL=90;COUNT=4")).toEqual(["02T0900", "02T1030", "02T1200", "02T1330"]);
	});

	test("Every 20 minutes from 9:00 AM to 4:40 PM は DAILY でも MINUTELY でも同じ", () => {
		const daily = times("FREQ=DAILY;BYHOUR=9,10,11,12,13,14,15,16;BYMINUTE=0,20,40", 48);
		expect(times("FREQ=MINUTELY;INTERVAL=20;BYHOUR=9,10,11,12,13,14,15,16", 48)).toEqual(daily);
		expect([daily[1], daily[23], daily[24]]).toEqual(["02T0920", "02T1640", "03T0900"]);
	});

	test("§3.3.10 の、複数の BYxxx を順に適用する例", () => {
		expect(occurrences("19970105T083000", "FREQ=YEARLY;INTERVAL=2;BYMONTH=1;BYDAY=SU;BYHOUR=8,9;BYMINUTE=30", 10)).toEqual([
			"19970105T083000", "19970105T093000", "19970112T083000", "19970112T093000", "19970119T083000",
			"19970119T093000", "19970126T083000", "19970126T093000", "19990103T083000", "19990103T093000",
		]);
	});
});

describe("存在しない日は飛ばし、別の日へずらさない", () => {
	test.each([
		["20240229", "FREQ=YEARLY", "202402 29 202802 29 203202 29"],
		["20240229", "FREQ=YEARLY;INTERVAL=3", "202402 29 203602 29 204802 29"],
		["20240229", "FREQ=YEARLY;BYMONTH=2", "202402 29 202802 29 203202 29"],
		["20240229", "FREQ=YEARLY;BYMONTH=2,3", "202402 29 202403 29 202503 29 202603 29"],
		["20240531", "FREQ=YEARLY;BYMONTH=4,5", "202405 31 202505 31 202605 31"],
		["20240131", "FREQ=MONTHLY", "202401 31 202403 31 202405 31 202407 31 202408 31"],
		// 2100 年は 4 で割り切れるが平年。
		["20960229", "FREQ=YEARLY", "209602 29 210402 29"],
	])("%s %s", (dtstart, rrule, expected) => {
		const want = dates(expected);
		expect(occurrences(dtstart, rrule, want.length)).toEqual(want);
	});
});

describe("DTSTART", () => {
	test("規則に合わなくても最初の回で、COUNT に数える", () => {
		expect(occurrences("20240107", "FREQ=WEEKLY;BYDAY=MO;COUNT=3")).toEqual(["20240107", "20240108", "20240115"]);
		expect(occurrences("20240107", "FREQ=WEEKLY;BYDAY=MO;COUNT=1")).toEqual(["20240107"]);
	});

	test("DTSTART より前の回は出さないが、BYSETPOS の番号には数える", () => {
		// 2024年1月の平日の5番目は 1/5。1/10 から始まるので次は2月。
		expect(occurrences("20240110", "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=5", 3)).toEqual(["20240110", "20240207", "20240307"]);
	});
});

describe("BYSETPOS は1周期の全体に対する番号", () => {
	test("毎年は月ごとではなく、1年で数える", () => {
		expect(occurrences("20240101", "FREQ=YEARLY;BYMONTH=1,12;BYDAY=SU,MO,TU,WE,TH,FR,SA;BYSETPOS=1", 3)).toEqual(["20240101", "20250101", "20260101"]);
	});

	test("時刻も含めて数える", () => {
		expect(occurrences("20240101T170000", "FREQ=DAILY;BYHOUR=9,12,17;BYSETPOS=-1", 3)).toEqual(["20240101T170000", "20240102T170000", "20240103T170000"]);
		expect(occurrences("20240101T091500", "FREQ=HOURLY;BYMINUTE=0,15,30;BYSETPOS=2", 3)).toEqual(["20240101T091500", "20240101T101500", "20240101T111500"]);
	});
});

describe("BYWEEKNO", () => {
	test("BYDAY が無ければ DTSTART の曜日", () => {
		expect(occurrences("20240513", "FREQ=YEARLY;BYWEEKNO=20", 3)).toEqual(["20240513", "20250512", "20260511"]);
	});

	test("第1週の前年側と最終週の翌年側も、1回ずつ出る", () => {
		// 2024-12-30(月)は 2025 年の第1週、2027-01-03(日)は 2026 年の第53週。
		expect(occurrences("20241230", "FREQ=YEARLY;BYWEEKNO=1;BYDAY=MO", 3)).toEqual(["20241230", "20251229", "20270104"]);
		expect(occurrences("20261228", "FREQ=YEARLY;BYWEEKNO=-1;BYDAY=MO,SU", 4)).toEqual(["20261228", "20270103", "20271227", "20280102"]);
	});
});

describe("来る日のない規則は、終わりがある", () => {
	test.each([
		["20260101", "FREQ=DAILY;BYMONTH=2;BYMONTHDAY=30"],
		["20260101", "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30"],
		["20260101", "FREQ=MONTHLY;BYMONTH=2;BYMONTHDAY=30"],
		// BYSETPOS の番号が、1周期の候補の数を必ず超える。
		["20260101", "FREQ=WEEKLY;BYDAY=TH;BYSETPOS=5"],
		// 2月の30日を DTSTART から補う形。
		["20260130", "FREQ=YEARLY;BYMONTH=2"],
	])("%s %s", (dtstart, rrule) => {
		expect(occurrences(dtstart, rrule)).toEqual([dtstart]);
	});

	test.each(["FREQ=SECONDLY;BYMONTH=2;BYMONTHDAY=30", "FREQ=HOURLY;INTERVAL=24;BYHOUR=10", "FREQ=HOURLY;BYSETPOS=2"])(
		"時・分・秒の規則(%s)は、無いと言い切れないので「探しきれなかった」と知らせる", (rrule) => {
			expect(() => occurrences("20260101T090000", rrule)).toThrow(RecurrenceSearchLimitError);
		},
	);

	test("めったに来ない規則は、打ち切らずに見つける", () => {
		// 400 年に1度の周期を、DTSTART がその回を過ぎた直後から探す(2000-02-29 の次の同じ年は 2400 年)。
		expect(occurrences("20000301", "FREQ=YEARLY;INTERVAL=100;BYMONTH=2;BYMONTHDAY=29", 2)).toEqual(["20000301", "24000229"]);
		// 2/29 の月曜は 28 年か 40 年に1度。
		expect(occurrences("20240229", "FREQ=DAILY;BYMONTH=2;BYMONTHDAY=29;BYDAY=MO", 3)).toEqual(["20240229", "20440229", "20720229"]);
		// 毎秒でも、合わない月日は飛ばして探す。
		expect(occurrences("20240301T000000", "FREQ=SECONDLY;BYMONTH=2;BYMONTHDAY=29", 2)).toEqual(["20240301T000000", "20280229T000000"]);
	});

	test("4桁で書けない年の回は返さない", () => {
		expect(occurrences("99980101", "FREQ=YEARLY")).toEqual(["99980101", "99990101"]);
		// 9999 年の最後の週は 10000 年の1月にかかる。
		expect(occurrences("99990104", "FREQ=YEARLY;BYWEEKNO=2,-1;BYDAY=MO,SU")).toEqual(["99990104", "99990111", "99990117", "99991227"]);
		expect(occurrences("99991220", "FREQ=WEEKLY;BYDAY=MO,SU")).toEqual(["99991220", "99991226", "99991227"]);
	});

	test("必ず存在しない時刻だけを指す規則は、調べる回数に上限がある", () => {
		const start: RecurrenceWallClockFields = { year: 2026, month: 3, day: 8, hour: 2, minute: 30, second: 0 };
		const all60 = Array.from({ length: 60 }, (_, i) => i).join(",");
		for (const [rrule, provenEnd] of [["FREQ=YEARLY;BYMONTH=3;BYDAY=2SU", true], [`FREQ=YEARLY;BYMONTH=3;BYDAY=2SU;BYHOUR=2;BYMINUTE=${all60};BYSECOND=${all60}`, false], ["FREQ=SECONDLY", false]] as const) {
			let asked = 0;
			const run = () => [...new RRuleIterator().iterate(parseRecurrenceRule(rrule), start, false, () => { asked++; return false; })];
			if (provenEnd) expect(run()).toHaveLength(1);
			else expect(run).toThrow(RecurrenceSearchLimitError);
			expect(asked).toBeLessThanOrEqual(10_000);
		}
	});
});

describe("§3.3.10 が禁じる組み合わせは例外", () => {
	test.each([
		["20260101", "FREQ=DAILY;BYWEEKNO=2"],
		["20260101", "FREQ=MONTHLY;BYYEARDAY=100"],
		["20260101", "FREQ=WEEKLY;BYMONTHDAY=1"],
		["20260101", "FREQ=HOURLY"],
	])("%s %s", (dtstart, rrule) => {
		expect(() => occurrences(dtstart, rrule)).toThrow("cannot be used with");
	});
});
