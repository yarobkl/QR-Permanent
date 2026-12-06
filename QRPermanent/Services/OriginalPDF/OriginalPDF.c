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
#include <PDFium/fpdf_transformpage.h>
#else
#include <fpdfview.h>
#include <fpdf_edit.h>
#include <fpdf_text.h>
#include <fpdf_save.h>
#include <fpdf_signature.h>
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
QRPDFStatus qrpdf_edit_group(const void *bytes, size_t length, int index, const QRPDFEdit *edit, int span, unsigned char **output, size_t *out_length) {
    if (!output || !out_length) return QRPDF_INVALID;
    *output=NULL; *out_length=0;
    if (!edit || edit->index < 0 || span < 1 || span > 32 ||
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
        if (!after || actual_len!=target_len || memcmp(after,expected,target_len*sizeof(*after))!=0) {
            if (edit->replace && embedded) result=QRPDF_FONT_LIMIT;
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
