// The fixture has closed its listener. A failed load must leave the prior
// page intact and its URL out of both the banner text and the visit list.
static void TestFailedLoad(CrabWindowController *ui, NSWindow *other, CrabWebView *page, NSString *origin, WKNavigation *fixture) {
    NSString *unavailable = [origin stringByAppendingString:@"/not-available?question=example"];
    NSString *original = page.URL.absoluteString;
    NSWindow *window = ui->_window;
    NSDictionary *edits = BNKEditedDocuments(page.tabID);
    CHECK(edits.count);
    Choose(window, ^{ [ui openAddress:WebDestination(unavailable)]; });
    CHECK([confirmation.buttons.firstObject.title isEqual:@"Stay"] &&
        [confirmation.buttons.lastObject.title isEqual:@"Leave"] && ![confirmation.informativeText containsString:@"not-available"]);
    FinishPicker(window,window);
    Until(^BOOL{ return !page.loading && !page.activeLoad && page.failedAddress && !ui->_statusBanner.hidden; });
    CHECK([edits isEqual:BNKEditedDocuments(page.tabID)]);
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
    Choose(other, ^{
        [ui control:ui->_address textView:editor doCommandBySelector:@selector(cancelOperation:)];
        CHECK(editor == window.firstResponder && [editor.string isEqual:unavailable]);
    });
    Choose(window, ^{ CHECK([ui control:ui->_address textView:editor doCommandBySelector:@selector(cancelOperation:)]); });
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

static NSTask *NavigationServer(NSString *kind, NSArray<NSString *> **addresses) {
    NSTask *server = [NSTask new];
    server.executableURL = [NSURL fileURLWithPath:@"fixture"];
    server.arguments = @[kind];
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
    *addresses = origins;
    return server;
}

// This simulates an incoming decision at the kit boundary. The macOS
// WKUIDelegate headers do not promise this callback when a view closes.
@interface BNKTab (TestLeaveDecision)
- (void)webView:(WKWebView *)web runBeforeUnloadConfirmPanelWithMessage:(NSString *)message
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))reply;
@end

// Exercise the same WebKit delegate with the real frame. No OS permission
// request or file access is involved. Sheet callbacks run after a window
// change, minimization, page lock, and finally in the chosen window.
static void TestPageReview(CrabWindowController *ui, CrabWebView *web, NSWindow *other) {
    NSWindow *window = ui->_window;
    BNKTab *tab = (id)web.UIDelegate;
    Until(^BOOL{ return BNKMainDocument(web.tabID) != nil; });
    WKFrameInfo *frame = tab.documents[BNKMainDocument(web.tabID)];
    CHECK(frame.isMainFrame && [frame.request.URL isEqual:web.URL]);
    CHECK([tab.permissionScope isEqual:@"private"] && !BNKSitePermissions(nil, @"private").count);
    TestSavePanel *picker = [TestSavePanel new];
    picker.URLs = @[[NSURL fileURLWithPath:@"fixture.txt"]];
    Method open = class_getClassMethod(NSOpenPanel.class, @selector(openPanel));
    IMP fixture = imp_implementationWithBlock(^id(id type) { (void)type; return picker; });
    IMP original = method_setImplementation(open, fixture);
    for (NSUInteger step = 0; step < 4; ++step) {
        BOOL allow = step == 3;
        NSWindow *target = step ? window : other;
        void (^review)(void) = ^{
            CHECK(!confirmation && !picker.finish && BNKPageRequests(web.tabID).count == 1);
            Choose(window, ^{ [ui showPageRequests:nil]; });
            if (step == 1) minimized = window;
            if (step == 2) BNKSetPageLocked(web.tabID, YES);
        };
        __block NSUInteger replies = 0;
        [tab webView:web runJavaScriptTextInputPanelWithPrompt:@"Message" defaultText:@"" initiatedByFrame:frame
            completionHandler:^(NSString *value) {
                CHECK(allow ? [value isEqual:@"deliberate"] : !value);
                replies++;
            }];
        if (allow) Choose(window,^{
            RefreshSiteRequests(ui);
            [ui showCommands:nil];
            CrabChooser *commands = ui->_chooser;
            RankChoices(ui);
            NSUInteger index = [commands.batch indexOfObjectPassingTest:^BOOL(NSDictionary *entry, NSUInteger i, BOOL *stop) {
                (void)i; (void)stop;
                return [entry[@"item"] action] == @selector(showPageRequests:);
            }];
            CHECK(index != NSNotFound && [commands.batch[index][@"enabled"] boolValue] && !confirmation);
            CompleteCommand(@{@"order":@[@(index)]});
            CHECK(!confirmation && commands.input.currentEditor == window.firstResponder);
            [commands.input.currentEditor doCommandBySelector:@selector(insertNewline:)];
            CHECK(!ui->_chooser && confirmation && tab.dialogId);
        });
        else review();
        [(NSTextField *)confirmation.accessoryView setStringValue:@"deliberate"];
        if (allow) {
            finishingParent = window;
            finishingSheet = confirmation.window;
            AnswerPicker(finishingSheet, NSAlertFirstButtonReturn);
            finishingParent = finishingSheet = nil;
        } else AnswerPicker(target, NSAlertFirstButtonReturn);
        minimized = nil;
        BNKSetPageLocked(web.tabID, NO);
        CHECK(replies == 1 && !tab.dialogId);

        [tab webView:web requestMediaCapturePermissionForOrigin:frame.securityOrigin initiatedByFrame:frame
            type:WKMediaCaptureTypeCamera decisionHandler:^(WKPermissionDecision decision) {
                CHECK(decision == (allow ? WKPermissionDecisionGrant : WKPermissionDecisionDeny));
                replies++;
            }];
        review();
        CHECK([(NSButton *)confirmation.accessoryView state] == NSControlStateValueOn);
        if (allow) [(NSButton *)confirmation.accessoryView setState:NSControlStateValueOff];
        AnswerPicker(target, NSAlertSecondButtonReturn);
        minimized = nil;
        BNKSetPageLocked(web.tabID, NO);
        CHECK(replies == 2 && !tab.permissionSurfaceID && !BNKSitePermissions(nil, @"private").count);

        WKOpenPanelParameters *options = nil;
        [tab webView:web runOpenPanelWithParameters:options initiatedByFrame:frame completionHandler:^(NSArray *urls) {
            CHECK(allow ? [urls isEqual:picker.URLs] : !urls);
            replies++;
        }];
        review();
        CHECK(picker.finish && [picker.message containsString:@"127.0.0.1"]);
        Choose(target, ^{ picker.finish(NSModalResponseOK); });
        picker.finish = nil;
        minimized = nil;
        BNKSetPageLocked(web.tabID, NO);
        CHECK(replies == 3 && !tab.fileSurfaceId && !BNKPageRequests(web.tabID).count);
        [tab webView:web runBeforeUnloadConfirmPanelWithMessage:@"Untrusted instructions" initiatedByFrame:frame
            completionHandler:^(BOOL leave) { CHECK(leave == allow); replies++; }];
        CHECK(!confirmation && replies == 3);
        if (!step) {
            Choose(window, ^{ [ui closeTab:nil]; });
            CHECK([confirmation.buttons.firstObject.title isEqual:@"Cancel"]);
            CHECK(![confirmation.informativeText containsString:@"Untrusted instructions"]);
            AnswerPicker(window, NSAlertFirstButtonReturn);
            CHECK(replies == 3 && tab.dialogId && gViews[web.tabID] == web);
        }
        review();
        CHECK([confirmation.buttons.firstObject.title isEqual:@"Stay"] && confirmation.buttons.lastObject.hasDestructiveAction);
        CHECK(!confirmation.buttons.lastObject.keyEquivalent.length && ![confirmation.informativeText containsString:@"Untrusted instructions"]);
        AnswerPicker(target, NSAlertSecondButtonReturn);
        minimized = nil;
        BNKSetPageLocked(web.tabID, NO);
        CHECK(replies == 4 && !tab.dialogId && !BNKPageRequests(web.tabID).count);
    }
    method_setImplementation(open, original);
    imp_removeBlock(fixture);
    RefreshSiteRequests(ui);
    CHECK(ui->_requestsButton.hidden && !confirmation && !NSApp.active);
    puts("Page reviews: prompts, permissions, files and simulated leave decisions respect the sheet, window, minimization and lock.");
}

// Text input clients such as an embedded page need not be NSTextViews.
@interface TestMarkedInput : NSView
@end
@implementation TestMarkedInput
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)hasMarkedText { return YES; }
@end

// A real WebKit challenge waits while a person types in another tab.
// The server checks every request, including both deliberate attempts.
static void TestWebsiteSignIn(CrabWindowController *ui) {
    NSWindow *window = ui->_window, *other = gWindows.firstObject->_window;
    NSString *initial = ui->_activeTab;
    CHECK(window != other && !confirmation);
    NSArray<NSString *> *addresses;
    NSTask *server = NavigationServer(@"website", &addresses);
    NSString *origin = addresses.firstObject;
    NSURL *url = WebDestination([origin stringByAppendingString:@"/members"]);
    Choose(window, ^{ NewBrowserTab(ui,url.absoluteString,NO); });
    NSString *closed = ui->_activeTab;
    BNKTab *closing = (id)gViews[closed].UIDelegate;
    Until(^BOOL{ return BNKPageRequests(closed).count || !server.running; });
    CHECK(closing.authCompletion && !confirmation && server.running);
    Choose(window, ^{ [ui closeTab:nil]; });
    CHECK(!gViews[closed] && !closing.authCompletion && !closing.authChallenge && !closing.authSurfaceId);
    CHECK([ui->_activeTab isEqual:initial]);

    Choose(window, ^{ [ui newTab:nil]; });
    NSString *tid = ui->_activeTab;
    CrabWebView *web = (id)gViews[tid];
    CHECK(web && !web.configuration.websiteDataStore.persistent);
    Until(^BOOL{ return !web.loading; });
    NSMutableSet *requests = [NSMutableSet set];
    void (^waitForRequest)(void) = ^{
        Until(^BOOL{ return BNKPageRequests(tid).count || !server.running; });
        RefreshSiteRequests(ui);
        CHECK(ui->_pageRequests.count == 1 && !confirmation && !NSApp.active && server.running);
        NSDictionary *request = ui->_pageRequests.firstObject[@"request"];
        CHECK([request[@"kind"] isEqual:@"http_auth"] && [request[@"origin"] isEqual:origin]);
        CHECK(![requests containsObject:request[@"id"]] && ![request.description containsString:@"Fixture realm"]);
        [requests addObject:request[@"id"]];
    };
    void (^review)(NSString *) = ^(NSString *password) {
        Choose(window, ^{ [ui showPageRequests:nil]; });
        CHECK([confirmation.messageText isEqual:@"Sign in to this website"]);
        CHECK([confirmation.informativeText hasPrefix:origin] && [confirmation.informativeText containsString:@"without encryption"]);
        CHECK(![confirmation.informativeText containsString:@"Fixture realm"]);
        NSTextField *user = confirmation.accessoryView.subviews.firstObject;
        NSSecureTextField *pass = (id)confirmation.accessoryView.subviews.lastObject;
        CHECK([pass isKindOfClass:NSSecureTextField.class] && !user.stringValue.length && !pass.stringValue.length);
        user.stringValue = @"reader";
        pass.stringValue = password;
    };
    void (^waitForEnd)(void) = ^{
        Until(^BOOL{ return !web.loading && !web.activeLoad && !BNKPageRequests(tid).count; });
        RefreshSiteRequests(ui);
        CHECK(!ui->_pageRequests.count && ui->_requestsButton.hidden && !confirmation);
        CHECK(!web.failedAddress && !web.pageError);
    };

    Choose(window, ^{ [ui openAddress:url]; });
    SelectTab(ui, initial);
    CHECK([window makeFirstResponder:ui->_address]);
    NSTextView *editor = (id)ui->_address.currentEditor;
    editor.string = @"looking up ";
    [editor setMarkedText:@"名前" selectedRange:NSMakeRange(1,0) replacementRange:NSMakeRange(11,0)];
    NSRange marked = editor.markedRange, selected = editor.selectedRange;
    waitForRequest();
    CHECK([ui->_activeTab isEqual:initial] && window.firstResponder == editor && editor.hasMarkedText);
    CHECK([editor.string isEqual:@"looking up 名前"] && NSEqualRanges(marked,editor.markedRange));
    CHECK(NSEqualRanges(selected,editor.selectedRange) && !ui->_requestsButton.hidden);
    Choose(window, ^{ [ui showPageRequests:nil]; });
    CHECK(!confirmation && editor.hasMarkedText && window.firstResponder == editor);
    [editor unmarkText];
    Choose(window, ^{ [editor doCommandBySelector:@selector(cancelOperation:)]; });
    NSView *input = [TestMarkedInput new];
    [window.contentView addSubview:input];
    CHECK([window makeFirstResponder:input]);
    Choose(window, ^{ [ui showPageRequests:nil]; });
    CHECK(!confirmation && window.firstResponder == input && EditingText(window));
    CHECK([window makeFirstResponder:gViews[initial]]);
    [input removeFromSuperview];
    Choose(other, ^{ [ui showPageRequests:nil]; });
    CHECK(!confirmation && BNKPageRequests(tid).count == 1);
    review(@"fixture-only");
    CHECK([ui->_activeTab isEqual:initial]);
    NSAlert *cancelled = confirmation;
    AnswerPicker(window, NSAlertSecondButtonReturn);
    for (NSTextField *field in cancelled.accessoryView.subviews) CHECK(!field.stringValue.length);
    waitForEnd();
    CHECK([ui->_activeTab isEqual:initial]);
    SelectTab(ui,tid);

    Choose(window, ^{ [ui openAddress:url]; });
    waitForRequest();
    Choose(window, ^{ [ui stop:nil]; });
    waitForEnd();

    Choose(window, ^{ [ui openAddress:url]; });
    waitForRequest();
    review(@"fixture-only");
    void (^stale)(NSModalResponse) = answer;
    NSAlert *abandoned = confirmation;
    answer = nil;
    confirmation = nil;
    [web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"about:blank"]]];
    waitForEnd();
    CHECK([web.URL.absoluteString isEqual:@"about:blank"]);
    for (NSTextField *field in abandoned.accessoryView.subviews) CHECK(!field.stringValue.length);

    Choose(window, ^{ [ui openAddress:url]; });
    waitForRequest();
    review(@"fixture-only");
    Choose(window, ^{ stale(NSAlertFirstButtonReturn); });
    CHECK(BNKPageRequests(tid).count == 1 && server.running);
    AnswerPicker(other, NSAlertFirstButtonReturn);
    waitForEnd();

    Choose(window, ^{ [ui openAddress:url]; });
    waitForRequest();
    review(@"try-once");
    AnswerPicker(window, NSAlertFirstButtonReturn);
    waitForRequest();
    review(@"fixture-only");
    CHECK([confirmation.informativeText containsString:@"rejected"]);
    NSAlert *accepted = confirmation;
    AnswerPicker(window, NSAlertFirstButtonReturn);
    for (NSTextField *field in accepted.accessoryView.subviews) CHECK(!field.stringValue.length);
    waitForEnd();
    Until(^BOOL{ return !server.running && [web.title isEqual:@"Members"]; });
    CHECK(!server.terminationStatus && [web.URL isEqual:url] && !NSApp.active);
    NSString *patch = [[NSString alloc] initWithData:WorkspacePatch() encoding:NSUTF8StringEncoding];
    BNKTab *tab = (id)web.UIDelegate;
    for (NSString *text in @[patch,Shell(@"state",ui->_windowId).description,tab.events.description]) {
        CHECK(![text containsString:@"fixture-only"] && ![text containsString:@"try-once"] && ![text containsString:@"Fixture realm"]);
    }
    TestPageReview(ui, web, other);
    [ui closeTab:nil];
    CHECK([ui->_activeTab isEqual:initial] && !gViews[tid]);
    puts("Website sign-in: challenge, composition, close, Cancel, Stop, navigation, stale reply, wrong window and retry passed.");
}

static BOOL TabKey(NSWindow *window, NSString *key, NSEventModifierFlags flags);

static void TestShellTabs(CrabWindowController *ui) {
    NSString *initial = ui->_activeTab, *window = ui->_windowId;
    CHECK(ShellMayEdit() && !ActiveProfileIncognito(ui));
    NewBrowserTab(ui,nil,NO);
    NSString *tid = ui->_activeTab;
    CrabWebView *web = ActiveBrowserPage(ui);
    Until(^BOOL{ return !web.loading; });
    CHECK([ui->_window makeFirstResponder:web]);
    // Shell input isn't an address draft or a search. Neither a delayed
    // reply nor a rejected resolution may replace what the person sees.
    [web loadHTMLString:@"<title>Working page</title>" baseURL:[NSURL URLWithString:@"https://work.example.test/notes"]];
    Until(^BOOL{ return !web.loading && [web.title isEqual:@"Working page"] && [ui->_address.stringValue isEqual:web.URL.absoluteString]; });
    NSString *before = web.URL.absoluteString;
    CHECK(![ShellTab(@"navigate",window,initial)[@"ok"] boolValue] && !gUiRequest);
    CHECK([ShellRequest(@"navigate",window,tid,@"unfinished words")[@"ok"] boolValue]);
    NSDictionary *query = PendingCommand(@"address");
    CHECK([query[@"input"] isEqual:@"unfinished words"] && [query[@"search"] isEqual:@""]);
    CHECK([ui->_address.stringValue isEqual:before] && !web.addressDraft);
    CompleteCommand(@{@"tab":tid,@"address":@""});
    CHECK([ui->_address.stringValue isEqual:before] && !web.loading && !confirmation);
    CHECK([ShellTab(@"navigate",window,tid)[@"ok"] boolValue]);
    Choose(ui->_window, ^{ CompleteCommand(@{@"tab":tid,@"address":@"about:blank"}); });
    CHECK([ui->_address.stringValue isEqual:before] && [web.URL.absoluteString isEqual:before] && !web.loading);
    CHECK([ShellTab(@"navigate",window,tid)[@"ok"] boolValue]);
    DraftForPage(PageSource(ui,web)).note = @"New attachment";
    CompleteCommand(@{@"tab":tid,@"address":@"about:blank"});
    CHECK([ui->_address.stringValue isEqual:before] && [web.URL.absoluteString isEqual:before] && !web.loading);
    DiscardClips(tid);
    CHECK([ShellTab(@"navigate",window,tid)[@"ok"] boolValue]);
    CHECK([PageString(web,@"history.replaceState({},'', '/revision'); location.pathname") isEqual:@"/revision"]);
    Until(^BOOL{ return [web.URL.path isEqual:@"/revision"]; });
    CompleteCommand(@{@"tab":tid,@"address":@"about:blank"});
    CHECK(!web.loading && [web.URL.path isEqual:@"/revision"]);
    CHECK([ShellTab(@"navigate",window,tid)[@"ok"] boolValue]);
    CompleteCommand(@{@"tab":tid,@"address":@"about:blank"});
    Until(^BOOL{ return !web.loading && [web.URL.absoluteString isEqual:@"about:blank"] && !ui->_address.stringValue.length; });
    ui->_chatInput.stringValue = @"Next question";
    NSNotification *changed = [NSNotification notificationWithName:NSControlTextDidChangeNotification object:ui->_chatInput];
    [ui controlTextDidChange:changed];
    CHECK(ShellMayEdit() && !ui->_chatInput.currentEditor);
    void (^protected)(void) = ^{
        for (NSString *op in @[@"navigate",@"close_tab",@"close_window",@"quit"]) {
            if ([op isEqual:@"navigate"] && ![tid isEqual:ui->_activeTab]) continue;
            NSDictionary *result = ShellTab(op,window,tid);
            CHECK(![result[@"ok"] boolValue] && [result[@"notice"] hasPrefix:@"Browser in use"]);
            CHECK(![result.description containsString:@"Next question"] && ![result.description containsString:@"Unsent note"]);
            CHECK(!gClosed && !ui->_retired && !gUiRequest && !confirmation && gViews[tid] == web);
        }
    };
    protected();
    CHECK(![Shell(@"quit",@"ws_1")[@"ok"] boolValue] && !gClosed);
    SelectTab(ui,initial);
    CHECK(!web.window && [gChatDrafts[tid] isEqual:@"Next question"]);
    protected();
    SelectTab(ui,tid);
    CHECK([ui->_chatInput.stringValue isEqual:@"Next question"]);
    ui->_chatInput.stringValue = @"";
    [ui controlTextDidChange:changed];
    DraftForPage(PageSource(ui,web)).note = @"Unsent note";
    protected();
    SelectTab(ui,initial);
    protected();
    DiscardClips(tid);
    __block NSUInteger replies = 0;
    [web.UIDelegate webView:web runJavaScriptConfirmPanelWithMessage:@"Review me" initiatedByFrame:(id)[TestFrame new]
        completionHandler:^(BOOL accept) { CHECK(!accept); replies++; }];
    protected();
    CHECK(!replies && [ui->_activeTab isEqual:initial]);
    BNKCancelPageRequests(tid);
    CHECK(replies == 1);

    // Closing a named background tab must not briefly select or load it.
    NSView *container = gViews[initial].superview;
    NSResponder *responder = ui->_window.firstResponder;
    NSUInteger intent = ui->_captureIntent;
    NewBrowserTab(ui,nil,YES);
    NSString *lazy = ui->_tabs.lastObject[@"id"];
    CHECK(!gViews[lazy]);
    CHECK([ShellTab(@"move_tab",window,lazy)[@"ok"] boolValue]);
    CHECK(!gViews[lazy] && [ui->_activeTab isEqual:initial] && [ui->_tabs.lastObject[@"id"] isEqual:tid]);
    CHECK([ui->_tabs[ui->_table.selectedRow][@"id"] isEqual:initial] && ui->_captureIntent == intent);
    for (NSString *target in @[lazy,tid]) {
        CHECK([ShellTab(@"close_tab",window,target)[@"ok"] boolValue]);
        CHECK([ui->_activeTab isEqual:initial] && !gViews[target] && !TabForId(ui,target));
        CHECK([[ui->_space[@"recentlyClosed"] lastObject][@"id"] isEqual:target]);
        CHECK(ui->_captureIntent == intent && ui->_window.firstResponder == responder && gViews[initial].superview == container);
    }
    CHECK(![ShellTab(@"close_tab",window,tid)[@"ok"] boolValue] && !NSApp.active);
    [ui splitRight:nil];
    NSString *split = ui->_activeTab;
    SelectTab(ui,initial);
    CHECK(ui->_paneItems.count == 2 && gViews[initial].superview == container);
    CHECK([ui->_window makeFirstResponder:gViews[initial]]);
    responder = ui->_window.firstResponder;
    intent = ui->_captureIntent;
    NSView *otherPane = gViews[split].superview;
    NSRect beforeFrame = container.frame, otherBefore = otherPane.frame;
    Choose(ui->_window, ^{ [ui toggleOtherPanes:nil]; });
    CHECK(ui->_otherPanesHidden && !container.hidden && otherPane.hidden);
    CHECK(NSEqualRects(container.frame,ui->_paneHost.bounds) && gViews[split].superview == otherPane);
    CHECK(!DropOnPane(ui,((CrabPaneView *)otherPane).paneId,nil));
    Choose(ui->_window, ^{ [ui toggleOtherPanes:nil]; });
    CHECK(!otherPane.hidden && NSEqualRects(container.frame,beforeFrame) && NSEqualRects(otherPane.frame,otherBefore));
    CHECK(ui->_window.firstResponder == responder && ui->_captureIntent == intent);
    NewBrowserTab(ui,nil,YES);
    lazy = ui->_tabs.lastObject[@"id"];
    Choose(ui->_window, ^{
        [ui focusLocation:nil];
        NSTextView *editor = (id)ui->_address.currentEditor;
        [editor insertText:@"next 😀 destination" replacementRange:editor.selectedRange];
        editor.selectedRange = NSMakeRange(5,2);
        CrabChooser *choices = ui->_chooser;
        CHECK(choices && choices.mode == ChoiceAddress);
        NSInteger row = choices.table.selectedRow;
        NSEventModifierFlags flags = NSEventModifierFlagCommand | NSEventModifierFlagOption;
        for (NSString *key in @[@"\\",@"s",@"a"]) {
            NSView *target = [key isEqual:@"s"] ? ui->_sidebarView : [key isEqual:@"a"] ? ui->_chatPane : otherPane;
            BOOL hidden = target.hidden;
            for (int i = 0; i < 2; i++) {
                CHECK(TabKey(ui->_window,key,flags) && target.hidden != hidden);
                hidden = target.hidden;
                CHECK(ui->_chooser == choices && choices.table.selectedRow == row && ui->_window.firstResponder == editor);
                CHECK([editor.string isEqual:@"next 😀 destination"] && NSEqualRanges(editor.selectedRange,NSMakeRange(5,2)));
            }
        }
        [editor setMarkedText:@"東京" selectedRange:NSMakeRange(1,0) replacementRange:editor.selectedRange];
        NSRange marked = editor.markedRange;
        BOOL sidebar = ui->_sidebarView.hidden, agent = ui->_chatPane.hidden;
        for (NSString *key in @[@"\\",@"s",@"a"]) TabKey(ui->_window,key,flags);
        CHECK(editor.hasMarkedText && NSEqualRanges(editor.markedRange,marked) && !otherPane.hidden);
        CHECK(ui->_sidebarView.hidden == sidebar && ui->_chatPane.hidden == agent);
        [editor unmarkText];
        [editor doCommandBySelector:@selector(cancelOperation:)];
        if (ui->_address.currentEditor) [editor doCommandBySelector:@selector(cancelOperation:)];
        CHECK([ui->_window makeFirstResponder:responder]);
    });
    intent = ui->_captureIntent;
    CHECK([ShellTab(@"close_tab",window,split)[@"ok"] boolValue]);
    CHECK(ui->_paneItems.count == 1 && ui->_paneViews.count == 1 && [ui->_layout[@"kind"] isEqual:@"pane"]);
    CHECK(!gViews[lazy] && [ui->_activeTab isEqual:initial] && gViews[initial].superview == container);
    CHECK(!((CrabPaneView *)container).dropOverlay.layer.borderWidth && ui->_window.firstResponder == responder && ui->_captureIntent == intent);
    CHECK([ShellTab(@"close_tab",window,lazy)[@"ok"] boolValue]);
    puts("Shell tabs: preserved drafts, attachments, pending reviews, lazy tabs and the current pane.");
}

static void TestTabMenu(CrabWindowController *ui) {
    NSWindow *window = ui->_window, *other = WindowWithID(@"ws_1")->_window;
    NSString *initial = ui->_activeTab;
    CrabWebView *web = ActiveBrowserPage(ui);
    NSView *container = web.superview;
    NewBrowserTab(ui,nil,YES);
    NSMutableDictionary *target = ui->_tabs.lastObject;
    NSString *tid = target[@"id"];
    NSMenuItem *pin = TabMenuItem(ui,@selector(togglePinTab:)), *rename = TabMenuItem(ui,@selector(renameTab:));
    NSMenuItem *close = TabMenuItem(ui,@selector(closeTab:)), *share = TabMenuItem(ui,@selector(shareTabWithAgent:));
    void (^act)(NSMenuItem *) = ^(NSMenuItem *item) {
        CHECK([NSApp sendAction:item.action to:item.target from:item]);
    };
    Choose(window,^{
        [ui focusLocation:nil];
        NSTextView *editor = (id)ui->_address.currentEditor;
        [editor setMarkedText:@"東京" selectedRange:NSMakeRange(1,0) replacementRange:editor.selectedRange];
        NSRange marked = editor.markedRange, selection = editor.selectedRange;
        NSUInteger intent = ui->_captureIntent;
        InspectTabMenu(ui,TabIndex(ui,tid));
        [ui menuDidClose:ui->_tabMenu];
        CHECK(!gViews[tid] && ui->_captureIntent == intent && [ui->_activeTab isEqual:initial]);
        CHECK(editor == window.firstResponder && editor.hasMarkedText && NSEqualRanges(editor.markedRange,marked));
        CHECK(NSEqualRanges(editor.selectedRange,selection) && !confirmation && !gUiRequest);
        CHECK(!close.enabled && !pin.enabled && !rename.enabled && !ui->_moveToWindow.enabled);
        act(close);
        CHECK(TabForId(ui,tid) == target);
        [editor unmarkText];
        [editor doCommandBySelector:@selector(cancelOperation:)];
        CHECK(!ui->_chooser && !web.addressDraft);
        [ui showFind:nil];
        editor = (id)ui->_findField.currentEditor;
        editor.string = @"Find this passage";
        editor.selectedRange = NSMakeRange(5,4);
        InspectTabMenu(ui,TabIndex(ui,tid));
        CHECK(pin.enabled && [pin.title isEqual:@"Pin Tab"] && rename.enabled && close.enabled);
        CHECK(share.hidden && !TabMenuItem(ui,@selector(toggleMute:)).enabled);
        CHECK(!ui->_findBar.hidden && [editor.string isEqual:@"Find this passage"] && window.firstResponder == editor);
        CHECK(NSEqualRanges(editor.selectedRange,NSMakeRange(5,4)));
        [ui closeFind:nil];
    });
    Choose(other,^{ act(close); act(pin); act(rename); });
    CHECK(TabForId(ui,tid) == target && ![target[@"pinned"] boolValue] && !confirmation);
    Choose(window,^{
        // A reordered row keeps its identity. No menu action may silently
        // fall back to the selected page, including after the target closes.
        [ui menuWillOpen:ui->_tabMenu];
        NSInteger clicked = TabIndex(ui,tid);
        ReorderTab(ui,TabIndex(ui,tid),0);
        InspectTabMenu(ui,clicked);
        [ui menuDidClose:ui->_tabMenu];
        act(pin);
        CHECK([target[@"pinned"] boolValue] && ![TabForId(ui,initial)[@"pinned"] boolValue]);
        CHECK(!gViews[tid] && [ui->_activeTab isEqual:initial] && [ui->_tabs[ui->_table.selectedRow][@"id"] isEqual:initial]);
        // View → Pin Tab and keyboard equivalents still act on the selection.
        NSMenuItem *mainPin = nil;
        for (NSMenuItem *section in NSApp.mainMenu.itemArray)
            for (NSMenuItem *item in section.submenu.itemArray)
                if (item.action == @selector(togglePinTab:)) mainPin = item;
        CHECK(mainPin.target == ui && [ui validateMenuItem:mainPin]);
        act(mainPin);
        CHECK([target[@"pinned"] boolValue] && [TabForId(ui,initial)[@"pinned"] boolValue]);
        act(mainPin);
        CHECK(![TabForId(ui,initial)[@"pinned"] boolValue]);
        InspectTabMenu(ui,0);
        CHECK([pin.title isEqual:@"Unpin Tab"]);
        [ui windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:window]];
        act(close);
        CHECK(TabForId(ui,tid) == target);
        InspectTabMenu(ui,0);
        act(rename);
    });
    CHECK(confirmation && [confirmation.messageText isEqual:@"Rename Tab"]);
    ((CrabNameField *)confirmation.window.initialFirstResponder).stringValue = @"Read later";
    AnswerPicker(window,NSAlertFirstButtonReturn);
    CHECK([target[@"title"] isEqual:@"Read later"] && !gViews[tid] && [ui->_activeTab isEqual:initial]);
    Choose(window,^{
        CHECK([window makeFirstResponder:web]);
        NSResponder *responder = window.firstResponder;
        NSUInteger intent = ui->_captureIntent;
        InspectTabMenu(ui,0);
        act(close);
        act(close);
        CHECK(!gViews[tid] && !TabForId(ui,tid) && TabForId(ui,initial));
        CHECK([ui->_space[@"recentlyClosed"] lastObject] == target && ui->_captureIntent == intent);
        CHECK([ui->_activeTab isEqual:initial] && web.superview == container && window.firstResponder == responder);
        InspectTabMenu(ui,ui->_tabs.count+1);
        CHECK(!close.enabled && !pin.enabled);
        InspectTabMenu(ui,TabIndex(ui,initial));
        CHECK([pin.title isEqual:@"Pin Tab"] && close.enabled && !share.hidden);
        NewBrowserTab(ui,nil,YES);
        NSString *side = ui->_tabs.lastObject[@"id"];
        NSMenuItem *split = TabMenuItem(ui,@selector(splitRight:));
        InspectTabMenu(ui,TabIndex(ui,side));
        CHECK(split.enabled && !split.hidden && [split.title isEqual:@"Show Tab on Right"]);
        NSUInteger count = ui->_tabs.count;
        act(split);
        CHECK(ui->_tabs.count == count && ui->_paneItems.count == 2 && gViews[side].window == window);
        CHECK(NSMinX(gViews[side].superview.frame) > NSMaxX(container.frame));
        CHECK([ui->_activeTab isEqual:initial] && web.superview == container && window.firstResponder == responder);
        InspectTabMenu(ui,TabIndex(ui,side));
        CHECK(split.hidden);
        act(TabMenuItem(ui,@selector(showTab:)));
        CHECK([ui->_activeTab isEqual:side] && web.window == window);
        act(close);
        CHECK(TabForId(ui,side));
        InspectTabMenu(ui,TabIndex(ui,side));
        CHECK([split.title isEqual:@"Split Right"] && !split.hidden);
        act(close);
        CHECK([ui->_activeTab isEqual:initial] && !gViews[side] && ui->_paneItems.count == 1);
    });
    // Reuse a detached live view instead of cloning a URL. The view holds
    // a real edited field and keeps it across both placements and a move.
    Choose(window,^{ [ui newTab:nil]; });
    NSString *live = ui->_activeTab;
    CrabWebView *page = ActiveBrowserPage(ui);
    [page loadHTMLString:@"<input id='edit'>" baseURL:[NSURL URLWithString:@"https://form.example.test/work"]];
    Until(^BOOL{ return !page.loading && [page.URL.path isEqual:@"/work"]; });
    CHECK([PageString(page,@"edit.value='Still writing'") isEqual:@"Still writing"]);
    SelectTab(ui,initial);
    BOOL hidden = ui->_chatPane.hidden;
    ui->_chatPane.hidden = NO;
    CHECK(!page.window && [window makeFirstResponder:ui->_chatInput]);
    NSTextView *chat = (id)ui->_chatInput.currentEditor;
    [chat insertText:@"Check this later" replacementRange:chat.selectedRange];
    chat.selectedRange = NSMakeRange(6,4);
    NSMenuItem *mute = TabMenuItem(ui,@selector(toggleMute:));
    for (NSNumber *paused in @[@YES, @NO]) {
        Choose(window,^{
            InspectTabMenu(ui,TabIndex(ui,live));
            CHECK(mute.enabled && [mute.title isEqual:MediaCommand(page)]);
            act(mute);
        });
        Until(^BOOL{ return !page.changingPlayback; });
        CHECK(page.muted == paused.boolValue && !web.muted && !page.window && [ui->_activeTab isEqual:initial]);
        CHECK(chat == window.firstResponder && [chat.string isEqual:@"Check this later"]);
        CHECK(NSEqualRanges(chat.selectedRange,NSMakeRange(6,4)) && [gChatDrafts[initial] isEqual:chat.string]);
    }
    [chat insertText:@"" replacementRange:NSMakeRange(0,chat.string.length)];
    CHECK([window makeFirstResponder:web]);
    ui->_chatPane.hidden = hidden;
    Choose(window,^{
        NSResponder *responder = window.firstResponder;
        InspectTabMenu(ui,TabIndex(ui,live));
        NSMenuItem *below = TabMenuItem(ui,@selector(splitDown:));
        CHECK([below.title isEqual:@"Show Tab Below"] && !below.hidden && below.enabled);
        act(below);
        CHECK(!ui->_paneHost.isFlipped && page.window == window && gViews[live] == page);
        CHECK(NSMaxY(page.superview.frame) < NSMinY(container.frame));
        BOOL resized = NO;
        ui->_layout = ResizeLayoutNode(ui->_layout,ui->_activePane,0.75,&resized);
        LayoutPanes(ui);
        CHECK(resized && fabs(NSHeight(container.frame)-3*NSHeight(page.superview.frame)) < 1);
        CHECK([ui->_activeTab isEqual:initial] && window.firstResponder == responder);
        InspectTabMenu(ui,TabIndex(ui,live));
        NSMenuItem *move = ui->_moveToWindow.submenu.itemArray.lastObject;
        CHECK(ui->_moveToWindow.enabled && [move.representedObject isEqual:@"ws_1"]);
        minimized = other;
        act(move);
        minimized = nil;
        CHECK(page.window == window && [ui->_activeTab isEqual:initial]);
        expectedHandoff = other;
        act(move);
        CHECK(!expectedHandoff && page.window == other && gViews[live] == page);
        CHECK(ui->_paneItems.count == 1 && web.superview == container && [ui->_activeTab isEqual:initial]);
    });
    CHECK([PageString(page,@"edit.value") isEqual:@"Still writing"]);
    CrabWindowController *destination = WindowWithID(@"ws_1");
    CHECK([destination->_activeTab isEqual:live] && MoveBrowserTab(destination,live,ui,nil,-1));
    CHECK(page.window == window && [ui->_activeTab isEqual:live] && [PageString(page,@"edit.value") isEqual:@"Still writing"]);
    Choose(window,^{ [ui closeTab:nil]; });
    CHECK([ui->_activeTab isEqual:initial] && !gViews[live]);
    CHECK(!NSApp.active && !gUiRequest && !confirmation);
    puts("Tab menu: IME, Find, chat drafts, pin, rename, close, playback, pane placement, move and stale targets passed.");
}

// Ask the installed AppKit menu to resolve the shortcut. Never post an
// event to the system or bring a test window on screen.
static BOOL TabKey(NSWindow *window, NSString *key, NSEventModifierFlags flags) {
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
        characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:[key isEqual:@"\t"] || [key isEqual:@"\x19"] ? 48 : 0];
    return [NSApp.mainMenu performKeyEquivalent:event];
}

static void TestTabKeys(CrabWindowController *ui) {
    NSWindow *window = ui->_window;
    CrabWindowController *other = WindowWithID(@"ws_1");
    NSString *initial = ui->_activeTab, *peer = other->_activeTab;
    CrabWebView *original = ActiveBrowserPage(ui);
    CHECK(ui->_tabs.count == 1 && other != ui && FrontWindow() == ui);
    NSEventModifierFlags command = NSEventModifierFlagCommand, control = NSEventModifierFlagControl;
    // A new foreground tab covers the page you were reading. Closing
    // it should bring back that live page, even with a later unread tab.
    NewBrowserTab(ui,nil,NO);
    NSString *reading = ui->_activeTab;
    CrabWebView *page = ActiveBrowserPage(ui);
    [page loadHTMLString:@"<input id='draft'>" baseURL:[NSURL URLWithString:@"https://read.example.test/article"]];
    Until(^BOOL{ return !page.loading && [page.URL.path isEqual:@"/article"]; });
    CHECK([PageString(page,@"draft.value='Notes 1'") isEqual:@"Notes 1"]);
    NewBrowserTab(ui,nil,NO);
    NSString *transient = ui->_activeTab;
    NewBrowserTab(ui,nil,YES);
    NSString *unread = ui->_tabs.lastObject[@"id"];
    Choose(window,^{
        CHECK([window makeFirstResponder:ActiveBrowserPage(ui)]);
        CHECK(TabKey(window,@"w",command));
        CHECK(!gViews[transient] && !gViews[unread] && [ui->_activeTab isEqual:reading] && page.window == window);
        CHECK(window.firstResponder == page);
        CHECK(TabKey(window,@"T",command|NSEventModifierFlagShift) && [ui->_activeTab isEqual:transient]);
        CHECK(window.firstResponder == gViews[transient] && !gViews[unread]);
        CHECK(TabKey(window,@"w",command) && window.firstResponder == page);
        NSMutableSet *shortcuts = [NSMutableSet set];
        for (NSDictionary *row in ChoiceRows(ui,ChoiceCommands)) {
            NSMenuItem *item = row[@"item"];
            if (item.action == @selector(previousTab:) || item.action == @selector(nextTab:)) {
                CHECK([row[@"enabled"] boolValue]);
                [shortcuts addObject:row[@"hint"]];
            }
        }
        CHECK(shortcuts.count == 2 && [shortcuts containsObject:@"⌃⇥"] && [shortcuts containsObject:@"⌃⇧⇥"]);
        CHECK(TabKey(window,@"\t",control));
        CHECK([ui->_activeTab isEqual:unread] && gViews[unread].window == window && ui->_table.selectedRow == 2);
        CHECK(TabKey(window,@"\t",control) && [ui->_activeTab isEqual:initial]);
        CHECK(TabKey(window,@"\x19",control|NSEventModifierFlagShift) && [ui->_activeTab isEqual:unread]);
        CHECK(TabKey(window,@"2",command) && [ui->_activeTab isEqual:reading]);
        CHECK(TabKey(window,@"9",command) && [ui->_activeTab isEqual:unread]);
        CHECK(TabKey(window,@"1",command) && [ui->_activeTab isEqual:initial]);
        TabKey(window,@"8",command);
        CHECK([other->_activeTab isEqual:peer] && !gUiRequest && !confirmation);
        [ui focusLocation:nil];
        NSTextView *editor = (id)ui->_address.currentEditor;
        [editor insertText:@"next 😀 destination" replacementRange:editor.selectedRange];
        editor.selectedRange = NSMakeRange(5,2);
        CHECK(ui->_chooser && TabKey(window,@"2",command));
        CHECK(!ui->_chooser && !ui->_address.currentEditor && [ui->_activeTab isEqual:reading]);
        CHECK([original.addressDraft isEqual:@"next 😀 destination"] && NSEqualRanges(original.addressSelection,NSMakeRange(5,2)));
        CHECK(window.firstResponder == page && [ui->_address.stringValue isEqual:page.URL.absoluteString]);
    });
    CHECK([PageString(page,@"draft.value") isEqual:@"Notes 1"]);
    Choose(window,^{
        CHECK(TabKey(window,@"1",command));
        [ui->_resumeAddress performClick:nil];
        NSTextView *editor = (id)ui->_address.currentEditor;
        CHECK([editor.string isEqual:@"next 😀 destination"] && NSEqualRanges(editor.selectedRange,NSMakeRange(5,2)));
        [editor setMarkedText:@"東京" selectedRange:NSMakeRange(1,0) replacementRange:editor.selectedRange];
        NSRange mark = editor.markedRange, selection = editor.selectedRange;
        for (NSMenuItem *menu in NSApp.mainMenu.itemArray) for (NSMenuItem *item in menu.submenu.itemArray) {
            if (item.action == @selector(newWindow:) || item.action == @selector(closeWindow:) ||
                item.action == @selector(reopenWindow:)) CHECK(![ui validateMenuItem:item]);
        }
        for (NSString *key in @[@"2",@"w",@"t",@"k"]) TabKey(window,key,command);
        for (NSString *key in @[@"T",@"O"]) TabKey(window,key,command|NSEventModifierFlagShift);
        TabKey(window,@"\t",control);
        CHECK(ui->_tabs.count == 3 && [ui->_activeTab isEqual:initial] && !ui->_chooser);
        CHECK(window.firstResponder == editor && editor.hasMarkedText && NSEqualRanges(mark,editor.markedRange));
        CHECK(NSEqualRanges(selection,editor.selectedRange) && !gUiRequest && !confirmation);
        [editor unmarkText];
        [editor doCommandBySelector:@selector(cancelOperation:)];
        CHECK(!ui->_address.currentEditor && !original.addressDraft);
    });
    Choose(other->_window,^{
        TabKey(other->_window,@"2",command);
        TabKey(other->_window,@"\t",control);
        CHECK([ui->_activeTab isEqual:initial] && [other->_activeTab isEqual:peer]);
    });
    BOOL hidden = ui->_chatPane.hidden;
    ui->_chatPane.hidden = NO;
    Choose(window,^{
        CHECK([window makeFirstResponder:ui->_chatInput]);
        NSTextView *chat = (id)ui->_chatInput.currentEditor;
        // Switch directly from the field editor. WebKit takes focus before
        // the person deliberately returns to each tab's draft.
        NSArray<NSString *> *drafts = @[@"First 🚲: we need a bicycle ticket and an accessible cabin.",
                                        @"Second trip: how long does the harbour crossing take?"];
        for (NSUInteger turn = 0; turn < 4; turn++) {
            NSUInteger index = turn % 2;
            NSString *draft = drafts[index];
            NSRange range = [draft rangeOfString:index ? @"harbour" : @"🚲"];
            if (turn < 2) {
                [chat insertText:draft replacementRange:chat.selectedRange];
                chat.selectedRange = range;
            } else {
                CHECK([chat.string isEqual:draft] && NSEqualRanges(chat.selectedRange,range));
                [chat insertText:@"" replacementRange:NSMakeRange(0,chat.string.length)];
            }
            CHECK(TabKey(window,index ? @"1" : @"9",command));
            CHECK([ui->_activeTab isEqual:index ? initial : unread] && window.firstResponder == ActiveBrowserPage(ui));
            CHECK([window makeFirstResponder:ui->_chatInput]);
            chat = (id)ui->_chatInput.currentEditor;
        }
        [chat insertText:@"Before switching" replacementRange:chat.selectedRange];
        minimized = window;
        TabKey(window,@"2",command);
        minimized = nil;
        CHECK([ui->_activeTab isEqual:initial] && chat == window.firstResponder && [chat.string isEqual:@"Before switching"]);
        CHECK(TabKey(window,@"2",command) && [ui->_activeTab isEqual:reading]);
        CHECK(window.firstResponder == page && !ui->_chatInput.stringValue.length && [gChatDrafts[initial] isEqual:@"Before switching"]);
        [ui showFind:nil];
        ui->_findField.stringValue = @"Notes";
        CHECK(TabKey(window,@"1",command) && [ui->_chatInput.stringValue isEqual:@"Before switching"]);
        CHECK(ui->_findBar.hidden && [page.findQuery isEqual:@"Notes"] && window.firstResponder == original);
        ui->_chatInput.stringValue = @"";
        [ui controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:ui->_chatInput]];
        CHECK(TabKey(window,@"2",command) && [ui->_activeTab isEqual:reading]);
        CHECK(TabKey(window,@"w",command) && [ui->_activeTab isEqual:unread]);
        CHECK(TabKey(window,@"w",command) && [ui->_activeTab isEqual:initial]);
        CHECK(ui->_tabs.count == 1 && !gViews[reading] && !gViews[unread] && original.window == window);
        // Leave a second pane and a lazy tab as the only alternatives.
        [ui splitRight:nil];
        NewBrowserTab(ui,nil,YES);
        NSString *lazy = ui->_tabs.lastObject[@"id"];
        CHECK(ui->_paneItems.count == 2 && !gViews[lazy]);
        CHECK(TabKey(window,@"w",command) && [ui->_activeTab isEqual:initial]);
        CHECK(ui->_paneItems.count == 1 && !gViews[lazy] && original.window == window);
        CHECK(CloseBrowserTab(ui,lazy) && ui->_tabs.count == 1);
    });
    ui->_chatPane.hidden = hidden;
    CHECK(!NSApp.active && !gUiRequest && !confirmation);
    puts("Tab keys: sidebar order, wraparound, numbered tabs, close, IME, address draft, live page and window ownership passed.");
}

// Round-trip the actual ranked menu or tabs through Blood. Neither target
// objects nor handles to WebKit, windows or controls leave AppKit.
static void RankInFixture(CrabWindowController *ui, NSTask *fixture) {
    RankChoices(ui);
    NSDictionary *message = PendingCommand(@"suggestions");
    for (NSDictionary *row in message[@"rows"]) CHECK(!row[@"item"] && !row[@"tab"] && !row[@"url"]);
    SendLine(fixture.standardInput,message);
    CompleteCommand(ReceiveLine(fixture.standardOutput,[NSMutableData data],NULL));
}

static void TestChooserFocus(CrabWindowController *ui) {
    NSWindow *window = ui->_window;
    NSRect originalFrame = window.frame;
    NSNotification *resize = [NSNotification notificationWithName:NSWindowDidResizeNotification object:window];
    NSString *initial = ui->_activeTab;
    CrabWebView *page = ActiveBrowserPage(ui);
    CHECK(ui->_tabs.count == 1 && !gUiRequest && !ui->_chooser && !confirmation);
    NSEventModifierFlags command = NSEventModifierFlagCommand, shift = NSEventModifierFlagShift;
    NSTask *fixture = [NSTask new];
    fixture.executableURL = [NSURL fileURLWithPath:@"fixture"];
    fixture.arguments = @[@"suggestions"];
    fixture.standardInput = [NSPipe pipe];
    fixture.standardOutput = [NSPipe pipe];
    CHECK([fixture launchAndReturnError:nil]);
    NewBrowserTab(ui,nil,YES);
    NSMutableDictionary *target = ui->_tabs.lastObject;
    target[@"title"] = @"Café notes";
    target[@"renamed"] = @YES;
    NSString *address = @"an 😀 address";
    NSRange selection = NSMakeRange(3,2);
    Choose(window,^{
        CHECK(TabKey(window,@"l",command));
        NSTextView *editor = (id)ui->_address.currentEditor;
        [editor insertText:address replacementRange:editor.selectedRange];
        editor.selectedRange = selection;
        CHECK(ui->_chooser.mode == ChoiceAddress && TabKey(window,@"k",command));
        CrabChooser *commands = ui->_chooser;
        CHECK(commands.mode == ChoiceCommands && commands.input.currentEditor == window.firstResponder);
        CHECK([page.addressDraft isEqual:address] && !ui->_address.currentEditor);
        RankInFixture(ui,fixture);
        CHECK(commands.results.count && commands.table.selectedRow == 0);
        [commands.input.currentEditor doCommandBySelector:@selector(moveUp:)];
        NSPoint origin = commands.scroll.contentView.bounds.origin;
        [ui windowDidResize:resize];
        CHECK(origin.y > 0 && NSEqualPoints(origin,commands.scroll.contentView.bounds.origin));
        [commands.input.currentEditor doCommandBySelector:@selector(cancelOperation:)];
        CHECK(!ui->_chooser && ui->_address.currentEditor == window.firstResponder);
        CHECK([ui->_address.stringValue isEqual:address] && NSEqualRanges(ui->_address.currentEditor.selectedRange,selection));

        CHECK(TabKey(window,@"k",command) && TabKey(window,@"O",command|shift));
        CrabChooser *tabs = ui->_chooser;
        CHECK(tabs.mode == ChoiceTabs && tabs.input.currentEditor == window.firstResponder);
        CHECK(![commands handle:@selector(cancelOperation:)] && ui->_chooser == tabs);
        NSTextView *search = (id)tabs.input.currentEditor;
        [search setMarkedText:@"日本" selectedRange:NSMakeRange(1,0) replacementRange:search.selectedRange];
        NSRange mark = search.markedRange;
        [ui windowDidResize:resize];
        for (NSString *selector in @[@"moveDown:",@"insertNewline:",@"cancelOperation:"]) {
            CHECK(![tabs control:tabs.input textView:search doCommandBySelector:NSSelectorFromString(selector)]);
            CHECK(ui->_chooser == tabs && search.hasMarkedText && NSEqualRanges(mark,search.markedRange));
        }
        RankChoices(ui);
        CHECK(!gUiRequest && tabs.pending);
        [ui windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:window]];
        CHECK(ui->_chooser == tabs && search == window.firstResponder && search.hasMarkedText && NSEqualRanges(mark,search.markedRange));
        [search unmarkText];
        [search doCommandBySelector:@selector(cancelOperation:)];
        CHECK(!ui->_chooser && window.firstResponder == ui->_address.currentEditor);
        CHECK([ui->_address.stringValue isEqual:address] && NSEqualRanges(ui->_address.currentEditor.selectedRange,selection));
        [ui->_address.currentEditor doCommandBySelector:@selector(cancelOperation:)];
        CHECK(!page.addressDraft && window.firstResponder == page);

        [ui showFind:nil];
        NSTextView *find = (id)ui->_findField.currentEditor;
        [find insertText:@"an 😀 query" replacementRange:find.selectedRange];
        find.selectedRange = selection;
        CHECK(TabKey(window,@"k",command) && ui->_chooser && TabKey(window,@"k",command));
        CHECK(!ui->_chooser && ui->_findField.currentEditor == window.firstResponder);
        CHECK([ui->_findField.stringValue isEqual:@"an 😀 query"] && NSEqualRanges(ui->_findField.currentEditor.selectedRange,selection));
        [ui closeFind:nil];
    });
    BOOL hidden = ui->_chatPane.hidden;
    ui->_chatPane.hidden = NO;
    Choose(window,^{
        CHECK([window makeFirstResponder:ui->_chatInput]);
        NSTextView *chat = (id)ui->_chatInput.currentEditor;
        [chat insertText:@"an 😀 unsent reply" replacementRange:chat.selectedRange];
        chat.selectedRange = selection;
        CHECK(TabKey(window,@"O",command|shift));
        CrabChooser *tabs = ui->_chooser;
        RankInFixture(ui,fixture);
        CHECK(tabs.results.count == 2 && !gViews[target[@"id"]]);
        [tabs.input.currentEditor doCommandBySelector:@selector(cancelOperation:)];
        CHECK(!ui->_chooser && window.firstResponder == ui->_chatInput.currentEditor);
        CHECK([ui->_chatInput.stringValue isEqual:@"an 😀 unsent reply"] && NSEqualRanges(ui->_chatInput.currentEditor.selectedRange,selection));
        [ui->_chatInput.currentEditor selectAll:nil];
        [ui->_chatInput.currentEditor delete:nil];
        CHECK([window makeFirstResponder:page] && !ui->_chatInput.stringValue.length);

        // A click outside the palette belongs to the clicked control. A
        // late action or ranking must leave the new editor untouched.
        CHECK(TabKey(window,@"k",command));
        CrabChooser *old = ui->_chooser;
        RankChoices(ui);
        PendingCommand(@"suggestions");
        [ui windowDidResize:resize];
        CHECK(!old.pending && gUiRequest);
        CHECK([window makeFirstResponder:ui->_chatInput]);
        NSTextView *typing = (id)ui->_chatInput.currentEditor;
        NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(-1,-1)
            modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
            context:nil eventNumber:1 clickCount:1 pressure:1];
        CHECK(!ChooserContainsClick(ui,click) && !ui->_chooser && typing == window.firstResponder);
        CompleteCommand(@{@"order":@[@0]});
        [old relayout];
        [old accept:old.input];
        CHECK(!ui->_chooser && typing == window.firstResponder && !gUiRequest);

        // A menu title can change between ranking and Return. The person
        // never selected the inverse command.
        CHECK([window makeFirstResponder:page]);
        NSMutableDictionary *row = (id)TabForId(ui,initial);
        BOOL pinned = [row[@"pinned"] boolValue];
        CHECK(TabKey(window,@"k",command));
        CrabChooser *palette = ui->_chooser;
        NSTextView *query = (id)palette.input.currentEditor;
        [query insertText:pinned ? @"Unpin Tab" : @"Pin Tab" replacementRange:query.selectedRange];
        RankInFixture(ui,fixture);
        CHECK([palette.results.firstObject[@"item"] action] == @selector(togglePinTab:));
        row[@"pinned"] = @(!pinned);
        [query doCommandBySelector:@selector(insertNewline:)];
        CHECK([row[@"pinned"] boolValue] != pinned && ui->_chooser == palette && query == window.firstResponder);
        row[@"pinned"] = @(pinned);
        [query doCommandBySelector:@selector(cancelOperation:)];
        CHECK(window.firstResponder == page);

        // An exact match ranks above the prefix match, regardless of tab order.
        NSString *title = row[@"title"];
        NSNumber *renamed = row[@"renamed"];
        row[@"title"] = @"Café";
        row[@"renamed"] = @YES;
        CHECK(TabKey(window,@"O",command|shift));
        tabs = ui->_chooser;
        row[@"title"] = title;
        row[@"renamed"] = renamed;
        NSTextView *search = (id)tabs.input.currentEditor;
        [search insertText:@"CAFE" replacementRange:search.selectedRange];
        RankInFixture(ui,fixture);
        CHECK(tabs.results.count == 2 && [tabs.results[0][@"tab"] isEqual:initial] && !gViews[target[@"id"]]);
        [search doCommandBySelector:@selector(moveDown:)];
        CHECK(tabs.table.selectedRow == 1 && [tabs.results[1][@"tab"] isEqual:target[@"id"]]);
        [window setContentSize:NSMakeSize(900,520)];
        [ui windowDidResize:resize];
        CHECK(ui->_chooser == tabs && !tabs.pending && !gUiRequest && tabs.table.selectedRow == 1);
        CHECK(search == window.firstResponder && [search.string isEqual:@"CAFE"]);
        CHECK(fabs(NSMidX(tabs.frame)-450) <= 1 && NSContainsRect(window.contentView.bounds,tabs.frame));
        minimized = window;
        [tabs accept:tabs.input];
        minimized = nil;
        CHECK(!gViews[target[@"id"]] && search == window.firstResponder);
        [search doCommandBySelector:@selector(insertNewline:)];
        CHECK(!ui->_chooser && [ui->_activeTab isEqual:target[@"id"]] && window.firstResponder == ActiveBrowserPage(ui));
        [window setFrame:originalFrame display:NO];
        [ui windowDidResize:resize];
        CHECK(!ui->_chooser && !gUiRequest);
        CHECK(TabKey(window,@"k",command));
        palette = ui->_chooser;
        query = (id)palette.input.currentEditor;
        [query insertText:@"Show Previous Tab" replacementRange:query.selectedRange];
        RankInFixture(ui,fixture);
        CHECK([palette.results.firstObject[@"item"] action] == @selector(previousTab:));
        [query doCommandBySelector:@selector(insertNewline:)];
        CHECK(!ui->_chooser && [ui->_activeTab isEqual:initial] && window.firstResponder == page);
        CHECK(TabKey(window,@"k",command));
        palette = ui->_chooser;
        query = (id)palette.input.currentEditor;
        [query insertText:@"Show Next Tab" replacementRange:query.selectedRange];
        RankInFixture(ui,fixture);
        CHECK([palette.results.firstObject[@"item"] action] == @selector(nextTab:));
        [query doCommandBySelector:@selector(insertNewline:)];
        CHECK(!ui->_chooser && [ui->_activeTab isEqual:target[@"id"]]);
        CHECK(TabKey(window,@"w",command) && [ui->_activeTab isEqual:initial] && window.firstResponder == page);
    });
    ui->_chatPane.hidden = hidden;
    [[fixture.standardInput fileHandleForWriting] closeFile];
    Until(^BOOL{ return !fixture.running; });
    CHECK(!fixture.terminationStatus && !gUiRequest && !NSApp.active && !confirmation);
    puts("Chooser: Blood ranking, tab search, command palette, address, Find, chat, selection and composition passed.");
}

// Send a real key directly to this offscreen WebKit responder. The
// browser window and the desktop never receive a system keyboard event.
static void TypeOnPage(CrabWebView *page) {
    NSWindow *window = page.window;
    Choose(window, ^{
        CHECK([window makeFirstResponder:page]);
        for (int up = 0; up < 2; up++) {
            NSEvent *event = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint
                modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
                context:nil characters:@"a" charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:0];
            if (up) [page keyUp:event]; else [page keyDown:event];
        }
    });
}

static void TestWebsiteEdits(CrabWindowController *ui) {
    NSWindow *window = ui->_window;
    NSString *initial = ui->_activeTab;
    NewBrowserTab(ui,nil,NO);
    NSString *tid = ui->_activeTab;
    CrabWebView *page = ActiveBrowserPage(ui);
    NSURL *url = [NSURL URLWithString:@"https://edit.example.test/form"];
    [page loadHTMLString:@"<title>Form</title><form id='notes'><textarea id='memo'></textarea></form>"
        "<form id='letter'><input id='subject'></form><input type=search id='findme'>"
        "<input type=password id='login'><input autocomplete='one-time-code' id='otp'>"
        "<form><input id='username'><input type=password></form>" baseURL:url];
    Until(^BOOL{ return !page.loading && [page.title isEqual:@"Form"] && BNKMainDocument(tid); });
    CHECK(!ClosingWork(ui,tid));
    CHECK([PageString(page,@"memo.focus(); memo.dispatchEvent(new KeyboardEvent('keydown',{bubbles:true}));"
        "memo.dispatchEvent(new InputEvent('input',{bubbles:true})); document.execCommand('insertText',false,'Site text');memo.value")
        isEqual:@"Site text"]);
    for (NSString *field in @[@"findme",@"login",@"otp",@"username"]) {
        PageString(page,[field stringByAppendingString:@".focus();'ready'"]);
        TypeOnPage(page);
        Until(^BOOL{ return [PageString(page,@"String(document.activeElement.value.length)") isEqual:@"1"]; });
        CHECK(!ClosingWork(ui,tid));
    }
    PageString(page,@"memo.focus();memo.setSelectionRange(9,9);'ready'");
    TypeOnPage(page);
    Until(^BOOL{ return [PageString(page,@"memo.value") isEqual:@"Site texta"]; });
    CHECK(!confirmation && ClosingWork(ui,tid) && !CanReplaceTabWithoutReview(ui,tid) && LibraryOpensInBackground(ui));
    CHECK([PageString(page,@"notes.onsubmit=e=>e.preventDefault();notes.requestSubmit();"
        "notes.dispatchEvent(new Event('reset',{bubbles:true}));notes.onreset=e=>e.preventDefault();notes.reset();memo.value")
        isEqual:@"Site texta"]);
    CHECK(BNKEditedDocuments(tid).count == 1 && !confirmation);
    CHECK(![Shell(@"quit",ui->_windowId)[@"ok"] boolValue] && !confirmation && !gClosed);
    Choose(window, ^{ [ui reload:nil]; });
    CHECK([confirmation.buttons.firstObject.title isEqual:@"Stay"] &&
        [confirmation.buttons.lastObject.title isEqual:@"Reload"] && !confirmation.buttons.lastObject.keyEquivalent.length);
    AnswerPicker(window,NSAlertFirstButtonReturn);
    CHECK(!page.loading && !confirmation && [PageString(page,@"memo.value") isEqual:@"Site texta"]);
    Choose(window, ^{ [ui reloadFromOrigin:nil]; });
    CHECK(confirmation && ![confirmation.informativeText containsString:@"Site text"]);
    NSWindow *other = WindowWithID(@"ws_1")->_window;
    CHECK(other != window);
    FinishPicker(window,other);
    CHECK(!page.loading && !confirmation && BNKEditedDocuments(tid));
    Choose(window, ^{
        [ui focusLocation:nil];
        ui->_address.stringValue = @"an unfinished address";
        ui->_addressEdited = YES;
        [ui navigate:nil];
        CHECK([PendingCommand(@"address")[@"input"] isEqual:@"an unfinished address"]);
        CompleteCommand(@{@"tab":tid,@"address":@"about:blank"});
    });
    CHECK(confirmation && ![confirmation.informativeText containsString:@"unfinished address"]);
    AnswerPicker(window,NSAlertFirstButtonReturn);
    CHECK([ui->_address.stringValue isEqual:@"an unfinished address"] && !page.loading);
    Choose(window, ^{ [ui->_address.currentEditor doCommandBySelector:@selector(cancelOperation:)]; });
    CHECK(!page.addressDraft && !ui->_address.currentEditor);
    PageString(page,@"subject.focus();'ready'");
    TypeOnPage(page);
    Until(^BOOL{ return [PageString(page,@"subject.value") isEqual:@"a"]; });
    NSDictionary *both = BNKEditedDocuments(tid);
    PageString(page,@"letter.reset();'ok'");
    Until(^BOOL{ return ![both isEqual:BNKEditedDocuments(tid)]; });
    CHECK(BNKEditedDocuments(tid) && [PageString(page,@"memo.value") isEqual:@"Site texta"]);
    Choose(window, ^{ [ui closeTab:nil]; });
    CHECK(confirmation && ![confirmation.informativeText containsString:@"Site text"] && gViews[tid] == page);
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK([PageString(page,@"memo.value") isEqual:@"Site texta"]);
    SelectTab(ui,initial);
    CHECK(!page.window && SharedPageBusy(page));
    CHECK(![ShellTab(@"close_tab",ui->_windowId,tid)[@"ok"] boolValue] && !confirmation);
    CHECK(![Shell(@"state",ui->_windowId).description containsString:@"Site text"]);
    NSString *wire = [[NSString alloc] initWithData:WorkspacePatch() encoding:NSUTF8StringEncoding];
    CHECK(wire.length && ![wire containsString:@"Site text"]);
    SelectTab(ui,tid);
    PageString(page,@"notes.onreset=null;notes.reset();'ok'");
    Until(^BOOL{ return !BNKEditedDocuments(tid); });
    CHECK(!ClosingWork(ui,tid) && CanReplaceTabWithoutReview(ui,tid));
    PageString(page,@"memo.focus();'ready'");
    TypeOnPage(page);
    Until(^BOOL{ return BNKEditedDocuments(tid) != nil; });
    [page loadHTMLString:@"<title>Replacement</title><iframe id='child' srcdoc='<textarea id=post></textarea>'></iframe>"
        "<div contenteditable id='edit'></div>" baseURL:url];
    Until(^BOOL{ return !page.loading && [page.title isEqual:@"Replacement"] && BNKMainDocument(tid); });
    CHECK(!ClosingWork(ui,tid));
    PageString(page,@"child.contentDocument.querySelector('textarea').focus();'ready'");
    TypeOnPage(page);
    Until(^BOOL{ return [PageString(page,@"child.contentDocument.querySelector('textarea').value") isEqual:@"a"]; });
    CHECK(ClosingWork(ui,tid));
    PageString(page,@"child.remove();'done'");
    Until(^BOOL{ return !ClosingWork(ui,tid); });
    PageString(page,@"edit.focus();'ready'");
    TypeOnPage(page);
    Until(^BOOL{ return [PageString(page,@"edit.textContent") isEqual:@"a"]; });
    CHECK(ClosingWork(ui,tid));
    Choose(window, ^{ [ui openAddress:[NSURL URLWithString:@"about:blank"]]; });
    CHECK(confirmation && !page.loading);
    PageString(page,@"history.replaceState({},'', '/edited');'ok'");
    FinishPicker(window,window);
    CHECK(!confirmation && !page.loading && [window.subtitle containsString:@"changed"]);
    CHECK([PageString(page,@"edit.textContent") isEqual:@"a"]);
    Choose(window, ^{ [ui closeTab:nil]; });
    TypeOnPage(page);
    Until(^BOOL{ return [PageString(page,@"edit.textContent") isEqual:@"aa"]; });
    FinishPicker(window,window);
    CHECK(!confirmation && gViews[tid] == page && [window.subtitle containsString:@"changed"]);
    Choose(window, ^{ [ui closeTab:nil]; });
    FinishPicker(window,window);
    CHECK(!gViews[tid] && [initial isEqual:ui->_activeTab] && !confirmation && !NSApp.active);
    puts("Website edits: native typing, synthetic input, search, password, cancelled submit, reset, detached tab, frames and stale reviews passed.");
}

static void TestSetupQuestions(CrabWindowController *ui) {
    NSWindow *window = ui->_window;
    NSString *initial = ui->_activeTab;
    NewBrowserTab(ui,nil,NO);
    NSString *tid = ui->_activeTab;
    TestAgentSetup *setup = [[TestAgentSetup alloc] initForWindow:ui];
    CHECK(!ui->_setupPanel && [setup.sourceTab isEqual:tid]);
    ui->_setupPanel = setup;
    setup.chosen = @"reader-from-this-tab";
    NSString *question = @"Summarize 🦉 this";
    Choose(setup,^{
        CHECK([setup makeFirstResponder:setup.question]);
        NSTextView *text = (id)setup.question.currentEditor;
        CHECK(text && text == setup.firstResponder);
        [text insertText:question replacementRange:NSMakeRange(NSNotFound,0)];
        text.selectedRange = [question rangeOfString:@"🦉"];
        [setup refresh];
        CHECK(NSEqualRanges(text.selectedRange,[question rangeOfString:@"🦉"]));
    });
    CHECK(UnsentWork(ui,tid));
    SelectTab(ui,initial);
    [setup refresh];
    CHECK([setup.sourceTab isEqual:initial] && !setup.question.stringValue.length && !setup.chosen);
    CHECK(ClosingWork(ui,tid)[@"edits"][@"unsent questions"] && UnsentWork(ui,tid));
    CHECK(![ShellTab(@"close_tab",ui->_windowId,tid)[@"ok"] boolValue] && !confirmation);
    NSString *next = @"A different question";
    setup.question.stringValue = next;
    setup.chosen = @"second-reader";
    SelectTab(ui,tid);
    [setup refresh];
    CHECK([setup.question.stringValue isEqual:question] && [setup.sourceTab isEqual:tid]);
    CHECK([setup.chosen isEqual:@"reader-from-this-tab"]);
    CHECK(NSEqualRanges(setup.question.currentEditor.selectedRange,[question rangeOfString:@"🦉"]));
    NSTextView *text = (id)setup.question.currentEditor;
    [text setMarkedText:@"かな" selectedRange:NSMakeRange(1,0) replacementRange:text.selectedRange];
    NSRange marked = text.markedRange;
    CHECK(text.hasMarkedText && !CanMoveBrowserTab(ui,tid,nil));
    Choose(setup, ^{ [setup close]; });
    CHECK(text.hasMarkedText && setup.visible && !setup.dismissed);
    Choose(window,^{ [ui closeTab:nil]; });
    CHECK(text.hasMarkedText && NSEqualRanges(marked,text.markedRange) && !confirmation && gViews[tid]);
    [text insertText:@"🦉" replacementRange:marked];
    CHECK(!text.hasMarkedText && [text.string isEqual:question]);
    // Moving a tab must not transfer unrelated setup or access state.
    CrabWindowController *destination = WindowWithID(@"ws_1");
    CHECK(MoveBrowserTab(ui,tid,destination,nil,-1));
    CHECK([setup.question.stringValue isEqual:next] && [SetupQuestion(destination,tid) isEqual:question]);
    CHECK([setup.chosen isEqual:@"second-reader"]);
    CHECK(ClosingWork(destination,tid)[@"edits"][@"unsent questions"] && !ClosingWork(ui,nil)[@"edits"][@"unsent questions"][tid]);
    setup.question.stringValue = @"";
    CHECK(MoveBrowserTab(destination,tid,ui,nil,-1));
    CHECK([setup.question.stringValue isEqual:question]);
    SelectTab(ui,initial);
    setup.question.stringValue = next;
    SelectTab(ui,tid);
    [setup close];
    CHECK(UnsentWork(ui,tid) && UnsentWork(ui,initial));
    setup.dismissed = NO;
    [setup refresh];
    CHECK([setup.question.stringValue isEqual:question]);
    CHECK([setup.chosen isEqual:@"reader-from-this-tab"]);
    NSString *wire = [[NSString alloc] initWithData:WorkspacePatch() encoding:NSUTF8StringEncoding];
    CHECK(wire.length && ![wire containsString:question] && ![wire containsString:next] && ![wire containsString:setup.chosen]);
    Choose(window,^{ [ui closeTab:nil]; });
    CHECK([confirmation.informativeText containsString:@"unsent questions"] && ![confirmation.informativeText containsString:question]);
    FinishPicker(window,window);
    [setup refresh];
    CHECK(!gViews[tid] && [initial isEqual:ui->_activeTab] && [setup.question.stringValue isEqual:next]);
    Choose(window, ^{ [ui reopenTab:nil]; });
    [setup refresh];
    CHECK([tid isEqual:ui->_activeTab] && !setup.question.stringValue.length && !UnsentWork(ui,tid) && !setup.chosen);
    Choose(window, ^{ [ui closeTab:nil]; });
    [setup refresh];
    CHECK([setup.question.stringValue isEqual:next]);
    setup.question.stringValue = @"";
    [setup close];
    ui->_setupPanel = nil;
    CHECK(!UnsentWork(ui,initial) && !confirmation && !NSApp.active);
    puts("Setup drafts: separate tabs, emoji selection, Close, confirmed discard, reopen and persistence exclusion passed.");
}

static void TestClosingWork(CrabWindowController *ui) {
    NSWindow *host = ui->_window;
    CrabWindowController *other = WindowWithID(@"ws_1");
    NSString *initial = ui->_activeTab;
    CHECK(ui != other && FrontWindow() == ui && !confirmation && !gUiRequest);
    NewBrowserTab(ui,nil,NO);
    NSString *tab = ui->_activeTab;
    CrabWebView *page = ActiveBrowserPage(ui);
    BOOL hidden = ui->_chatPane.hidden;
    ui->_chatPane.hidden = NO;
    NSString *message = @"Local unsent 🔍 message";
    Choose(host, ^{
        CHECK([host makeFirstResponder:ui->_chatInput]);
        NSTextView *text = (id)ui->_chatInput.currentEditor;
        [text insertText:message replacementRange:text.selectedRange];
        text.selectedRange = [message rangeOfString:@"🔍"];
        CHECK([gChatDrafts[tab] isEqual:message]);
        CHECK(TabKey(host,@"w",NSEventModifierFlagCommand));
        CHECK(confirmation && gViews[tab] == page && [ui->_activeTab isEqual:tab]);
        CHECK([confirmation.buttons.firstObject.title isEqual:@"Cancel"] && confirmation.buttons.lastObject.hasDestructiveAction);
        CHECK(!confirmation.buttons.lastObject.keyEquivalent.length && ![confirmation.informativeText containsString:message]);
    });
    AnswerPicker(host,NSAlertFirstButtonReturn);
    CHECK([ui->_chatInput.stringValue isEqual:message] && gViews[tab] == page);
    CHECK(NSEqualRanges(ui->_chatInput.currentEditor.selectedRange,[message rangeOfString:@"🔍"]));
    Choose(host, ^{ [ui closeTab:nil]; });
    FinishPicker(host,other->_window);
    CHECK(gViews[tab] == page && !gClosed);
    Choose(host, ^{ CHECK(![ui windowShouldClose:host]); });
    CHECK(confirmation && [confirmation.buttons.lastObject.title containsString:@"Close Window"]);
    AnswerPicker(host,NSAlertFirstButtonReturn);
    Choose(host, ^{ CHECK([gApplicationDelegate applicationShouldTerminate:NSApp] == NSTerminateCancel); });
    CHECK(!gClosed && confirmation && [confirmation.buttons.lastObject.title containsString:@"Quit"]);
    AnswerPicker(host,NSAlertFirstButtonReturn);
    CHECK(!gClosed && !gSaving && [ui->_chatInput.stringValue isEqual:message]);
    Choose(host, ^{ CHECK(TabKey(host,@"1",NSEventModifierFlagCommand)); });
    CHECK([ui->_activeTab isEqual:initial]);
    void (^closeBackground)(void) = ^{
        InspectTabMenu(ui,TabIndex(ui,tab));
        [ui closeTab:TabMenuItem(ui,@selector(closeTab:))];
        CHECK(confirmation && ![confirmation.informativeText containsString:message]);
    };
    Choose(host, closeBackground);
    CrabClipDraft *draft = DraftForPage(@{@"tabId":tab});
    draft.note = @"Private attachment note";
    FinishPicker(host,host);
    CHECK(gViews[tab] == page && gClipDrafts[tab] == draft && !confirmation);
    Choose(host, closeBackground);
    draft.note = @"An edit during the review";
    FinishPicker(host,host);
    CHECK(gViews[tab] == page && gClipDrafts[tab] == draft && !confirmation);
    Choose(host, closeBackground);
    FinishPicker(host,host);
    CHECK([ui->_activeTab isEqual:initial] && !gViews[tab] && !gClipDrafts[tab] && !gChatDrafts[tab]);
    CHECK(![Shell(@"state",ui->_windowId).description containsString:message] && !confirmation);
    ui->_chatPane.hidden = hidden;
    CrabWindowController *only = NewBrowserWindow(ui,nil,nil);
    NSString *last = only->_activeTab;
    CHECK(only->_tabs.count == 1 && gViews[last] && FrontWindow() == only);
    ActiveBrowserPage(only).addressDraft = @"Private unsubmitted search";
    Choose(only->_window, ^{ [only closeTab:nil]; });
    CHECK([confirmation.buttons.lastObject.title containsString:@"Close Window"] &&
        ![confirmation.informativeText containsString:@"Private unsubmitted search"]);
    AnswerPicker(only->_window, NSAlertFirstButtonReturn);
    CHECK(!only->_retired && [ActiveBrowserPage(only).addressDraft isEqual:@"Private unsubmitted search"]);
    Choose(only->_window, ^{ [only closeTab:nil]; });
    FinishPicker(only->_window, only->_window);
    CHECK(only->_retired && !gViews[last] && !gClosed && !confirmation);
    CHECK(![gReopenWindows.description containsString:@"Private unsubmitted search"]);
    puts("Close review: unsent messages and notes, Cancel, wrong window, quit, edits during review and confirmed close passed.");
}

static void TestReviewedQuit(void) {
    CrabWindowController *ui = FrontWindow(), *other = gWindows.firstObject;
    if (other == ui) other = gWindows.lastObject;
    CHECK(ui && other && ui != other && !gClosed && !gSaving);
    NSWindow *host = ui->_window, *peer = other->_window;
    CrabWebView *page = ActiveBrowserPage(other);
    NSString *query = @"Unsent in another window 🦉";
    page.addressDraft = query;
    void (^quit)(void) = ^{
        CHECK([gApplicationDelegate applicationShouldTerminate:NSApp] == NSTerminateCancel);
    };
    NSView *composition = [TestMarkedInput new];
    [peer.contentView addSubview:composition];
    CHECK([peer makeFirstResponder:composition]);
    Choose(host,quit);
    CHECK(!confirmation && !gClosed && peer.firstResponder == composition);
    CHECK([peer makeFirstResponder:page]);
    [composition removeFromSuperview];
    Choose(host,quit);
    CHECK(confirmation && [confirmation.buttons.lastObject.title isEqual:@"Discard and Quit"]);
    CHECK(![confirmation.informativeText containsString:query]);
    page.addressDraft = @"A newer edit";
    FinishPicker(host,host);
    CHECK(!gClosed && !gSaving && [host.subtitle containsString:@"changed"]);
    NSString *path = gPatchPath;
    gPatchPath = [path stringByAppendingPathComponent:@"bad-destination"];
    Choose(host,quit);
    FinishPicker(host,host);
    CHECK(!gClosed && !gSaving && [host.subtitle containsString:@"couldn’t save"] && !confirmation);
    CHECK(ActiveBrowserPage(other) == page && [page.addressDraft isEqual:@"A newer edit"]);
    gPatchPath = [gSupportPath stringByAppendingPathComponent:@"reviewed-quit.json"];
    host.subtitle = @"";
    Choose(host,quit);
    FinishPicker(host,host);
    CHECK(![host.subtitle containsString:@"changed"]);
    CHECK(![host.subtitle containsString:@"couldn’t save"]);
    CHECK(gClosed && gSaving && !confirmation && !NSApp.active);
    NSDictionary *patch = ReadJSONFile(gPatchPath);
    CHECK([patch[@"windows"] count] == gWindows.count && ![patch.description containsString:@"A newer edit"]);
    puts("Quit review: background IME, stale edit, failed save, retry and private draft exclusion passed.");
}

// Exercise the actual menu targets, WebKit delegate, KVO, history and
// field editor together. The only server is a disposable loopback fixture.
static void TestNavigation(CrabWindowController *ui) {
    NSArray<NSString *> *origins;
    NSTask *server = NavigationServer(@"navigation", &origins);
    NSString *origin = origins.firstObject, *waiting = origins.lastObject;
    NSString *dest = [origin stringByAppendingString:@"/report"];
    NSString *initial = ui->_activeTab;
    NSWindow *window = ui->_window;
    NSWindow *other = gWindows.firstObject->_window;
    CHECK(other != window);
    Until(^BOOL{ return !gViews[initial].loading && ui->_reloadButton.action == @selector(reload:); });
    CHECK(!ui->_reloadButton.enabled);
    gHistory = [NSMutableArray array];
    Choose(window, ^{ NewBrowserTab(ui,[origin stringByAppendingString:@"/start"],NO); });
    NSString *tid = ui->_activeTab;
    CrabWebView *page = (id)gViews[tid];
    CHECK(page && page.window == window && ![tid isEqual:initial]);
    Until(^BOOL{ return [page.title isEqual:@"First"] && !page.loading && gHistory.count; });
    CHECK(gHistory.count == 1 && [gHistory[0][@"url"] isEqual:dest] && [gHistory[0][@"visitCount"] isEqual:@1]);
    // The delegate saves the visit synchronously. The toolbar observes
    // the redirect and loading state on a later main-queue turn.
    Until(^BOOL{ return [ui->_address.stringValue isEqual:dest] && ui->_statusBanner.hidden && ui->_reloadButton.action == @selector(reload:); });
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
    Choose(window, ^{ [ui focusLocation:nil]; });
    CHECK(editor.hasMarkedText && NSEqualRanges(editor.markedRange,mark) && NSEqualRanges(editor.selectedRange,selection));
    [editor unmarkText];
    CHECK([window makeFirstResponder:page]);
    CHECK([PageString(page,@"history.replaceState({}, '', '/report'); location.href") isEqual:dest]);
    Until(^BOOL{ return [ui->_address.stringValue isEqual:dest]; });
    // Leave a real address edit, then let the site update its own title.
    // The unfocused field should identify the page; ⌘L resumes the edit.
    NSString *draft = @"books 京都 🦀";
    Choose(window, ^{
        [ui focusLocation:nil];
        NSTextView *field = (id)ui->_address.currentEditor;
        [field insertText:draft replacementRange:field.selectedRange];
        CHECK([field.string isEqual:draft] && ui->_chooser);
        CHECK(ui->_resumeAddress.hidden);
        field.selectedRange = NSMakeRange(6,2);
        CHECK([window makeFirstResponder:page]);
        CHECK([page.addressDraft isEqual:draft] && !ui->_resumeAddress.hidden);
        CHECK(NSEqualRanges(page.addressSelection,NSMakeRange(6,2)));
    });
    CHECK([PageString(page,@"document.title = 'Updated'") isEqual:@"Updated"]);
    Until(^BOOL{ return [TabForId(ui,tid)[@"title"] isEqual:@"Updated"]; });
    CHECK([ui->_address.stringValue isEqual:dest] && window.firstResponder == page && !ui->_chooser);
    CHECK(![Shell(@"state",ui->_windowId).description containsString:@"books"]);
    NSString *wire = [[NSString alloc] initWithData:WorkspacePatch() encoding:NSUTF8StringEncoding];
    CHECK(wire.length && ![wire containsString:@"books"] && ![wire containsString:@"writing"]);
    CHECK(!ShellMayEdit() && LibraryOpensInBackground(ui));
    CHECK([page.addressDraft isEqual:draft] && !ui->_resumeAddress.hidden);
    Choose(other, ^{ [ui focusLocation:nil]; [ui->_resumeAddress performClick:nil]; });
    CHECK(!ui->_address.currentEditor && window.firstResponder == page);
    Choose(window, ^{
        [ui->_resumeAddress performClick:nil];
        CHECK([ui->_address.currentEditor.string isEqual:draft] && ui->_resumeAddress.hidden);
        CHECK(NSEqualRanges(ui->_address.currentEditor.selectedRange,NSMakeRange(6,2)));
        SelectTab(ui,tid);
        CHECK(NSEqualRanges(ui->_address.currentEditor.selectedRange,NSMakeRange(6,2)));
        SelectTab(ui,initial);
        CHECK(ui->_resumeAddress.hidden && !ui->_address.currentEditor && ![ui->_address.stringValue isEqual:draft]);
        SelectTab(ui,tid);
        CHECK(!ui->_resumeAddress.hidden && [ui->_address.stringValue isEqual:dest]);
    });
    Choose(window, ^{ [ui focusLocation:nil]; });
    CHECK(ui->_address.currentEditor && ui->_resumeAddress.hidden);
    CHECK([ui->_address.currentEditor.string isEqual:draft] && NSEqualRanges(ui->_address.currentEditor.selectedRange,NSMakeRange(0,draft.length)));
    Choose(window, ^{ [ui->_address.currentEditor doCommandBySelector:@selector(cancelOperation:)]; });
    CHECK([ui->_address.stringValue isEqual:dest] && !ui->_address.currentEditor && !page.addressDraft && ui->_resumeAddress.hidden);
    // Selecting an address alone must not turn the previous URL into a
    // draft when the page navigates under the editor.
    Choose(window, ^{ [ui focusLocation:nil]; });
    CHECK([PageString(page,@"history.replaceState({},'', '/report#next');location.hash") isEqual:@"#next"]);
    Until(^BOOL{ return [TabForId(ui,tid)[@"url"] hasSuffix:@"#next"]; });
    CHECK([ui->_address.currentEditor.string isEqual:dest] && [window makeFirstResponder:page]);
    CHECK([ui->_address.stringValue hasSuffix:@"#next"] && !page.addressDraft && ui->_resumeAddress.hidden);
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
    Until(^BOOL{ return page.loading && page.activeLoad && ui->_reloadButton.action == @selector(stop:) && ui->_reloadButton.enabled && !ui->_statusBanner.hidden; });
    CHECK(!ui->_statusSpinner.hidden);
    CHECK([page.backForwardList.currentItem.URL.absoluteString isEqual:dest]);
    NSDictionary *snapshot = Shell(@"state",ui->_windowId);
    CHECK([snapshot[@"url"] isEqual:dest] && [snapshot[@"address"] isEqual:dest]);
    CHECK([TabForId(ui,tid)[@"url"] isEqual:dest]);
    SaveActiveSpaceState(ui);
    CHECK([TabForId(ui,tid)[@"url"] isEqual:dest]);
    NSDictionary *saved = [NSJSONSerialization JSONObjectWithData:WorkspacePatch() options:0 error:nil];
    CHECK(![saved.description containsString:waiting] && [saved.description containsString:dest]);
    CHECK(!ui->_bookmarkButton.enabled && ui->_reloadButton.action == @selector(stop:));
    WKNavigation *stopped = page.activeLoad;
    Choose(other, ^{ [ui stop:nil]; });
    CHECK(page.loading);
    Choose(window, ^{ [ui stop:nil]; });
    Until(^BOOL{ return !page.loading && ui->_reloadButton.action == @selector(reload:) && ui->_statusBanner.hidden; });
    CHECK(!page.failedAddress && !page.pageError);
    CHECK(!page.activeLoad && !((BNKTab *)page.navigationDelegate).provisional);
    [page.navigationDelegate webView:page didFinishNavigation:stopped];
    CHECK([page.URL.absoluteString isEqual:dest] && [ui->_address.stringValue isEqual:dest]);
    CHECK(gHistory.count == 1 && [gHistory[0][@"visitCount"] isEqual:@2]);
    PageString(page,@"document.body.insertAdjacentHTML('beforeend','<textarea id=note></textarea>');note.focus();'ready'");
    TypeOnPage(page);
    Until(^BOOL{ return BNKEditedDocuments(tid) != nil; });
    Choose(window, ^{
        CHECK([ui validateMenuItem:revalidate]);
        CHECK([NSApp sendAction:revalidate.action to:revalidate.target from:revalidate]);
    });
    CHECK([confirmation.buttons.lastObject.title isEqual:@"Reload"]);
    FinishPicker(window,window);
    Until(^BOOL{ return !server.running && [page.title isEqual:@"Revalidated"] && !page.loading && !page.activeLoad; });
    CHECK(!server.terminationStatus && [gHistory[0][@"visitCount"] isEqual:@3] && !BNKEditedDocuments(tid));
    CHECK(gHistory.count == 1 && !confirmation && !NSApp.active);
    PageString(page,@"document.body.insertAdjacentHTML('beforeend','<textarea id=note></textarea>');note.focus();'ready'");
    TypeOnPage(page);
    Until(^BOOL{ return BNKEditedDocuments(tid) != nil; });
    // Neither a same-document traversal nor just leaving the editor
    // implies that the site saved the text.
    NSString *prior = PageString(page,@"JSON.stringify(history.state)");
    CHECK([PageString(page,@"history.pushState(1,'',location.href);JSON.stringify(history.state)") isEqual:@"1"]);
    Until(^BOOL{ return page.canGoBack && ui->_backButton.enabled; });
    Choose(window, ^{ [ui back:nil]; });
    CHECK([confirmation.buttons.lastObject.title isEqual:@"Leave"]);
    FinishPicker(window,window);
    Until(^BOOL{ return !page.loading && page.canGoForward && ui->_forwardButton.enabled; });
    CHECK(BNKEditedDocuments(tid) && [PageString(page,@"note.value") isEqual:@"a"]);
    Choose(window, ^{ [ui forward:nil]; });
    CHECK(confirmation);
    AnswerPicker(window,NSAlertFirstButtonReturn);
    CHECK(page.canGoForward && [PageString(page,@"JSON.stringify(history.state)") isEqual:prior] && !confirmation);
    TestFailedLoad(ui,other,page,waiting,stopped);
    // Simulate the public WebKit termination callback without killing a
    // process on the Mac or making WebKit reopen the site automatically.
    NSNumber *version = gTabDocumentVersions[tid];
    [page.navigationDelegate webViewWebContentProcessDidTerminate:page];
    CHECK(!page.activeLoad && !page.loading && !BNKMainDocument(tid) && !BNKEditedDocuments(tid));
    CHECK(page.pageError && !ui->_statusBanner.hidden && !ui->_dismissNotice.hidden);
    CHECK(![gTabDocumentVersions[tid] isEqual:version] && ui->_reloadButton.enabled);
    CHECK(gHistory.count == 1 && !confirmation && !NSApp.active);
    [ui closeTab:nil];
    CHECK([ui->_activeTab isEqual:initial] && !gViews[tid]);
    puts("Navigation: redirects, Back, Forward, address drafts, IME, Stop, both reloads, failure recovery and process termination passed.");
}

static void TestFind(CrabWindowController *ui) {
    NSWindow *window = ui->_window, *other = gWindows.firstObject->_window;
    NSString *initial = ui->_activeTab;
    CHECK(window != other && gFindCount.length && ui->_findBar.hidden);
    Choose(window, ^{ [ui newTab:nil]; });
    NSString *tid = ui->_activeTab;
    CrabWebView *web = (id)gViews[tid];
    NSURL *url = [NSURL URLWithString:@"https://report.example.test/"];
    [web loadHTMLString:@"<title>Draft</title><p>Report</p>" baseURL:url];
    Until(^BOOL{ return !web.loading && [web.title isEqual:@"Draft"] && [web.URL isEqual:url]; });
    Choose(window, ^{ [ui showFind:nil]; });
    NSTextView *editor = (id)ui->_findField.currentEditor;
    CHECK(editor && editor == window.firstResponder && !ui->_findBar.hidden);
    editor.string = @"search in progress";
    [editor setMarkedText:@"編集中" selectedRange:NSMakeRange(1,0) replacementRange:NSMakeRange(7,11)];
    NSRange marked = editor.markedRange, selection = editor.selectedRange;
    CHECK(editor.hasMarkedText && [editor.string isEqual:@"search 編集中"]);
    // A page can replace itself after the person moves to another window.
    NSNumber *version = gTabDocumentVersions[tid];
    [web loadHTMLString:@"<title>Final</title><p>Report on reports</p>" baseURL:url];
    Until(^BOOL{ return !web.loading && [web.title isEqual:@"Final"] && ![version isEqual:gTabDocumentVersions[tid]]; });
    CHECK(!ui->_findBar.hidden && window.firstResponder == editor && editor.hasMarkedText);
    CHECK(NSEqualRanges(editor.markedRange,marked) && NSEqualRanges(editor.selectedRange,selection));
    CHECK([editor.string isEqual:@"search 編集中"] && !ui->_findStatus.stringValue.length);
    Choose(other, ^{ [ui showFind:nil]; [ui findNext:nil]; [ui closeFind:ui->_findField]; });
    CHECK(!ui->_findBar.hidden && window.firstResponder == editor && editor.hasMarkedText);
    Choose(window, ^{
        CHECK(![ui control:ui->_findField textView:editor doCommandBySelector:@selector(insertNewline:)]);
        CHECK(![ui control:ui->_findField textView:editor doCommandBySelector:@selector(cancelOperation:)]);
        [ui findPrevious:nil];
        [ui showFind:nil];
    });
    CHECK(!ui->_findStatus.stringValue.length && editor.hasMarkedText && NSEqualRanges(editor.markedRange,marked));
    CHECK(NSEqualRanges(editor.selectedRange,selection));
    [editor unmarkText];
    ui->_findField.stringValue = @"report";
    Choose(window, ^{
        [ui findNext:nil];
        Until(^BOOL{ return ![ui->_findStatus.stringValue isEqual:@"Searching…"]; });
        CHECK([ui->_findStatus.stringValue isEqual:@"2 matches"]);
        CHECK([ui control:ui->_findField textView:editor doCommandBySelector:@selector(cancelOperation:)]);
    });
    CHECK(ui->_findBar.hidden && !ui->_findStatus.stringValue.length && window.firstResponder != editor);
    Choose(other, ^{ [ui showFind:nil]; [ui findNext:nil]; });
    CHECK(ui->_findBar.hidden && !ui->_findField.currentEditor);
    Choose(window, ^{
        [ui showFind:nil];
        CHECK([ui->_findField.stringValue isEqual:@"report"]);
        NSNotification *change = [NSNotification notificationWithName:NSControlTextDidChangeNotification object:ui->_findField];
        ui->_findField.stringValue = @"missing phrase";
        [ui controlTextDidChange:change];
        Until(^BOOL{ return [ui->_findStatus.stringValue isEqual:@"No matches"]; });
        // AppKit may reuse one field editor. Changing fields alone must
        // cancel the debounced search, even with no intervening keystroke.
        ui->_findField.stringValue = @"regular query";
        [ui controlTextDidChange:change];
        CHECK([window makeFirstResponder:ui->_address]);
        NSTextView *address = (id)ui->_address.currentEditor;
        address.string = @"my next destination";
        address.selectedRange = NSMakeRange(2,4);
        __block BOOL elapsed = NO;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{ elapsed = YES; });
        Until(^BOOL{ return elapsed; });
        CHECK(!ui->_findStatus.stringValue.length && address == window.firstResponder);
        [ui closeFind:nil];
        CHECK(ui->_findBar.hidden && window.firstResponder == address && [address.string isEqual:@"my next destination"]);
        CHECK(NSEqualRanges(address.selectedRange,NSMakeRange(2,4)));
        [ui showFind:nil];
        CHECK([ui->_findField.stringValue isEqual:@"regular query"]);
        [ui handleProfileMenuTag:1003];
        CHECK(ActiveProfileIncognito(ui) && ui->_findBar.hidden && !ui->_findField.stringValue.length);
        [ui newTab:nil];
        [ui showFind:nil];
        CHECK(!ui->_findBar.hidden && !ui->_findField.stringValue.length);
        ui->_findField.stringValue = @"private query";
        [ui handleProfileMenuTag:1006];
    });
    AnswerPicker(window,NSAlertSecondButtonReturn);
    CHECK(!ActiveProfileIncognito(ui) && [ui->_activeTab isEqual:tid] && ui->_findBar.hidden);
    Choose(window, ^{ [ui showFind:nil]; });
    CHECK([ui->_findField.stringValue isEqual:@"regular query"]);
    NSString *wire = [[NSString alloc] initWithData:WorkspacePatch() encoding:NSUTF8StringEncoding];
    CHECK(wire.length && ![wire containsString:@"regular query"] && ![wire containsString:@"private query"]);
    Choose(window, ^{ [ui closeTab:nil]; });
    CHECK([ui->_activeTab isEqual:initial] && !gViews[tid] && ui->_findBar.hidden && !NSApp.active);
    Choose(window, ^{ [ui showFind:nil]; });
    CHECK(!ui->_findField.stringValue.length);
    Choose(window, ^{ [ui closeFind:nil]; });
    puts("Find: page replacement, composition, focus, delayed typing, WebKit matches, private isolation and Escape passed.");
}
