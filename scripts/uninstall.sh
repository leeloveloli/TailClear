#!/bin/bash
# Preserve records and saved outputs; refuse to uninstall during managed work.
set -euo pipefail
target_root="${AGENTREAP_INSTALL_ROOT:-$HOME/Applications}"
state_root="${AGENTREAP_DATA:-$HOME/Library/Application Support/AgentReap}"
bin_root="${AGENTREAP_BIN_DIR:-$HOME/.local/bin}"
app="$target_root/TailClear.app"
if [[ ! -x "$app/Contents/MacOS/AgentReap" && -x "$target_root/AgentReap.app/Contents/MacOS/AgentReap" ]]; then
  app="$target_root/AgentReap.app"
fi
[[ -x "$app/Contents/MacOS/AgentReap" ]] || { echo 'Already uninstalled';exit 0; }
[[ ! -L "$app" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == local.agentreap.app ]] || exit 5
codesign --verify --strict "$app"
helper="$(cd "$(dirname "$0")" && pwd)/TailClear.app"
[[ -x "$helper/Contents/MacOS/AgentReap" ]] || helper="$app"
if [[ "${1:-}" != --locked ]]; then
  codesign --verify --strict "$helper"
  exec "$helper/Contents/MacOS/AgentReap" --maintenance "$0"
fi
check_idle() {
  task_status=0
  "$helper/Contents/MacOS/AgentReap" --has-active-tasks || task_status=$?
  if [[ $task_status != 1 ]]; then
    echo 'Finish active tasks or check unreadable records before uninstalling.';exit 4
  fi
}

check_idle
backup="$state_root/original-launchers"
archive="$state_root/backups/uninstalled-$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$archive"
saved_app="$archive/$(basename "$app")"
rollback() {
  local status=$?
  trap - EXIT
  set +e
  if [[ -d "$saved_app" && ! -e "$app" ]]; then mv "$saved_app" "$app"; fi
  if [[ -d "$archive/original-launchers" ]]; then mv "$archive/original-launchers" "$backup"; fi
  for name in agentreap-native ai-task; do
    if [[ -L "$archive/$name" ]]; then
      if [[ -e "$bin_root/$name" || -L "$bin_root/$name" ]]; then
        mv "$bin_root/$name" "$archive/$name.restore"
      fi
      mv "$archive/$name" "$bin_root/$name"
    fi
  done
  if [[ "${AGENTREAP_SKIP_SERVICE:-0}" != 1 ]]; then
    "$app/Contents/MacOS/AgentReap" --register-service || echo "Check background authorization in TailClear." >&2
  fi
  echo "Uninstall interrupted. Check the application and backups in $archive." >&2
  exit "$status"
}
trap rollback EXIT
if [[ "${AGENTREAP_SKIP_SERVICE:-0}" != 1 ]]; then
  "$app/Contents/MacOS/AgentReap" --unregister-service
  "$app/Contents/MacOS/AgentReap" --stop-daemon
  "$helper/Contents/MacOS/AgentReap" --verify-service-stopped
fi
for name in agentreap-native ai-task; do
  if [[ -L "$bin_root/$name" && "$(readlink "$bin_root/$name")" == "$app/Contents/MacOS/AgentReap" ]]; then
    mv "$bin_root/$name" "$archive/$name"
    [[ ! -e "$backup/$name" && ! -L "$backup/$name" ]] || cp -P "$backup/$name" "$bin_root/$name"
  fi
done
mv "$app" "$saved_app"
if [[ "$helper" == "$app" ]]; then helper="$saved_app"; fi
check_idle
if [[ -d "$backup" ]]; then mv "$backup" "$archive/original-launchers"; fi
trap - EXIT
echo "Removed app and its own launchers; retained state, task history and reversible app backup: $archive"
