// =============================================================================
// vtodo-recurrence テスト(D4 モデル: 反復 VTODO 完了。E-1 スライス②-c)
// =============================================================================
// buildCompletionSnapshot は実機フィクスチャ2本(vtodo-recurring-master.ics /
// vtodo-recurring-completed-instance.ics)を突き合わせて検証する。
// advanceMasterToNextOccurrence は同じマスターに対して RRuleIterator を実際に注入し、
// DUE の週次前進(7/12→7/18→7/19→7/25→7/26→次の回なし)を確認する。
// 次の回の決め方は docs/modeling/19 §1(今の回より後で、期日が今より後の、最初の回)。
// 19 の表そのものは test/application/recurring-completion-spec.test.ts が2つの入口から確かめる。
import { readFileSync } from "node:fs";
import { describe, expect, test } from "bun:test";
import { parse, serialize } from "../../../../src/domain/ical";
import { ICalendarObject, VTodo } from "../../../../src/domain/ical/semantics";
import {
	advanceMasterToNextOccurrence,
	buildCompletionSnapshot,
	type NowStamp,
} from "../../../../src/domain/ical/semantics";
import { zoneResolverFor } from "../../../../src/domain/ical/recurrence";
import { RRuleIterator } from "../../../../src/domain/ical/recurrence";
import type { Component } from "../../../../src/domain/ical";

const fixture = (name: string): string =>
	readFileSync(`${import.meta.dir}/../fixtures/real-ios/${name}`, "utf8");

const MASTER_ICS = fixture("vtodo-recurring-master.ics");
const COMPLETED_INSTANCE_ICS = fixture("vtodo-recurring-completed-instance.ics");

function masterVTodoComponent(): Component {
	const cal = ICalendarObject.fromComponent(parse(MASTER_ICS));
	return cal.todos()[0]!.raw;
}

const NOW: NowStamp = { utcRaw: "20260712T111359Z", unixSeconds: 1783941219 };

describe("buildCompletionSnapshot", () => {
	test("実機フィクスチャ(completed-instance.ics)と構造一致する", () => {
		// フィクスチャのマスターは並び順を持たないので、足して「写さない」ことを確かめられる形にする。
		const fixtureMaster = masterVTodoComponent();
		const master: Component = {
			...fixtureMaster,
			properties: [...fixtureMaster.properties, { name: "X-APPLE-SORT-ORDER", parameters: [], value: "1" }],
		};
		let alarmSeq = 0;
		const snapshot = buildCompletionSnapshot(
			master,
			{ uid: "99C71199-96C9-467D-96C9-5C6069EC6E97", nextAlarmUid: () => `alarm-${++alarmSeq}` },
			NOW,
		);

		const expected = VTodo.fromComponent(
			ICalendarObject.fromComponent(parse(COMPLETED_INSTANCE_ICS)).todos()[0]!.raw,
		);
		const got = VTodo.fromComponent(snapshot);

		// RRULE 無し。
		expect(got.rrule).toBeUndefined();
		// 並び順は写さない(docs/modeling/19 §1)。
		expect(got.raw.properties.some((p) => p.name === "X-APPLE-SORT-ORDER")).toBe(false);
		// 三点セット。
		expect(got.status).toBe("COMPLETED");
		expect(got.percentComplete).toBe(100);
		expect(got.completed).not.toBeUndefined();
		// DTSTART/DUE は TZID params ごとマスターと同値(fixture でも同じ)。
		expect(got.dtstart).toEqual(expected.dtstart);
		expect(got.due).toEqual(expected.due);
		// CREATED/DTSTAMP/LAST-MODIFIED = now。
		expect(got.raw.properties.find((p) => p.name === "CREATED")?.value).toBe(NOW.utcRaw);
		expect(got.raw.properties.find((p) => p.name === "DTSTAMP")?.value).toBe(NOW.utcRaw);
		expect(got.raw.properties.find((p) => p.name === "LAST-MODIFIED")?.value).toBe(NOW.utcRaw);
		// SUMMARY 素通し。
		expect(got.summary).toBe(expected.summary);
		// UID は新採番。
		expect(got.uid).toBe("99C71199-96C9-467D-96C9-5C6069EC6E97");

		// VALARM: TRIGGER/ACTION/DESCRIPTION は不変、UID==X-WR-ALARMUID==新採番(スタブ採番で決定的)。
		const alarm = got.alarms()[0]!;
		const expectedAlarm = expected.alarms()[0]!;
		expect(alarm.raw.properties.find((p) => p.name === "TRIGGER")?.value).toBe(
			expectedAlarm.raw.properties.find((p) => p.name === "TRIGGER")?.value,
		);
		expect(alarm.raw.properties.find((p) => p.name === "ACTION")?.value).toBe("DISPLAY");
		expect(alarm.raw.properties.find((p) => p.name === "DESCRIPTION")?.value).toBe("Reminder");
		const alarmUid = alarm.raw.properties.find((p) => p.name === "UID")?.value;
		const alarmWrUid = alarm.raw.properties.find((p) => p.name === "X-WR-ALARMUID")?.value;
		expect(alarmUid).toBe("alarm-1");
		expect(alarmWrUid).toBe("alarm-1");
	});

	test("純関数性: 入力 Component は変更されない", () => {
		const master = masterVTodoComponent();
		const before = serialize({ name: "VCALENDAR", properties: [], components: [master] });
		buildCompletionSnapshot(master, { uid: "x", nextAlarmUid: () => "y" }, NOW);
		const after = serialize({ name: "VCALENDAR", properties: [], components: [master] });
		expect(after).toBe(before);
	});
});

describe("advanceMasterToNextOccurrence", () => {
	const iterator = new RRuleIterator();
	const zoneOf = (tzid: string): string => {
		// フィクスチャに VTIMEZONE:Asia/Tokyo があるので実際は zoneResolverFor を使うが、
		// ここでは単体で呼ぶテストのため素朴に tzid をそのまま IANA 名として渡す
		// (Asia/Tokyo は IANA 名そのものなので resolveTimeZoneId の①段で解決できる)。
		return tzid;
	};
	// フィクスチャの最初の回(07-12 21:10 JST)より前の「今」。
	const FIXTURE_NOW = "2026-07-12T11:13:59Z";

	function advance(component: Component, now: string = FIXTURE_NOW, floatingTimeZone = "UTC") {
		return advanceMasterToNextOccurrence(component, iterator, { zoneOf, floatingTimeZone, nowMillis: Date.parse(now) });
	}
	function advanced(component: Component, now?: string): Component {
		const result = advance(component, now);
		if (result.kind !== "advanced") throw new Error(`expected advanced, got ${result.kind}`);
		return result.vtodo;
	}
	function prop(component: Component, name: string): string | undefined {
		return component.properties.find((p) => p.name === name)?.value;
	}
	const due = (component: Component): string | undefined => prop(component, "DUE");
	const rruleRaw = (component: Component): string | undefined => prop(component, "RRULE");
	/** 1 VTODO だけの VCALENDAR を組んで、その VTODO を返す。 */
	function vtodo(...lines: string[]): Component {
		const ics = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Test//Test//EN", "BEGIN:VTODO", "UID:t",
			"DTSTAMP:20260101T000000Z", ...lines, "END:VTODO", "END:VCALENDAR"].join("\r\n");
		return ICalendarObject.fromComponent(parse(ics)).todos()[0]!.raw;
	}

	test("DUE が週次で 7/12→7/18→7/19→7/25→7/26 と前進し、RRULE(UNTIL 含む)はバイト不変", () => {
		let current = masterVTodoComponent();
		const rruleBefore = rruleRaw(current);
		for (const expected of ["20260718T211000", "20260719T211000", "20260725T211000", "20260726T211000"]) {
			current = advanced(current);
			expect(due(current)).toBe(expected);
			expect(rruleRaw(current)).toBe(rruleBefore);
		}
		// 次の候補(8/1)は UNTIL(20260731T111300Z)を越える = 7/26 が最後の回。
		expect(advance(current).kind).toBe("last");
	});

	test("COUNT は完了ごとに1減り、COUNT=1 が最後の回", () => {
		const master = vtodo("DTSTART:20260101T090000Z", "DUE:20260101T100000Z", "RRULE:FREQ=DAILY;COUNT=3");
		const r1 = advanced(master, "2026-01-01T00:00:00Z");
		expect(rruleRaw(r1)).toBe("FREQ=DAILY;COUNT=2");
		const r2 = advanced(r1, "2026-01-01T00:00:00Z");
		expect(rruleRaw(r2)).toBe("FREQ=DAILY;COUNT=1");
		expect(advance(r2, "2026-01-01T00:00:00Z").kind).toBe("last");
	});

	test("VALUE=DATE 反復は VALUE=DATE のまま前進し、DUE-DTSTART の日数差を保つ", () => {
		const master = vtodo("DTSTART;VALUE=DATE:20260101", "DUE;VALUE=DATE:20260103", "RRULE:FREQ=DAILY;COUNT=3;BYHOUR=9");
		const next = advanced(master, "2026-01-01T00:00:00Z");
		// DATE dtstart なので BYHOUR は無視される。
		expect(prop(next, "DTSTART")).toBe("20260102");
		expect(next.properties.find((p) => p.name === "DTSTART")?.parameters[0]?.values[0]).toBe("DATE");
		expect(due(next)).toBe("20260104");
	});

	test("期限切れの判定は開始ではなく期日で行う(開始が過去でも期日が先なら、その回に進む)", () => {
		const master = vtodo("DTSTART;VALUE=DATE:20260101", "DUE;VALUE=DATE:20260103", "RRULE:FREQ=DAILY");
		// 今 = 1/10。開始 1/9・期日 1/11 の回が「期日が今より後の最初の回」。
		const next = advanced(master, "2026-01-10T12:00:00Z");
		expect([prop(next, "DTSTART"), due(next)]).toEqual(["20260109", "20260111"]);
	});

	// 2026-07-13 本番 D1 実測(カスタム RRULE)由来のレグレッション。
	// INTERVAL=3;BYDAY=SU,WE,TH は「固定 +1日」でも「固定 +21日」でもなく、FREQ/INTERVAL/BYDAY を
	// 解釈した実 occurrence(07-13 月曜の次は 07-15 水曜)へ進む。
	test("INTERVAL=3;BYDAY=SU,WE,TH は実 occurrence(07-13→07-15)へ進み、UNTIL がそれより前なら最後の回", () => {
		const lines = ["DTSTART;VALUE=DATE:20260713", "DUE;VALUE=DATE:20260713"];
		const next = advanced(vtodo(...lines, "RRULE:FREQ=WEEKLY;INTERVAL=3;BYDAY=SU,WE,TH"));
		expect([prop(next, "DTSTART"), due(next)]).toEqual(["20260715", "20260715"]);
		expect(advance(vtodo(...lines, "RRULE:FREQ=WEEKLY;INTERVAL=3;UNTIL=20260714;BYDAY=SU,WE,TH")).kind).toBe("last");
	});

	test("DUE 無しは DTSTART のみ前進し、DUE だけのマスターは DUE を起点に前進する", () => {
		const startOnly = advanced(vtodo("DTSTART:20260101T090000Z", "RRULE:FREQ=DAILY"), "2026-01-01T00:00:00Z");
		expect(prop(startOnly, "DTSTART")).toBe("20260102T090000Z");
		expect(due(startOnly)).toBeUndefined();

		const dueOnly = advanced(vtodo("DUE:20260101T090000Z", "RRULE:FREQ=DAILY"), "2026-01-01T00:00:00Z");
		expect(due(dueOnly)).toBe("20260102T090000Z");
		expect(prop(dueOnly, "DTSTART")).toBeUndefined();
	});

	test("カレンダー表示用の日付(X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR)は前進で外す", () => {
		const next = advanced(vtodo("DTSTART;VALUE=DATE:20260713", "DUE;VALUE=DATE:20260713", "RRULE:FREQ=DAILY",
			"X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR:20260710T000000Z"));
		expect(prop(next, "X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR")).toBeUndefined();
	});

	test("RDATE を持つ反復は unsupported(COUNT=1 でも追加日が残りうる)", () => {
		for (const rrule of ["RRULE:FREQ=DAILY", "RRULE:FREQ=DAILY;COUNT=1"]) {
			const master = vtodo("DTSTART;VALUE=DATE:20260713", "DUE;VALUE=DATE:20260713", rrule, "RDATE;VALUE=DATE:20260801");
			expect(advance(master).kind).toBe("unsupported");
		}
	});

	test("RRULE が2つある反復は unsupported", () => {
		const master = vtodo("DTSTART;VALUE=DATE:20260713", "DUE;VALUE=DATE:20260713", "RRULE:FREQ=WEEKLY", "RRULE:FREQ=DAILY;COUNT=1");
		expect(advance(master).kind).toBe("unsupported");
	});

	test.each([
		["DTSTART;VALUE=DATE:20260713", "DUE:20260713T100000Z"],
		["DTSTART:20260713T100000Z", "DUE;VALUE=DATE:20260713"],
	])("DTSTART と DUE の値型が違う反復は unsupported(%s / %s)", (start, end) => {
		for (const rrule of ["RRULE:FREQ=DAILY", "RRULE:FREQ=DAILY;COUNT=1"]) {
			expect(advance(vtodo(start, end, rrule)).kind).toBe("unsupported");
		}
	});

	test.each(["FREQ=HOURLY", "FREQ=MINUTELY", "FREQ=SECONDLY"])("終日の %s は unsupported", (rrule) => {
		expect(advance(vtodo("DTSTART;VALUE=DATE:20260713", "DUE;VALUE=DATE:20260713", `RRULE:${rrule}`)).kind).toBe("unsupported");
	});

	test.each([
		"FREQ=WEEKLY;BYMONTHDAY=13",
		"FREQ=WEEKLY;BYYEARDAY=194",
		"FREQ=DAILY;BYYEARDAY=194",
		"FREQ=MONTHLY;BYYEARDAY=194",
		"FREQ=MONTHLY;BYWEEKNO=1",
	])("§3.3.10 が MUST NOT とする組(%s)は unsupported", (rrule) => {
		expect(advance(vtodo("DTSTART:20260713T090000Z", "DUE:20260713T090000Z", `RRULE:${rrule}`)).kind).toBe("unsupported");
	});

	// ical.js は計算できずに例外を投げていたが、§3.3.10 は禁じていない。
	test.each([
		["FREQ=HOURLY;BYYEARDAY=194", "20260713T120000Z"],
		["FREQ=YEARLY;BYYEARDAY=1;BYMONTH=1", "20270101T090000Z"],
		["FREQ=YEARLY;BYWEEKNO=1;BYMONTHDAY=1", "20290101T090000Z"],
	])("%s は次の回へ進む", (rrule, expected) => {
		const next = advanced(vtodo("DTSTART:20260713T090000Z", "DUE:20260713T090000Z", `RRULE:${rrule}`), "2026-07-13T11:00:00Z");
		expect(due(next)).toBe(expected);
	});

	test.each(["FREQ=MONTHLY;BYDAY=6MO", "FREQ=MONTHLY;BYDAY=5MO;BYMONTHDAY=1", "FREQ=YEARLY;BYDAY=60MO"])(
		"次の回が永遠に来ない規則(%s)は、今回が最後の回", (rrule) => {
			expect(advance(vtodo("DTSTART:20260713T090000Z", "DUE:20260713T090000Z", `RRULE:${rrule}`)).kind).toBe("last");
		},
	);

	test("ACTION:NONE の「通知なし」の印は、前進で動かさない", () => {
		const next = advanced(
			vtodo("DTSTART:20260713T090000Z", "DUE:20260713T090000Z", "RRULE:FREQ=DAILY",
				"BEGIN:VALARM", "ACTION:NONE", "TRIGGER;VALUE=DATE-TIME:19760401T005545Z", "END:VALARM",
				"BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder", "TRIGGER;VALUE=DATE-TIME:20260713T090000Z", "END:VALARM"),
		);
		expect(next.components.map((alarm) => prop(alarm, "TRIGGER"))).toEqual(["19760401T005545Z", "20260714T090000Z"]);
	});

	test("起点(DTSTART も DUE も)が無い反復は unsupported", () => {
		expect(advance(vtodo("RRULE:FREQ=DAILY")).kind).toBe("unsupported");
	});

	test("長く期限を過ぎた毎日の反復は読み飛ばして次の回を見つける", () => {
		const next = advanced(vtodo("DTSTART;VALUE=DATE:19000101", "DUE;VALUE=DATE:19000101", "RRULE:FREQ=DAILY"));
		expect(due(next)).toBe("20260713");
	});

	// 2026-12-27: ical.js は平年の 3/1 へ進めていた。
	test("2/29 の毎年は、次のうるう年へ進む", () => {
		const next = advanced(vtodo("DTSTART;VALUE=DATE:20240229", "DUE;VALUE=DATE:20240229", "RRULE:FREQ=YEARLY;BYMONTH=2"));
		expect(due(next)).toBe("20280229");
	});

	test("来る日のない反復は、計算が終わって最後の回になる", () => {
		const never = vtodo("DTSTART;VALUE=DATE:20260101", "DUE;VALUE=DATE:20260101", "RRULE:FREQ=DAILY;BYMONTH=2;BYMONTHDAY=30");
		expect(advance(never).kind).toBe("last");
	});

	test("夏時間の始まりで飛ばされる時刻の回には進まない", () => {
		const tz = "TZID=America/New_York";
		const master = vtodo(`DTSTART;${tz}:20260307T023000`, `DUE;${tz}:20260307T023000`, "RRULE:FREQ=DAILY;COUNT=5");
		const next = advanced(master, "2026-03-07T12:00:00Z");
		expect(due(next)).toBe("20260309T023000");
		// COUNT は完了1回につき1だけ減らす(飛ばした回の分は減らさない)。
		expect(rruleRaw(next)).toBe("FREQ=DAILY;COUNT=4");
	});

	test("走査の上限を超える反復は、最後の回とみなさず unsupported", () => {
		const master = vtodo("DTSTART:19900101T000000Z", "DUE:19900101T000000Z", "RRULE:FREQ=HOURLY");
		expect(advance(master).kind).toBe("unsupported");
		// とうに UNTIL を過ぎた反復は、上限まで回らずに「最後の回」になる。
		const ended = vtodo("DTSTART:19900101T000000Z", "DUE:19900101T000000Z", "RRULE:FREQ=HOURLY;UNTIL=19900102T000000Z");
		expect(advance(ended).kind).toBe("last");
	});

	test("純関数性: 入力 Component は変更されない", () => {
		const master = masterVTodoComponent();
		const before = serialize({ name: "VCALENDAR", properties: [], components: [master] });
		advance(master);
		const after = serialize({ name: "VCALENDAR", properties: [], components: [master] });
		expect(after).toBe(before);
	});

	test("zoneResolverFor 経由(実際の VTIMEZONE 解決)でも同じ結果になる", () => {
		const cal = ICalendarObject.fromComponent(parse(MASTER_ICS));
		const result = advanceMasterToNextOccurrence(cal.todos()[0]!.raw, iterator, {
			zoneOf: zoneResolverFor(cal),
			floatingTimeZone: "UTC",
			nowMillis: Date.parse(FIXTURE_NOW),
		});
		if (result.kind !== "advanced") throw new Error("expected advanced");
		expect(due(result.vtodo)).toBe("20260718T211000");
	});

	// -----------------------------------------------------------------------
	// VALARM 絶対トリガーの前進(2026-07-13 追加。本番 D1 実機検証 V3 で判明した欠落の回帰防止)
	// -----------------------------------------------------------------------
	// 本番実測値(CAP-RRULE2・FREQ=DAILY): DTSTART が 20260713T010000+09:00 → 20260714T010000+09:00
	// へ前進したとき、VALARM の絶対トリガーは 20260712T160000Z → 20260713T160000Z へ、
	// ちょうど DTSTART と同じ絶対時間差(+86400秒)だけ前進していた。この節はその実測値を
	// 固定値として貼る回帰テスト(実運用の本番 D1 から採取した値そのもの)。
	describe("VALARM 絶対トリガーの前進", () => {
		function triggerValue(component: Component, alarmIndex = 0): string | undefined {
			const alarm = VTodo.fromComponent(component).alarms()[alarmIndex];
			return alarm?.raw.properties.find((p) => p.name === "TRIGGER")?.value;
		}

		test("絶対トリガー(VALUE=DATE-TIME)は DTSTART と同じ絶対時間差で前進する(本番 D1 実測値)", () => {
			const ics = [
				"BEGIN:VCALENDAR",
				"VERSION:2.0",
				"PRODID:-//Test//Test//EN",
				"BEGIN:VTODO",
				"UID:absolute-trigger-test",
				"DTSTAMP:20260101T000000Z",
				"DTSTART;TZID=Asia/Tokyo:20260713T010000",
				"DUE;TZID=Asia/Tokyo:20260713T010000",
				"RRULE:FREQ=DAILY",
				"STATUS:NEEDS-ACTION",
				"BEGIN:VALARM",
				"ACTION:DISPLAY",
				"DESCRIPTION:Reminder",
				"TRIGGER;VALUE=DATE-TIME:20260712T160000Z",
				"END:VALARM",
				"END:VTODO",
				"END:VCALENDAR",
			].join("\r\n");
			const cal = ICalendarObject.fromComponent(parse(ics));
			const master = cal.todos()[0]!.raw;

			const result = advance(master);
			if (result.kind !== "advanced") throw new Error("expected advanced");
			expect(
				VTodo.fromComponent(result.vtodo).raw.properties.find((p) => p.name === "DTSTART")?.value,
			).toBe("20260714T010000");
			expect(triggerValue(result.vtodo)).toBe("20260713T160000Z");
		});

		test("後で知らせる通知(RFC 9074 §7)は、次の回にも控えにも残さない", () => {
			const master = vtodo("DTSTART;TZID=Asia/Tokyo:20260713T010000", "DUE;TZID=Asia/Tokyo:20260713T010000",
				"RRULE:FREQ=DAILY", "BEGIN:VALARM", "ACTION:DISPLAY", "UID:o", "TRIGGER;VALUE=DATE-TIME:20260712T160000Z", "ACKNOWLEDGED:20260712T160100Z", "END:VALARM",
				"BEGIN:VALARM", "ACTION:DISPLAY", "UID:r", "TRIGGER:-PT15M", "ACKNOWLEDGED:20260712T160100Z", "END:VALARM",
				"BEGIN:VALARM", "ACTION:DISPLAY", "UID:s", "RELATED-TO;RELTYPE=SNOOZE:o", "TRIGGER;VALUE=DATE-TIME:20260712T170000Z", "END:VALARM");
			const triggers = (c: Component) => VTodo.fromComponent(c).alarms().map((_, i) => triggerValue(c, i));
			expect(triggers(advanced(master, "2026-07-12T16:30:00Z"))).toEqual(["20260713T160000Z", "-PT15M"]);
			expect(serialize(advanced(master, "2026-07-12T16:30:00Z"))).not.toContain("ACKNOWLEDGED");
			expect(triggers(buildCompletionSnapshot(master, { uid: "r", nextAlarmUid: () => "n" }, NOW))).toEqual(["20260712T160000Z", "-PT15M"]);
		});

		test("期限切れで回を飛ばすと、絶対トリガーは飛ばした分もまとめて動く", () => {
			const master = vtodo("DTSTART;TZID=Asia/Tokyo:20260713T010000", "DUE;TZID=Asia/Tokyo:20260713T010000",
				"RRULE:FREQ=DAILY", "BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:Reminder",
				"TRIGGER;VALUE=DATE-TIME:20260712T160000Z", "END:VALARM");
			const next = advanced(master, "2026-07-20T00:00:00Z"); // 07-20 09:00 JST → 次は 07-21 01:00 JST。
			expect(due(next)).toBe("20260721T010000");
			expect(triggerValue(next)).toBe("20260720T160000Z");
		});

		test("相対トリガー(RELATED=START の DURATION)は前進で不変", () => {
			const ics = [
				"BEGIN:VCALENDAR",
				"VERSION:2.0",
				"PRODID:-//Test//Test//EN",
				"BEGIN:VTODO",
				"UID:relative-trigger-test",
				"DTSTAMP:20260101T000000Z",
				"DTSTART;TZID=Asia/Tokyo:20260713T010000",
				"DUE;TZID=Asia/Tokyo:20260713T010000",
				"RRULE:FREQ=DAILY",
				"STATUS:NEEDS-ACTION",
				"BEGIN:VALARM",
				"ACTION:DISPLAY",
				"DESCRIPTION:Reminder",
				"TRIGGER;RELATED=START:-PT15M",
				"END:VALARM",
				"END:VTODO",
				"END:VCALENDAR",
			].join("\r\n");
			const cal = ICalendarObject.fromComponent(parse(ics));
			const master = cal.todos()[0]!.raw;

			const result = advance(master);
			if (result.kind !== "advanced") throw new Error("expected advanced");
			expect(triggerValue(result.vtodo)).toBe("-PT15M");
		});

		test("位置アラーム(X-APPLE-PROXIMITY を持つ VALARM のダミー絶対トリガー)は前進で不変", () => {
			const ics = [
				"BEGIN:VCALENDAR",
				"VERSION:2.0",
				"PRODID:-//Test//Test//EN",
				"BEGIN:VTODO",
				"UID:proximity-trigger-test",
				"DTSTAMP:20260101T000000Z",
				"DTSTART;TZID=Asia/Tokyo:20260713T010000",
				"DUE;TZID=Asia/Tokyo:20260713T010000",
				"RRULE:FREQ=DAILY",
				"STATUS:NEEDS-ACTION",
				"BEGIN:VALARM",
				"ACTION:DISPLAY",
				"DESCRIPTION:Reminder",
				"TRIGGER;VALUE=DATE-TIME:19760401T005545Z",
				"X-APPLE-PROXIMITY:LEAVE",
				"END:VALARM",
				"END:VTODO",
				"END:VCALENDAR",
			].join("\r\n");
			const cal = ICalendarObject.fromComponent(parse(ics));
			const master = cal.todos()[0]!.raw;

			const result = advance(master);
			if (result.kind !== "advanced") throw new Error("expected advanced");
			expect(triggerValue(result.vtodo)).toBe("19760401T005545Z");

			// 期限切れで何回分飛ばしても、位置アラームは動かさない。
			const skipped = advance(master, "2026-07-20T00:00:00Z");
			if (skipped.kind !== "advanced") throw new Error("expected advanced");
			expect(triggerValue(skipped.vtodo)).toBe("19760401T005545Z");
		});

		// -------------------------------------------------------------------
		// 週末反復(BYDAY=SU,SA)の不揃い間隔での VALARM 前進(2026-07-13 追加)
		// -------------------------------------------------------------------
		// 【何を裏取りしたいか】上の「本番 D1 実測値」テストは FREQ=DAILY(常に +86400秒の等間隔)
		// なので、triggerShiftMs = nextEpoch - currentEpoch が「たまたま固定 +1日と一致した」
		// だけでも green になってしまう懸念がある(固定 +N ミリ秒を足すだけの実装でもこのテストは
		// 通ってしまう)。vtodo-recurring-master.ics の RRULE(FREQ=WEEKLY;BYDAY=SU,SA)は
		// 「日曜の次は6日後の土曜、土曜の次は1日後の日曜」という不揃いな実 occurrence 間隔を持つ。
		// この fixture で VALARM が「固定 +7日」ではなく「iterator が返す実際の occurrence 間隔」
		// (6日→1日)ぶん前進することを固定値で確認すれば、triggerShiftMs が RRULE 展開結果
		// (nextEpoch/currentEpoch)に正しく連動していることの証拠になる。
		test("週末反復(BYDAY=SU,SA)で VALARM が不揃いな実 occurrence 間隔(6日→1日)ぶん前進する", () => {
			const master = masterVTodoComponent();
			expect(triggerValue(master)).toBe("20260712T121000Z"); // fixture 初期値(07-12 日曜 12:10Z)。

			// 1回目: 07-12(日)→ 次の occurrence は6日後の07-18(土)。固定+7日なら 07-19 になるはずだが
			// 実際は6日後の07-18になる(BYDAY=SU,SA の実展開どおり)。VALARM も同じ+6日で前進する。
			const r1 = advance(master);
			if (r1.kind !== "advanced") throw new Error("expected advanced");
			expect(
				VTodo.fromComponent(r1.vtodo).raw.properties.find((p) => p.name === "DTSTART")?.value,
			).toBe("20260718T211000");
			expect(triggerValue(r1.vtodo)).toBe("20260718T121000Z"); // 07-12T12:10Z + 6日。

			// 2回目: 07-18(土)→ 次の occurrence は1日後の07-19(日)。固定+7日ではなく実間隔(1日)で
			// 前進することを確認する(1回目の6日と非対称であることが RRULE 解釈が効いている証拠)。
			const r2 = advance(r1.vtodo);
			if (r2.kind !== "advanced") throw new Error("expected advanced");
			expect(
				VTodo.fromComponent(r2.vtodo).raw.properties.find((p) => p.name === "DTSTART")?.value,
			).toBe("20260719T211000");
			expect(triggerValue(r2.vtodo)).toBe("20260719T121000Z"); // 07-18T12:10Z + 1日。
		});

		test("VALARM が無いマスターの前進は従来どおり動く(回帰)", () => {
			const noDueIcs = [
				"BEGIN:VCALENDAR",
				"VERSION:2.0",
				"PRODID:-//Test//Test//EN",
				"BEGIN:VTODO",
				"UID:no-alarm-test",
				"DTSTAMP:20260101T000000Z",
				"DTSTART:20260101T090000Z",
				"RRULE:FREQ=DAILY;COUNT=2",
				"STATUS:NEEDS-ACTION",
				"END:VTODO",
				"END:VCALENDAR",
			].join("\r\n");
			const cal = ICalendarObject.fromComponent(parse(noDueIcs));
			const master = cal.todos()[0]!.raw;
			const result = advance(master, "2026-01-01T00:00:00Z");
			if (result.kind !== "advanced") throw new Error("expected advanced");
			expect(VTodo.fromComponent(result.vtodo).alarms()).toHaveLength(0);
		});
	});
});
