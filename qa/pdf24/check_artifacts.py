from pathlib import Path
from zipfile import ZipFile
import sys
import xml.etree.ElementTree as ET
from pypdf import PdfReader

docs = Path(sys.argv[1])
with ZipFile(docs / "qa-result.docx") as package:
    assert package.testzip() is None
    assert {"[Content_Types].xml", "_rels/.rels", "word/document.xml"} == set(package.namelist())
    ns = {"w": "http://schemas.openxmlformats.org/wordprocessingml/2006/main"}
    paragraphs = [element.text or "" for element in ET.fromstring(package.read("word/document.xml")).findall(".//w:t", ns)]
    assert "QA studio PDF & edition" in paragraphs and "Synthetic offline source" in paragraphs, paragraphs
    print("Valid .docx ZIP + OOXML parts and exact editable text, including ampersand.")
original = PdfReader(docs / "qa-original.pdf")
signed = PdfReader(docs / "qa-signed.pdf")
assert len(original.pages) == len(signed.pages) == 1
assert len(original.pages[0].get("/Annots", [])) == 0
marks = [item.get_object() for item in signed.pages[0].get("/Annots", [])]
assert len(marks) == 1 and marks[0]["/Subtype"] == "/Ink" and len(marks[0]["/InkList"][0]) == 8
assert original.pages[0].extract_text() == signed.pages[0].extract_text()
print("Signed copy reopened with exactly one handwritten Ink annotation; original stays clean, text unchanged.")
