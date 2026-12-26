# iOS クライアント

自作の iOS クライアント。設計は [docs/modeling/17](../docs/modeling/17-ios-client-sync.md)、画面の仕様は [16](../docs/modeling/16-ios-client-reminder-list.md)(リマインダー)、[20](../docs/modeling/20-ios-client-calendar.md)(カレンダー)、[21](../docs/modeling/21-ios-client-notifications.md)(通知)と [22](../docs/modeling/22-ios-client-widgets.md)(ウィジェット)。

- `CalDAVSync/`: アカウントの追加、端末の保存先、送受信、競合の処理、再送。画面を持たない Swift パッケージ
- `App/`: 画面。プロジェクトは `App/project.yml` から XcodeGen で作り、`.xcodeproj` は入れない
  - `Widgets/` はウィジェットの拡張、`WidgetShared/` はアプリと拡張の両方に入れるもの

画面の状態(編集、完了、取り消し)は `CalDAVSync` の `ListModel`(リマインダー)と `CalendarModel`(カレンダー)に、予定の書き換えは `EventEditing.swift` に置き、Simulator なしで試せるようにしている。`App/` は表示と、入力欄の位置の受け渡しだけを受け持つ。

## 動かす

Xcode 27 以降が要る。

```sh
cd ios/App
"$(readlink -f "$(command -v xcodegen)")" generate   # リンク越しに呼ぶと、標準の設定を読めないことがある
open CalDAVClient.xcodeproj
```

実機では、`App/Local.xcconfig` に `DEVELOPMENT_TEAM = <チーム ID>` を書く(リポジトリには入らない)。
サーバーは https に限る。例外は自分自身(`http://127.0.0.1`)だけなので、手元のサーバーには Simulator からつなぐ。

## テスト

```sh
swift test --package-path ios/CalDAVSync
```

本物のサーバーのアプリ(保存先はインメモリ)にもつなぐとき:

```sh
bun run test/support/in-memory-server.ts   # 別の端末で
CALDAV_TEST_URL=http://127.0.0.1:18900 swift test --package-path ios/CalDAVSync
```

画面の操作は UI テストで確かめる。同じサーバーを動かしておく。CI の Xcode は iOS 27 の SDK を持たないため、手元だけで動かす。

```sh
xcodebuild test -project ios/App/CalDAVClient.xcodeproj -scheme CalDAVClient -destination 'platform=iOS Simulator,id=<UDID>'
```

サーバーは `TEST_RUNNER_CALDAV_TEST_URL` で変えられる。分けて同時に動かすときは、Simulator ごとに `PORT` を変えたサーバーを用意する
(テストは始めにリストを空にするので、共有すると互いに消し合う)。

サーバーとの通信例と競合の例は `test/fixtures/client-sync/` にあり、サーバーのテストと共有する。
