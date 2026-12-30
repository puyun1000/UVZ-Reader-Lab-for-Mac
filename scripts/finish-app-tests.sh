#!/bin/zsh
# After all test processes exit, drop only this checkout's test registration.
# Neither downloaded apps nor the user's Dock and Spotlight settings are changed.
set -eu
root="${0:A:h:h}"
build="$root/UVZ Reader Lab.app"
installed="/Applications/UVZ Reader Lab.app"
registry=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
identifier=local.uvzreaderlab.rebuild
[[ -x "$registry" && -d "$installed" && -d "$build" && ! -L "$build" && ! "$build" -ef "$installed" ]] || exit 0
for app in "$build" "$installed"; do
  [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$identifier" ]] || exit 1
done
if /usr/sbin/lsof -t "$build/Contents/MacOS/UVZReaderLab" >/dev/null 2>&1; then
  print -u2 "请先退出本次构建的测试副本，再结束应用注册核验。"
  exit 1
fi
"$registry" -u "$build" || print -u2 "测试副本未登记或无法移除其登记。"
"$registry" -f "$installed"
/usr/bin/mdimport -i "$installed"
/usr/bin/swift -e '
import AppKit
let id = "local.uvzreaderlab.rebuild"
let target = URL(fileURLWithPath:"/Applications/UVZ Reader Lab.app",isDirectory:true)
let ws = NSWorkspace.shared
guard ws.urlForApplication(withBundleIdentifier:id)?.standardizedFileURL == target.standardizedFileURL,
      ws.icon(forFile:target.path).isValid else { exit(1) }
print("应用程序目录中的 Reader Lab 为当前首选，图标已加载。")
'
