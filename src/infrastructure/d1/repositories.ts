// =============================================================================
// D1 repositories — application ポートの Cloudflare D1 アダプタ
// =============================================================================
// SQL 行をドメイン集約へ復元する処理はこの層に閉じ込める。presentation/application は
// D1Database やテーブル名を知らず、テストでは同じポートをインメモリ実装へ差し替えられる。

import {
	AppleColor,
	CalendarCollection,
	CalendarObjectResource,
	Principal,
	SyncChange,
	SyncToken,
	collectionId,
	isComponentKind,
	principalPath,
	resourceUri,
	type CollectionId,
	type ComponentKind,
	type PrincipalPath,
	type PrincipalRef,
	type ResourceUri,
} from "../../domain/caldav";
import type { OccurrenceBounds } from "../../domain/ical/recurrence";
import {
	ConcurrencyConflictError,
	type CalendarCollectionRepository,
	type CalendarObjectResourceRepository,
	type CollectionUnitOfWork,
	type DeletedObject,
	type PrincipalRepository,
	type ResourceWritePrecondition,
} from "../../application/ports";

interface CollectionRow {
	owner: string;
	id: string;
	display_name: string;
	supported_components: string | null;
	color: string | null;
	order_number: number | null;
	sync_counter: number;
}

interface ChangeRow {
	uri: string;
	kind: "created" | "modified" | "deleted";
	token: number;
}

interface ResourceRow {
	uri: string;
	ics: string;
}

function parseSupported(raw: string | null): readonly ComponentKind[] | undefined {
	if (raw === null) return undefined;
	const parsed: unknown = JSON.parse(raw);
	// 2026-07-14 回帰修正: 以前は "VEVENT" | "VTODO" をこの関数内でハードコード列挙しており、
	// J-1/J-2 で VJOURNAL が domain の COMPONENT_KINDS に追加された後もここだけ取り残されていた。
	// その結果 VJOURNAL コレクションを MKCALENDAR で作ると次回 hydrate 時にここで throw → 500 に
	// なる回帰を踏んだ(R-1)。許容集合の二重管理が原因なので、domain の isComponentKind を
	// 唯一の判定源として参照する形に直す(infrastructure→domain の依存方向は規約どおり)。
	if (!Array.isArray(parsed) || parsed.some((v) => typeof v !== "string" || !isComponentKind(v))) {
		throw new Error("D1 contains invalid supported_components");
	}
	return parsed as ComponentKind[];
}

async function hydrateCollection(db: D1Database, row: CollectionRow): Promise<CalendarCollection> {
	const changes = await db.prepare(
		`SELECT uri, kind, token FROM sync_changes
		 WHERE owner = ? AND collection_id = ? ORDER BY token`,
	).bind(row.owner, row.id).all<ChangeRow>();

	return new CalendarCollection({
		id: collectionId(row.id),
		owner: principalPath(row.owner),
		displayName: row.display_name,
		supportedComponents: parseSupported(row.supported_components),
		color: row.color === null ? undefined : AppleColor.parse(row.color),
		order: row.order_number ?? undefined,
		syncCounter: SyncToken.of(row.sync_counter),
		changeLog: changes.results.map(
			(ch) => new SyncChange(resourceUri(ch.uri), ch.kind, SyncToken.of(ch.token)),
		),
	});
}

async function hydrateResource(row: ResourceRow): Promise<CalendarObjectResource> {
	// ETag/UID/kind は ICS から決定的に再導出する。DB列は検索・一意制約用であり、集約の
	// source of truth はロスレスに保存した ICS 本文である。
	return CalendarObjectResource.fromIcs(resourceUri(row.uri), row.ics);
}

export class D1PrincipalRepository implements PrincipalRepository {
	constructor(private readonly db: D1Database) {}

	async findByPath(path: PrincipalPath): Promise<Principal | null> {
		const row = await this.db.prepare(
			"SELECT principal_path, calendar_home_set FROM principals WHERE principal_path = ?",
		).bind(path).first<{ principal_path: string; calendar_home_set: string }>();
		return row ? Principal.create(row.principal_path, row.calendar_home_set) : null;
	}

	async save(principal: Principal): Promise<void> {
		await this.db.prepare(
			`INSERT INTO principals(principal_path, calendar_home_set) VALUES (?, ?)
			 ON CONFLICT(principal_path) DO UPDATE SET calendar_home_set = excluded.calendar_home_set`,
		).bind(principal.principalPath, principal.calendarHomeSet).run();
	}
}

export class D1CalendarCollectionRepository implements CalendarCollectionRepository {
	constructor(private readonly db: D1Database) {}

	async findAllByOwner(owner: PrincipalRef): Promise<CalendarCollection[]> {
		const rows = await this.db.prepare(
			"SELECT * FROM calendar_collections WHERE owner = ? ORDER BY order_number, id",
		).bind(owner).all<CollectionRow>();
		return Promise.all(rows.results.map((row) => hydrateCollection(this.db, row)));
	}

	async findById(owner: PrincipalRef, id: CollectionId): Promise<CalendarCollection | null> {
		const row = await this.db.prepare(
			"SELECT * FROM calendar_collections WHERE owner = ? AND id = ?",
		).bind(owner, id).first<CollectionRow>();
		return row ? hydrateCollection(this.db, row) : null;
	}

	async save(collection: CalendarCollection): Promise<void> {
		await this.db.prepare(
			`INSERT INTO calendar_collections
			 (owner, id, display_name, supported_components, color, order_number, sync_counter)
			 VALUES (?, ?, ?, ?, ?, ?, ?)
			 ON CONFLICT(owner, id) DO UPDATE SET
			 display_name=excluded.display_name,
			 supported_components=excluded.supported_components,
			 color=excluded.color,
			 order_number=excluded.order_number,
			 sync_counter=excluded.sync_counter`,
		).bind(
			collection.owner,
			collection.id,
			collection.displayName,
			collection.supportedComponents === undefined
				? null
				: JSON.stringify(collection.supportedComponents),
			collection.color?.toString() ?? null,
			collection.order ?? null,
			collection.syncToken.counter,
		).run();
	}

	async delete(owner: PrincipalRef, id: CollectionId): Promise<void> {
		await this.db.prepare(
			"DELETE FROM calendar_collections WHERE owner = ? AND id = ?",
		).bind(owner, id).run();
	}
}

export class D1CalendarObjectResourceRepository implements CalendarObjectResourceRepository {
	constructor(private readonly db: D1Database) {}

	// R2(ソフトデリート): 全 DAV/MCP 読み取り経路は `deleted_at IS NULL` を一貫適用する。
	// これで soft-delete 済み URI は GET/PROPFIND から 404・listing/REPORT から不可視になり
	// (RFC 4918 §9.6 の「URI→リソースのマッピング除去」= データ破棄ではない、を満たす)、
	// findUriByUid が生存行のみを見るので「同 UID の再作成」「restore の UID 衝突判定」が
	// 正しく tombstone を無視する(docs/modeling/15 §A-3 R2・ports コメント)。
	async findAllInCollection(owner: PrincipalRef, id: CollectionId): Promise<CalendarObjectResource[]> {
		const rows = await this.db.prepare(
			"SELECT uri, ics FROM calendar_objects WHERE owner = ? AND collection_id = ? AND deleted_at IS NULL ORDER BY uri",
		).bind(owner, id).all<ResourceRow>();
		return Promise.all(rows.results.map(hydrateResource));
	}

	async findByUri(owner: PrincipalRef, id: CollectionId, uri: ResourceUri): Promise<CalendarObjectResource | null> {
		const row = await this.db.prepare(
			"SELECT uri, ics FROM calendar_objects WHERE owner = ? AND collection_id = ? AND uri = ? AND deleted_at IS NULL",
		).bind(owner, id, uri).first<ResourceRow>();
		return row ? hydrateResource(row) : null;
	}

	async findManyByUri(owner: PrincipalRef, id: CollectionId, uris: ResourceUri[]): Promise<CalendarObjectResource[]> {
		if (uris.length === 0) return [];
		const placeholders = uris.map(() => "?").join(",");
		const rows = await this.db.prepare(
			`SELECT uri, ics FROM calendar_objects
			 WHERE owner = ? AND collection_id = ? AND uri IN (${placeholders}) AND deleted_at IS NULL`,
		).bind(owner, id, ...uris).all<ResourceRow>();
		return Promise.all(rows.results.map(hydrateResource));
	}

	async findUriByUid(owner: PrincipalRef, id: CollectionId, uid: string): Promise<ResourceUri | null> {
		// 生存行のみを見る(deleted_at IS NULL)。これが「soft-delete 後の同 UID 再作成が
		// no-uid-conflict に引っかからない」ことと「restore の UID 衝突判定が tombstone を無視して
		// 現に生きている衝突相手だけを返す」ことの両方を担保する。partial unique index
		// (calendar_objects_uid_live)とも整合する。
		const row = await this.db.prepare(
			"SELECT uri FROM calendar_objects WHERE owner = ? AND collection_id = ? AND uid = ? AND deleted_at IS NULL",
		).bind(owner, id, uid).first<{ uri: string }>();
		return row ? resourceUri(row.uri) : null;
	}

	async getUidAtUri(owner: PrincipalRef, id: CollectionId, uri: ResourceUri): Promise<string | null> {
		const row = await this.db.prepare(
			"SELECT uid FROM calendar_objects WHERE owner = ? AND collection_id = ? AND uri = ? AND deleted_at IS NULL",
		).bind(owner, id, uri).first<{ uid: string }>();
		return row?.uid ?? null;
	}

	/**
	 * G-3: time-range フィルタ向けの粗い絞り込み。migrations/0002 の索引列を使う。
	 * NULL(未索引/期間概念なし)は常に候補に含める(=絞り込まれない)。ポートの契約どおり
	 * 「取りこぼしはしないが多少多く返してよい」ので、ここでは正確なオーバーラップまでは
	 * 見ない(呼び出し側 CalendarQuery が expandRecurrenceSet で最終判定する)。
	 */
	async findInCollectionByTimeRange(
		owner: PrincipalRef,
		id: CollectionId,
		componentKind: ComponentKind,
		rangeStartMillis: number,
		rangeEndMillis: number,
	): Promise<CalendarObjectResource[]> {
		const rows = await this.db.prepare(
			`SELECT uri, ics FROM calendar_objects
			 WHERE owner = ? AND collection_id = ? AND component_kind = ? AND deleted_at IS NULL
			 AND (last_occurrence IS NULL OR last_occurrence > ?)
			 AND (first_occurrence IS NULL OR first_occurrence < ?)
			 ORDER BY uri`,
		).bind(owner, id, componentKind, rangeStartMillis, rangeEndMillis).all<ResourceRow>();
		return Promise.all(rows.results.map(hydrateResource));
	}

	/**
	 * E-1 レイテンシ改善(2026-07-14): ListTodos 向けの VTODO 限定取得。
	 * ports/index.ts のコメントどおり、STATUS(完了状態)列が無いのでここでは component_kind
	 * だけを SQL 側で絞る(完了状態は呼び出し側 UC がメモリで判定する)。
	 *
	 * 【索引が効くか】calendar_objects の PRIMARY KEY は (owner, collection_id, uri) なので
	 * owner+collection_id の等値条件だけで対象行はすでに B-tree 上で連続範囲に絞られている
	 * (findAllInCollection と同じ土台)。そこに component_kind = ? を additional filter として
	 * 掛けても、絞り込み対象の行数自体は PK 検索の時点で「そのコレクション内の行」まで
	 * 減っているため、component_kind 専用の複合索引を新設するほどの効果は見込みにくい
	 * (calendar_objects_time_range 索引のような owner/collection_id 以降の追加列と違い、
	 * component_kind は等値条件1つだけなのでフルスキャンでも対象行数は小さい)。よって今回は
	 * 新規索引を追加せず、既存 PK の範囲内で WHERE 句フィルタするだけに留める。
	 * 転送量削減(VEVENT/VJOURNAL の ICS 本文を D1→Worker 間で運ばない)が主目的。
	 */
	async findVTodosInCollection(owner: PrincipalRef, id: CollectionId): Promise<CalendarObjectResource[]> {
		const rows = await this.db.prepare(
			"SELECT uri, ics FROM calendar_objects WHERE owner = ? AND collection_id = ? AND component_kind = 'VTODO' AND deleted_at IS NULL ORDER BY uri",
		).bind(owner, id).all<ResourceRow>();
		return Promise.all(rows.results.map(hydrateResource));
	}

	/**
	 * K3(2026-07-23): findVTodosInCollection の owner 横断版(ports/index.ts のコメント参照)。
	 * time-range 判定を持たない点だけが findByOwnerTimeRange と違う — WHERE に
	 * last_occurrence/first_occurrence の比較を含めないので、bounds 計算の有無に関わらず
	 * owner 配下の VTODO を漏れなく返す(K3 は「切替のたびに最新を取り直さない」代わりに
	 * 初回で全件を確実に取り切る必要があるため、粗い time-range フィルタすら挟まない)。
	 */
	async findVTodosByOwner(
		owner: PrincipalRef,
		collectionIds?: readonly CollectionId[],
	): Promise<{ collectionId: CollectionId; resource: CalendarObjectResource }[]> {
		if (collectionIds !== undefined && collectionIds.length === 0) return [];
		const inClause =
			collectionIds !== undefined
				? ` AND collection_id IN (${collectionIds.map(() => "?").join(",")})`
				: "";
		const stmt = this.db.prepare(
			`SELECT collection_id, uri, ics FROM calendar_objects
			 WHERE owner = ? AND component_kind = 'VTODO' AND deleted_at IS NULL${inClause}
			 ORDER BY collection_id, uri`,
		).bind(owner, ...(collectionIds ?? []));
		const rows = await stmt.all<ResourceRow & { collection_id: string }>();
		return Promise.all(
			rows.results.map(async (row) => ({
				collectionId: collectionId(row.collection_id),
				resource: await hydrateResource(row),
			})),
		);
	}

	/**
	 * レイテンシ案2(2026-07-22): owner 配下の time-range 一致リソースを、collection_id 付きで
	 * 1 クエリ取得する。findInCollectionByTimeRange の WHERE を「collection_id 等値」から
	 * 「owner 等値 + (任意) collection_id IN(...)」に緩めただけで、time-range 部分は同一。
	 *
	 * 【索引が効くか】migrations/0002 の calendar_objects_time_range は
	 * (owner, collection_id, component_kind, last_occurrence, first_occurrence) を想定した複合索引。
	 * 全横断(collection_id 条件なし)でも先頭 owner + component_kind の等値でプレフィックスが効く
	 * (collection_id を飛ばすと last/first_occurrence は範囲索引としては使えないが、owner スコープ内の
	 * 行数は現実 ~数千未満なのでスキャンは軽い。旧経路の N 往復を 1 往復に畳む効果が支配的)。
	 *
	 * 【IN 句プレースホルダ上限】D1/SQLite の bound parameter 上限は 999。collectionIds は
	 * calendarIds 指定(UI の表示フィルタ)由来で現実 ~7 件程度なので上限に触れない。将来
	 * 数百コレクションを一度に指定する需要が出たら分割 IN が要るが、今は YAGNI(コメントで明示)。
	 */
	async findByOwnerTimeRange(
		owner: PrincipalRef,
		componentKind: ComponentKind,
		rangeStartMillis: number,
		rangeEndMillis: number,
		collectionIds?: readonly CollectionId[],
	): Promise<{ collectionId: CollectionId; resource: CalendarObjectResource }[]> {
		// 空配列は「どのコレクションにもマッチしない」= 空結果(ports の契約)。全横断(undefined)と
		// 区別してここで早期 return する(SQL に `IN ()` を書くと SQLite で構文エラーになるため)。
		if (collectionIds !== undefined && collectionIds.length === 0) return [];

		// collectionIds 指定時のみ IN 句を追加する。undefined(全横断)なら collection_id 条件を付けない。
		const inClause =
			collectionIds !== undefined
				? ` AND collection_id IN (${collectionIds.map(() => "?").join(",")})`
				: "";
		const stmt = this.db.prepare(
			`SELECT collection_id, uri, ics FROM calendar_objects
			 WHERE owner = ? AND component_kind = ? AND deleted_at IS NULL
			 AND (last_occurrence IS NULL OR last_occurrence > ?)
			 AND (first_occurrence IS NULL OR first_occurrence < ?)${inClause}
			 ORDER BY collection_id, uri`,
		).bind(
			owner,
			componentKind,
			rangeStartMillis,
			rangeEndMillis,
			...(collectionIds ?? []),
		);
		const rows = await stmt.all<ResourceRow & { collection_id: string }>();
		return Promise.all(
			rows.results.map(async (row) => ({
				collectionId: collectionId(row.collection_id),
				resource: await hydrateResource(row),
			})),
		);
	}

	// ---------------------------------------------------------------------------
	// R2: ソフトデリート済み行(ゴミ箱)の読み取り + 物理 purge
	// ---------------------------------------------------------------------------

	/**
	 * R2 list-deleted: owner 配下の soft-delete 済み行を deleted_at 降順(最近消したものが先頭)で返す。
	 * calendar_objects_deleted 索引(owner, deleted_at)が効く。行ごとに collectionId と deletedAt を
	 * 添えて返す(MCP list-deleted ツールが uri/uid/summary/deleted_at/calendarId を組む土台)。
	 */
	async listDeleted(owner: PrincipalRef): Promise<DeletedObject[]> {
		const rows = await this.db.prepare(
			`SELECT collection_id, uri, ics, deleted_at FROM calendar_objects
			 WHERE owner = ? AND deleted_at IS NOT NULL
			 ORDER BY deleted_at DESC, collection_id, uri`,
		).bind(owner).all<ResourceRow & { collection_id: string; deleted_at: number }>();
		return Promise.all(
			rows.results.map(async (row) => ({
				collectionId: collectionId(row.collection_id),
				resource: await hydrateResource(row),
				deletedAtMillis: row.deleted_at,
			})),
		);
	}

	/**
	 * R2 restore: 復元対象を「削除済み行のみ」から uri で1件引く(restore-deleted の入力 uri は
	 * list-deleted が返した現在の uri。ゴースト rename 後の退避 uri かもしれない)。生存行は返さない
	 * (findByUri が生存行専用なのと対称の tombstone 専用アクセサ)。
	 */
	async findDeletedByUri(owner: PrincipalRef, id: CollectionId, uri: ResourceUri): Promise<CalendarObjectResource | null> {
		const row = await this.db.prepare(
			"SELECT uri, ics FROM calendar_objects WHERE owner = ? AND collection_id = ? AND uri = ? AND deleted_at IS NOT NULL",
		).bind(owner, id, uri).first<ResourceRow>();
		return row ? hydrateResource(row) : null;
	}

	/**
	 * R2 物理 purge(30日 TTL): deleted_at < cutoff の tombstone を物理 DELETE する。
	 *
	 * 【sync_changes を書かない理由(仕様 #7・6578 上の正当性)】soft-delete した時点で既に
	 * sync_changes に 'deleted' を記録済みで、iOS はその時点でリソースが消えたと認識している。
	 * purge は「もう誰の目にも触れないゴミ箱の中身を実際に消す」だけの掃除であり、クライアントから
	 * 見た状態は soft-delete 時点から一切変わらない。よって新たな変更ログは不要(むしろ書くと
	 * 「既に消えたものをもう一度消した」という無意味な token 消費になる)。
	 *
	 * 【定期実行】src/index.ts の scheduled ハンドラから呼び出す。
	 * cron 時刻は wrangler.jsonc、30日保持の cutoff は呼び出し側が所有する。
	 *
	 * @param cutoffMillis これより前(<)に削除された行を消す。呼び出し側が now - 30日 を渡す想定。
	 * @returns 物理削除した行数。
	 */
	async purgeDeletedBefore(cutoffMillis: number): Promise<number> {
		const res = await this.db.prepare(
			"DELETE FROM calendar_objects WHERE deleted_at IS NOT NULL AND deleted_at < ?",
		).bind(cutoffMillis).run();
		return res.meta.changes ?? 0;
	}
}

/**
 * 一時障害で書き込みを再試行する前の待ち時間(ms)。要素数 = 再試行の上限回数。
 * D1 の再起動や接続断は短時間で戻ることが多い一方、クライアントは応答を待っているので、
 * 合計を1秒前後(jitter 込みで最大 1.4 秒)に収める。
 */
const WRITE_RETRY_DELAYS_MS = [100, 200, 400];

/**
 * 再試行で直りうる D1 のエラーか。
 *
 * D1 はエラーコードを返さず文言でしか区別できない。以下は公式の「List of D1_ERRORs」で
 * "Retry the operation" とされているもの(developers.cloudflare.com/d1/observability/debug-d1/)。
 * 過負荷・CPU 超過・サイズ超過は、再試行すると悪化するか必ず再発するので含めない。
 */
function isTransientD1Error(error: unknown): boolean {
	const message = String(error);
	return [
		"Network connection lost",
		"Replica disconnected from primary",
		"Cannot resolve D1 DB due to transient issue",
		"DB storage caused object to be reset",
		"reset because its code was updated",
	].some((text) => message.includes(text));
}

/** 「このリソースの etag が、読んだときのまま」という書き込みの条件。 */
interface EtagGate {
	readonly uri: ResourceUri;
	readonly expectedEtag: string;
}

/**
 * EtagGate の SQL。bind は owner, collection_id, uri, etag の順。
 * 生存行だけを見る。以前は soft-delete 済みの行にも当たり、読んでから書くまでに削除されると、
 * 本体は書かれないのに counter と変更ログだけが進んでいた(replaceAndCreate では控えだけが残る)。
 */
const ETAG_GATE_SQL = `EXISTS (SELECT 1 FROM calendar_objects
	WHERE owner = ? AND collection_id = ? AND uri = ? AND etag = ? AND deleted_at IS NULL)`;

export class D1CollectionUnitOfWork implements CollectionUnitOfWork {
	/** @param sleep 再試行前の待ち。テストが実時間を待たずに済むよう差し替え可能にしている。 */
	constructor(
		private readonly db: D1Database,
		private readonly sleep: (ms: number) => Promise<void> = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
	) {}

	/**
	 * 書き込みメソッドが共有する batch 実行ヘルパー。基本は3文構成
	 * (①採番 UPDATE → ②sync_changes INSERT → ③object 側の書き込み)の後半2文は呼び出し側が
	 * 組み立て、ここでは実行と結果判定だけを共通化する。
	 *
	 * 【S-B (2026-07-16): R-7 のコレクション CAS を廃止した経緯】
	 * R-7 では①を `UPDATE ... SET sync_counter = :new WHERE ... AND sync_counter = :baseline`
	 * (hydrate 時点の baseline との比較 CAS)にしていたが、これは**別リソースへの並行書き込み
	 * まで 412 にする過剰ガード**だと実機で判明した(iOS の PUT・LLM の update-event・カードの
	 * 保存が別々のリソースでも重なると「変更を保存できません」— docs/modeling/12 §7.4)。
	 * RFC 6578 が要求するのは「sync-token(counter)が単調に進み後退しないこと」であって、
	 * 書き込みの CAS 比較粒度とは独立(コレクション CAS は 6578 由来でなく実装都合だった)。
	 * よって:
	 *   - 書き込みの競合検知は **リソース単位の ETag(If-Match/must-match)に一本化**する
	 *     (put-calendar-object.ts Step 3 が唯一の前提条件。412 の唯一の意図経路)。
	 *   - ①は baseline 条件なしの `SET sync_counter = sync_counter + 1`(アトミック
	 *     インクリメント)にする。単調増加はこれだけで保たれる(後退しない・6578 は無傷)。
	 *
	 * 【①の meta.changes === 0 判定を残す理由(意味は変わった)】
	 * baseline 廃止後、①が0行になるのは「calendar_collections の行そのものが無い」とき
	 * だけ(並行する MKCALENDAR 削除など極端なケース)。これは楽観ロック競合ではないが、
	 * ②③が親不在のまま書かれる(sync_changes の token サブクエリが NULL になる等)のを
	 * 成功として返してはいけないので、引き続き先頭要素を検査して throw する。
	 * ConcurrencyConflictError(→412)ではなく素の Error(→500)に倒す: クライアントに
	 * 「取得し直して再送」を促しても行が無ければ直らないため。
	 *
	 * 【②の制約違反 catch を残す理由(create 経路の TOCTOU + 最後の防波堤)】
	 * ②の token は「①でインクリメントした後の counter」を同一トランザクション内のサブクエリで
	 * 読むため、SQLite の書き込み直列化の下では PK (owner, collection_id, token) 衝突は
	 * 原理的に起きないはず。それでも catch を残すのは:
	 *   - S-B: create 経路(③が素の INSERT)で並行 create が先に入っていた場合、
	 *     calendar_objects の PK 制約違反がここに来る(= 同一 URI への TOCTOU create を検知)。
	 *   - D1 の実行モデルや将来の実装変更に余計な前提を置かない(R-7 で「偶発的な砦が生の 500 に
	 *     なっていた」反省の再発防止)。
	 * 【2026-12-24 修正: 競合に正規化するのは一意制約の違反だけ】以前は batch の全エラーを
	 * ConcurrencyConflictError にしていたため、D1 の接続断まで 412 になっていた。iOS は 412 で
	 * 全件同期を始め、未送信の変更をサーバーの内容で上書きする(docs/modeling/06「PUT が失敗した
	 * ときの挙動」)。競合でないものを 412 と言うと利用者の変更が消えるので、制約違反以外は
	 * 元のエラーのまま投げる(→500)。
	 * 一意制約の違反でここに来たら ConcurrencyConflictError(412)に正規化する — クライアントが再送すれば
	 * 直る種類の失敗として扱うのが 500 より安全。
	 *
	 * 【S-B: etagCas フラグで「0 行」の解釈を切り替える】
	 * - etagCas=false(create/overwrite 経路): ①②③はゲート無しなので、①が0行 = コレクション行
	 *   不在(競合ではなく構造異常)。素の Error(→500)に倒す — 再送しても直らないため。
	 * - etagCas=true(match 経路): ①②③すべてを expected etag の EXISTS/AND でゲートしている。
	 *   etag がずれていれば①②③とも0行 no-op になるので、**末尾③の 0 行**を見て
	 *   ConcurrencyConflictError(→412)に倒す(= 同一リソースの TOCTOU を DB 側で検知)。
	 *   ここでは①ではなく③を見る: match 経路で①が0行になるのは「行不在 or etag ずれ」の両方だが、
	 *   どちらも「取得し直して再送」で解ける競合なので、③の0行=競合の一本判定で足りる。
	 */
	private async tryWriteBatch(
		owner: PrincipalRef,
		id: CollectionId,
		statements: D1PreparedStatement[],
		etagCas: boolean,
	): Promise<void> {
		let results: D1Result[];
		try {
			results = await this.db.batch(statements);
		} catch (error) {
			// PK / uid の一意制約違反(上のコメント【②の制約違反 catch を残す理由】)。
			if (String(error).includes("UNIQUE constraint failed")) throw new ConcurrencyConflictError(owner, id);
			throw error;
		}
		if (etagCas) {
			// match 経路: 末尾③(object 書き込み)が0行 = expected etag とずれた = 競合。
			const objResult = results[results.length - 1];
			if (objResult?.meta.changes === 0) {
				throw new ConcurrencyConflictError(owner, id);
			}
		} else {
			// create/overwrite 経路: ①(先頭の採番 UPDATE)が0行 = コレクション行不在(構造異常)。
			const bumpResult = results[0];
			if (bumpResult?.meta.changes === 0) {
				throw new Error(
					`calendar_collections row missing during write: ${owner} / ${id} (was it deleted concurrently?)`,
				);
			}
		}
	}

	/**
	 * tryWriteBatch を、D1 の一時障害のときだけ再試行する。
	 *
	 * 【なぜサーバー側で吸収するか】iOS のリマインダーは PUT が一度失敗すると同じ変更を再送しない
	 * (docs/modeling/06)。D1 が自動で再試行するのは読み取り専用クエリだけで、書き込みは対象外。
	 *
	 * 【なぜ単純に繰り返さないか】接続断のエラーは「コミットされなかった」ことを意味しない。
	 * コミット済みの batch を繰り返すと、create は PK 違反、match は etag ずれになり、自分の書き込みを
	 * 他者との競合と誤認し、overwrite は token を余分に進める。
	 * そこで繰り返す前に、目的の状態に既になっているか(landed)を読んで確かめる。
	 *
	 * 【残る穴】overwrite がコミット後に切れ、再試行までの1秒ほどの間に他者が同じリソースを更新すると、
	 * landed では見分けられず他者の更新を上書きする。overwrite は元々「最後の書き込みが勝つ」指定なので
	 * 許容する。match / create はこの場合も競合になり、上書きしない。
	 *
	 * 【競合時にも landed を見る理由】切れた batch が、確認の読み取りより後にコミットされることが
	 * ありうる。再試行で初めて競合になった場合だけ、もう一度確かめる。初回の競合は本物なので見ない。
	 * 回数を使い切ったときも、最後の batch がコミット済みかもしれないので、諦める前に確かめる。
	 *
	 * 【ボツ案: 冪等キー列を足す】公式ドキュメントが勧める方法だが、ここではリソースの etag
	 * (内容のハッシュ)が「書きたかった状態か」を既に表しており、migration を増やす利点がない。
	 *
	 * @param landed 目的の状態になっていれば1行返す SELECT。
	 */
	private async executeWriteBatch(
		owner: PrincipalRef,
		id: CollectionId,
		statements: D1PreparedStatement[],
		etagCas: boolean,
		landed: D1PreparedStatement,
	): Promise<void> {
		for (let attempt = 0; ; attempt++) {
			try {
				// 初回は確認しない(正常系の往復を増やさない)。
				if (attempt > 0 && (await landed.first()) !== null) return;
				return await this.tryWriteBatch(owner, id, statements, etagCas);
			} catch (error) {
				const transient = isTransientD1Error(error);
				const delay = WRITE_RETRY_DELAYS_MS[attempt];
				if (!transient || delay === undefined) {
					const mayHaveLanded = transient || (attempt > 0 && error instanceof ConcurrencyConflictError);
					// この読み取りの失敗は握りつぶさない。結果が不明なまま競合(412)を返すと変更が消える。
					if (mayHaveLanded && (await landed.first()) !== null) return;
					throw error;
				}
				// 本文は利用者の予定なので出さない。障害の頻度を後から追える最小限だけを残す。
				console.warn(JSON.stringify({ event: "d1_write_retry", attempt: attempt + 1, message: String(error) }));
				// 同じ障害に遭った並行リクエストが揃って戻らないよう、最大2倍までずらす。
				await this.sleep(delay * (1 + Math.random()));
			}
		}
	}

	/** landed 用: uri の生存行が指定した etag(= 書きたかった内容)になっているか。 */
	private savedStatement(owner: PrincipalRef, id: CollectionId, resource: CalendarObjectResource): D1PreparedStatement {
		return this.db.prepare(
			"SELECT 1 FROM calendar_objects WHERE owner = ? AND collection_id = ? AND uri = ? AND etag = ? AND deleted_at IS NULL",
		).bind(owner, id, resource.uri, resource.etag.hex);
	}

	/**
	 * ①採番 UPDATE + ②sync_changes INSERT を組み立てる(書き込みメソッド共通)。
	 * gate があるときだけ、①②を「gate のリソースの etag が expectedEtag のまま」でゲートして
	 * 「etag がずれていたら counter を進めず変更ログも書かない」ようにする(③だけをガードすると
	 * batch は atomic でも 0 行は error でないため①②が commit されてしまい、counter だけ進んで
	 * ③が空振りする不整合が起きる。だから①②③を揃ってゲートする — tryWriteBatch のコメント)。
	 */
	private bumpAndLogStatements(
		owner: PrincipalRef,
		id: CollectionId,
		uri: ResourceUri,
		kind: string,
		gate?: EtagGate,
	): D1PreparedStatement[] {
		if (gate !== undefined) {
			return [
				this.db.prepare(
					`UPDATE calendar_collections SET sync_counter = sync_counter + 1
					 WHERE owner = ? AND id = ? AND ${ETAG_GATE_SQL}`,
				).bind(owner, id, owner, id, gate.uri, gate.expectedEtag),
				this.db.prepare(
					`INSERT INTO sync_changes(owner, collection_id, token, uri, kind)
					 SELECT owner, id, sync_counter, ?, ? FROM calendar_collections
					 WHERE owner = ? AND id = ? AND ${ETAG_GATE_SQL}`,
				).bind(uri, kind, owner, id, owner, id, gate.uri, gate.expectedEtag),
			];
		}
		// create / overwrite: ゲート無しのアトミックインクリメント + サブクエリ採番。
		// 別リソースへの並行書き込みが重なっても両方成功し、counter は +1 ずつ進む
		// (単調増加 = RFC 6578 のトークン後退なしを維持)。token をメモリ値でなく DB 側で
		// 採番する理由は下の②コメント参照。
		return [
			this.db.prepare(
				"UPDATE calendar_collections SET sync_counter = sync_counter + 1 WHERE owner = ? AND id = ?",
			).bind(owner, id),
			this.db.prepare(
				`INSERT INTO sync_changes(owner, collection_id, token, uri, kind)
				 SELECT owner, id, sync_counter, ?, ? FROM calendar_collections WHERE owner = ? AND id = ?`,
			).bind(uri, kind, owner, id),
		];
	}

	/**
	 * R2 ゴースト退避 rename(仕様 #4): この uri に soft-delete 済み行(ゴースト)が居座っていると、
	 * PK(owner, collection_id, uri)を全一意に保ったまま新規 INSERT すると PK 衝突する。そこで
	 * ③ の書き込みの「前」にゴーストの uri を退避リネームして uri を空ける。生存行(match 経路の
	 * 対象)は deleted_at IS NULL なのでこの UPDATE にヒットせず no-op(害が無いので precondition を
	 * 問わず常に積む)。退避後のゴーストは restore 一覧に「同 uri の亡霊」として残らず、元 uri は
	 * 新リソースが自由に使える。退避 uri は timestamp + 乱数で衝突しないよう生成する。
	 * (partial unique URI 案を採らず PK 全一意 + rename にした理由は migrations/0004 冒頭コメント。)
	 * gate があれば、そのリソースの etag がずれているときは退避もしない(replaceAndCreate の「何も書かない」)。
	 */
	private ghostRenameStatement(owner: PrincipalRef, id: CollectionId, uri: ResourceUri, gate?: EtagGate): D1PreparedStatement {
		return this.db.prepare(
			`UPDATE calendar_objects SET uri = ?
			 WHERE owner = ? AND collection_id = ? AND uri = ? AND deleted_at IS NOT NULL${gate === undefined ? "" : ` AND ${ETAG_GATE_SQL}`}`,
		).bind(
			deletedGhostUri(uri), owner, id, uri,
			...(gate === undefined ? [] : [owner, id, gate.uri, gate.expectedEtag]),
		);
	}

	/**
	 * ③ S-B: etag CAS 更新。UPSERT ではなく UPDATE ... WHERE etag = :expected にすることで、
	 * 「lookup 時に読んだ etag のままのときだけ」書く(= 同一リソースの TOCTOU を閉じる)。
	 * UPDATE を使う理由: match 経路は必ず既存行を更新するので INSERT 分岐は不要で、
	 * WHERE に etag 条件を素直に書けて 0 行判定が明快になる(UPSERT だと row 不在時に
	 * INSERT が走ってしまい etag ずれ検知にならない)。
	 */
	private updateStatement(
		owner: PrincipalRef,
		id: CollectionId,
		resource: CalendarObjectResource,
		bounds: OccurrenceBounds,
		expectedEtag: string,
	): D1PreparedStatement {
		return this.db.prepare(
			`UPDATE calendar_objects
			 SET etag = ?, ics = ?, component_kind = ?, uid = ?, updated_at = ?,
			     first_occurrence = ?, last_occurrence = ?
			 WHERE owner = ? AND collection_id = ? AND uri = ? AND etag = ? AND deleted_at IS NULL`,
		).bind(
			resource.etag.hex, resource.rawIcs, resource.componentKind, resource.uid, Date.now(),
			bounds.firstMillis, bounds.lastMillis,
			owner, id, resource.uri, expectedEtag,
		);
	}

	/**
	 * ③ S-B: 新規作成。素の INSERT(ON CONFLICT なし)。並行 create が先に入っていれば PK
	 * 制約違反 → tryWriteBatch の catch で ConcurrencyConflictError(TOCTOU create を検知)。
	 * gate があれば、そのリソースの etag がずれているときは作らない。
	 */
	private insertStatement(
		owner: PrincipalRef,
		id: CollectionId,
		resource: CalendarObjectResource,
		bounds: OccurrenceBounds,
		gate?: EtagGate,
	): D1PreparedStatement {
		return this.db.prepare(
			`INSERT INTO calendar_objects(owner, collection_id, uri, etag, ics, component_kind, uid, updated_at, first_occurrence, last_occurrence)
			 SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?${gate === undefined ? "" : ` WHERE ${ETAG_GATE_SQL}`}`,
		).bind(
			owner, id, resource.uri, resource.etag.hex, resource.rawIcs, resource.componentKind, resource.uid, Date.now(),
			bounds.firstMillis, bounds.lastMillis,
			...(gate === undefined ? [] : [owner, id, gate.uri, gate.expectedEtag]),
		);
	}

	async saveResource(
		owner: PrincipalRef,
		id: CollectionId,
		resource: CalendarObjectResource,
		collection: CalendarCollection,
		bounds: OccurrenceBounds,
		precondition: ResourceWritePrecondition,
	): Promise<void> {
		const change = collection.changes.at(-1);
		if (!change) throw new Error("saveResource requires a recorded collection change");
		// ①② 採番 + 変更ログ。
		// 【②の token をメモリ値でなく DB 側で採番する理由】メモリ上の collection.syncToken.counter は
		// 「hydrate 時点 + recordChange 回数」でしかなく、並行書き込みで DB 側が先に進んでいると
		// 古い token を書いて PK 衝突する。DB 側でインクリメントした現在値を同一トランザクション内で
		// 読めば、並行2本でも token は必ず別値になり PK (owner, collection_id, token) と整合する。
		// 【なぜ RETURNING でなくサブクエリか】D1 の batch() は文間で結果を受け渡せない(①の
		// RETURNING 値を②の bind に使えない)。batch は1トランザクションとして文順に実行される
		// (D1 docs: "executed sequentially and atomically")ので、②のサブクエリは①適用後の値を
		// 必ず読む — これが D1 で成立する唯一のアトミック採番。
		const gate = precondition.kind === "match" ? { uri: resource.uri, expectedEtag: precondition.expectedEtag } : undefined;
		const statements = this.bumpAndLogStatements(owner, id, resource.uri, change.kind, gate);
		statements.push(this.ghostRenameStatement(owner, id, resource.uri));
		// ③ オブジェクト書き込み。precondition ごとに文を変える(ports の ResourceWritePrecondition
		// コメント参照)。
		if (precondition.kind === "match") {
			statements.push(this.updateStatement(owner, id, resource, bounds, precondition.expectedEtag));
		} else if (precondition.kind === "create") {
			statements.push(this.insertStatement(owner, id, resource, bounds));
		} else {
			// overwrite: 無条件上書き(unconditional / If-Match:*)。素の UPSERT で last-writer-wins。
			statements.push(
				this.db.prepare(
					`INSERT INTO calendar_objects(owner, collection_id, uri, etag, ics, component_kind, uid, updated_at, first_occurrence, last_occurrence)
					 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
					 ON CONFLICT(owner, collection_id, uri) DO UPDATE SET
					 etag=excluded.etag, ics=excluded.ics, component_kind=excluded.component_kind,
					 uid=excluded.uid, updated_at=excluded.updated_at,
					 first_occurrence=excluded.first_occurrence, last_occurrence=excluded.last_occurrence`,
				).bind(
					owner, id, resource.uri, resource.etag.hex, resource.rawIcs, resource.componentKind, resource.uid, Date.now(),
					bounds.firstMillis, bounds.lastMillis,
				),
			);
		}
		await this.executeWriteBatch(owner, id, statements, precondition.kind === "match", this.savedStatement(owner, id, resource));
	}

	/**
	 * 契約は ports の replaceAndCreate を参照。saveResource 2回分の文を1つの batch(= 1トランザクション)に積む。
	 *
	 * 【created を先に積む理由】gate は「replaced の etag がまだ古いこと」なので、replaced を更新した後では
	 * 必ず外れてしまう。replaced の UPDATE を末尾に置けば、末尾の0行で競合を見分ける tryWriteBatch の
	 * 約束も、そのまま使える。
	 *
	 * 【landed が created を見る理由】batch は全部書くか何も書かないかなので、片方が書けていれば両方書けている。
	 * replaced で見分けないのは、同じ秒に届いた2つの完了が全く同じ内容の replaced を書くことがあり、相手の
	 * 書き込みを自分のものと取り違えるため(返した控えの ID が実在しなくなる)。created は UID が毎回違う。
	 * 書いた直後に利用者が消しても「書けた」ことに変わりはないので、soft-delete 済みの行も数える。
	 */
	async replaceAndCreate(
		owner: PrincipalRef,
		id: CollectionId,
		replaced: { resource: CalendarObjectResource; bounds: OccurrenceBounds; expectedEtag: string },
		created: { resource: CalendarObjectResource; bounds: OccurrenceBounds },
	): Promise<void> {
		const gate = { uri: replaced.resource.uri, expectedEtag: replaced.expectedEtag };
		const statements = [
			...this.bumpAndLogStatements(owner, id, created.resource.uri, "created", gate),
			this.ghostRenameStatement(owner, id, created.resource.uri, gate),
			this.insertStatement(owner, id, created.resource, created.bounds, gate),
			...this.bumpAndLogStatements(owner, id, replaced.resource.uri, "modified", gate),
			this.updateStatement(owner, id, replaced.resource, replaced.bounds, replaced.expectedEtag),
		];
		const landed = this.db.prepare(
			"SELECT 1 FROM calendar_objects WHERE owner = ? AND collection_id = ? AND uri = ? AND etag = ?",
		).bind(owner, id, created.resource.uri, created.resource.etag.hex);
		await this.executeWriteBatch(owner, id, statements, true, landed);
	}

	async deleteResource(
		owner: PrincipalRef,
		id: CollectionId,
		uri: ResourceUri,
		collection: CalendarCollection,
		precondition: ResourceWritePrecondition,
	): Promise<void> {
		const change = collection.changes.at(-1);
		if (!change) throw new Error("deleteResource requires a recorded collection change");
		const gate = precondition.kind === "match" ? { uri, expectedEtag: precondition.expectedEtag } : undefined;
		const statements = this.bumpAndLogStatements(owner, id, uri, change.kind, gate);
		// R2(仕様 #3): 物理 DELETE を soft-delete(deleted_at = now)へ置き換える。
		// sync_changes の 'deleted' 記録(bumpAndLogStatements)は現行どおり不変なので、iOS から
		// 見た挙動は完全同一(RFC 4918 §9.6 の DELETE 義務 = URI→リソースのマッピング除去 は
		// deleted_at フィルタ済みの読み取り経路が満たす。docs/modeling/15 §A-3 R2)。
		// `AND deleted_at IS NULL` を付けて、既に消えている行を二重に上書きしない(現実には UC が
		// findByUri で 404 を先に返すので到達しないが、tombstone を resurrection させない belt)。
		const deletedAt = Date.now();
		// ③ soft-delete 本体。match(If-Match 付き削除)は etag 一致時のみ tombstone 化する CAS、
		// それ以外(overwrite)は無条件 tombstone 化。create は削除では使わない(ports コメント)。
		if (precondition.kind === "match") {
			statements.push(
				this.db.prepare(
					"UPDATE calendar_objects SET deleted_at = ? WHERE owner = ? AND collection_id = ? AND uri = ? AND etag = ? AND deleted_at IS NULL",
				).bind(deletedAt, owner, id, uri, precondition.expectedEtag),
			);
		} else {
			statements.push(
				this.db.prepare(
					"UPDATE calendar_objects SET deleted_at = ? WHERE owner = ? AND collection_id = ? AND uri = ? AND deleted_at IS NULL",
				).bind(deletedAt, owner, id, uri),
			);
		}
		// landed: 生存行が無ければ削除は済んでいる(誰が消したかは問わない。DELETE の目的は達している)。
		const deleted = this.db.prepare(
			`SELECT 1 WHERE NOT EXISTS (
			   SELECT 1 FROM calendar_objects WHERE owner = ? AND collection_id = ? AND uri = ? AND deleted_at IS NULL)`,
		).bind(owner, id, uri);
		await this.executeWriteBatch(owner, id, statements, precondition.kind === "match", deleted);
	}

	/**
	 * R2 restore: soft-delete 済み行を復元する(deleted_at を NULL に戻す)+ sync_changes に
	 * 'created' を記録する(RFC 6578 §3.5.1: 再マップは changed として報告・removed と報告しては
	 * ならない。既存 changesSince の後勝ち fold と噛み合い自動で準拠する — docs/modeling/15-hitl-and-card-ui-principles.md)。
	 *
	 * @param currentUri 復元対象のゴーストが現在保持している uri(list-deleted が返した uri)。
	 * @param newUri 復元後に生存行として使う uri。元 uri が空いていれば currentUri と同じ、
	 *   生存行に再利用されていれば application 層が新採番した別 uri(RestoreDeleted UC が決める)。
	 *   sync_changes の 'created' はこの newUri で記録する(クライアントが取得する現在の URL)。
	 * @param collection recordChange(newUri, "created") 済みの集約(token は DB 側で採番する)。
	 *
	 * 【なぜ overwrite 相当(etagCas=false)で組むか】restore は「今このゴーストを生き返らせる」
	 * 唯一の書き込みで、ETag ベースの楽観ロック(同一リソースの並行更新)とは無縁。currentUri の
	 * tombstone は他経路から触られない(生存経路は deleted_at フィルタで見えない)ので、bump[0] の
	 * 0 行(= コレクション行不在)だけを構造異常として検知すれば足りる。
	 */
	async restoreResource(
		owner: PrincipalRef,
		id: CollectionId,
		currentUri: ResourceUri,
		newUri: ResourceUri,
		collection: CalendarCollection,
	): Promise<void> {
		const change = collection.changes.at(-1);
		if (!change) throw new Error("restoreResource requires a recorded collection change");
		// ①② 採番 + 'created' ログ(newUri で記録)。ゲート無し(overwrite 相当)。
		const statements = this.bumpAndLogStatements(owner, id, newUri, change.kind);
		// ③ tombstone を解除しつつ uri を newUri へ(元 uri が空いていれば currentUri と同値)。
		// deleted_at IS NOT NULL を条件に付け、生存行を誤って書き換えない。updated_at も現在時刻へ
		// 更新する(復元は「今起きた変更」なので iOS の再取得トリガーとして自然)。
		statements.push(
			this.db.prepare(
				`UPDATE calendar_objects SET deleted_at = NULL, uri = ?, updated_at = ?
				 WHERE owner = ? AND collection_id = ? AND uri = ? AND deleted_at IS NOT NULL`,
			).bind(newUri, Date.now(), owner, id, currentUri),
		);
		// landed: 退避中の行が消え、newUri に生存行がある = 復元済み。生存行だけで判断しないのは、
		// 並行する新規作成が同じ newUri を取った場合に、未復元を成功と誤らないため。
		const restored = this.db.prepare(
			`SELECT 1 FROM calendar_objects WHERE owner = ?1 AND collection_id = ?2 AND uri = ?3 AND deleted_at IS NULL
			   AND NOT EXISTS (SELECT 1 FROM calendar_objects
			                   WHERE owner = ?1 AND collection_id = ?2 AND uri = ?4 AND deleted_at IS NOT NULL)`,
		).bind(owner, id, newUri, currentUri);
		await this.executeWriteBatch(owner, id, statements, false, restored);
	}
}

/**
 * R2 ゴースト退避 uri の生成(saveResource が soft-delete 済み URI の再利用時に使う)。
 * 元 uri を prefix に残しつつ、timestamp + 乱数 suffix で衝突しない別 uri を作る。
 * PK(uri)は全一意なので、退避先が既存 uri と衝突しないことが要件(短時間に同一 uri を
 * 2回 delete→recreate しても suffix の乱数で分かれる)。
 */
function deletedGhostUri(uri: ResourceUri): string {
	const rand = Math.random().toString(36).slice(2, 8);
	return `${uri}.deleted-${Date.now()}-${rand}`;
}

export interface D1Repositories {
	principals: D1PrincipalRepository;
	collections: D1CalendarCollectionRepository;
	resources: D1CalendarObjectResourceRepository;
	uow: D1CollectionUnitOfWork;
}

export function createD1Repositories(db: D1Database): D1Repositories {
	return {
		principals: new D1PrincipalRepository(db),
		collections: new D1CalendarCollectionRepository(db),
		resources: new D1CalendarObjectResourceRepository(db),
		uow: new D1CollectionUnitOfWork(db),
	};
}
