// =============================================================================
// completeRecurringTodo — 反復 VTODO の完了オーケストレーション(D4 モデル。E-1 スライス②-c)
// =============================================================================
//
// 【この関数の位置づけ・なぜクラスではなく関数か】
// domain/ical/semantics/vtodo-recurrence.ts の buildCompletionSnapshot /
// advanceMasterToNextOccurrence(純関数、Component → Component)を実際の書き込みに
// 配線する薄いオーケストレーション層。CompleteTodo/UpdateTodo という2つの呼び出し元
// (complete-todo.ts / update-todo.ts)から同じロジックを呼ぶために抽出したが、状態を
// 持たない・constructor injection で束ねる価値のある複数メソッドも無いため、
// PutCalendarObject/CreateTodo のような class ではなく素朴な async 関数にする
// (既存コードの中では stampCreate/applyCompletion 等の純関数と同じ「小さく完結した処理は
// 関数のままにする」慣習に揃えた判断 — CLAUDE.md にクラス化の強制はない)。
//
// 【控えとマスターは1回で書く】次の回があるときの「完了スナップショットを作る」「マスターを次の回へ
// 進める」は、PutCalendarObject.replaceAndCreate で両方書くか何も書かないかにする。どこで失敗しても
// 何も変わっていないので、呼び出し側はそのままやり直せる。
// 2026-12-27 までは別々の PUT を snapshot-first の順で送っていた。2つ目だけ失敗すると控えが残り、
// 再実行は控えの must-not-exist に当たって「Resource already exists」で止まり、マスターが永久に
// 進まなかった(todo 0094)。
// ボツ案: 控えが既にあれば作成を飛ばして進める。題名などを変えてからやり直すと古い内容の控えが残り、
// 利用者が期日を戻して同じ回をもう一度完了したときとも見分けられない。片方だけの状態を作らない方が単純。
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

	// advance を先に評価する(控えを作るか、断るかがここで決まる)。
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

	// 最後の回: 単発の完了と同じ。スナップショットは作らない。
	if (advance.kind === "last") {
		const completed = withVtodo(stampUpdate(applyCompletion(masterVtodo, now), now));
		// ETagConditionError 等は握りつぶさず呼び出し側へ伝える。
		await deps.putCalendarObject.execute({
			owner,
			collectionId,
			resourceUri: looked.resourceUri,
			ics: serialize(completed),
			condition: { kind: "must-match", etag: looked.etag.hex },
		});
		return { task: taskOf(completed) };
	}

	// --- 次の回がある: スナップショットの作成とマスターの前進を、1回で書く(冒頭コメント) ----------
	// `completion-` は、完了スナップショットだと UID だけで分かるようにする印(docs/adr/0004 が将来の
	// 整理の目印に使う)。続きは毎回新しい値にする。2026-12-27 までは「元の UID + 回の日時」のハッシュで、
	// 別々の PUT の再実行が控えを増やさないためだったが、1回で書くなら要らない。逆に、期日を戻して同じ
	// 回をもう一度完了すると、前の控えとぶつかって断られていた。
	const snapshotUid = `completion-${crypto.randomUUID()}`;
	const snapshot = withVtodo(
		buildCompletionSnapshot(masterVtodo, { uid: snapshotUid, nextAlarmUid: () => crypto.randomUUID() }, now),
	);
	const advanced = withVtodo(stampUpdate(applyReopen(advance.vtodo), now));
	await deps.putCalendarObject.replaceAndCreate({
		owner,
		collectionId,
		replace: { resourceUri: looked.resourceUri, ics: serialize(advanced), etag: looked.etag.hex },
		create: { resourceUri: `${snapshotUid}.ics`, ics: serialize(snapshot) },
	});

	// 返すのは「今回完了にした回」= スナップショット(前進後のマスターは次の回で未完了)。
	return { task: taskOf(snapshot) };
}
