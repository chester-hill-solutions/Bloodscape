// Hold the result of a real, isolated WebKit read until the test delivers
// it. Actions in between use the browser's own address and chat editors.
@interface TestCapturePage : CrabWebView
@property(copy) void (^deliver)(void);
@end

@implementation TestCapturePage
- (void)evaluateJavaScript:(NSString *)script inFrame:(WKFrameInfo *)frame inContentWorld:(WKContentWorld *)world
        completionHandler:(void (^)(id, NSError *))reply {
    CHECK(world == WKContentWorld.defaultClientWorld && !frame && reply);
    [super evaluateJavaScript:script inFrame:frame inContentWorld:world completionHandler:^(id value, NSError *error) {
        CHECK(!error && value && !self.deliver);
        self.deliver = ^{ reply(value, nil); };
    }];
}
@end

@interface TestAgentSetup : CrabAgentSetup
@property BOOL dismissed;
@end
@implementation TestAgentSetup
- (BOOL)isVisible { return !_dismissed; }
- (BOOL)isKeyWindow { return chosenWindow == self; }
- (void)orderOut:(id)sender { (void)sender; _dismissed = YES; }
@end

static void DeliverRead(TestCapturePage *page, NSWindow *host) {
    Until(^BOOL{ return page.deliver != nil; });
    Choose(host, ^{
        page.deliver();
        page.deliver = nil;
        __block BOOL finished = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ finished = YES; });
        Until(^BOOL{ return finished; });
    });
}

static void TestPageActions(void) {
    CrabWindowController *ui = WindowWithID(@"two");
    NSWindow *window = ui->_window, *other = WindowWithID(@"one")->_window;
    NSString *tid = ui->_activeTab, *psid = [@"ps_" stringByAppendingString:tid];
    WKWebView *original = gViews[tid];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicyNone;
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    TestCapturePage *page = [[TestCapturePage alloc] initWithFrame:NSMakeRect(0,0,640,440) configuration:config];
    page.tabID = tid;
    NSURL *url = [NSURL URLWithString:@"https://review.example.test/article"];
    [page loadHTMLString:@"<title>Page review</title><p>A short passage.</p>" baseURL:url];
    Until(^BOOL{ return !page.loading && [page.URL isEqual:url]; });
    gViews[tid] = page;
    [window.contentView addSubview:page];
    CHECK([window makeFirstResponder:page]);
    NSString *sessions = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    NSDictionary *before = ReadJSONFile(sessions);
    NSDictionary *agent = @{@"id":@"reader", @"pid":@(getpid()), @"grants":@[@"ask:user", @"act:page"], @"eventChannel":@YES};
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[agent]}));
    RefreshAgentMode(ui);
    CHECK(!ExistingConversation(ui) && PersonRecipient(@"reader"));
    CHECK(!SharedContextsForSession(psid, NO).count);

    // Mount the real review in a hidden test panel. The popover must never
    // reach the Window Server, even if the action under test regresses.
    TestWorkPanel *review = [TestWorkPanel new];
    Method show = class_getInstanceMethod(NSPopover.class, @selector(showRelativeToRect:ofView:preferredEdge:));
    IMP intercept = imp_implementationWithBlock(^(NSPopover *popover, NSRect rect, NSView *anchor, NSRectEdge edge) {
        (void)rect; (void)edge;
        CHECK(anchor.window == window && chosenWindow == window && NSApp.active && popover == ui->_pageConsent);
        review.contentView = popover.contentViewController.view;
    });
    IMP present = method_setImplementation(show, intercept);
    void (^dismiss)(void) = ^{
        NSPopover *pop = ui->_pageConsent;
        CHECK(pop && review.contentView == pop.contentViewController.view);
        [(CrabShareEditor *)pop.contentViewController popoverDidClose:
            [NSNotification notificationWithName:NSPopoverDidCloseNotification object:pop]];
        review.contentView = nil;
        CHECK(!ui->_pageConsent);
    };

    Choose(window, ^{ [ui shareActivePageWithChat:nil]; });
    CHECK([window makeFirstResponder:ui->_address]);
    NSTextView *editor = (id)ui->_address.currentEditor;
    CHECK(editor == window.firstResponder);
    editor.string = @"address draft";
    editor.selectedRange = NSMakeRange(3,4);
    DeliverRead(page, window);
    CHECK(!SharedContextsForSession(psid, NO).count && editor == window.firstResponder);

    void (^ask)(void) = ^{ Choose(window, ^{ PreparePageRequest(ui, @"Read this", nil, nil); }); };
    ask();
    editor.selectedRange = NSMakeRange(0,1);
    DeliverRead(page, window);
    CHECK(!ui->_pageConsent && NSEqualRanges(editor.selectedRange, NSMakeRange(0,1)));
    ask();
    ResignApplication();
    DeliverRead(page, window);
    CHECK(!ui->_pageConsent && [editor.string isEqual:@"address draft"]);
    ask();
    DeliverRead(page, other);
    CHECK(!ui->_pageConsent);
    ask();
    NSNumber *version = gTabDocumentVersions[tid];
    gTabDocumentVersions[tid] = @(version.unsignedLongLongValue+1);
    DeliverRead(page, window);
    CHECK(!ui->_pageConsent);
    gTabDocumentVersions[tid] = version;
    ask();
    minimized = window;
    DeliverRead(page, window);
    CHECK(!ui->_pageConsent);
    minimized = nil;
    ask();
    DeliverRead(page, window);
    CrabShareEditor *request = (id)ui->_pageConsent.contentViewController;
    CHECK([request.draft.source[@"text"] isEqual:@"A short passage."] && [request.note.stringValue isEqual:@"Read this"]);
    [request.recipientMenu selectItemAtIndex:1];
    [request choose:request.recipientMenu];
    CHECK(request.send.enabled);
    Choose(other, ^{ [request submit:request.send]; });
    CHECK(!request.sending && ![PageSessionRecordForTab(tid)[@"turns"] count]);
    dismiss();
    Choose(window, ^{ [request submit:request.send]; });
    CHECK(!request.sending && ![PageSessionRecordForTab(tid)[@"turns"] count]);

    NSString *share = gSharePoint;
    gSharePoint = @"fixture";
    CrabPointRead *read = [CrabPointRead new];
    read.source = PageSource(ui,page);
    NSMenuItem *item = [NSMenuItem new];
    item.representedObject = read;
    Choose(window, ^{ [ui shareSelection:item]; });
    CHECK(read.ready);
    [editor setMarkedText:@"かな" selectedRange:NSMakeRange(1,0) replacementRange:editor.selectedRange];
    NSRange mark = editor.markedRange;
    Choose(window, ^{ read.ready(@{@"text":@"A short passage."}); });
    CHECK(!ui->_pageConsent && !gClipDrafts[tid] && editor.hasMarkedText && NSEqualRanges(mark, editor.markedRange));
    [editor unmarkText];
    DismissChooser(ui, NO);
    CHECK([window makeFirstResponder:page]);
    CHECK([read.source isEqual:PageSource(ui,page)] && gClipDrafts);
    read.destination = [NSURL URLWithString:@"https://review.example.test/elsewhere"];
    Choose(window, ^{ [page openLink:item]; });
    ResignApplication();
    Choose(window, ^{ read.ready(nil); });
    CHECK(!gUiRequest);
    Choose(window, ^{
        CHECK(BrowserWindowReady(ui));
        [ui shareSelection:item];
        read.ready(@{@"text":@"A short passage."});
    });
    read.ready = nil;
    CHECK([gClipDrafts[tid].items.firstObject[@"text"] isEqual:@"A short passage."]);
    dismiss();
    DiscardClips(tid);
    gSharePoint = share;

    TestAgentSetup *setup = [[TestAgentSetup alloc] initForWindow:ui];
    ui->_setupPanel = setup;
    setup.chosen = @"reader";
    setup.question.stringValue = @"My question";
    Choose(setup, ^{ [setup prepareQuestion:nil]; });
    CHECK(setup.reading && !setup.review.enabled);
    ResignApplication();
    DeliverRead(page, setup);
    CHECK(!setup.dismissed && !setup.reading && setup.review.enabled && !ui->_pageConsent);
    CHECK([setup.question.stringValue isEqual:@"My question"]);
    Choose(setup, ^{ [setup prepareQuestion:nil]; });
    CHECK(setup.reading);
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[]}));
    DeliverRead(page, setup);
    RefreshAgentMode(ui);
    CHECK(!setup.reading && !setup.review.enabled && !setup.dismissed && !ui->_pageConsent);
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[agent]}));
    RefreshAgentMode(ui);
    Choose(setup, ^{ [setup prepareQuestion:nil]; });
    CHECK(setup.reading);
    expectedHandoff = window;
    DeliverRead(page, setup);
    CHECK(!expectedHandoff && setup.dismissed && !setup.reading);
    CrabShareEditor *fixed = (id)ui->_pageConsent.contentViewController;
    CHECK([fixed.fixedRecipient isEqual:@"reader"] && !fixed.recipientMenu.enabled && fixed.send.enabled);
    CHECK([fixed.note.stringValue isEqual:@"My question"]);
    dismiss();
    ui->_setupPanel = nil;
    [setup close];

    // Return in the native field can temporarily return focus to the
    // window before AppKit restores its editor and selects the question.
    BOOL hidden = ui->_chatPane.hidden;
    ui->_chatPane.hidden = NO;
    ui->_chatInput.stringValue = @"Preserve this question";
    Choose(window, ^{
        CHECK([window makeFirstResponder:ui->_chatInput]);
        NSTextView *text = (id)ui->_chatInput.currentEditor;
        CHECK(text == window.firstResponder);
        [text doCommandBySelector:@selector(insertNewline:)];
    });
    DeliverRead(page, window);
    CrabShareEditor *typed = (id)ui->_pageConsent.contentViewController;
    CHECK([typed.note.stringValue isEqual:@"Preserve this question"]);
    dismiss();
    CHECK([ui->_chatInput.stringValue isEqual:@"Preserve this question"]);
    CHECK([window makeFirstResponder:page]);
    ui->_chatInput.stringValue = @"";
    ui->_chatPane.hidden = hidden;

    Choose(window, ^{ [ui shareActivePageWithChat:nil]; });
    DeliverRead(page, window);
    NSArray *contexts = SharedContextsForSession(psid, NO);
    CHECK(contexts.count == 1 && [contexts.firstObject[@"text"] isEqual:@"A short passage."]);
    ask();
    DeliverRead(page, window);
    request = (id)ui->_pageConsent.contentViewController;
    CHECK([request.attachments isEqual:contexts]);
    [request.recipientMenu selectItemAtIndex:1];
    [request choose:request.recipientMenu];
    Choose(review, ^{ [request submit:request.send]; });
    NSArray *turns = PageSessionRecordForTab(tid)[@"turns"];
    CHECK(request.sending && turns.count == 1);
    CHECK([turns[0][@"sharedContexts"] isEqual:contexts] && [turns[0][@"recipientSessionID"] isEqual:@"reader"]);
    dismiss();
    CHECK(WritePrivateJSON(sessions, before));
    method_setImplementation(show, present);
    imp_removeBlock(intercept);
    gViews[tid] = original;
    [page removeFromSuperview];
    RefreshAgentMode(ui);
    puts("Sharing: real WebKit reads respect editor, cursor, IME, session and foreground changes.");
}
