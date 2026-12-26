#import "tab.h"

BOOL Local(NSURL *url) {
    return [url.scheme isEqual:@"kit"] && [url.host isEqual:@"app"] && !url.port && !url.user && !url.password;
}
BOOL Permitted(NSURL *url, NSURL *origin, BOOL local) {
    if (local) return Local(url);
    if (!origin && [url.absoluteString isEqual:@"about:blank"]) return YES;
    if (!url.host.length || url.user || url.password) return NO;
    if (![@[@"http",@"https"] containsObject:url.scheme]) return NO;
    if (!origin) return YES;
    return [origin.scheme isEqual:url.scheme] && [origin.host.lowercaseString isEqual:url.host.lowercaseString]
        && origin.port.integerValue == url.port.integerValue;
}

static id<BNKNavigationHost> NavigationHost(WKWebView *view) {
    return [view conformsToProtocol:@protocol(BNKNavigationHost)] ? (id)view : nil;
}

static BOOL CanDownload(BNKTab *tab) {
    return !tab.pageLocked && (tab.downloadDirectory || [tab.web conformsToProtocol:@protocol(BNKDownloadHost)]);
}

@implementation BNKTab (Network)
- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action
        decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    BOOL inlineFrame = action.targetFrame && !action.targetFrame.isMainFrame && [action.request.URL.absoluteString isEqual:@"about:srcdoc"];
    BOOL safe = inlineFrame || Permitted(action.request.URL,self.origin,self.local);
    if (safe && action.shouldPerformDownload && CanDownload(self)) return decide(WKNavigationActionPolicyDownload);
    id<BNKNavigationHost> host = NavigationHost(view);
    if (host) {
        if ([host bnkHandleNavigation:action permitted:safe] || !action.targetFrame) return decide(WKNavigationActionPolicyCancel);
    } else if (!action.targetFrame && safe && [action.request.HTTPMethod isEqual:@"GET"]) {
        Popup(self,action.request.URL);
    }
    BOOL allow = action.targetFrame && !action.shouldPerformDownload && safe;
    if (!allow && action.targetFrame.isMainFrame)
        [self event:@"navigation.failed" data:@{@"blocked":@YES}];
    decide(allow ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}
// window.open can come directly to the UI delegate, without a navigation
// policy callback. A script never receives an unmanaged WebKit window.
- (WKWebView *)webView:(WKWebView *)view createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
        forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    [NavigationHost(view) bnkHandleNavigation:action permitted:Permitted(action.request.URL,self.origin,self.local)];
    return nil;
}
- (void)webView:(WKWebView *)view decidePolicyForNavigationResponse:(WKNavigationResponse *)response
        decisionHandler:(void (^)(WKNavigationResponsePolicy))decide {
    NSURLResponse *r = response.response;
    NSHTTPURLResponse *http = [r isKindOfClass:NSHTTPURLResponse.class] ? (id)r : nil;
    Append(self.network, @{@"url":r.URL.absoluteString ?: @"", @"status":@(http.statusCode), @"type":@"navigation"});
    BOOL attachment = [[[http valueForHTTPHeaderField:@"Content-Disposition"] lowercaseString] hasPrefix:@"attachment"];
    BOOL safe = (!response.isForMainFrame && [r.URL.absoluteString isEqual:@"about:srcdoc"]) || Permitted(r.URL,self.origin,self.local);
    if (safe && (attachment || !response.canShowMIMEType) && CanDownload(self)) return decide(WKNavigationResponsePolicyDownload);
    BOOL allow = response.canShowMIMEType && !attachment && safe;
    if (!allow && response.isForMainFrame)
        [self event:@"navigation.failed" data:@{@"blocked":@YES}];
    decide(allow ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyCancel);
}
- (void)navigate:(NSString *)name url:(NSURL *)url timeout:(double)timeout done:(Reply)done {
    if ([name isEqual:@"preview_back"]) self.pending = [self.web goBack];
    else if ([name isEqual:@"preview_forward"]) self.pending = [self.web goForward];
    else if ([name isEqual:@"preview_reload"]) self.pending = [self.web reload];
    else {
        if (!Permitted(url,self.origin,self.local)) {
            [self event:@"navigation.failed" data:@{@"blocked":@YES}];
            return done(Problem(@"policy",@"Navigation denied"));
        }
        self.pending = [self.web loadRequest:[NSURLRequest requestWithURL:url]];
    }
    if (!self.pending) return done(Failure(@"Cannot start navigation"));
    self.navigation = Deadline(timeout, ^(Object result) {
        self.navigation = nil;
        BOOL stop = self.pending != nil;
        self.pending = nil;
        if (stop) [self.web stopLoading];
        done(result);
    });
}
- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)nav {
    self.provisional = nav;
    self.navigationRevision++;
    [self resetPageRequests];
    [NavigationHost(view) bnkStartedNavigation:nav];
    [self event:@"navigation.started" data:@{@"url":view.URL.absoluteString ?: @""}];
}
- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)nav {
    if (self.provisional == nav) self.provisional = nil;
    self.navigationRevision++;
    // A share of this document must not reveal a previous site's log.
    if (NavigationHost(view)) [self.console removeAllObjects];
}
- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)nav {
    if (self.provisional == nav) self.provisional = nil;
    [NavigationHost(view) bnkFinishedNavigation:nav atURL:view.URL success:YES];
    [self event:@"navigation.finished" data:self.status];
    if (!self.pending || self.pending != nav) return;
    self.pending = nil;
    self.navigation(self.status);
}
- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)nav withError:(NSError *)error {
    if (self.provisional == nav) self.provisional = nil;
    // A policy cancellation or a download conversion is handled at its source.
    if (!([error.domain isEqual:NSURLErrorDomain] && error.code == NSURLErrorCancelled) &&
        !([error.domain isEqual:@"WebKitErrorDomain"] && error.code == 102)) {
        NSURL *failed = error.userInfo[NSURLErrorFailingURLErrorKey];
        BOOL safe = [failed isKindOfClass:NSURL.class] && Permitted(failed, self.origin, self.local);
        [NavigationHost(view) bnkFinishedNavigation:nav atURL:safe ? failed : nil success:NO];
        [self event:@"navigation.failed" data:safe ? @{@"blocked":@NO, @"url":failed.absoluteString} : @{@"blocked":@NO}];
    }
    if (!self.pending || nav != self.pending) return;
    self.pending = nil;
    self.navigation(Problem(@"navigation_failed",error.localizedDescription));
}
- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)nav withError:(NSError *)error {
    [self webView:view didFailNavigation:nav withError:error];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [self resetPageRequests];
    self.provisional = nil;
    self.navigationRevision++;
    [self.documents removeAllObjects];
    self.frameRoutes = nil;
    self.mainDocument = nil;
    [self event:@"process.terminated" data:@{}];
    if (self.navigation) self.navigation(Failure(@"Web content process terminated"));
}
- (void)webView:(WKWebView *)web navigationAction:(WKNavigationAction *)action didBecomeDownload:(WKDownload *)download {
    [self acceptDownload:download];
}
- (void)webView:(WKWebView *)web navigationResponse:(WKNavigationResponse *)response didBecomeDownload:(WKDownload *)download {
    [self acceptDownload:download];
}
- (void)cookies:(id)values done:(Reply)done {
    WKHTTPCookieStore *store = self.web.configuration.websiteDataStore.httpCookieStore;
    if (!values) {
        [store getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
            NSMutableArray *out = [NSMutableArray array];
            for (NSHTTPCookie *c in cookies) [out addObject:@{@"name":c.name,@"value":c.value,
                @"domain":c.domain,@"path":c.path,@"secure":@(c.secure),@"httpOnly":@(c.HTTPOnly)}];
            done(@{@"cookies":out});
        }];
        return;
    }
    if (self.persistent || ![self.web.URL.host isEqual:@"127.0.0.1"] || ![values isKindOfClass:NSDictionary.class] ||
        ![values count] || [values count] > 32) return done(Problem(@"policy",@"Expected ephemeral loopback fixture preferences"));
    NSMutableArray *batch = [NSMutableArray array];
    for (NSString *name in values) {
        id value = values[name];
        if (![name hasPrefix:@"bnk_test_"] || name.length > 64 || ![value isKindOfClass:NSString.class] || [value length] > 64 ||
            [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789_"].invertedSet].location != NSNotFound ||
            [value rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet.invertedSet].location != NSNotFound)
            return done(Problem(@"policy",@"Use bnk_test_ keys and short alphanumeric values"));
        NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName:name,NSHTTPCookieValue:value,
            NSHTTPCookieOriginURL:self.web.URL,NSHTTPCookiePath:@"/"}];
        if (!cookie) return done(Failure(@"Invalid preference"));
        [batch addObject:cookie];
    }
    dispatch_group_t group = dispatch_group_create();
    for (NSHTTPCookie *cookie in batch) {
        dispatch_group_enter(group);
        [store setCookie:cookie completionHandler:^{ dispatch_group_leave(group); }];
    }
    dispatch_group_notify(group,dispatch_get_main_queue(),^{ done(@{@"written":@(batch.count)}); });
}
@end
