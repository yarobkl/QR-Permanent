"""Apply transient hooks only in the isolated CI checkout."""
from pathlib import Path
source = Path("QRPermanent/Views/RootTabView.swift")
text = source.read_text()
needle = "        .onChange(of: drawing) { _, _ in removePlacement() }"
assert text.count(needle) == 1
text = text.replace(needle, needle + """
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--qa-pdf24-release") else { return }
            exportSignedCopy()
            guard let output else { return }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? FileManager.default.copyItem(at: output, to: docs.appendingPathComponent("qa-signed.pdf"))
        }
""")
source.write_text(text + "\n" + Path("qa/pdf24/SimulatorFixture.swift").read_text())
app = Path("QRPermanent/QRPermanentApp.swift")
text = app.read_text()
needle = "            AppLanguageRoot()"
assert text.count(needle) == 1
app.write_text(text.replace(needle, """            if ProcessInfo.processInfo.arguments.contains("--qa-pdf24-release") {
                StudioRelease24Fixture()
            } else {
                AppLanguageRoot()
            }"""))
