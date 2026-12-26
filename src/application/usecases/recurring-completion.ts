// =============================================================================
// completeRecurringTodo — 反復 VTODO の完了オーケストレーション(D4 モデル。E-1 スライス②-c)
// =============================================================================
//
// 【この関数の位置づけ・なぜクラスではなく関数か】
// domain/ical/semantics/vtodo-recurrence.ts の buildCompletionSnapshot /
// advanceMasterToNextOccurrence(純関数、Component → Component)を実際の PUT 2回に
// 配線する薄いオーケストレーション層。CompleteTodo/UpdateTodo という2つの呼び出し元
// (complete-todo.ts / update-todo.ts)から同じロジックを呼ぶために抽出したが、状態を
// 持たない・constructor injection で束ねる価値のある複数メソッドも無いため、
// PutCalendarObject/CreateTodo のような class ではなく素朴な async 関数にする
// (既存コードの中では stampCreate/applyCompletion 等の純関数と同じ「小さく完結した処理は
// 関数のままにする」慣習に揃えた判断 — CLAUDE.md にクラス化の強制はない)。
//
// 【非原子 2 PUT の失敗モードと安全性(snapshot-first の理由)】
// このオーケストレーションは1つの UoW にまたがらない「at-least-once」な操作である
// (PutCalendarObject.execute を2回、それぞれ別のリクエストとして呼ぶ。中間で失敗しても
// ロールバックは無い)。順序を snapshot-first((a) スナップショット作成 → (b) マスター前進)に
// 固定する理由:
//   - (a) が失敗(ネットワーク断・precondition 違反等) → 何も変わっていないので、
//     呼び出し側がそのまま再実行すれば良い(冪等ではないが実質無害な再試行になる)。
//   - (a) 成功 → (b) が失敗(典型は楽観ロック — must-match の ETag が別プロセスの更新で
//     ズレていた) → 完了スナップショットが1件「余剰」に残るだけ(良性・可逆: ユーザーが
//     見れば「あ、これは重複か」と分かる形で残り、二度と occurrence が失われることはない)。
// これを逆(master-first: 先にマスターを前進させてから完了スナップショットを作る)にすると、
// (b) 相当の失敗で「マスターは次回へ進んだのに完了記録(スナップショット)が無い」= 今回
// 完了させた occurrence の記録が消え、かつ次回の occurrence へ進んでしまっている(スキップ扱い)
// という非可逆な事故になる。よって snapshot-first を必ず守る((a)→(b) の順序を変えない)。
//
// 【最後の回は1 PUT】次の回が無いときはスナップショットを作らず、マスターをその場で完了にする
// (純正の実測。docs/modeling/19 §1)。日時も RRULE も VALARM も変えない。
// 2026-07-13 に「最終回も常に2 PUT」へ均一化していたが、根拠にした記録はこのサーバー自身が
// チャットから完了した項目を見たもので、純正の動きではなかった。
//
// 【断る場合は何も書かない】次の回へ進めると残りの回が失われるもの(RDATE、回ごとに内容を変えた
// RECURRENCE-ID)は、PUT の前に RecurringCompletionUnsupportedError を投げる。
// =============================================================================

import { ICalendarObject, serialize, type Component } from "../../domain/ical";
import {
	advanceMasterToNextOccurrence,
	applyCompletion,
	applyReopen,
	buildCompletionSnapshot,
	stampUpdate,
	type NowStamp,
} from "../../domain/ical/semantics";
import { zoneResolverFor, type RecurrenceIterator } from "../../domain/ical/recurrence";
import { isValidIanaZone } from "../../domain/ical/timezone";
import type { CollectionId, PrincipalRef } from "../../domain/caldav";
import { PutCalendarObject } from "./put-calendar-object";
import { InvalidTimeZoneError } from "./create-todo";
import type { LookedUpTodo } from "./todo-lookup";
import type { Task } from "./task-dto";
import { taskFromVTodo } from "./task-dto";

export interface CompleteRecurringTodoDeps {
	readonly putCalendarObject: PutCalendarObject;
	readonly recurrenceIterator: RecurrenceIterator;
}

export interface CompleteRecurringTodoArgs {
	readonly owner: PrincipalRef;
	readonly collectionId: CollectionId;
	/** lookupTodo が返した対象一式(resource/resourceUri/etag/vtodo)。 */
	readonly looked: LookedUpTodo;
	/**
	 * 完了操作を適用する対象のマスター VTODO Component。CompleteTodo は looked.vtodo.raw を
	 * そのまま渡すが、UpdateTodo は「他フィールドの patch を先に適用した後」の Component を
	 * 渡す想定(update-todo.ts の呼び出し箇所参照 — 「due を伸ばして完了」のような複合操作でも
	 * フィールド更新が失われないようにするため)。
	 */
	readonly masterVtodo: Component;
	/**
	 * masterVtodo そのもの(同じオブジェクト)を含む VCALENDAR。保存する2リソースはこれを土台にする。
	 * looked.resource から組まないのは、patch で増えた VTIMEZONE が落ちるため(終日 → 時刻付きの
	 * 期日変更と完了を同時に行うと、TZID の定義が無い ICS になる)。
	 */
	readonly vcalendar: Component;
	readonly now: NowStamp;
	/**
	 * 終日・floating の日時を解釈する IANA ゾーン。「終日の今日分はもう次の回にしない」の
	 * 「今日」はこのゾーンで決まる。省略時は "UTC"(MCP の timeZone 省略時と同じ既存の規約。
	 * サーバーは所有者のゾーンを保持していない)。TZID 付き・UTC の日時には影響しない。
	 */
	readonly timeZone?: string;
}

/**
 * この繰り返しは完了にできない(次の回へ進めると残りの回が失われる、または次の回を決められない)。
 * 投げた時点では何も書いていない。MCP では既存の catch-all がメッセージを isError で返す。
 */
export class RecurringCompletionUnsupportedError extends Error {
	readonly kind = "RecurringCompletionUnsupportedError" as const;
	constructor(
		readonly todoId: string,
		readonly reason: string,
	) {
		super(`cannot complete recurring todo "${todoId}": ${reason}; nothing was changed`);
		this.name = "RecurringCompletionUnsupportedError";
	}
}

export interface CompleteRecurringTodoResult {
	readonly task: Task;
}

/**
 * R-8(R-7 に軽く同梱): スナップショット UID を「元 UID + 完了させる occurrence の DTSTART/DUE」
 * から決定的に導出する。
 *
 * 【なぜ決定的にするのか(R-7 の CAS 化との関係)】
 * R-7 で PUT が 412 を返すようになったことで、「1回目の PUT は実は DB に反映されていたのに
 * クライアントには何らかの理由でエラーが伝わり、同じ操作をもう一度送ってくる」という
 * at-least-once な再試行が今までより増える可能性がある(このオーケストレーションはファイル
 * 冒頭コメントのとおりそもそも非原子 2 PUT で「再試行前提」の設計)。旧実装は
 * `crypto.randomUUID()` で毎回新しい UID を採番していたため、再試行のたびに別リソース
 * (`${newUid}.ics`)が INSERT され、同じ occurrence の完了スナップショットが複数件重複して
 * 残るおそれがあった。UID(および PUT 先の resourceUri = `${uid}.ics`)を「元 VTODO の UID +
 * 完了させる occurrence の DTSTART/DUE」から決定的に導出すれば、再試行は同じ URI への
 * PUT になり、PutCalendarObject の `INSERT ... ON CONFLICT(owner, collection_id, uri) DO
 * UPDATE` (repositories.ts) がそのまま upsert として吸収する(migrations/0001 の
 * `UNIQUE (owner, collection_id, uid)` 制約にも触れない — uid も URI も同じ値になるため)。
 *
 * ⚠️ 2026-12-26 確認: 上の「upsert として吸収する」は成り立っていない。スナップショットの PUT は
 * must-not-exist なので、(a) 成功 → (b) 失敗のあとの再実行は (a) が「Resource already exists」で
 * 失敗し、(b) まで進めない(fake repository で再現)。複製が増えないことだけは守られる。未修正。
 *
 * 【occurrence キーに DTSTART/DUE を使う判断】
 * このスナップショットは RECURRENCE-ID を持たない(buildCompletionSnapshot は UID を差し替える
 * だけで RECURRENCE-ID プロパティを追加しない — D4 モデルは「単発 VTODO」として作る設計。
 * vtodo-recurrence.ts の buildCompletionSnapshot コメント参照)。そのため「どの occurrence を
 * 完了させたか」を一意に表す既存の値は、マスターの現在の DTSTART(無ければ DUE)しかない。
 * 同じマスターに対して同じ DTSTART/DUE で2回 completeRecurringTodo が呼ばれることは
 * 「同じ occurrence をもう一度完了させようとした」場合のみで、それはまさに再試行のケースと
 * 一致する(正常系で同じ occurrence を2回別々に完了させる操作はそもそも意味がない)。
 *
 * 【SHA-256 を使う理由・UUID 形式にしない判断】
 * Workers ランタイムで確実に使える Web Crypto の `crypto.subtle.digest` を使う(乱数生成用の
 * `crypto.randomUUID()` から `crypto.subtle` に変えるだけで追加の依存は増えない)。出力は
 * ハッシュの hex 文字列そのままにし、UUID の見た目(8-4-4-4-12)に整形する追加コストはかけない
 * — このプロジェクトの UID は RFC 5545 上「一意な文字列」であればよく UUID 形式である必要は
 * ない(calendar_objects.uid 列も TEXT で形式を強制しない)。`completion-` プレフィックスは
 * デバッグ時に「D4 モデルの完了スナップショットである」ことが uid だけで分かるようにするため。
 */
async function deterministicSnapshotUid(masterVtodo: Component): Promise<string> {
	// UID は masterVtodo 自身から読む(呼び出し側 looked.vtodo.uid は VTodo レンズの都合で
	// string | undefined 型になっている — RFC 5545 上 UID は VTODO に必須なので実運用では
	// 常に存在するが、型としては masterVtodo.properties から直接引くほうが素直で、
	// 「マスターの現在の状態から決定的に導く」という関数の意図とも一致する)。
	const masterUid = masterVtodo.properties.find((p) => p.name === "UID")?.value ?? "";
	// DTSTART が無い VTODO(iOS の VTODO は DTSTART 省略が珍しくない)は DUE を occurrence
	// キーとして使う。どちらも無ければ空文字(この場合は事実上 completeRecurringTodo が毎回
	// 同じ UID を返すことになるが、DTSTART も DUE も無いマスターへの反復完了は D4 モデルの
	// 前提〈RRULE で occurrence が動く〉と矛盾するため実運用では起きない想定の保険的分岐)。
	const occurrenceKey =
		masterVtodo.properties.find((p) => p.name === "DTSTART")?.value ??
		masterVtodo.properties.find((p) => p.name === "DUE")?.value ??
		"";
	const digest = await crypto.subtle.digest(
		"SHA-256",
		new TextEncoder().encode(`${masterUid} ${occurrenceKey}`),
	);
	const hex = [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
	return `completion-${hex}`;
}

/**
 * 反復 VTODO(RRULE あり)の完了を実行する(仕様は docs/modeling/19)。
 * CompleteTodo.execute / UpdateTodo.execute(status:"COMPLETED" 分岐)から呼ばれる。
 * 返す task は今回完了にした項目: 次の回があれば完了スナップショット、最後の回ならマスター自身。
 */
export async function completeRecurringTodo(
	deps: CompleteRecurringTodoDeps,
	args: CompleteRecurringTodoArgs,
): Promise<CompleteRecurringTodoResult> {
	const { owner, collectionId, looked, masterVtodo, vcalendar, now } = args;

	// 書く前に検証する(PUT の後で応答の整形が同じ値で失敗すると、完了したのにエラーが返る)。
	const timeZone = args.timeZone ?? "UTC";
	if (!isValidIanaZone(timeZone)) throw new InvalidTimeZoneError(timeZone);

	/** 保存した(する)VCALENDAR から返り値の Task を作る。 */
	const taskOf = (saved: Component): Task => {
		const vtodo = ICalendarObject.fromComponent(saved).todos()[0];
		if (vtodo === undefined) {
			throw new Error("completeRecurringTodo: internal error — completed VTODO not found after round-trip");
		}
		return taskFromVTodo(vtodo);
	};

	// もう完了している(最後の回を完了した後など)ものは、何も書かずにいまの項目を返す(自作クライアント
	// Recurrence.swift と同じ)。進めると、終わった繰り返しが未完了に戻る。断る判定より先に見るのは、
	// 何も書かないなら失われる回も無いため。
	if (masterVtodo.properties.find((p) => p.name === "STATUS")?.value.toUpperCase() === "COMPLETED") {
		return { task: taskFromVTodo(looked.vtodo) };
	}

	const todoId = looked.vtodo.uid ?? "";
	// 回ごとに内容を変えた VTODO が同じリソースにあるときは断る。マスターだけ進めると、変えた回の
	// 内容がどの回にも当たらなくなる(docs/modeling/19 §3。純正はサーバーからも消してしまう)。
	if (vcalendar.components.some((c) => c.name === "VTODO" && c.properties.some((p) => p.name === "RECURRENCE-ID"))) {
		throw new RecurringCompletionUnsupportedError(todoId, "some of its occurrences were edited individually (RECURRENCE-ID)");
	}

	// zoneOf は「この PUT で保存する ICS 自身の VTIMEZONE」から組み立てる(occurrence-bounds.ts /
	// calendar-query.ts と同じ規約)。
	const zoneOf = zoneResolverFor(ICalendarObject.fromComponent(vcalendar));

	// advance を先に評価する(2 PUT か1 PUT か、断るかがここで決まる)。
	const advance = advanceMasterToNextOccurrence(masterVtodo, deps.recurrenceIterator, {
		zoneOf,
		floatingTimeZone: timeZone,
		nowMillis: now.unixSeconds * 1000,
	});
	if (advance.kind === "unsupported") {
		throw new RecurringCompletionUnsupportedError(todoId, advance.reason);
	}

	/** 対象 VTODO だけを差し替えた VCALENDAR(VTIMEZONE 等は素通し)。 */
	const withVtodo = (vtodo: Component): Component => ({
		...vcalendar,
		components: vcalendar.components.map((c) => (c === masterVtodo ? vtodo : c)),
	});
	/** 既存のマスターを上書きする。ETagConditionError 等は握りつぶさず呼び出し側へ伝える。 */
	const putMaster = async (master: Component): Promise<void> => {
		await deps.putCalendarObject.execute({
			owner,
			collectionId,
			resourceUri: looked.resourceUri,
			ics: serialize(master),
			condition: { kind: "must-match", etag: looked.etag.hex },
		});
	};

	// 最後の回: 単発の完了と同じ。スナップショットは作らない。
	if (advance.kind === "last") {
		const completed = withVtodo(stampUpdate(applyCompletion(masterVtodo, now), now));
		await putMaster(completed);
		return { task: taskOf(completed) };
	}

	// --- 次の回がある: snapshot-first の順序厳守(冒頭コメントの失敗モード分析どおり) ----------
	// R-8: UID は決定的に導出する(上の deterministicSnapshotUid コメント参照)。
	const snapshotUid = await deterministicSnapshotUid(masterVtodo);
	const snapshot = withVtodo(
		buildCompletionSnapshot(masterVtodo, { uid: snapshotUid, nextAlarmUid: () => crypto.randomUUID() }, now),
	);

	// PUT (a): 新規リソース(must-not-exist)。失敗したらここで例外が伝播し、(b) は実行されない。
	await deps.putCalendarObject.execute({
		owner,
		collectionId,
		resourceUri: `${snapshotUid}.ics`,
		ics: serialize(snapshot),
		condition: { kind: "must-not-exist" },
	});

	// PUT (b): マスターは次の回へ進め、未完了に戻す。
	await putMaster(withVtodo(stampUpdate(applyReopen(advance.vtodo), now)));

	// 返すのは「今回完了にした回」= スナップショット(前進後のマスターは次の回で未完了)。
	return { task: taskOf(snapshot) };
}
