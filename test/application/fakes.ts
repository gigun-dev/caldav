// =============================================================================
// テスト用フェイクリポジトリ実装
// =============================================================================
//
// テストで D1(Cloudflare) の代わりに使うインメモリ実装。
// フェイクは「実装の詳細を持たない最小限のシミュレーション」として作る方針:
//   - Map/Array でデータを保持
//   - 楽観ロックや CASCADE 削除などの挙動はポートの仕様に従い実装する
//   - 非同期を模倣するために `await` を使う(D1 は Promise を返すため)
//
// 【なぜモック(jest.fn 等)ではなくフェイクなのか】
// モックは「このメソッドが何回呼ばれたか」をアサートするが、ユースケースのテストで
// 確認したいのは「結果の状態が正しいか」という観点がほとんど。フェイクはその目的に合う。
// また、モックは実装の詳細(「何を呼んだか」)に依存するため、リファクタリングに脆い。
// =============================================================================

import {
	CalendarCollection,
	CalendarObjectResource,
	Principal,
	collectionId as mkCollectionId,
	resourceUri as mkResourceUri,
	principalPath,
} from "../../src/domain/caldav";
import type {
	CollectionId,
	PrincipalPath,
	PrincipalRef,
	ResourceUri,
	SyncChange,
} from "../../src/domain/caldav";
import {
	ConcurrencyConflictError,
	type PrincipalRepository,
	type CalendarCollectionRepository,
	type CalendarObjectResourceRepository,
	type CollectionUnitOfWork,
	type DeletedObject,
	type ResourceWritePrecondition,
} from "../../src/application/ports";
import type { ComponentKind } from "../../src/domain/caldav";
import { IcaljsRRuleIterator } from "../../src/infrastructure/recurrence/icaljs-rrule-iterator";
import type { OccurrenceBounds } from "../../src/domain/ical/recurrence";

// =============================================================================
// FakePrincipalRepository
// =============================================================================

export class FakePrincipalRepository implements PrincipalRepository {
	// principalPath → Principal のインメモリストア。
	private readonly store = new Map<string, Principal>();

	async findByPath(path: PrincipalPath): Promise<Principal | null> {
		return this.store.get(path) ?? null;
	}

	async save(principal: Principal): Promise<void> {
		this.store.set(principal.principalPath, principal);
	}

	/** テストセットアップ用: プリンシパルを直接挿入する。 */
	seed(principal: Principal): void {
		this.store.set(principal.principalPath, principal);
	}

	/** 現在のストア状態を確認するためのアクセサ(テスト専用)。 */
	all(): Principal[] {
		return [...this.store.values()];
	}
}

// =============================================================================
// FakeCalendarCollectionRepository
// =============================================================================

/** コレクションのキー: `${owner}::${collectionId}` */
function collectionKey(owner: PrincipalRef, id: CollectionId): string {
	return `${owner}::${id}`;
}

/**
 * R-7 で導入: 読み取り時に独立したクローンを返すためのヘルパー。
 *
 * 【なぜクローンが必要になったか(R-7 で顕在化したフェイクの前提のズレ)】
 * CalendarCollection.recordChange は「可変(mutable)にした判断」(calendar-collection.ts
 * 冒頭コメント)によりインスタンスを直接書き換える。旧 findById はストアの参照をそのまま
 * 返していたため、呼び出し側(PutCalendarObject など)が受け取った集約に recordChange すると、
 * ストア内の「まだ保存されていないはずの」エントリまで一緒に書き換わってしまっていた
 * (JS のオブジェクト参照はコピーされないため)。CAS 導入前はこれで実害が無かった
 * (最終的に同じ状態を uow.saveResource 経由で seed() し直すだけだったので副作用が無害だった)
 * が、R-7 で「baseline(hydrate 時点の syncCounter)と、UoW 実行時点でストアに実際に
 * 入っている値」を比較する CAS 検証を入れたことで、この参照共有が「常に baseline ==
 * 現在値」という誤った一致を生み、競合を一切検知できなくなった(逆に正しい検証すら壊れて
 * 全部素通りになるはずが、実際は「ストアの値が既に recordChange 後の値になっている」ため
 * baseline との比較で毎回不一致になり、あらゆる PUT/DELETE が ConcurrencyConflictError に
 * なるという逆方向の壊れ方をした — 実機ならぬ実装で踏んだ罠なのでコメントに残す)。
 * D1 は「読み取り」が行を書き換えることは無い(SELECT は副作用を持たない)ので、フェイクも
 * それに揃えるのが正しい振る舞い。findById/findAllByOwner はクローンを返し、呼び出し側の
 * mutation がストアへ波及しないようにする。
 */
function cloneCollection(c: CalendarCollection): CalendarCollection {
	return new CalendarCollection({
		id: c.id,
		owner: c.owner,
		displayName: c.displayName,
		supportedComponents: c.supportedComponents,
		color: c.color,
		order: c.order,
		syncCounter: c.syncToken,
		changeLog: c.changes,
	});
}

export class FakeCalendarCollectionRepository implements CalendarCollectionRepository {
	private readonly store = new Map<string, CalendarCollection>();

	async findAllByOwner(owner: PrincipalRef): Promise<CalendarCollection[]> {
		return [...this.store.values()].filter((c) => c.owner === owner).map(cloneCollection);
	}

	async findById(owner: PrincipalRef, id: CollectionId): Promise<CalendarCollection | null> {
		const found = this.store.get(collectionKey(owner, id));
		return found ? cloneCollection(found) : null;
	}

	async save(collection: CalendarCollection): Promise<void> {
		this.store.set(collectionKey(collection.owner, collection.id), collection);
	}

	async delete(owner: PrincipalRef, id: CollectionId): Promise<void> {
		this.store.delete(collectionKey(owner, id));
	}

	/** テストセットアップ用: コレクションを直接挿入する。 */
	seed(collection: CalendarCollection): void {
		this.store.set(collectionKey(collection.owner, collection.id), collection);
	}
}

// =============================================================================
// FakeCalendarObjectResourceRepository
// =============================================================================

/** リソースのキー: `${owner}::${collectionId}::${uri}` */
function resourceKey(owner: PrincipalRef, collectionId: CollectionId, uri: ResourceUri): string {
	return `${owner}::${collectionId}::${uri}`;
}

export class FakeCalendarObjectResourceRepository implements CalendarObjectResourceRepository {
	private readonly store = new Map<string, CalendarObjectResource>();
	// G-3: PUT 経由(FakeCollectionUnitOfWork.saveResource)で計算された bounds を、D1 の
	// first_occurrence/last_occurrence 列の代わりにインメモリで保持する。
	// findInCollectionByTimeRange のテスト用フェイク実装が参照する。
	private readonly boundsStore = new Map<string, OccurrenceBounds>();
	// R2(ソフトデリート): key → deletedAt(エポック ms)。存在する key は tombstone 済みで、
	// D1 実装の `deleted_at IS NOT NULL` に相当する。読み取り経路はすべてこの Map に載る key を
	// 素通しで除外する(D1 の全読み取りに `deleted_at IS NULL` を足したのと同じ意味論を再現)。
	private readonly deletedStore = new Map<string, number>();

	/** key が tombstone 済みか(D1 の deleted_at IS NOT NULL 相当)。 */
	private isDeleted(key: string): boolean {
		return this.deletedStore.has(key);
	}

	async findAllInCollection(
		owner: PrincipalRef,
		collectionId: CollectionId,
	): Promise<CalendarObjectResource[]> {
		const prefix = `${owner}::${collectionId}::`;
		return [...this.store.entries()]
			.filter(([k]) => k.startsWith(prefix) && !this.isDeleted(k))
			.map(([, v]) => v);
	}

	async findByUri(
		owner: PrincipalRef,
		collectionId: CollectionId,
		uri: ResourceUri,
	): Promise<CalendarObjectResource | null> {
		const key = resourceKey(owner, collectionId, uri);
		if (this.isDeleted(key)) return null;
		return this.store.get(key) ?? null;
	}

	async findManyByUri(
		owner: PrincipalRef,
		collectionId: CollectionId,
		uris: ResourceUri[],
	): Promise<CalendarObjectResource[]> {
		return uris
			.map((u) => resourceKey(owner, collectionId, u))
			.filter((k) => !this.isDeleted(k))
			.map((k) => this.store.get(k))
			.filter((r): r is CalendarObjectResource => r !== undefined);
	}

	async findUriByUid(
		owner: PrincipalRef,
		collectionId: CollectionId,
		uid: string,
	): Promise<ResourceUri | null> {
		const prefix = `${owner}::${collectionId}::`;
		for (const [k, r] of this.store) {
			// 生存行のみ(tombstone は除外)。これが「soft-delete 後の同 UID 再作成」と
			// 「restore の UID 衝突判定」を正しくするための肝(D1 の findUriByUid と同じ)。
			if (k.startsWith(prefix) && !this.isDeleted(k) && r.uid === uid) {
				return r.uri;
			}
		}
		return null;
	}

	async getUidAtUri(
		owner: PrincipalRef,
		collectionId: CollectionId,
		uri: ResourceUri,
	): Promise<string | null> {
		const key = resourceKey(owner, collectionId, uri);
		if (this.isDeleted(key)) return null;
		return this.store.get(key)?.uid ?? null;
	}

	/** テストセットアップ用: リソースを直接挿入する。bounds を省略すると null/null(未索引)。 */
	seed(
		owner: PrincipalRef,
		collectionId: CollectionId,
		resource: CalendarObjectResource,
		bounds: OccurrenceBounds = { firstMillis: null, lastMillis: null },
	): void {
		const key = resourceKey(owner, collectionId, resource.uri);
		this.store.set(key, resource);
		this.boundsStore.set(key, bounds);
	}

	/**
	 * G-3: calendar-query REPORT ユースケースのテスト用フェイク実装。
	 * D1 実装の WHERE 句(NULL は常に候補に含める)と同じ判定をインメモリで再現する。
	 */
	async findInCollectionByTimeRange(
		owner: PrincipalRef,
		collectionId: CollectionId,
		componentKind: ComponentKind,
		rangeStartMillis: number,
		rangeEndMillis: number,
	): Promise<CalendarObjectResource[]> {
		const prefix = `${owner}::${collectionId}::`;
		const result: CalendarObjectResource[] = [];
		for (const [k, r] of this.store) {
			if (!k.startsWith(prefix)) continue;
			if (this.isDeleted(k)) continue; // R2: tombstone を除外(D1 の deleted_at IS NULL)。
			if (r.componentKind !== componentKind) continue;
			const bounds = this.boundsStore.get(k) ?? { firstMillis: null, lastMillis: null };
			const lastOk = bounds.lastMillis === null || bounds.lastMillis > rangeStartMillis;
			const firstOk = bounds.firstMillis === null || bounds.firstMillis < rangeEndMillis;
			if (lastOk && firstOk) result.push(r);
		}
		return result;
	}

	/**
	 * E-1 レイテンシ改善(2026-07-14): D1CalendarObjectResourceRepository.findVTodosInCollection
	 * のフェイク実装。componentKind==="VTODO" だけを返す(D1 実装の WHERE component_kind = 'VTODO'
	 * と同じ絞り込みをインメモリで再現)。
	 */
	async findVTodosInCollection(owner: PrincipalRef, collectionId: CollectionId): Promise<CalendarObjectResource[]> {
		const prefix = `${owner}::${collectionId}::`;
		return [...this.store.entries()]
			.filter(([k, v]) => k.startsWith(prefix) && !this.isDeleted(k) && v.componentKind === "VTODO")
			.map(([, v]) => v);
	}

	/**
	 * K3(2026-07-23): findVTodosByOwner のフェイク実装。findVTodosInCollection の owner 横断版
	 * (time-range 判定なし)。findByOwnerTimeRange のフェイク実装と同じキー分解方針を使うが、
	 * bounds/range 判定は一切行わない(component_kind==='VTODO' と collectionIds 絞りのみ)。
	 */
	async findVTodosByOwner(
		owner: PrincipalRef,
		collectionIds?: readonly CollectionId[],
	): Promise<{ collectionId: CollectionId; resource: CalendarObjectResource }[]> {
		if (collectionIds !== undefined && collectionIds.length === 0) return [];
		const ownerPrefix = `${owner}::`;
		const allow = collectionIds === undefined ? null : new Set<string>(collectionIds);
		const result: { collectionId: CollectionId; resource: CalendarObjectResource }[] = [];
		for (const [k, r] of this.store) {
			if (!k.startsWith(ownerPrefix)) continue;
			if (this.isDeleted(k)) continue;
			if (r.componentKind !== "VTODO") continue;
			const cid = k.slice(ownerPrefix.length, k.indexOf("::", ownerPrefix.length));
			if (allow !== null && !allow.has(cid)) continue;
			result.push({ collectionId: mkCollectionId(cid), resource: r });
		}
		return result;
	}

	/**
	 * レイテンシ案2(2026-07-22): findByOwnerTimeRange のフェイク実装。
	 * findInCollectionByTimeRange と同じ time-range 判定(NULL は常に候補)を owner スコープに広げ、
	 * collectionIds 指定時はその集合に限定する。undefined = 全横断(owner 配下の全コレクション)。
	 * 空配列 [] は D1 実装と同じく空結果(全横断に化けさせない)。行ごとに collectionId を復元して返す
	 * (キーの2要素目がコレクション ID)。
	 */
	async findByOwnerTimeRange(
		owner: PrincipalRef,
		componentKind: ComponentKind,
		rangeStartMillis: number,
		rangeEndMillis: number,
		collectionIds?: readonly CollectionId[],
	): Promise<{ collectionId: CollectionId; resource: CalendarObjectResource }[]> {
		if (collectionIds !== undefined && collectionIds.length === 0) return [];
		const ownerPrefix = `${owner}::`;
		const allow = collectionIds === undefined ? null : new Set<string>(collectionIds);
		const result: { collectionId: CollectionId; resource: CalendarObjectResource }[] = [];
		for (const [k, r] of this.store) {
			if (!k.startsWith(ownerPrefix)) continue;
			if (this.isDeleted(k)) continue; // R2: tombstone を除外。
			if (r.componentKind !== componentKind) continue;
			// キーは `${owner}::${collectionId}::${uri}`。owner に "::" は含まれない前提で 2 要素目を
			// collectionId として取り出す(resourceKey の分解の逆。D1 の collection_id 列に相当)。
			const cid = k.slice(ownerPrefix.length, k.indexOf("::", ownerPrefix.length));
			if (allow !== null && !allow.has(cid)) continue;
			const bounds = this.boundsStore.get(k) ?? { firstMillis: null, lastMillis: null };
			const lastOk = bounds.lastMillis === null || bounds.lastMillis > rangeStartMillis;
			const firstOk = bounds.firstMillis === null || bounds.firstMillis < rangeEndMillis;
			if (lastOk && firstOk) result.push({ collectionId: mkCollectionId(cid), resource: r });
		}
		return result;
	}

	/** テスト検証用: 保存されている bounds を直接読む。 */
	boundsOf(owner: PrincipalRef, collectionId: CollectionId, uri: ResourceUri): OccurrenceBounds | undefined {
		return this.boundsStore.get(resourceKey(owner, collectionId, uri));
	}

	/** 指定キーのリソースを物理削除する(purge 経路などから使う残置ヘルパー)。 */
	remove(owner: PrincipalRef, collectionId: CollectionId, uri: ResourceUri): void {
		this.store.delete(resourceKey(owner, collectionId, uri));
		this.boundsStore.delete(resourceKey(owner, collectionId, uri));
		this.deletedStore.delete(resourceKey(owner, collectionId, uri));
	}

	// ---------------------------------------------------------------------------
	// R2: ソフトデリート(deleted_at)のフェイク実装
	// ---------------------------------------------------------------------------

	/** UoW.deleteResource から呼ぶ: 物理削除せず tombstone(deletedAt を立てる)。 */
	softDelete(owner: PrincipalRef, collectionId: CollectionId, uri: ResourceUri, at: number): void {
		this.deletedStore.set(resourceKey(owner, collectionId, uri), at);
	}

	/**
	 * UoW.saveResource から呼ぶ(仕様 #4 ゴースト退避 rename の模倣)。target uri に tombstone 済みの
	 * ゴーストが居たら、退避 uri へ「移動」してから新規作成に道を空ける。D1 では uri 列は ICS 本文と
	 * 独立(hydrateResource が row.uri を使う)なので、フェイクも退避 uri を持つ resource を fromIcs で
	 * 作り直して別 key へ移す(store/bounds/deletedStore を丸ごと付け替え)。
	 */
	async renameGhostAt(owner: PrincipalRef, collectionId: CollectionId, uri: ResourceUri): Promise<void> {
		const key = resourceKey(owner, collectionId, uri);
		if (!this.isDeleted(key)) return; // 生存行 or 不在なら no-op。
		const ghost = this.store.get(key);
		const at = this.deletedStore.get(key)!;
		if (!ghost) return;
		const rand = Math.random().toString(36).slice(2, 8);
		const newUri = mkResourceUri(`${uri}.deleted-${Date.now()}-${rand}`);
		const moved = await CalendarObjectResource.fromIcs(newUri, ghost.rawIcs);
		const newKey = resourceKey(owner, collectionId, newUri);
		this.store.set(newKey, moved);
		const bounds = this.boundsStore.get(key);
		if (bounds) this.boundsStore.set(newKey, bounds);
		this.deletedStore.set(newKey, at);
		// 旧 key を退去(rename なので元 uri は空く)。
		this.store.delete(key);
		this.boundsStore.delete(key);
		this.deletedStore.delete(key);
	}

	/**
	 * UoW.restoreResource から呼ぶ: tombstone を外し、必要なら uri を newUri へ移す。
	 * newUri === currentUri なら deletedStore の解除だけ、異なれば key を付け替える。
	 */
	async restore(owner: PrincipalRef, collectionId: CollectionId, currentUri: ResourceUri, newUri: ResourceUri): Promise<void> {
		const key = resourceKey(owner, collectionId, currentUri);
		const ghost = this.store.get(key);
		if (!ghost) return;
		if (newUri === currentUri) {
			this.deletedStore.delete(key);
			return;
		}
		const restored = await CalendarObjectResource.fromIcs(newUri, ghost.rawIcs);
		const newKey = resourceKey(owner, collectionId, newUri);
		this.store.set(newKey, restored);
		const bounds = this.boundsStore.get(key);
		if (bounds) this.boundsStore.set(newKey, bounds);
		// 復元先は生存行(deletedStore に載せない)。旧 key を掃除。
		this.store.delete(key);
		this.boundsStore.delete(key);
		this.deletedStore.delete(key);
	}

	/** R2 list-deleted のフェイク実装。tombstone 済み行を deletedAt 降順で返す。 */
	async listDeleted(owner: PrincipalRef): Promise<DeletedObject[]> {
		const ownerPrefix = `${owner}::`;
		const out: DeletedObject[] = [];
		for (const [k, at] of this.deletedStore) {
			if (!k.startsWith(ownerPrefix)) continue;
			const r = this.store.get(k);
			if (!r) continue;
			const cid = k.slice(ownerPrefix.length, k.indexOf("::", ownerPrefix.length));
			out.push({ collectionId: mkCollectionId(cid), resource: r, deletedAtMillis: at });
		}
		out.sort((a, b) => b.deletedAtMillis - a.deletedAtMillis);
		return out;
	}

	/** R2 restore のフェイク実装: 削除済み行のみを uri で引く。 */
	async findDeletedByUri(owner: PrincipalRef, collectionId: CollectionId, uri: ResourceUri): Promise<CalendarObjectResource | null> {
		const key = resourceKey(owner, collectionId, uri);
		if (!this.isDeleted(key)) return null;
		return this.store.get(key) ?? null;
	}

	/** R2 物理 purge のフェイク実装: deletedAt < cutoff の tombstone を物理削除し、件数を返す。 */
	async purgeDeletedBefore(cutoffMillis: number): Promise<number> {
		let n = 0;
		for (const [k, at] of [...this.deletedStore]) {
			if (at < cutoffMillis) {
				this.store.delete(k);
				this.boundsStore.delete(k);
				this.deletedStore.delete(k);
				n++;
			}
		}
		return n;
	}

	/**
	 * 同期的に現在値を覗く(FakeCollectionUnitOfWork の ETag CAS 模倣専用)。
	 * findByUri は async だが、UoW フェイクの前提条件判定は「書く直前に読み比べる」だけの
	 * 同期処理にしたいので、ストアを直接読む sync ビューを別に用意する。
	 * 削除済みは無いものとして返す(D1 側の ETAG_GATE_SQL の deleted_at IS NULL と同じ)。
	 */
	peek(owner: PrincipalRef, collectionId: CollectionId, uri: ResourceUri): CalendarObjectResource | undefined {
		const key = resourceKey(owner, collectionId, uri);
		return this.isDeleted(key) ? undefined : this.store.get(key);
	}

	/** 全リソース数(テスト検証用)。 */
	count(): number {
		return this.store.size;
	}
}

// =============================================================================
// FakeCollectionUnitOfWork
// =============================================================================

/**
 * フェイク UoW。リソースリポジトリとコレクションリポジトリを両方更新する。
 * D1 バッチのような「原子性」はインメモリでは模倣しないが、
 * 「更新の副作用(両方のストアが変わる)」は再現する。
 */
export class FakeCollectionUnitOfWork implements CollectionUnitOfWork {
	constructor(
		private readonly resourceRepo: FakeCalendarObjectResourceRepository,
		private readonly collectionRepo: FakeCalendarCollectionRepository,
	) {}

	// 【S-B (2026-07-16): R-7 の assertBaselineMatches(コレクション CAS 模倣)は撤去し、
	//  代わりにリソース単位 ETag CAS を模す】
	// D1 実装がコレクション粒度 baseline CAS を廃止し(別リソースの並行書き込みまで 412 にする
	// 過剰ガードだった — docs/modeling/12 §7.4)、③のリソース書き込みに DB 側 ETag CAS を入れた
	// ため、フェイクも同じ意味論(precondition ごとの前提条件)を模す。単一スレッドのフェイクでは
	// 真の並行アクセスは無いので「書く前に読み比べる」の2ステップで CAS を模せば十分。
	// 通常の UC フロー(read→ すぐ write)では expected == 現在値なので発火せず、既存テストは無傷。
	private assertPrecondition(
		owner: PrincipalRef,
		collectionId: CollectionId,
		uri: ResourceUri,
		precondition: ResourceWritePrecondition,
	): void {
		const stored = this.resourceRepo.peek(owner, collectionId, uri);
		if (precondition.kind === "create") {
			// 新規のはずが既に在る = 並行 create(D1 の PK 制約違反相当)。
			if (stored) throw new ConcurrencyConflictError(owner, collectionId);
		} else if (precondition.kind === "match") {
			// lookup 時の etag と現在値がずれた or 消えた = 同一リソースの TOCTOU 競合。
			if (!stored || stored.etag.hex !== precondition.expectedEtag) {
				throw new ConcurrencyConflictError(owner, collectionId);
			}
		}
		// overwrite: 無条件(last-writer-wins)。何も検査しない。
	}

	async saveResource(
		owner: PrincipalRef,
		collectionId: CollectionId,
		resource: CalendarObjectResource,
		collection: CalendarCollection,
		bounds: OccurrenceBounds,
		precondition: ResourceWritePrecondition,
	): Promise<void> {
		// R2(仕様 #4): target uri に tombstone 済みゴーストが居たら退避 rename して道を空ける
		// (D1 の saveResource が rename 文を ③ の前に積むのと同じ順序)。assertPrecondition の
		// 「create なのに既に在る」判定はゴースト退去後に評価する(退去後は uri が空くので
		// unmapped 扱いで create が成功する — RFC 4918 §9.6 の If-None-Match:* 成功要件)。
		await this.resourceRepo.renameGhostAt(owner, collectionId, resource.uri);
		this.assertPrecondition(owner, collectionId, resource.uri, precondition);
		// リソースを保存(bounds も一緒に。D1 実装が同一行へ書くのと同じ扱い)。
		this.resourceRepo.seed(owner, collectionId, resource, bounds);
		// コレクション(syncCounter / changeLog 更新済みのはず)を保存。
		this.collectionRepo.seed(collection);
	}

	async replaceAndCreate(
		owner: PrincipalRef,
		collectionId: CollectionId,
		replaced: { resource: CalendarObjectResource; bounds: OccurrenceBounds; expectedEtag: string },
		created: { resource: CalendarObjectResource; bounds: OccurrenceBounds },
		collection: CalendarCollection,
	): Promise<void> {
		// 両方の条件を先に確かめてから書く(D1 の batch と同じく、片方だけは残らない)。
		this.assertPrecondition(owner, collectionId, replaced.resource.uri, { kind: "match", expectedEtag: replaced.expectedEtag });
		if ((await this.resourceRepo.findUriByUid(owner, collectionId, created.resource.uid)) !== null) {
			throw new ConcurrencyConflictError(owner, collectionId); // D1 の calendar_objects_uid_live 違反相当。
		}
		await this.resourceRepo.renameGhostAt(owner, collectionId, created.resource.uri);
		this.assertPrecondition(owner, collectionId, created.resource.uri, { kind: "create" });
		this.resourceRepo.seed(owner, collectionId, created.resource, created.bounds);
		this.resourceRepo.seed(owner, collectionId, replaced.resource, replaced.bounds);
		this.collectionRepo.seed(collection);
	}

	async deleteResource(
		owner: PrincipalRef,
		collectionId: CollectionId,
		uri: ResourceUri,
		collection: CalendarCollection,
		precondition: ResourceWritePrecondition,
	): Promise<void> {
		this.assertPrecondition(owner, collectionId, uri, precondition);
		// R2(仕様 #3): 物理削除ではなく soft-delete(tombstone 化)。sync_changes 'deleted' は
		// collection 側で recordChange 済みなので、ここでは deletedAt を立てるだけ。
		this.resourceRepo.softDelete(owner, collectionId, uri, Date.now());
		// コレクションを保存。
		this.collectionRepo.seed(collection);
	}

	async restoreResource(
		owner: PrincipalRef,
		collectionId: CollectionId,
		currentUri: ResourceUri,
		newUri: ResourceUri,
		collection: CalendarCollection,
	): Promise<void> {
		// R2 restore: tombstone を外し、必要なら newUri へ移す + コレクションに 'created' を記録。
		await this.resourceRepo.restore(owner, collectionId, currentUri, newUri);
		this.collectionRepo.seed(collection);
	}
}

// =============================================================================
// テストフィクスチャ生成ヘルパー
// =============================================================================

// G-3: PutCalendarObject / CalendarQuery が RRULE 展開に使う RecurrenceIterator port の
// 実装。ここでも本物の ical.js アダプタを使う(port 自体はテスト対象外で、フェイクにする
// 意味が薄い — expansion.test.ts と同じ判断)。
export const TEST_RECURRENCE_ITERATOR = new IcaljsRRuleIterator();

/** テスト用のデフォルトオーナー。 */
export const TEST_OWNER = principalPath("/principals/users/test/") as PrincipalRef;

/** テスト用のデフォルトコレクション ID。 */
export const TEST_COLLECTION_ID = mkCollectionId("calendar");

/** テスト用の最小限 ICS(VEVENT 1件)。uid は引数で変更可能。 */
export function makeVEventIcs(uid = "test-uid-001", summary = "Test Event"): string {
	// CRLF は RFC 5545 §3.1 必須。bun test 環境でも CRLF で組む。
	return [
		"BEGIN:VCALENDAR",
		"VERSION:2.0",
		"PRODID:-//Test//Test//EN",
		"BEGIN:VEVENT",
		`UID:${uid}`,
		"DTSTAMP:20260101T000000Z",
		"DTSTART:20260710T100000Z",
		"DTEND:20260710T110000Z",
		`SUMMARY:${summary}`,
		"END:VEVENT",
		"END:VCALENDAR",
	].join("\r\n");
}

/** テスト用の最小限 ICS(VTODO 1件)。 */
export function makeVTodoIcs(uid = "test-todo-001", summary = "Test Todo"): string {
	return [
		"BEGIN:VCALENDAR",
		"VERSION:2.0",
		"PRODID:-//Test//Test//EN",
		"BEGIN:VTODO",
		`UID:${uid}`,
		"DTSTAMP:20260101T000000Z",
		`SUMMARY:${summary}`,
		"END:VTODO",
		"END:VCALENDAR",
	].join("\r\n");
}

/** テスト用の最小限 ICS(VJOURNAL 1件)。J-1: 方向性 J のユースケーステスト用。 */
export function makeVJournalIcs(uid = "test-journal-001", summary = "Test Journal"): string {
	return [
		"BEGIN:VCALENDAR",
		"VERSION:2.0",
		"PRODID:-//Test//Test//EN",
		"BEGIN:VJOURNAL",
		`UID:${uid}`,
		"DTSTAMP:20260101T000000Z",
		`SUMMARY:${summary}`,
		"END:VJOURNAL",
		"END:VCALENDAR",
	].join("\r\n");
}

/** テスト用のデフォルトコレクションを作成して返す。J-1: supportedComponents に VJOURNAL も
 *  指定できるよう ComponentKind 全体を受け付ける(旧シグネチャは VEVENT|VTODO のみだった)。 */
export function makeTestCollection(
	owner: PrincipalRef = TEST_OWNER,
	id: string = "calendar",
	opts: { supportedComponents?: readonly ComponentKind[]; displayName?: string } = {},
): CalendarCollection {
	return new CalendarCollection({
		id: mkCollectionId(id),
		owner,
		displayName: opts.displayName ?? "Test Calendar",
		supportedComponents: opts.supportedComponents,
	});
}

/** テスト用プリンシパル。 */
export function makeTestPrincipal(path = "/principals/users/test/"): Principal {
	return Principal.create(path, `/calendars/${path.split("/").filter(Boolean).pop()}/`);
}
