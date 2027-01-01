#ifndef CRAB_WPE_RENDER_H
#define CRAB_WPE_RENDER_H

#include <gio/gio.h>
#include <glib.h>
#include <wpe/webkit.h>
#include <wpe/wpe-platform.h>

#include <math.h>
#include <stdint.h>
#include <string.h>

/* Supplied by the including C shim. The returned GAsyncResult is owned. */
static GAsyncResult *crab_await(
    void (*start)(gpointer, GCancellable *, GAsyncReadyCallback, gpointer),
    gpointer source,
    char **error);

enum {
    CRAB_WPE_MAX_VIEW_EDGE = 8192,
    CRAB_WPE_MAX_VIEW_PIXELS = 16777216,
    CRAB_WPE_MAX_PNG_BYTES = 67108864,
    CRAB_WPE_IO_CHUNK = 16384
};

static void crab_wpe_set_error(char **error, const char *message)
{
    if (error)
        *error = g_strdup(message);
}

static gboolean crab_wpe_view_in_bounds(WPEView *view, double x, double y)
{
    int width = wpe_view_get_width(view);
    int height = wpe_view_get_height(view);
    return width > 0 && height > 0 &&
        width <= CRAB_WPE_MAX_VIEW_EDGE && height <= CRAB_WPE_MAX_VIEW_EDGE &&
        (guint64) width * (guint64) height <= CRAB_WPE_MAX_VIEW_PIXELS &&
        x >= 0.0 && y >= 0.0 && x < width && y < height;
}

static gboolean crab_event_pair(WPEView *view, WPEEvent *first, WPEEvent *last, char **error)
{
    if (!first || !last) {
        if (first) wpe_event_unref(first);
        if (last) wpe_event_unref(last);
        crab_wpe_set_error(error, "Could not create native WPE input");
        return FALSE;
    }
    wpe_view_event(view, first);
    wpe_view_event(view, last);
    wpe_event_unref(first);
    wpe_event_unref(last);
    return TRUE;
}

static gboolean crab_keyval(const char *key, guint32 *keyval)
{
    if (!key)
        return FALSE;

    if (!strcmp(key, "Enter")) *keyval = WPE_KEY_Return;
    else if (!strcmp(key, "ArrowLeft")) *keyval = WPE_KEY_Left;
    else if (!strcmp(key, "ArrowRight")) *keyval = WPE_KEY_Right;
    else if (!strcmp(key, "Backspace")) *keyval = WPE_KEY_BackSpace;
    else if (!strcmp(key, "Home")) *keyval = WPE_KEY_Home;
    else if (!strcmp(key, "End")) *keyval = WPE_KEY_End;
    else if (!strcmp(key, "Space")) *keyval = WPE_KEY_space;
    else if (key[0] && !key[1] && (g_ascii_islower(key[0]) || g_ascii_isdigit(key[0]) || strchr(".,-", key[0])))
        *keyval = (guint32) (guchar) key[0];
    else
        return FALSE;
    return TRUE;
}

static gboolean crab_key(WPEView *view, const char *key, char **error)
{
    guint32 keyval = 0;
    if (!view || !crab_keyval(key, &keyval)) {
        crab_wpe_set_error(error, "Unsupported WPE key");
        return FALSE;
    }
    WPEKeymap *map = wpe_display_get_keymap(wpe_view_get_display(view));
    g_autofree WPEKeymapEntry *entries = NULL;
    guint count = 0;
    if (!wpe_view_get_has_focus(view) || !map ||
        !wpe_keymap_get_entries_for_keyval(map, keyval, &entries, &count) || !count) {
        crab_wpe_set_error(error, "WPE focus or key mapping is unavailable");
        return FALSE;
    }
    guint32 time = (guint32)(g_get_monotonic_time() / 1000);
    return crab_event_pair(view,
        wpe_event_keyboard_new(WPE_EVENT_KEYBOARD_KEY_DOWN, view, WPE_INPUT_SOURCE_KEYBOARD,
                               time, 0, entries[0].keycode, keyval),
        wpe_event_keyboard_new(WPE_EVENT_KEYBOARD_KEY_UP, view, WPE_INPUT_SOURCE_KEYBOARD,
                               time + 1, 0, entries[0].keycode, keyval), error);
}

static gboolean crab_wheel(WPEView *view, double x, double y, double dx, double dy, char **error)
{
    if (!crab_wpe_view_in_bounds(view, x, y) || !isfinite(dx) || !isfinite(dy)) {
        crab_wpe_set_error(error, "Invalid wheel input");
        return FALSE;
    }
    // WebEventFactoryWPE scales precise mouse ticks by 2.5. WebCore uses
    // the opposite sign for DOM deltas. End the gesture without a second tick.
    // This is one instantaneous tick. A 1 ms gap before Ended would give
    // WebCore's ScrollAnimationKinetic a velocity of 120,000 px/s for dy=120.
    // Zero is reserved for WPE to generate its own event time.
    guint32 time = MAX(1u, (guint32)(g_get_monotonic_time() / 1000));
    return crab_event_pair(view,
        wpe_event_scroll_new(view, WPE_INPUT_SOURCE_MOUSE, time, 0, -dx/2.5, -dy/2.5, TRUE, FALSE, x, y),
        wpe_event_scroll_new(view, WPE_INPUT_SOURCE_MOUSE, time, 0, 0, 0, TRUE, TRUE, x, y), error);
}

static gboolean crab_click(WebKitWebView *web, double x, double y, char **error)
{
    if (!WEBKIT_IS_WEB_VIEW(web) || !isfinite(x) || !isfinite(y)) {
        crab_wpe_set_error(error, "invalid WebKit view or click coordinates");
        return FALSE;
    }

    WPEView *view = webkit_web_view_get_wpe_view(web);
    if (!view || !crab_wpe_view_in_bounds(view, x, y)) {
        crab_wpe_set_error(error, "click is outside the bounded WPE viewport");
        return FALSE;
    }

    guint32 time = (guint32) (g_get_monotonic_time() / 1000);
    WPEEvent *move = wpe_event_pointer_move_new(
        WPE_EVENT_POINTER_MOVE, view, WPE_INPUT_SOURCE_MOUSE, time,
        (WPEModifiers) 0, x, y, 0.0, 0.0);
    WPEEvent *down = wpe_event_pointer_button_new(
        WPE_EVENT_POINTER_DOWN, view, WPE_INPUT_SOURCE_MOUSE, time,
        WPE_MODIFIER_POINTER_BUTTON1, WPE_BUTTON_PRIMARY, x, y, 1);
    WPEEvent *up = wpe_event_pointer_button_new(
        WPE_EVENT_POINTER_UP, view, WPE_INPUT_SOURCE_MOUSE, time + 1,
        (WPEModifiers) 0, WPE_BUTTON_PRIMARY, x, y, 0);
    if (!move || !down || !up) {
        if (move)
            wpe_event_unref(move);
        if (down)
            wpe_event_unref(down);
        if (up)
            wpe_event_unref(up);
        crab_wpe_set_error(error, "could not create WPE pointer click events");
        return FALSE;
    }

    wpe_view_event(view, move);
    wpe_view_event(view, down);
    wpe_view_event(view, up);
    wpe_event_unref(move);
    wpe_event_unref(down);
    wpe_event_unref(up);
    return TRUE;
}

static void crab_wpe_snapshot_start(
    gpointer web,
    GCancellable *cancel,
    GAsyncReadyCallback callback,
    gpointer user_data)
{
    webkit_web_view_get_snapshot(
        web, WEBKIT_SNAPSHOT_REGION_VISIBLE, WEBKIT_SNAPSHOT_OPTIONS_NONE,
        cancel, callback, user_data);
}

static void crab_wpe_encode_start(gpointer image, GCancellable *cancel,
                                  GAsyncReadyCallback callback, gpointer data)
{
    g_loadable_icon_load_async(G_LOADABLE_ICON(image), -1, cancel, callback, data);
}

static GBytes *crab_png(WebKitWebView *web, char **error)
{
    if (!WEBKIT_IS_WEB_VIEW(web)) {
        crab_wpe_set_error(error, "invalid WebKit view");
        return NULL;
    }

    WPEView *view = webkit_web_view_get_wpe_view(web);
    if (!view) {
        crab_wpe_set_error(error, "WebKit view has no WPE platform view");
        return NULL;
    }
    int view_width = wpe_view_get_width(view);
    int view_height = wpe_view_get_height(view);
    double scale = wpe_view_get_scale(view);
    double pixel_width = view_width * scale;
    double pixel_height = view_height * scale;
    if (view_width <= 0 || view_height <= 0 ||
        view_width > CRAB_WPE_MAX_VIEW_EDGE || view_height > CRAB_WPE_MAX_VIEW_EDGE ||
        !isfinite(scale) || scale <= 0.0 || !isfinite(pixel_width) ||
        !isfinite(pixel_height) || pixel_width > CRAB_WPE_MAX_VIEW_EDGE ||
        pixel_height > CRAB_WPE_MAX_VIEW_EDGE ||
        ceil(pixel_width) * ceil(pixel_height) > CRAB_WPE_MAX_VIEW_PIXELS ||
        (guint64) view_width * (guint64) view_height > CRAB_WPE_MAX_VIEW_PIXELS) {
        crab_wpe_set_error(error, "WPE viewport exceeds snapshot limits");
        return NULL;
    }

    GAsyncResult *result = crab_await(crab_wpe_snapshot_start, web, error);
    if (!result)
        return NULL;

    GError *gerror = NULL;
    WebKitImage *image = webkit_web_view_get_snapshot_finish(web, result, &gerror);
    g_object_unref(result);
    if (!image) {
        crab_wpe_set_error(error, gerror ? gerror->message : "WPE snapshot failed");
        g_clear_error(&gerror);
        return NULL;
    }
    g_clear_error(&gerror);

    int width = webkit_image_get_width(image);
    int height = webkit_image_get_height(image);
    guint stride = webkit_image_get_stride(image);
    if (width <= 0 || height <= 0 || width > CRAB_WPE_MAX_VIEW_EDGE ||
        height > CRAB_WPE_MAX_VIEW_EDGE ||
        (guint64) width * (guint64) height > CRAB_WPE_MAX_VIEW_PIXELS ||
        stride < (guint64) width * 4) {
        g_object_unref(image);
        crab_wpe_set_error(error, "WPE snapshot dimensions or stride are invalid or over limit");
        return NULL;
    }

    /* WebKitImage implements GLoadableIcon; WPE encodes this image as PNG. */
    g_autoptr(GAsyncResult) encoded = crab_await(crab_wpe_encode_start, image, error);
    if (!encoded) {
        g_object_unref(image);
        return NULL;
    }
    GError *encode_error = NULL;
    GInputStream *stream = g_loadable_icon_load_finish(
        G_LOADABLE_ICON(image), encoded, NULL, &encode_error);
    g_object_unref(image);
    if (!stream) {
        crab_wpe_set_error(error, encode_error ? encode_error->message : "PNG encoding failed");
        g_clear_error(&encode_error);
        return NULL;
    }
    g_clear_error(&encode_error);

    GByteArray *png = g_byte_array_sized_new(CRAB_WPE_IO_CHUNK);
    guint8 buffer[CRAB_WPE_IO_CHUNK];
    gboolean ok = TRUE;
    for (;;) {
        GError *read_error = NULL;
        gssize count = g_input_stream_read(stream, buffer, sizeof buffer, NULL, &read_error);
        if (count < 0) {
            crab_wpe_set_error(error, read_error ? read_error->message : "PNG stream read failed");
            g_clear_error(&read_error);
            ok = FALSE;
            break;
        }
        if (count == 0)
            break;
        if ((gsize) count > CRAB_WPE_MAX_PNG_BYTES - png->len) {
            crab_wpe_set_error(error, "encoded PNG exceeds size limit");
            ok = FALSE;
            break;
        }
        g_byte_array_append(png, buffer, (guint) count);
    }
    g_object_unref(stream);
    if (!ok) {
        g_byte_array_unref(png);
        return NULL;
    }
    return g_byte_array_free_to_bytes(png);
}

#endif /* CRAB_WPE_RENDER_H */
