#pragma once
#import "host.h"
#import <WebKit/WebKit.h>

extern id<WKURLSchemeHandler> Assets(NSString *path);

@interface BNKTab : NSObject <WKScriptMessageHandler>
@property(strong) WKWebView *web;
@property(strong) NSWindow *window;
@property(strong) NSString *key;
@property(copy) NSString *frameHook, *mainDocument;
@property(strong) NSMutableDictionary<NSString *, WKFrameInfo *> *documents;
@property(strong) NSMutableDictionary<NSString *, NSObject *> *editedDocuments;
@property(copy) NSDictionary<NSString *, NSDictionary *> *frameRoutes;
@property BOOL framesDropped;
@property(strong) NSURL *origin;
@property BOOL local;
@property(strong) NSMutableArray *console, *messages, *network;
@property(strong) WKNavigation *pending, *provisional;
@property NSUInteger navigationRevision;
@property BOOL persistent, offscreen, handoff, popups;
@property BOOL muted, changingPlayback;
@property BOOL pageLocked;
@property(strong) NSView *agentMarker;
@property(copy) NSString *markerTicket;
@property(copy) NSString *playback;
@property(strong) NSMutableArray *events;
@property(copy) Reply navigation, uploadReply;
@property(strong) NSURL *upload;
@property(copy) NSString *uploadRoot, *downloadDirectory;
@property(strong) NSMutableDictionary *downloads;
@property(strong) NSMutableArray *uploads;
@property(copy) NSString *dialogId, *dialogKind, *dialogMessage, *dialogDefaultText;
@property(copy) NSString *dialogOrigin, *fileOrigin;
@property(copy) void (^dialogCompletion)(BOOL accepted, NSString *text);
@property(strong) NSAlert *dialogAlert;
@property(copy) NSString *fileSurfaceId;
@property(copy) void (^openPanelCompletion)(NSArray<NSURL *> *urls);
@property(strong) NSOpenPanel *openPanel;
@property(strong) WKOpenPanelParameters *fileOptions;
@property(copy) NSString *authSurfaceId;
@property(strong) NSURLAuthenticationChallenge *authChallenge;
@property(copy) void (^authCompletion)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential);
@property(strong) NSAlert *authAlert;
@property(copy) NSString *permissionStore, *permissionScope;
@property(copy) NSString *permissionSurfaceID, *permissionOrigin, *permissionKind;
@property(copy) void (^permissionCompletion)(BOOL allowed);
@property(strong) NSAlert *permissionAlert;
@property(copy) NSDictionary *permissionNotice;
@property NSTimeInterval permissionNoticeUntil;
- (Object)status;
- (void)dispose;
- (void)event:(NSString *)type data:(Object)data;
@end
static inline void ClearAgentMarker(BNKTab *tab) {
    tab.markerTicket = nil;
    [tab.agentMarker removeFromSuperview];
    tab.agentMarker = nil;
}
@interface BNKTab (Network) <WKNavigationDelegate>
- (void)cookies:(id)values done:(Reply)done;
- (void)navigate:(NSString *)name url:(NSURL *)url fromOrigin:(BOOL)fromOrigin timeout:(double)timeout done:(Reply)done;
@end
@interface BNKTab (Files) <WKUIDelegate,WKDownloadDelegate>
- (void)cancelTransfers;
- (void)acceptDownload:(WKDownload *)download;
- (NSArray *)activeDownloads;
- (BOOL)cancelDownload:(NSString *)key;
- (Object)prepareUpload:(NSString *)name;
- (Object)pendingDialog;
- (BOOL)resolveDialog:(NSString *)dialogId accept:(BOOL)accept text:(NSString *)text;
- (NSArray *)pendingSurfaces;
- (BOOL)cancelSurface:(NSString *)surfaceId;
- (NSArray *)pageRequests;
- (BOOL)reviewRequest:(NSString *)request host:(NSWindow *)host;
- (void)resetPageRequests;
- (void)finishPermission:(BOOL)allowed remember:(BOOL)remember;
- (void)resetPermissionRequest;
- (NSDictionary *)recentPermission;
@end
BOOL Local(NSURL *url);
BOOL Permitted(NSURL *url, NSURL *origin, BOOL local);
void Append(NSMutableArray *list, id value);
Reply Deadline(double seconds, Reply done);
void BNKCancelTransfers(BNKTab *tab);
void Present(BNKTab *tab, BOOL offscreen);
Object Handoff(BNKTab *tab, BOOL show);
void PageScript(BNKTab *tab, NSString *body, Object args, BOOL isolated, Reply done);
void Perceive(BNKTab *tab, NSString *name, Object args, NSString *script, Reply done);
void Input(BNKTab *tab, Object args, NSString *script, Reply done);
void Popup(BNKTab *tab, NSURL *url);
