#!/bin/bash

resolve_widget_app() {
  widget_app=${AI_USAGE_DASHBOARD_WIDGET_APP:-"$home_dir/Applications/AI Usage Widget.app"}
  [[ $widget_app == /* && ${widget_app##*/} == ?*.app ]] ||
    fail 'AI_USAGE_DASHBOARD_WIDGET_APP には .app の絶対パスを指定してください。'
  widget_executable="$widget_app/Contents/MacOS/AIUsageWidget"
}

is_widget_app() {
  local app=$1 contents="$1/Contents" info="$1/Contents/Info.plist"
  local executable="$1/Contents/MacOS/AIUsageWidget" size
  [[ -d $app && ! -L $app && -d $contents && ! -L $contents &&
     -d $contents/MacOS && ! -L $contents/MacOS &&
     -x $executable && -f $executable && ! -L $executable &&
     -f $info && ! -L $info ]] || return 1
  size=$(/usr/bin/stat -f '%z' "$info") || return 1
  (( size <= 16384 )) || return 1
  [[ $(/usr/bin/plutil -extract CFBundleIdentifier raw -expect string -o - -- "$info" 2>/dev/null) == local.ai-usage-dashboard.widget &&
     $(/usr/bin/plutil -extract CFBundleExecutable raw -expect string -o - -- "$info" 2>/dev/null) == AIUsageWidget ]]
}
