#pragma once
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

typedef NSDictionary<NSString *, id> *Object;
typedef void (^Reply)(Object);
static inline Object Problem(NSString *code, NSString *reason) {
    return @{@"error": reason ?: @"Native operation failed", @"code":code};
}
static inline Object Failure(NSString *reason) {
    return Problem(@"operation_failed", reason);
}
static inline NSString *Text(const void *bytes, size_t size) {
    return [[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding];
}
void WebCall(NSString *name, Object args, NSString *script, Reply done);
void Invoke(NSString *domain, NSString *name, Object args, NSString *script, Reply done);
BOOL Streaming(void);
void BNKEnqueue(NSString *domain, NSString *name, Object args, NSString *script);
void Pump(void);
uint64_t Store(NSData *data);
NSData *Encoded(Object result);
NSView *BNKView(NSString *tab);
Object MediaCall(NSString *name, Object args);
Object SecretCall(NSString *name, Object args);
NSData *BNKSnapshotPNG(CGImageRef image);
Object Snapshot(CGImageRef image, NSString *path, NSString *caption);
Object PNG(CGImageRef image, NSString *path, NSString *caption);

BOOL BNKWithStoreLock(NSString *path, BOOL (^body)(void));
BOOL BNKReadStore(NSString *path, NSUInteger limit, NSData **out);
BOOL BNKPreserveStore(NSString *path, NSData *data);
BOOL BNKWritePrivateData(NSString *path, NSData *data);
// Atomically fill an existing provider-owned empty slot; reply payloads are
// limited to 262,144 UTF-8 bytes and cannot recreate a withdrawn slot.
BOOL BNKFillPrivateReply(NSString *path, NSData *data);
// Atomically move an existing empty provider-owned slot to its .cancelled name.
BOOL BNKDismissPrivateReply(NSString *path);

// Embedded views receive the actual top-level navigation, including its final
// destination after redirects. A handled action cancels the original request.
@class WKNavigation, WKNavigationAction;
typedef NS_ENUM(NSInteger, BNKNavigationResult) {
    BNKNavigationFinished, BNKNavigationCancelled, BNKNavigationFailed,
    BNKNavigationOffline, BNKNavigationTimedOut, BNKNavigationFailedTrust
};
@protocol BNKNavigationHost <NSObject>
- (BOOL)bnkHandleNavigation:(WKNavigationAction *)action permitted:(BOOL)permitted;
- (void)bnkStartedNavigation:(WKNavigation *)navigation;
- (void)bnkFinishedNavigation:(WKNavigation *)navigation atURL:(NSURL *)url result:(BNKNavigationResult)result;
- (void)bnkContentProcessEnded;
@end

// Browser-owned files never enter a page or agent's event queue. Resolve
// the folder when the response arrives, including for a background tab.
@protocol BNKDownloadHost <NSObject>
- (NSString *)bnkDownloadDirectory;
- (void)bnkDownloadEvent:(NSString *)type data:(NSDictionary *)data;
@end

// Host-only access. Never register these as agent or page tools.
Object BNKOpenEmbeddedTab(Object args, NSString *hook, Class viewClass);
NSString *BNKMainDocument(NSString *tab);
void BNKClearAgentMarker(NSString *tab);
NSDictionary *BNKEditedDocuments(NSString *tab);
uint64_t bnk_host_process_start(uint64_t pid);
extern NSString *const BNKSitePermissionChanged;
NSString *BNKPermissionLabel(NSString *kind);
NSArray *BNKSitePermissions(NSString *path, NSString *scope);
NSDictionary *BNKRecentPermission(NSString *tab);
NSArray *BNKPageRequests(NSString *tab);
void BNKCancelPageRequests(NSString *tab);
void BNKSetPageLocked(NSString *tab, BOOL locked);
BOOL BNKReviewPageRequest(NSString *tab, NSString *request, NSWindow *host);
BOOL BNKForgetSitePermissions(NSString *path, NSString *scope, NSArray *displayed);
void BNKEndPrivateSession(void);
