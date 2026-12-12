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
has_app=1
if [[ -e "$app" || -L "$app" ]]; then
  [[ ! -L "$app" && -x "$app/Contents/MacOS/AgentReap" &&
     "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == local.agentreap.app ]] || exit 5
  codesign --verify --strict "$app"
elif [[ -d "$state_root/original-launchers" ]]; then
  has_app=0
  [[ -f "$state_root/installed-app" && "$(cat "$state_root/installed-app")" == "$app" ]] || {
    echo 'Incomplete installation. Check the installed location and launcher backups.' >&2
    exit 5
  }
else
  echo 'Already uninstalled'
  exit 0
fi
helper="$(cd "$(dirname "$0")" && pwd)/TailClear.app"
[[ -x "$helper/Contents/MacOS/AgentReap" ]] || helper="$app"
[[ -x "$helper/Contents/MacOS/AgentReap" ]] || { echo 'Run Uninstall.command from the complete package.' >&2; exit 5; }
codesign --verify --strict "$helper"
if [[ "${1:-}" != --locked ]]; then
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
  if [[ "$has_app" == 1 && "${AGENTREAP_SKIP_SERVICE:-0}" != 1 ]]; then
    "$app/Contents/MacOS/AgentReap" --register-service || echo "Check background authorization in TailClear." >&2
  fi
  echo "Uninstall interrupted. Check the application and backups in $archive." >&2
  exit "$status"
}
trap rollback EXIT
if [[ "${AGENTREAP_SKIP_SERVICE:-0}" != 1 ]]; then
  service_app="$app"
  if [[ "$has_app" == 0 ]]; then service_app="$helper"; fi
  "$service_app/Contents/MacOS/AgentReap" --unregister-service
  "$service_app/Contents/MacOS/AgentReap" --stop-daemon
  "$helper/Contents/MacOS/AgentReap" --verify-service-stopped
fi
for name in agentreap-native ai-task; do
  if [[ -L "$bin_root/$name" && "$(readlink "$bin_root/$name")" == "$app/Contents/MacOS/AgentReap" ]]; then
    mv "$bin_root/$name" "$archive/$name"
    [[ ! -e "$backup/$name" && ! -L "$backup/$name" ]] || cp -P "$backup/$name" "$bin_root/$name"
  fi
done
if [[ "$has_app" == 1 ]]; then mv "$app" "$saved_app"; fi
if [[ "$helper" == "$app" ]]; then helper="$saved_app"; fi
check_idle
if [[ -d "$backup" ]]; then mv "$backup" "$archive/original-launchers"; fi
trap - EXIT
echo "Uninstalled. Task history and backups are available in $state_root."
