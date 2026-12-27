// =============================================================================
// vtodo-recurrence — 反復 VTODO の完了(D4 モデル。E-1 スライス②-c)
// =============================================================================
//
// 【D4 モデルの要旨(docs/modeling/06-ios-behavior-verification.md §D4/§D9 の実機所見)】
// iOS は反復 VTODO を1回完了させるとき、単純に STATUS:COMPLETED をマスターへ書かない。
// 代わりに「新しい UID を持つ“完了スナップショット”を1件作り(RRULE を持たない・STATUS:
// COMPLETED 済みの単発 VTODO)、マスター自身は DTSTART/DUE を次の occurrence へ前進させて
// STATUS:NEEDS-ACTION のまま残す」という2リソースモデルを取る。このファイルはその2つの
// 変換をそれぞれ独立した純関数として提供する(オーケストレーション — 2つのリソースの書き込み —は
// application/usecases/recurring-completion.ts の責務。ここでは Component の変換のみ)。
// 次の回がもう無い(最後の回)ときは2リソースにせず、マスターをその場で完了にする
// (純正の実測。仕様は docs/modeling/19 §1)。
//
// 【なぜ2つの関数を分けるか】
// buildCompletionSnapshot と advanceMasterToNextOccurrence は「同じ入力(マスター VTODO)から
// 別々の出力を作る」独立した変換であり、互いの結果に依存しない(advance の結果を snapshot が
// 必要とすることはなく、その逆もない)。1関数に混ぜると「スナップショットを作る条件」と
// 「マスターを前進できるか」という異なる関心がテストしにくい形で結合する。
// recurring-completion.ts は先に advance を呼び、"advanced" のときだけスナップショットも作る。
// 2026-07-13 に「最終回もスナップショットを作って前進する」へ均一化したが、根拠にした記録は
// このサーバー自身がチャットから完了した項目で、純正の動きではなかった(2026-12-25 に
// iOS 27.3 の純正で実測し直した。docs/modeling/19 §1)。
//
// 【iterator/zoneOf/uid/now をすべて引数注入にする理由】
// このファイルは domain/ical 層(オニオンの最内層)に置く。RecurrenceIterator は
// recurrence/iterator-port.ts の port(実装は rrule-iterator.ts)、zoneOf は VTIMEZONE 解決の
// 結果を注入する関数(occurrence-bounds.ts の zoneResolverFor と同じ形)、uid/now は
// crypto.randomUUID()/Date という副作用のある値。この層は一切の外部技術・非決定性を
// 直接呼ばない(既存の vtodo-stamp.ts/vtodo-patch.ts と同じ「純関数・DI で受け取る」規律)。
// =============================================================================

import type { Component } from "../structure/types";
import { removeProperty, upsertProperty } from "../structure/edit";
import { applyCompletion, removeSnoozeAlarms, shiftAbsoluteAlarmTriggers } from "./vtodo-patch";
import type { NowStamp } from "./vtodo-stamp";
import { allProps, firstProp, isCalDateTime, parseDateOrDateTime, rawValue } from "./helpers";
import type { CalDate } from "../values/cal-date";
import { formatCalDate } from "../values/cal-date";
import type { CalDateTime } from "../values/cal-date-time";
import { formatCalDateTime } from "../values/cal-date-time";
import type { RecurrenceRule } from "../values/recurrence-rule";
import { formatRecurrenceRule, parseRecurrenceRule } from "../values/recurrence-rule";
import {
	exdateEpochsOf,
	instantOfDateValue,
	reconstructCalDateTime,
	ruleWithoutUntilForIterator,
	startExistsIn,
	untilEpochOf,
	wallFieldsOf,
} from "../recurrence/expansion";
import type { RecurrenceIterator, RecurrenceWallClockFields } from "../recurrence/iterator-port";

// ---------------------------------------------------------------------------
// buildCompletionSnapshot — 「今回の occurrence を完了した」単発 VTODO を組み立てる
// ---------------------------------------------------------------------------

/**
 * buildCompletionSnapshot の識別子入力。呼び出し側(recurring-completion.ts)が
 * crypto.randomUUID() 等で採番したものを渡す(この層は乱数/UUID 生成を直接呼ばない —
 * ファイル冒頭コメントの DI 方針)。
 */
export interface CompletionSnapshotIds {
	/** スナップショット VTODO 自身の新 UID。 */
	readonly uid: string;
	/**
	 * VALARM ごとに新しい ID を1つ払い出す。呼び出し側は VALARM の数だけ異なる値を返す関数を
	 * 渡す(例: `() => crypto.randomUUID()`)。UID と X-WR-ALARMUID には**同じ VALARM 内では
	 * 同じ値**を書く(iOS 実機の観測どおり。下記ループ内で1回だけ呼んで使い回す)。
	 */
	readonly nextAlarmUid: () => string;
}

/**
 * マスター VTODO の「現在の occurrence」を完了扱いにしたスナップショット Component を作る。
 *
 * 【fixture 突合せで確定した変換内容(test/domain/ical/fixtures/real-ios/ の2本)】
 * 1. RRULE/RDATE/EXDATE と X-APPLE-SORT-ORDER を除去する(スナップショットは単発 VTODO — この UC は VTODO の
 *    RDATE/EXDATE を書き込む経路を持たないため通常は無いはずだが、ロスレス往復で稀に
 *    紛れ込んだ場合に備えて明示的に除去する)。
 * 2. UID をこのスナップショット専用の新 UID に差し替える(マスターの UID とは別物になる —
 *    D4 モデルの核心。同一 UID のまま STATUS:COMPLETED にすると「反復全体が完了した」
 *    ように見えてしまう)。
 * 3. applyCompletion(vtodo-patch.ts)で STATUS:COMPLETED / COMPLETED / PERCENT-COMPLETE:100
 *    の三点セットを立てる。
 * 4. CREATED/LAST-MODIFIED/DTSTAMP を now.utcRaw に upsert する。stampCreate(vtodo-stamp.ts)を
 *    使わない理由: stampCreate は X-APPLE-SORT-ORDER も書くが、fixture(completed-instance.ics)
 *    にはこのプロパティが無い(iOS 自身が送ってこない)。fixture 忠実を優先し、この4プロパティ
 *    だけを直接 upsert する。
 * 5. DTSTART/DUE には触れない — マスターの現在値(=いま完了させる occurrence の時刻)を
 *    そのままスナップショットへ引き継ぐ(fixture の DTSTART/DUE がマスターと同一なことで確認済み)。
 * 6. VALARM を再採番する。TRIGGER/ACTION/DESCRIPTION 等 UID 以外のプロパティ・VALARM 以外の
 *    サブコンポーネントには一切触れない(ロスレス方針)。
 */
export function buildCompletionSnapshot(masterVtodo: Component, ids: CompletionSnapshotIds, now: NowStamp): Component {
	let out = masterVtodo;

	// --- 1: RRULE/RDATE/EXDATE 除去(単発化) --------------------------------------
	out = removeProperty(out, "RRULE");
	out = removeProperty(out, "RDATE");
	out = removeProperty(out, "EXDATE");
	// 純正の控えは並び順を書かない(docs/modeling/19 §1)。写すと、一覧でマスターと同じ順位の
	// 項目が2つできる。
	out = removeProperty(out, "X-APPLE-SORT-ORDER");

	// --- 2: UID 差し替え -----------------------------------------------------------
	out = upsertProperty(out, "UID", ids.uid);

	// --- 3: 完了三点セット -----------------------------------------------------------
	out = applyCompletion(out, now);

	// --- 4: CREATED/LAST-MODIFIED/DTSTAMP を完了時刻へ(X-APPLE-SORT-ORDER は書かない。上記コメント参照) ---
	out = upsertProperty(out, "CREATED", now.utcRaw);
	out = upsertProperty(out, "LAST-MODIFIED", now.utcRaw);
	out = upsertProperty(out, "DTSTAMP", now.utcRaw);

	// --- 6: VALARM の UID / X-WR-ALARMUID を再採番 ----------------------------------
	// 【なぜ「既に UID がある/X-WR-ALARMUID がある」ときだけ upsert するのか】
	// マスター VALARM に無いプロパティを新設してしまうと「サーバーが勝手に VALARM の形を
	// 変えた」ことになりロスレス方針(edit.ts の upsertProperty コメント)に反する。iOS 由来の
	// VALARM は常に両方持つ(fixture 参照)が、将来サーバー生成 VALARM 等に UID しか無い/
	// どちらも無いケースが来ても壊れないよう、存在確認してから upsert する防御的な書き方にする。
	// 後で知らせる通知は写さない。元の通知の番号を指しているので、番号を替えた控えでは宙に浮く。
	const components = removeSnoozeAlarms(out).components.map((c) => {
		if (c.name !== "VALARM") return c;
		const id = ids.nextAlarmUid(); // 1 VALARM につき1回だけ呼ぶ(UID と X-WR-ALARMUID で使い回す)。
		let alarm = c;
		if (alarm.properties.some((p) => p.name === "UID")) {
			alarm = upsertProperty(alarm, "UID", id);
		}
		if (alarm.properties.some((p) => p.name === "X-WR-ALARMUID")) {
			alarm = upsertProperty(alarm, "X-WR-ALARMUID", id);
		}
		return alarm;
	});
	out = { ...out, components };

	return out;
}

// ---------------------------------------------------------------------------
// advanceMasterToNextOccurrence — マスターの DTSTART/DUE を次の回へ前進させる
// ---------------------------------------------------------------------------

/**
 * 完了したマスターがどうなるか(仕様は docs/modeling/19 §1・§3。純正の iOS 27.3 で実測)。
 *
 * - "advanced": DTSTART/DUE を次の回へ進めた。次の回とは「今の回より後で、期日が今より後の、
 *   最初の回」。期限を過ぎた回は飛ばし、早めに完了しても1回分だけ進む。
 * - "last": 次の回が無い(UNTIL を越える・COUNT<=1・規則がもう回を生まない)。呼び出し側は
 *   マスターをその場で完了にする。日時も RRULE も変えないので、ここは Component を返さない。
 * - "unsupported": 進めると残りの回が失われる、または次の回を決められない。呼び出し側は
 *   何も書かずに断る。
 *
 * 【2026-07-13〜の旧契約を捨てた理由】旧実装は常に「次の生ステップ」へ1つだけ前進し、最終回も
 * UNTIL を越えた日へ前進させて seriesEnded フラグを返していた。根拠の実機記録は、このサーバーが
 * チャットから完了した項目を見たもので、純正の PUT ではなかった(docs/modeling/19 §1)。
 */
export type AdvanceResult =
	| { readonly kind: "advanced"; readonly vtodo: Component }
	| { readonly kind: "last" }
	| { readonly kind: "unsupported"; readonly reason: string };

export interface AdvanceOptions {
	/** zoned の TZID → IANA 名の解決(zoneResolverFor で組み立てたものを渡す)。 */
	readonly zoneOf: (tzid: string) => string;
	/**
	 * floating/DATE を解釈するゾーン。終日の「今日はもう過ぎた」はこのゾーンの日付で決まるので、
	 * 利用者のゾーンが分かるなら必ず渡す。
	 */
	readonly floatingTimeZone: string;
	/** 今(epoch ミリ秒)。 */
	readonly nowMillis: number;
}

/**
 * iterator から受け取る壁時計の上限。期限を長く過ぎた回は1つずつ読み飛ばすので、大きく取る
 * (毎日で約270年分、毎時で約11年分)。超えたら「次が無い」とは扱わず断る — 打ち切りを
 * 最後の回とみなすと、残りの回が黙って消える。
 */
const MAX_ADVANCE_SCAN = 100_000;

/**
 * 壁時計の差だけで「確実に範囲外」と言うための余裕。ゾーンのずれは1日に満たないので2日あれば足りる。
 * 読み飛ばす回のたびに Intl でゾーン変換すると Workers の CPU 時間を使い切るため、近くまで来てから
 * 厳密に比べる。
 */
const ZONE_MARGIN_MILLIS = 2 * 24 * 60 * 60 * 1000;

/**
 * マスター VTODO の DTSTART/DUE を次の回へ前進させる。
 *
 * 壁時計のまま列挙して回ごとに UTC 化する鉄則は expansion.ts と同じ。INTERVAL の並びは、
 * 現在の DTSTART を起点に列挙することで崩れない(飛ばしても2週間ごとは2週間ごとのまま)。
 *
 * @param masterVtodo 前進対象のマスター VTODO(RRULE を持つ前提)。
 * @param iterator    RRULE 反復 port(DI)。
 */
export function advanceMasterToNextOccurrence(
	masterVtodo: Component,
	iterator: RecurrenceIterator,
	opts: AdvanceOptions,
): AdvanceResult {
	const rruleRaw = rawValue(masterVtodo, "RRULE");
	if (rruleRaw === undefined) {
		// 呼び出し側は RRULE ありの VTODO でしか呼ばない契約。
		throw new Error("advanceMasterToNextOccurrence: VTODO has no RRULE");
	}
	const rrule = parseRecurrenceRule(rruleRaw);
	// 2つ目以降の RRULE の回は、先頭だけを列挙すると失われる(§3.8.5.3 は1つにせよと勧めるが、来ることはある)。
	if (allProps(masterVtodo, "RRULE").length > 1) {
		return { kind: "unsupported", reason: "it has more than one RRULE" };
	}

	// RDATE の回は RRULE の列挙に現れないので、RRULE だけで前進すると失われる(§3.8.5.2)。
	// COUNT=1 でも RDATE の回は残りうるため、最後の回の判定より先に見る。
	if (firstProp(masterVtodo, "RDATE") !== undefined) {
		return { kind: "unsupported", reason: "it has extra dates (RDATE)" };
	}
	// DTSTART が無ければ DUE を起点にする(自作クライアント Recurrence.swift と同じ)。RFC 上は
	// RRULE に DTSTART が必須(§3.8.2.4)だが、外から来たデータで完了できなくする理由は無い。
	const startProp = firstProp(masterVtodo, "DTSTART") ?? firstProp(masterVtodo, "DUE");
	if (startProp === undefined) {
		return { kind: "unsupported", reason: "it has neither DTSTART nor DUE" };
	}
	const dtstart = parseDateOrDateTime(startProp);
	const dueProp = firstProp(masterVtodo, "DUE");
	const due = dueProp !== undefined ? parseDateOrDateTime(dueProp) : dtstart;
	const isDate = !isCalDateTime(dtstart);
	// 値型が違うと DUE-DTSTART の差が決まらず、下の計算では DUE の時刻が黙って落ちる(§3.8.2.3 は
	// 同じ値型を MUST とする)。
	if (isDate === isCalDateTime(due)) {
		return { kind: "unsupported", reason: "DTSTART and DUE have different value types" };
	}
	// COUNT は「残りの回数」。今回が最後。
	if (rrule.count !== undefined && rrule.count <= 1) return { kind: "last" };
	const instantOpts = { zoneOf: opts.zoneOf, floatingTimeZone: opts.floatingTimeZone };
	const instant = (v: CalDate | CalDateTime): number => instantOfDateValue(v, instantOpts);

	// 【DUE-DTSTART の壁時計差を保つ】純正は開始を期日と同じにするが、触っていない内容は変えない
	// (docs/modeling/19 §3)。
	// 【TZID 相違の限界】DUE と DTSTART が異なる TZID を持つ病的なケースでは、この
	// 「壁時計フィールドをそのまま Date.UTC の暦カウンタとして差分を取る」計算は本来の経過時間と
	// ズレうる。iOS は同一 TZID で送るのが通例なので対応しない。
	const dueGapMillis = wallClockMillis(due) - wallClockMillis(dtstart);

	const currentEpoch = instant(dtstart);
	const untilEpoch = rrule.until !== undefined ? untilEpochOf(rrule.until, instantOpts) : undefined;
	// 除いた回は存在しない(RFC 5545 §3.8.5.1)。純正は無視して進むが、合わせない(docs/modeling/19 §3)。
	const excluded = exdateEpochsOf(allProps(masterVtodo, "EXDATE"), instantOpts);

	// COUNT は iterator に渡さない。COUNT は「残りの回数」として完了1回につき1だけ減らす扱いで、
	// 飛ばした回の分は減らさない(docs/modeling/19 §1: COUNT=3 で3日過ぎていても COUNT=2)。
	const { count: _count, ...uncounted } = rrule;
	const ruleForIterator = ruleWithoutUntilForIterator(uncounted, isDate);

	let next: { start: CalDate | CalDateTime; due: CalDate | CalDateTime; epoch: number } | undefined;
	let scanned = 0;
	// 確実に過去の回は下で読み飛ばすので、実在するかを調べない(ZONE_MARGIN_MILLIS と同じ理由)。
	// COUNT を渡していないため、ここで通しても回数は狂わない。
	const inZone = startExistsIn(dtstart, opts.zoneOf);
	const exists = (wf: RecurrenceWallClockFields): boolean =>
		Date.UTC(wf.year, wf.month - 1, wf.day, wf.hour, wf.minute, wf.second) + dueGapMillis < opts.nowMillis - ZONE_MARGIN_MILLIS || inZone(wf);
	const steps = iterator.iterate(ruleForIterator, wallFieldsOf(dtstart), isDate, exists)[Symbol.iterator]();
	while (true) {
		// 展開できない規則(§3.3.10 が禁じる BY 部の組、終日の毎時など)では iterator が例外を投げる。
		// 投げる組をここにも並べないのは、rrule-iterator.ts の一覧と食い違うため。
		// 例外を受けるのは next() だけにして、下の計算の不具合まで「対応外」に見せない。
		let step: IteratorResult<RecurrenceWallClockFields>;
		try {
			step = steps.next();
		} catch {
			return { kind: "unsupported", reason: `its RRULE cannot be expanded (${rruleRaw})` };
		}
		if (step.done === true) break;
		const wf = step.value;
		if (++scanned > MAX_ADVANCE_SCAN) {
			return { kind: "unsupported", reason: "the next occurrence is too far away to compute" };
		}
		const start = isCalDateTime(dtstart) ? reconstructCalDateTime(dtstart, wf) : { year: wf.year, month: wf.month, day: wf.day };
		const startWall = wallClockMillis(start);
		// UNTIL の打ち切りは読み飛ばしより先に見る(とうに終わった毎時の規則を上限まで回さない)。
		if (untilEpoch !== undefined && startWall > untilEpoch + ZONE_MARGIN_MILLIS) break;
		if (startWall + dueGapMillis < opts.nowMillis - ZONE_MARGIN_MILLIS) continue; // 確実に過去。

		const epoch = instant(start);
		if (untilEpoch !== undefined && epoch > untilEpoch) break; // UNTIL は inclusive(§3.3.10)。
		if (epoch <= currentEpoch || excluded.has(epoch)) continue;
		// 「期日が今より後」。終日の期日はその日の 00:00 なので、今日は含まれない。
		const nextDue = withNewWallClockFields(due, startWall + dueGapMillis);
		if (instant(nextDue) <= opts.nowMillis) continue;
		next = { start, due: nextDue, epoch };
		break;
	}
	if (next === undefined) return { kind: "last" };

	let out = masterVtodo;

	// 前進後は新しい DTSTART が起点になるので、残りの回数は1つ少ない(§3.3.10「DTSTART は常に
	// 最初の occurrence」)。UNTIL は前進しても不変。
	if (rrule.count !== undefined) {
		const newRule: RecurrenceRule = { ...rrule, count: rrule.count - 1 };
		out = upsertProperty(out, "RRULE", formatRecurrenceRule(newRule));
	}

	// 元の parameters(TZID/VALUE=DATE 等)は流用し、値だけを替える。
	if (firstProp(out, "DTSTART") !== undefined) {
		out = upsertProperty(out, "DTSTART", formatDateValue(next.start), startProp.parameters);
	}
	if (dueProp !== undefined) {
		out = upsertProperty(out, "DUE", formatDateValue(next.due), dueProp.parameters);
	}
	// iOS のカレンダーは DUE よりこの日を優先するので、残すと前の回の日に表示され続ける
	// (vtodo-patch.ts の CALENDAR_DISPLAY_DATE と同じ理由。自作クライアントも外す)。
	out = removeProperty(out, "X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR");

	// --- VALARM 絶対トリガーの前進(2026-07-13 追加。本番 D1 実機検証 V3 で判明した欠落) ---
	// 【DUE の壁時計差保持とは別物 — 混同しないこと】
	// DUE は「DTSTART との壁時計フィールドの見た目上の差」を保持する(TZ を見ない暦カウンタ差分)。
	// 対して VALARM 絶対トリガー(TRIGGER;VALUE=DATE-TIME、常に UTC — §3.8.6.3 trigabs 文法。
	// docs/rfc/rfc5545.txt で確認済み)は "絶対時刻" そのものなので、前進させるべきは
	// 「回の絶対エポックの差」。飛ばした回があれば、その分まとめて動く。
	// 本番実測(CAP-RRULE2・FREQ=DAILY・DTSTART 20260712T010000+09:00→20260713T010000+09:00)で
	// iOS が VALARM を 20260712T160000Z → 20260713T160000Z へちょうど +86400000ms 前進させて
	// いることを確認済み。夏時間を跨ぐ TZID では壁時計差と絶対時刻差がズレうるが、trigabs は
	// UTC 絶対値そのものなので "絶対時刻差" が常に正しい前進量。
	out = shiftAbsoluteAlarmTriggers(out, next.epoch - currentEpoch);

	// STATUS と LAST-MODIFIED/DTSTAMP はここでは触らない。呼び出し側(recurring-completion.ts)が
	// applyReopen と stampUpdate を当てる(vtodo-stamp.ts 冒頭コメント「生成プロパティの単一情報源」)。
	return { kind: "advanced", vtodo: out };
}

// ---------------------------------------------------------------------------
// VALARM 絶対トリガーの shift は domain/ical/semantics/vtodo-patch.ts の
// shiftAbsoluteAlarmTriggers に共有化した(2026-07-13。update-todo.ts の due 変更でも
// 同じ変換が必要になったため反復専用ファイルから patch 系プリミティブへ引き上げた —
// 詳細な判別ロジックのコメント(trigabs 判定・位置アラーム除外等)は移設先を参照)。
// ---------------------------------------------------------------------------
// 内部ヘルパー(このファイル固有のもの。壁時計⇔epoch の変換は expansion.ts から import する)
// ---------------------------------------------------------------------------

/** CalDate | CalDateTime → 生の値文字列(DTSTART/DUE 書き戻し用)。 */
function formatDateValue(v: CalDate | CalDateTime): string {
	return isCalDateTime(v) ? formatCalDateTime(v) : formatCalDate(v);
}

/**
 * 「壁時計フィールドをそのまま暦カウンタとして」ミリ秒化する(DUE-DTSTART の差分計算専用。
 * expansion.ts/occurrence-bounds.ts の instantOfDateValue とは別物 — あちらは zoneOf を使って
 * “絶対時刻” に変換するが、ここでは TZ を一切考慮せず「年月日時分秒のフィールドの見た目上の
 * 差」だけを知りたい。DUE-DTSTART が同じ TZID なら、この壁時計差は前進後もそのまま
 * 成立する[Fable 確定設計 item7]。calendarDaysBetween(expansion.ts が独自複製した
 * Date.UTC ベースの「TZ 非依存の暦カウンタ」という考え方)を時刻付きまで拡張したもの)。
 */
function wallClockMillis(v: CalDate | CalDateTime): number {
	if (isCalDateTime(v)) {
		// うるう秒(60)はカレンダーカウンタ上でも 59 にクランプする(cal-date-time.ts の
		// 「保持は60・計算時のみ59」方針をここでも踏襲)。
		return Date.UTC(v.year, v.month - 1, v.day, v.hour, v.minute, v.second === 60 ? 59 : v.second);
	}
	return Date.UTC(v.year, v.month - 1, v.day);
}

/** wallClockMillis の逆変換を「template と同じ kind/tzid」で組み立てる。 */
function withNewWallClockFields(template: CalDate | CalDateTime, ms: number): CalDate | CalDateTime {
	const d = new Date(ms);
	const base = {
		year: d.getUTCFullYear(),
		month: d.getUTCMonth() + 1,
		day: d.getUTCDate(),
		hour: d.getUTCHours(),
		minute: d.getUTCMinutes(),
		second: d.getUTCSeconds(),
	};
	if (!isCalDateTime(template)) {
		return { year: base.year, month: base.month, day: base.day };
	}
	switch (template.kind) {
		case "utc":
			return { kind: "utc", ...base };
		case "floating":
			return { kind: "floating", ...base };
		case "zoned":
			return { kind: "zoned", tzid: template.tzid, ...base };
	}
}
