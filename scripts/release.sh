#!/bin/bash
# Public distribution gate: deliberately fails when Developer ID/notarization are absent.
set -euo pipefail
: "${AGENTREAP_SIGN_IDENTITY:?Developer ID Application identity required}"
: "${AGENTREAP_NOTARY_PROFILE:?Keychain notarization profile required}"
[[ "$AGENTREAP_SIGN_IDENTITY" != '-' ]] || { echo 'Ad hoc signing is preview-only';exit 2; }
"$(dirname "$0")/package.sh"
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
version="$("$project_dir/.build/release/AgentReap" --version)"
archive="$project_dir/dist/TailClear-${version#TailClear }-macos-arm64.zip"
xcrun notarytool submit "$archive" --keychain-profile "$AGENTREAP_NOTARY_PROFILE" --wait
app="$project_dir/dist/TailClear/TailClear.app"
xcrun stapler staple "$app"
spctl --assess --type execute "$app"
ditto --norsrc --noextattr --noacl -c -k --keepParent "$project_dir/dist/TailClear" "$archive"
(cd "$project_dir/dist"; shasum -a 256 "$(basename "$archive")" > "$(basename "$archive").sha256")
echo 'Signed and notarized artifact prepared locally; nothing published.'
