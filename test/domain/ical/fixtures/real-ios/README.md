# real-ios フィクスチャ(iOS 26.5 実機キャプチャの生 ICS)

これらは **iOS 26.5 実機**(Cloud Run プロキシ経由の前作サーバー)へ PUT された
**生の iCalendar データをバイト列そのまま** 採取したもの。ICS は生データなので
ファイル冒頭にコメントを入れられない(コメント自体が ICS を壊す)。由来はここに記す。

- キャプチャ日: 2026-07-10(wrangler tail の `[CAP][req]` ログ 114 リクエストより)
- 発生元: iOS 26.5 の dataaccessd / remindd(User-Agent より)
- 検証計画: `docs/modeling/06-ios-behavior-verification.md`(A1〜A9)
- `.gitattributes` の `*.ics -text` で CRLF・折り畳みをオクテット単位で保持している。
  git の改行変換が入るとロスレス往復テスト(バイト一致)が壊れるため。

## ロスレス往復の2群

`roundtrip.test.ts` で検証。iOS の折り畳みアルゴリズムは本作 serializer と**位置が異なる**
(下記「折り畳みの実態」)ため、非 ASCII を含む長い行は parse→serialize でバイトが変わる。
そこでフィクスチャを2群に分けている:

- **オクテット等価群**(CANONICAL_REAL_IOS): 長い非 ASCII 行を含まず、iOS と本作の
  折り畳み結果が一致するもの。parse→serialize がバイト完全一致する。
- **冪等群**(FOLDED_REAL_IOS): 116B の日本語 SUMMARY 等、iOS が本作と違う位置で折る
  (または折らない)行を含むもの。バイト等価は不成立だが、
  parse→serialize→parse が構造 deepEqual(=意味論は保存、生値は保持)であることを検証する。

## 折り畳みの実態(A2、2026-07-10 実測)

iOS は物理行を**文字境界**で折る(マルチバイト UTF-8 を分割しない = RFC 5545 §3.1 推奨に準拠)。
ただし折る**しきい値・位置が本作 serializer(75 オクテット厳守)と一致しない**:

- `japanese-long-event.ics` の `SUMMARY`(116 オクテット、全て日本語)を iOS は**折らずに 1 行**で送った。
  本作 serializer は 75 で折る → ここでバイトが分岐する。
- 一方 `X-APPLE-STRUCTURED-LOCATION`(164B / 723B など ASCII 主体の長い行)は iOS も折る。
  観測した物理セグメントは 88B / 90B から始まり以降 73B 前後 — 75 厳守でもない。
- 結論: **iOS の折り畳みは「非 ASCII を含む値は折らない/寛容、ASCII 主体は折る」傾向**で、
  正確なしきい値は 75 固定ではない。本作は「格納時は生バイト保持、生成時のみ 75 で折る」設計
  なので実害はない(ロスレス往復は冪等性で担保。バイト等価は生成しない限り要求されない)。

## 各ファイルの由来と操作対応

| ファイル | 操作 | 内容 | 往復 |
|---------|------|------|------|
| `japanese-long-event.ics` | ① | 日本語長文 SUMMARY(116B)+ LOCATION 複数行 + X-APPLE-STRUCTURED-LOCATION + VALARM(-P1D)+ VTIMEZONE(Asia/Tokyo) | 冪等 |
| `weekly-recur-event.ics` | ③ | `RRULE:FREQ=WEEKLY;UNTIL=...`(FREQ 先頭)+ X-APPLE-TRAVEL-DURATION + VTIMEZONE | オクテット等価 |
| `attendee-invite-event.ics` | ⑦ | iOS の「出席者を追加」UI から作成したが **ATTENDEE / ORGANIZER / METHOD が一切付かない**(B9 の一次データ) | オクテット等価 |
| `vtodo-date-only.ics` | ⑩ | 期限日付のみリマインダーの初回 PUT。DUE すら無い最小 VTODO(STATUS:NEEDS-ACTION のみ) | オクテット等価 |
| `vtodo-completed.ics` | ⑫ | 完了操作。`STATUS:COMPLETED` + `COMPLETED:<UTC>` + `PERCENT-COMPLETE:100`。RFC 9074 の ACKNOWLEDGED は**使われない** | オクテット等価 |
| `vtodo-proximity-alarm.ics` | ⑬ | 位置情報リマインダー。VALARM に `X-APPLE-PROXIMITY:ARRIVE` + X-APPLE-STRUCTURED-LOCATION(geo)。TRIGGER は過去日時のダミー | 冪等 |
| `dquote-location-event.ics` | A7 第3ラウンド(2026-07-11) | 場所名に ASCII DQUOTE(スマート句読点オフで入力)。LOCATION 値には**生 DQUOTE がそのまま**、X-TITLE パラメータでは **iOS が DQUOTE を黙って除去**(RFC 6868 `^` は使わない)。キャプチャ経路は本作サーバー(caldav-dev.097969.xyz → wrangler dev) | 冪等 |
| `vtodo-recurring-master.ics` | D4 第3ラウンド(2026-07-12) | 反復 VTODO のマスター。`RRULE:FREQ=WEEKLY;UNTIL=...;BYDAY=SU,SA` + `DTSTART;TZID=Asia/Tokyo=DUE;TZID` + 時刻 VALARM + VTIMEZONE。反復完了で iOS が DTSTART/DUE を前進させる(06 D4) | 冪等 |
| `vtodo-recurring-completed-instance.ics` | D4 第3ラウンド(2026-07-12) | 反復 VTODO の完了スナップショット。**新 UID・RRULE 除去**・STATUS:COMPLETED + COMPLETED + PERCENT-COMPLETE:100 + その回の DTSTART/DUE + VALARM コピー。iOS の「マスター前進+スナップショット分離」モデルの片割れ | 冪等 |
| `vtodo-timed-due.ics` | V6(2026-07-13) | 単発(非反復)の時刻付きリマインダー。`DTSTART;TZID=Asia/Tokyo=DUE;TZID` + VTIMEZONE(Asia/Tokyo、DTSTART:19510909T010000 の JST 制定形)+ VALARM(TRIGGER が due 時刻の絶対 UTC)。`vtodo-write.test.ts`/`create-todo.test.ts` の V6(due への時刻付き統合)構造比較テストが参照する | 冪等 |
| `zero-length-event.ics` | 拒否点検(2026-12-24) | 0 分の予定。`DTEND` = `DTSTART` | オクテット等価 |
| `cross-timezone-event.ics` | 拒否点検(2026-12-24) | 開始 Asia/Tokyo 20:00、終了 Pacific/Honolulu の同日 08:00。表記上は逆転するが正しい予定 | オクテット等価 |
| `override-timed-to-allday-and-zero.ics` | 拒否点検(2026-12-24) | 時刻付きの毎日の予定。1 回を終日(`RECURRENCE-ID` は UTC の時刻を **Z なし**)、別の 1 回を 0 分に変更。EXDATE つき | オクテット等価 |
| `override-newyork-to-allday.ics` | 拒否点検(2026-12-24) | America/New_York の毎日の予定の 1 回を終日に変更。`RECURRENCE-ID` が端末やマスターの現地時刻ではなく UTC だと分かる例 | オクテット等価 |
| `override-allday-to-timed.ics` | 拒否点検(2026-12-24) | 終日の毎日の予定の 1 回を時刻付きに変更。`RECURRENCE-ID;VALUE=DATE` | オクテット等価 |

**補足(拒否点検 2026-12-24)**: この 5 本だけは **iOS 27.3 Simulator** で、EventKit で作った架空の予定を
純正の同期(`dataaccessd`)が検証専用サーバーへ PUT したもの。標準アプリの画面からの操作と実機は未確認。
個人情報は含まない。経緯は docs/modeling/06「保存・削除を拒否したときの挙動と、iOS が送る形」。

**補足(第3ラウンド 2026-07-12)**: `vtodo-recurring-*` の2本は VTODO/リマインダー挙動検証
(docs/modeling/06 §D)で採取。キャプチャ経路は本作 dev サーバー(caldav-dev.097969.xyz →
wrangler dev)。位置情報を含まない(時刻アラームのみ)ため伏せ字化は不要。

**補足(V6・2026-07-13)**: `vtodo-timed-due.ics` は本番 D1 由来の実キャプチャからタスク
指示の一部として渡された断片(VTIMEZONE 全文 + DTSTART/DUE/VALARM の主要行)を基に、
周辺プロパティ(CREATED/DTSTAMP/UID 等の具体値)を補って再構成したフィクスチャ。
`vtodo-recurring-master.ics` のような `wrangler tail` 全文ログからの直接コピーではない
(その全文ログが今回のタスク入力には含まれていなかったため)。**構造(プロパティ集合・
TZID・DTSTART=DUE・VALARM TRIGGER=due の UTC 瞬間・UID=X-WR-ALARMUID)は指示された実データを
忠実に再現しているが、UID・DTSTAMP 等の個別の値は実キャプチャのバイト列そのものではない**
点に注意(位置情報等の個人情報は元から含まれていないため伏せ字化は不要)。

- `vtodo-duration-without-dtstart.ics` / `vtodo-due-with-duration.ics`(2026-12-24、iPhone 12 mini / iOS 27.3): サーバーに
  置いた `DTSTART` + `DURATION` のタスクを、題名だけ変えたとき / 期日を付けたときの PUT。検証用データなので伏せ字なし。

## 伏せ字化(個人情報)

生キャプチャに含まれていた実在の位置情報を伏せ字化した(それ以外はバイトそのまま):

- `japanese-long-event.ics`: 末尾の `geo:35.463012,136.737202`(実在の緯度経度)→ `geo:0.000000,0.000000`。
- `vtodo-proximity-alarm.ics`: `geo:35.017639,136.954547`(自宅の実座標)→ `geo:0.000000,0.000000`、
  `X-TITLE=福登の自宅` → `X-TITLE=自宅`。
- メールアドレス(`gu.univ.morita@gmail.com`)は ICS ボディには現れず、CalDAV パスにのみ出るため
  ここでは対象外。
- `dquote-location-event.ics`(2026-07-11 追加): 末尾の `geo:35.461091,136.732539`(実在店舗の座標)
  → `geo:0.000000,0.000000`。店舗名・住所テキストは A7 の観測対象(DQUOTE の位置)そのものなので残置。
  X-APPLE-MAPKIT-HANDLE(base64、住所情報を内包)は前例どおり残置。

※ 伏せ字により冪等群 2 ファイルはバイト位置が変わったが、往復の検証レベルは元々「冪等」なので
  影響しない(オクテット等価は要求していない)。
