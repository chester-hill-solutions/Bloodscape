// Bindgen input for the exact cached CEF 150.0.9 C API headers.
// Do not replace these includes with a different CEF release without updating
// the loader's version/hash gate and regeneration receipt.
#include "include/cef_api_hash.h"
#if CEF_API_VERSION != 14800
#error "crab-cef bindings must use stable CEF API version 14800"
#endif
enum { CRAB_CEF_BINDINGS_API_VERSION = CEF_API_VERSION };
#include "include/capi/cef_app_capi.h"
#include "include/capi/cef_browser_capi.h"
#include "include/capi/cef_client_capi.h"
#include "include/capi/cef_display_handler_capi.h"
#include "include/capi/cef_life_span_handler_capi.h"
#include "include/capi/cef_load_handler_capi.h"
#include "include/capi/cef_frame_capi.h"
#include "include/capi/cef_request_context_capi.h"
#include "include/internal/cef_string_types.h"
