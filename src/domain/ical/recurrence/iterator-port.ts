// =============================================================================
// RecurrenceIterator port — RRULE の「反復」の境界
// =============================================================================
//
// 【なぜ port があるか(経緯: docs/modeling/08 §5〜6)】
// 2026-07 は反復を ical.js に任せ、domain がその型を知らずに済むよう境界を切った。2026-12-27 に
// 実装を domain の RRuleIterator(rrule-iterator.ts)へ替えたので、外部技術を隠す役目は終わって
// いるが、「壁時計の列挙」と「UTC 化・UNTIL・EXDATE」の境界としてはそのまま使える。DI を外すと
// 全ユースケースのコンストラクタが変わるだけで得るものが無いため、残している。
//
// 【この port の責務(狭く保つ)】
// 「dtstart の壁時計フィールド + RecurrenceRule(UNTIL を除いた反復定義)を受け取り、
// “ローカル壁時計” の occurrence 開始時刻を昇順で列挙する」。タイムゾーンは知らず、
// 「その壁時計が実在するか」だけを exists で尋ねる。UTC 化・UNTIL 判定・EXDATE/RDATE 反映・オーバーライド解決は
// すべて expansion.ts(domain サービス側)の責務で、ここではやらない。
// =============================================================================

import type { RecurrenceRule } from "../values/recurrence-rule";

/**
 * iterate() に渡す dtstart の壁時計フィールド。CalDate | CalDateTime のどちらから来ても
 * 「年月日時分秒」に潰して渡す(タイムゾーンの概念を持たないのが port の設計)。
 * DATE 値(終日)の場合は呼び出し側が hour/minute/second=0 を渡す。
 */
export interface RecurrenceWallClockFields {
	readonly year: number;
	readonly month: number;
	readonly day: number;
	readonly hour: number;
	readonly minute: number;
	readonly second: number;
}

/**
 * 次の回があるともないとも言えないまま、調べるのをやめた。列挙が普通に終わると「もう回は無い」と
 * 読まれ、保存する last_occurrence が短くなって先の回が検索から漏れるので、例外で区別する。
 */
export class RecurrenceSearchLimitError extends Error {
	constructor() {
		super("RRULE: gave up searching for the next occurrence");
		this.name = "RecurrenceSearchLimitError";
	}
}

/**
 * RRULE 反復の port。実装は domain サービスへ DI で注入する。
 *
 * @param rule          RecurrenceRule。**呼び出し側が UNTIL を除いてから渡す**(expansion.ts の
 *                       責務。UNTIL の epoch 厳密判定は UTC 化後でないと正しくできないため、
 *                       ここでは「無限 or COUNT 打ち切り」の列挙だけを担わせる)。
 * @param dtstartFields dtstart の壁時計フィールド(タイムゾーン非依存)。
 * @param isDate        true なら DATE(終日)値としての反復(時刻成分は無視される想定)。
 * @param exists        その開始時刻が実在するか(夏時間の始まりで飛ばされる時刻なら false)。除いた回を
 *                       COUNT に数えないために、列挙の後ではなく中で尋ねる。dtstart 自身には尋ねない。
 *                       渡し忘れると黙って存在しない回が出るので、省略できない引数にしている。
 * @returns dtstart(規則に合わなくても最初の回)から始まる、昇順の壁時計フィールド列。無限反復(COUNT も UNTIL も無い)の場合は
 *          呼び出し側が必要な分だけ消費してから止める前提の Iterable(遅延評価)。
 *          終わるのは次の回が無いと分かったときだけ。
 * @throws RecurrenceSearchLimitError 分からないまま打ち切ったとき。それまでの回は返し終えている。
 */
export interface RecurrenceIterator {
	iterate(
		rule: RecurrenceRule,
		dtstartFields: RecurrenceWallClockFields,
		isDate: boolean,
		exists: (fields: RecurrenceWallClockFields) => boolean,
	): Iterable<RecurrenceWallClockFields>;
}
