#!/bin/bash
# Runs only when the separate archive-validation workflow enables the flag.
set -euo pipefail
[[ "${QR_VALIDATE_ARCHIVE:-0}" == 1 ]] || exit 0
[[ "${CI_XCODEBUILD_ACTION:-}" == archive ]] || exit 0
[[ "${CI_XCODEBUILD_EXIT_CODE:-0}" == 0 ]] || exit 0
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target="${CI_AD_HOC_SIGNED_APP_PATH:-${CI_DEVELOPMENT_SIGNED_APP_PATH:-${CI_ARCHIVE_PATH:-}}}"
[[ -n "$target" ]] || { echo "Archive iPhone fournie par Xcode Cloud introuvable." >&2; exit 1; }
bash "$root/Tools/verify-signed-qr-archive.sh" --no-distribution "$target"
