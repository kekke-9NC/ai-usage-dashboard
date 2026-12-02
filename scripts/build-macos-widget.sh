#!/bin/bash
set -euo pipefail
umask 077

fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

[[ $(/usr/bin/uname -s) == Darwin ]] || fail 'macOS のターミナルで実行してください。'
[[ ${HOME:-} == /* && -d $HOME ]] || fail 'HOME にユーザーのホームディレクトリを設定してください。'

repo_dir=$(cd -P -- "$(/usr/bin/dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
home_dir=$(cd -P -- "$HOME" && pwd)
source "$repo_dir/scripts/macos-widget-app.sh"
resolve_widget_app

node_path=$(type -P node) || fail 'アイコンの生成に Node.js が必要です。'
package_dir="$repo_dir/macos-widget"
app_parent=${widget_app%/*}
app_name=${widget_app##*/}
/bin/mkdir -p -- "${app_parent:-/}"
app_parent=$(cd -P -- "${app_parent:-/}" && pwd)
widget_app="${app_parent%/}/$app_name"
widget_executable="$widget_app/Contents/MacOS/AIUsageWidget"

stage=$(/usr/bin/mktemp -d "${app_parent%/}/.ai-usage-widget.XXXXXXXX")
staged_app="$stage/new.app"
previous_app="$stage/previous.app"
resources="$staged_app/Contents/Resources"

rename_app() {
  "$node_path" -e 'require("node:fs").renameSync(process.argv[1], process.argv[2]);' -- "$1" "$2"
}

cleanup() {
  local result=$?
  if (( result != 0 )) && [[ -d $previous_app ]]; then
    if [[ -e $widget_app || -L $widget_app ]] || ! rename_app "$previous_app" "$widget_app"; then
      printf '以前のアプリの退避先は %s です。\n' "$previous_app" >&2
      return
    fi
  fi
  /bin/rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

/usr/bin/swift build --package-path "$package_dir" -c release --product AIUsageWidget
bin_dir=$(/usr/bin/swift build --package-path "$package_dir" -c release --show-bin-path)
[[ -f $bin_dir/AIUsageWidget && -x $bin_dir/AIUsageWidget ]] || fail 'SwiftPM の製品が見つかりません。'
/bin/mkdir -p -- "$staged_app/Contents/MacOS" "$resources"
/usr/bin/install -m 755 -- "$bin_dir/AIUsageWidget" "$staged_app/Contents/MacOS/AIUsageWidget"
/bin/cp -- "$package_dir/Info.plist" "$staged_app/Contents/Info.plist"
/bin/cp -- "$repo_dir/LICENSE" "$resources/LICENSE.txt"

"$node_path" --input-type=module - "$repo_dir/public/index.html" "$stage" "$resources" <<'JS'
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const [htmlPath, stage, resources] = process.argv.slice(2);
const html = readFileSync(htmlPath, 'utf8');
const notice = html.match(/<!-- (Source: LobeHub\/lobe-icons[\s\S]*?)-->/)?.[1].trimEnd();
if (!notice?.includes('MIT License')) throw new Error('LobeHub icon license is missing');
writeFileSync(join(resources, 'provider-icons-LICENSE.txt'), notice + '\n');

for (const name of ['openai', 'claude', 'antigravity']) {
  const symbol = new RegExp(`<symbol id="ui-provider-${name}"([^>]*)>([\\s\\S]*?)</symbol>`);
  const match = html.match(symbol);
  if (!match?.[1].includes('viewBox="0 0 24 24"')) throw new Error(`Missing 24 × 24 ${name} symbol`);
  const fill = name === 'openai' ? ' fill="#000000" fill-rule="evenodd"' : '';
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="72" height="72" viewBox="0 0 24 24" stroke="none"${fill}>${match[2]}</svg>\n`;
  writeFileSync(join(stage, `${name}.svg`), svg);
}
JS

for provider in openai claude antigravity; do
  /usr/bin/sips -s format png "$stage/$provider.svg" --out "$resources/$provider.png" >/dev/null
done

/usr/bin/plutil -lint -s -- "$staged_app/Contents/Info.plist"
is_widget_app "$staged_app" || fail '生成したウィジェットのバンドルを確認できませんでした。'
/usr/bin/codesign --force --sign - -- "$staged_app"

user_temp=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)
[[ -d $user_temp && -O $user_temp ]] || fail 'macOS のユーザー用一時ディレクトリを確認してください。'
lock_file="${user_temp%/}/local.ai-usage-dashboard.widget.lock"
[[ ! -L $lock_file && ( ! -e $lock_file || -f $lock_file ) ]] ||
  fail 'ウィジェットの更新用ロックファイルを確認してください。'
exec 9>>"$lock_file"
/usr/bin/lockf -s -t 30 9 || fail '別のウィジェット更新が実行中です。'

if [[ -e $widget_app || -L $widget_app ]]; then
  [[ -O $widget_app ]] && is_widget_app "$widget_app" ||
    fail '指定先に別のファイルまたはアプリがあります。'
  if "$widget_executable" --widget-status >/dev/null 2>&1; then
    fail 'ウィジェットを終了してから再ビルドしてください。'
  else
    [[ $? == 1 ]] || fail 'ウィジェットの動作状況を確認できませんでした。'
  fi
  rename_app "$widget_app" "$previous_app"
fi
rename_app "$staged_app" "$widget_app"
printf '作成済み %s\n' "$widget_app"
