#!/usr/bin/env python3
"""Create a wholly fictional, uncompressed project brief for a real compression capture."""
import sys
from pathlib import Path

destination, language = Path(sys.argv[1]), sys.argv[2]
def literal(text):
    return text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
def txt(x,y,n,text,font="F1",color="0.10 0.16 0.28"):
    return f"BT /{font} {n} Tf {color} rg {x} {y} Td ({literal(text)}) Tj ET\n"

w,h=1024,1536
raw=bytearray()
for y in range(h):
    for x in range(w):
        # Subtle decorative paper texture, not an external image or any personal information.
        salt = (x * 11 + y * 17 + (x*y) % 19) % 12
        raw.extend([240 + salt // 3, 242 + salt // 3, 247 + salt // 4])

lines_en = [("01  Purpose","Explore three visual routes for a fictional studio."),
            ("02  Deliverables","Inspiration board, layout study and sample PDF."),
            ("03  Timeline","Kick-off · Concepts · Review · Final delivery")]
lines_fr = [("01  Objectif","Explorer trois pistes visuelles pour un studio fictif."),
            ("02  Livrables","Planche, étude de mise en page et PDF d'exemple."),
            ("03  Planning","Lancement · Pistes · Relecture · Livraison")]
banner = "Dossier créatif" if language=="fr" else "Creative Brief"
note = "Exemple fictif · QR Permanent 2.0" if language=="fr" else "Fictional sample · QR Permanent 2.0"
lines=lines_fr if language=="fr" else lines_en
p = "q 612 0 0 792 0 0 cm /Im0 Do Q\n"
p += "0.07 0.12 0.23 rg 0 524 612 268 re f\n"
p += "0.22 0.34 0.54 rg 0 524 612 6 re f\n"
p += txt(54,716,17,"ATELIER NOVA","F2","0.73 0.81 0.96")
p += txt(54,646,45,banner,"F2","1 1 1")
p += txt(54,593,16,note,"F1","0.86 0.89 0.97")
for index,(title,description) in enumerate(lines):
    y=464-index*116
    p += f"1 1 1 rg 52 {y-68} 508 92 re f\n"
    p += txt(73,y-8,20,title,"F2")
    p += txt(73,y-43,15,description)
p += txt(52,64,11,"NOVA / 01",color="0.34 0.43 0.61")
def stream(payload,fields=""):
    return f"<< /Length {len(payload)} {fields} >>\nstream\n".encode()+payload+b"\nendstream"
objects=[
    b"<< /Type /Catalog /Pages 2 0 R >>",
    b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R /F2 6 0 R >> /XObject << /Im0 7 0 R >> >> >>",
    stream(p.encode("cp1252")),
    b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
    b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>",
    stream(raw,f"/Type /XObject /Subtype /Image /Width {w} /Height {h} /ColorSpace /DeviceRGB /BitsPerComponent 8")
]
data=bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
offsets=[0]
for n,obj in enumerate(objects,1):
    offsets.append(len(data))
    data.extend(f"{n} 0 obj\n".encode()+obj+b"\nendobj\n")
xref=len(data)
data.extend(f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode())
for offset in offsets[1:]:
    data.extend(f"{offset:010d} 00000 n \n".encode())
data.extend(f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())
destination.write_bytes(data)
print(f"synthetic fixture: {len(data)} bytes ({language})")
