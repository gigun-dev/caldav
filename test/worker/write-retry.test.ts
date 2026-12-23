// =============================================================================
// test/worker/write-retry.test.ts — D1 の一時障害に対する書き込みの再試行
// =============================================================================
//
// iOS のリマインダーは、PUT が一度失敗すると同じ変更を再送しない(docs/modeling/06
// 「PUT が失敗したときの挙動」)。一時障害をサーバー内で吸収できないと、利用者の変更が失われる。
//
// 実際の D1 に対し batch() だけを差し替えて失敗を作る。「コミット前に切れた」と
// 「コミット後に応答だけ失われた」は呼び出し側から同じエラーに見えるので、両方を固定する。
// 後者を考慮しない素朴な再試行は、自分の書き込みを他者との競合と誤認して 412 を返す。
import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { ConcurrencyConflictError, type ResourceWritePrecondition } from "../../src/application/ports";
import {
	CalendarCollection,
	CalendarObjectResource,
	Principal,
	collectionId,
	principalPath,
	resourceUri,
} from "../../src/domain/caldav";
import {
	D1CalendarCollectionRepository,
	D1CalendarObjectResourceRepository,
	D1CollectionUnitOfWork,
	D1PrincipalRepository,
} from "../../src/infrastructure/d1/repositories";

const LOST = "D1_ERROR: Network connection lost.";
const NO_BOUNDS = { firstMillis: null, lastMillis: null };

/** 1回の batch() の振る舞い。before = 実行せず失敗 / after = コミットしてから失敗。 */
type Step = { fail: "before" | "after"; message: string; then?: () => Promise<void> };

/** 先頭から順に steps の失敗を起こし、尽きたら本物の D1 へ通す。 */
function flakyDb(steps: Step[]): { db: D1Database; calls: () => number } {
	let calls = 0;
	const db = new Proxy(env.DB, {
		get(target, key) {
			if (key === "batch") {
				return async (statements: D1PreparedStatement[]) => {
					const step = steps[calls++];
					if (!step) return target.batch(statements);
					if (step.fail === "after") await target.batch(statements);
					await step.then?.();
					throw new Error(step.message);
				};
			}
			const value = Reflect.get(target, key, target) as unknown;
			return typeof value === "function" ? value.bind(target) : value;
		},
	});
	return { db, calls: () => calls };
}

const ics = (uid: string, summary: string) => [
	"BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Test//Test//EN", "BEGIN:VTODO",
	`UID:${uid}`, "DTSTAMP:20260101T000000Z", `SUMMARY:${summary}`, "END:VTODO", "END:VCALENDAR",
].join("\r\n");

async function setup(name: string, steps: Step[]) {
	const owner = principalPath(`/dav/principals/retry-${name}/`);
	const id = collectionId("tasks");
	await new D1PrincipalRepository(env.DB).save(Principal.create(owner, `/dav/calendars/retry-${name}/`));
	const collections = new D1CalendarCollectionRepository(env.DB);
	const resources = new D1CalendarObjectResourceRepository(env.DB);
	await collections.save(new CalendarCollection({ id, owner, displayName: "retry" }));
	const uri = resourceUri("r.ics");
	const flaky = flakyDb(steps);

	/** 失敗を注入しない db なら前準備や「他の端末」の書き込み、flaky.db なら検証対象の書き込みになる。 */
	const save = async (db: D1Database, summary: string, precondition: ResourceWritePrecondition) => {
		const collection = await collections.findById(owner, id);
		if (!collection) throw new Error("test setup: collection not found");
		const resource = await CalendarObjectResource.fromIcs(uri, ics("uid-r", summary));
		collection.recordChange(uri, precondition.kind === "create" ? "created" : "modified");
		await new D1CollectionUnitOfWork(db, async () => {}).saveResource(owner, id, resource, collection, NO_BOUNDS, precondition);
		return resource;
	};
	const remove = async (precondition: ResourceWritePrecondition) => {
		const collection = await collections.findById(owner, id);
		if (!collection) throw new Error("test setup: collection not found");
		collection.recordChange(uri, "deleted");
		await new D1CollectionUnitOfWork(flaky.db, async () => {}).deleteResource(owner, id, uri, collection, precondition);
	};
	const restore = async () => {
		const collection = await collections.findById(owner, id);
		if (!collection) throw new Error("test setup: collection not found");
		collection.recordChange(uri, "created");
		await new D1CollectionUnitOfWork(flaky.db, async () => {}).restoreResource(owner, id, uri, uri, collection);
	};
	return {
		flaky, save, remove, restore,
		counter: async () => (await collections.findById(owner, id))?.syncToken.counter,
		current: async () => (await resources.findByUri(owner, id, uri))?.rawIcs,
	};
}

describe("D1CollectionUnitOfWork: 一時障害の再試行", () => {
	for (const fail of ["before", "after"] as const) {
		const when = fail === "before" ? "コミット前" : "コミット後";

		it(`create: ${when}に接続が切れても保存は成功し、token は1つだけ進む`, async () => {
			const t = await setup(`create-${fail}`, [{ fail, message: LOST }]);
			await t.save(t.flaky.db, "New", { kind: "create" });
			expect(await t.current()).toContain("SUMMARY:New");
			expect(await t.counter()).toBe(1);
		});

		it(`match: ${when}に接続が切れても更新は成功し、token は1つだけ進む`, async () => {
			const t = await setup(`match-${fail}`, [{ fail, message: LOST }]);
			const old = await t.save(env.DB, "Old", { kind: "create" });
			await t.save(t.flaky.db, "Edited", { kind: "match", expectedEtag: old.etag.hex });
			expect(await t.current()).toContain("SUMMARY:Edited");
			expect(await t.counter()).toBe(2);
		});

		it(`delete: ${when}に接続が切れても削除は成功し、token は1つだけ進む`, async () => {
			const t = await setup(`delete-${fail}`, [{ fail, message: LOST }]);
			await t.save(env.DB, "Old", { kind: "create" });
			await t.remove({ kind: "overwrite" });
			expect(await t.current()).toBeUndefined();
			expect(await t.counter()).toBe(2);
		});

		it(`restore: ${when}に接続が切れても復元は成功し、token は1つだけ進む`, async () => {
			const steps: Step[] = [];
			const t = await setup(`restore-${fail}`, steps);
			await t.save(env.DB, "Old", { kind: "create" });
			// 削除にも flaky.db を使うため、失敗は1回目(削除)ではなく2回目(復元)に当てる。
			await t.remove({ kind: "overwrite" });
			steps[1] = { fail, message: LOST };
			await t.restore();
			expect(await t.current()).toContain("SUMMARY:Old");
			expect(await t.counter()).toBe(3);
			expect(t.flaky.calls()).toBe(fail === "before" ? 3 : 2);
		});
	}

	it("コミット前に切れ、再試行までに他の端末が更新していたら、上書きせず競合にする", async () => {
		const steps: Step[] = [];
		const t = await setup("lost-race", steps);
		const old = await t.save(env.DB, "Old", { kind: "create" });
		const match = { kind: "match", expectedEtag: old.etag.hex } as const;
		steps.push({ fail: "before", message: LOST, then: async () => void await t.save(env.DB, "Other", match) });

		await expect(t.save(t.flaky.db, "Mine", match)).rejects.toBeInstanceOf(ConcurrencyConflictError);
		expect(await t.current()).toContain("SUMMARY:Other");
	});

	it("障害が続くときは回数を区切って諦め、競合ではなく元のエラーを返す", async () => {
		const t = await setup("exhausted", Array.from({ length: 10 }, () => ({ fail: "before" as const, message: LOST })));
		// 412 にすると iOS が全件同期を始め、未送信の変更を端末からも消してしまう。
		await expect(t.save(t.flaky.db, "New", { kind: "create" })).rejects.toThrow("Network connection lost");
		expect(t.flaky.calls()).toBe(4);
	});

	it("最後の再試行がコミット後に切れても、保存できていれば成功にする", async () => {
		const before = { fail: "before", message: LOST } as const;
		const t = await setup("last-landed", [before, before, before, { fail: "after", message: LOST }]);
		await t.save(t.flaky.db, "New", { kind: "create" });
		expect(await t.current()).toContain("SUMMARY:New");
		expect(await t.counter()).toBe(1);
		expect(t.flaky.calls()).toBe(4);
	});

	it("一時障害でないエラーは再試行せず、競合にも言い換えない", async () => {
		const t = await setup("permanent", [{ fail: "before", message: "D1_ERROR: no such column: x: SQLITE_ERROR" }]);
		await expect(t.save(t.flaky.db, "New", { kind: "create" })).rejects.toThrow("no such column");
		expect(t.flaky.calls()).toBe(1);
	});

	it("一意制約の違反は再試行せず、これまでどおり競合にする", async () => {
		const t = await setup("unique", []);
		await t.save(env.DB, "First", { kind: "create" });
		await expect(t.save(t.flaky.db, "Second", { kind: "create" })).rejects.toBeInstanceOf(ConcurrencyConflictError);
		expect(t.flaky.calls()).toBe(1);
	});
});
