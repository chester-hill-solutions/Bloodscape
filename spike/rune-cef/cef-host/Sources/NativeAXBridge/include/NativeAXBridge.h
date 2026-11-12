#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN
// Prototype-only composition of an existing virtual accessibility tree and an
// ordered set of weak native child subtrees. Install after Rune's AccessKit adapter.
BOOL CrabAXInstall(NSView *root, NSView *nativeHost);
BOOL CrabAXRemove(NSView *nativeHost);
// Audit fields include live_host_count, registered_host_count,
// this_host_occurrences, and per-host page-button ancestry/hit-test checks.
NSDictionary<NSString *, id> *CrabAXAudit(NSView *nativeHost);

// Prototype-only veto hook for a native window close before the framework's
// delegate handles it. Callback NO vetoes; YES forwards to the original IMP.
typedef BOOL (*CrabWindowCloseHandler)(NSWindow *window);
BOOL CrabWindowInstallCloseHandler(NSWindow *window, CrabWindowCloseHandler handler);
void CrabWindowRemoveCloseHandler(NSWindow *window);
NS_ASSUME_NONNULL_END
