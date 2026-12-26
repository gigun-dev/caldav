# iOS 実機挙動の検証計画(2026-07-09 起草)

> RFC 原文照合(05)が「仕様上の正しさ」の裏取りだったのに対し、これは
> **「iOS が実際に何を送り、何を要求するか」の実測**による前提検証。
> モデリング・実装の各所に「iOS はこうしてくるはず」という仮定が埋まっており
> (I8 の「iOS は必ず VTIMEZONE を同梱してくる」等)、CalDAV リソースコンテキストの
> 実装に入る前にこれらを実測で確認する。結果はこのファイルの表に追記し、
> 覆った仮定は 03/05 とコードのコメントを先に直す(CLAUDE.md のルールどおり)。

## 検証環境

前作 hono-caldav の資産を流用する(調査済み 2026-07-09):

```
iOS 実機(Proxyman を HTTPS プロキシとして経由 → 平文キャプチャ)
  ↓
cloudflared tunnel(ローカルポートを外部公開。トークンは hono-caldav の .env)
  ↓
(前作では MKCALENDAR 書き換えプロキシ port 3001 → 検証項目 C1 の結果次第で本作は不要かも)
  ↓
wrangler dev(port 8787)
```

- 前作の起動手順: `hono-caldav/Makefile`(`make up` = DB リセット + cloudflared + proxy +
  dev + migrate + seed)。認証は Basic(email + App Password、`.dev.vars` の
  `DEMO_APP_PASSWORD` で固定可)。
- 本作はまだ HTTP 層が無いので、**キャプチャ対象は当面「前作サーバー vs iOS」でよい**。
  iOS が送るリクエスト/データの観測が目的であり、サーバー側は応答できさえすればよいため。
  本作の HTTP 層が立ち次第、同じトンネルを本作に向け替えて再検証する。
- Proxyman: iOS 側に CA プロファイルを入れて HTTPS を復号する。cloudflared の手前
  (iOS のプロキシ設定)に挟む。前作リポジトリに手順の記録は無い(今回が初)。
  **キャプチャした生 ICS はそのまま `test/domain/ical/fixtures/` の実データ版として還元する。**

## 進め方(2026-07-09 決定)

1. **観測系**(A1〜A6 / B1〜B3 / B7)は前作 hono-caldav サーバーに iOS を繋いでキャプチャ
   (環境が既にあり最速。実機操作・Proxyman はユーザー、解析・フィクスチャ化・docs 反映は Claude)。
2. **実験系**(B4〜B6 / B8。サーバー応答を変えて iOS の反応を見る)は本作の最小 HTTP
   スケルトンができてからそちらで行う(前作改造は使い捨てになるため)。
3. キャプチャ待ちの間、CalDAV リソース層のドメインモデル(R1〜R7、HTTP 非依存)を並行実装する
   (実測結果に左右されにくく手戻りリスクが小さい部分)。

## 検証項目

記法: ✅ 仮定どおり / ❌ 覆った(→ 修正先) / ⬜ 未実施。
「前提の所在」は、その仮定に依存している図・コード・コメントの場所。

### A. iCalendar データの前提(実装済み層 — フィクスチャの実データ化を兼ねる)

| # | 検証したい前提 | 前提の所在 | 確認方法 | 結果 |
|---|--------------|-----------|---------|------|
| A1 | iOS は X-APPLE-* プロパティ(STRUCTURED-LOCATION, CREATOR-IDENTITY, TRAVEL-ADVISORY-BEHAVIOR 等)を付けてくる。生値保持でロスレス往復できる | structure/types.ts 冒頭の設計決定、fixtures(現状は再現データ) | イベント/リマインダーを iOS で作成 → PUT ボディをキャプチャ → parse→serialize でオクテット等価を確認し fixtures に採用 | ✅ 2026-07-10: 実測 15 PUT。X-APPLE-CREATOR-IDENTITY / -CREATOR-TEAM-IDENTITY / -STRUCTURED-LOCATION / -TRAVEL-DURATION / -PROXIMITY / -MAPKIT-HANDLE / -REFERENCEFRAME / -RADIUS、X-WR-ALARMUID、X-CALENDARSERVER-ACCESS を確認。すべて生値保持でパース可。フィクスチャ 6 本を fixtures/real-ios/ に採用(往復は 15/15 が意味論的に往復可、うちバイト等価は 11/15。差 4 は A2 の折り畳み位置差のみ) |
| A2 | iOS は 75 オクテットで折り畳む。日本語(UTF-8 マルチバイト)は文字境界で折る | serializer.ts foldLine、japanese-folding.ics(手計算で自作) | 日本語 SUMMARY/DESCRIPTION 入りイベントの PUT をキャプチャし折り畳み位置を実測 | 🔶 2026-07-10: 「文字境界で折る」は✅(マルチバイト分割ゼロ)。ただし「75 オクテット厳守」は❌。iOS は **116B の日本語 SUMMARY を折らずに 1 行**で送り(put01)、83B の LOCATION も折らない一方、ASCII 主体の X-APPLE-STRUCTURED-LOCATION は折る(物理セグメント 88B/90B 始まり → 以降 73B 前後)。傾向は「非 ASCII を含む値は寛容/折らない、ASCII 主体は折る」でしきい値は 75 固定ではない。→ **修正不要**: 本作は「格納時は生バイト保持、生成時のみ 75 で折る」設計なので実害なし。往復はバイト等価でなく冪等で担保(roundtrip.test.ts の FOLDED_REAL_IOS)。serializer の 75 折りは RFC 準拠のまま維持でよい |
| A3 | TZID 付き日時を送るとき、iOS は必ず対応する VTIMEZONE を同梱してくる | I8(03 の表)の注記「iOS は必ず VTIMEZONE を同梱してくる」 | 各種イベント(終日/時刻指定/繰り返し)の PUT を観測 | ✅ 2026-07-10: `DTSTART;TZID=Asia/Tokyo` を含む全 VEVENT(put01/03/05/…)に `BEGIN:VTIMEZONE TZID:Asia/Tokyo` が同梱されていた。逆に **終日イベント**(`DTEND;VALUE=DATE`、put02)や TZID 無しの VTODO(put08/12/13)には VTIMEZONE を付けない = 「TZID を使うときだけ同梱」で I8 の仮定どおり。VTIMEZONE は STANDARD 1本のみ(DST 無し地域)で DTSTART:19510909T010000 と歴史的 offset(+1000→+0900)。MKCALENDAR ボディにも calendar-timezone として同じ VTIMEZONE を同梱(B7 参照) |
| A4 | リマインダー(VTODO)の DUE/DTSTART の値型・形態(DATE か DATE-TIME か、TZID の有無)、X-APPLE-SORT-ORDER の実態 | vtodo.ts の I4/I6 検証、ios-reminder.ics | 期限あり/なし・時刻あり/なしのリマインダーを作成して観測 | ✅ 2026-07-10: ⑩期限日付のみ → 初回 PUT は **DUE も DTSTART も無い**最小 VTODO(STATUS:NEEDS-ACTION のみ、put08)、続く更新で `DTSTART;VALUE=DATE` + `DUE;VALUE=DATE`(TZID 無し、同日)を追加(put09/12)。⑪期限日時 → `DTSTART`/`DUE` に **TZID=Asia/Tokyo 付き DATE-TIME**(put11)。DATE のとき DTSTART==DUE(同日)を送るので **I4「DUE>DTSTART」は等号許容が必須**(既存実装は `>=` でOK)。X-APPLE-SORT-ORDER は**観測されず**(iOS 26.5 は付けない)。値型は VALUE=DATE / TZID 付き DATE-TIME の 2 形態のみ確認 |
| A5 | 繰り返しの1回だけ変更すると、同一 UID の VEVENT 複数(マスター + RECURRENCE-ID 付き)が同一リソースに PUT される。RECURRENCE-ID は DTSTART と形態一致 | 03 §1-4、R3、recurrence-override.ics | 繰り返しイベントの1回を変更して PUT を観測 | 🔶 2026-07-10: 今回のキャプチャでは**確認できず(要再測)**。④「その1回だけ変更」に対応する PUT(put04, 同一 UID 9CBBF90B への 2 回目 PUT)は **RECURRENCE-ID を含まず**、マスター VEVENT に `EXDATE;TZID=Asia/Tokyo:20260716T130000` を 1 本追加しただけだった。RECURRENCE-ID 付き override 成分は本キャプチャの 15 PUT のどこにも出現しない(同一リソース内にも別リソースにも無し)。→ 2026-07-10 ユーザー確認: 操作は実際に「その回だけ削除」だった(変更の UI が不明だったため)。つまり **EXDATE は「1回削除」の正しい表現として実証された**(A5 の副産物)。RECURRENCE-ID の実証は「その回の時間を変更 →「このイベントのみ」を選択」で再測する(残件)。**→ ✅ 2026-07-10(第2ラウンド)で再測完了**: 「このイベントのみ」の時間変更で、同一リソース(9CBBF90B...ics)に同一 UID の VEVENT 2つ(マスター DTSTART;TZID=Asia/Tokyo + `RECURRENCE-ID;TZID=Asia/Tokyo:20260723T130000` 付きオーバーライド)が PUT された。RECURRENCE-ID はマスターの元 occurrence 開始時刻を zoned 形態で指し **DTSTART と形態一致** — R3 と §3.8.4.4 の前提をどちらも実証 |
| A6 | iOS の生成する RRULE は FREQ が先頭 | recurrence-rule.ts の format 方針(生成時 FREQ 先頭 MUST) | 各種繰り返し設定で観測 | ✅ 2026-07-10: `RRULE:FREQ=WEEKLY;UNTIL=20260825T040000Z`(put03/04)。FREQ 先頭・UNTIL は UTC(...Z)。UNTIL は DTSTART が zoned(TZID)でも **UTC 形態**で送る = RFC 5545 §3.3.10「DTSTART が DATE-TIME なら UTC」に準拠(floating UNTIL は来ない)。COUNT は今回未観測 |
| A7 | iOS はパラメータ値に DQUOTE/改行を含むとき RFC 6868 の ^ エンコード(`^'` `^n` `^^`)を使うか。使うなら現行 serializer の「DQUOTE 表現不可 SerializeError」は 6868 実装で解消すべき | serializer.ts serializeParamValue、docs/rfc/README.md の 6868 注意 | 引用符・改行入りの場所名/参加者名(CN パラメータ等)を iOS で作成して PUT を観測 | 🔶 2026-07-10: ⑥引用符入りタイトル/場所(put05)を観測。引用符は **SUMMARY / LOCATION の値(property value)** に入り(`場所付き'引用符'入り`—全角引用符)、`\,` エスケープはあるが **パラメータ値に DQUOTE/改行を入れる操作は誘発されなかった**。X-ADDRESS パラメータは値に `,`(全角除く)を含むと `"..."` で quote する例あり(put05 `X-ADDRESS="〒501-1132, ..."`)が、値自体に DQUOTE は無い。RFC 6868 `^` エンコードは未観測。→ serializer の「DQUOTE 表現不可 SerializeError」を踏む実データはまだ無い(6868 実装は後回しでよい)。**→ ✅ 2026-07-11(第3ラウンド)決着**: スマート句読点オフで ASCII DQUOTE 入りの場所名を構造化ロケーション(地図候補選択→編集)で PUT を誘発。観測: `LOCATION:...\\, "折立"232-11`(プロパティ値には**生 DQUOTE がそのまま**入る、エスケープなし=RFC 5545 合法)。一方 `X-APPLE-STRUCTURED-LOCATION` の `X-TITLE="しょぱん ... 折立232-11"` では**iOS が DQUOTE をパラメータ値から黙って除去**(quoted-string 内に `"折立"` の引用符が消えている)。**RFC 6868 `^` エンコードは使わない** — iOS は表現不可文字を送信側で排除する方針。したがって現行 serializer の SerializeError 方針は iOS 実データと衝突せず、**6868 実装は不要(恒久的に後回し)**。どちらの PUT も 204 受理(生 DQUOTE 値・quoted param とも現行パーサーで問題なし) |
| A8 | iOS の非グレゴリオ暦(旧暦/中国暦)繰り返しイベントは RFC 7529 の `RSCALE` を送るか。**現行パーサーは RSCALE を未知 rule-part として InvalidValueError → validate 違反 → PUT 拒否になる**(2026-07-09 実測)。送ってくるなら寛容化(最低限「壊さず保持」)が必要 | recurrence-rule.ts の default 節(未知 rule-part 拒否) | iOS 設定で中国暦/和暦系の繰り返し(旧暦の誕生日等)を作成して RRULE を観測 | 🔶 2026-07-10: ⑤の操作をしたが **RSCALE は 1 件も観測されず**(15 PUT 中 RRULE は put03/04 の `FREQ=WEEKLY` のみ)。iOS 26.5 の標準 UI に非グレゴリオ暦繰り返しの選択肢が無かった/たどり着けなかった可能性が高い(ユーザーも「UI に選択肢があったか不明」)。RSCALE 拒否バグ(recurrence-rule.ts の default 節)は**未検証のまま残置**。→ 2026-07-10 クローズ(非該当): 日本語ロケールの iOS 26.5 標準カレンダー UI に非グレゴリオ暦繰り返しの導線は存在しない(ユーザー確認)。iOS からは RSCALE が来ないため寛容化は不要。他クライアント(Google 由来のインポート等)で RSCALE 入りデータを受ける可能性だけ既知リスクとして残置 |
| A9 | iOS リマインダー/アラームの RFC 9074 プロパティ(ACKNOWLEDGED / PROXIMITY 位置アラーム / VALARM 内 UID)の実態。完了操作・位置ベース通知で何が PUT されるか | valarm.ts(9074 プロパティは未知として生値保持)、fixtures の ACKNOWLEDGED | リマインダー完了/位置アラーム設定の PUT を観測 | ✅ 2026-07-10: ⑫**完了操作 → ACKNOWLEDGED は使われない**。VTODO 本体に `STATUS:COMPLETED` + `COMPLETED:20260710T045638Z`(UTC)+ `PERCENT-COMPLETE:100` を追加(put12, real-ios/vtodo-completed.ics)。⑬**位置アラーム → VALARM に `X-APPLE-PROXIMITY:ARRIVE`(RFC 9074 の PROXIMITY ではなく X-APPLE 拡張)+ `X-APPLE-STRUCTURED-LOCATION`(geo)+ `TRIGGER;VALUE=DATE-TIME:19760401T005545Z`(過去のダミー日時 = 位置トリガのプレースホルダ)**(put13, real-ios/vtodo-proximity-alarm.ics)。VALARM 内 `UID` と `X-WR-ALARMUID` の両方あり(同値)。ACKNOWLEDGED は完了・通常アラームとも未観測。→ すべて生値保持でパース成功、validate 違反ゼロ(9074/X-APPLE を未知プロパティとして壊さず保持できている) |

**【A9 と G3 の X-APPLE-STRUCTURED-LOCATION 形式の混同注意(2026-07-24 追記)】** 同じプロパティ名でも
本作サーバーが書く形式は2経路で異なる。混同しないこと:
- **VEVENT(本採用・G3)**: `X-APPLE-STRUCTURED-LOCATION;VALUE=URI;X-TITLE;X-ADDRESS;X-APPLE-RADIUS:geo:lat,lon`
  (LOCATION を「名前 + 改行 + 住所」に揃える。REFERENCEFRAME なし)。地図表示専用。
  `buildEventLocation`(structured-location-write.ts)経由。
- **VTODO proximity(A9・fixtures/real-ios/vtodo-proximity-alarm.ics 由来)**: VALARM 内に
  `X-ADDRESS` を含み `X-APPLE-REFERENCEFRAME=1` が付く別形式(geofence 用。iOS 実機 PUT をそのまま
  バイト忠実フィクスチャ化したもので、VEVENT 側の「本採用」の対象外)。
  `buildProximityStructuredLocationProperty`(valarm-write.ts)も
  X-ADDRESS 込みで書く(G1/G2 の実機ゲート対象・本タスクでは変更しない)。

### B. プロトコル挙動の前提(これから実装する CalDAV リソース層)

| # | 検証したい前提 | 前提の所在 | 確認方法 | 結果 |
|---|--------------|-----------|---------|------|
| B1 | 探索フロー: `.well-known/caldav` へのリダイレクト(301/303/307 いずれも追従)→ current-user-principal → calendar-home-set。認証チャレンジは 401 + WWW-Authenticate(前作の知見: 403 では動かない) | 05「探索」節、前作 docs/phase2-guide.md | アカウント追加操作の全リクエストをキャプチャ | 🔶 一部実測(2026-07-10、iOS 26.5 accountsd/1.0): 301 追従・認証再送 OK。探索は 443/8443/8843 の並行プローブ(8843 は Cloudflare edge 非対応で 10s タイムアウト — 致命ではない)。正規チェーン失敗時のフォールバックは `/principals/` → Google 形式 `/calendar/dav/{user}/user/` の順。**下記「アカウント追加を阻む2条件」参照** |
| B2 | iOS がコレクションに PROPFIND するプロパティは displayname / calendar-description / getctag / apple:calendar-color / supported-calendar-component-set / resourcetype / current-user-privilege-set(sabre/dav 文書由来 — 実測未確認) | 05「RFC 7986 と Apple 拡張」節 | PROPFIND ボディをキャプチャして一覧化(iOS バージョンも記録) | ✅ 2026-07-10 完全実測(iOS 26.5 dataaccessd)。**calendar-home への PROPFIND Depth:1 は 38 プロパティ**(全ヘッダ `Depth:1 / Brief:t / Prefer:return=minimal`): add-member, calendarserver:allowed-sharing-modes, apple:autoprovisioned, me.com:bulk-requests, caldav:calendar-alarm, apple:calendar-color, caldav:calendar-description, caldav:calendar-free-busy-set, apple:calendar-order, caldav:calendar-timezone, current-user-privilege-set, caldav:default-alarm-vevent-date, caldav:default-alarm-vevent-datetime, displayname, calendarserver:getctag, apple:language-code, apple:location-code, caldav:max-attendees-per-instance, owner, calendarserver:pre-publish-url, calendarserver:publish-url, calendarserver:push-transports, calendarserver:pushkey, quota-available-bytes, quota-used-bytes, apple:refreshrate, resource-id, resourcetype, caldav:schedule-calendar-transp, caldav:schedule-default-calendar-URL, calendarserver:source, calendarserver:subscribed-strip-alarms, subscribed-strip-attachments, subscribed-strip-todos, caldav:supported-calendar-component-set(+ -component-**sets** 複数形も), supported-report-set, sync-token。**同期ポーリングでは 2 種の軽量 PROPFIND**: (a) Depth:0 で `getctag` + `sync-token` の 2 つだけ(変更検知)、(b) Depth:1 で `getcontenttype` + `getetag` の 2 つだけ(リソース列挙)。→ presentation の PROPFIND マッピング表の一次資料。未知/未対応プロパティは **404 propstat に列挙必須**(教訓節参照) |
| B3 | プリセット色選択時、`symbolic-color` 属性付きで calendar-color を PROPPATCH してくる(Stalwart #1611) | 05 の「落とし穴」 | カレンダー色をプリセット/カスタムで変更して PROPPATCH を観測 | ✅ 2026-07-10: **プリセットもカスタムも常に `symbolic-color` 属性付き**。⑧プリセット赤 → `<calendar-color symbolic-color="red">#FF383C</calendar-color>`、カスタムミント → `symbolic-color="custom">#29ffe6`。差は **属性値だけ**(プリセット名 vs `"custom"`)で属性の有無ではない。MKCALENDAR ボディ内の color も同様(B7: `symbolic-color="brown"` / `"green"`)。→ presentation は `symbolic-color` 属性を**必ず受理・保持**する必要あり(値は #RRGGBB or #RRGGBBAA、iOS は 8 桁 alpha も送りうる)。calendar-order も別 PROPPATCH で来る(整数) |
| B4 | 新規 PUT に If-None-Match: * を付ける(SHOULD)。更新 PUT に If-Match を付ける。PUT 応答で ETag を返すと再 GET を省略する(R5 =ロスレス設計の実利) | 05 CalDAV 節「新規作成の作法」、R5 | 作成/編集操作の PUT ヘッダと直後のリクエスト有無を観測 | ✅ 2026-07-10: 実測どおり。**新規作成 PUT は必ず `If-None-Match: *`**(put01/03/05/06/07/08/10/13/14/15)。**更新 PUT は `If-Match: "<etag>"`**(put04/09/11/12、値は前回 PUT 応答 or REPORT の getetag)。Content-Type は常に `text/calendar; charset=utf-8`。R5 の「PUT 応答で ETag 返す→再 GET 省略」は前作サーバーの応答仕様に依存し本キャプチャでは PUT レスポンスヘッダ未収集のため未確認(本作スケルトンで再測) |
| B5 | iOS は sync-collection REPORT を使う(対応を広告すれば)。使わない場合は getctag ポーリング + calendar-multiget。**calendar-query(time-range)無しでも同期が成立する** — 実装順(multiget/sync を query より先)の根拠 | 02-usecases の実装順、03 §1-4「Phase B は展開不要」 | supported-report-set の広告内容を変えて iOS の REPORT 選択を観測 | ✅ 2026-07-10: iOS が打つ REPORT は **すべて `sync-collection`**(6 件、`sync-level:1`)。**calendar-query も calendar-multiget も time-range も一切観測されず**。各 PUT 直後に同一コレクションへ sync-collection REPORT を打つ(変更確定 → 差分取得のパターン)。→ 実装順「sync-collection を最優先、calendar-query は後回し」の判断が実測で裏付いた。前作は supported-report-set で sync-collection を広告していた前提 |
| B6 | sync-token は URI 形式(RFC 6578 MUST)でも iOS がそのまま往復してくれる(不透明値として扱う) | 03 SyncToken の設計(内部整数 + 公開時 URI 化) | sync-collection の往復を観測 | ✅ 2026-07-10: URI 形式トークンを iOS はそのまま不透明値として往復。例: `https://<cloud-run>/dav/calendars/caldav-user/calendar/ns/sync/0` → 次回 REPORT で `.../sync/1`, `/2` … と**サーバーが返した値をそのまま送り返す**(6 世代の増分を確認)。**トークンの base URL は Cloud Run URL のまま**(proxy が X-Forwarded-Host で外部 URL を保持 → C1 の落とし穴で言及の往復が成立)。本作の「内部整数 + 公開時 URI 化」設計と互換 |
| B7 | MKCALENDAR のリクエストボディ(displayname / supported-calendar-component-set / 色)の実態。**+ MKCALENDAR 501 の後に Extended MKCOL へフォールバックするか**(sabre/dav の記録では Apple クライアントは macOS 10.9.1 以前 Extended MKCOL を使用 → 10.9.2 で MKCALENDAR に切替。実装が残っていればフォールバックの望みあり) | CalendarCollection 集約の属性設計、C1(Workers は MKCALENDAR 不可 → 本作の設計方針) | iOS からカレンダー/リマインダーリストを新規作成して観測(dev プロキシ有り/無しの両方で) | ✅ 2026-07-10(proxy 経由 = `POST + X-Caldav-Method: MKCALENDAR` に変換されて到達)。⑨カレンダー作成と⑭リスト作成の 2 本を観測。ボディ(`urn:...:caldav mkcalendar` > `DAV:set/prop`)の要素: **displayname / apple:calendar-color(symbolic-color 付き)/ apple:calendar-order(整数)/ caldav:supported-calendar-component-set(カレンダー=`comp name="VEVENT"`、リマインダーリスト=`comp name="VTODO"`)/ caldav:calendar-free-busy-set(中身 `<NO/>`)/ caldav:calendar-timezone(VTIMEZONE 同梱)**。→ CalendarCollection 集約の属性設計(色/order/component-set/timezone/displayname)は実データと一致。フォールバック検証(iOS が 501 後に Extended MKCOL を打つか)は **proxy が MKCALENDAR を通してしまうため今回は観測不能** = 本作スケルトン(proxy 無し・直結)で 501 を返して要再測。**フォールバック検証 ❌ 2026-07-10(第2ラウンド)**: workers.dev 直結アカウントで新規リスト作成 → MKCALENDAR は workerd の 501 で死に(アプリ到達せず)、その後 **MKCOL は一切送られない**(キャプチャ全体で0件。home の再 PROPFIND を繰り返すのみ)。iOS 26.5 に Extended MKCOL フォールバックは存在しない → **Cloud Run 変換プロキシは恒久構成**(根治は capnproto/KJ upstream への MKCALENDAR 追加のみ)。**クライアント側キャプチャ(Proxyman iOS、2026-07-10)による裏取り**: ①生 MKCALENDAR リクエスト = `MKCALENDAR /dav/calendars/caldav-user/{新規UUID}/`(`User-Agent: iOS/26.5 (23F77) remindd/3976`、`Content-Type: text/xml`、`Authorization: Basic`、Content-Length 928)。XML ボディはサーバー側では観測不能だった原型で、`urn:...:caldav mkcalendar` > `DAV:set/prop` に displayname「追加」/ apple:calendar-color(`symbolic-color="green"` #83D754)/ supported-calendar-component-set(`comp name="VTODO"`= リマインダーリスト)/ calendar-timezone(Asia/Tokyo VTIMEZONE 同梱)/ calendar-order 3 / calendar-free-busy-set `<NO/>` を含む。②501 応答の実体 = `Server: cloudflare` / `CF-RAY` 付き・**Content-Length 0(ボディ無し)**の裸の 501 Not Implemented(workerd/Cloudflare edge が返す。CalDAV precondition XML ではない)。③501 後の iOS の挙動 = 同一 UUID への MKCALENDAR を **2 回**送信(#587 → 10ms 後 #589、2 本目は color を `symbolic-color="custom"` に変え要素順を入れ替えた別ボディ = 単純リトライではなく remindd の再構成)。両方 501 の後 **MKCOL / MKCOL 亜種は 1 件も送らず**(WD/CR 両ログ全体で MKCOL=0)、home コレクションへの PROPFIND/REPORT 再ポーリングに戻って沈黙 = ユーザー体感の「弾かれた」と一致。補足: workers.dev 直結時のみ iOS は `.well-known/caldav` を 443/`:8443`/`:8843` の 3 ポートで並行プローブ(`:8843` は 999=接続不可)、Cloud Run 経由では 443 のみ。CR ログには対応する新規リスト作成が無く(この回は PUT 1 本のイベント作成のみ)、成功パスの直接対比は取れていない |
| B8 | サーバー側削除は sync-report の 404(RFC 6578 — 前作の 410 は誤りと原文照合済み)で iOS に伝わる | 05 訂正2 | サーバー側でリソースを消して iOS の同期を観測 | ✅ 2026-07-10(第2ラウンド): 本番 D1 で UoW 等価バッチ(行削除 + sync_counter++ + sync_changes 記録)により終日イベントを削除 → iOS の sync-collection REPORT(旧 URI トークン付き)に対し 207 で `<d:status>HTTP/1.1 404 Not Found</d:status>` + 新トークン ns/sync/8 を返却 → **iPhone 画面から消滅を確認**。RFC 6578 の削除伝搬が end-to-end で成立 |
| B9 | スケジューリング未対応サーバーへの iOS の挙動: ①attendee 付きイベントを作成すると何を PUT するか(ORGANIZER/ATTENDEE プロパティのみか、METHOD 付きか — **METHOD 付きなら R7 で PUT 拒否になり保存不能**)。②探索時に calendar-user-address-set / schedule-inbox-URL 等(RFC 6638)を PROPFIND し、不在だと何が起きるか(招待 UI の無効化だけか、アカウント機能に影響するか) | R7(put-preconditions)、03 §3 スケジューリングコンテキスト(将来)の輪郭、5546/6638 のフェーズ判断 | attendee 付きイベント作成 + アカウント追加時の PROPFIND ボディを観測 | ✅ 2026-07-10: ⑦で **CalDAV カレンダー選択時は招待 UI が出なかった**(ユーザー観察)。実データ的裏付け: 「出席者招待テスト」という SUMMARY のイベント(put06, real-ios/attendee-invite-event.ics)は **ATTENDEE も ORGANIZER も METHOD も一切含まない**素の VEVENT だった。→ ①METHOD 無しなので **R7 の PUT 拒否は起きない**(スケジューリング未対応でも保存可能)。②探索の principal PROPFIND で `calendar-user-address-set` / `schedule-inbox-URL` / `schedule-outbox-URL` を要求している(教訓節の 14 プロパティ)が、サーバーがこれらを返さない(不在)ため iOS は**招待機能そのものを UI から無効化**しただけで、アカウント追加・イベント作成・同期は正常。→ **将来スケジューリング未実装でも iOS は「招待できないカレンダー」として問題なく動く**ことが確定。R7 の METHOD 拒否は iOS 起因では発火しない |

### C. 実行環境の前提

| # | 検証したい前提 | 前提の所在 | 確認方法 | 結果 |
|---|--------------|-----------|---------|------|
| C1 | workerd(wrangler dev)は MKCALENDAR 等の拡張 HTTP メソッドを通せない(前作はこのために POST 書き換えプロキシを常設した)。**現行 wrangler で再現するか** — しないなら本作はプロキシ不要でアーキテクチャが1段簡単になる | 前作 proxy/dev.ts、本作の presentation 層設計 | 本作の wrangler dev に `curl -X MKCALENDAR`(+ PROPFIND / REPORT)を打って確認。ローカルだけでなく本番 Workers でも確認が必要な点に注意 | ❌ 再現(2026-07-09、wrangler 4.x): MKCALENDAR のみ 501。PROPFIND / REPORT / PROPPATCH は通る。**さらに 2026-07-10、本番 Workers でも 501 を実測**(前作本番への iOS リマインダー追加時の MKCALENDAR、フロー 7223/7224)— ローカル限定ではなく Cloudflare ランタイム全体で MKCALENDAR は**元から**不可(退行ではない。前作の書き換えプロキシはローカル専用で、本番は最初から MKCALENDAR 非対応だった)。本番でリマインダーのタスクが保存されないのは、remindd が保存先リストを MKCALENDAR で作れないため(→ サーバー側で VTODO コレクションを事前作成しておけば回避可能)。**本作は MKCALENDAR に依存しない設計が必須**。2026-07-10 追加実測: workerd は **MKCOL / MOVE / COPY / LOCK / ACL を全て通す**(404 = アプリ到達)。拒否は MKCALENDAR のみ → Extended MKCOL [RFC 5689] は Workers 上でプロキシなしに実装可能。Cloudflare Containers は入口が Worker 経由(workerd が先にパース)なのでプロキシ代替にならない。方針: ①Extended MKCOL を主経路 ②アカウント作成時にデフォルトコレクション(VEVENT+VTODO)を自動プロビジョン ③iOS が MKCALENDAR 501 後に MKCOL へフォールバックするかは B7 で検証。2026-07-10 原因確定(web調査): workerd の HTTP 基盤 KJ の HttpMethod enum(capnproto kj/compat/http.h、25メソッド定義)に MKCALENDAR が無いため。compatibility flag 無し・issue 報告すら無しで解決見込み低。「MKCALENDAR 不可なら Extended MKCOL へ」は ownCloud/vdirsyncer でも定番解 |

### C1の本番回避構成(2026-07-10 実装・実証済み)

**iOS に案内する正式な入口は Cloud Run プロキシ URL(前作と同じ構成)。**
workers.dev 直結でも MKCALENDAR 以外は動くが、端末から新規リストを作れないのは
カレンダーサーバーとして論外(2026-07-10 ユーザー判断)なので、直結は検証・デバッグ用途のみ。
B7(iOS の Extended MKCOL フォールバック)が白と実証されたときに初めてプロキシ撤去を検討する。

- 外部入口: Cloud Run `caldav-proxy`(`caldav-prod-fukuro`, asia-northeast1)。
- proxyは `MKCALENDAR` のみ `POST + X-Caldav-Method: MKCALENDAR` へ変換し、共有secretを付けて
  Workerへ転送する。それ以外のメソッドとbodyは透過する。
- 本番実測: Cloud Runへ `MKCALENDAR` → 201、作成コレクションのDELETE → 204。
  PROPFIND → 207、PUT → 201、sync-collection REPORT → 207、DELETE → 204も同じ入口で成功。
- **Cloud Runの落とし穴**: `allUsers`へInvokerを付けるだけではアプリ用
  `Authorization: Basic` をGoogle ID tokenとして先に検査し、`Bearer invalid_token` 401にする。
  `--no-invoker-iam-check`(`run.googleapis.com/invoker-iam-disabled=true`)が必須。
- sync-tokenはproxyが付ける `X-Forwarded-Host/Proto` を基に発行し、Cloud Run URLを保つ。
  Worker内部URLを漏らすと次回REPORTのtoken baseが一致しないため、この往復を本番smokeで検証した。

## 実測から得た教訓(本作 presentation 層の要件)

### iOS のアカウント追加を阻む条件(2026-07-10 に1〜3、2026-07-11 に4を実測・修正して確認)

前作サーバーで iOS のアカウント追加が失敗し、Proxyman の復号キャプチャで原因を特定した。
iOS(accountsd)は正しい current-user-principal を受け取っても以下の不備で**破棄**し、
ハードコードされたフォールバックパス探索に落ちて失敗する:

1. **要求されたプロパティを黙って落とすと NG**(RFC 4918 §9.1)。accountsd は
   current-user-principal / principal-URL / resourcetype を要求し、前作は principal-URL を
   200 にも 404 propstat にも入れず無視していた → iOS が 207 全体を不信扱い。
   **本作の PROPFIND 実装は「見つからないプロパティは 404 propstat に列挙」を必須要件とする**
   (RFC 上も MUST。iOS はこれを実際に強制する)。principal-URL は current-user-principal と
   同値を返すのが安全(Apple クライアントは同義に使う)。
2. **href のパスセグメントはパーセントエンコードする**。前作は principal href の `@` を
   生のまま返していた(iOS 自身のフォールバック探索は `%40` を使う = iOS は href を
   正規化して扱う)。本作の href 生成は encodeURIComponent 相当を通すこと。
3. **207 の `<d:response>` の href はリクエスト URI と一致させる**(RFC 4918 §8.3)。
   前作は `PROPFIND /` への応答に `<d:href>/dav/</d:href>` をハードコード返却しており、
   iOS はこの不一致で応答全体を不信して current-user-principal を破棄した(2026-07-10 特定・
   修正第2弾)。本作の presentation は「応答 href = 正規化したリクエストパス」を機械的に保証する。
4. **207 応答は Content-Length 付きで返す(chunked だと破棄される)**(2026-07-11、
   ローカル開発環境の tunnel 経由で実測)。ローカル proxy(proxy/server.ts)が
   `response.body` ストリームをそのまま返すと Bun が Transfer-Encoding: chunked に
   再フレーミングし Content-Length が消える。応答ボディは本番とバイト単位で同一・
   ヘッダの意味的差分は CL の有無だけの状態で、iOS(accountsd/remindd/dataaccessd)は
   正しい current-user-principal を受け取りながら principal への OPTIONS に進まず、
   フォールバック探索(/ → /principals/ → /calendar/dav/{user}/user/)をループして
   「SSLに接続できません」→「アカウントが見つかりません」で失敗した。
   proxy を「全バッファ + Content-Length 明示」に修正して解消(iOS 成功実績のある
   Cloud Run 入口は GFE が CL を付けていたため本番では顕在化しなかった)。
   ユーザー向けエラーが SSL を指すのは誤誘導なので注意(TLS は正常だった)。

※ accountsd の探索は「要求3プロパティ(current-user-principal / principal-URL /
resourcetype)への完全な応答」を複数パス(/dav/ と /)で検分し、1つでも不備があると
正規チェーンを捨ててフォールバック(/principals/ → Google 形式)に落ちる、という
「全部正しくないと進まない」挙動。デバッグは Proxyman 復号キャプチャがないと事実上不可能
(サーバーログだけでは 207 の中身の不備が見えない)。

### 【重要】上記1〜4とは性質が異なる第5の条件 — サーバー側では直せない(2026-08-01 実測)

上記1〜4は前作/開発初期サーバーの実装不備であり、**サーバーを直せば消える**条件だった。
以下はまっさらな iOS Simulator に限って発生する別の現象で、**サーバーを直しても消えない**。
次にこの文書を読む人が「またサーバーのバグだ」と早合点しないよう、意図的に節を分けて記録する。

#### 症状

ユーザー追加アカウントが **1つも無い** iOS Simulator(新規作成直後)で、設定 → アプリ →
カレンダー → アカウント → アカウントを追加 → その他 → CalDAV アカウント を実行すると、
**サーバー検証は成功する**(iOS 側ログに `Authenticator determined credentials are valid` が
出る)のに、次画面の「カレンダー/リマインダー」トグル一覧が **空** になる。そのまま保存すると
データクラス0個 = 「停止中」のアカウントができる。

#### 回避策(実測)

1回目を **保存まで進めて** からそのアカウントを削除し、もう一度追加すると成功する
(**キャンセルでは駄目** — 保存という操作自体が要る)。一度どれか1つ CalDAV アカウントが
成立した端末では、**別ホストの2つ目以降は1回目から成功する**。

#### 対照実験(すべて新規作成した Simulator で実測)

| 条件 | 1回目でトグルが出るか |
|---|---|
| 新品 + 本作サーバー(`caldav.gigun-dev.workers.dev`) | ❌ |
| 新品 + 同上(事前にリマインダー/カレンダー App を起動して温めた) | ❌ |
| 新品 + Cloud Run プロキシ(`caldav-proxy-...run.app`。ポート 8443 に応答しない入口) | ❌ |
| 新品 + **無関係な他社 CalDAV サーバー**(Vikunja のデモ `try.vikunja.io`) | ❌ |
| 既に CalDAV アカウントが1つある端末 + 別ホスト | ✅ |

→ **無関係な他社サーバー(Vikunja)でも再現するので、本作の実装は原因ではない。** これが
「サーバー側で直せる条件」と本節を区別する決め手。

#### 根拠となる観測(実測)

- **失敗する1回目と成功する2回目(同一ホストへの delete→再追加)がサーバーへ送るリクエストは、
  6件でバイト単位に同一**(`.well-known/caldav` → `/dav/` → `OPTIONS {principal}` を 443/8443 の
  2経路ぶん)。**2回目はサーバーに追加の問い合わせを一切していない** — 判断材料は端末内の
  キャッシュ由来だと分かる。
- 両試行ともサーバーの応答は同一(301 / 207 / 204)。accountsd のログに
  `Authenticator determined credentials are valid` が出る。**検証自体は通っている。**
- **両試行とも `PROPFIND {principal}` にも `PROPFIND {calendar-home}` にも到達していない。**
  → 下記「成功時の探索・初回同期シーケンス」に記録した7ステップのうち4手目
  (`PROPFIND {principal}`)以降が起きていない。つまり**あの節の「トグル一覧が出る」は
  「コレクション列挙に成功した印」ではなく「サーバー検証 OK の印」だった**、という訂正が要る
  (あの節自体の観測 — 既存アカウントがある実機での7ステップ — は誤りではないが、
  「トグルが出る = コレクションを見つけた」という読みが誤りだったと今回分かった)。
- 検証成功の **1.00秒後**(5回中4回で 1.003〜1.009秒)に ACUI(アカウント設定 UI)が
  **自動保存** を走らせ、トグル画面は **その保存の後** に出る。「保存すると停止中のアカウントに
  なる」は独立した障害ではなく、トグルを1つも ON にせずこの画面を抜けた結果として自然に起きる。
- 成功時にだけ `com.apple.accounts.dom`(accountsd のデータクラス所有者ヘルパ)が remindd を
  起動している(`AAACCOUNTS` を含む LAUNCH EVENT)。観測5件で 5/5 一致。

#### なぜ7月の検証で気づかなかったか

7月の検証(本文書「検証環境」節)は **実機** で行っていた。実機には Apple ID やメールアカウントが
既に存在するため「ユーザー追加アカウントがゼロ」という状態にならず、この現象には当たらない。
**まっさらな Simulator に特有の、初回限定の現象。**

#### RFC との関係(実測と符合。原文 `docs/rfc/rfc6764.txt` §6 で確認)

> Once a successful account discovery step has been done, clients SHOULD cache the service
> details that were successfully used (user identity, principal-URL with full scheme/host/port
> details) and reuse those when connecting again at a later time.
> (`docs/rfc/rfc6764.txt` §6、L403-406)

「保存しないと2回目が通らない」という実測はこの規定と符合する(保存 = successfully used、
という解釈)。ただしこの一文は「成功後の再利用」を規定しているだけで、**「初回にトグルが
空になる」現象そのものの原因を説明するものではない**。RFC を満たすための iOS 内部実装
(データクラス所有権の初期化と自動保存のタイミング)は非公開であり、これ以上は推測の域を出ない。

#### 推論(未検証。実測と混同しないこと)

観測(`com.apple.accounts.dom` の remindd 起動タイミング、検証成功から自動保存までの
約1秒という短い猶予)から、「データクラス所有者ヘルパのコールドスタートが ACUI の自動保存
(約1秒後)に間に合わないレース条件」という説明が立てられる。**ただしこれは推論であり、
実測で確証したものではない。** サーバー応答をどう変えても関与しない層(そもそも
`PROPFIND {principal}` に到達していない)で起きているため、これ以上の要因分解には iOS
内部の計測が必要で、本調査の手段(Proxyman 復号キャプチャ)の範囲外。

#### 検証中に潰した仮説(短く記録する価値がある)

`:8843` ポートプローブのタイムアウト / MITM プロキシの証明書 / DAV compliance トークンの
不足 / 443+8443 の二重チェーン / リマインダー App の温め — **すべて実測で否定**。
「サーバー側で打てる手」を探して全部外した、という経緯自体が次の人の時間を守る。

#### 結論: サーバー側では対処不可

無関係な他社サーバー(Vikunja)でも再現し、かつ要求プロパティ・href 正規化・Content-Length
など上記1〜4でサーバー応答を変えて解決してきたレイヤに一切到達していない
(`PROPFIND {principal}` すら送られていない)。**この症状に対してサーバー実装でできることは
無い。** iOS 実機(既にアカウントがある環境)で検証するか、Simulator では「ダミーアカウントを
1回保存してから本番アカウントを追加する」という運用上の回避策で迂回するしかない。

### 同じ調査中に検出した独立のサーバー側課題(検出済み・対応中。上記の第5条件とは無関係)

上記の Simulator 限定現象そのものとは無関係だが、同じキャプチャ調査で見つかった実バグ
2件(別エージェントが修正中)。

- **`REPORT principal-search-property-set` に 404 を返している。** RFC 3744 §9.5
  (`docs/rfc/rfc3744.txt` L3128)は "Servers MUST support the DAV:principal-search-property-set
  REPORT on all collections identified in the value of a DAV:principal-collection-set property"
  と規定しており、404 は仕様違反。Apple のリファレンス実装(`ccs-calendarserver` の
  `simplugin/caldavclient.py`)のブートストラップがこの REPORT を投げる経路で観測。
- **`.well-known/caldav` の 301 に `Cache-Control` が無い。** RFC 6764 §5
  (`docs/rfc/rfc6764.txt` L218)の "Servers SHOULD set an appropriate Cache-Control header
  value ... in the redirect response" に対する未対応。

### 成功時の探索・初回同期シーケンス(2026-07-10、前作本番 + iOS 26.5 remindd で実測 — B1/B2 の一次データ)

リマインダーのみ有効でアカウント追加成功時の全シーケンス(User-Agent: remindd/3976):

1. PROPFIND /.well-known/caldav → 301(相対 Location: /dav/)。**最初から Basic 認証を preemptive 送信**(401 チャレンジは一度も発生しない)
2. PROPFIND /dav/(Depth:0)→ 207: current-user-principal 取得
3. OPTIONS {principal} → 204(Allow と DAV ヘッダの確認。**iOS は principal に OPTIONS を打つ**)
4. PROPFIND {principal}(Depth:0)→ 207。**要求14プロパティ**: calendar-home-set /
   calendar-user-address-set / current-user-principal / displayname / dropbox-home-URL /
   email-address-set / max-attendees-per-instance / notification-URL / principal-collection-set /
   principal-URL / resource-id / schedule-inbox-URL / schedule-outbox-URL / supported-report-set
5. OPTIONS {principal} → 204(再確認)
6. PROPFIND {calendar-home}(Depth:1)→ 207。**要求38プロパティ**(getctag / sync-token /
   supported-calendar-component-set / current-user-privilege-set / calendar-color 等。
   完全リストはキャプチャ参照)
7. MKCALENDAR {home}/{UUID}/ → **501**(→ C1。iOS はリマインダー用リストを作ろうとして失敗、1回リトライして断念)

> 2026-08-01 追記: 上記7ステップは「既に CalDAV アカウントがある実機」での観測であり、
> それ自体は正しい。ただし **まっさら Simulator の初回試行では 4 手目(`PROPFIND {principal}`)
> に到達する前に UI 側が自動保存へ進んでしまう**別の現象があり(サーバー実装非依存)、
> 「アカウント追加成功=このシーケンスを最後まで踏む」と早合点しないこと。詳細は上の
> 「【重要】上記1〜4とは性質が異なる第5の条件 — サーバー側では直せない」節を参照。

重要な行動特性:
- **iOS は https スキームのときのみ Basic を preemptive 送信する。平文 http では 401 が返っても資格情報を送らず探索を打ち切る**(失敗側キャプチャとの decisive diff)。
- アカウント追加失敗の主犯と疑った XML 不備(href 等)は、本番(未修正コード)で成功したことから決定打ではなかった。決め手はスキーム(https で正しく到達できること)。
- 8843/8008/8800 ポートプローブはプロキシ環境だと 10 秒×複数のタイムアウトになり UX を大きく悪化させる(直結なら即 RST)。

## 2026-07-10 キャプチャ解析で検出した問題

wrangler tail の `[CAP]` ログ 114 リクエスト(前作サーバー + iOS 26.5、Cloud Run proxy 経由)を
時系列再構築して解析。操作①〜⑭に対応付け、PUT 生 ICS 15 本を本作 parse→serialize で実測。

### 本作のバグ(修正済み)

- **I4 誤検知で iOS の日付リマインダーが PUT 拒否される(修正済み 2026-07-10)。**
  iOS の「期限日付のみ」リマインダーは `DTSTART;VALUE=DATE:d` + `DUE;VALUE=DATE:d`(同日=等号)を
  送る(real-ios/vtodo-completed.ics)。vtodo.ts の I4 は `compareDateValue(due,start) <= 0`(同値も違反)
  で、これを「DUE は DTSTART より後 MUST」違反として弾いていた → CalDAV precondition 層で iOS の
  日付タスクを一律拒否 = コア価値の iOS 対応を壊す。**`< 0`(DUE<DTSTART の逆転だけ違反)に緩和**。
  §3.8.2.3 の "later in time" は厳密には `>` だが、最も気難しいクライアント(iOS)が等号を常用する以上
  iOS 実挙動を優先(CLAUDE.md 方針)。invariants.test.ts の該当ケースも「同値→違反なし / 逆転→I4」に更新。

### ロスレス往復の実測(PUT 15 本)

- **意味論的往復は 15/15 成功**(parse→serialize→parse が構造 deepEqual、validate 違反ゼロ)。
- **オクテット等価は 11/15**。崩れた 4 本(put01/02/05/13)は **すべて折り畳み位置の差のみ**が原因で、
  プロパティ順の入れ替えや値の欠落ではない(A2 参照: iOS は 116B 日本語 SUMMARY を折らない等、
  75 オクテット厳守でない)。本作は格納時に生バイト保持なので実害なし。フィクスチャは
  オクテット等価群 4 本 + 折り畳み差異(冪等)群 2 本を real-ios/ に採用。

### サーバー応答の異常(前作サーバー起因 — 本作の課題ではないが記録)

- **PUT 403 が 2 件**(tasks/E87F4211、⑩⑫ の更新 PUT)。iOS が `If-Match: "<etag>"` 付きで更新 PUT
  したが前作サーバーが 403 を返した(初回 If-None-Match:* の作成は 201 成功)。おそらく ETag
  不一致を **412 Precondition Failed ではなく 403** で返しており、iOS はリトライして最終的に諦めた
  形跡(同 UID への PUT が複数)。→ 本作 presentation は「If-Match 不一致は 412、If-None-Match:*
  で既存ありは 412(RFC 4918 §12.1)」を厳守すること(403 で返すと iOS が回復不能)。
- **PROPFIND 401 が 24 件**。すべて remindd が Google 形式フォールバックパス
  `/dav/principals/gu.univ.morita%40gmail.com/`(正規は `caldav-user`)を叩いたもの。
  これは iOS の探索フォールバック挙動(B1 の「正規チェーン成立後も別 principal を投機的に探る」)で
  想定内。正規パスは全て 2xx。**リトライループにはなっていない**(各バースト 6 連 × 数回で収束)。

## 2026-07-12 キャプチャ第3ラウンド: VTODO/リマインダー実測(E-1 の一次資料)

方向性 E-1(chat から VTODO 読み書きする MCP ツール)の設計にあたり、iOS リマインダーの
VTODO 挙動を実測した(iOS 26.5 remindd、ローカル dev サーバー = `caldav-dev.097969.xyz` へ
CalDAV 接続、`DUMP_DAV_REQUESTS=1` でボディ採取)。**この節は「iOS リマインダーの
CalDAV 天井」を確定させる。以降 E-1/E-2 の tool 表面はこれを正とする。**

### D1. 優先度(PRIORITY)= 1/5/9(確定)

iOS UI の「低/中/高」を各1件で設定 → PUT の `PRIORITY:` 値: **低=`9` / 中=`5` / 高=`1`**。
RFC 5545 §3.8.1.9 の CUA マッピング(1-4=HIGH / 5=MEDIUM / 6-9=LOW)の端点そのもの。
**「緊急」という第4段階は存在しない**(UI にも無い)。作成時は PRIORITY 無し → 優先度設定で
**2回目の PUT に PRIORITY を追加**する2段構え(iOS の一般的な作成→属性追記パターン)。
→ create-todo は priority を 0-9 で受け、0=未設定はプロパティ省略(iOS の実データに揃える)。

### D2. フラグ・画像は CalDAV アカウントでは不可(iOS がグレーアウト・確定)

編集画面のツールバーで **日付/時刻・位置は有効(黒)、フラグ・カメラ(画像)はグレーアウト**
(押せない)。グレーアウト = iOS 自身が「このアカウント種別では非対応」と判断して無効化して
いる状態で、**サーバー側で何をしても解錠できない**(能力ネゴシエーションの余地なし)。
サブタスク・タグも同様(iCloud/CloudKit 限定)。→ **iOS 連携の天井 = 日付/時刻/位置/優先度/
繰り返し/基本 VALARM/完了**。フラグ・画像・サブタスク・タグは iOS には出せない(我々の
chat/MCP 面でだけ CATEGORIES/RELATED-TO 等として持つ拡張は将来可能だが iOS には映らない)。

### D3. iCloud リマインダー = CloudKit 同期(CalDAV 非経由・確定)

Proxyman 復号キャプチャで確認: iPhone の iCloud 宛は全て `gateway.icloud.com`(証明書
ピンニングで復号不可 = CloudKit)。`p125-caldav.icloud.com`(iCloud の CalDAV)には
iPhone からの CalDAV リクエストが**一切飛ばない**(Mac 由来の CONNECT のみ)。
→ **iCloud リマインダーのリッチ機能(タグ/サブタスク/フラグ/画像)は Apple 自身が CalDAV で
運んでいない**(CloudKit 専用)。よってサードパーティ CalDAV サーバーがそれらを iOS UI に
出せないのは構造的必然。gateway をこじ開ける価値は無い(仮に復号できても CloudKit 独自形式で
CalDAV 表現は存在しない)。

### D4. 反復 VTODO の完了モデル = マスター前進 + 完了スナップショット分離(確定)

毎週(BYDAY=SU,SA, UNTIL=20260731)の反復 VTODO を1 occurrence ずつ完了 → iOS は完了ごとに
**2つの PUT** を打つ:

1. **完了スナップショットを新 UID・新リソースで PUT**: `STATUS:COMPLETED` + `COMPLETED:<UTC>` +
   `PERCENT-COMPLETE:100`、その回の DTSTART/DUE、**RRULE を除去**、VALARM はコピー
   (fixture: `vtodo-recurring-completed-instance.ics`)。
2. **マスターを同一 UID で前進 PUT**: DTSTART/DUE を**次の occurrence へ進める**、RRULE 維持、
   STATUS を NEEDS-ACTION に戻す。マスターの DUE 推移を実証: `7/12 → 7/18 → 7/19 → 7/25 →
   7/26 → (最終 occurrence 完了でマスター自身が STATUS:COMPLETED)`
   (fixture: `vtodo-recurring-master.ics`)。

→ **RECURRENCE-ID オーバーライド方式ではない**(VEVENT の A5 とは別モデル)。単発 VTODO の
完了は3点セット(STATUS/COMPLETED/PERCENT-COMPLETE)のみ。**slice ② の CompleteTodo は
反復のとき「新 UID で完了スナップショット作成 + マスターの DTSTART/DUE 前進(無ければ
COMPLETED)」を実装する**(拒否ではなく iOS 忠実に)。

**2026-07-13 V8/B-2 実測で更新(本番 D1)**:
- **最終 occurrence も snapshot を作る + マスターは UNTIL を越えた次ステップへ前進して STATUS:COMPLETED**
  (RRULE 維持)。当初の「最終回はスナップショット無しでマスターその場完了」は誤りだった
  (`FREQ=DAILY;UNTIL=20260714`・07-13/07-14 完了 → snapshot 2件 + マスター 07-15 COMPLETED)。
  → ②-c を「毎回 snapshot + 前進、系列終了なら STATUS を COMPLETED」に均一化(`711d7c4`)。
- **iOS は「繰り返し N 回」を COUNT ではなく UNTIL(計算した終了日)で保存する**(B-2 実測: 「2回」の
  リマインダーが `FREQ=DAILY;UNTIL=<終了日>` になった)。**iOS は RRULE に COUNT を一切出さない**。
  → 我々の COUNT 生成(タスク③ create)・COUNT 完了処理(②-c)は **iOS 忠実性の対象外=自前機能の
  内部整合のみ**。iOS 側に COUNT の実測基準は存在しない(照合不能=宿題クローズ)。

> 2026-07-13 更新(②-c 実装時の確定): 上記「最終 occurrence 完了でマスター自身が
> STATUS:COMPLETED」は iOS 実機キャプチャの記述だが、②-c の実装スコープでは
> **反復を実際に最後の occurrence まで完了させて完了リストの件数を数える実機検証は
> 未実施**(サーバー実装が iOS の観測どおりに振る舞うかの再現確認が残っている)。
> `advanceMasterToNextOccurrence`(domain/ical/semantics/vtodo-recurrence.ts)が
> exhausted を返したときは、②-c では「スナップショットを作らずマスターへ直接
> `applyCompletion`(単発完了と同じ)」を採用した — 上記の観測記述と整合する設計だが、
> 「最終回だけ完了スナップショットが作られない」という非対称さが本当に iOS の期待と
> 一致するかは、次回の実機検証項目として残す(反復 VTODO を UNTIL/COUNT の最後まで
> chat から完了させ、iOS 側の完了リストに何件表示されるかを数える)。

> 2026-07-13 追記(本番 D1 実機検証 V3・CAP-RRULE2/FREQ=DAILY で採取): iOS は反復完了で
> マスターを前進させるとき、DTSTART/DUE だけでなく **VALARM の絶対トリガー
> (`TRIGGER;VALUE=DATE-TIME:<UTC>`)も同じ絶対時間差だけ前進**させる。実測:
> 前進前マスター `DTSTART;TZID=Asia/Tokyo:20260713T010000` / VALARM
> `TRIGGER;VALUE=DATE-TIME:20260712T160000Z` → 前進後マスター
> `DTSTART;TZID=Asia/Tokyo:20260714T010000` / VALARM
> `TRIGGER;VALUE=DATE-TIME:20260713T160000Z`(ちょうど +86400 秒、DTSTART の日次前進と同じ差)。
> 一方、**完了スナップショット側の VALARM はその回の時刻のまま**(前進させない)— D4 本文の
> スナップショットは「その occurrence を切り出した単発 VTODO」なので、絶対トリガーもその
> occurrence の値を保持するのが正しい。相対トリガー(`TRIGGER;RELATED=START/END:±PT..`)は
> DTSTART/DUE に自動追随するため対象外。位置アラーム(`X-APPLE-PROXIMITY` を持つ VALARM。
> D5 参照)はダミー過去 TRIGGER のままで前進しないことも確認済み(iOS 自身が前進させていない)。
> → `advanceMasterToNextOccurrence`(domain/ical/semantics/vtodo-recurrence.ts)に
> `advanceAbsoluteAlarmTriggers` を追加してこの前進を実装(E-1 スライス②-c フォローアップ)。
> `buildCompletionSnapshot` 側は無変更(現状のまま iOS 一致)。

> 2026-07-13 追記(V2 実機で判明した別経路の欠落・上記 V3 追記とは独立): 反復完了の前進とは別に、
> **`update-todo` で単に due を動かすだけの操作でも VALARM 絶対トリガーが取り残される**ことが
> V2 実機検証で判明した(iOS ネイティブは due を変えるとアラームも一緒に動くが、それまでの
> UpdateTodo 実装は patchVTodoFields で DTSTART/DUE だけを書き換え、VALARM には触れていなかった)。
> 上記の「反復前進」も「due 変更」も本質的には同じ変換(絶対トリガーを絶対時間差ぶん shift する)
> なので、`advanceAbsoluteAlarmTriggers` を `vtodo-recurrence.ts` から `vtodo-patch.ts` の
> `shiftAbsoluteAlarmTriggers` として共有化し、`update-todo.ts` の execute() で
> `input.due` 指定時に「旧 DUE(無ければ旧 DTSTART)→ 新 due(start-of-day)」の絶対エポック差を
> shiftMs として適用するようにした(patch 直後・status 分岐より前 — 反復完了経路
> `completeRecurringTodo` に渡る `masterVtodo` にもこの shift 済みの状態が伝播する)。
> **時刻付き→終日(DATE)変換の近似(限界)**: due を「時刻付き→終日」に変える update では、
> 新 due の「インスタンス」は start-of-day を採るしかない(create/update は現状 DATE の due しか
> 生成できない既存制約と同じ)。結果アラームは「旧 due 時刻から (新 due の start-of-day − 旧 due
> の絶対時刻) だけ動いた絶対時刻」になり、iOS が実際に終日リマインダーを鳴らす時刻(ローカル既定
> 9:00 等)とは一致しない可能性がある。ロスレス・オフセット保存の一貫規則を優先した割り切りとして
> 許容する(詳細は `src/application/usecases/update-todo.ts` の `dueShiftMillis` JSDoc)。

> 2026-07-13 追記(V8 本番実機実測で確定): 248行目以降の「未確定事項」が確定した。
> **iOS は最終 occurrence もスナップショット作成 + マスター DTSTART/DUE を UNTIL 越えの
> 次の生ステップへ前進 + STATUS:COMPLETED(RRULE は UNTIL 含め維持)** という、非最終回と
> 同じ2リソースモデルで扱う。本番 D1 実機実測(反復・`FREQ=DAILY;UNTIL=20260714`・毎日・
> 終日・VALARM 無し・07-13/07-14 の2 occurrence を chat から完了 → マスター
> `DTSTART/DUE=07-15`・`RRULE:FREQ=DAILY;UNTIL=20260714`(不変)・`STATUS:COMPLETED`・
> 完了スナップショットが2件(07-13 分・07-14 分))。「最終回だけスナップショットが
> 作られない」という旧設計上の非対称さは実機と食い違っていたことが分かった。
> これを受け、`advanceMasterToNextOccurrence`(domain/ical/semantics/vtodo-recurrence.ts)を
> 「常に次の生ステップ(UNTIL/COUNT を無視した FREQ 上の次)へ前進し、境界を越えたかどうかは
> `seriesEnded` フラグで返す」契約に変更し、`completeRecurringTodo`
> (application/usecases/recurring-completion.ts)は常に2 PUT(スナップショット +
> 前進マスター)を行うよう均一化した。STATUS の決定(NEEDS-ACTION か COMPLETED か)は
> `seriesEnded` を見て呼び出し側が行う。
> **⚠️ 2026-12-25 訂正(iOS 27.3 の純正で実測)**: この「確定」は、chat から(つまりサーバーの実装で)完了した項目を
> 見たもので、純正が完了したときの PUT ではない。純正で完了すると、最終 occurrence は**スナップショットを作らず、
> マスターをその場で COMPLETED にする**(DTSTART/DUE も RRULE も不変)。期限を過ぎた回からは**今より後の最初の回**へ進み、
> COUNT は完了ごとに 1 減る。詳細は [19](19-ios-client-recurring-completion.md)。サーバー側の実装は、まだ合わせていない。
>
> **2026-12-26 追記**: サーバーの完了(`complete-todo` と `update-todo` の COMPLETED)を 19 に合わせた。上の 2 段落の
> 「`seriesEnded`」「常に 2 PUT」は、今の実装ではない。最終回は 1 PUT で、控えは作らない。直後の COUNT の推定も
> 使っていない(最終回は `RRULE` を書き換えない)。
>
> **COUNT 最終回の RRULE 扱いは実機未検証の推定**: 今回実機実測できたのは UNTIL 系列のみで、
> COUNT 由来で今回が最後だった occurrence(`rrule.count <= 1`)の RRULE 書き戻しは、UNTIL 系列と
> 平仄を合わせて「count を減算せず不変に保つ」という推定を採用している(可逆な判断。
> `vtodo-recurrence.ts` の実装コメント参照)。COUNT 系列の実機実測が取れ次第、直す可能性がある。

### D5. VALARM(VTODO のアラーム)は保持可(確定)

iOS は VTODO に VALARM を付ける2形態を実測: **時刻アラーム**(`ACTION:DISPLAY` +
`TRIGGER;VALUE=DATE-TIME:<絶対 UTC>` + `X-WR-ALARMUID`。iOS は相対 TRIGGER でなく絶対時刻で送る)/
**位置アラーム**(ダミー過去 TRIGGER + `X-APPLE-PROXIMITY:ARRIVE` + `X-APPLE-STRUCTURED-LOCATION` +
`geo:`。RFC 9074 の PROXIMITY でなく Apple 独自 = A9 と一致)。我々のドメインは `vtodo.ts` の
`alarms()` で集約し X-APPLE-* を生値保持(A1 のロスレス方針)。**保持・往復は確定でできる**。
ただし「**サーバー発の**(MCP で作った)VALARM を iOS が実際に鳴らすか」は未検証(create-todo に
アラーム引数を足すときの宿題。iOS が自作項目のアラームしか鳴らさない可能性がある)。

> 2026-07-13 追記: create-todo の `alarm` 入力(offset ISO8601)から、上記の実測形式
> (`ACTION:DISPLAY` + `DESCRIPTION:Reminder` + `TRIGGER;VALUE=DATE-TIME:<絶対 UTC>` +
> `UID`/`X-WR-ALARMUID` 同値)を素直に再現する VALARM 生成を実装した
> (`src/domain/ical/semantics/vtodo-write.ts` の `VTodoFields.alarm` /
> `src/application/usecases/create-todo.ts`)。相対トリガー・複数 VALARM・位置アラームは
> 対象外(絶対時刻の DISPLAY アラーム1個のみ)。絶対 UTC トリガーのため VTIMEZONE 生成は
> 不要(時刻付き due の VTIMEZONE 問題=D11/V6 とは別スコープ)。
> **V5 実機検証(サーバー発 VALARM を iOS が実際に鳴らすか)はまだ未実施** — 手順案:
> ①`create-todo` を `alarm` に「数分後(例: 現在時刻+3分)」の offset ISO8601 を指定して呼ぶ
> (due は無しでも可 — due と alarm は独立)。②iOS 実機のリマインダーアプリで初回同期を待つ
> (B1/B2 シーケンス、通常数秒〜数十秒)。③指定時刻に通知(バナー/ロック画面)が鳴るかを
> 目視確認する。④鳴らない場合は「iOS が自作項目のアラームしか鳴らさない」仮説を検証するため、
> 同じ VTODO を iOS 側でいったん編集(タイトル変更等)してから再度 due/alarm を確認する
> (iOS 側の「所有」操作を挟むと鳴るようになるか、の比較)。

### D6. コレクションのリネーム・色変更(PROPPATCH)は対応済み(確定)

タスクリストの名前・色を iOS で変更 → **PROPPATCH が 207 Multi-Status で成功**:
リネーム=`<A:displayname>` / 色=`<D:calendar-color symbolic-color="green">#83D754</D:calendar-color>`
(iOS は6桁 `#RRGGBB` を送る。`apple-color.ts` VO は #RRGGBBAA/#RRGGBB 両対応)。
フラグ/画像と違いグレーアウトされず通る = コレクションのメタ変更は iOS 連携の対応範囲内。
処理は `UpdateCollectionProperties` UC + `app.ts:592` の PROPPATCH 経路。

### D7. ローカル D1 のマイグレーション未適用インシデント(記録)

このラウンド初回、全 PUT が `D1_ERROR: table calendar_objects has no column named
first_occurrence` で 500 になった。ローカル dev D1 に 0002(occurrence 索引)未適用が原因
(本番マイグレーションギャップ 2026-07-12 の**ローカル版**)。`make migrate-local` で 0002/0003
適用して解消。→ 教訓: 新環境/リセット後は `make migrate-local` を忘れない(本番は deploy に
組み込み済みだがローカルは手動)。

### D8. 我々が作った VTODO を iOS が編集/完了できる(往復健全性・確定・V7)

MCP `create-todo` で作った VTODO(UID d3ee8879、`DTSTART;VALUE=DATE=DUE;VALUE=DATE:20260715`、
`PRIORITY:1`、PRODID=我々の `-//gigun-dev//caldav//EN`)を iPhone で編集・完了 → iOS は我々の
ICS を**素直に読み書き**した(server→iOS→server の往復健全性を実証):

- **更新 PUT に `If-Match: "<我々のサーバーの ETag>"` を付ける**。iOS が我々の todo を読み、
  我々の ETag を受け取り、それを If-Match で返す = 我々の ETag 計算は iOS 互換。
  → slice ② の UpdateTodo/CompleteTodo は **must-match で受ける**(read→patch→If-Match PUT)。
- 我々の出力を保持: UID / SUMMARY / **DTSTART=DUE(終日)** / PRIORITY:1。編集で DESCRIPTION 追加。
  iOS は PRODID を自分のに差し替え、`CREATED`/`LAST-MODIFIED`/`X-APPLE-SORT-ORDER` を補完
  (我々は未出力だが iOS が足す = 我々の最小出力で問題なし)。
- **SEQUENCE は付けない**(iOS は todo 編集で SEQUENCE を増分しない)→ UpdateTodo も **SEQUENCE
  据え置きで iOS 準拠**。
- 完了(単発)= STATUS:COMPLETED + COMPLETED + PERCENT-COMPLETE:100 の3点セット(If-Match 付き)。
- 削除(V4)= iOS の DELETE は **If-Match を付けず無条件**(4件実測)→ delete-todo は ETag 条件必須にしない。

→ **create-todo の出力は iOS と完全相互運用**。DTSTART=DUE の終日表現・我々の PRODID を iOS が
問題なく受ける = `buildVTodoCalendar` の設計判断が実機で裏取りされた。**slice ②(update/complete/
delete)の仕様は実データで確定**。残る未検証は V2/V3(完了を**我々から**書いたとき iOS に反映されるか、
単発/反復)・V5(サーバー発 VALARM が鳴るか)・V6(時刻付き due の VTIMEZONE)で、いずれも
slice ② 以降のコードができてからの server→iOS 検証。

### D9. サーバー発 VTODO のプロパティ生成方針(確定・E-1 スライス②-a)

D8 で「我々の最小出力(UID/DTSTAMP/SUMMARY/DESCRIPTION/DTSTART/DUE/PRIORITY のみ)でも iOS は
問題なく読む(CREATED/LAST-MODIFIED/X-APPLE-SORT-ORDER は iOS 側が補完)」ことが実証された。
一方で MCP からの一覧・完了操作を agentic に成立させるには、サーバー自身がこれらを積極的に
生成しておく方が体験がよい(iOS 補完待ちにしない)。以下の基準で生成範囲を確定する:

**生成基準**: 「RFC 定義 + iOS 使用 + 忠実維持できる → 積極生成 / ベンダー拡張は保持のみ、ただし
意味を解読でき忠実再現できるものは生成可」(2026-07-12 ユーザー確定)。

- **全書き込み(create・update 共通)**: `LAST-MODIFIED`(§3.8.7.3)・`DTSTAMP`(§3.8.7.2)を
  操作時刻(now, UTC)で upsert する。
- **create のみ**:
  - `STATUS:NEEDS-ACTION`(§3.8.1.11 の初期値)。
  - `CREATED`(§3.8.7.1、"Date and Time of Creation")。
  - `CALSCALE:GREGORIAN`(§3.7.1、VCALENDAR プロパティ)。iOS 実機の VCALENDAR に必ず含まれる。
  - `X-APPLE-SORT-ORDER`(ベンダー拡張。RFC 定義ではないが、iOS 実機キャプチャで構造を
    実測・デコードできた — CFAbsoluteTime(2001-01-01T00:00:00Z 起点秒)= unixSeconds − 978307200。
    実測: create 2026-07-12T11:48:30Z(unix 1783856910)→ 805549710。「意味を解読でき忠実再現できる
    ベンダー拡張」の実例として積極生成の対象に含める)。
- **完了のみ**(②-c で使用予定): `COMPLETED`(§3.8.2.1、"the value MUST be specified as a date
  with UTC time" — UTC DATE-TIME MUST)・`PERCENT-COMPLETE:100`(§3.8.1.8)。
- **生成しない**: `SEQUENCE`(§3.8.7.4)。D8 の実測どおり iOS は todo 編集で SEQUENCE を増分せず、
  我々も付けない(付けないことで iOS 挙動と揃う)。SEQUENCE 管理はスケジューリング(方向性 B、
  RFC 6638/5546)に必要になった段階で導入する。
- **update は保持(ロスレス)**: `CREATED`・`X-APPLE-SORT-ORDER`(共に「作成時点」の情報)と、
  この UC が関知しない未指定プロパティ(VALARM・X-APPLE-* 等)には触らない。CREATED を更新の
  たびに今へ書き換えるのは「作成日時」という意味を壊す。

実装は `src/domain/ical/semantics/vtodo-stamp.ts`(`stampCreate`/`stampUpdate`)に一本化し、
生成プロパティの「何を・いつ触るか」の判断がユースケースごとに分散しないようにする。

### D10. サーバー発の反復 VTODO 生成方針(確定・タスク③)

D4(反復 VTODO の完了 = マスター前進 + 完了スナップショット分離)はこれまで「iOS 実機が
送ってきた反復マスター」に対してのみ動いていた(complete-todo.test.ts は real-ios フィクスチャ
経由)。タスク③では chat から「毎日/毎週〜」のようにゼロから反復リマインダーを作れるように
`create-todo` に `recurrence` 入力を追加した。この節はその生成方針を記録する。

- **until は DATE 型で出す(DTSTART と値型を揃える)**。根拠は RFC 5545 原文
  `docs/rfc/rfc5545.txt` §3.3.10(2255〜2266行付近):
  > The value of the UNTIL rule part MUST have the same value type as the "DTSTART"
  > property. ... if the "DTSTART" property is specified as a date with local time,
  > then the UNTIL rule part MUST also be specified as a date with local time. ...
  > the UNTIL rule part MUST be specified as a date with UTC time.
  我々の `buildVTodoCalendar` は due 指定時に DTSTART を常に `VALUE=DATE` で立てる
  (D9 以前からの iOS 実機キャプチャ準拠の方針)。よって RRULE の UNTIL も DATE 型に固定する
  ことで値型不一致(update-todo.ts で先に踏んだ同種の罠 = values/recurrence-rule.ts の I6 の
  不変条件)を最初から作らない設計にした(MCP 入力の `until` は "YYYY-MM-DD" のみを受け付け、
  DATE-TIME 版の UNTIL を選べる余地自体を無くしてある)。
- **VALARM はサーバー発では生成しない**。反復であっても単発の CreateTodo と同じ方針
  (D9 のスコープどおり。サーバー発アラームの実機挙動は未検証のため踏み込まない)。
- **weekdays(BYDAY 序数無し)は weekly 主用途に限定**。RFC 上 monthly/yearly も BYDAY を
  持てるが、序数付き BYDAY(2MO 等)としての用法であり、序数無し BYDAY を monthly/yearly に
  付けたときの意味は仕様上曖昧(recurrence-rule.ts の I 系検証も序数付き BYDAY だけを
  monthly/yearly 限定にしている=序数無し BYDAY は素通りする)。chat からのゼロ知識入力で
  この曖昧さを黙って解釈するより安全側(誤反復パターンを黙って作るより失敗させる)を選び、
  weekly 以外に weekdays を指定したら `RecurrenceWeekdaysRequireWeeklyError` で明示的に拒否する
  (application/usecases/create-todo.ts)。monthly/yearly の曜日指定が必要になったら、そのとき
  専用の入力語彙(序数付き)を別途設計する。
- **recurrence は due 必須**。RRULE は DTSTART をアンカーにする(§3.8.5.3)。我々の実装は
  due がそのまま DTSTART/DUE の値になるため、due 無しに RRULE だけを立てることができない。
  `RecurrenceRequiresDueError` で application 層が本線として弾き、
  `buildVTodoCalendar`(domain 層)側にも同じ契約の防御的 throw を置いた(呼び出し側のバグを
  捕まえる最終防衛線。二重防御の設計判断は他の防御的 throw と同じ扱い)。
- **反復完了は「我々が作ったマスター」でも成立する**ことを e2e 的に確認した
  (test/application/create-todo.test.ts「反復付き create → complete-todo」)。D4 の実装
  (recurring-completion.ts)は元データが iOS 発か我々発かを区別せず RRULE の有無だけで
  分岐するため、当然の帰結ではあるが回帰確認として明示的にテストしておく。

### D11. 単発 VTODO の occurrence bounds 不整合 / 反復 VTODO due 変更の UNTIL 型不一致(修正・2026-07-13)

本番実測(単発終日 VTODO: DTSTART=DUE=2026-12-23, CREATED=2026-07-12。「時刻付き due で
作成→update-todo で due を終日に変更」という経緯)で D1 索引列 first_occurrence が
CREATED 相当(07-12)になっていた。RFC 4791 §9.9 の VTODO 実効値表(`docs/rfc/rfc4791.txt`
L5104-5137)を原文で読み直すと、CREATED/COMPLETED は DTSTART・DUE がどちらも無い行にしか
登場しない — occurrence-bounds.ts の旧実装(存在するプロパティ全部の min/max を取る)は
表の行の優先順位を無視して CREATED を無条件候補に混ぜており、これは表と食い違う実装
バグと判断した。表の行ごとに一意に決める実装に直した(`computeVTodoBounds`)。
単発なら first=last=DUE(DTSTART も同時にあれば同じ扱い、DUE 単独/DTSTART 単独は退化点)
になり、CREATED 単独のみのケースは条件式が `end > CREATED` で上限が無いため
`last=OCCURRENCE_INDEX_MAX`(VEVENT の無限反復と同じ扱い)にした。

同じ「due 変更」経路で D10 が予告していた罠(update-todo.ts で先に踏んだ同種の罠)も
実際に発生を確認した: iOS 発の反復マスター(DTSTART;TZID=...(DATE-TIME) +
RRULE UNTIL=...Z(DATE-TIME))の due を chat 経由で終日(DATE)に変更すると、
`patchVTodoFields` が DTSTART/DUE を DATE にする一方 RRULE の UNTIL は DATE-TIME のまま
残り、PutCalendarObject の事前条件 I6(§3.3.10 UNTIL 値型一致 MUST)違反で 412 相当の
エラーになっていた。`vtodo-patch.ts` に `untilToDateIfNeeded`(due 分岐の直後にのみ呼ぶ
内部ヘルパー)を追加し、RRULE があり UNTIL が DATE-TIME なら日付部分だけ残して DATE 化
するようにした(RRULE 無し/UNTIL 無し/既に DATE なら不変)。create 側の
`buildVTodoCalendar` が最初から UNTIL を DATE で出す方針(D10)と対称になるよう、
domain/semantics 層(patchVTodoFields と同じファイル)に置いた — application 層
(update-todo.ts)に置くと「DTSTART が DATE なら UNTIL も揃える」という I6 由来の
domain 制約の知識が application 層に漏れてしまうため。

## 結果の還元先

- **フィクスチャ**: A1〜A5 のキャプチャ ICS を `test/domain/ical/fixtures/` に実データとして
  追加(既存の再現データは残す — 由来をファイル冒頭コメントに書き分ける)。
- **図**: 覆った仮定は 03(不変条件・注記)/ 05(細則)を先に修正 → コード・コメントの順。
- **B2 の実測リスト**: CalDAV リソース層の PROPFIND 実装(presentation のマッピング表)の
  一次資料にする。
- 各項目の結果はこの表の「結果」列に日付付きで記録する(検証済みの証跡を残す)。

## V5 実機結果(確定・2026-07-13)

D5(サーバー発 VALARM を iOS が実際に鳴らすか)を実機で検証: **iOS はサーバー発 VALARM でも
通知する(確定)**。MCP `create-todo` の(当時の)独立 `alarm` 入力で作った VTODO
(`ACTION:DISPLAY` + `TRIGGER;VALUE=DATE-TIME:<絶対 UTC>` + `UID`/`X-WR-ALARMUID` 同値の
1個の DISPLAY アラーム)が、iOS 側での「所有」操作(タイトル変更等の編集)を挟まずに
指定時刻へ通知(バナー)を出した。D5 の懸念(「iOS が自作項目のアラームしか鳴らさない」仮説)
は否定された。

## V6: 時刻付き due の統合(実装・2026-07-13)

V5 の確定を受け、時刻付き due(DATE-TIME;TZID)を独立 alarm フィールドとは別物として
残さず、**due に統合**した。

- **概念ミスマッチの解消**: V5 以前は「時刻付き due 自体は VTIMEZONE 生成器が無く未対応」
  だったため、その回避として「due とは独立の alarm 入力(offset ISO8601)」を追加していた
  (D5 の 2026-07-13 追記部分)。しかし V5 で「サーバー発 VALARM は鳴る」ことが確定した以上、
  「時刻付き due = その時刻に通知する」という自然な意味を持たせられるようになった。
  独立 alarm フィールドは概念として本来不要だった回避策であり、V6 で撤去して
  due(DATE-TIME)に一本化した(`CreateTodoInput.alarm` / `InvalidAlarmError` を削除。
  MCP `create-todo` の `alarm` 引数も撤去。未リリース内部 API のため後方互換コストはゼロ)。
- **VTIMEZONE 生成の新設**: `src/domain/ical/timezone/vtimezone-write.ts` に
  `buildVTimezone(ianaId, window)` を追加。窓内にオフセット遷移(DST)が無いことを
  `zoneHasOffsetTransitions`(stepDays=10 でのプロービング)で確認し、無ければ RFC 5545
  §3.6.5 準拠の最小 VTIMEZONE(STANDARD 1本、`DTSTART:19700101T000000` 固定・
  `TZOFFSETFROM=TZOFFSETTO`)を返す。遷移があれば `UnsupportedTimeZoneError` で拒否する
  (**Phase 1 は固定オフセットゾーンのみ**。DST ゾーンの STANDARD+DAYLIGHT ペア + RRULE/RDATE
  による遷移規則生成は Phase 2 でスコープ外 — 中途半端に不正確な VTIMEZONE を黙って出す
  リスクの方が、機能が無いことより有害と判断した)。
- **due の判別 union 化**: `VTodoFields.due` を
  `{type:"DATE", raw} | {type:"DATE-TIME", raw, tzid}` に変更(`src/domain/ical/semantics/vtodo-write.ts`)。
  旧 `dueValueType?: "DATE"` 限定・DATE-TIME reject throw は撤去した(理由: V6 で対応した以上、
  未実装ゆえの回避策を残す理由が無い)。DATE-TIME のとき `vtimezone: Component` を必須にし
  (§3.6.5 違反の防御的 throw)、VCALENDAR の components 先頭(VTODO より前)に置く
  (iOS 実機キャプチャの並び — `real-ios/vtodo-recurring-master.ics` 実測どおり)。
- **application 層(`create-todo.ts`)**: due 入力を `DATE_ONLY_RE`(YYYY-MM-DD)/
  `DATE_TIME_LOCAL_RE`(YYYY-MM-DDTHH:MM:SS、offset 無し壁時計)で判別。offset 付き ISO8601
  (`Z`/`+09:00` 等)は明示的に拒否する(offset だけでは TZID を一意に逆引きできないため —
  `InvalidDueError` のコメント参照)。時刻付き due には `timeZone` 引数が必須
  (暗黙 UTC フォールバック禁止。省略は `DueTimeZoneRequiredError`、不正 IANA 名は
  `InvalidTimeZoneError`)。VTIMEZONE の窓は `[due − 400日, ホライズン + 400日]`
  (ホライズンは recurrence の UNTIL があればその瞬間、無ければ due + 3年)。VALARM の
  TRIGGER は due 時刻の絶対 UTC(§3.8.6.3 trigabs は UTC MUST)を自動生成する(時刻付き due
  には常に VALARM が付く。任意指定ではない)。
- **UNTIL 値型の分岐(I6)**: `buildRecurrenceRule` を「due が DATE なら UNTIL も DATE」
  「due が DATE-TIME なら UNTIL も UTC DATE-TIME(due と同じ壁時計時刻を UNTIL の日付に
  適用して UTC 化)」に分岐させた(§3.3.10「UNTIL は DTSTART と同じ値型」— update-todo.ts で
  先に踏んだ同種の罠[D11]と同じ不変条件)。
- **テスト**: iOS 実機の時刻付きリマインダー ICS(タスク仕様で渡された実データ)を
  `test/domain/ical/fixtures/real-ios/vtodo-timed-due.ics` に保存し、`buildVTodoCalendar`
  出力との構造比較テスト(`test/domain/ical/vtodo-write.test.ts`)、`vtimezone-write.ts` の
  単体テスト(`test/domain/ical/vtimezone-write.test.ts`)、`create-todo.ts` の統合テスト
  (`test/application/create-todo.test.ts`)を追加。DST ゾーン・分単位オフセットゾーン
  (Asia/Kathmandu +05:45)・offset 付き ISO8601 拒否・timeZone 欠落/不正・UNTIL 値型分岐を
  カバーする。
- **実機検証(合格・2026-07-13)**: 本番 MCP(`caldav.gigun-dev.workers.dev/mcp`、OAuth 経由)を
  chrome-devtools で駆動し `create-todo`(`due:"2026-07-14T09:00:00"` + `timeZone:"Asia/Tokyo"`)を実行。
  - **サーバー出力(本番 D1 の生 ICS で確認)**: 生成 VTIMEZONE は
    `TZID:Asia/Tokyo` / `STANDARD` / `DTSTART:19700101T000000` / `TZOFFSETFROM=TZOFFSETTO=+0900` で
    VTODO より前に配置。`DTSTART;TZID=Asia/Tokyo:20260714T090000` = `DUE;TZID=...`(同値)。
    VALARM は `ACTION:DISPLAY` / `DESCRIPTION:Reminder` / `TRIGGER;VALUE=DATE-TIME:20260714T000000Z`
    (JST 09:00 = UTC 00:00 の絶対 UTC)/ `UID`==`X-WR-ALARMUID`。RRULE 無し(Case E の
    frequency 既定 `none` が効いて recurrence 未送信)。MCP 応答も `due:"2026-07-14T09:00:00+09:00"`・
    `isAllDay:false` で往復一致。
  - **iOS 実機**: リマインダーアプリで**時刻付き期限が正しく表示された**(生成 VTIMEZONE
    `DTSTART:19700101T000000` 形を iOS が正しく解釈)。①表示 = 合格。②通知は V5 で確定済みの
    同形 VALARM(絶対 UTC TRIGGER)なので発火は確実(ユーザー判断)。③編集往復での VTIMEZONE 保持は
    lossless PUT(②-b で実証済み)により担保。
- **Case E(繰り返さない選択)も本番で確認**: `create-todo` の recurrence.frequency が既定 `none` で
  表示され、`none` のまま送ると RRULE 無しの単発 VTODO になった(Inspector 手動フォームの
  `{frequency:""}` バグを presentation 層で吸収)。
- **Phase 2(DST ゾーンの VTIMEZONE 生成)は未着手**。America/New_York 等は
  `UnsupportedTimeZoneError` で明示的に拒否される。

## 場所機能の完了定義(2026-07-23 ユーザー裁定・#51 Phase 1)

「場所」を中途半端に載せるのではなく、iOS のどの画面で意味を持つかを完了定義にする。
サーバーが書く場所情報は、次の3条件を満たしたときだけ「完成」とみなす:

1. **VEVENT の場所 = iOS カレンダーの表示で意味を持つ。** X-APPLE-STRUCTURED-LOCATION
   (geo + X-TITLE)を書くことで、iOS カレンダーのイベント詳細に地図ピン/経路案内が出る。
   geo が取れないときは LOCATION テキストへ degrade する(既存 C8 の author 規約どおり)。
2. **VTODO の場所 = iOS リマインダーの位置通知(geofence)で意味を持つ。** 単なる LOCATION
   テキストではなく **proximity VALARM**(`X-APPLE-PROXIMITY` + 番兵 TRIGGER +
   `X-APPLE-STRUCTURED-LOCATION`(REFERENCEFRAME=1 付き))を書くことで、iOS リマインダーの
   「指定した場所に着いたら通知」が実際に発火する(実データは A9・fixtures/real-ios/
   vtodo-proximity-alarm.ics)。テキスト LOCATION では geofence にならない(過去に LLM が
   「◯◯に着いたら通知」を LOCATION 書き込みで済ませ、位置通知が設定されたと誤解させる罠を
   踏んだ — server.ts の VTODO location 引数全廃コメント参照)。
3. **中途半端な iOS 非互換を作らない。** proximity は geo(lat/lon)が無いと geofence を
   定義できないので、座標を解決できないときは **ツールを明示エラーにする**(位置なしの
   「なんちゃって位置リマインダー」を作らない)。エラーは「search-location で候補確認 or
   場所名を具体化」を促す(server.ts の LocationReminderUnresolvedError)。domain の
   `buildProximityAlarm` は ARRIVE/DEPART 両対応だが、MCP 公開 enum は arrive のみ(下記 G2 ゲート)。

### 実機ゲート(未検証 — 実機で通すまで「確定」にしない)

- **G1(arrive)**: `create-todo`/`update-todo` の `locationReminder`(trigger:"arrive")で
  proximity VALARM を書き、iOS リマインダーで「その場所に着いたら通知」が発火することを実機確認する。
  Phase 1 の主目的。通過したらこの節を「確定」に更新する。
- **G2(leave/DEPART)**: `X-APPLE-PROXIMITY:DEPART`(出発時通知)が iOS で発火することを実機確認する。
  domain writer は既に両対応だが、MCP 公開 enum は G2 通過まで "arrive" のみに絞る(未検証の
  DEPART を公開して「離れたら通知が実は鳴らない」誤解を生まないため)。通過後に enum へ "leave" を足す。
- ~~**G3(VEVENT degrade)**: VEVENT の structuredLocation を geo 有り/無しの両方で iOS カレンダーに
  出し、geo 有り=地図ピン、geo 無し=LOCATION テキストのみ、が期待どおり表示されることを実機確認する。~~
  ✅ **PASSED(2026-07-24)**: geo 有り=地図ピン側を実機確認。サーバー発 VEVENT が iOS カレンダーで
  「地図ピン + タップ可能な場所 + 出発時刻(Time to Leave)」を **X-APPLE-MAPKIT-HANDLE 無し**で
  表示できることを確認した。当時は「X-ADDRESS の存在と X-APPLE-RADIUS の欠落が阻害要因」と
  結論したが、**誤りだった(2026-12-24 訂正)**。本当の原因は LOCATION が名前だけで、iOS が組み立てる
  「名前 + 改行 + 住所」と一致しなかったこと。下の「場所の座標を iOS が採用する条件」を参照。
  handle(X-APPLE-MAPKIT-HANDLE)は非公開バイナリ blob で捏造不可能だが、デコード調査で
  中身は不透明な place ID を含むだけと判明し、地図表示の成立自体には不要だった。
  実装は `structured-location-write.ts` の `buildEventLocation`。geo 無し側(LOCATION テキストのみ degrade)は
  #45 スライス B の既存実装のまま(このセッションでは未再検証だが、iOS 側で新規動作させる要素が
  無いため実機ゲート対象外と判断)。

### Phase 1 実装範囲(コード)

- domain: `src/domain/ical/semantics/valarm-write.ts`(`buildProximityAlarm` — fixtures に
  バイト忠実。TRIGGER 番兵固定・UID=X-WR-ALARMUID 同値・REFERENCEFRAME=1)。
  `vtodo-write.ts`/`vtodo-patch.ts` の alarm を union 配列化(absolute + proximity 共存)。
- application: `create-todo.ts`/`update-todo.ts` が `locationReminder`(解決済み座標付き)を受ける
  (geocoding は presentation の責務 — application はポートを増やさない)。update は null で除去。
- presentation: `server.ts` の create-todo/update-todo に `locationReminder` 入力を追加。
  structuredLocation 明示 or `autoResolveLocation` で座標解決 → 解決不能はツールエラー。

## PUT が失敗したときの挙動(2026-12-24、iOS 27.3 Simulator `remindd` で実測)

失敗を注入できる検証専用サーバー(127.0.0.1、本作のコードではない)に対し、純正リマインダーで
作成・編集した結果。実機では未確認。カレンダー側(`dataaccessd`)は次節。

| サーバーの応答 | 端末の動き |
| --- | --- |
| 新規 PUT に 503 を 1 回 | そのリストの同期を中断。40 秒待っても、別の項目の同期でも、アプリの再起動でも**再送しない**。画面には残り、エラーも出ない |
| 新規 PUT に 400 を 1 回 | sync-collection へ進む。以後は 503 と同じく再送しない |
| 更新 PUT に 503 を 1 回 | 再送しない。端末とサーバーの内容が食い違ったままになる |
| 失敗した項目を端末で編集し直す | PUT を送る(新規は同じ URL に `If-None-Match: *`)。これで回復した |
| 更新 PUT に 412(サーバー側が先に変わっていた) | sync-collection → multiget → 同じ更新の中で PROPFIND Depth 0 → 1 の全件同期。編集は端末の方が後でも**サーバーの内容が残った** |

**送れなかった新規項目は、あとで全件同期が起きると端末からも消える。** 503 を受けた項目がある状態で
別の項目が 412 になると、一覧にない項目として消えた(1 回再現。400 を受けた項目でも、途中に
`remindd` のクラッシュを挟んだ状態で 1 回観測)。

サーバーへの含意:

- PUT 中の一時障害は、利用者の変更が黙って失われる原因になる。端末が再送しないので、D1 の書き込みは
  サーバー内で再試行する(`src/infrastructure/d1/repositories.ts` の `executeWriteBatch`)。
- 競合でない失敗を 412 で返してはならない。5xx なら変更は端末に残るが、412 は直後の全件同期で失わせる。
- 412 を返すのは正しいが、全件同期のきっかけになる。
- multiget の応答に空白だけの `href` を入れると `remindd` が落ちる(`CoreDAVContainerMultiGetTask` で例外)。
  検証専用サーバーの不具合で踏んだもの。

sync-collection の要求プロパティは `getcontenttype` と `getetag` の 2 つ。初回は空の token を送らず、
PROPFIND Depth 0 → 1 で一覧を取る。

## 保存・削除を拒否したときの挙動と、iOS が送る形(2026-12-24、iOS 27.3 Simulator で実測)

EventKit で作った予定とリマインダーを、検証専用サーバーへ純正の同期(`dataaccessd` / `remindd`)で送らせた結果。
標準アプリの画面からの操作と実機は未確認。失敗は 1 回だけ注入した。

| サーバーの応答 | カレンダー | リマインダー |
| --- | --- | --- |
| PUT 403(新規) | 全件同期し、**予定が端末から消える** | 同左 |
| PUT 403(編集) | 全件同期し、**編集がサーバーの内容に戻る** | 同左 |
| PUT 409(新規) | 次の同期で再送して成功 | 再送しない。後の全件同期で端末からも消えた |
| PUT 503(新規) | 次の同期で再送して成功 | 再送しない(前節) |
| PUT 507(新規) | 未測定 | そのリストの同期を中断し、再送しない。後の全件同期で端末からも消えた |
| DELETE 503 | 次の同期で再送して成功 | 再送しない。後の全件同期で**削除した項目が端末に復活した** |

PUT の 400 と 412 もカレンダーでは 403 と同じ扱いになる(静的解析のみ)。

**403 は「拒否した」ではなく「利用者の変更を消した」に等しい。** iOS が送る形を 403 にしてはならない。

予定 27 件とリマインダー 17 件(時刻・終日・floating・各種の繰り返し・通知・場所・制御文字など)の PUT を
`checkPutPreconditions` に通すと、46 件中 3 件が拒否された。例外の回と時間帯の形を足した 10 件では 5 件が拒否された。
以下は**修正前**の結果で、現在はすべて受理する(`test/domain/ical/fixtures/real-ios/` の実データで回帰を防ぐ)。

| iOS が送る形 | 拒否した規則 | RFC との関係 |
| --- | --- | --- |
| 0 分の予定(`DTEND` = `DTSTART`)。単発と繰り返し | I3 | §3.8.2.2 は「later」なので iOS が違反 |
| 繰り返しの 1 回を 0 分にする | I3 | 同上 |
| 時刻付きの繰り返しの 1 回を終日にする | I6 | 値型は適合(§3.8.4.4 の比較対象はマスターの `DTSTART`)。サーバーがオーバーライド自身の `DTSTART` と比べていた。`Z` も TZID もない点は iOS が違反 |
| 終日の繰り返しの 1 回を時刻付きにする | I6 | 適合。サーバーの誤り(同上) |
| 時間帯をまたぐ予定(東京 20:00 発 → ホノルル同日 08:00 着) | I3 | 適合。サーバーが TZID の違いを無視して表記上の時刻を比べていた |

例外の回の `RECURRENCE-ID` は、マスターではなく**例外の回の側**の形で書かれる。

| マスター | 例外の回 | `RECURRENCE-ID` |
| --- | --- | --- |
| TZID 付き / UTC | 終日、または floating | **UTC の時刻を `Z` なしで**書く(例: 東京 10:00 → `20270114T010000`、ニューヨーク 21:00 → 翌日の `T010000`) |
| TZID 付き | 別の TZID | 例外の回の TZID で書く |
| 終日 | 時刻付き | `VALUE=DATE` |
| floating | 終日 / 題名の変更 | 未確認(例外の回が PUT に現れなかった) |

`Z` のない UTC を `floatingTimeZone` で解釈すると元の回と一致せず、元の回が残って二重になる。
展開では、マスターが非 floating なら UTC と読む(`recurrenceIdInstant`)。

## 場所の座標を iOS が採用する条件(2026-12-24、iOS 27.3)

iOS 27.3 の CalendarDatabase の静的解析と、同じ iCalendar 部品を持つ Mac で実際に読ませた結果。

- X-TITLE と X-ADDRESS から「名前 + 改行 + 住所」を組み立て、**LOCATION と完全一致したときだけ**座標を採用する。
  違えば座標・半径・住所を捨て、LOCATION の文字だけを残す。X-APPLE-RADIUS は無くても採用される。
- パラメータ値に TEXT のエスケープは適用されない。`\,` はバックスラッシュが残って一致しなくなる。
  COMMA などは DQUOTE で囲むだけでよい。例外は改行で、`\n` も `\\n` も改行として読む(iOS は `\\n` で書く)。
- 値の末尾が `\` だと、閉じる DQUOTE と合わさって行を読めない。RFC 6868 の `^` は解釈しない。
- 住所が名前で始まると、重なりを独自に削ってから比べる(「東京」+「東京都千代田区1」→「東京⏎都千代田区1」)。
- DQUOTE を含む場所は、iOS が X-TITLE からだけ DQUOTE を除いて送るので、受け直すと座標が消える。
- VALARM の中(リマインダーの位置通知)では LOCATION と比べない。

サーバーは LOCATION と X-APPLE-STRUCTURED-LOCATION を必ず組で作る(`buildEventLocation`)。
LOCATION の文字だけを変えたときは、食い違う座標を外す(`replaceEventLocationText`)。

本作のアプリ(保存先だけインメモリ)を iOS 27.3 Simulator につないだ結果:

- サーバー発の場所 14 通り(区切り文字・複数行・DQUOTE・バックスラッシュなど)すべてで座標が残った。標準カレンダーの
  予定詳細に、名前・住所・地図のピンが出た。iOS で題名を編集して送り返しても、住所と座標は残った。
- サーバー発の位置通知は、到着・出発とも場所と向きが読まれた(純正で実際に鳴るかは未確認。自作のクライアントでは実機で鳴った。[21](21-ios-client-notifications.md))。
- iOS が作った予定 36 件・タスク 17 件の PUT は拒否 0 件。サーバーは全件を送られた内容のまま返した。
- アカウントを入れ直すと、予定は 2 件を除き元どおり。差は DQUOTE を含む場所の座標と、メモの制御文字。
- タスクでは、開始日の一部を iOS が送らず、送った DTSTART も受信時に使わない。EventKit で作った位置通知は同じ UID の
  VALARM 2 つとして送られ、受け直すと消える。標準リマインダーで作った位置通知(A9)は VALARM 1 つ。

## サーバー側で変えたタスク・予定を iOS がどう受け取るか(2026-12-24、iPhone 12 mini / iOS 27.3)

本作のアプリ(保存先だけインメモリ)に実機をつなぎ、サーバー側でタスク 25 件・予定 6 件を作成・変更し、
端末の内容(EventKit と標準アプリの画面)と、題名を変えたときに送り返す PUT を調べた。ReminderKit の静的解析とも一致した。

### リマインダー

| サーバー側の状態 | iOS の動き |
| --- | --- |
| `DESCRIPTION` / `URL` をプロパティごと消す | **消えない**。古い内容が端末に残り、次の編集で PUT に復活する。メモは空の `DESCRIPTION:` なら消える(URL の消し方は未確認) |
| `DUE`・`VALARM`・`COMPLETED` 一式を消す | 期日・通知・完了が消える |
| `X-APPLE-ALTERNATIVE-DUE-DATE-FOR-CALENDAR` がある | カレンダーは期日ではなく**この日に表示する**。繰り返しでは無視し、送り返すときに外す |
| 期日だけ変えて上の日付を残す | カレンダーでは古い日に出続ける。プロパティを外せば新しい期日に出る |
| `DTSTART` が `DUE` より前、または `DTSTART` だけ | 開始日は読まない。`DTSTART`=`DUE` に書き換え、期日がなければ `DTSTART` を落とす |
| `DTSTART` + `DURATION` | 期日なしと扱う。`DTSTART` だけ落として `DURATION` を残す。期日を付けると `DUE` と `DURATION` が併存する |
| `STATUS` が `IN-PROCESS` / `CANCELLED`、`PERCENT-COMPLETE:50` | 未完了と扱い、`NEEDS-ACTION` に書き換えて進捗を落とす |
| `CATEGORIES`・`LOCATION`・`RELATED-TO`・`CLASS`・`X-FOO` | 表示しないが、そのまま送り返す |
| 期日のない繰り返し | 取り込むが、EventKit からは編集を保存できない |

- iOS 自身も、期日を別の値に変えるとカレンダー用の日付を外す(同じ値なら残す)。サーバーも同じ規則にした(`patchVTodoFields`)。
- `DURATION` が残った 2 つの形は I4 違反として 403 にしていて、iOS での編集が失われていた。受理に変えた(03 の I4)。

### 予定

- `DESCRIPTION`・`URL`・`LOCATION` は、リマインダーと違い、プロパティごと消せば端末でも消える。
- `ACTION:NONE` の既定の通知は送り返されるが、`X-APPLE-DEFAULT-ALARM` は落ちる。
- 通知のない予定に iOS が既定の通知を足すかは未確認(端末の「デフォルトの通知の時間」が「なし」だったため)。

## 削除・復元・全件の取り直しと、同期の非回帰(2026-12-24、iPhone 12 mini / iOS 27.3)

本作のアプリ(`b9feb36`、保存先だけインメモリ)に実機をつなぎ、復元は本物の `RestoreDeleted` で行った。
予定とタスクの両方で確かめ、期待どおりでない点はなかった。D1 の実装と本番の入口は通していない。

### 非回帰

- 端末での追加・題名の変更・削除(タスクは完了も)は、すべて 201/204 でサーバーに届いた。
- サーバーでの追加・削除は端末に反映された。端末からの書き込みに 4xx はなかった。
- iOS の PROPFIND に `allprop` は 1 件もなかった(この回の 57 件と、同日の過去の記録 198 件)。
  必要なプロパティを名指しするので、`allprop` から `sync-token` を除いても影響しない。

### 復元

| 場面 | iOS の動き |
| --- | --- |
| 端末が削除を同期したあとで復元 | sync-collection の changed を受けて再取得し、元どおり現れる。ETag が削除前と同じでも再取得する |
| 端末で削除したものをサーバーで復元 | 同じく再取得して現れる |
| 端末が同期する前に削除と復元が済んだ | changed に載るが、ETag が同じなので再取得しない。重複もしない |
| 同じ URI に別の内容で作り直した | 再取得して新しい内容になる |
| 元の URI を別の UID が使い、復元先が `.ics` で終わらない別 URI になった | 両方とも現れる。以後の編集もその URI へ `If-Match` 付きで届く |
| 例外の回を持つ繰り返しの予定 | 例外の回も含めて戻る |

- 復元した予定・タスクの題名を端末で変えると、204 で保存された。
- sync-token を無効にすると、403 `valid-sync-token` のあと、一覧の PROPFIND で全件を照合し直した。
  その間のサーバーでの削除は端末からも消え、同じ ETag のものは再取得されず、重複や消失はなかった。
- リマインダーはアプリの起動で変更を取りに来る。カレンダーは起動だけではカレンダーの一覧しか確認せず、
  サーバー側の変更は、カレンダー一覧の画面を引っ張って更新したときに届いた(自動更新の間隔は未確認)。

## 残る受け入れ境界

現行のカード試用は[モバイル操作監査](../task-card-mobile-ux-review-2026-10-03.md)へ集約する。
agendaの月日ビューのセル比率・月送り、geo無しLOCATIONの`title\naddress`表示、場所検索から予定作成、
移動時間・通知の表示は端末確認が残る。
サーバーの自動回帰が通ったことだけで、これらの端末受け入れ済みとはしない。
