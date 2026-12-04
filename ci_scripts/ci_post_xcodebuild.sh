#!/bin/bash
# Runs on the PDF editor branch or on the separate opt-in validation workflow.
set -euo pipefail
[[ "${QR_VALIDATE_ARCHIVE:-0}" == 1 || "${CI_BRANCH:-}" == feature/studio-pdf-original-editing || "${CI_BRANCH:-}" == beta/yaro-iphone-diagnostics ]] || exit 0
[[ "${CI_XCODEBUILD_ACTION:-}" == archive ]] || exit 0
[[ "${CI_XCODEBUILD_EXIT_CODE:-0}" == 0 ]] || exit 0
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Inspect an App Store distribution export if it is available locally.
# This invokes the checker only; it does not transmit or distribute the file.
if [[ -n "${CI_APP_STORE_SIGNED_APP_PATH:-}" && -e "$CI_APP_STORE_SIGNED_APP_PATH" ]]; then
  bash "$root/Tools/verify-signed-qr-archive.sh" "$CI_APP_STORE_SIGNED_APP_PATH"
else
  [[ "${QR_VALIDATE_ARCHIVE:-0}" == 1 ]] || { echo "Export signé Apple Distribution manquant avant TestFlight." >&2; exit 1; }
  target="${CI_AD_HOC_SIGNED_APP_PATH:-${CI_DEVELOPMENT_SIGNED_APP_PATH:-${CI_ARCHIVE_PATH:-}}}"
  [[ -n "$target" ]] || { echo "Archive iPhone fournie par Xcode Cloud introuvable." >&2; exit 1; }
  bash "$root/Tools/verify-signed-qr-archive.sh" --no-distribution "$target"
fi
