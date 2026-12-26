// =============================================================================
// 反復 VTODO の完了の仕様テスト(docs/modeling/19 §1・§3)
// =============================================================================
// 19 は自作 iOS クライアントの仕様書だが、§1 は純正リマインダーの実測で、チャットからの完了も
// 同じ結果にする。完了の入口は2つ(complete-todo と update-todo の status:"COMPLETED")あるので、
// どの例も両方から確かめる。
import { describe, it, expect, beforeEach } from "bun:test";
import {
	CompleteTodo,
	ETagConditionError,
	InvalidTimeZoneError,
	PutCalendarObject,
	RecurringCompletionUnsupportedError,
	UpdateTodo,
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

/** 19 の実測と同じ「今」: 2026-12-25 17:28(日本時間)。 */
const OBSERVED = "2026-12-25T08:28:00Z";
const COMPLETED_AT = "20261225T082800Z";
const TASKS = mkCollectionId("tasks");
const URI = mkResourceUri("t.ics");

class RecordingPutCalendarObject extends PutCalendarObject {
	readonly calls: PutCalendarObjectInput[] = [];
	override async execute(input: PutCalendarObjectInput): Promise<PutCalendarObjectOutput> {
		this.calls.push(input);
		return super.execute(input);
	}
	/** 1回の書き込みにまとめたもの(控え + 次の回)。 */
	readonly pairs: ReplaceAndCreateInput[] = [];
	/** 書く直前に割り込む(読んでから書くまでに他の端末が変えた状況を作る)。1度だけ動く。 */
	interrupt: (() => Promise<void>) | undefined;
	override async replaceAndCreate(input: ReplaceAndCreateInput): Promise<void> {
		this.pairs.push(input);
		const interrupt = this.interrupt;
		this.interrupt = undefined;
		await interrupt?.();
		return super.replaceAndCreate(input);
	}
}

// --- ICS の組み立て -------------------------------------------------------------

const TOKYO = ["BEGIN:VTIMEZONE", "TZID:Asia/Tokyo", "BEGIN:STANDARD", "DTSTART:19700101T000000",
	"TZOFFSETFROM:+0900", "TZOFFSETTO:+0900", "END:STANDARD", "END:VTIMEZONE"];
const vtodo = (...lines: string[]): string[] => ["BEGIN:VTODO", "UID:t", "DTSTAMP:20260101T000000Z", "SUMMARY:t", ...lines, "END:VTODO"];
const calendar = (...components: string[][]): string =>
	["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Test//Test//EN", ...components.flat(), "END:VCALENDAR", ""].join("\r\n");
/** 終日(開始 = 期日)。 */
const day = (date: string, ...lines: string[]): string =>
	calendar(vtodo(`DTSTART;VALUE=DATE:${date}`, `DUE;VALUE=DATE:${date}`, ...lines));
/** 日本時間の時刻付き(開始 = 期日)。 */
const timed = (time: string, ...lines: string[]): string =>
	calendar(TOKYO, vtodo(`DTSTART;TZID=Asia/Tokyo:${time}`, `DUE;TZID=Asia/Tokyo:${time}`, ...lines));

let resourceRepo: FakeCalendarObjectResourceRepository;
let put: RecordingPutCalendarObject;

beforeEach(() => {
	const collectionRepo = new FakeCalendarCollectionRepository();
	resourceRepo = new FakeCalendarObjectResourceRepository();
	put = new RecordingPutCalendarObject(collectionRepo, resourceRepo, new FakeCollectionUnitOfWork(resourceRepo, collectionRepo), TEST_RECURRENCE_ITERATOR);
	collectionRepo.seed(makeTestCollection(TEST_OWNER, "tasks", { supportedComponents: ["VTODO"] }));
});

async function seed(ics: string): Promise<void> {
	resourceRepo.seed(TEST_OWNER, TASKS, await CalendarObjectResource.fromIcs(URI, ics));
}

interface Stored {
	/** 保存されているマスター(元の URI)の VTODO のプロパティ値。 */
	master: (name: string) => string | undefined;
	/** 完了スナップショット(マスター以外のリソース)の VTODO のプロパティ値。無ければ undefined。 */
	record: ((name: string) => string | undefined) | undefined;
	count: number;
}

async function stored(): Promise<Stored> {
	const all = await resourceRepo.findAllInCollection(TEST_OWNER, TASKS);
	const read = (resource: CalendarObjectResource) => {
		const properties = resource.payload.todos()[0]!.raw.properties;
		return (name: string) => properties.find((p) => p.name === name)?.value;
	};
	const master = all.find((r) => r.uri === URI)!;
	const record = all.find((r) => r.uri !== URI);
	return { master: read(master), record: record === undefined ? undefined : read(record), count: all.length };
}

const ENTRIES = [
	{
		entry: "complete-todo",
		complete: (now: string, timeZone?: string) =>
			new CompleteTodo(put, resourceRepo, TEST_RECURRENCE_ITERATOR, () => new Date(now)).execute({ owner: TEST_OWNER, todoId: "t", timeZone }),
	},
	{
		entry: "update-todo(status:COMPLETED)",
		complete: (now: string, timeZone?: string) =>
			new UpdateTodo(put, resourceRepo, TEST_RECURRENCE_ITERATOR, () => new Date(now)).execute({
				owner: TEST_OWNER,
				todoId: "t",
				status: "COMPLETED",
				timeZone,
			}),
	},
];

describe.each(ENTRIES)("反復の完了($entry)", ({ complete }) => {
	const completeObserved = () => complete(OBSERVED, "Asia/Tokyo");

	// 19 §1「次の回の決め方」の表。
	it.each([
		["12/22(終日)毎日 → 12/26。今日にはならない", day("20261222", "RRULE:FREQ=DAILY"), "20261226"],
		["12/22 9:00 毎日 → 12/26 9:00", timed("20261222T090000", "RRULE:FREQ=DAILY"), "20261226T090000"],
		["12/22 23:00 毎日 → 12/25 23:00。今日でもまだ来ていない時刻", timed("20261222T230000", "RRULE:FREQ=DAILY"), "20261225T230000"],
		["12/28 9:00 毎日 → 12/29 9:00。早めの完了は1回分だけ", timed("20261228T090000", "RRULE:FREQ=DAILY"), "20261229T090000"],
		["12/1 2週間ごと → 12/29。並びは崩れない", day("20261201", "RRULE:FREQ=WEEKLY;INTERVAL=2"), "20261229"],
		["1/31 毎月 → 3/31。31日のない月は飛ばす", day("20270131", "RRULE:FREQ=MONTHLY"), "20270331"],
		["12/25 毎月最後の金曜日 → 1/29", day("20261225", "RRULE:FREQ=MONTHLY;BYDAY=-1FR"), "20270129"],
		["UNTIL の日にも回があれば、そこまでは進む", day("20261225", "RRULE:FREQ=DAILY;UNTIL=20261226"), "20261226"],
	])("%s", async (_name, ics, next) => {
		await seed(ics);
		const before = (await resourceRepo.findAllInCollection(TEST_OWNER, TASKS))[0]!.payload.todos()[0]!.raw;
		const { task } = await completeObserved();

		const { master, record, count } = await stored();
		expect([master("DTSTART"), master("DUE")]).toEqual([next, next]);
		expect(master("STATUS")).toBe("NEEDS-ACTION");
		// 控えは完了した回の日時のまま・RRULE なし。
		expect(count).toBe(2);
		expect(record!("DUE")).toBe(before.properties.find((p) => p.name === "DUE")!.value);
		expect([record!("STATUS"), record!("COMPLETED"), record!("RRULE")]).toEqual(["COMPLETED", COMPLETED_AT, undefined]);
		expect(task.id).toBe(record!("UID")!);
		// 控えとマスターは1回で書く。
		expect([put.pairs.length, put.calls.length]).toEqual([1, 0]);
	});

	it("期日を戻して同じ回をもう一度完了しても、断られずに次の回へ進む", async () => {
		await seed(day("20261222", "RRULE:FREQ=DAILY"));
		await completeObserved();
		await seed(day("20261222", "RRULE:FREQ=DAILY"));
		await completeObserved();
		const { master, count } = await stored();
		expect([master("DUE"), count]).toEqual(["20261226", 3]);
	});

	it("COUNT は、回を飛ばしても完了1回につき1だけ減る", async () => {
		await seed(day("20261222", "RRULE:FREQ=DAILY;COUNT=3"));
		await completeObserved();
		const { master } = await stored();
		expect([master("DUE"), master("RRULE")]).toEqual(["20261226", "FREQ=DAILY;COUNT=2"]);
	});

	it.each([
		["UNTIL を過ぎる(終日)", day("20261222", "RRULE:FREQ=DAILY;UNTIL=20261224")],
		["UNTIL を過ぎる(時刻付き)", timed("20261226T200000", "RRULE:FREQ=DAILY;UNTIL=20261226T110000Z")],
		["COUNT=1", day("20261226", "RRULE:FREQ=DAILY;COUNT=1")],
		["残りの回がすべて EXDATE", day("20261225", "RRULE:FREQ=DAILY;UNTIL=20261226", "EXDATE;VALUE=DATE:20261226")],
	])("最後の回(%s)は、控えを作らずその場で完了にする", async (_name, ics) => {
		const withAlarm = ics.replace("END:VTODO", ["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder",
			"TRIGGER;VALUE=DATE-TIME:20261224T000000Z", "END:VALARM", "END:VTODO"].join("\r\n"));
		await seed(withAlarm);
		const before = (await resourceRepo.findAllInCollection(TEST_OWNER, TASKS))[0]!.payload.todos()[0]!.raw;
		const { task } = await completeObserved();

		const { master, count } = await stored();
		expect(count).toBe(1);
		expect(put.calls.map((c) => c.condition?.kind)).toEqual(["must-match"]);
		expect([master("STATUS"), master("PERCENT-COMPLETE"), master("COMPLETED")]).toEqual(["COMPLETED", "100", COMPLETED_AT]);
		for (const name of ["DTSTART", "DUE", "RRULE", "EXDATE"]) {
			expect(master(name)).toBe(before.properties.find((p) => p.name === name)?.value);
		}
		const after = (await resourceRepo.findAllInCollection(TEST_OWNER, TASKS))[0]!.payload.todos()[0]!.raw;
		expect(after.components).toEqual(before.components); // 通知の日時も動かさない。
		expect([task.id, task.completed]).toEqual(["t", true]);
	});

	it("EXDATE で除いた回には進まず、控えは EXDATE を持たない", async () => {
		await seed(day("20261222", "RRULE:FREQ=DAILY", "EXDATE;VALUE=DATE:20261226,20261227"));
		await completeObserved();
		const { master, record } = await stored();
		expect(master("DUE")).toBe("20261228");
		expect(record!("EXDATE")).toBeUndefined();
	});

	it("時刻付きの EXDATE(UTC)も同じ瞬間の回を除く", async () => {
		// 12/26 21:00 JST = 12/26 12:00Z。
		await seed(timed("20261225T210000", "RRULE:FREQ=DAILY", "EXDATE:20261226T120000Z"));
		await completeObserved();
		expect((await stored()).master("DUE")).toBe("20261227T210000");
	});

	it.each([
		["Asia/Tokyo", "20261226"],
		[undefined, "20261225"], // 省略時は UTC。UTC ではまだ 12/24 なので 12/25 が次の回。
	])("終日の「今日」は timeZone(%s)で決まる", async (timeZone, next) => {
		await seed(day("20261222", "RRULE:FREQ=DAILY"));
		await complete("2026-12-24T23:00:00Z", timeZone); // 日本時間では 12/25 8:00。
		expect((await stored()).master("DUE")).toBe(next);
	});

	it("不正な timeZone は、何も書かずに InvalidTimeZoneError", async () => {
		await seed(day("20261222", "RRULE:FREQ=DAILY"));
		await expect(complete(OBSERVED, "Tokyo")).rejects.toBeInstanceOf(InvalidTimeZoneError);
		expect([...put.calls, ...put.pairs]).toHaveLength(0);
	});

	// 19 §3: 次の回へ進めると残りの回が失われるものは断る。
	it.each([
		["RDATE", day("20261222", "RRULE:FREQ=DAILY", "RDATE;VALUE=DATE:20270105")],
		[
			"回ごとに変えた内容(RECURRENCE-ID)",
			calendar(
				vtodo("DTSTART;VALUE=DATE:20261222", "DUE;VALUE=DATE:20261222", "RRULE:FREQ=DAILY"),
				vtodo("RECURRENCE-ID;VALUE=DATE:20261223", "DTSTART;VALUE=DATE:20261223", "DUE;VALUE=DATE:20261224"),
			),
		],
		[
			// 例外の回がマスターより前に並んでいても、例外の回だけを完了にしてしまわない。
			"RECURRENCE-ID がマスターより前",
			calendar(
				vtodo("RECURRENCE-ID;VALUE=DATE:20261223", "DTSTART;VALUE=DATE:20261223", "DUE;VALUE=DATE:20261224"),
				vtodo("DTSTART;VALUE=DATE:20261222", "DUE;VALUE=DATE:20261222", "RRULE:FREQ=DAILY"),
			),
		],
	])("%s を持つ繰り返しは完了を断り、何も変えない", async (_name, ics) => {
		await seed(ics);
		const etag = (await resourceRepo.findAllInCollection(TEST_OWNER, TASKS))[0]!.etag.hex;
		await expect(completeObserved()).rejects.toBeInstanceOf(RecurringCompletionUnsupportedError);
		expect([...put.calls, ...put.pairs]).toHaveLength(0);
		const all = await resourceRepo.findAllInCollection(TEST_OWNER, TASKS);
		expect(all.map((r) => r.etag.hex)).toEqual([etag]);
	});

	// 次の回が残る規則にしてあるので、進めてしまうと未完了に戻って控えができる。
	it("もう完了している繰り返しは、何も書かずにいまの項目を返す", async () => {
		await seed(day("20261222", "RRULE:FREQ=DAILY", "STATUS:COMPLETED", "COMPLETED:20261223T000000Z"));
		const { task } = await completeObserved();
		expect([task.id, task.status]).toEqual(["t", "COMPLETED"]);
		expect([...put.calls, ...put.pairs]).toHaveLength(0);
	});
});

describe("反復の完了が、他の端末の変更と重なったとき", () => {
	const at = () => new Date(OBSERVED);
	const execute = {
		complete: () => new CompleteTodo(put, resourceRepo, TEST_RECURRENCE_ITERATOR, at).execute({ owner: TEST_OWNER, todoId: "t", timeZone: "Asia/Tokyo" }),
		update: () => new UpdateTodo(put, resourceRepo, TEST_RECURRENCE_ITERATOR, at).execute({ owner: TEST_OWNER, todoId: "t", status: "COMPLETED", timeZone: "Asia/Tokyo" }),
	};
	const original = day("20261222", "RRULE:FREQ=DAILY");
	const renamed = original.replace("SUMMARY:t", "SUMMARY:改名");

	it("complete-todo は控えも書かずに失敗し、もう一度呼べば完了できる", async () => {
		await seed(original);
		put.interrupt = () => seed(renamed);
		await expect(execute.complete()).rejects.toBeInstanceOf(ETagConditionError);
		expect((await stored()).count).toBe(1);

		await execute.complete();
		const { master, record, count } = await stored();
		expect([count, master("DUE"), master("SUMMARY"), record!("SUMMARY")]).toEqual([2, "20261226", "改名", "改名"]);
	});

	it("update-todo は、同じ回のままなら自動でやり直し、相手の変更も残す", async () => {
		await seed(original);
		put.interrupt = () => seed(renamed);
		await execute.update();
		const { master, record, count } = await stored();
		expect([count, master("DUE"), master("SUMMARY"), record!("SUMMARY")]).toEqual([2, "20261226", "改名", "改名"]);
	});

	it.each([
		["相手が先に同じ回を済ませて", original, day("20261226", "RRULE:FREQ=DAILY"), "20261226"],
		[
			"相手が期日の時間帯だけを変えて",
			timed("20261222T090000", "RRULE:FREQ=DAILY"),
			timed("20261222T090000", "RRULE:FREQ=DAILY").replaceAll("Asia/Tokyo", "Asia/Seoul"),
			"20261222T090000",
		],
	])("update-todo は、%sいたら、別の回を済ませずに競合を返す", async (_name, mine, theirs, due) => {
		await seed(mine);
		put.interrupt = () => seed(theirs);
		await expect(execute.update()).rejects.toBeInstanceOf(ETagConditionError);
		const { master, count } = await stored();
		expect([count, master("DUE")]).toEqual([1, due]);
	});
});

describe("update-todo: 反復の完了と、ほかの変更の同時指定", () => {
	const update = () => new UpdateTodo(put, resourceRepo, TEST_RECURRENCE_ITERATOR, () => new Date(OBSERVED));

	it("もう完了している繰り返しは、ほかの変更だけを書き、完了日時も回も変えない", async () => {
		await seed(day("20261222", "RRULE:FREQ=DAILY", "STATUS:COMPLETED", "COMPLETED:20261223T000000Z"));
		await update().execute({ owner: TEST_OWNER, todoId: "t", title: "改名", status: "COMPLETED" });
		const { master, count } = await stored();
		expect([count, master("SUMMARY"), master("STATUS"), master("COMPLETED"), master("DUE")]).toEqual([
			1, "改名", "COMPLETED", "20261223T000000Z", "20261222",
		]);
	});

	it("終日の繰り返しを時刻付きの期日にして完了すると、元の項目と控えの両方に VTIMEZONE が入る", async () => {
		await seed(day("20261222", "RRULE:FREQ=DAILY"));
		await update().execute({
			owner: TEST_OWNER, todoId: "t", due: "2026-12-25T09:00:00", timeZone: "Asia/Tokyo", status: "COMPLETED",
		});
		const all = await resourceRepo.findAllInCollection(TEST_OWNER, TASKS);
		expect(all).toHaveLength(2);
		for (const resource of all) {
			expect(resource.payload.timezones().map((tz) => tz.tzid)).toEqual(["Asia/Tokyo"]);
		}
	});
});

// recurrence の設定/除去と完了は、同じ呼び出しで指定できる。完了の扱いは patch 後の RRULE で決める。
describe("update-todo: recurrence の変更と status:COMPLETED の同時指定", () => {
	const update = () => new UpdateTodo(put, resourceRepo, TEST_RECURRENCE_ITERATOR, () => new Date(OBSERVED));

	it("繰り返しをやめて完了にすると、単発として完了する", async () => {
		await seed(day("20261222", "RRULE:FREQ=DAILY"));
		await update().execute({ owner: TEST_OWNER, todoId: "t", recurrence: null, status: "COMPLETED" });
		const { master, count } = await stored();
		expect([count, master("STATUS"), master("RRULE")]).toEqual([1, "COMPLETED", undefined]);
	});

	it("繰り返しを付けて完了にすると、次の回へ進む(全体は完了にしない)", async () => {
		await seed(day("20261222"));
		await update().execute({ owner: TEST_OWNER, todoId: "t", recurrence: { frequency: "daily" }, status: "COMPLETED", timeZone: "Asia/Tokyo" });
		const { master, count } = await stored();
		expect([count, master("STATUS"), master("DUE")]).toEqual([2, "NEEDS-ACTION", "20261226"]);
	});
});
