// =============================================================================
// test/worker/replace-and-create.test.ts — 2つのリソースを、両方書くか何も書かないか
// =============================================================================
//
// 繰り返しの完了は「控えを作る」「元の項目を次の回へ進める」の2つで1つの操作
// (docs/modeling/19)。片方だけ残らないことは SQL の条件と D1 の batch が担うので、
// フェイクではなく実際の D1 で固定する(cas-concurrency.test.ts と同じ理由)。
import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { ConcurrencyConflictError } from "../../src/application/ports";
import { CalendarCollection, CalendarObjectResource, Principal, collectionId, principalPath, resourceUri } from "../../src/domain/caldav";
import {
	D1CalendarCollectionRepository,
	D1CalendarObjectResourceRepository,
	D1CollectionUnitOfWork,
	D1PrincipalRepository,
} from "../../src/infrastructure/d1/repositories";

const NO_BOUNDS = { firstMillis: null, lastMillis: null };
const MASTER = resourceUri("master.ics");
const RECORD = resourceUri("record.ics");
const todo = (uri: typeof MASTER, uid: string, summary: string) =>
	CalendarObjectResource.fromIcs(uri, [
		"BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Test//Test//EN", "BEGIN:VTODO",
		`UID:${uid}`, "DTSTAMP:20260101T000000Z", `SUMMARY:${summary}`, "END:VTODO", "END:VCALENDAR",
	].join("\r\n"));

/** 元の項目を1つ置いた状態(token 1)から始める。 */
async function setup(name: string) {
	const owner = principalPath(`/dav/principals/pair-${name}/`);
	const id = collectionId("tasks");
	await new D1PrincipalRepository(env.DB).save(Principal.create(owner, `/dav/calendars/pair-${name}/`));
	const collections = new D1CalendarCollectionRepository(env.DB);
	const resources = new D1CalendarObjectResourceRepository(env.DB);
	await collections.save(new CalendarCollection({ id, owner, displayName: "pair" }));
	const load = async () => (await collections.findById(owner, id))!;

	const save = async (resource: CalendarObjectResource) => {
		const collection = await load();
		collection.recordChange(resource.uri, "modified");
		await new D1CollectionUnitOfWork(env.DB).saveResource(owner, id, resource, collection, NO_BOUNDS, { kind: "overwrite" });
	};
	const remove = async (uri: typeof MASTER) => {
		const collection = await load();
		collection.recordChange(uri, "deleted");
		await new D1CollectionUnitOfWork(env.DB).deleteResource(owner, id, uri, collection, { kind: "overwrite" });
	};
	const old = await todo(MASTER, "m", "Old");
	await save(old);

	/** 読んだときの元の項目(old)を前提に、次の回へ進める。 */
	const complete = async (db: D1Database = env.DB, record = RECORD) => {
		const collection = await load();
		collection.recordChange(record, "created");
		collection.recordChange(MASTER, "modified");
		await new D1CollectionUnitOfWork(db, async () => {}).replaceAndCreate(
			owner, id,
			{ resource: await todo(MASTER, "m", "Next"), bounds: NO_BOUNDS, expectedEtag: old.etag.hex },
			{ resource: await todo(record, record === RECORD ? "r" : record, "Done"), bounds: NO_BOUNDS },
			collection,
		);
	};
	const state = async () => ({
		items: (await resources.findAllInCollection(owner, id)).map((r) => [r.uri as string, /SUMMARY:(.*)/.exec(r.rawIcs)![1]!.trim()]),
		counter: (await load()).syncToken.counter,
		log: (await load()).changes.map((c) => [c.token.counter, c.uri as string, c.kind]),
	});
	const deleted = async () => (await resources.listDeleted(owner)).map((d) => d.resource.uri as string);
	return { complete, save, remove, state, deleted };
}

/** 最初の batch() だけ、meanwhile を済ませてから接続断にする。commit を呼べば、書いてから切れる。 */
function failingOnce(meanwhile: (commit: () => Promise<unknown>) => Promise<void>): D1Database {
	let failed = false;
	return new Proxy(env.DB, {
		get(target, key) {
			if (key === "batch") {
				return async (statements: D1PreparedStatement[]) => {
					if (failed) return target.batch(statements);
					failed = true;
					await meanwhile(() => target.batch(statements));
					throw new Error("D1_ERROR: Network connection lost.");
				};
			}
			const value = Reflect.get(target, key, target) as unknown;
			return typeof value === "function" ? value.bind(target) : value;
		},
	});
}

describe("D1CollectionUnitOfWork.replaceAndCreate", () => {
	it("両方を書き、変更ログにも別々の token で両方が載る", async () => {
		const t = await setup("ok");
		await t.complete();
		expect(await t.state()).toEqual({
			items: [["master.ics", "Next"], ["record.ics", "Done"]],
			counter: 3,
			log: [[1, "master.ics", "modified"], [2, "record.ics", "created"], [3, "master.ics", "modified"]],
		});
	});

	it("元の項目が変わっていたら、控えも token も変更ログも書かずに競合にする", async () => {
		const t = await setup("stale");
		await t.save(await todo(MASTER, "m", "Other"));
		const before = await t.state();
		await expect(t.complete()).rejects.toBeInstanceOf(ConcurrencyConflictError);
		expect(await t.state()).toEqual(before);
	});

	it("競合したら、控えの URI にある削除済みの項目も動かさない", async () => {
		const t = await setup("ghost");
		await t.save(await todo(RECORD, "ghost", "Ghost"));
		await t.remove(RECORD);
		await t.save(await todo(MASTER, "m", "Other"));
		await expect(t.complete()).rejects.toBeInstanceOf(ConcurrencyConflictError);
		expect(await t.deleted()).toEqual(["record.ics"]);
	});

	it("元の項目が消えていたら、控えも token も変更ログも書かずに競合にする", async () => {
		const t = await setup("deleted");
		await t.remove(MASTER);
		const before = await t.state();
		await expect(t.complete()).rejects.toBeInstanceOf(ConcurrencyConflictError);
		expect(await t.state()).toEqual(before);
	});

	it.each([
		["URI", "record.ics", "other"],
		["UID", "other.ics", "r"],
	])("控えの %s が既に使われていたら、元の項目も進めずに競合にする", async (kind, uri, uid) => {
		const t = await setup(`taken-${kind}`);
		await t.save(await todo(resourceUri(uri), uid, "Taken"));
		const before = await t.state();
		await expect(t.complete()).rejects.toBeInstanceOf(ConcurrencyConflictError);
		expect(await t.state()).toEqual(before);
	});

	it("書く前に接続が切れ、その間に同じ内容で相手が進めていたら、自分の書き込みと取り違えずに競合にする", async () => {
		const t = await setup("twin");
		const db = failingOnce(async () => {
			await t.complete(env.DB, resourceUri("other.ics"));
		});
		await expect(t.complete(db)).rejects.toBeInstanceOf(ConcurrencyConflictError);
		expect((await t.state()).items).toEqual([["master.ics", "Next"], ["other.ics", "Done"]]);
	});

	it("書いた後に接続が切れ、控えがすぐ消されても、成功にする", async () => {
		const t = await setup("record-removed");
		const db = failingOnce(async (commit) => {
			await commit();
			await t.remove(RECORD);
		});
		await t.complete(db);
		expect((await t.state()).items).toEqual([["master.ics", "Next"]]);
	});

	it.each(["before", "after"] as const)("接続がコミットの%sに切れても、1度だけ書いて成功する", async (when) => {
		const t = await setup(`lost-${when}`);
		const db = failingOnce(async (commit) => {
			if (when === "after") await commit();
		});
		await t.complete(db);
		const { items, counter } = await t.state();
		expect([items, counter]).toEqual([[["master.ics", "Next"], ["record.ics", "Done"]], 3]);
	});
});
