#include "OriginalPDF.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#if defined(__APPLE__)
#include <PDFium/fpdfview.h>
#include <PDFium/fpdf_edit.h>
#include <PDFium/fpdf_text.h>
#include <PDFium/fpdf_save.h>
#include <PDFium/fpdf_signature.h>
#include <PDFium/fpdf_catalog.h>
#include <PDFium/fpdf_attachment.h>
#include <PDFium/fpdf_transformpage.h>
#else
#include <fpdfview.h>
#include <fpdf_edit.h>
#include <fpdf_text.h>
#include <fpdf_save.h>
#include <fpdf_signature.h>
#include <fpdf_catalog.h>
#include <fpdf_attachment.h>
#include <fpdf_transformpage.h>
#endif
#include <pthread.h>
#define MAX_FILE (50u * 1024u * 1024u)
#define MAX_TEXT 16384u
#define MAX_OBJECTS 4096
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_once_t init_once = PTHREAD_ONCE_INIT;
static void init(void) { FPDF_InitLibrary(); }
typedef struct {
    FPDF_FILEWRITE api;
    unsigned char *data;
    size_t count, capacity;
} Writer;
static int write_block(FPDF_FILEWRITE *base, const void *bytes, unsigned long len) {
    Writer *w = (Writer *)base;
    if (len > MAX_FILE - w->count) return 0;
    size_t need = w->count + len;
    if (need > w->capacity) {
        size_t cap = w->capacity ? w->capacity : 4096;
        while (cap < need) { cap *= 2; if (cap > MAX_FILE) cap = MAX_FILE; }
        void *next = realloc(w->data, cap);
        if (!next) return 0;
        w->data = next; w->capacity = cap;
    }
    if (len) memcpy(w->data + w->count, bytes, len);
    w->count = need; return 1;
}
static QRPDFStatus open_page(const void *bytes, size_t length, int index, FPDF_DOCUMENT *doc, FPDF_PAGE *page) {
    if (!bytes || length < 8 || length > MAX_FILE || index < 0) return QRPDF_INVALID;
    *doc = FPDF_LoadMemDocument64(bytes, length, NULL);
    if (!*doc) return FPDF_GetLastError() == FPDF_ERR_PASSWORD ? QRPDF_PROTECTED : QRPDF_INVALID;
    if (FPDF_GetSecurityHandlerRevision(*doc) != -1 || FPDF_GetSignatureCount(*doc) != 0) return QRPDF_PROTECTED;
    if (index >= FPDF_GetPageCount(*doc)) return QRPDF_INVALID;
    *page = FPDF_LoadPage(*doc, index);
    if (!*page) return QRPDF_INVALID;
    int objects = FPDFPage_CountObjects(*page);
    return objects < 0 || objects > MAX_OBJECTS ? QRPDF_UNSUPPORTED : QRPDF_OK;
}
static int bounds(FPDF_PAGEOBJECT obj, QRPDFBounds *b) {
    return FPDFPageObj_GetBounds(obj,&b->left,&b->bottom,&b->right,&b->top)
        && isfinite(b->left) && isfinite(b->bottom) && isfinite(b->right) && isfinite(b->top)
        && b->right > b->left && b->top > b->bottom;
}
static int text_matrix(FPDF_PAGEOBJECT o, FS_MATRIX *m) {
    return FPDFPageObj_GetType(o) == FPDF_PAGEOBJ_TEXT
        && FPDFTextObj_GetTextRenderMode(o) == FPDF_TEXTRENDERMODE_FILL
        && FPDFPageObj_GetMatrix(o, m)
        && isfinite(m->a) && isfinite(m->b) && isfinite(m->c) && isfinite(m->d)
        && isfinite(m->e) && isfinite(m->f)
        && fabsf(m->b) < .001f && fabsf(m->c) < .001f && m->a > 0 && m->d > 0;
}
// The buffer is UTF-16LE, the native byte order on all supported iOS and test targets.
static uint16_t *read_text(FPDF_PAGEOBJECT o, FPDF_TEXTPAGE t, size_t *units) {
    unsigned long bytes = FPDFTextObj_GetText(o, t, NULL, 0);
    if (bytes < 4 || bytes > MAX_TEXT || bytes % 2) return NULL;
    uint16_t *buf = calloc(1, bytes);
    if (!buf) return NULL;
    if (FPDFTextObj_GetText(o,t,buf,bytes) != bytes || buf[bytes/2-1] != 0) { free(buf); return NULL; }
    *units = bytes/2 - 1;
    return buf;
}
// The page text API can append a synthetic word separator to an object
// when another text object follows on the same line. Verify the authored
// characters by object identity, not by accepting arbitrary extra whitespace.
static int matches_authored_text(FPDF_TEXTPAGE page, FPDF_PAGEOBJECT object,
                                 const uint16_t *expected, size_t count) {
    int total = FPDFText_CountChars(page);
    if (total < 1 || total > 200000) return 0;
    size_t i = 0;
    for (int j = 0; j < total; ++j) {
        if (FPDFText_GetTextObject(page, j) != object) continue;
        int generated = FPDFText_IsGenerated(page, j);
        if (generated == 1) continue;
        if (generated != 0 || i >= count) return 0;
        unsigned cp = FPDFText_GetUnicode(page, j);
        if (cp <= 0xffffu) {
            if (expected[i++] != cp) return 0;
        } else {
            if (cp > 0x10ffffu || i + 1 >= count) return 0;
            cp -= 0x10000u;
            if (expected[i++] != 0xd800u + (cp >> 10) ||
                expected[i++] != 0xdc00u + (cp & 0x3ffu)) return 0;
        }
    }
    return i == count;
}
static float overlap(QRPDFBounds a, QRPDFBounds b) {
    float x = fminf(a.right,b.right)-fmaxf(a.left,b.left);
    float y = fminf(a.top,b.top)-fmaxf(a.bottom,b.bottom);
    return x > .5f && y > .5f ? x*y : 0;
}
static int clashes(FPDF_PAGE p, FPDF_PAGEOBJECT target, int start, int span, QRPDFBounds old, QRPDFBounds changed) {
    float l,b,r,t;
    if (!FPDFPage_GetCropBox(p,&l,&b,&r,&t) && !FPDFPage_GetMediaBox(p,&l,&b,&r,&t)) return 1;
    if (changed.left < l-.5f || changed.right > r+.5f || changed.bottom < b-.5f || changed.top > t+.5f) return 1;
    int n = FPDFPage_CountObjects(p);
    for (int i=0;i<n;i++) {
        FPDF_PAGEOBJECT o=FPDFPage_GetObject(p,i); QRPDFBounds next;
        if (!o || o==target || (i>=start && i-start<span)) continue;
        int type=FPDFPageObj_GetType(o);
        if ((type==FPDF_PAGEOBJ_TEXT || type==FPDF_PAGEOBJ_FORM) && bounds(o,&next)
            && overlap(changed,next)>overlap(old,next)+1.f) return 1;
    }
    return 0;
}
QRPDFStatus qrpdf_inspect(const void *buf, size_t size, int i, QRPDFVisit visit, void *ctx) {
    if (!visit) return QRPDF_INVALID;
    pthread_once(&init_once,init); pthread_mutex_lock(&lock);
    FPDF_DOCUMENT d=NULL; FPDF_PAGE p=NULL; FPDF_TEXTPAGE t=NULL;
    QRPDFStatus status=open_page(buf,size,i,&d,&p);
    if (status==QRPDF_OK && !(t=FPDFText_LoadPage(p))) status=QRPDF_INVALID;
    if (status==QRPDF_OK) {
        int n=FPDFPage_CountObjects(p);
        for (int j=0;j<n;j++) {
            FPDF_PAGEOBJECT o=FPDFPage_GetObject(p,j);
            QRPDFBlock block={.index=j}; FS_MATRIX m; size_t units=0;
            if (!o || !text_matrix(o,&m) || !bounds(o,&block.bounds)
                || !FPDFTextObj_GetFontSize(o,&block.point_size)) continue;
            uint16_t *s=read_text(o,t,&units);
            if (s) { visit(ctx,block,s,units); free(s); }
        }
    }
    if (t) FPDFText_ClosePage(t);
    if (p) FPDF_ClosePage(p);
    if (d) FPDF_CloseDocument(d);
    pthread_mutex_unlock(&lock); return status;
}
static int guide_space(uint16_t c) { return c == ' ' || c == 0xa0 || c == 0x202f; }
static int writing_guide_prefix(const uint16_t *text, size_t count) {
    size_t i = 0;
    while (i < count && guide_space(text[i])) ++i;
    if (i < count && (text[i] == ':' || text[i] == 0xff1a)) ++i;
    while (i < count && guide_space(text[i])) ++i;
    size_t prefix = i;
    unsigned marks = 0;
    for (; i < count; ++i) {
        switch (text[i]) {
        case ' ': case 0xa0: case 0x202f: continue;
        case '.': case '_': case 0xb7: ++marks; break;
        case 0x2026: marks += 3; break;
        default: return -1;
        }
    }
    return marks >= 3 ? (int)prefix : -1;
}
QRPDFStatus qrpdf_edit_group(const void *bytes, size_t length, int index, const QRPDFEdit *edit, int span, unsigned char **output, size_t *out_length) {
    if (!output || !out_length) return QRPDF_INVALID;
    *output=NULL; *out_length=0;
    if (!edit || edit->index < 0 || span < 1 || span > 32 ||
        (edit->replace_guide && (span != 1 || !edit->replace || edit->remove ||
                                edit->alignment || edit->dx || edit->dy || edit->set_color)) ||
        (span > 1 && !edit->remove && !edit->replace) ||
        !isfinite(edit->dx) || !isfinite(edit->dy) ||
        !isfinite(edit->point_size) || edit->point_size < 0 || edit->point_size > 144 ||
        edit->alignment<0 || edit->alignment>2 ||
        edit->red>255 || edit->green>255 || edit->blue>255) return QRPDF_INVALID;
    size_t authored_len=0;
    if (!edit->remove && edit->replace) {
        if (!edit->text) return QRPDF_INVALID;
        while (authored_len<MAX_TEXT/2 && edit->text[authored_len]) {
            if (edit->text[authored_len]<32) return QRPDF_UNSUPPORTED;
            authored_len++;
        }
        if (!authored_len || authored_len==MAX_TEXT/2) return QRPDF_UNSUPPORTED;
    }
    pthread_once(&init_once,init); pthread_mutex_lock(&lock);
    FPDF_DOCUMENT d=NULL, check=NULL; FPDF_PAGE p=NULL, check_page=NULL;
    FPDF_TEXTPAGE t=NULL, check_text=NULL;
    Writer w={.api={.version=1,.WriteBlock=write_block}}; uint16_t *before=NULL,*after=NULL;
    size_t original_len=0, actual_len=0;
    QRPDFStatus result=open_page(bytes,length,index,&d,&p);
    if (result!=QRPDF_OK) goto done;
    result=QRPDF_UNSUPPORTED;
    int count=FPDFPage_CountObjects(p), expected_pages=FPDF_GetPageCount(d);
    if (edit->index>=count || span>count-edit->index) goto done;
    FPDF_PAGEOBJECT o=FPDFPage_GetObject(p,edit->index);
    QRPDFBounds old={0},changed={0}; FS_MATRIX m={0};
    if (!o || !text_matrix(o,&m) || !bounds(o,&old)) goto done;
    t=FPDFText_LoadPage(p);
    if (!t || !(before=read_text(o,t,&original_len))) goto done;
    if (edit->replace_guide) {
        int prefix = writing_guide_prefix(before, original_len);
        if (prefix < 0 || authored_len <= (size_t)prefix ||
            memcmp(before, edit->text, (size_t)prefix * sizeof(*before)) != 0) goto done;
    }
    FPDF_FONT font = FPDFTextObj_GetFont(o);
    int embedded = font && FPDFFont_GetIsEmbedded(font) == 1;
    FPDF_PAGEOBJECT fragments[32] = { o };
    if (span > 1) {
        QRPDFBounds prev = old;
        float size1;
        unsigned r1,g1,b1,a1;
        if (!font || !FPDFTextObj_GetFontSize(o,&size1) ||
            !FPDFPageObj_GetFillColor(o,&r1,&g1,&b1,&a1)) goto done;
        for (int j=1; j<span; ++j) {
            FPDF_PAGEOBJECT part=FPDFPage_GetObject(p,edit->index+j);
            FS_MATRIX k; QRPDFBounds next; float size2;
            unsigned r2,g2,b2,a2;
            if (!part || !text_matrix(part,&k) || !bounds(part,&next) ||
                FPDFTextObj_GetFont(part)!=font || !FPDFTextObj_GetFontSize(part,&size2) ||
                !FPDFPageObj_GetFillColor(part,&r2,&g2,&b2,&a2) ||
                fabsf(size1-size2)>.01f ||
                fabsf(m.a-k.a)>.001f || fabsf(m.d-k.d)>.001f || fabsf(m.f-k.f)>.35f ||
                r1!=r2 || g1!=g2 || b1!=b2 || a1!=a2 ||
                next.left<prev.left || fabsf(next.left-prev.right)>fmaxf(.7f,size1*.13f)) goto done;
            fragments[j]=part;
            old.left=fminf(old.left,next.left); old.bottom=fminf(old.bottom,next.bottom);
            old.right=fmaxf(old.right,next.right); old.top=fmaxf(old.top,next.top);
            prev=next;
        }
    }
    FPDFText_ClosePage(t); t=NULL;
    if (edit->remove) {
        for (int j=span-1; j>=0; --j) {
            if (!FPDFPage_RemoveObject(p,fragments[j])) goto done;
            FPDFPageObj_Destroy(fragments[j]);
        }
    } else if (edit->replace_guide) {
        float size = 0;
        unsigned r, g, b, a;
        char family[128] = {0};
        if (!FPDFTextObj_GetFontSize(o, &size) ||
            !FPDFPageObj_GetFillColor(o, &r, &g, &b, &a)) goto done;
        if (font) FPDFFont_GetBaseFontName(font, family, sizeof(family));
        family[sizeof(family)-1] = 0;
        const char *standard = strstr(family, "Times") ? "Times-Roman" :
                               strstr(family, "Courier") ? "Courier" : "Helvetica";
        FPDF_PAGEOBJECT replacement = FPDFPageObj_NewTextObj(d, standard, edit->point_size > 0 ? edit->point_size : size);
        if (!replacement) goto done;
        if (!FPDFText_SetText(replacement, edit->text) ||
            !FPDFPageObj_SetFillColor(replacement, r, g, b, a) ||
            !FPDFPageObj_SetMatrix(replacement, &m) || !bounds(replacement, &changed)) {
            FPDFPageObj_Destroy(replacement); goto done;
        }
        if (changed.right > old.right + .5f || clashes(p, o, edit->index, 1, old, changed)) {
            FPDFPageObj_Destroy(replacement); result = QRPDF_COLLISION; goto done;
        }
        if (!FPDFPage_RemoveObject(p, o)) { FPDFPageObj_Destroy(replacement); goto done; }
        FPDFPageObj_Destroy(o);
        if (!FPDFPage_InsertObjectAtIndex(p, replacement, (size_t)edit->index)) {
            FPDFPageObj_Destroy(replacement); goto done;
        }
    } else {
        if (edit->replace && !FPDFText_SetText(o,edit->text)) {
            if (embedded) result=QRPDF_FONT_LIMIT;
            goto done;
        }
        if (edit->point_size>0 && !FPDFTextObj_SetFontSize(o,edit->point_size)) goto done;
        if (edit->set_color) {
            unsigned r,g,b,a;
            if (!FPDFPageObj_GetFillColor(o,&r,&g,&b,&a) ||
                !FPDFPageObj_SetFillColor(o,edit->red,edit->green,edit->blue,a)) goto done;
        }
        if (!bounds(o,&changed)) goto done;
        if (edit->alignment==1) m.e += (old.left+old.right-changed.left-changed.right)/2;
        if (edit->alignment==2) m.e += old.right-changed.right;
        m.e += edit->dx; m.f += edit->dy;
        if (!FPDFPageObj_SetMatrix(o,&m) || !bounds(o,&changed)) goto done;
        if (clashes(p,o,edit->index,span,old,changed)) { result=QRPDF_COLLISION; goto done; }
        for (int j=span-1; j>0; --j) {
            if (!FPDFPage_RemoveObject(p,fragments[j])) goto done;
            FPDFPageObj_Destroy(fragments[j]);
        }
    }
    result=QRPDF_SAVE_FAILED;
    if (!FPDFPage_GenerateContent(p) || !FPDF_SaveAsCopy(d,&w.api,FPDF_NO_INCREMENTAL) || !w.count) goto done;
    if (open_page(w.data,w.count,index,&check,&check_page)!=QRPDF_OK ||
        FPDF_GetPageCount(check)!=expected_pages ||
        FPDFPage_CountObjects(check_page)!=count-span+(edit->remove?0:1)) goto done;
    if (!edit->remove) {
        FPDF_PAGEOBJECT actual=FPDFPage_GetObject(check_page,edit->index);
        check_text=FPDFText_LoadPage(check_page);
        if (!check_text || !actual || FPDFPageObj_GetType(actual) != FPDF_PAGEOBJ_TEXT) goto done;
        after=read_text(actual,check_text,&actual_len);
        const uint16_t *expected=edit->replace?edit->text:before;
        size_t target_len=edit->replace?authored_len:original_len;
        int exact = after && actual_len == target_len && memcmp(after, expected, target_len * sizeof(*after)) == 0;
        if (!exact && !(edit->replace_guide && matches_authored_text(check_text, actual, expected, target_len))) {
            if (edit->replace && (embedded || edit->replace_guide)) result=QRPDF_FONT_LIMIT;
            goto done;
        }
        QRPDFBounds check_bounds;
        if (!bounds(actual,&check_bounds) ||
            fabsf(check_bounds.left-changed.left)>.25f || fabsf(check_bounds.bottom-changed.bottom)>.25f ||
            fabsf(check_bounds.right-changed.right)>.25f || fabsf(check_bounds.top-changed.top)>.25f) goto done;
    }
    *output=w.data; *out_length=w.count; w.data=NULL; result=QRPDF_OK;
done:
    free(before); free(after); free(w.data);
    if (check_text) FPDFText_ClosePage(check_text);
    if (check_page) FPDF_ClosePage(check_page);
    if (check) FPDF_CloseDocument(check);
    if (t) FPDFText_ClosePage(t);
    if (p) FPDF_ClosePage(p);
    if (d) FPDF_CloseDocument(d);
    pthread_mutex_unlock(&lock); return result;
}
QRPDFStatus qrpdf_edit(const void *b, size_t n, int page, const QRPDFEdit *edit, unsigned char **out, size_t *len) {
    return qrpdf_edit_group(b,n,page,edit,1,out,len);
}
void qrpdf_free(void *p) { free(p); }


typedef struct { const unsigned char *data; size_t length; } QRJPEGInput;
static int jpeg_read(void *opaque, unsigned long position, unsigned char *buffer, unsigned long length) {
    QRJPEGInput *jpeg = opaque;
    if (position > jpeg->length || length > jpeg->length - position) return 0;
    memcpy(buffer, jpeg->data + position, length);
    return 1;
}

// The untransformed bitmap deliberately doesn't include a soft mask. Check
// the rendered bitmap separately and never turn a transparent object opaque.
static int rendered_image_is_opaque(FPDF_DOCUMENT d, FPDF_PAGE p, FPDF_PAGEOBJECT image) {
    FPDF_BITMAP bitmap = FPDFImageObj_GetRenderedBitmap(d, p, image);
    if (!bitmap) return 0;
    int format = FPDFBitmap_GetFormat(bitmap), w = FPDFBitmap_GetWidth(bitmap);
    int h = FPDFBitmap_GetHeight(bitmap), stride = FPDFBitmap_GetStride(bitmap);
    const unsigned char *pixels = FPDFBitmap_GetBuffer(bitmap);
    int okay = pixels && w > 0 && w <= 4096 && h > 0 && h <= 4096;
    if (okay && (format == FPDFBitmap_BGRA || format == FPDFBitmap_BGRA_Premul)) {
        okay = stride >= w * 4;
        for (int y = 0; okay && y < h; ++y)
            for (int x = 0; x < w; ++x)
                if (pixels[(size_t)y * (size_t)stride + (size_t)x * 4 + 3] != 255) { okay = 0; break; }
    } else {
        okay = okay && (format == FPDFBitmap_BGR || format == FPDFBitmap_BGRx || format == FPDFBitmap_Gray);
    }
    FPDFBitmap_Destroy(bitmap);
    return okay;
}

static int must_preserve_original(FPDF_DOCUMENT doc) {
    return FPDF_GetSecurityHandlerRevision(doc) != -1 || FPDF_GetSignatureCount(doc) != 0 ||
        FPDFCatalog_IsTagged(doc) || FPDFDoc_GetAttachmentCount(doc) != 0;
}

int qrpdf_preserve_original(const void *data, size_t length) {
    if (!data || length < 8 || length > MAX_FILE) return 1;
    pthread_once(&init_once, init);
    pthread_mutex_lock(&lock);
    FPDF_DOCUMENT doc = FPDF_LoadMemDocument64(data, length, NULL);
    int preserve = !doc || must_preserve_original(doc);
    if (doc) FPDF_CloseDocument(doc);
    pthread_mutex_unlock(&lock);
    return preserve;
}

QRPDFStatus qrpdf_compress_images(const void *data, size_t length, unsigned max_edge, double quality,
                                 QRPDFEncodeJPEG encode, unsigned char **output, size_t *out_length) {
    if (!output || !out_length) return QRPDF_INVALID;
    *output = NULL; *out_length = 0;
    if (!data || length < 8 || length > MAX_FILE || !encode || max_edge < 360 ||
        max_edge > 2400 || !(quality > 0 && quality <= 1)) return QRPDF_INVALID;
    pthread_once(&init_once, init);
    pthread_mutex_lock(&lock);
    FPDF_DOCUMENT doc = FPDF_LoadMemDocument64(data, length, NULL);
    FPDF_PAGE page = NULL;
    Writer writer = {.api = {.version = 1, .WriteBlock = write_block}};
    QRPDFStatus result = QRPDF_UNSUPPORTED;
    if (!doc) { result = QRPDF_INVALID; goto done; }
    if (must_preserve_original(doc)) {
        result = QRPDF_PROTECTED;
        goto done;
    }
    int pages = FPDF_GetPageCount(doc), changed = 0, attempts = 0;
    if (pages < 1 || pages > 100) goto done;
    for (int i = 0; i < pages && attempts < 36; ++i) {
        page = FPDF_LoadPage(doc, i);
        if (!page) goto done;
        int n = FPDFPage_CountObjects(page), dirty = 0;
        if (n < 0 || n > MAX_OBJECTS) goto done;
        for (int j = 0; j < n && attempts < 36; ++j) {
            FPDF_PAGEOBJECT image = FPDFPage_GetObject(page, j);
            if (!image || FPDFPageObj_GetType(image) != FPDF_PAGEOBJ_IMAGE ||
                FPDFPageObj_HasTransparency(image)) continue;
            FS_MATRIX matrix;
            if (!FPDFPageObj_GetMatrix(image, &matrix) || !isfinite(matrix.a) || !isfinite(matrix.d) ||
                fabsf(matrix.b) > .001f || fabsf(matrix.c) > .001f ||
                matrix.a <= 0 || matrix.d <= 0 || matrix.a > 3000 || matrix.d > 3000) continue;
            FPDF_IMAGEOBJ_METADATA meta;
            if (!FPDFImageObj_GetImageMetadata(image, page, &meta) || meta.bits_per_pixel < 8 ||
                (meta.colorspace != FPDF_COLORSPACE_DEVICEGRAY && meta.colorspace != FPDF_COLORSPACE_DEVICERGB) ||
                meta.width < 128 || meta.height < 128 || meta.width > 4096 || meta.height > 4096 ||
                (size_t)meta.width * meta.height > 12000000u) continue;
            unsigned long before = FPDFImageObj_GetImageDataRaw(image, NULL, 0);
            if (before < 20u * 1024u) continue;
            ++attempts;
            if (!rendered_image_is_opaque(doc, page, image)) continue;
            FPDF_BITMAP raw = FPDFImageObj_GetBitmap(image);
            if (!raw) continue;
            unsigned char *out = NULL;
            size_t out_size = 0;
            int format = FPDFBitmap_GetFormat(raw);
            int ok = (format == FPDFBitmap_Gray || format == FPDFBitmap_BGR || format == FPDFBitmap_BGRx) &&
                encode(format, FPDFBitmap_GetBuffer(raw), FPDFBitmap_GetWidth(raw),
                       FPDFBitmap_GetHeight(raw), FPDFBitmap_GetStride(raw), max_edge, quality, &out, &out_size);
            FPDFBitmap_Destroy(raw);
            if (ok && out && out_size && out_size < before) {
                QRJPEGInput jpeg = {out, out_size};
                FPDF_FILEACCESS access = {.m_FileLen = (unsigned long)out_size, .m_GetBlock = jpeg_read, .m_Param = &jpeg};
                if (!FPDFImageObj_LoadJpegFileInline(&page, 1, image, &access)) { free(out); goto done; }
                ++dirty; ++changed;
            }
            free(out);
        }
        if (dirty && !FPDFPage_GenerateContent(page)) { result = QRPDF_SAVE_FAILED; goto done; }
        FPDF_ClosePage(page);
        page = NULL;
    }
    if (changed) {
        if (!FPDF_SaveAsCopy(doc, &writer.api, FPDF_NO_INCREMENTAL)) { result = QRPDF_SAVE_FAILED; goto done; }
        if (writer.count < length) {
            *output = writer.data; *out_length = writer.count;
            writer.data = NULL;
            result = QRPDF_OK;
        }
    }
done:
    if (page) FPDF_ClosePage(page);
    if (doc) FPDF_CloseDocument(doc);
    free(writer.data);
    pthread_mutex_unlock(&lock);
    return result;
}
