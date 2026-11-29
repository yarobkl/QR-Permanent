from pathlib import Path
import sys

def stream(data, extras=b''):
    return b'<< /Length '+str(len(data)).encode()+b' '+extras+b' >>\nstream\n'+data+b'\nendstream'
def pack(objects):
    out=bytearray(b'%PDF-1.4\n%\xd0\xd1\xd2\xd3\n')
    offsets=[0]
    for i, value in enumerate(objects, 1):
        offsets.append(len(out)); out += f'{i} 0 obj\n'.encode()+value+b'\nendobj\n'
    start=len(out)
    out+=f'xref\n0 {len(offsets)}\n0000000000 65535 f \n'.encode()
    for off in offsets[1:]: out+=f'{off:010d} 00000 n \n'.encode()
    out+=f'trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n'.encode()
    return out
catalog=b'<< /Type /Catalog /Pages 2 0 R >>'
pages=b'<< /Type /Pages /Count 1 /Kids [3 0 R] >>'
base=b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R '
text=pack([catalog,pages,base+b'/Resources << /Font << /F1 5 0 R >> >> >>',
           stream(b'BT /F1 18 Tf 36 720 Td (QR permanent test) Tj ET'),
           b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'])
where=Path(sys.argv[1]); where.mkdir(parents=True, exist_ok=True)
(where/'text.pdf').write_bytes(text)
for name, w, h, rgb in [('image',1400,1200,True),('scan',1500,2000,False)]:
    if rgb:
        data=bytes(channel for y in range(h) for x in range(w) for channel in
          ((x//6 + y//9)%256,(x//9 + 50)%256,(y//6 + 35)%256))
    else:
        data=bytes(
          25 if 125 < x < w-125 and 100 < y < h-100
           and y%64 < 19 and x%22 < 17 and (x//22+y//64)%6 else 246-(x+3*y)%10
          for y in range(h) for x in range(w))
    cs='DeviceRGB' if rgb else 'DeviceGray'
    extras=f'/Type /XObject /Subtype /Image /Width {w} /Height {h} /ColorSpace /{cs} /BitsPerComponent 8'.encode()
    page=base+b'/Resources << /XObject << /I 5 0 R >> >> >>'
    (where/(name+'.pdf')).write_bytes(pack([catalog,pages,page,stream(b'q 572 0 0 744 20 24 cm /I Do Q'),stream(data,extras)]))
