// =============================================================================
// completeRecurringTodo テスト(D4 モデルの2つのリソースを1回で書くオーケストレーション。E-1 スライス②-c)
// =============================================================================
// CompleteTodo/UpdateTodo からの統合的な確認は complete-todo.test.ts / update-todo.test.ts
// で行う。ここでは completeRecurringTodo 自身が担う「書き込みの回数・条件・失敗伝播」に
// 焦点を絞る(PutCalendarObject を継承した RecordingPutCalendarObject で呼び出しを記録する)。
import { describe, it, expect, beforeEach } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import {
	PutCalendarObject,
	completeRecurringTodo,
	lookupTodo,
	nowStampFromDate,
	ETagConditionError,
	type PutCalendarObjectInput,
	type PutCalendarObjectOutput,
	type ReplaceAndCreateInput,
} from "../../src/application/usecases";
import {
	FakeCalendarCollectionRepository,
	FakeCalendarObjectResourceRepository,
	FakeCollectionUnitOfWork,
	TEST_OWNER,
	TEST_RECURRENCE_ITERATOR,
	makeTestCollection,
} from "./fakes";
import { collectionId as mkCollectionId, CalendarObjectResource, resourceUri as mkResourceUri } from "../../src/domain/caldav";

const RECURRING_MASTER_ICS = readFileSync(
	join(__dirname, "../domain/ical/fixtures/real-ios/vtodo-recurring-master.ics"),
	"utf-8",
);

/** PUT 呼び出しを記録するテスト専用サブクラス。実際の保存は super.execute() に委譲する。 */
class RecordingPutCalendarObject extends PutCalendarObject {
	readonly calls: PutCalendarObjectInput[] = [];
	override async execute(input: PutCalendarObjectInput): Promise<PutCalendarObjectOutput> {
		this.calls.push(input);
		return super.execute(input);
	}
	readonly pairs: ReplaceAndCreateInput[] = [];
	override async replaceAndCreate(input: ReplaceAndCreateInput): Promise<void> {
		this.pairs.push(input);
		return super.replaceAndCreate(input);
	}
}

const COLLECTION_ID = mkCollectionId("tasks");
// フィクスチャの最初の回(07-12 21:10 JST)より前の「今」。次の回は今より後の期日から選ぶので固定する。
const NOW = nowStampFromDate(new Date("2026-07-12T11:13:59Z"));

describe("completeRecurringTodo", () => {
	let collectionRepo: FakeCalendarCollectionRepository;
	let resourceRepo: FakeCalendarObjectResourceRepository;
	let uow: FakeCollectionUnitOfWork;
	let recordingPut: RecordingPutCalendarObject;

	beforeEach(async () => {
		collectionRepo = new FakeCalendarCollectionRepository();
		resourceRepo = new FakeCalendarObjectResourceRepository();
		uow = new FakeCollectionUnitOfWork(resourceRepo, collectionRepo);
		recordingPut = new RecordingPutCalendarObject(collectionRepo, resourceRepo, uow, TEST_RECURRENCE_ITERATOR);
		collectionRepo.seed(makeTestCollection(TEST_OWNER, "tasks", { supportedComponents: ["VTODO"] }));
	});

	async function seedRecurringMaster(): Promise<void> {
		const uri = mkResourceUri("recurring-master.ics");
		const resource = await CalendarObjectResource.fromIcs(uri, RECURRING_MASTER_ICS);
		resourceRepo.seed(TEST_OWNER, COLLECTION_ID, resource);
	}

	it("次回 occurrence がある場合: 控えの作成(新 URI)とマスターの更新(元 URI・元 ETag)を1回で書く", async () => {
		await seedRecurringMaster();
		const looked = await lookupTodo(resourceRepo, TEST_OWNER, COLLECTION_ID, "64F062E0-AF06-411E-8AC2-ABDFC8576159");
		if (looked === null) throw new Error("setup failed");

		const { task } = await completeRecurringTodo(
			{ putCalendarObject: recordingPut, recurrenceIterator: TEST_RECURRENCE_ITERATOR },
			{ owner: TEST_OWNER, collectionId: COLLECTION_ID, looked, masterVtodo: looked.vtodo.raw, vcalendar: looked.resource.payload.raw, now: NOW },
		);

		expect(recordingPut.calls).toHaveLength(0);
		expect(recordingPut.pairs).toHaveLength(1);
		const { replace, create } = recordingPut.pairs[0]!;
		expect([replace.resourceUri, replace.etag]).toEqual([looked.resourceUri, looked.etag.hex]);
		expect(create.resourceUri).toMatch(/^completion-.+\.ics$/);
		// 同期する端末に両方の変更が届く。
		const collection = await collectionRepo.findById(TEST_OWNER, COLLECTION_ID);
		expect(collection!.changes.slice(-2).map((c) => [c.uri as string, c.kind])).toEqual([
			[create.resourceUri, "created"],
			[looked.resourceUri, "modified"],
		]);

		// 返る Task = 完了スナップショット。
		expect(task.completed).toBe(true);
		expect(task.status).toBe("COMPLETED");
	});

	// 次の回が無い最後の回は、単発の完了と同じ(docs/modeling/19 §1)。
	it("最後の回(UNTIL の手前)の場合: PUT は1回だけ、マスターを日時そのままで完了にする", async () => {
		// UNTIL 前の最後の回(7/26)まで進めた状態を作る。
		await seedRecurringMaster();
		let looked = await lookupTodo(resourceRepo, TEST_OWNER, COLLECTION_ID, "64F062E0-AF06-411E-8AC2-ABDFC8576159");
		if (looked === null) throw new Error("setup failed");

		// 4回前進(7/18→7/19→7/25→7/26)させる。次の候補 8/1 は UNTIL を越える。
		const plainPut = new PutCalendarObject(collectionRepo, resourceRepo, uow, TEST_RECURRENCE_ITERATOR);
		for (let i = 0; i < 4; i++) {
			const { task } = await completeRecurringTodo(
				{ putCalendarObject: plainPut, recurrenceIterator: TEST_RECURRENCE_ITERATOR },
				{ owner: TEST_OWNER, collectionId: COLLECTION_ID, looked, masterVtodo: looked.vtodo.raw, vcalendar: looked.resource.payload.raw, now: NOW },
			);
			void task;
			looked = await lookupTodo(resourceRepo, TEST_OWNER, COLLECTION_ID, "64F062E0-AF06-411E-8AC2-ABDFC8576159");
			if (looked === null) throw new Error("re-lookup failed");
		}

		const before = await resourceRepo.findAllInCollection(TEST_OWNER, COLLECTION_ID);
		recordingPut.calls.length = 0;
		const { task } = await completeRecurringTodo(
			{ putCalendarObject: recordingPut, recurrenceIterator: TEST_RECURRENCE_ITERATOR },
			{ owner: TEST_OWNER, collectionId: COLLECTION_ID, looked, masterVtodo: looked.vtodo.raw, vcalendar: looked.resource.payload.raw, now: NOW },
		);
		const after = await resourceRepo.findAllInCollection(TEST_OWNER, COLLECTION_ID);

		expect(recordingPut.calls).toHaveLength(1);
		expect(recordingPut.calls[0]!.condition).toEqual({ kind: "must-match", etag: looked.etag.hex });
		expect(recordingPut.calls[0]!.resourceUri).toBe(looked.resourceUri);
		expect(after.length).toBe(before.length); // スナップショットは増えない。

		// 返る Task はマスター自身(完了済み)。
		expect(task.id).toBe("64F062E0-AF06-411E-8AC2-ABDFC8576159");
		expect(task.completed).toBe(true);

		const masterLooked = await lookupTodo(resourceRepo, TEST_OWNER, COLLECTION_ID, "64F062E0-AF06-411E-8AC2-ABDFC8576159");
		if (masterLooked === null) throw new Error("master re-lookup failed");
		const value = (name: string) => masterLooked.vtodo.raw.properties.find((p) => p.name === name)?.value;
		expect(masterLooked.vtodo.status).toBe("COMPLETED");
		expect(value("DUE")).toBe("20260726T211000");
		expect(value("RRULE")).toBe(looked.vtodo.raw.properties.find((p) => p.name === "RRULE")?.value);
		expect(masterLooked.vtodo.raw.components).toEqual(looked.vtodo.raw.components); // VALARM も動かさない。
	});

	it("マスターが読んだ後に変わっていた場合: 控えも書かず、ETagConditionError が伝播する(握りつぶさない)", async () => {
		await seedRecurringMaster();
		const looked = await lookupTodo(resourceRepo, TEST_OWNER, COLLECTION_ID, "64F062E0-AF06-411E-8AC2-ABDFC8576159");
		if (looked === null) throw new Error("setup failed");

		// looked.etag をわざと古い値のまま使い回しつつ、事前にマスターへ別の PUT を1回通しておくことで
		// completeRecurringTodo 内のマスターの更新(must-match: looked.etag)を確実に不一致にする。
		const staleEtag = looked.etag;
		const plainPut = new PutCalendarObject(collectionRepo, resourceRepo, uow, TEST_RECURRENCE_ITERATOR);
		await plainPut.execute({
			owner: TEST_OWNER,
			collectionId: COLLECTION_ID,
			resourceUri: looked.resourceUri,
			ics: RECURRING_MASTER_ICS.replace("CAP-RRULE2", "CAP-RRULE2-changed"),
			condition: { kind: "must-match", etag: staleEtag.hex },
		});

		await expect(
			completeRecurringTodo(
				{ putCalendarObject: recordingPut, recurrenceIterator: TEST_RECURRENCE_ITERATOR },
				{ owner: TEST_OWNER, collectionId: COLLECTION_ID, looked, masterVtodo: looked.vtodo.raw, vcalendar: looked.resource.payload.raw, now: NOW },
			),
		).rejects.toBeInstanceOf(ETagConditionError);

		const all = await resourceRepo.findAllInCollection(TEST_OWNER, COLLECTION_ID);
		expect(all).toHaveLength(1); // 変更後のマスターだけ。
	});

	it("スナップショット VCALENDAR に VTIMEZONE が含まれる(TZID 付き DTSTART の解決に必須)", async () => {
		await seedRecurringMaster();
		const looked = await lookupTodo(resourceRepo, TEST_OWNER, COLLECTION_ID, "64F062E0-AF06-411E-8AC2-ABDFC8576159");
		if (looked === null) throw new Error("setup failed");

		await completeRecurringTodo(
			{ putCalendarObject: recordingPut, recurrenceIterator: TEST_RECURRENCE_ITERATOR },
			{ owner: TEST_OWNER, collectionId: COLLECTION_ID, looked, masterVtodo: looked.vtodo.raw, vcalendar: looked.resource.payload.raw, now: NOW },
		);

		const snapshotCall = recordingPut.pairs[0]!.create;
		expect(snapshotCall.ics).toContain("BEGIN:VTIMEZONE");
		expect(snapshotCall.ics).toContain("TZID:Asia/Tokyo");
	});
});
