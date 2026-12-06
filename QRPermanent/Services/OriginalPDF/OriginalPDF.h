#ifndef QR_ORIGINAL_PDF_H
#define QR_ORIGINAL_PDF_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef enum {
    QRPDF_OK = 0, QRPDF_INVALID, QRPDF_PROTECTED, QRPDF_UNSUPPORTED, QRPDF_COLLISION, QRPDF_SAVE_FAILED, QRPDF_FONT_LIMIT
} QRPDFStatus;
typedef struct { float left, bottom, right, top; } QRPDFBounds;
typedef struct {
    int index;
    QRPDFBounds bounds;
    float point_size;
} QRPDFBlock;
typedef void (*QRPDFVisit)(void *, QRPDFBlock, const uint16_t *, size_t);
typedef struct {
    int index, remove, replace, set_color, alignment;
    float dx, dy, point_size;
    unsigned red, green, blue;
    const uint16_t *text;
    int replace_guide;
} QRPDFEdit;
QRPDFStatus qrpdf_inspect(const void *, size_t, int, QRPDFVisit, void *);
QRPDFStatus qrpdf_edit(const void *, size_t, int, const QRPDFEdit *, unsigned char **, size_t *);
QRPDFStatus qrpdf_edit_group(const void *, size_t, int, const QRPDFEdit *, int, unsigned char **, size_t *);
// PDFium bitmap format, bytes, width, height, stride, max edge, quality and result.
typedef int (*QRPDFEncodeJPEG)(int, const void *, int, int, int, unsigned, double, unsigned char **, size_t *);
int qrpdf_preserve_original(const void *, size_t);
QRPDFStatus qrpdf_compress_images(const void *, size_t, unsigned, double, QRPDFEncodeJPEG, unsigned char **, size_t *);
void qrpdf_free(void *);
#ifdef __cplusplus
}
#endif
#endif
