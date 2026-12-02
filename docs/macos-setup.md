# macOS での導入と運用

macOS にログインしているユーザーのターミナルで実行します。Node.js 22 以降で組み込みの `node:sqlite` を読み込めるバージョンが必要です。Node.js 22 系でフラグなしで利用できるのは 22.13.0 以降です。

## LaunchAgent の導入

```sh
cd "$HOME/tools/ai-usage-dashboard"
./scripts/macos-ctl.sh install
./scripts/macos-ctl.sh status
./scripts/macos-ctl.sh open
```

`install` と `start` は、ユーザーの `~/Library/LaunchAgents/local.ai-usage-dashboard.plist` を生成して登録します。起動時に Node.js の絶対パスを使い、待受は `127.0.0.1:4321` に固定します。登録後はログイン時に自動起動します。ブラウザの言語設定に応じて表示し、画面右上の言語メニューで日本語と中国語を切り替えられます。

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
