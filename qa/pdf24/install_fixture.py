"""Only executed in the isolated CI checkout; production files remain unchanged in Git."""
from pathlib import Path

source = Path("QRPermanent/Views/RootTabView.swift")
with source.open("a") as file:
    file.write("\n")
    file.write(Path("qa/pdf24/SimulatorFixture.swift").read_text())
tests = Path("QRPermanentUITests/LanguageTests.swift")
with tests.open("a") as file:
    file.write(Path("qa/pdf24/SimulatorTest.swift").read_text())
app = Path("QRPermanent/QRPermanentApp.swift")
text = app.read_text()
needle = "            AppLanguageRoot()"
assert text.count(needle) == 1
app.write_text(text.replace(needle, '''            if ProcessInfo.processInfo.arguments.contains("--qa-pdf24-release") {
                StudioRelease24Fixture()
            } else {
                AppLanguageRoot()
            }'''))
