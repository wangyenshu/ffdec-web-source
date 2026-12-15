/*
 * wasmfix.c -- link-time fixes for the emscripten-forge OpenJDK 21 runtime, used by ffdec-web.
 * Linked with  -Wl,--wrap=XGetImage -Wl,--wrap=XCreateImage -Wl,--wrap=hb_jdk_font_create
 *              -Wl,--wrap=hb_font_set_funcs
 *
 * 1. x11.wasm: XGetImage (and XCreateImage) return an XImage whose destroy hook does not release the pixel
 *    buffer. Java2D reads pixels back with XGetImage for every anti-aliased or composited
 *    draw on an X11 surface and frees them with XDestroyImage, so the Flash preview leaked
 *    ~40 MB/s until the 2 GB wasm memory ran out and malloc aborted.
 *
 * 2. OpenJDK libfontmanager (hb-jdk-font.cc) passes `static void _do_nothing(void)` to
 *    hb_font_set_funcs cast to hb_destroy_func_t, i.e. void (*)(void *). Native ABIs tolerate
 *    the mismatch; WebAssembly traps ("function signature mismatch") when hb_font_destroy
 *    calls it, which killed the VM whenever Java laid out text through HarfBuzz.
 *    The JDK call is recognised by its user data (the JDKFontInfo passed to
 *    hb_jdk_font_create) and gets a correctly typed no-op; HarfBuzz's own calls are untouched.
 *
 * GPL-2.0 with the Classpath exception, like OpenJDK.
 */
#include <stddef.h>
#include <stdlib.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>

/* ---------------------------------------------------------------- 1. XGetImage */

XImage *__real_XGetImage(Display *, Drawable, int, int, unsigned int, unsigned int, unsigned long, int);

static int wasmfix_destroy_image(XImage *image) {
  if (image == NULL) return 0;
  if (image->data != NULL && image->data != (char *)(image + 1)) free(image->data);
  image->data = NULL;
  free(image);
  return 1;
}

XImage *__wrap_XGetImage(Display *d, Drawable dr, int x, int y, unsigned int w, unsigned int h,
                         unsigned long plane_mask, int format) {
  XImage *image = __real_XGetImage(d, dr, x, y, w, h, plane_mask, format);
  if (image != NULL) image->f.destroy_image = wasmfix_destroy_image;
  return image;
}

/* The same hook serves images from XCreateImage: Java2D blits a Java-memory surface to a
 * window with XCreateImage + malloc'd data -> XPutImage -> XDestroyImage, and per Xlib
 * semantics XDestroyImage frees the data too (callers that keep their buffer set data to NULL
 * first). Without this, every repaint leaked its pixels. */
XImage *__real_XCreateImage(Display *, Visual *, unsigned int, int, int, char *, unsigned int,
                            unsigned int, int, int);

XImage *__wrap_XCreateImage(Display *d, Visual *v, unsigned int depth, int format, int offset, char *data,
                            unsigned int w, unsigned int h, int bitmap_pad, int bytes_per_line) {
  XImage *image = __real_XCreateImage(d, v, depth, format, offset, data, w, h, bitmap_pad, bytes_per_line);
  if (image != NULL) image->f.destroy_image = wasmfix_destroy_image;
  return image;
}

/* ---------------------------------------------------------------- 2. HarfBuzz destroy callback */

typedef struct hb_face_t hb_face_t;
typedef struct hb_font_t hb_font_t;
typedef struct hb_font_funcs_t hb_font_funcs_t;
typedef void (*hb_destroy_func_t)(void *user_data);

hb_font_t *__real_hb_jdk_font_create(hb_face_t *face, void *jdk_font_info, hb_destroy_func_t destroy);
void __real_hb_font_set_funcs(hb_font_t *font, hb_font_funcs_t *klass, void *font_data, hb_destroy_func_t destroy);

static _Thread_local void *wasmfix_jdk_font_info;

static void wasmfix_no_destroy(void *user_data) { (void)user_data; }

hb_font_t *__wrap_hb_jdk_font_create(hb_face_t *face, void *jdk_font_info, hb_destroy_func_t destroy) {
  void *saved = wasmfix_jdk_font_info;
  wasmfix_jdk_font_info = jdk_font_info;
  hb_font_t *font = __real_hb_jdk_font_create(face, jdk_font_info, destroy);
  wasmfix_jdk_font_info = saved;
  return font;
}

void __wrap_hb_font_set_funcs(hb_font_t *font, hb_font_funcs_t *klass, void *font_data, hb_destroy_func_t destroy) {
  if (font_data != NULL && font_data == wasmfix_jdk_font_info) destroy = wasmfix_no_destroy;
  __real_hb_font_set_funcs(font, klass, font_data, destroy);
}
