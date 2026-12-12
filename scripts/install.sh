#!/bin/bash
# Install or upgrade the adjacent local application. No downloads or quarantine removal.
set -euo pipefail
package_dir="$(cd "$(dirname "$0")" && pwd)"
source_app="${AGENTREAP_INSTALL_SOURCE:-$package_dir/TailClear.app}"
target_root="${AGENTREAP_INSTALL_ROOT:-$HOME/Applications}"
state_root="${AGENTREAP_DATA:-$HOME/Library/Application Support/AgentReap}"
bin_root="${AGENTREAP_BIN_DIR:-$HOME/.local/bin}"
target_app="$target_root/TailClear.app"
legacy_app="$target_root/AgentReap.app"
[[ -x "$source_app/Contents/MacOS/AgentReap" ]] || { echo 'Application missing';exit 2; }
codesign --verify --strict "$source_app"
if [[ "${1:-}" != --locked ]]; then
  "$source_app/Contents/MacOS/AgentReap" --maintenance "$0"
  if [[ "${AGENTREAP_SKIP_SERVICE:-0}" != 1 ]]; then open "$target_app"; fi
  exit 0
fi
"$source_app/Contents/MacOS/AgentReap" --native-selftest
# Check the records with the new reader, including upgrades from older previews.
check_idle() {
  task_status=0
  "$source_app/Contents/MacOS/AgentReap" --has-active-tasks || task_status=$?
  if [[ $task_status != 1 ]]; then
    echo 'Finish active tasks or check unreadable task records before installing.' >&2
    exit 4
  fi
}
check_idle
for existing in "$target_app" "$legacy_app"; do
  if [[ -e "$existing" || -L "$existing" ]]; then
    if [[ -L "$existing" || ! -x "$existing/Contents/MacOS/AgentReap" ||
          "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$existing/Contents/Info.plist" 2>/dev/null)" != local.agentreap.app ]]; then
      echo "Unrecognized app at $existing. No changes made." >&2
      exit 5
    fi
    codesign --verify --strict "$existing"
  fi
done
for name in agentreap-native ai-task; do
  entry="$bin_root/$name"
  if [[ -d "$entry" || ( -e "$entry" && ! -f "$entry" && ! -L "$entry" ) ]]; then
    echo "Cannot install over $entry." >&2
    exit 5
  fi
  if [[ -f "$state_root/original-launchers/$name.captured" && ( -e "$entry" || -L "$entry" ) ]]; then
    destination="$(readlink "$entry" || true)"
    if [[ "$destination" != "$target_app/Contents/MacOS/AgentReap" && "$destination" != "$legacy_app/Contents/MacOS/AgentReap" ]]; then
      echo "The launcher $entry has been replaced since installation. Preserving it." >&2
      exit 5
    fi
  fi
done
mkdir -p "$target_root" "$state_root/backups" "$bin_root"
chmod 700 "$state_root"
backup="$state_root/backups/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$backup"
stage="$(mktemp -d "$target_root/.TailClear.new.XXXXXXXX")"
ditto "$source_app" "$stage"
codesign --verify --strict "$stage"
mkdir -p "$state_root/original-launchers"
for name in agentreap-native ai-task; do
  if [[ ! -e "$state_root/original-launchers/$name.captured" ]]; then
    [[ ! -e "$bin_root/$name" && ! -L "$bin_root/$name" ]] || cp -P "$bin_root/$name" "$state_root/original-launchers/$name"
    touch "$state_root/original-launchers/$name.captured"
  fi
  [[ ! -e "$bin_root/$name" && ! -L "$bin_root/$name" ]] || cp -P "$bin_root/$name" "$backup/$name"
  ln -s "$target_app/Contents/MacOS/AgentReap" "$bin_root/.$name.new.$$"
done

rollback() {
  local status=$?
  trap - EXIT
  if [[ ! -d "$stage" && -d "$target_app" ]]; then
    mv "$target_app" "$backup/failed.app"
  fi
  for old in TailClear.app AgentReap.app; do
    if [[ -d "$backup/$old" ]]; then mv "$backup/$old" "$target_root/$old"; fi
  done
  for name in agentreap-native ai-task; do
    if [[ -L "$bin_root/$name" && "$(readlink "$bin_root/$name")" == "$target_app/Contents/MacOS/AgentReap" ]]; then
      mv "$bin_root/$name" "$backup/$name.failed"
      if [[ -e "$backup/$name" || -L "$backup/$name" ]]; then cp -P "$backup/$name" "$bin_root/$name"; fi
    fi
  done
  if [[ "${AGENTREAP_SKIP_SERVICE:-0}" != 1 ]]; then
    for old in "$target_app" "$legacy_app"; do
      if [[ -x "$old/Contents/MacOS/AgentReap" ]]; then
        "$old/Contents/MacOS/AgentReap" --register-service || echo "Check background service in TailClear." >&2
        break
      fi
    done
  fi
  exit "$status"
}
trap rollback EXIT
for existing in "$target_app" "$legacy_app"; do
  if [[ -d "$existing" ]]; then
    if [[ "${AGENTREAP_SKIP_SERVICE:-0}" != 1 ]]; then
      "$existing/Contents/MacOS/AgentReap" --unregister-service
      "$existing/Contents/MacOS/AgentReap" --stop-daemon
      "$source_app/Contents/MacOS/AgentReap" --verify-service-stopped
    fi
    mv "$existing" "$backup/$(basename "$existing")"
  fi
done
# Older builds can register work without taking the maintenance lock.
# Recheck after their executable paths have been withdrawn.
check_idle
mv "$stage" "$target_app"
codesign --verify --strict "$target_app"
for name in agentreap-native ai-task; do
  mv -f "$bin_root/.$name.new.$$" "$bin_root/$name"
done
printf '%s\n' "$target_app" > "$state_root/installed-app"
printf '%s\n' "$backup" > "$state_root/last-backup"
trap - EXIT
if [[ "${AGENTREAP_SKIP_SERVICE:-0}" != 1 ]]; then
  lsreg="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  if [[ -x "$lsreg" ]]; then
    "$lsreg" -u "$legacy_app" >/dev/null 2>&1 || true
    "$lsreg" -f "$target_app" >/dev/null 2>&1 || true
  fi
  touch "$target_app"
  "$target_app/Contents/MacOS/AgentReap" --register-service || echo 'Open TailClear to finish background authorization.'
  ready=0
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    if "$target_app/Contents/MacOS/AgentReap" doctor > "$state_root/install-health.json"; then ready=1; break; fi
    sleep 1
  done
  [[ "$ready" = 1 ]] || echo 'Installed, but system background protection is not ready. Open the app and finish authorization.'
fi
printf 'Installed: %s\nBackup: %s\n' "$target_app" "$backup"
