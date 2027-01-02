// Linux WPE 2.0 embedding. All calls and callbacks run on the service main thread.
#include <wpe/webkit.h>
#include <wpe/wpe-platform.h>
#include <wpe/headless/wpe-headless.h>
#include <xkbcommon/xkbcommon.h>
#include "wpe_render.h"

static const char script_world[] = "CrabScape";

typedef struct {
    WPEDisplay *display;
    WebKitNetworkSession *session;
    gboolean headed;
} Runtime;

typedef struct {
    WebKitWebView *web;
    guint64 generation, committed, rendered;
    guint trace_id;
    gboolean headed, pending, failed, terminated;
} View;

// Only the local synthetic guest opts in. No addresses, URLs or page data.
static guint next_trace_id, live_views;
static void milestone(View *view, const char *event, gint64 deadline)
{
    if (view->trace_id)
        g_printerr("NAV_US %" G_GINT64_FORMAT " %u %" G_GUINT64_FORMAT " %s %u %" G_GINT64_FORMAT "\n",
                   g_get_monotonic_time(), view->trace_id, view->generation, event, live_views, deadline);
}

void crab_pump(void)
{
    // Don't let a continuously ready GLib source monopolize the MCP loop.
    for (unsigned i = 0; i < 64 && g_main_context_iteration(NULL, FALSE); i++) {}
}

// A download can outlive its view. Keep only the synthetic view number on
// the transfer, never the view pointer, URI, suggested name or destination.
static void download_failed(WebKitDownload *download, GError *error, gpointer data G_GNUC_UNUSED)
{
    g_object_set_data(G_OBJECT(download), "crab-failure", GINT_TO_POINTER(
        g_error_matches(error, WEBKIT_DOWNLOAD_ERROR, WEBKIT_DOWNLOAD_ERROR_CANCELLED_BY_USER) ? 1 : 2));
}

static void download_finished(WebKitDownload *download, gpointer trace)
{
    int failure = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(download), "crab-failure"));
    g_printerr("TRANSFER %u cancelled=%d destination=%d bytes=%" G_GUINT64_FORMAT "\n",
               GPOINTER_TO_UINT(trace), failure == 1, webkit_download_get_destination(download) != NULL,
               webkit_download_get_received_data_length(download));
}

static void cancel_download(WebKitNetworkSession *session G_GNUC_UNUSED, WebKitDownload *download, gpointer data G_GNUC_UNUSED)
{
    WebKitWebView *web = webkit_download_get_web_view(download);
    gpointer trace = web ? g_object_get_data(G_OBJECT(web), "crab-trace") : NULL;
    if (trace) {
        g_signal_connect(download, "failed", G_CALLBACK(download_failed), NULL);
        g_signal_connect(download, "finished", G_CALLBACK(download_finished), trace);
    }
    // Orphan and late transfers take the same unconditional refusal path.
    webkit_download_set_allow_overwrite(download, FALSE);
    webkit_download_cancel(download);
}

// Optional Linux ELF symbol from libWPEWebKit itself. Its public signature
// needs only WPEDisplay; headless builds do not need wayland-client headers.
extern WPEDisplay *wpe_display_wayland_new(void) __attribute__((weak));

// Match WPEKeymapXKB.cpp in WPE 2.54.6. Its constructor passes a failed
// compilation straight to xkb_state_new(). Wayland seats can do this during
// display connection; headless normally does it lazily on the first key.
static gboolean keymap_available(void)
{
    struct xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_DEFAULT_INCLUDES);
    if (!context)
        return FALSE;
    const struct xkb_rule_names names = { "evdev", "pc105", "us", "", "" };
    struct xkb_keymap *map = NULL;
    if (xkb_context_include_path_append_default(context))
        map = xkb_keymap_new_from_names(context, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
    xkb_context_unref(context);
    if (!map)
        return FALSE;
    struct xkb_state *state = xkb_state_new(map);
    xkb_keymap_unref(map);
    if (!state)
        return FALSE;
    xkb_state_unref(state);
    return TRUE;
}

Runtime *crab_runtime_new(gboolean headed, char **error)
{
    g_autoptr(GError) failure = NULL;
    const char *name = g_getenv("WAYLAND_DISPLAY");
    if (headed && (!wpe_display_wayland_new || !name || !*name || g_getenv("WAYLAND_SOCKET"))) {
        *error = g_strdup("WPE Wayland support and an explicit WAYLAND_DISPLAY are required");
        return NULL;
    }
    if (!keymap_available()) {
        *error = g_strdup("WPE XKB keymap unavailable (evdev/pc105/us); install xkb-data and preserve its symlink targets");
        return NULL;
    }
    g_autoptr(WPEDisplay) display = headed ? wpe_display_wayland_new() : wpe_display_headless_new();
    if (!display || !wpe_display_connect(display, &failure)) {
        *error = g_strdup(failure ? failure->message : "WPE display unavailable");
        return NULL;
    }
    // Populate the display's cached fallback now, before exposing the endpoint.
    if (!headed && !wpe_display_get_keymap(display)) {
        *error = g_strdup("WPE headless display has no keyboard map");
        return NULL;
    }
    Runtime *runtime = g_new0(Runtime, 1);
    runtime->headed = headed;
    runtime->display = g_steal_pointer(&display);
    runtime->session = webkit_network_session_new_ephemeral();
    g_signal_connect(runtime->session, "download-started", G_CALLBACK(cancel_download), NULL);
    return runtime;
}

void crab_runtime_free(Runtime *runtime)
{
    g_object_unref(runtime->session);
    g_object_unref(runtime->display);
    g_free(runtime);
}

static void load_changed(WebKitWebView *web G_GNUC_UNUSED, WebKitLoadEvent stage, View *view)
{
    if (stage == WEBKIT_LOAD_STARTED) {
        view->generation++;
        view->pending = TRUE;
        view->failed = FALSE;
    } else if (stage == WEBKIT_LOAD_COMMITTED) {
        view->committed = view->generation;
        milestone(view, "commit", 0);
    } else if (stage == WEBKIT_LOAD_FINISHED) {
        view->pending = FALSE;
        milestone(view, "loaded", 0);
    }
}

static void rendered(WPEView *surface, WPEBuffer *buffer, View *view)
{
    // WPEViewWayland also acknowledges a maximized surface's wrong-size
    // buffer without attaching it (WebKit 2.54.6, wpeViewWaylandRenderBuffer).
    if (view->headed && (wpe_view_get_toplevel_state(surface) & WPE_TOPLEVEL_STATE_MAXIMIZED)) {
        double scale = wpe_view_get_scale(surface);
        if (wpe_buffer_get_width(buffer) != wpe_view_get_width(surface) * scale ||
            wpe_buffer_get_height(buffer) != wpe_view_get_height(surface) * scale)
            return;
    }
    // A callback during a provisional load cannot acknowledge its new document.
    if (view->rendered != view->committed) {
        view->rendered = view->committed;
        milestone(view, "frame", 0);
    }
}

static gboolean load_failed(WebKitWebView *web G_GNUC_UNUSED, WebKitLoadEvent stage G_GNUC_UNUSED,
                            const char *uri G_GNUC_UNUSED, GError *error G_GNUC_UNUSED, View *view)
{
    view->failed = TRUE;
    return TRUE; // Never load a generated error page in place of the requested document.
}

static void terminated(WebKitWebView *web G_GNUC_UNUSED, WebKitWebProcessTerminationReason reason G_GNUC_UNUSED, View *view)
{
    view->terminated = TRUE;
}

static gboolean deny_file(WebKitWebView *web G_GNUC_UNUSED, WebKitFileChooserRequest *request, gpointer data G_GNUC_UNUSED)
{
    webkit_file_chooser_request_cancel(request);
    return TRUE;
}

static gboolean deny_permission(WebKitWebView *web G_GNUC_UNUSED, WebKitPermissionRequest *request, gpointer data G_GNUC_UNUSED)
{
    webkit_permission_request_deny(request);
    return TRUE;
}

static gboolean dismiss_dialog(WebKitWebView *web G_GNUC_UNUSED, WebKitScriptDialog *dialog G_GNUC_UNUSED, gpointer data G_GNUC_UNUSED)
{
    // The last reference is dropped on return, dismissing the dialog.
    return TRUE;
}

static void surface_closed(WPEView *surface G_GNUC_UNUSED, View *view)
{
    view->terminated = TRUE;
}

View *crab_view_new(Runtime *runtime, const char *observer)
{
    // Evaluation alone only looks up a weakly held named world in WebKit 2.54.
    // Keep that world registered for this view. Each document still gets its
    // own global object, with no handler or function exposed to page scripts.
    g_autoptr(WebKitUserContentManager) manager = webkit_user_content_manager_new();
    WebKitUserScript *anchor = webkit_user_script_new_for_world(
        observer, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
        WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, script_world, NULL, NULL);
    if (!anchor)
        return NULL;
    webkit_user_content_manager_add_script(manager, anchor);
    webkit_user_script_unref(anchor);

    View *view = g_new0(View, 1);
    view->headed = runtime->headed;
    view->web = g_object_new(WEBKIT_TYPE_WEB_VIEW, "display", runtime->display,
                             "network-session", runtime->session, "user-content-manager", manager, NULL);
    WPEView *surface = webkit_web_view_get_wpe_view(view->web);
    WPEToplevel *window = surface ? wpe_view_get_toplevel(surface) : NULL;
    if (!surface || (runtime->headed && !window)) {
        g_object_unref(view->web);
        g_free(view);
        return NULL;
    }
    live_views++;
    if (!g_strcmp0(g_getenv("CRAB_WPE_SYNTHETIC_TIMING"), "1"))
        view->trace_id = ++next_trace_id;
    g_object_set_data(G_OBJECT(view->web), "crab-trace", GUINT_TO_POINTER(view->trace_id));
    if (runtime->headed)
        g_signal_connect(surface, "closed", G_CALLBACK(surface_closed), view);
    g_signal_connect_after(surface, "buffer-rendered", G_CALLBACK(rendered), view);
    if (window)
        wpe_toplevel_resize(window, 1280, 800);
    wpe_view_set_visible(surface, TRUE);
    wpe_view_map(surface);
    wpe_view_focus_in(surface);
    g_signal_connect(view->web, "load-changed", G_CALLBACK(load_changed), view);
    g_signal_connect(view->web, "load-failed", G_CALLBACK(load_failed), view);
    g_signal_connect(view->web, "web-process-terminated", G_CALLBACK(terminated), view);
    g_signal_connect(view->web, "run-file-chooser", G_CALLBACK(deny_file), view);
    g_signal_connect(view->web, "permission-request", G_CALLBACK(deny_permission), view);
    g_signal_connect(view->web, "script-dialog", G_CALLBACK(dismiss_dialog), view);
    return view;
}

void crab_view_free(View *view)
{
    milestone(view, "close", 0);
    g_object_set_data(G_OBJECT(view->web), "crab-trace", NULL);
    live_views--;
    g_signal_handlers_disconnect_by_data(webkit_web_view_get_wpe_view(view->web), view);
    g_signal_handlers_disconnect_by_data(view->web, view);
    webkit_web_view_stop_loading(view->web);
    g_object_unref(view->web);
    g_free(view);
}

const char *crab_uri(View *view) { return webkit_web_view_get_uri(view->web); }
const char *crab_title(View *view) { return webkit_web_view_get_title(view->web); }
gboolean crab_alive(View *view) { return !view->terminated; }
static gboolean loading(View *view) { return view->pending || webkit_web_view_is_loading(view->web); }

static gboolean ready(View *view)
{
    return !view->failed && !view->terminated && !loading(view);
}

// Tab inventory and wait_for_navigation must not report a completed
// navigation while native input is still waiting for its first buffer.
gboolean crab_loading(View *view)
{
    return loading(view) || view->rendered != view->generation;
}

static gboolean wake_at_deadline(gpointer unused G_GNUC_UNUSED)
{
    return G_SOURCE_REMOVE;
}

static GSource *deadline_source(gint64 deadline)
{
    GSource *wake = g_timeout_source_new(0);
    g_source_set_ready_time(wake, deadline);
    g_source_set_callback(wake, wake_at_deadline, NULL, NULL);
    g_source_attach(wake, NULL);
    return wake;
}

// Wake on actual GLib events, including a deadline if the surface goes idle.
// A frame callback has no document ID. Do not carry it across a navigation.
static gboolean await_frame(View *view, gint64 deadline)
{
    guint64 generation = view->generation;
    if (view->rendered != generation) {
        g_autoptr(GSource) wake = deadline_source(deadline);
        while (view->rendered != generation && ready(view) && view->generation == generation &&
               g_get_monotonic_time() < deadline)
            g_main_context_iteration(NULL, TRUE);
        g_source_destroy(wake);
    }
    return generation && view->rendered == generation && ready(view) && generation == view->generation &&
           g_get_monotonic_time() < deadline;
}

gboolean crab_load(View *view, const char *uri, int step, char **error)
{
    WebKitWebView *web = view->web;
    if (view->terminated || (!uri && ((step < 0 && !webkit_web_view_can_go_back(web))
                                 || (step > 0 && !webkit_web_view_can_go_forward(web))))) {
        *error = g_strdup("Web process or history entry unavailable");
        return FALSE;
    }
    gint64 deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
    // Buffer callbacks lack a document ID. Drain the previous committed
    // document's first frame before replacing it, even on same-URL loads.
    // Share one navigation deadline across both sides of the transition.
    if (view->generation && ready(view) && !await_frame(view, deadline)) {
        *error = g_strdup("Previous WPE document frame unavailable");
        return FALSE;
    }
    view->pending = TRUE;
    view->failed = FALSE;
    if (uri) webkit_web_view_load_uri(web, uri);
    else if (step < 0) webkit_web_view_go_back(web);
    else if (step > 0) webkit_web_view_go_forward(web);
    else webkit_web_view_reload(web);
    while (loading(view) && !view->terminated && g_get_monotonic_time() < deadline) {
        crab_pump();
        if (loading(view)) g_usleep(1000);
    }
    if (!ready(view)) {
        *error = g_strdup(view->terminated ? "Web process terminated" :
                         view->failed ? "Navigation failed" : "Navigation timed out");
        webkit_web_view_stop_loading(web);
        view->failed = TRUE;
        return FALSE;
    }
    // Opening a view can finish before its first buffer, whether it opens
    // about:blank or a document directly. This also applies without Wayland.
    if (view->generation == 1 && (!await_frame(view, deadline) ||
        (!g_strcmp0(uri, "about:blank") && g_strcmp0(uri, crab_uri(view))))) {
        *error = g_strdup("Initial WPE document frame unavailable");
        return FALSE;
    }
    return TRUE;
}

// On timeout ownership passes to the late callback; no callback retains a View or stack pointer.
typedef struct {
    GAsyncResult *result;
    gboolean abandoned;
} Pending;

static void completed(GObject *source G_GNUC_UNUSED, GAsyncResult *result, gpointer data)
{
    Pending *pending = data;
    if (pending->abandoned)
        g_free(pending);
    else
        pending->result = g_object_ref(result);
}

static GAsyncResult *finish_wait(Pending *pending, GCancellable *cancel, gint64 deadline, char **error)
{
    g_autoptr(GSource) wake = deadline_source(deadline);
    while (!pending->result && g_get_monotonic_time() < deadline)
        g_main_context_iteration(NULL, TRUE);
    g_source_destroy(wake);
    if (!pending->result) {
        pending->abandoned = TRUE;
        g_cancellable_cancel(cancel);
        *error = g_strdup("WPE operation timed out");
        return NULL;
    }
    GAsyncResult *result = pending->result;
    g_free(pending);
    return result;
}

static GAsyncResult *crab_await(
    void (*start)(gpointer, GCancellable *, GAsyncReadyCallback, gpointer),
    gpointer source, char **error)
{
    g_autoptr(GCancellable) cancel = g_cancellable_new();
    Pending *pending = g_new0(Pending, 1);
    start(source, cancel, completed, pending);
    return finish_wait(pending, cancel, g_get_monotonic_time() + 3 * G_TIME_SPAN_SECOND, error);
}

static char *eval_until(View *view, const char *script, gboolean prepare_input,
                        const char *payload, gint64 deadline, char **error)
{
    if (!ready(view)) {
        *error = g_strdup("No settled document");
        return NULL;
    }
    guint64 generation = view->generation;
    g_autofree char *uri = g_strdup(crab_uri(view));
    // WebCore animation frames can precede WPE's first presented buffer.
    // Spend the existing preparation budget on both waits. Never enqueue a
    // native input if the document changed or the compositor did not acknowledge it.
    if (prepare_input && (!await_frame(view, deadline) || g_strcmp0(uri, crab_uri(view)))) {
        *error = g_strdup("No presented WPE document for native input");
        return NULL;
    }
    gboolean async_body = prepare_input || payload;
    g_autoptr(GCancellable) cancel = g_cancellable_new();
    Pending *pending = g_new0(Pending, 1);
    g_autoptr(GVariant) arguments = payload
        ? g_variant_ref_sink(g_variant_new_parsed("{'payload': <%s>}", payload)) : NULL;
    if (g_get_monotonic_time() >= deadline) {
        g_free(pending);
        *error = g_strdup("WPE operation timed out");
        return NULL;
    }
    if (async_body)
        webkit_web_view_call_async_javascript_function(view->web, script, -1, arguments, script_world,
                                                       NULL, cancel, completed, pending);
    else
        webkit_web_view_evaluate_javascript(view->web, script, -1, script_world, NULL,
                                            cancel, completed, pending);
    g_autoptr(GAsyncResult) result = finish_wait(pending, cancel, deadline, error);
    if (!result) return NULL;
    g_autoptr(GError) failure = NULL;
    g_autoptr(JSCValue) value = async_body
        ? webkit_web_view_call_async_javascript_function_finish(view->web, result, &failure)
        : webkit_web_view_evaluate_javascript_finish(view->web, result, &failure);
    if (!value || !ready(view) || generation != view->generation || g_strcmp0(uri, crab_uri(view))) {
        *error = g_strdup(failure ? "Isolated evaluation failed" : "Document changed during read");
        return NULL;
    }
    char *json = jsc_value_to_json(value, 0);
    if (!json || strlen(json) > 1024 * 1024) {
        g_free(json);
        *error = g_strdup("Invalid or oversized page result");
        return NULL;
    }
    return json;
}

char *crab_eval(View *view, const char *script, gboolean prepare_input, const char *payload, char **error)
{
    return eval_until(view, script, prepare_input, payload,
                      g_get_monotonic_time() + 3 * G_TIME_SPAN_SECOND, error);
}

guint64 crab_settled_generation(View *view)
{
    return ready(view) && view->committed == view->generation ? view->generation : 0;
}

gboolean crab_navigation_ready(View *view, gint64 deadline)
{
    if (!crab_settled_generation(view) || g_get_monotonic_time() >= deadline)
        return FALSE;
    milestone(view, "read_start", deadline);
    g_autofree char *error = NULL;
    g_autofree char *json = eval_until(view, "document.readyState", FALSE, NULL, deadline, &error);
    milestone(view, "read_end", deadline);
    // eval_until rejects changed generation or URI, including a same-URL reload.
    return g_get_monotonic_time() < deadline && !g_strcmp0(json, "\"complete\"");
}

void crab_navigation_expired(View *view, gint64 deadline)
{
    milestone(view, crab_loading(view) ? "expired_loading" : "expired_idle", deadline);
}

static void await_input(gpointer web, GCancellable *cancel, GAsyncReadyCallback callback, gpointer data)
{
    webkit_web_view_call_async_javascript_function(web,
        "const reg = globalThis.__crabWpeDomV1;"
        "if (!reg || reg.doc !== document || !reg.input) return false;"
        "const input = reg.input; delete reg.input; return await input;",
        -1, NULL, script_world, NULL, cancel, callback, data);
}

typedef enum { CRAB_CLICK, CRAB_KEY, CRAB_WHEEL } Input;

char *crab_view_input(View *view, Input kind, double x, double y, const char *key,
                      double dx, double dy, char **error)
{
    if (!ready(view)) {
        *error = g_strdup("Document changed before input");
        return NULL;
    }
    guint64 generation = view->generation;
    g_autofree char *uri = g_strdup(crab_uri(view));
    WPEView *surface = webkit_web_view_get_wpe_view(view->web);
    if (((view->headed && kind == CRAB_CLICK) || kind == CRAB_WHEEL) &&
        (!wpe_view_get_mapped(surface) || !wpe_view_get_visible(surface) || !wpe_view_get_has_focus(surface))) {
        *error = g_strdup("WPE input surface is inactive");
        return NULL;
    }
    if (!((kind == CRAB_CLICK && crab_click(view->web, x, y, error)) ||
          (kind == CRAB_KEY && crab_key(surface, key, error)) ||
          (kind == CRAB_WHEEL && crab_wheel(surface, x, y, dx, dy, error))))
        return NULL;

    // Native input is queued. Once dispatched, an absent acknowledgement
    // leaves the outcome unknown. Never replay input or resolve another node.
    g_autofree char *timeout = NULL;
    g_autoptr(GAsyncResult) result = crab_await(await_input, view->web, &timeout);
    if (!result)
        return NULL;
    g_autoptr(JSCValue) seen = webkit_web_view_call_async_javascript_function_finish(view->web, result, NULL);
    if (!seen || !ready(view) || generation != view->generation || g_strcmp0(uri, crab_uri(view)))
        return NULL;
    return jsc_value_to_json(seen, 0);
}

void *crab_snapshot(View *view, size_t *length, char **error)
{
    guint64 generation = view->generation;
    g_autofree char *uri = g_strdup(crab_uri(view));
    if (!ready(view)) {
        *error = g_strdup("No settled document");
        return NULL;
    }
    GBytes *bytes = crab_png(view->web, error);
    if (!bytes) return NULL;
    if (!ready(view) || generation != view->generation || g_strcmp0(uri, crab_uri(view))) {
        g_bytes_unref(bytes);
        *error = g_strdup("Document changed during snapshot");
        return NULL;
    }
    return g_bytes_unref_to_data(bytes, length);
}
