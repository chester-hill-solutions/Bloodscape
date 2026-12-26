// The fixture has closed its listener. A failed load must leave the prior
// page intact and its URL out of both the banner text and the visit list.
static void TestFailedLoad(CrabWindowController *ui, NSWindow *other, CrabWebView *page, NSString *origin, WKNavigation *fixture) {
    NSString *unavailable = [origin stringByAppendingString:@"/not-available?question=example"];
    NSString *original = page.URL.absoluteString;
    NSWindow *window = ui->_window;
    Choose(window, ^{ [ui openAddress:WebDestination(unavailable)]; });
    Until(^BOOL{ return !page.loading && !page.activeLoad && page.failedAddress && !ui->_statusBanner.hidden; });
    CHECK([page.URL.absoluteString isEqual:original] && [ui->_address.stringValue isEqual:original]);
    CHECK([PageString(page,@"document.querySelector('main').textContent") isEqual:@"Latest version"]);
    CHECK(![ui->_statusLabel.stringValue containsString:@"not-available"]);
    CHECK([ui->_statusLabel.stringValue containsString:@"127.0.0.1"]);
    CHECK(!ui->_dismissNotice.hidden && !ui->_statusIcon.hidden && ui->_statusSpinner.hidden);
    CHECK(gHistory.count == 1 && [gHistory[0][@"visitCount"] isEqual:@3]);
    CHECK(![Shell(@"state",ui->_windowId).description containsString:@"not-available"]);
    CHECK(!ui->_editFailedAddress.hidden);
    Choose(other, ^{ [ui editFailedAddress:nil]; [ui dismissNotice:nil]; });
    CHECK(page.failedAddress && !confirmation && !gUiRequest);
    CHECK([ui->_address.stringValue isEqual:original]);
    ui->_address.stringValue = @"next draft";
    Choose(window, ^{ [ui editFailedAddress:nil]; });
    CHECK([ui->_address.stringValue isEqual:@"next draft"] && page.failedAddress);
    UpdateAddress(ui);
    Choose(window, ^{ [ui->_editFailedAddress performClick:nil]; });
    NSTextView *editor = (id)ui->_address.currentEditor;
    CHECK(editor && editor == window.firstResponder && [editor.string isEqual:unavailable]);
    CHECK(NSEqualRanges(editor.selectedRange,NSMakeRange(0,unavailable.length)));
    CHECK(!page.failedAddress && ui->_statusBanner.hidden && !page.loading);
    CHECK([ui control:ui->_address textView:editor doCommandBySelector:@selector(cancelOperation:)]);
    CHECK([ui->_address.stringValue isEqual:original] && !gUiRequest);
    // Inject only the delegate events. No certificate is installed and
    // none of these sample addresses are visited.
    NSURL *callback = WebDestination(@"https://review.example.test/oauth?code=example");
    for (NSNumber *code in @[@(NSURLErrorServerCertificateUntrusted),@(NSURLErrorNotConnectedToInternet),@(NSURLErrorTimedOut)]) {
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:code.integerValue
            userInfo:@{NSURLErrorFailingURLErrorKey:callback, NSLocalizedDescriptionKey:@"private details"}];
        [page.navigationDelegate webView:page didStartProvisionalNavigation:fixture];
        [page.navigationDelegate webView:page didFailProvisionalNavigation:fixture withError:error];
        CHECK(!page.activeLoad && page.failedAddress && ![page.failedAddress containsString:@"code=example"]);
        NSString *label = ui->_statusLabel.stringValue;
        CHECK(![label containsString:@"private"] && ![label containsString:@"code="]);
        CHECK([label containsString:code.integerValue == NSURLErrorTimedOut ? @"timed out" :
            code.integerValue == NSURLErrorNotConnectedToInternet ? @"offline" : @"securely"]);
        CHECK(ui->_editFailedAddress.hidden && !ui->_dismissNotice.hidden);
        Choose(window, ^{ [ui dismissNotice:nil]; });
        CHECK(ui->_statusBanner.hidden && !page.failedAddress && !confirmation && !gUiRequest);
    }
}

// Exercise the actual menu targets, WebKit delegate, KVO, history and
// field editor together. The only server is a disposable loopback fixture.
static void TestNavigation(CrabWindowController *ui) {
    NSTask *server = [NSTask new];
    server.executableURL = [NSURL fileURLWithPath:@"fixture"];
    server.arguments = @[@"navigation"];
    NSPipe *pipe = [NSPipe pipe];
    server.standardOutput = pipe;
    CHECK([server launchAndReturnError:nil]);
    atexit_b(^{ if (server.running) [server terminate]; });
    NSData *line = pipe.fileHandleForReading.availableData;
    NSArray *origins = [[[[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding]
        stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@" "];
    CHECK(origins.count == 2);
    NSString *origin = origins.firstObject, *waiting = origins.lastObject;
    CHECK([origin hasPrefix:@"http://127.0.0.1:"] && WebDestination(origin).port.integerValue);
    CHECK([waiting hasPrefix:@"http://127.0.0.1:"] && WebDestination(waiting).port.integerValue);
    NSString *dest = [origin stringByAppendingString:@"/report"];
    NSString *initial = ui->_activeTab;
    NSWindow *window = ui->_window;
    NSWindow *other = gWindows.firstObject->_window;
    CHECK(other != window);
    Until(^BOOL{ return !gViews[initial].loading && !ui->_stopButton.enabled; });
    CHECK(!ui->_reloadButton.enabled);
    gHistory = [NSMutableArray array];
    Choose(window, ^{ NewBrowserTab(ui,[origin stringByAppendingString:@"/start"],NO); });
    NSString *tid = ui->_activeTab;
    CrabWebView *page = (id)gViews[tid];
    CHECK(page && page.window == window && ![tid isEqual:initial]);
    Until(^BOOL{ return [page.title isEqual:@"First"] && !page.loading && gHistory.count; });
    CHECK(gHistory.count == 1 && [gHistory[0][@"url"] isEqual:dest] && [gHistory[0][@"visitCount"] isEqual:@1]);
    CHECK([ui->_address.stringValue isEqual:dest] && ui->_statusBanner.hidden);
    CHECK(!page.canGoBack && !ui->_backButton.enabled && !ui->_forwardButton.enabled);
    // A new history entry need not change URL, title or loading state.
    CHECK([PageString(page,@"history.pushState({part:2}, '', location.href); String(history.state.part)") isEqual:@"2"]);
    CHECK(page.canGoBack && [ui->_activeTab isEqual:page.tabID]);
    Until(^BOOL{ return ui->_backButton.enabled; });
    CHECK(ui->_backButton.target == ui);
    Choose(other, ^{ [ui back:nil]; });
    CHECK([PageString(page,@"String(history.state.part)") isEqual:@"2"] && page.canGoBack);
    Choose(window, ^{ [ui back:nil]; });
    Until(^BOOL{ return page.canGoForward && ui->_forwardButton.enabled && !ui->_backButton.enabled; });
    CHECK([PageString(page,@"String(history.state)") isEqual:@"null"]);
    CHECK(!ui->_backButton.enabled && ui->_forwardButton.enabled);
    Choose(window, ^{ [ui forward:nil]; });
    Until(^BOOL{ return !page.canGoForward && !ui->_forwardButton.enabled && ui->_backButton.enabled; });
    CHECK([PageString(page,@"String(history.state.part)") isEqual:@"2"]);
    CHECK(ui->_backButton.enabled && !ui->_forwardButton.enabled);
    CHECK([window makeFirstResponder:ui->_address]);
    NSTextView *editor = (id)ui->_address.currentEditor;
    editor.string = @"writing safely";
    [editor setMarkedText:@"編集中" selectedRange:NSMakeRange(1,0) replacementRange:NSMakeRange(8,6)];
    NSRange mark = editor.markedRange, selection = editor.selectedRange;
    CHECK([PageString(page,@"history.replaceState({}, '', '/report?part=2'); location.search") isEqual:@"?part=2"]);
    Until(^BOOL{ return [TabForId(ui,tid)[@"url"] hasSuffix:@"?part=2"]; });
    CHECK(editor == window.firstResponder && editor.hasMarkedText && NSEqualRanges(editor.markedRange,mark));
    CHECK([editor.string isEqual:@"writing 編集中"] && NSEqualRanges(editor.selectedRange,selection));
    [editor unmarkText];
    CHECK([window makeFirstResponder:page]);
    CHECK([PageString(page,@"history.replaceState({}, '', '/report'); location.href") isEqual:dest]);
    Until(^BOOL{ return [ui->_address.stringValue isEqual:dest]; });
    CHECK([gHistory[0][@"visitCount"] isEqual:@1]);
    Choose(window, ^{ [ui reload:nil]; });
    Until(^BOOL{ return [page.title isEqual:@"Reloaded"] && !page.loading && !page.activeLoad; });
    CHECK([gHistory[0][@"visitCount"] isEqual:@2]);
    NSMenuItem *revalidate = nil;
    NSMenuItem *requests = nil;
    for (NSMenuItem *group in NSApp.mainMenu.itemArray) {
        for (NSMenuItem *item in group.submenu.itemArray) {
            if ([Shortcut(item) isEqual:@"⇧⌘R"]) { CHECK(!revalidate); revalidate = item; }
            if ([Shortcut(item) isEqual:@"⌥⌘R"]) { CHECK(!requests); requests = item; }
        }
    }
    CHECK(requests.action == @selector(showPageRequests:));
    CHECK(revalidate && revalidate.target == ui && revalidate.action == @selector(reloadFromOrigin:));
    Choose(other, ^{
        CHECK(![ui validateMenuItem:revalidate]);
        [NSApp sendAction:revalidate.action to:ui from:revalidate];
    });
    CHECK(!page.loading && !page.activeLoad);
    Choose(window, ^{ [ui openAddress:WebDestination(waiting)]; });
    Until(^BOOL{ return page.loading && page.activeLoad && ui->_stopButton.enabled && !ui->_statusBanner.hidden; });
    CHECK(!ui->_statusSpinner.hidden);
    CHECK([page.backForwardList.currentItem.URL.absoluteString isEqual:dest]);
    NSDictionary *snapshot = Shell(@"state",ui->_windowId);
    CHECK([snapshot[@"url"] isEqual:dest] && [snapshot[@"address"] isEqual:dest]);
    CHECK([TabForId(ui,tid)[@"url"] isEqual:dest]);
    SaveActiveSpaceState(ui);
    CHECK([TabForId(ui,tid)[@"url"] isEqual:dest]);
    NSDictionary *saved = [NSJSONSerialization JSONObjectWithData:WorkspacePatch(NO) options:0 error:nil];
    CHECK(![saved.description containsString:waiting] && [saved.description containsString:dest]);
    CHECK(!ui->_bookmarkButton.enabled && !ui->_reloadButton.enabled);
    WKNavigation *stopped = page.activeLoad;
    Choose(other, ^{ [ui stop:nil]; });
    CHECK(page.loading);
    Choose(window, ^{ [ui stop:nil]; });
    Until(^BOOL{ return !page.loading && !ui->_stopButton.enabled && ui->_statusBanner.hidden; });
    CHECK(!page.failedAddress && !page.pageError);
    CHECK(!page.activeLoad && !((BNKTab *)page.navigationDelegate).provisional);
    [page.navigationDelegate webView:page didFinishNavigation:stopped];
    CHECK([page.URL.absoluteString isEqual:dest] && [ui->_address.stringValue isEqual:dest]);
    CHECK(gHistory.count == 1 && [gHistory[0][@"visitCount"] isEqual:@2]);
    Choose(window, ^{
        CHECK([ui validateMenuItem:revalidate]);
        CHECK([NSApp sendAction:revalidate.action to:revalidate.target from:revalidate]);
    });
    Until(^BOOL{ return !server.running && [page.title isEqual:@"Revalidated"] && !page.loading && !page.activeLoad; });
    CHECK(!server.terminationStatus && [gHistory[0][@"visitCount"] isEqual:@3]);
    CHECK(gHistory.count == 1 && !confirmation && !NSApp.active);
    TestFailedLoad(ui,other,page,waiting,stopped);
    // Simulate the public WebKit termination callback without killing a
    // process on the Mac or making WebKit reopen the site automatically.
    NSNumber *version = gTabDocumentVersions[tid];
    [page.navigationDelegate webViewWebContentProcessDidTerminate:page];
    CHECK(!page.activeLoad && !page.loading && !BNKMainDocument(tid));
    CHECK(page.pageError && !ui->_statusBanner.hidden && !ui->_dismissNotice.hidden);
    CHECK(![gTabDocumentVersions[tid] isEqual:version] && ui->_reloadButton.enabled);
    CHECK(gHistory.count == 1 && !confirmation && !NSApp.active);
    [ui closeTab:nil];
    CHECK([ui->_activeTab isEqual:initial] && !gViews[tid]);
    puts("Navigation: redirects, Back, Forward, IME, Stop, both reloads, failure recovery and process termination passed.");
}
