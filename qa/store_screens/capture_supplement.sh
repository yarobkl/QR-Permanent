#!/bin/bash
set -euo pipefail
device=$1
app="$(find "$RUNNER_TEMP/qr-gallery-derived/Build/Products" -type d -name 'QR Permanent.app' -print -quit)"
bundle=com.yaroconsulting.qrpermanent
[ -n "$app" ]
xcrun simctl ui "$device" appearance light
xcrun simctl status_bar "$device" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100
xcrun simctl install "$device" "$app"
container="$(xcrun simctl get_app_container "$device" "$bundle" data)"
mkdir -p "$container/tmp"
mkdir -p supplemental/proof
for language in fr en; do
    if [ "$language" = fr ]; then region=fr_FR; else region=en_US; fi
    out="supplemental/raw/$language"
    mkdir -p "$out"
    python3 qa/store_screens/make_demo_pdf.py "$container/tmp/Atelier-Nova.pdf" "$language"
    for scene in signature word word-result; do
        rm -f "$container/tmp/qr-store-screenshot-ready"
        SIMCTL_CHILD_QR_STORE_SHOT="$scene" SIMCTL_CHILD_QR_STORE_LOCALE="$language" xcrun simctl launch --terminate-running-process "$device" "$bundle" -AppleLanguages "($language)" -AppleLocale "$region"
        for attempt in $(seq 1 40); do
            [ ! -f "$container/tmp/qr-store-screenshot-ready" ] || break
            sleep 1
        done
        if [ ! -f "$container/tmp/qr-store-screenshot-ready" ]; then
          printf 'SUPPLEMENTAL TIMEOUT: %s / %s\n' "$language" "$scene"
          exit 2
        fi
        marker="$(cat "$container/tmp/qr-store-screenshot-ready")"
        case "$marker" in "ready: "*) ;; *) echo "$marker"; exit 2;; esac
        file="${marker#ready: }"
        test -s "$file"
        sleep 2.2
        xcrun simctl io "$device" screenshot "$out/$scene.png"
        python3 - "$out/$scene.png" <<'PY'
import sys
from PIL import Image
path=sys.argv[1]; im=Image.open(path)
if im.mode != "RGB":
    im=im.convert("RGBA"); result=Image.new("RGB",im.size,"white")
    result.paste(im,mask=im.getchannel("A")); result.save(path,"PNG")
PY
        python3 qa/store_screens/check_png.py "$out/$scene.png" 1320x2868
        if [ "$scene" = signature ]; then
          cp "$file" "supplemental/proof/$language-demo-signed.pdf"
        elif [ "$scene" = word ]; then
          cp "$file" "supplemental/proof/$language-demo-export.docx"
        fi
        echo "REAL_RESULT $language $scene $(wc -c < "$file" | tr -d ' ') bytes"
    done
done
python3 - <<'PY'
import zipfile
for locale,sample in [('fr','Dossier créatif'),('en','Creative Brief')]:
    with zipfile.ZipFile(f'supplemental/proof/{locale}-demo-export.docx') as doc:
        assert doc.testzip() is None
        text=doc.read('word/document.xml').decode()
        assert sample in text, (locale,text)
    print(f'DOCX_VALIDATED {locale} {sample}')
PY
