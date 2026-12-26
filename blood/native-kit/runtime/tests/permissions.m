// Drive the real delegate without asking macOS for location or recording.
// No test hooks are linked into the browser or exposed to a page or agent.
#import "../native/tab.h"
#include <sys/file.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <assert.h>

@implementation BNKTab
- (Object)status { return @{}; }
- (void)dispose { [self cancelTransfers]; }
- (void)event:(NSString *)type data:(Object)data { [self.events addObject:type]; }
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {}
@end
BOOL Permitted(NSURL *url, NSURL *origin, BOOL local) {
    return !local && !origin && [url.absoluteString isEqual:@"https://birds.example/upload"];
}

@interface TestOrigin : NSObject
@property(copy) NSString *host, *protocol;
@property NSInteger port;
@property(strong) TestOrigin *securityOrigin;
@property BOOL isMainFrame;
@property(strong) NSURLRequest *request;
@end
@implementation TestOrigin
@end

// Call the adapter implementation directly even with an SDK that predates
// WebKit's macOS 27 location callback. This never invokes a system API.
@interface BNKTab (TestLocation)
- (void)webView:(WKWebView *)web requestGeolocationPermissionForOrigin:(WKSecurityOrigin *)origin
    initiatedByFrame:(WKFrameInfo *)frame decisionHandler:(void (^)(WKPermissionDecision))handler;
@end

static NSInteger answers, outcome;
static void request(BNKTab *tab, TestOrigin *origin, BOOL camera) {
    answers = 0;
    void (^decide)(WKPermissionDecision) = ^(WKPermissionDecision result) { answers++; outcome = result; };
    if (camera) {
        [tab webView:tab.web requestMediaCapturePermissionForOrigin:(id)origin initiatedByFrame:(id)origin
            type:WKMediaCaptureTypeCamera decisionHandler:decide];
    } else {
        [tab webView:tab.web requestGeolocationPermissionForOrigin:(id)origin initiatedByFrame:(id)origin decisionHandler:decide];
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        NSString *dir = [NSString stringWithUTF8String:argv[1]];
        NSString *path = [dir stringByAppendingPathComponent:@"web-permissions.json"];
        BNKTab *tab = [BNKTab new];
        tab.key = @"sample";
        tab.events = [NSMutableArray array];
        tab.permissionStore = path;
        tab.permissionScope = NSUUID.UUID.UUIDString;
        NSString *profile = tab.permissionScope;
        TestOrigin *origin = [TestOrigin new];
        origin.protocol = @"https";
        origin.host = @"BIRDS.example";
        origin.port = 443;
        origin.securityOrigin = origin;
        // A page can pause its own script but cannot ask AppKit to present
        // a sheet. Per-request IDs survive an unrelated concurrent request.
        __block NSInteger replies = 0;
        [tab webView:tab.web runJavaScriptTextInputPanelWithPrompt:@"Page-supplied title"
            defaultText:@"never in chrome" initiatedByFrame:(id)origin completionHandler:^(NSString *answer) {
                assert(answer == nil); replies++;
            }];
        NSString *first = tab.dialogId;
        assert(first && !tab.dialogAlert && !replies && tab.pageRequests.count == 1);
        NSDictionary *dialog = tab.pageRequests.firstObject;
        assert([dialog[@"origin"] isEqual:@"https://birds.example"] && [dialog[@"kind"] isEqual:@"prompt"]);
        assert(![dialog.description containsString:@"Page-supplied"] && ![dialog.description containsString:@"never in chrome"]);
        assert(![tab reviewRequest:first host:nil] && ![tab reviewRequest:@"wrong" host:nil]);
        request(tab,origin,NO);
        assert(tab.pageRequests.count == 2 && !answers && !tab.permissionAlert && !replies);
        [tab resetPageRequests];
        assert(answers == 1 && replies == 1 && !tab.pageRequests.count);
        [tab webView:tab.web runJavaScriptConfirmPanelWithMessage:@"Second" initiatedByFrame:(id)origin
            completionHandler:^(BOOL answer) { assert(!answer); replies++; }];
        assert(![tab resolveDialog:first accept:YES text:nil]);
        assert(![tab.dialogId isEqual:first] && replies == 1 && !tab.dialogAlert);
        [tab resetPageRequests];
        [tab resetPageRequests];
        assert(replies == 2 && !tab.pageRequests.count);
        NSURLProtectionSpace *space = [[NSURLProtectionSpace alloc] initWithHost:@"birds.example" port:8443
            protocol:@"https" realm:@"Untrusted realm" authenticationMethod:NSURLAuthenticationMethodHTTPBasic];
        NSURLAuthenticationChallenge *challenge = [[NSURLAuthenticationChallenge alloc] initWithProtectionSpace:space
            proposedCredential:nil previousFailureCount:0 failureResponse:nil error:nil sender:(id)tab];
        [tab webView:tab.web didReceiveAuthenticationChallenge:challenge completionHandler:^(NSURLSessionAuthChallengeDisposition outcome, NSURLCredential *cred) {
            assert(outcome == NSURLSessionAuthChallengeCancelAuthenticationChallenge && !cred); replies++;
        }];
        assert(replies == 2 && !tab.authAlert && [tab.pageRequests.firstObject[@"kind"] isEqual:@"http_auth"]);
        assert([tab.pageRequests.firstObject[@"origin"] isEqual:@"https://birds.example:8443"]);
        assert(![tab.pageRequests.description containsString:@"Untrusted realm"]);
        [tab resetPageRequests];
        assert(replies == 3 && !tab.authChallenge && !tab.pageRequests.count);
        for (NSURLProtectionSpace *unsupported in @[
            [[NSURLProtectionSpace alloc] initWithProxyHost:@"proxy.example" port:8080 type:NSURLProtectionSpaceHTTPProxy
                realm:nil authenticationMethod:NSURLAuthenticationMethodHTTPBasic],
            [[NSURLProtectionSpace alloc] initWithHost:@"birds.example" port:443 protocol:@"https"
                realm:nil authenticationMethod:NSURLAuthenticationMethodClientCertificate]]) {
            NSURLAuthenticationChallenge *other = [[NSURLAuthenticationChallenge alloc] initWithProtectionSpace:unsupported
                proposedCredential:nil previousFailureCount:0 failureResponse:nil error:nil sender:(id)tab];
            __block BOOL cancelled = NO;
            [tab webView:tab.web didReceiveAuthenticationChallenge:other completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *cred) {
                assert(disposition == NSURLSessionAuthChallengeCancelAuthenticationChallenge && !cred && !cancelled);
                cancelled = YES;
            }];
            assert(cancelled && !tab.authChallenge && !tab.pageRequests.count);
        }
        origin.isMainFrame = YES;
        origin.request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://birds.example/upload"]];
        __block NSInteger files = 0;
        [tab webView:tab.web runOpenPanelWithParameters:(id)origin initiatedByFrame:(id)origin
            completionHandler:^(NSArray<NSURL *> *urls) { assert(!urls); files++; }];
        NSString *picker = tab.fileSurfaceId;
        assert(picker.length && !files && !tab.openPanel && [tab.pageRequests.firstObject[@"kind"] isEqual:@"file_chooser"]);
        assert([tab.pageRequests.firstObject[@"origin"] isEqual:@"https://birds.example"]);
        request(tab,origin,YES);
        assert(tab.pageRequests.count == 2 && !answers && ![tab cancelSurface:@"wrong"]);
        assert([tab cancelSurface:picker] && files == 1 && ![tab cancelSurface:picker] && !answers);
        [tab resetPageRequests];
        assert(files == 1 && answers == 1 && !tab.pageRequests.count);
        tab.pageLocked = YES;
        [tab webView:tab.web didReceiveAuthenticationChallenge:challenge completionHandler:^(NSURLSessionAuthChallengeDisposition outcome, NSURLCredential *cred) {
            assert(outcome == NSURLSessionAuthChallengeCancelAuthenticationChallenge && !cred); replies++;
        }];
        [tab webView:tab.web runJavaScriptConfirmPanelWithMessage:@"While locked" initiatedByFrame:(id)origin
            completionHandler:^(BOOL accepted) { assert(!accepted); replies++; }];
        [tab webView:tab.web runOpenPanelWithParameters:(id)origin initiatedByFrame:(id)origin
            completionHandler:^(NSArray<NSURL *> *urls) { assert(!urls); replies++; }];
        request(tab,origin,NO);
        assert(replies == 6 && answers == 1 && outcome == WKPermissionDecisionDeny && !tab.pageRequests.count);
        tab.pageLocked = NO;
        request(tab,origin,NO);
        NSDictionary *pending = tab.pendingSurfaces.firstObject;
        assert(!answers && [pending[@"kind"] isEqual:@"permission"] && [pending[@"blocking"] boolValue]);
        assert([pending[@"owner"] isEqual:@"person"] && [pending[@"origin"] isEqual:@"https://birds.example"]);
        assert([pending[@"permission_kind"] isEqual:@"geolocation"]);
        assert(![tab cancelSurface:@"wrong"] && [tab cancelSurface:pending[@"id"]]);
        assert(answers == 1 && outcome == WKPermissionDecisionDeny);
        assert(![tab cancelSurface:pending[@"id"]] && ![NSFileManager.defaultManager fileExistsAtPath:path]);
        assert([tab.pendingSurfaces.firstObject[@"kind"] isEqual:@"permission_notice"]);
        assert(![tab.pendingSurfaces.firstObject[@"blocking"] boolValue]);
        [tab resetPermissionRequest];
        assert(!tab.pendingSurfaces.count && answers == 1);
        request(tab,origin,NO);
        [tab finishPermission:YES remember:NO];
        assert(answers == 1 && outcome == WKPermissionDecisionGrant && !BNKSitePermissions(path,profile).count);
        request(tab,origin,NO);
        assert(!answers);
        [tab finishPermission:NO remember:YES];
        assert(answers == 1 && outcome == WKPermissionDecisionDeny);
        struct stat attrs;
        assert(!stat(path.fileSystemRepresentation,&attrs) && (attrs.st_mode & 0777) == 0600);
        NSArray *old = BNKSitePermissions(path,profile);
        assert(old.count == 1 && [old[0][@"decision"] isEqual:@"denied"]);
        request(tab,origin,NO);
        assert(answers == 1 && outcome == WKPermissionDecisionDeny);
        request(tab,origin,YES);
        assert(!answers);
        [tab finishPermission:YES remember:YES];
        assert(BNKSitePermissions(path,profile).count == 2);
        tab.permissionScope = NSUUID.UUID.UUIDString;
        request(tab,origin,NO);
        assert(!answers);
        [tab finishPermission:YES remember:YES];
        request(tab,origin,NO);
        assert(answers == 1 && outcome == WKPermissionDecisionGrant);
        assert(!BNKForgetSitePermissions(path,tab.permissionScope,old));
        assert(BNKForgetSitePermissions(path,profile,old));
        assert(BNKSitePermissions(path,profile).count == 1 && BNKSitePermissions(path,tab.permissionScope).count == 1);
        assert(!BNKForgetSitePermissions(path,profile,old));
        origin.port = 8443;
        request(tab,origin,NO);
        assert(!answers);
        [tab resetPermissionRequest];
        assert(answers == 1 && outcome == WKPermissionDecisionDeny && !tab.pendingSurfaces.count);
        origin.port = 443;
        NSArray *rows = BNKSitePermissions(path,tab.permissionScope);
        int fd = open([path stringByAppendingString:@".lock"].fileSystemRepresentation,O_RDWR);
        assert(fd >= 0 && !flock(fd, LOCK_EX | LOCK_NB));
        assert(!BNKForgetSitePermissions(path,tab.permissionScope,rows));
        close(fd);
        assert(BNKForgetSitePermissions(path,tab.permissionScope,rows));
        NSData *disk = [NSData dataWithContentsOfFile:path];
        tab.permissionScope = @"private";
        request(tab,origin,NO);
        assert(!answers);
        [tab finishPermission:YES remember:YES];
        request(tab,origin,NO);
        assert(answers == 1 && outcome == WKPermissionDecisionGrant);
        assert(BNKForgetSitePermissions(path,@"private",BNKSitePermissions(path,@"private")));
        assert(!BNKSitePermissions(path,@"private").count && [disk isEqual:[NSData dataWithContentsOfFile:path]]);
        tab.permissionScope = profile;
        NSData *corrupt = [@"{" dataUsingEncoding:NSUTF8StringEncoding];
        assert([corrupt writeToFile:path atomically:YES] && !BNKSitePermissions(path,profile));
        request(tab,origin,NO);
        [tab finishPermission:NO remember:YES];
        NSString *backup = [dir stringByAppendingPathComponent:@"web-permissions.recovery-1.json"];
        assert([corrupt isEqual:[NSData dataWithContentsOfFile:backup]]);
        NSData *future = [@"{\"schemaVersion\":2,\"scopes\":{}}" dataUsingEncoding:NSUTF8StringEncoding];
        assert([future writeToFile:path atomically:YES]);
        request(tab,origin,NO);
        [tab finishPermission:NO remember:YES];
        assert([future isEqual:[NSData dataWithContentsOfFile:path]]);
        origin.securityOrigin = nil;
        request(tab,origin,NO);
        assert(answers == 1 && outcome == WKPermissionDecisionDeny);
        [tab dispose];
    }
}
