#!/usr/bin/env bash
# Run on a macOS build host before approving internal TestFlight.
# Accepts the final distribution .app or an .xcarchive.
set -euo pipefail

fail() { printf 'Archive QR non validée : %s\n' "$*" >&2; exit 1; }
[[ "$(uname -s)" == Darwin ]] || fail "utiliser un hôte macOS avec Xcode"
mode=distribution
if [[ "${1:-}" == --no-distribution ]]; then mode=validation; shift; fi
source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target="${1:-${CI_APP_STORE_SIGNED_APP_PATH:-${CI_ARCHIVE_PATH:-}}}"
[[ -n "$target" ]] || fail "fournir un .app signé ou un .xcarchive"
shopt -s nullglob
work=""
cleanup() { if [[ -n "$work" ]]; then rm -rf -- "$work"; fi; }
trap cleanup EXIT
# Xcode Cloud's signed-app variables can point at export directories.
if [[ -d "$target" && "$target" != *.xcarchive && "$target" != *.app ]]; then
  candidates=( "$target"/*.ipa "$target"/*.app )
  (( ${#candidates[@]} == 1 )) || fail "le dossier d’export doit contenir exactement un .ipa ou .app"
  target="${candidates[0]}"
fi
case "$target" in
  *.xcarchive) app="$target/Products/Applications/QR Permanent.app" ;;
  *.app) app="$target" ;;
  *.ipa)
    [[ -s "$target" ]] || fail ".ipa vide ou absent"
    work="$(mktemp -d "${TMPDIR:-/tmp}/qr-archive.XXXXXXXX")"
    ditto -x -k "$target" "$work" || fail "impossible de lire le .ipa signé"
    apps=( "$work/Payload/"*.app )
    (( ${#apps[@]} == 1 )) || fail "le .ipa doit contenir exactement une app"
    app="${apps[0]}"
    ;;
  *) fail "export .ipa, .app ou .xcarchive attendu" ;;
esac
[[ -d "$app" ]] || fail "bundle app absent"
[[ -s "$app/Info.plist" ]] || fail "Info.plist absent"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2"; }
plist_id="$(plist CFBundleIdentifier "$app/Info.plist")"
[[ "$plist_id" == com.yaroconsulting.qrpermanent ]] || fail "identifiant d’application inattendu"
build="$(plist CFBundleVersion "$app/Info.plist")"
[[ "$build" =~ ^[0-9]+$ ]] || fail "numéro de build invalide"
if [[ "$mode" == distribution ]]; then
  (( 10#$build > 26 )) || fail "numéro de build non supérieur à 26"
fi
framework="$app/Frameworks/PDFium.framework"
[[ -s "$framework/PDFium" ]] || fail "PDFium.framework absent"
main_executable="$app/$(plist CFBundleExecutable "$app/Info.plist")"
# Verify loader resolution, not merely the presence of the signed framework.
# A signed archive can still fail before main() if LC_RPATH omits Frameworks.
main_rpaths="$(xcrun otool -l -arch arm64 "$main_executable" | awk '
  $1=="cmd" { active=($2=="LC_RPATH") }
  active && $1=="path" { print $2; active=0 }
')"
grep -Fx '@executable_path/Frameworks' <<<"$main_rpaths" >/dev/null ||
  fail "LC_RPATH @executable_path/Frameworks absent dans l’application"
deps="$(xcrun otool -L -arch arm64 "$main_executable")"
awk '$1=="@rpath/PDFium.framework/PDFium" {found=1} END{exit !found}' <<<"$deps" ||
  fail "dépendance PDFium absente ou chemin de chargement inattendu"
install_name="$(xcrun otool -D -arch arm64 "$framework/PDFium" | tail -n 1)"
[[ "$install_name" == '@rpath/PDFium.framework/PDFium' ]] ||
  fail "nom d’installation PDFium inattendu"
for binary in "$main_executable" "$framework/PDFium"; do
  [[ -s "$binary" ]] || fail "exécutable absent"
  [[ "$(xcrun lipo -archs "$binary")" == arm64 ]] || fail "binaire iPhone arm64 attendu : $binary"
  xcrun vtool -show-build "$binary" | grep -Eq '^[[:space:]]*platform (IOS|2)$' || fail "binaire iPhoneOS attendu : $binary"
done
diff -qr "$source_dir/QRPermanent/PDFiumNotices" "$app/PDFiumNotices" || fail "notices PDFium manquantes ou différentes"
codesign --verify --strict "$framework"
codesign --verify --deep --strict "$app"
for bundle in "$app" "$framework"; do
  details="$(codesign -dvv "$bundle" 2>&1)"
  grep -qx 'TeamIdentifier=UK4UQCQ57G' <<<"$details" || fail "équipe Apple inattendue : $bundle"
  if [[ "$mode" == distribution ]]; then
    grep '^Authority=Apple Distribution:' <<<"$details" >/dev/null || fail "signature de distribution Apple attendue : $bundle"
  else
    grep -E '^Authority=Apple (Development|Distribution):' <<<"$details" >/dev/null || fail "signature Apple attendue : $bundle"
  fi
done
printf 'Archive QR Permanent %s : signature (%s), iPhone arm64, chargement PDFium et notices vérifiés.\n' "$build" "$mode"
