# macOS での導入と運用

macOS にログインしているユーザーのターミナルで実行します。Node.js 22 以降で組み込みの `node:sqlite` を読み込めるバージョンが必要です。Node.js 22 系でフラグなしで利用できるのは 22.13.0 以降です。

## LaunchAgent の導入

```sh
cd "$HOME/tools/ai-usage-dashboard"
./scripts/macos-ctl.sh install
./scripts/macos-ctl.sh status
./scripts/macos-ctl.sh open
```

`install` と `start` は、ユーザーの `~/Library/LaunchAgents/local.ai-usage-dashboard.plist` を生成して登録します。起動時に Node.js の絶対パスを使い、待受は `127.0.0.1:4321` に固定します。登録後はログイン時に自動起動します。初期表示は英語です。画面右上の言語メニューから英語、日本語、簡体字中国語を選べます。日本語で開くには `http://127.0.0.1:4321/?lang=ja` を使います。

| 操作 | コマンド |
| --- | --- |
| 起動 | `./scripts/macos-ctl.sh start` |
| 停止 | `./scripts/macos-ctl.sh stop` |
| 再起動 | `./scripts/macos-ctl.sh restart` |
| 待受確認 | `./scripts/macos-ctl.sh status` |
| ブラウザ表示 | `./scripts/macos-ctl.sh open` |
| 直近30日の CLI 集計 | `./scripts/macos-ctl.sh cli` |
| モデル一覧 | `./scripts/macos-ctl.sh cli models` |
| 停止と自動起動の解除 | `./scripts/macos-ctl.sh uninstall` |

`stop` の効力は現在のログインセッションまでです。以後の自動起動も解除する場合は `uninstall` を使います。登録先の Node.js のパスが変わった場合は `uninstall` と `install` で再登録します。

## macOS デスクトップウィジェット

macOS 13 以降で利用できます。ビルドには Node.js と、Swift を含む Xcode Command Line Tools または Xcode が必要です。

```sh
./scripts/macos-ctl.sh start
./scripts/macos-ctl.sh widget-build
./scripts/macos-ctl.sh widget-start
```

ビルド先は `~/Applications/AI Usage Widget.app` です。Web の「表示設定」にある「macOS ウィジェット」からもアプリを開けます。`npm run widget` はサーバーを起動してアプリを開き、指定ポートでダッシュボードが稼働中ならそのサーバーを使います。既存の LaunchAgent に更新を取り込むときは `./scripts/macos-ctl.sh restart` でサーバーを再起動します。

| 操作 | コマンド |
| --- | --- |
| アプリをビルド | `./scripts/macos-ctl.sh widget-build` |
| ウィジェットを開く | `./scripts/macos-ctl.sh widget-start` |
| ウィジェットの稼働確認 | `./scripts/macos-ctl.sh widget-status` |
| ウィジェットを終了 | `./scripts/macos-ctl.sh widget-stop` |

ウィジェットの初期言語は英語です。「…」→「Language」で日本語や簡体字中国語に変更すると、次回起動時もその設定を使います。高さは表示内容に合わせて変わります。

再ビルドするときは `widget-stop` で終了してから `widget-build` と `widget-start` を実行します。メニューバーまたはパネル右上の「…」から同じメニューを開き、ウィジェットの表示と非表示、詳細の開閉、デスクトップと常に手前の切り替え、操作スペース、外観、不透明度、言語を変更できます。外観はシステム設定に合わせるほか、ライトとダークを選べます。パネルをドラッグすると位置を変えられます。表示中は30秒ごとに更新し、パネルを再表示したときやスリープから復帰したときにも更新します。メニューの「今すぐ更新」「公式枠を同期」「Webダッシュボードを開く」からそれぞれの操作を実行できます。

「すべての操作スペースに表示」は初期状態でオンです。オンの場合、「デスクトップ」は各デスクトップで通常のウィンドウの背面に表示され、「常に手前」はフルスクリーンの操作スペースにも表示されます。

ウィジェットもログイン時に開くには、システム設定の「一般」にあるログイン項目で、「ログイン時に開く」に `AI Usage Widget.app` を追加します。LaunchAgent を登録済みであれば、サーバーもログイン時に起動します。

`AI_USAGE_DASHBOARD_WIDGET_APP` に `.app` の絶対パスを設定すると、ビルドと各操作でその場所を使います。LaunchAgent の Web 起動ボタンは標準の配置先を使います。任意の配置先を Web 起動ボタンで使うには、その環境変数を設定したシェルから `npm start` でサーバーを起動します。

`widget-start` の接続先は `AI_USAGE_DASHBOARD_PORT`、`PORT`、既定の `4321` の順で決まります。Web のボタンや `npm run widget` で開くと、そのダッシュボードの実際の待受ポートを使います。別のポートへ切り替えるときは、ウィジェットを終了してから開き直します。

## ログの検出と動作確認

macOS の Antigravity 探索には `~/Library/Logs/Antigravity/language_server.log` と `~/Library/Application Support/Antigravity/logs/language_server.log` を使います。稼働中のデーモン情報を優先し、旧形式では `ps` を使います。Claude Desktop の履歴候補に `~/Library/Application Support/Claude/plan-usage-history.json` を追加しています。Windows では従来のログパスと探索方法が使われます。

Antigravity の公式同期はローカル RPC を使い、Codex と Claude の公式同期は上流実装の HTTPS 接続先を使います。収集元は読み取り専用です。集計キャッシュの保存先はユーザー権限で保護された `data/` で、Git の除外対象です。LaunchAgent の標準出力と標準エラーは `/dev/null` に送ります。

HTTP ステータスを表示する例です。CLI は両コマンドの終了コードで確認できます。

```sh
(umask 077 && npm run cli >/dev/null 2>&1) && printf 'cli OK\n'
(umask 077 && npm run models >/dev/null 2>&1) && printf 'models OK\n'
curl --disable --noproxy '*' -fsS -o /dev/null -w '%{http_code}\n' 'http://127.0.0.1:4321/'
curl --disable --noproxy '*' -fsS -o /dev/null -w '%{http_code}\n' 'http://127.0.0.1:4321/api/snapshot?days=30'
```

## Claude Code の StatusLine 連携

連携を使う場合は `~/.claude/settings.json` のバックアップを取り、次の `statusLine` を既存の JSON オブジェクトに追加します。Node.js やリポジトリの場所が異なる場合はパスを調整します。受信した利用率などはダッシュボードの `data/` に保存されます。

```json
{
  "statusLine": {
    "type": "command",
    "command": "umask 077 && \"$HOME/.local/bin/node\" \"$HOME/tools/ai-usage-dashboard/src/hook-receiver.mjs\" --claude-statusline"
  }
}
```
