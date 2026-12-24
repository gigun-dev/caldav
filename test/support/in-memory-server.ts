// 本物の src/app.ts を、保存先だけインメモリにして自分自身(127.0.0.1)で待たせる。
// ios/CalDAVSync の RealServerTests が、URLSession 越しの同期を確かめるために使う。
// wrangler dev を使わないのは、Swift のテストに要るのが HTTP の応答だけで、D1 の準備を待つ理由がないため。
import { __setRepositoriesFactoryForTest, app } from "../../src/app";
import {
	FakeCalendarCollectionRepository,
	FakeCalendarObjectResourceRepository,
	FakeCollectionUnitOfWork,
	FakePrincipalRepository,
} from "../application/fakes";

const collections = new FakeCalendarCollectionRepository();
const resources = new FakeCalendarObjectResourceRepository();
const repos = { principals: new FakePrincipalRepository(), collections, resources, uow: new FakeCollectionUnitOfWork(resources, collections) };
__setRepositoriesFactoryForTest(() => repos);

const ENV = { DB: {}, CALDAV_USERNAME: "u", CALDAV_PASSWORD: "p", PROXY_SHARED_SECRET: "" };
const CTX = { waitUntil() {}, passThroughOnException() {} };
const send = (request: Request) => app.fetch(request, ENV as never, CTX as never);

const server = Bun.serve({ hostname: "127.0.0.1", port: Number(process.env.PORT ?? 18900), fetch: send });
// 既定のリスト(tasks)は、home への最初の PROPFIND で作られる。
await send(new Request(`${server.url}dav/calendars/u/`, { method: "PROPFIND", headers: { depth: "1", authorization: `Basic ${btoa("u:p")}` } }));
console.log(`ready ${server.url}`);
