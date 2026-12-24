# iOS クライアント

自作の iOS クライアント。設計は [docs/modeling/17](../docs/modeling/17-ios-client-sync.md)、画面の仕様は [16](../docs/modeling/16-ios-client-reminder-list.md)。

- `CalDAVSync/`: アカウントの追加、端末の保存先、送受信、競合の処理、再送。画面を持たない Swift パッケージ

## テスト

```sh
swift test --package-path ios/CalDAVSync
```

本物のサーバーのアプリ(保存先はインメモリ)にもつなぐとき:

```sh
bun run test/support/in-memory-server.ts   # 別の端末で
CALDAV_TEST_URL=http://127.0.0.1:18900 swift test --package-path ios/CalDAVSync
```

サーバーとの通信例と競合の例は `test/fixtures/client-sync/` にあり、サーバーのテストと共有する。
