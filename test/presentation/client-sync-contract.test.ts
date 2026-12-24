// iOS クライアントの直接同期(docs/modeling/17)が頼る、サーバーの応答の契約。
//
// 【なぜ JSON を別に置くか】クライアントは Swift で書くので、この TypeScript を実行できない。
// 同じ通信例を両側で読む。サーバー側はここで「本物の app.ts が今もこう返す」ことを照合し、
// クライアント側は同じ JSON を応答として再生する。手書きの応答例だけだと、サーバーが変わっても
// クライアントのテストが通り続けてしまう。
//
// 【作り直し】応答を意図して変えたときだけ `UPDATE_CLIENT_SYNC=1 bun test <このファイル>`。
// 差分はクライアントから見える変更なので、必ず目で確かめる。

import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { __setRepositoriesFactoryForTest, app } from "../../src/app";
import { parse } from "../../src/domain/ical";
import {
	FakeCalendarCollectionRepository,
	FakeCalendarObjectResourceRepository,
	FakeCollectionUnitOfWork,
	FakePrincipalRepository,
} from "../application/fakes";
import mergeCases from "../fixtures/client-sync/merge.json";

const GOLDEN = new URL("../fixtures/client-sync/exchanges.json", import.meta.url).pathname;
const golden = (): Record<string, Exchange[]> => JSON.parse(readFileSync(GOLDEN, "utf8"));
const ORIGIN = "https://caldav.test";
const LIST = "/dav/calendars/u/tasks/";
const ENV = { DB: {}, CALDAV_USERNAME: "u", CALDAV_PASSWORD: "p", PROXY_SHARED_SECRET: "" };

// 通信例に認証情報は残さない(検証用の値でも、材料を写した先で本物と見分けられないため)。
type Req = { method: string; path: string; headers?: Record<string, string>; body?: string };
type Exchange = { note: string; request: Req; response: { status: number; etag: string | null; location?: string; body: string } };

const ics = (uid: string, ...lines: string[]) =>
	["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//caldav//client-sync//EN", "BEGIN:VTODO", `UID:${uid}`,
		"DTSTAMP:20261224T000000Z", ...lines, "END:VTODO", "END:VCALENDAR", ""].join("\r\n");

const syncBody = (token: string) =>
	`<?xml version="1.0" encoding="UTF-8"?><d:sync-collection xmlns:d="DAV:"><d:sync-token>${token}</d:sync-token><d:sync-level>1</d:sync-level><d:prop><d:getetag/></d:prop></d:sync-collection>`;
const propfindBody = (props: string) =>
	`<?xml version="1.0" encoding="UTF-8"?><d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/"><d:prop>${props}</d:prop></d:propfind>`;
const multigetBody = (...hrefs: string[]) =>
	`<?xml version="1.0" encoding="UTF-8"?><c:calendar-multiget xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop><d:getetag/><c:calendar-data/></d:prop>${hrefs.map((h) => `<d:href>${h}</d:href>`).join("")}</c:calendar-multiget>`;

// 取り直しに GET を使わないのは、途中の圧縮が ETag ヘッダーを弱い形(W/)に変えると If-Match に使えなくなるため。
// 本文の中の ETag なら変わらない。XML の実体参照で書かれているので、読むときに戻す。
const etagIn = (body: string) => /<d:getetag>([^<]+)<\/d:getetag>/.exec(body)?.[1]?.replaceAll("&quot;", '"') ?? "";

/** 1 つの場面を実行し、送った順に記録する。 */
class Recorder {
	readonly exchanges: Exchange[] = [];

	async send(note: string, request: Req, password = "p"): Promise<Exchange["response"]> {
		const res = await app.fetch(new Request(ORIGIN + request.path, {
			method: request.method,
			headers: { ...request.headers, authorization: `Basic ${btoa(`u:${password}`)}` },
			body: request.body,
		}), ENV as never, { waitUntil() {}, passThroughOnException() {} } as never);
		const location = res.headers.get("location");
		const response = { status: res.status, etag: res.headers.get("etag"), ...(location ? { location } : {}), body: await res.text() };
		this.exchanges.push({ note, request, response });
		return response;
	}

	put(note: string, name: string, body: string, condition: Record<string, string>) {
		return this.send(note, { method: "PUT", path: LIST + name, headers: { "content-type": "text/calendar; charset=utf-8", ...condition }, body });
	}

	async sync(note: string, token: string): Promise<{ status: number; body: string; token: string }> {
		const r = await this.send(note, { method: "REPORT", path: LIST, headers: { "content-type": "application/xml; charset=utf-8", depth: "0" }, body: syncBody(token) });
		return { ...r, token: /<d:sync-token>([^<]*)<\/d:sync-token>/.exec(r.body)?.[1] ?? "" };
	}

	multiget(note: string, ...names: string[]) {
		return this.send(note, { method: "REPORT", path: LIST, headers: { "content-type": "application/xml; charset=utf-8", depth: "0" }, body: multigetBody(...names.map((n) => LIST + n)) });
	}

	propfind(note: string, path: string, depth: "0" | "1", props: string) {
		return this.send(note, { method: "PROPFIND", path, headers: { "content-type": "application/xml; charset=utf-8", depth }, body: propfindBody(props) });
	}
	delete(note: string, name: string, etag: string) { return this.send(note, { method: "DELETE", path: LIST + name, headers: { "if-match": etag } }); }
}

const CREATE = { "if-none-match": "*" };
const A = ics("a", "SUMMARY:牛乳を買う", "STATUS:NEEDS-ACTION");

const SCENARIOS: Record<string, (r: Recorder) => Promise<void>> = {
	"アカウントの追加": async (r) => {
		const start = await r.propfind("RFC 6764 の入口。転送される", "/.well-known/caldav", "0", "<d:current-user-principal/>");
		expect(start.status).toBe(301);
		const entry = await r.propfind("利用者の URL を得る", start.location!, "0", "<d:current-user-principal/>");
		expect(entry.body).toContain("/dav/principals/u/");
		const principal = await r.propfind("リストの置き場所を得る", "/dav/principals/u/", "0", "<c:calendar-home-set/>");
		expect(principal.body).toContain("/dav/calendars/u/");
		const home = await r.propfind("リストの一覧を得る", "/dav/calendars/u/", "1",
			"<d:resourcetype/><d:displayname/><c:supported-calendar-component-set/><d:current-user-privilege-set/><d:sync-token/><a:calendar-color/><a:calendar-order/>");
		expect(home.body).toContain(LIST);
	},
	"最初の取得と、続きの取得": async (r) => {
		await r.put("(準備)別の端末が作る", "a.ics", A, CREATE);
		const first = await r.sync("空の token で一覧と token を得る", "");
		expect(first.status).toBe(207);
		await r.multiget("本体を取る", "a.ics");
		await r.sync("変更がなければ項目は返らない", first.token);
	},
	"新規の応答が届かず、送り直す": async (r) => {
		const created = await r.put("1 回目。サーバーには保存されたが、応答が端末に届かない", "a.ics", A, CREATE);
		expect(created.status).toBe(201);
		const again = await r.put("同じ内容で送り直すと 412", "a.ics", A, CREATE);
		expect(again.status).toBe(412);
		const got = await r.multiget("取り直すと、送った内容と同じ。成功とみなす", "a.ics");
		expect(got.body).toContain(A);
		expect(etagIn(got.body)).toBe(created.etag!);
	},
	"端末とサーバーで別の項目を変えた": async (r) => {
		const base = await r.put("(準備)両方が知っている内容", "a.ics", A, CREATE);
		const { token } = await r.sync("(準備)token", "");
		await r.put("(準備)別の端末がメモを足す", "a.ics", ics("a", "SUMMARY:牛乳を買う", "DESCRIPTION:低脂肪", "STATUS:NEEDS-ACTION"), { "if-match": base.etag! });
		const stale = await r.put("端末は題名を変えて送る。ETag が古いので 412", "a.ics", ics("a", "SUMMARY:豆乳を買う", "STATUS:NEEDS-ACTION"), { "if-match": base.etag! });
		expect(stale.status).toBe(412);
		const remote = await r.multiget("今の内容を取る", "a.ics");
		const merged = await r.put("合わせた内容を新しい ETag で送る", "a.ics", ics("a", "SUMMARY:豆乳を買う", "DESCRIPTION:低脂肪", "STATUS:NEEDS-ACTION"), { "if-match": etagIn(remote.body) });
		expect(merged.status).toBe(204);
		const after = await r.sync("自分の変更も返る。ETag が手元と同じなので取り直さない", token);
		expect(etagIn(after.body)).toBe(merged.etag!);
	},
	"端末で編集した項目が、サーバーで消えていた": async (r) => {
		const base = await r.put("(準備)両方が知っている内容", "a.ics", A, CREATE);
		await r.delete("(準備)別の端末が削除する", "a.ics", base.etag!);
		const edited = ics("a", "SUMMARY:豆乳を買う", "STATUS:NEEDS-ACTION");
		expect((await r.put("編集を送ると 412", "a.ics", edited, { "if-match": base.etag! })).status).toBe(412);
		expect((await r.multiget("取り直すと項目が 404。削除されたと分かる", "a.ics")).body).toContain("404 Not Found");
		expect((await r.put("同じ URL に新規として作り直す", "a.ics", edited, CREATE)).status).toBe(201);
	},
	"削除": async (r) => {
		const base = await r.put("(準備)両方が知っている内容", "a.ics", A, CREATE);
		const { token } = await r.sync("(準備)token", "");
		const moved = await r.put("(準備)別の端末が並び順だけ変える", "a.ics", ics("a", "SUMMARY:牛乳を買う", "STATUS:NEEDS-ACTION", "X-APPLE-SORT-ORDER:5"), { "if-match": base.etag! });
		expect((await r.delete("古い ETag では 412", "a.ics", base.etag!)).status).toBe(412);
		await r.multiget("今の内容を取る。並び順しか変わっていないので、そのまま削除する", "a.ics");
		expect((await r.delete("新しい ETag で削除", "a.ics", moved.etag!)).status).toBe(204);
		expect((await r.delete("応答が届かず送り直すと 404。削除済みとみなす", "a.ics", moved.etag!)).status).toBe(404);
		await r.sync("削除は 404 の項目として返る", token);
	},
	"token が無効": async (r) => {
		await r.put("(準備)", "a.ics", A, CREATE);
		const bad = await r.sync("403 と DAV:valid-sync-token", `${ORIGIN}/unknown-token`);
		expect(bad.status).toBe(403);
		expect((await r.sync("空の token で一覧を取り直す", "")).status).toBe(207);
	},
	"受け付けられない保存": async (r) => {
		await r.put("(準備)", "a.ics", A, CREATE);
		expect((await r.put("別の URL に同じ UID は 409", "b.ics", A, CREATE)).status).toBe(409);
		expect((await r.put("iCalendar として壊れていると 403", "c.ics", "BROKEN", CREATE)).status).toBe(403);
		const gone = await r.send("リストがない", { method: "PUT", path: "/dav/calendars/u/gone/a.ics", headers: { "content-type": "text/calendar; charset=utf-8", ...CREATE }, body: A });
		expect(gone.status).toBe(404);
		expect((await r.send("認証情報が違うと 401", { method: "GET", path: `${LIST}a.ics` }, "wrong")).status).toBe(401);
	},
};

let restore: () => void;
function freshServer(): void {
	const collections = new FakeCalendarCollectionRepository();
	const resources = new FakeCalendarObjectResourceRepository();
	const repos = { principals: new FakePrincipalRepository(), collections, resources, uow: new FakeCollectionUnitOfWork(resources, collections) };
	restore = __setRepositoriesFactoryForTest(() => repos);
}

beforeEach(freshServer);
afterEach(() => restore());

describe("クライアントとの同期の契約", () => {
	const update = process.env.UPDATE_CLIENT_SYNC === "1";
	const recorded: Record<string, Exchange[]> = {};
	for (const [name, run] of Object.entries(SCENARIOS)) {
		it(name, async () => {
			const r = new Recorder();
			// 既定のリスト(tasks)は home への最初の PROPFIND で作られる。通信例には含めない。
			await r.send("", { method: "PROPFIND", path: "/dav/calendars/u/", headers: { depth: "1" } });
			r.exchanges.length = 0;
			await run(r);
			recorded[name] = r.exchanges;
			if (update) await Bun.write(GOLDEN, `${JSON.stringify(recorded, null, "\t")}\n`);
			else expect(r.exchanges).toEqual(golden()[name]);
		});
	}
	it("通信例の場面が、ここで照合する場面と過不足なく一致する", () => {
		expect(Object.keys(golden())).toEqual(Object.keys(SCENARIOS));
	});
});

// ---------------------------------------------------------------------------
// 競合の合わせ方の例(merge.json)
//
// 規則は docs/modeling/17「競合」の表。ここの merge は、例が規則どおりであることを確かめるための
// 最小の実装で、製品コードではない(サーバーは合流をしない。クライアントは Swift で同じ例を通す)。
// 例だけを手で書いて置くと、例どうしの矛盾に誰も気づけない。
// ---------------------------------------------------------------------------

const GROUPS: { name: string; props: string[]; keepLoser: boolean }[] = [
	{ name: "title", props: ["SUMMARY"], keepLoser: true },
	{ name: "notes", props: ["DESCRIPTION"], keepLoser: true },
	{ name: "schedule", props: ["DTSTART", "DUE", "DURATION", "RRULE", "RDATE", "EXDATE", "X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR"], keepLoser: true },
	{ name: "url", props: ["URL"], keepLoser: true },
	{ name: "completion", props: ["STATUS", "COMPLETED", "PERCENT-COMPLETE"], keepLoser: false },
	{ name: "priority", props: ["PRIORITY"], keepLoser: false },
	{ name: "order", props: ["X-APPLE-SORT-ORDER"], keepLoser: false },
];
const CONTENT = new Set(["title", "notes", "schedule", "url"]);

const propName = (line: string) => line.split(/[:;]/, 1)[0]!;
const pick = (lines: string[], props: string[]) => lines.filter((l) => props.includes(propName(l))).sort();
const same = (a: string[], b: string[]) => a.join("\n") === b.join("\n");

function changedGroups(base: string[], next: string[]): string[] {
	return GROUPS.filter((g) => !same(pick(base, g.props), pick(next, g.props))).map((g) => g.name);
}

type Side = string[] | null; // null は削除
function merge(base: string[], local: Side, remote: Side): { result: Side; conflicts: string[] } {
	if (local === null && remote === null) return { result: null, conflicts: [] };
	// 片方が削除: もう片方が中身を変えていれば残し、並び順や完了だけなら削除を通す。
	if (local === null || remote === null) {
		const kept = (local ?? remote)!;
		return changedGroups(base, kept).some((g) => CONTENT.has(g)) ? { result: kept, conflicts: ["deleted"] } : { result: null, conflicts: [] };
	}
	const known = GROUPS.flatMap((g) => g.props);
	// クライアントが知らない項目は、サーバーの今の値を残す(端末は編集しないので、差があればサーバーの変更)。
	const result = remote.filter((l) => !known.includes(propName(l)));
	const conflicts: string[] = [];
	for (const g of GROUPS) {
		const [b, l, r] = [base, local, remote].map((s) => pick(s, g.props)) as [string[], string[], string[]];
		result.push(...(same(l, b) ? r : l));
		if (g.keepLoser && !same(l, b) && !same(r, b) && !same(l, r)) conflicts.push(g.name);
	}
	return { result, conflicts };
}

describe("競合の合わせ方の例", () => {
	for (const c of mergeCases as { name: string; base: string[]; local: Side; remote: Side; result: Side; conflicts: string[] }[]) {
		it(c.name, async () => {
			const got = merge(c.base, c.local, c.remote);
			expect({ result: got.result?.toSorted() ?? null, conflicts: got.conflicts }).toEqual({ result: c.result?.toSorted() ?? null, conflicts: c.conflicts });
			if (!c.result) return;
			// 合わせた結果をサーバーが受け付けること。拒否される形を正解にしない。
			parse(ics("m", ...c.result));
			const r = new Recorder();
			await r.send("", { method: "PROPFIND", path: "/dav/calendars/u/", headers: { depth: "1" } });
			expect((await r.put("", "m.ics", ics("m", ...c.result), CREATE)).status).toBe(201);
		});
	}
});
