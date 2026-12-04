"""Native C engine smoke/regression tests using synthetic, non-personal fixture PDFs.

Usage: python verify.py /path/to/libqrpdf.so [/path/to/DejaVuSans.ttf]
Linux test dependencies: pypdfium2, reportlab, pillow, pymupdf; fonttools for the optional reduced font case.
No real documents are consumed or uploaded.
"""
import ctypes as C
from io import BytesIO
import sys
import hashlib
from PIL import Image, ImageDraw
from reportlab.pdfgen import canvas
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.lib.utils import ImageReader
import fitz
import pypdfium2  # makes the packaged parser distribution available to the loader

lib = C.CDLL(sys.argv[1])
class Bounds(C.Structure):
    _fields_ = [(k,C.c_float) for k in ('left','bottom','right','top')]
class Block(C.Structure):
    _fields_ = [('index',C.c_int),('bounds',Bounds),('point_size',C.c_float)]
class Edit(C.Structure):
    _fields_ = [(k,C.c_int) for k in ('index','remove','replace','set_color','alignment')] + [(k,C.c_float) for k in ('dx','dy','point_size')] + [(k,C.c_uint) for k in ('red','green','blue')] + [('text',C.POINTER(C.c_uint16))]
Visitor = C.CFUNCTYPE(None, C.c_void_p, Block, C.POINTER(C.c_uint16), C.c_size_t)
lib.qrpdf_inspect.argtypes = [C.c_void_p,C.c_size_t,C.c_int,Visitor,C.c_void_p]
lib.qrpdf_inspect.restype = C.c_int
lib.qrpdf_edit.argtypes = [C.c_void_p,C.c_size_t,C.c_int,C.POINTER(Edit),C.POINTER(C.c_void_p),C.POINTER(C.c_size_t)]
lib.qrpdf_edit.restype = C.c_int
lib.qrpdf_free.argtypes=[C.c_void_p]
lib.qrpdf_free.restype=None

def fixture(kind, n=1, field=False, scan=False, font='Helvetica'):
    f=BytesIO(); c=canvas.Canvas(f,pagesize=(600,800),pageCompression=1)
    for i in range(n):
        if scan:
            im=Image.new('RGB',(480,300),'white')
            ImageDraw.Draw(im).text((40,90),'PHOTO OF A DOCUMENT ONLY',fill='black')
            c.drawImage(ImageReader(im),45,400,480,300)
        else:
            c.setFont(font,12)
            c.drawString(40,700,f'{kind} OLD-2026 {i+1}')
            c.drawString(40,645,'KEEP THIS TEXT UNCHANGED')
            c.linkURL('https://example.org/',(40,635,230,660))
            if field and i==0: c.acroForm.textfield(name='untouched',value='Widget value', x=40,y=500,width=250,height=28)
        c.showPage()
    c.save(); return f.getvalue()

def inspect(data,page):
    out=[]
    @Visitor
    def visit(_,block,s,n):
        out.append((C.string_at(s,n*2).decode('utf-16-le'),block))
    assert lib.qrpdf_inspect(data,len(data),page,visit,None)==0
    return out

def do_edit(data,page,block,value=None,remove=False,dx=0,dy=0,size=0,color=None,alignment=0):
    t=(value or '').encode('utf-16-le')+b'\x00\x00'
    txt=(C.c_uint16*(len(t)//2)).from_buffer_copy(t)
    out=C.c_void_p(); n=C.c_size_t()
    edit=Edit(block.index,remove,value is not None,0 if color is None else 1,alignment,dx,dy,size,*(color or (0,0,0)),txt)
    code=lib.qrpdf_edit(data,len(data),page,C.byref(edit),C.byref(out),C.byref(n))
    if code: assert not out.value and not n.value; return code,None
    try: return 0,C.string_at(out,n.value)
    finally: lib.qrpdf_free(out)

def check(kind,n=1,field=False):
    source=fixture(kind,n,field); h=hashlib.sha256(source).hexdigest(); p=n-1
    original,block=inspect(source,p)[0]
    value=original.replace('OLD-2026','NEW-2027')
    code,modified=do_edit(source,p,block,value,dx=20,dy=12,size=14,color=(25,60,95))
    assert code==0,(kind,code)
    assert hashlib.sha256(source).hexdigest()==h
    rows=inspect(modified,p); assert value==rows[0][0]
    assert abs(rows[0][1].bounds.left - block.bounds.left-20)<2
    assert abs(rows[0][1].point_size-14)<.01
    with fitz.open(stream=modified,filetype='pdf') as d:
        assert len(d)==n
        page=d[p]; text=page.get_text()
        assert 'OLD-2026' not in text and 'NEW-2027' in text and 'KEEP THIS TEXT' in text
        assert page.get_links()[0]['uri']=='https://example.org/'
        spans=[s for b in page.get_text('dict')['blocks'] for l in b.get('lines',[]) for s in l['spans']]
        assert next(s for s in spans if 'NEW-2027' in s['text'])['color']==0x193C5F
        if field: assert list(d[0].widgets())[0].field_value=='Widget value'
        if n>1: assert 'OLD-2026' in d[0].get_text()
    code,second=do_edit(modified,p,rows[0][1],value.replace('2027','2028'),alignment=2)
    assert code==0 and inspect(second,p)[0][0].endswith(f'2028 {n}')
    code,deleted=do_edit(modified,p,rows[0][1],remove=True)
    assert code==0
    with fitz.open(stream=deleted,filetype='pdf') as d:
        assert 'NEW-2027' not in d[p].get_text() and 'KEEP THIS TEXT' in d[p].get_text()
    assert do_edit(source,p,block,dy=-55)[0]==4,kind
    assert do_edit(source,p,block,dx=10000)[0]==4,kind
    print(f'PASS {kind}: remplacement, déplacement, taille, couleur, réédition, suppression, lien, collision, original')

def check_limited_font(font_path):
    """Use an explicitly reduced font, not one with a complete cmap."""
    from fontTools import subset
    from tempfile import TemporaryDirectory
    from pathlib import Path
    with TemporaryDirectory() as work:
        options = subset.Options()
        options.drop_tables += ['FFTM']
        font = subset.load_font(font_path, options)
        reducer = subset.Subsetter(options=options)
        reducer.populate(text='DATE KEEP 0123456789')
        reducer.subset(font)
        reduced = str(Path(work) / 'limited.ttf')
        subset.save_font(font, reduced, options)
        with fitz.open() as pdf:
            page = pdf.new_page(width=400, height=600)
            page.insert_font(fontname='F1', fontfile=reduced)
            page.insert_text((55,95),'DATE 2026',fontname='F1',fontsize=20)
            page.insert_text((55,350),'KEEP 0123456789',fontname='F1',fontsize=20)
            original = pdf.tobytes(garbage=4, deflate=True)
    original_hash = hashlib.sha256(original).hexdigest()
    value, target = inspect(original, 0)[0]
    assert value == 'DATE 2026'
    code, updated = do_edit(original, 0, target, 'DATE 2039')
    assert code == 0
    assert [text for text, _ in inspect(updated, 0)] == ['DATE 2039', 'KEEP 0123456789']
    with fitz.open(stream=updated,filetype='pdf') as reopened:
        fonts=reopened[0].get_fonts()
        assert fonts and any('DejaVu' in row[3] for row in fonts)
    assert do_edit(original, 0, target, 'DATÉ 2026') == (6, None)
    assert hashlib.sha256(original).hexdigest() == original_hash
    print('PASS POLICE RÉDUITE : caractères disponibles conservés ; glyphes absents signalés sans sortie.')


def check_protected():
    original = fixture('CONTRAT')
    _, block = inspect(original, 0)[0]
    with fitz.open(stream=original, filetype='pdf') as doc:
        protected = doc.tobytes(encryption=fitz.PDF_ENCRYPT_AES_256,
                               owner_pw='owner-for-test', user_pw='reader-for-test')
    assert do_edit(protected, 0, block, 'AUTRE TEXTE') == (2, None)
    print('PASS PDF PROTÉGÉ : la modification est refusée sans copie de sortie.')


if __name__=='__main__':
    for name,pages,field in [('CV',1,False),('CONTRAT',1,False),('FACTURE',1,False),('FORMULAIRE',1,True),('RAPPORT',25,False)]:
        check(name,pages,field)
    scanned=fixture('SCAN',scan=True)
    assert inspect(scanned,0)==[]
    assert fitz.open(stream=scanned,filetype='pdf')[0].get_images()
    print('PASS SCAN : aucune zone native éditable, OCR iOS non couvert par ce test.')
    check_protected()
    if len(sys.argv) > 2:
        check_limited_font(sys.argv[2])
