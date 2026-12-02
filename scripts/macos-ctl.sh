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
label=local.ai-usage-dashboard
launch_agents="$home_dir/Library/LaunchAgents"
plist="$launch_agents/$label.plist"
domain="gui/$(/usr/bin/id -u)"
service="$domain/$label"
system_path=/usr/bin:/bin:/usr/sbin:/sbin
port=4321
address="127.0.0.1:$port"
url="http://$address/"

resolve_node() {
  local candidate=${1:-}
  if [[ -z $candidate ]]; then
    candidate=$(type -P node || true)
    candidate=${candidate:-$home_dir/.local/bin/node}
  fi
  /usr/bin/env -i HOME="$home_dir" PATH="$system_path" "$candidate" -e '
    if (Number(process.versions.node.split(".")[0]) < 22) process.exit(1);
    require("node:sqlite");
    process.stdout.write(process.execPath);
  ' 2>/dev/null
}

prepare_data_dir() {
  local data_dir="$repo_dir/data"
  [[ ! -L $data_dir ]] || fail 'data/ がシンボリックリンクです。'
  /bin/mkdir -p -m 700 "$data_dir"
  [[ -O $data_dir ]] || fail 'data/ の所有者が現在のユーザーと異なります。'
  /bin/chmod 700 "$data_dir"
}

plist_value() {
  /usr/bin/plutil -extract "$1" raw -expect string -o - -- "$plist" 2>/dev/null
}

owns_plist() {
  [[ -f $plist && ! -L $plist && -O $plist ]] || return 1
  local size
  size=$(/usr/bin/stat -f '%z' "$plist") || return 1
  (( size <= 16384 )) || return 1
  [[ $(plist_value Label) == "$label" &&
     $(plist_value WorkingDirectory) == "$repo_dir" &&
     $(plist_value ProgramArguments.0) == /usr/bin/env &&
     $(plist_value ProgramArguments.1) == -i &&
     $(plist_value ProgramArguments.2) == "HOME=$home_dir" &&
     $(plist_value ProgramArguments.4) == "PORT=$port" &&
     $(plist_value ProgramArguments.6) == "$repo_dir/src/server.mjs" ]]
}

install_plist() (
  local node_path
  if [[ -e $plist || -L $plist ]]; then
    owns_plist || fail '既存の LaunchAgent がこのチェックアウトと一致しません。'
    node_path=$(plist_value ProgramArguments.5)
    [[ $node_path == /* ]] && resolve_node "$node_path" >/dev/null ||
      fail '登録先の Node.js で node:sqlite を読み込めません。uninstall 後に install を実行してください。'
    return
  fi
  node_path=$(resolve_node) || fail 'node:sqlite を読み込める Node.js 22 以降が必要です。'

  /bin/mkdir -p -m 700 "$launch_agents"
  [[ ! -L $launch_agents && -O $launch_agents ]] || fail 'LaunchAgents ディレクトリを確認してください。'
  local temporary_plist program_arguments
  temporary_plist=$(/usr/bin/mktemp "$launch_agents/.$label.XXXXXXXX")
  trap '/bin/rm -f "$temporary_plist"' EXIT
  /bin/cp "$repo_dir/scripts/$label.plist.template" "$temporary_plist"
  program_arguments=$(/usr/bin/env -i "$node_path" -e 'process.stdout.write(JSON.stringify(process.argv.slice(1)));' -- \
    /usr/bin/env -i "HOME=$home_dir" "PATH=${node_path%/*}:$system_path" "PORT=$port" \
    "$node_path" "$repo_dir/src/server.mjs")
  /usr/bin/plutil -replace ProgramArguments -json "$program_arguments" -- "$temporary_plist"
  /usr/bin/plutil -replace WorkingDirectory -string "$repo_dir" -- "$temporary_plist"
  /usr/bin/plutil -lint -s -- "$temporary_plist"
  /bin/chmod 600 "$temporary_plist"
  if ! /bin/link "$temporary_plist" "$plist" 2>/dev/null; then
    owns_plist || fail 'LaunchAgent 用の plist を作成できませんでした。'
  fi
)

read_job() {
  job_path=''
  job_pid=''
  local details line
  details=$(/bin/launchctl print "$service" 2>/dev/null) || return 1
  while IFS= read -r line; do
    case $line in
      $'\tpath = '*) job_path=${line#*$'\tpath = '} ;;
      $'\tpid = '*) job_pid=${line#*$'\tpid = '} ;;
    esac
  done <<< "$details"
}

require_our_job() {
  [[ $job_path == "$plist" ]] && owns_plist ||
    fail '同じラベルの別の LaunchAgent が登録されています。'
}

is_listening() {
  local pid=$1 listeners
  [[ $pid =~ ^[0-9]+$ ]] || return 1
  listeners=$(/usr/sbin/lsof -nP -a -p "$pid" -iTCP:"$port" -sTCP:LISTEN -Fn 2>/dev/null) || return 1
  [[ $'\n'$listeners$'\n' == *$'\nn'"$address"$'\n'* ]]
}

start_service() {
  if read_job; then
    require_our_job
  else
    if /usr/sbin/lsof -nP -iTCP:"$port" -sTCP:LISTEN -t >/dev/null 2>&1; then
      fail 'ポート 4321 は別のプロセスが使用しています。'
    fi
    prepare_data_dir
    install_plist
    if ! /bin/launchctl bootstrap "$domain" "$plist" >/dev/null 2>&1; then
      read_job || fail 'LaunchAgent を登録できませんでした。'
      require_our_job
    fi
  fi
  local deadline=$((SECONDS + 25))
  while (( SECONDS < deadline )); do
    if read_job && [[ $job_path == "$plist" ]] && is_listening "$job_pid"; then
      printf '稼働中 %s\n' "$url"
      return
    fi
    /bin/sleep 1
  done
  fail 'LaunchAgent を登録しました。待受の開始は status で確認できます。'
}

stop_service() {
  if read_job; then
    require_our_job
    local previous_pid=$job_pid deadline=$((SECONDS + 10))
    if ! /bin/launchctl bootout "$service" >/dev/null 2>&1 && read_job; then
      fail 'LaunchAgent を停止できませんでした。'
    fi
    while read_job || is_listening "$previous_pid"; do
      (( SECONDS < deadline )) || fail 'LaunchAgent の待受停止を確認できませんでした。'
      /bin/sleep 1
    done
  fi
  printf '停止中\n'
}

show_status() {
  if read_job; then
    require_our_job
    if is_listening "$job_pid"; then
      printf '稼働中 %s\n' "$url"
      return 0
    fi
    printf 'LaunchAgent 登録済み、待受確認中\n'
  else
    printf '停止中\n'
  fi
  return 1
}

case ${1:-} in
  cli)
    shift
    cli_node=$(resolve_node) || fail 'node:sqlite を読み込める Node.js 22 以降が必要です。'
    prepare_data_dir
    exec /usr/bin/env -i HOME="$home_dir" PATH="${cli_node%/*}:$system_path" PORT="$port" \
      "$cli_node" "$repo_dir/src/cli.mjs" "$@"
    ;;
  install|start|stop|restart|status|open|uninstall)
    /bin/launchctl print "$domain" >/dev/null 2>&1 || fail 'ログイン中の macOS ユーザーで実行してください。'
    ;;
  widget-build)
    exec "$repo_dir/scripts/build-macos-widget.sh"
    ;;
  widget-start|widget-stop|widget-status)
    source "$repo_dir/scripts/macos-widget-app.sh"
    resolve_widget_app
    is_widget_app "$widget_app" || fail 'ウィジェットのアプリが見つかりません。widget-build を実行してください。'
    ;;
  *)
    printf '使い方  %s {install|start|stop|restart|status|open|cli|uninstall|widget-build|widget-start|widget-stop|widget-status}\n' "$0" >&2
    exit 2
    ;;
esac

case $1 in
  install|start|stop|restart|uninstall)
    user_temp=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)
    [[ -d $user_temp && -O $user_temp ]] || fail 'macOS のユーザー用一時ディレクトリを確認してください。'
    lock_file="${user_temp%/}/$label.lock"
    [[ ! -L $lock_file && ( ! -e $lock_file || -f $lock_file ) ]] || fail '起動・停止用のロックファイルを確認してください。'
    exec 9>>"$lock_file"
    /usr/bin/lockf -s -t 30 9 || fail '別の起動・停止操作が実行中です。'
    ;;
esac

case $1 in
  install|start) start_service ;;
  stop) stop_service ;;
  restart) stop_service && start_service ;;
  status) show_status ;;
  open) show_status && /usr/bin/open "$url" ;;
  widget-start)
    widget_port=${AI_USAGE_DASHBOARD_PORT:-${PORT:-$port}}
    [[ $widget_port =~ ^[0-9]{1,5}$ ]] && (( 10#$widget_port >= 1 && 10#$widget_port <= 65535 )) ||
      fail 'ウィジェットのポートは 1〜65535 の整数を指定してください。'
    /usr/bin/open -a "$widget_app" --args --port "$((10#$widget_port))"
    ;;
  widget-stop)
    "$widget_executable" --widget-stop || fail 'ウィジェットを停止できませんでした。'
    printf 'ウィジェットは停止中です。\n'
    ;;
  widget-status)
    if "$widget_executable" --widget-status; then
      printf 'ウィジェットは稼働中です。\n'
    else
      [[ $? == 1 ]] || fail 'ウィジェットの動作状況を確認できませんでした。'
      printf 'ウィジェットは停止中です。\n'
      exit 1
    fi
    ;;
  uninstall)
    if [[ -e $plist || -L $plist ]]; then
      owns_plist || fail '既存の LaunchAgent がこのチェックアウトと一致しません。'
    fi
    stop_service
    if owns_plist; then
      /bin/rm "$plist"
    fi
    ;;
esac
