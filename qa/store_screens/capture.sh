#!/bin/bash
set -euo pipefail
device=$1
expected=$2
platform=$3
app="$(find "$RUNNER_TEMP/qr-derived/Build/Products" -type d -name 'QR Permanent.app' -print -quit)"
bundle=com.yaroconsulting.qrpermanent
[ -n "$app" ]
xcrun simctl ui "$device" appearance light
if [ "$platform" = iphone-6-9 ]; then
  xcrun simctl status_bar "$device" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState unplugged --batteryLevel 100
else
  xcrun simctl status_bar "$device" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 --batteryState unplugged --batteryLevel 100
fi
xcrun simctl install "$device" "$app"
container="$(xcrun simctl get_app_container "$device" "$bundle" data)"
mkdir -p "$container/tmp"
mkdir -p "output/$platform"
frames=(create cards studio compression languages)
for language in fr en; do
    if [ "$language" = fr ]; then region=fr_FR; else region=en_US; fi
    out="output/$platform/$language"
    mkdir -p "$out"
    python3 qa/store_screens/make_demo_pdf.py "$container/tmp/Atelier-Nova.pdf" "$language"
    for n in "${!frames[@]}"; do
        scene="${frames[$n]}"
        printf -v order '%02d' "$((n+1))"
        rm -f "$container/tmp/qr-store-screenshot-ready"
        SIMCTL_CHILD_QR_STORE_SHOT="$scene" SIMCTL_CHILD_QR_STORE_LOCALE="$language" xcrun simctl launch --terminate-running-process "$device" "$bundle" -AppleLanguages "($language)" -AppleLocale "$region"
        for attempt in $(seq 1 38); do
            [ ! -f "$container/tmp/qr-store-screenshot-ready" ] || break
            sleep 1
        done
        if [ ! -f "$container/tmp/qr-store-screenshot-ready" ]; then
            printf 'TIMED OUT: %s / %s / %s\n' "$platform" "$language" "$scene"
            xcrun simctl io "$device" screenshot "$RUNNER_TEMP/timeout.png" || true
            exit 2
        fi
        marker="$(cat "$container/tmp/qr-store-screenshot-ready")"
        printf 'CAPTURE: %s / %s / %s: %s\n' "$platform" "$language" "$scene" "$marker"
        case "$marker" in ready*) ;; *) exit 2;; esac
        sleep 1.1  # allow native scene and sheet transitions to settle before capture
        file="$out/$order-$scene.png"
        xcrun simctl io "$device" screenshot "$file"
        # Simulator captures may carry an alpha channel. Produce opaque native RGB PNGs without scaling.
        python3 - "$file" <<'PY'
from pathlib import Path
import sys
from PIL import Image
f=Path(sys.argv[1]); im=Image.open(f); im.load()
if im.mode != "RGB":
    rgba=im.convert("RGBA")
    opaque=Image.new("RGB",rgba.size,"white")
    opaque.paste(rgba,mask=rgba.getchannel("A"))
    opaque.save(f,format="PNG")
PY
        python3 qa/store_screens/check_png.py "$file" "$expected" | tee -a "output/$platform/verified.txt"
    done
done
