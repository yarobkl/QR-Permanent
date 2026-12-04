import json
import os
from pathlib import Path
import re
import signal
import subprocess
import time

temp = Path(os.environ["RUNNER_TEMP"])
device = os.environ["QR_STUDIO_DEVICE"]
movie = temp / "Yaro-langues-brut.mp4"
markers = {}
with (temp / "yaro-language-record.log").open("w") as recorder_log:
    started = time.monotonic()
    recorder = subprocess.Popen(
        ["xcrun", "simctl", "io", device, "recordVideo", "--codec=h264", str(movie)],
        stdout=recorder_log, stderr=subprocess.STDOUT,
    )
    try:
        # Give simctl time to subscribe to the display before starting XCTest.
        time.sleep(2)
        if recorder.poll() is not None:
            raise RuntimeError("The Simulator screen recorder did not start.")
        cmd = [
            "xcodebuild", "test-without-building", "-project", "QRPermanent.xcodeproj", "-scheme", "QRPermanent",
            "-destination", f"platform=iOS Simulator,id={device}",
            "-derivedDataPath", str(temp / "YaroDerived"), "-parallel-testing-enabled", "NO",
            "-resultBundlePath", str(temp / "YaroCapture.xcresult"),
            "-only-testing:QRPermanentUITests/PDFFormTests/testYaroLanguageRecording", "CODE_SIGNING_ALLOWED=NO",
        ]
        with (temp / "yaro-language-video.log").open("w") as log:
            with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  text=True, bufsize=1) as tests:
                for line in tests.stdout:
                    print(line, end="", flush=True)
                    log.write(line)
                    m = re.search(r"\[YARO-VIDEO\] ([A-Z-]+)", line)
                    if m:
                        markers[m.group(1)] = round(time.monotonic() - started, 2)
                result = tests.wait()
    finally:
        if recorder.poll() is None:
            recorder.send_signal(signal.SIGINT)
            try:
                recorder.wait(timeout=45)
            except subprocess.TimeoutExpired:
                recorder.terminate()
                recorder.wait(timeout=10)
        (temp / "yaro-language-timeline.json").write_text(json.dumps(markers, indent=2))
if result != 0:
    raise SystemExit(result)
if not movie.is_file() or movie.stat().st_size < 10000:
    raise RuntimeError("No readable native recording was collected.")
