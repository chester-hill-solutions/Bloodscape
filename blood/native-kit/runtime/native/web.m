#import "tab.h"
#import "frames.h"
#import <sys/socket.h>
#import <sys/un.h>
#import <unistd.h>
#import <string.h>

void Append(NSMutableArray *events, id entry) {
    if (events.count >= 200) [events removeObjectAtIndex:0];
    [events addObject:entry];
}

static NSMutableDictionary<NSString *,BNKTab *> *tabs;
static char titleContext;
uint64_t bnk_host_has_events(const void *bytes, size_t len) {
    @autoreleasepool { return tabs[Text(bytes, len)].events.count; }
}
static NSString *ProxySocketPath;
static NSDictionary *ProxyScope;
NSView *BNKView(NSString *tab) { return tabs[tab ?: @"default"].web; }
void BNKClearAgentMarker(NSString *tab) { ClearAgentMarker(tabs[tab]); }
NSDictionary *BNKEditedDocuments(NSString *key) {
    NSDictionary *edits = tabs[key].editedDocuments;
    return edits.count ? edits.copy : nil;
}
NSString *BNKMainDocument(NSString *key) {
    BNKTab *tab = tabs[key];
    NSString *document = tab.mainDocument;
    if (!document || tab.provisional || !tab.documents[document]) return nil;
    return document;
}
NSDictionary *BNKRecentPermission(NSString *tab) { return [tabs[tab ?: @"default"] recentPermission]; }
NSArray *BNKPageRequests(NSString *tab) { return [tabs[tab] pageRequests]; }
void BNKCancelPageRequests(NSString *tab) { [tabs[tab] resetPageRequests]; }
void BNKSetPageLocked(NSString *key, BOOL locked) {
    BNKTab *tab = tabs[key];
    if (!tab || tab.pageLocked == locked) return;
    tab.pageLocked = locked;
    WKWebView *view = tab.web;
    if (locked) {
        ClearAgentMarker(tab);
        [tab resetPageRequests];
        [view pauseAllMediaPlaybackWithCompletionHandler:nil];
        if (view.cameraCaptureState != WKMediaCaptureStateNone)
            [view setCameraCaptureState:WKMediaCaptureStateNone completionHandler:nil];
        if (view.microphoneCaptureState != WKMediaCaptureStateNone)
            [view setMicrophoneCaptureState:WKMediaCaptureStateNone completionHandler:nil];
    }
    // WebKit balances suspension across nested calls. Leave any earlier
    // per-tab mute in place when the workspace suspension ends.
    [view setAllMediaPlaybackSuspended:locked completionHandler:nil];
}
BOOL BNKReviewPageRequest(NSString *tab, NSString *request, NSWindow *host) {
    return [tabs[tab] reviewRequest:request host:host];
}

static Object ProxyForward(NSString *name, Object args, NSString *script, Object scope) {
    NSString *socketPath = scope[@"socket"];
    NSString *tokenPath = scope[@"tokenFile"];
    BOOL conversation = [name isEqual:@"preview_person_turns"];
    if (!socketPath.length || (!conversation && ![scope[@"tabId"] isEqual:args[@"tabId"]])) return Problem(@"unknown_tab", @"Unknown tab");
    NSString *token = tokenPath.length ? ([NSString stringWithContentsOfFile:tokenPath encoding:NSUTF8StringEncoding error:nil] ?: @"") : @"";
    token = [token stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSDictionary *request = @{@"scope": conversation ? @{} : scope, @"token": token ?: @"", @"name": name ?: @"", @"args": args ?: @{}, @"script": script ?: @""};
    NSData *body = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    if (!body) return Failure(@"Could not encode proxy request");
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    const char *cpath = socketPath.fileSystemRepresentation;
    if (strlen(cpath) >= sizeof(addr.sun_path)) return Failure(@"Shared tab proxy path is too long");
    strlcpy(addr.sun_path, cpath, sizeof(addr.sun_path));
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return Failure(@"Shared tab proxy unavailable");
    struct timeval timeout = { conversation ? 1 : 20, 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return Problem(@"proxy_unavailable", @"Shared tab proxy unavailable");
    }
    NSMutableData *line = [NSMutableData dataWithData:body];
    [line appendBytes:"\n" length:1];
    const uint8_t *bytes = line.bytes;
    NSUInteger remaining = line.length;
    while (remaining > 0) {
        ssize_t sent = send(fd, bytes, remaining, MSG_NOSIGNAL);
        if (sent <= 0) { close(fd); return Problem(@"proxy_unavailable", @"Shared tab proxy send failed"); }
        bytes += sent;
        remaining -= (NSUInteger)sent;
    }
    NSMutableData *response = [NSMutableData data];
    uint8_t buffer[8192];
    while (YES) {
        ssize_t got = recv(fd, buffer, sizeof(buffer), 0);
        if (got < 0) { close(fd); return Problem(@"proxy_unavailable", @"Shared tab proxy read failed"); }
        if (got == 0) break;
        [response appendBytes:buffer length:(NSUInteger)got];
        if (response.length && ((const uint8_t *)response.bytes)[response.length - 1] == '\n') break;
        if (response.length > 8 * 1024 * 1024) { close(fd); return Failure(@"Shared tab proxy response too large"); }
    }
    close(fd);
    id obj = [NSJSONSerialization JSONObjectWithData:response options:0 error:nil];
    if (![obj isKindOfClass:NSDictionary.class]) return Problem(@"proxy_unavailable", @"Shared tab proxy returned an invalid response");
    if ([obj[@"ok"] boolValue]) {
        id result = obj[@"result"];
        return [result isKindOfClass:NSDictionary.class] ? result : @{@"value": result ?: NSNull.null};
    }
    return Problem(obj[@"code"] ?: @"proxy_unavailable", obj[@"error"] ?: @"Shared tab proxy failed");
}

@implementation BNKTab
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != &titleContext) return [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    if (object == _web && ![change[NSKeyValueChangeOldKey] isEqual:change[NSKeyValueChangeNewKey]]) {
        [self event:@"title.changed" data:self.status];
    }
}
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.name isEqual:@"bnkFrame"]) { RegisterFrame(self,message); return; }
    if (!message.frameInfo.isMainFrame) return;
    id body = message.body ?: NSNull.null;
    if (![NSJSONSerialization isValidJSONObject:@[body]] ||
        [NSJSONSerialization dataWithJSONObject:@[body] options:0 error:nil].length > 65536) return;
    if ([message.name isEqual:@"diagnostics"]) Append(_console, body);
    else if (_local && Local(message.frameInfo.request.URL)) Append(_messages, body);
}
- (void)event:(NSString *)type data:(Object)data {
    Append(_events,@{@"type":type,@"tabId":_key,@"data":data,@"v":@2});
}
- (Object)status {
    return @{@"tabId":_key, @"url":_web.URL.absoluteString ?: @"", @"title":_web.title ?: @"",
        @"loading":@(_web.loading), @"zoom":@(_web.pageZoom), @"viewport":@{@"width":@(_web.bounds.size.width),@"height":@(_web.bounds.size.height)},
        @"progress":@(_web.estimatedProgress), @"canGoBack":@(_web.canGoBack), @"canGoForward":@(_web.canGoForward),
        @"muted":@(_muted), @"playback":_muted ? @"suspended" : _playback ?: @"unknown",
        @"visible":@((BOOL)(_window.visible && !_offscreen)),@"offscreen":@(_offscreen),@"handoff":@(_handoff)};
}
- (void)dispose {
    ClearAgentMarker(self);
    if (_web && _web.navigationDelegate == self) [_web removeObserver:self forKeyPath:@"title" context:&titleContext];
    BNKCancelTransfers(self);
    [_web stopLoading];
    [_documents removeAllObjects];
    _editedDocuments = nil;
    _mainDocument = nil;
    _frameRoutes = nil;
    [_web.configuration.userContentController removeAllScriptMessageHandlers];
    _web.navigationDelegate = nil;
    _web.UIDelegate = nil;
    [_web removeFromSuperview];
    [_window close];
    [tabs removeObjectForKey:_key];
}
@end

Reply Deadline(double seconds, Reply done) {
    __block Reply pending = done;
    Reply finish = ^(Object result) {
        Reply callback = pending;
        pending = nil;
        if (callback) callback(result);
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,seconds*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
        if (pending) finish(Problem(@"timeout",@"Operation timed out"));
    });
    return finish;
}

static BNKTab *NewTab(NSString *key) {
    BNKTab *tab = [BNKTab new];
    tab.key = key;
    tab.documents = [NSMutableDictionary dictionary];
    tab.console = [NSMutableArray array];
    tab.messages = [NSMutableArray array];
    tab.network = [NSMutableArray array];
    tab.events = [NSMutableArray array];
    tab.downloads = [NSMutableDictionary dictionary];
    tab.uploads = [NSMutableArray array];
    return tab;
}

static void Configure(BNKTab *tab, WKWebViewConfiguration *config, NSRect rect, NSString *hook, Class viewClass) {
    WKUserContentController *controller = config.userContentController;
    if (tab.local) [controller addScriptMessageHandler:tab name:@"native"];
    [controller addScriptMessageHandler:tab name:@"diagnostics"];
    [controller addUserScript:[[WKUserScript alloc] initWithSource:hook injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
    if (tab.frameHook.length) {
        WKContentWorld *client = WKContentWorld.defaultClientWorld;
        [controller addScriptMessageHandler:tab contentWorld:client name:@"bnkFrame"];
        [controller addUserScript:[[WKUserScript alloc] initWithSource:tab.frameHook injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:client]];
    }
    tab.web = [[(viewClass ?: WKWebView.class) alloc] initWithFrame:rect configuration:config];
    tab.web.navigationDelegate = tab;
    [tab.web addObserver:tab forKeyPath:@"title" options:NSKeyValueObservingOptionOld | NSKeyValueObservingOptionNew context:&titleContext];
    tab.web.UIDelegate = tab;
    tabs[tab.key] = tab;
}

void Popup(BNKTab *parent, NSURL *url) {
    if (!parent.popups || parent.local || tabs.count >= 32 || !Permitted(url,parent.origin,NO)) return;
    BNKTab *child = NewTab(NSUUID.UUID.UUIDString);
    child.origin = parent.origin;
    child.frameHook = parent.frameHook;
    child.persistent = parent.persistent;
    child.permissionScope = parent.permissionScope;
    child.permissionStore = parent.permissionStore;
    WKWebViewConfiguration *config = parent.web.configuration;
    NSString *hook = config.userContentController.userScripts.firstObject.source;
    config.userContentController = [WKUserContentController new];
    Configure(child,config,parent.web.bounds,hook,Nil);
    [child navigate:@"preview_navigate" url:url fromOrigin:NO timeout:15 done:^(Object status) {
        if (status[@"error"] || tabs[parent.key] != parent) [child dispose];
        [parent event:status[@"error"] ? @"popup.failed" : @"popup.opened" data:status];
    }];
}

static void Open(NSString *key, Object args, NSString *hook, double timeout, Class embeddedView, Reply done) {
    // Only the native browser can supply a view class. Keep the automation
    // and popup limit without disabling the person's next browser tab.
    if (tabs[key] || (!embeddedView && tabs.count >= 32)) return done(Failure(@"Duplicate tab or tab limit reached"));
    NSURL *url = [NSURL URLWithString:args[@"url"]];
    NSString *root = args[@"root"];
    if (!Permitted(url,nil,root != nil)) return done(Failure(@"Expected HTTP(S), about:blank or kit://app/ with root"));
    if ([args[@"lockOrigin"] boolValue] && [url.absoluteString isEqual:@"about:blank"])
        return done(Failure(@"An origin lock requires a concrete origin"));
    if (root && (!root.isAbsolutePath || args[@"profile"])) return done(Failure(@"Local tabs need an absolute root and ephemeral profile"));
    WKWebsiteDataStore *store;
    if (args[@"profile"]) {
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:args[@"profile"]];
        if (!uuid) return done(Failure(@"Expected UUID profile"));
        if (@available(macOS 14, *)) store = [WKWebsiteDataStore dataStoreForIdentifier:uuid];
        else return done(Failure(@"Persistent profiles require macOS 14"));
    } else {
        store = WKWebsiteDataStore.nonPersistentDataStore;
        // Start WebKit networking in parallel with AppKit on a new, empty store.
        [store.httpCookieStore getAllCookies:^(NSArray *cookies) { (void)cookies; }];
    }
    [NSApplication sharedApplication];
    if (Streaming()) [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    config.websiteDataStore = store;
    BNKTab *tab = NewTab(key);
    tab.persistent = args[@"profile"] != nil;
    tab.frameHook = args[@"frameHook"];
    tab.popups = [args[@"popups"] boolValue];
    tab.uploadRoot = args[@"uploadRoot"];
    tab.downloadDirectory = args[@"downloadDirectory"];
    NSString *permissionStore = args[@"permissionStore"];
    NSString *permissionScope = args[@"permissionScope"];
    if ([permissionStore isKindOfClass:NSString.class] && permissionStore.length && permissionStore.isAbsolutePath) tab.permissionStore = permissionStore;
    if ([permissionScope isKindOfClass:NSString.class]) tab.permissionScope = permissionScope;
    for (NSString *field in @[@"uploadRoot",@"downloadDirectory"]) {
        NSString *path = args[field];
        BOOL directory = NO;
        if (path && (!path.isAbsolutePath || ![NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&directory] || !directory))
            return done(Failure(@"Expected an absolute directory"));
    }
    if ([args[@"open"] boolValue] && [args[@"offscreen"] boolValue]) return done(Failure(@"Choose open or offscreen"));
    tab.origin = [args[@"lockOrigin"] boolValue] ? url : nil;
    tab.local = root != nil;
    if (root) {
        id<WKURLSchemeHandler> assets = Assets(root);
        if (!assets) return done(Failure(@"Cannot open asset directory"));
        [config setURLSchemeHandler:assets forURLScheme:@"kit"];
    }
    if (tab.uploadRoot && !(tab.origin || tab.local)) return done(Problem(@"policy",@"Uploads require an origin lock or local root"));
    tabs[key] = tab;
    Reply start = ^(Object result) {
        if (result[@"error"]) { [tab dispose]; return done(result); }
        NSRect rect = NSMakeRect(0,0,[args[@"width"] ?: @1024 doubleValue],[args[@"height"] ?: @768 doubleValue]);
        Configure(tab,config,rect,hook,embeddedView);
        // The host attaches the view before starting navigation so even a
        // first-load auth challenge has the right parent window.
        if (embeddedView) return done(@{});
        if ([args[@"safari"] boolValue]) tab.web.customUserAgent = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
        BOOL offscreen = [args[@"offscreen"] boolValue];
        if (offscreen || [args[@"open"] boolValue]) Present(tab,offscreen);
        [tab navigate:@"preview_open" url:url fromOrigin:NO timeout:timeout done:^(Object status) {
            if (status[@"error"]) [tab dispose];
            done(status);
        }];
    };
    if (![args[@"blockAssets"] boolValue]) return start(@{});
    Reply compiled = Deadline(timeout,start);
    NSMutableArray *rules = [NSMutableArray array];
    Object block = @{@"type":@"block"};
    [rules addObject:@{@"trigger":@{@"url-filter":@".*",@"resource-type":@[@"media",@"font",@"image"]},@"action":block}];
    for (NSString *filter in @[@"doubleclick",@"google-analytics",@"/ads/",@"/tracker/"]) {
        [rules addObject:@{@"trigger":@{@"url-filter":filter},@"action":block}];
    }
    NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rules options:0 error:nil] encoding:NSUTF8StringEncoding];
    [WKContentRuleListStore.defaultStore compileContentRuleListForIdentifier:@"bnk.assets.v2" encodedContentRuleList:json completionHandler:^(WKContentRuleList *list, NSError *error) {
        if (!list) return compiled(Failure(error.localizedDescription));
        [config.userContentController addContentRuleList:list];
        compiled(@{});
    }];
}

Object BNKOpenEmbeddedTab(Object args, NSString *hook, Class viewClass) {
    if (![viewClass isSubclassOfClass:WKWebView.class]) return Failure(@"Expected an embedded WebKit view");
    if (!tabs) tabs = [NSMutableDictionary dictionary];
    NSString *key = args[@"tabId"];
    if (!key.length || key.length > 128 || args[@"blockAssets"]) return Failure(@"Invalid embedded tab");
    __block Object result = nil;
    Open(key, args, hook, 0, viewClass, ^(Object status) { result = status; });
    return result;
}

void WebCall(NSString *name, Object args, NSString *script, Reply done) {
    if (!tabs) tabs = [NSMutableDictionary dictionary];
    NSString *key = args[@"tabId"] ?: @"default";
    if (!key.length || key.length > 128) return done(Failure(@"Invalid tab ID"));
    BNKTab *tab = tabs[key];
    double timeout = [args[@"timeoutMs"] ?: @15000 doubleValue] / 1000;
    if ([name hasPrefix:@"preview_secret_"]) return done(SecretCall(name,args));
    if ([name isEqual:@"preview_person_turns"]) return done(ProxyForward(name, args, @"", args));
    if ([name isEqual:@"preview_set_proxy"]) {
        NSString *socketPath = [args[@"socket"] isKindOfClass:NSString.class] ? args[@"socket"] : @"";
        ProxyScope = socketPath.length ? args : nil;
        ProxySocketPath = socketPath.length ? socketPath : nil;
        return done(@{@"configured": @(ProxySocketPath.length > 0)});
    }
    if ([name isEqual:@"preview_open"]) return Open(key,args,script,timeout,Nil,done);
    if (ProxySocketPath.length && [ProxyScope[@"tabId"] isEqual:key]) {
        Object forwarded = ProxyForward(name, args, script, ProxyScope);
        return done(forwarded);
    }
    if (!tab) return done(Problem(@"unknown_tab",@"Unknown tab"));
    if ([name isEqual:@"preview_frames"]) return ReadFrameTree(tab,args,Deadline(MIN(4,timeout),done));
    if ([name isEqual:@"preview_status"] && ![args[@"media"] boolValue]) return done(tab.status);
    if ([name isEqual:@"preview_mute"] || [name isEqual:@"preview_status"]) {
        // The public playback API covers subframes and prevents new playback.
        // It suspends video too. Do not touch microphone or camera capture.
        Reply finish = Deadline(MIN(3.0,timeout),done);
        void (^read)(void) = ^{
            [tab.web requestMediaPlaybackStateWithCompletionHandler:^(WKMediaPlaybackState state) {
                if (!tab.web.navigationDelegate) return finish(Problem(@"unknown_tab",@"The tab closed"));
                switch (state) {
                    case WKMediaPlaybackStateNone: tab.playback=@"none"; break;
                    case WKMediaPlaybackStatePlaying: tab.playback=@"playing"; break;
                    case WKMediaPlaybackStatePaused: tab.playback=@"paused"; break;
                    case WKMediaPlaybackStateSuspended: tab.playback=@"suspended"; break;
                    default: tab.playback=@"unknown"; break;
                }
                finish(tab.status);
            }];
        };
        if ([name isEqual:@"preview_status"]) return read();
        if (![args[@"muted"] isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)args[@"muted"])!=CFBooleanGetTypeID())
            return finish(Failure(@"Expected a boolean for muted"));
        if (tab.changingPlayback) return finish(Problem(@"busy",@"A change to media playback is pending"));
        BOOL muted = [args[@"muted"] boolValue];
        if (tab.muted==muted) return read();
        tab.changingPlayback=YES;
        WKWebView *view = tab.web;
        [view setAllMediaPlaybackSuspended:muted completionHandler:^{
            tab.muted=muted;
            tab.changingPlayback=NO;
            read();
        }];
        return;
    }
    if ([name isEqual:@"preview_close"]) { [tab dispose]; return done(@{@"closed":key}); }
    if ([name isEqual:@"preview_handoff"]) return done(Handoff(tab,[args[@"show"] boolValue]));
    if ([name isEqual:@"preview_events"]) {
        NSArray *events = tab.events.copy;
        [tab.events removeAllObjects];
        return done(@{@"events":events});
    }
    if ([name isEqual:@"preview_dialog"]) {
        Object dialog = [tab pendingDialog];
        return done(@{@"dialog": dialog ?: NSNull.null});
    }
    if ([name isEqual:@"preview_dialog_resolve"]) {
        id did = args[@"id"];
        if (![did isKindOfClass:NSString.class] || ![(NSString *)did length]) return done(Problem(@"no_such_dialog",@"Missing dialog id"));
        id pt = args[@"promptText"];
        NSString *text = [pt isKindOfClass:NSString.class] ? pt : nil;
        if (![tab resolveDialog:(NSString *)did accept:[args[@"accept"] boolValue] text:text]) return done(Problem(@"stale_dialog",@"No pending dialog matches that id"));
        return done(@{@"resolved":@YES});
    }
    if ([name isEqual:@"preview_surfaces"]) return done(@{@"surfaces":[tab pendingSurfaces]});
    if ([name isEqual:@"preview_cancel_surface"]) {
        id sid = args[@"id"];
        if (![sid isKindOfClass:NSString.class] || ![(NSString *)sid length]) return done(Problem(@"no_such_surface",@"Missing surface id"));
        Object dialog = [tab pendingDialog];
        if (dialog && [dialog[@"id"] isEqual:sid]) return done(Problem(@"not_cancellable",@"Page dialogs are answered with handle_dialog, not cancel_surface"));
        if (![tab cancelSurface:(NSString *)sid]) return done(Problem(@"no_such_surface",@"No pending surface matches that id"));
        return done(@{@"cancelled":@YES});
    }
    if ([name isEqual:@"preview_set_downloads"]) {
        NSString *path = args[@"downloadDirectory"];
        BOOL directory = NO;
        if (!path || !path.isAbsolutePath || ![NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&directory] || !directory)
            return done(Failure(@"Expected an absolute directory"));
        tab.downloadDirectory = path;
        return done(@{@"enabled":@YES});
    }
    if ([name isEqual:@"preview_download_status"]) return done(@{@"downloads":[tab activeDownloads]});
    if ([name isEqual:@"preview_cancel_download"]) {
        NSString *key = args[@"id"];
        if (![key isKindOfClass:NSString.class] || !key.length || ![tab cancelDownload:key])
            return done(Problem(@"no_such_download",@"No active download matches"));
        return done(@{@"canceled":@YES});
    }
    if ([@[@"preview_navigate",@"preview_back",@"preview_forward",@"preview_reload"] containsObject:name]) {
        NSURL *url = args[@"url"] ? [NSURL URLWithString:args[@"url"]] : nil;
        return [tab navigate:name url:url fromOrigin:[args[@"fromOrigin"] boolValue] timeout:timeout done:done];
    }
    if ([name isEqual:@"preview_zoom"]) {
        double zoom = [args[@"level"] doubleValue];
        if (!(zoom >= 0.25 && zoom <= 4.0)) return done(Failure(@"Use zoom level in 0.25..4.0"));
        tab.web.pageZoom = zoom;
        NSMutableDictionary *status = [tab.status mutableCopy];
        status[@"zoom"] = @(tab.web.pageZoom);
        return done(status);
    }
    if ([name isEqual:@"preview_stop"]) {
        [tab resetPageRequests];
        [tab.web stopLoading];
        return done(tab.status);
    }
    if ([name isEqual:@"preview_resize"]) {
        NSSize size = NSMakeSize([args[@"width"] doubleValue],[args[@"height"] doubleValue]);
        if (tab.window) [tab.window setContentSize:size];
        else [tab.web setFrameSize:size];
        return done(tab.status);
    }
    if ([name isEqual:@"preview_act"]) {
        Reply finish = Deadline(timeout,^(Object result) {
            tab.upload = nil;
            tab.uploadReply = nil;
            done(result);
        });
        return Input(tab,args,script,finish);
    }
    if ([name isEqual:@"preview_wait_for"] && [args[@"sample"] boolValue]) {
        // Keep one probe bounded even if a JS dialog, hung renderer or
        // navigation prevents the isolated world from replying. Blood owns
        // the overall deadline and yields between probes to other sessions.
        NSUInteger revision = tab.navigationRevision;
        Reply observation = Deadline(timeout, ^(Object result) {
            if (tab.web.navigationDelegate != tab) return done(Problem(@"unknown_tab",@"The tab closed."));
            if (revision != tab.navigationRevision || tab.provisional || [result[@"code"] isEqual:@"timeout"]) {
                if (args[@"frameId"] && (tab.provisional || revision != tab.navigationRevision))
                    return done(Problem(@"no_such_frame",@"The frame's page changed. Call list_frames again."));
                return done(@{@"status":tab.status,@"value":NSNull.null});
            }
            if (result[@"error"]) return done(result);
            done(@{@"status":tab.status,@"value":result[@"value"] ?: NSNull.null});
        });
        if (tab.provisional) return observation(@{});
        return PageScript(tab,script,args,YES,observation);
    }
    done = Deadline(timeout,done);
    if ([name isEqual:@"preview_evaluate"]) {
        NSString *body = [NSString stringWithFormat:@"return await (\n%@\n);",args[@"expression"]];
        return PageScript(tab,body,args,args[@"frameId"] != nil || [args[@"isolated"] boolValue],done);
    }
    if ([name isEqual:@"preview_cookies"] || [name isEqual:@"preview_set_cookies"]) return [tab cookies:args[@"cookies"] done:done];
    if ([name isEqual:@"preview_send"] || [name isEqual:@"preview_receive"]) {
        if (!tab.local || !Local(tab.web.URL)) return done(Failure(@"IPC requires a local page"));
        if ([name isEqual:@"preview_send"]) return PageScript(tab,script,args,NO,done);
        NSArray *messages = tab.messages.copy;
        [tab.messages removeAllObjects];
        return done(@{@"messages":messages});
    }
    Perceive(tab,name,args,script,done);
}
