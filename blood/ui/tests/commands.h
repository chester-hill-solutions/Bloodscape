// Standalone regression checks for requests sent from AppKit to Blood.
static NSDictionary *PendingCommand(NSString *kind) {
    CHECK(gUiRequest && gUiReply);
    NSMutableData *bytes = [NSMutableData dataWithLength:gUiRequest.length];
    CHECK(crab_ui_read_request(bytes.mutableBytes, bytes.length) == bytes.length);
    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
    CHECK([request[@"kind"] isEqual:kind]);
    return request;
}

static void DeliverCommand(NSDictionary *reply) {
    CHECK(gUiRequest && gUiReply);
    NSData *bytes = Encoded(reply);
    crab_ui_complete(bytes.bytes, bytes.length);
}

static void CompleteCommand(NSDictionary *reply) {
    DeliverCommand(reply);
    CHECK(!gUiRequest && !gUiReply);
}

// The picker and the serialized request are real. Only Blood's response
// is supplied here. A synthetic blank destination cannot contact a site.
static void AgentPicker(CrabWindowController *ui, NSString *tid) {
    Choose(ui->_window, ^{
        [ui keepAgentTab:nil];
        PendingCommand(@"agent_tabs");
        CompleteCommand(@{@"agentTabs":@[@{@"id":tid, @"url":@"about:blank"}], @"epoch":@42});
        CHECK(confirmation && answer && [confirmation.buttons[1].title isEqual:@"Take Over and Open"]);
    });
}

static void AnswerPicker(NSWindow *window, NSModalResponse choice) {
    CHECK(confirmation && answer);
    Choose(window, ^{ answer(choice); });
    confirmation = nil;
    answer = nil;
}

// AppKit can invoke the completion before the alert detaches. Run one
// main-queue turn with the panel gone and the chosen window restored.
static void FinishPicker(NSWindow *parent, NSWindow *next) {
    finishingParent = parent;
    finishingSheet = confirmation.window;
    AnswerPicker(finishingSheet, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest);
    finishingParent = finishingSheet = nil;
    Choose(next, ^{
        __block BOOL drained = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ drained = YES; });
        Until(^BOOL{ return drained; });
    });
}

static void TestDelayedCommands(void) {
    CrabWindowController *one = WindowWithID(@"one"), *two = WindowWithID(@"two");
    NSWindow *window = one->_window;
    NSString *otherTab = two->_activeTab;
    NSUInteger initialOrders = orders;
    [one keepAgentTab:nil];
    Choose(two->_window, ^{ [one keepAgentTab:nil]; });
    CHECK(!gUiRequest && !confirmation && initialOrders == orders);
    void (^request)(void) = ^{ [one keepAgentTab:nil]; PendingCommand(@"agent_tabs"); };
    NSDictionary *empty = @{@"agentTabs":@[]};
    Choose(window, request);
    RefuseEdits(@"one");
    CompleteCommand(empty);
    Choose(window, request);
    Choose(two->_window, ^{ CompleteCommand(@{@"agentTabs":@[], @"problem":@"A late problem"}); });
    Choose(window, request);
    minimized = window;
    Choose(window, ^{ CompleteCommand(empty); });
    minimized = nil;
    Choose(window, request);
    [one windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:window]];
    Choose(window, ^{ CompleteCommand(empty); });
    CHECK(!confirmation && !answer && !one->_window.attachedSheet);

    AgentPicker(one, @"wrong-window");
    AnswerPicker(two->_window, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest);
    AgentPicker(one, @"cancelled");
    AnswerPicker(window, NSAlertThirdButtonReturn);
    CHECK(!gUiRequest);
    AgentPicker(one, @"detached");
    FinishPicker(window, two->_window);
    CHECK(!gUiRequest);

    AgentPicker(one, @"saved");
    AnswerPicker(window, NSAlertSecondButtonReturn);
    NSDictionary *keep = PendingCommand(@"keep_agent_tab");
    CHECK([keep[@"id"] isEqual:@"saved"] && [keep[@"space"] isEqual:@"one"] && [keep[@"profile"] isEqual:@"sample"]);
    CHECK([keep[@"open"] boolValue] && [keep[@"epoch"] isEqual:@42]);
    NSInteger selected = one->_table.selectedRow;
    CompleteCommand(@{@"agentTabs":@[], @"kept":keep});
    CHECK(TabForId(one, @"saved") && !TabForId(two, @"saved") && !gViews[@"saved"]);
    CHECK([one->_activeTab isEqual:@"one"] && one->_table.selectedRow == selected && one->_table.numberOfRows == 2);

    // Changing tabs and coming back is still a new interaction.
    AgentPicker(one, @"late");
    AnswerPicker(window, NSAlertSecondButtonReturn);
    keep = PendingCommand(@"keep_agent_tab");
    SelectTab(one, @"saved");
    SelectTab(one, @"one");
    Choose(window, ^{ CompleteCommand(@{@"agentTabs":@[], @"kept":keep}); });
    CHECK(TabForId(one, @"late") && !gViews[@"late"] && [one->_activeTab isEqual:@"one"]);

    NSMutableDictionary *original = one->_space;
    NSMutableDictionary *other = [one makeEmptySpaceForProfile:ProfileForId(@"sample") title:@"Reading"];
    RebuildSpaceChoices(one);
    AgentPicker(one, @"previous-space");
    AnswerPicker(window, NSAlertSecondButtonReturn);
    keep = PendingCommand(@"keep_agent_tab");
    SwitchToSpace(one, other);
    Choose(window, ^{ CompleteCommand(@{@"agentTabs":@[], @"kept":keep}); });
    CHECK(one->_space == other && !TabForId(one, @"previous-space") && !gViews[@"previous-space"]);
    SwitchToSpace(one, original);
    CHECK(TabForId(one, @"previous-space") && [one->_activeTab isEqual:@"one"] && !gViews[@"previous-space"]);

    AgentPicker(one, @"typing");
    AnswerPicker(window, NSAlertSecondButtonReturn);
    keep = PendingCommand(@"keep_agent_tab");
    CHECK([window makeFirstResponder:one->_address]);
    NSTextView *editor = (NSTextView *)one->_address.currentEditor;
    editor.string = @"unfinished address";
    [editor setMarkedText:@"かな" selectedRange:NSMakeRange(1, 0) replacementRange:NSMakeRange(3, 3)];
    NSString *draft = [editor.string copy];
    NSRange selection = editor.selectedRange, mark = editor.markedRange;
    Choose(window, ^{ CompleteCommand(@{@"agentTabs":@[], @"kept":keep}); });
    CHECK(TabForId(one, @"typing") && !gViews[@"typing"] && [one->_activeTab isEqual:@"one"]);
    CHECK([one->_chatInput.stringValue isEqual:@"Unsent reply"] && editor == window.firstResponder);
    CHECK([editor.string isEqual:draft] && NSEqualRanges(editor.selectedRange, selection));
    CHECK(editor.hasMarkedText && NSEqualRanges(editor.markedRange, mark));
    CHECK(![one control:one->_address textView:editor doCommandBySelector:@selector(insertNewline:)]);
    CHECK(!gUiRequest && editor.hasMarkedText);
    [editor unmarkText];

    // A resolved address belongs to the text and window that submitted it.
    Choose(window, ^{ [one navigate:nil]; });
    PendingCommand(@"address");
    NSDictionary *address = @{@"address":@"about:blank", @"tab":@"one"};
    editor.string = @"new text";
    Choose(window, ^{ CompleteCommand(address); });
    CHECK(editor == window.firstResponder && [editor.string isEqual:@"new text"]);
    Choose(window, ^{ [one navigate:nil]; });
    Choose(two->_window, ^{ CompleteCommand(address); });
    CHECK(editor == window.firstResponder && [editor.string isEqual:@"new text"]);
    Choose(window, ^{ [one navigate:nil]; });
    editor.selectedRange = NSMakeRange(2, 2);
    Choose(window, ^{ CompleteCommand(address); });
    CHECK(editor == window.firstResponder && NSEqualRanges(editor.selectedRange, NSMakeRange(2, 2)));
    Choose(window, ^{
        OpenChooser(one, ChoiceAddress);
        RankChoices(one);
        PendingCommand(@"suggestions");
        OpenChooser(one, ChoiceAddress);
        CompleteCommand(@{@"order":@[@0]});
        CHECK(one->_chooser.pending && !one->_chooser.results.count);
        RankChoices(one);
        CompleteCommand(@{@"order":@[@0]});
        CHECK(!one->_chooser.pending && one->_chooser.results.count == 1 && editor == window.firstResponder);
    });
    Choose(window, ^{
        [editor doCommandBySelector:@selector(insertNewline:)];
        CHECK([PendingCommand(@"address")[@"input"] isEqual:@"new text"]);
        CompleteCommand(address);
    });
    CHECK(!one->_address.stringValue.length && !one->_address.currentEditor);
    Choose(window, ^{
        CHECK([window makeFirstResponder:one->_address]);
        NSTextView *field = (id)one->_address.currentEditor;
        field.string = @"field action";
        [field insertNewline:nil];
        CHECK([PendingCommand(@"address")[@"input"] isEqual:@"field action"]);
        CompleteCommand(address);
        CHECK(!one->_address.stringValue.length && !one->_address.currentEditor);
    });

    AgentPicker(one, @"open");
    FinishPicker(window, window);
    NSDictionary *open = PendingCommand(@"keep_agent_tab");
    Choose(window, ^{ CompleteCommand(@{@"agentTabs":@[], @"kept":open}); });
    CHECK([one->_activeTab isEqual:@"open"] && gViews[@"open"] && !confirmation && orders == initialOrders);
    SelectTab(one, @"one");
    CHECK([one->_chatInput.stringValue isEqual:@"Unsent reply"] && [two->_activeTab isEqual:otherTab]);

    CrabWebView *web = (CrabWebView *)gViews[@"one"];
    Until(^BOOL{ return !web.loading && [web.URL.absoluteString isEqual:@"about:blank"]; });
    NSURL *destination = [NSURL URLWithString:@"https://example.invalid/ignored"];
    NSUInteger count = one->_tabs.count;
    Choose(window, ^{ RequestLink(web, destination, @"link", @"GET", nil); });
    PendingCommand(@"link");
    CHECK([window makeFirstResponder:one->_address]);
    NSTextView *typing = (id)one->_address.currentEditor;
    typing.string = @"still typing";
    Choose(window, ^{ CompleteCommand(@{@"link":@"background"}); });
    CHECK(one->_tabs.count == count && [web.blockedLink[@"destination"] isEqual:destination.absoluteString]);
    CHECK(typing == window.firstResponder && [typing.string isEqual:@"still typing"]);
    [one dismissPopup:nil];
    CHECK([window makeFirstResponder:web]);
    Choose(window, ^{
        RequestLink(web, destination, @"link", @"GET", nil);
        CompleteCommand(@{@"link":@"background"});
    });
    CHECK(one->_tabs.count == count + 1 && [one->_activeTab isEqual:@"one"]);
    CHECK(!gViews[one->_tabs.lastObject[@"id"]] && [one->_tabs.lastObject[@"url"] isEqual:destination.absoluteString]);
    puts("Delayed commands: sheets, inactive and minimized windows, tab and space changes, IME, suggestions and explicit open passed.");
}

static void TestWorkReplies(void) {
    CrabWindowController *ui = WindowWithID(@"one"), *other = WindowWithID(@"two");
    TestWorkPanel *host = [TestWorkPanel new];
    ui->_pageThreadPanel = host;
    ui->_pageThreadText = [[NSTextView alloc] initWithFrame:NSMakeRect(0,0,600,240)];
    ui->_pageThreadText.editable = NO;
    host.contentView = ui->_pageThreadText;
    ui->_pageThreadTabId = ui->_activeTab;
    NSDictionary *turn = @{@"id":@"pt_test", @"state":@"answered", @"question":@"First?", @"answer":@"A first reply",
        @"recipientSessionID":@"agent", @"answeredAt":@1, @"createdAt":@1};
    NSDictionary *session = @{@"id":@"ps_one", @"tabId":@"one", @"turns":@[turn]};
    CHECK(WritePrivateJSON(PageSessionsPath(), @{@"sessions":@[session]}));
    RefreshPageThreadPanel(ui);
    CHECK([ui->_latestAnswerId isEqual:@"pt_test"] && UnreadCountForTab(@"one") == 1);
    Choose(host, ^{ RefreshPageThreadPanel(ui); });
    CHECK(!UnreadCountForTab(@"one"));
    [ui keepReply:nil];
    CHECK(!confirmation);
    void (^keep)(void) = ^{
        Choose(host, ^{ [ui keepReply:nil]; });
        AnswerPicker(host, NSAlertFirstButtonReturn);
        CHECK([PendingCommand(@"keep_reply")[@"tab"] isEqual:@"one"]);
    };
    NSDictionary *item = @{@"id":@"work_kept_pt_test", @"title":@"First?", @"summary":@"A first reply",
        @"revision":@1, @"state":@"readyForReview", @"authorSessionID":@"agent"};
    keep();
    Choose(other->_window, ^{ CompleteCommand(@{@"error":@"Wrong window"}); });
    CHECK(!host.dismissed && !ui->_workSwitcher.selectedSegment);
    CHECK([host makeFirstResponder:ui->_pageThreadText]);
    keep();
    ui->_pageThreadText.selectedRange = [ui->_pageThreadText.string rangeOfString:@"first reply"];
    Choose(host, ^{ DeliverCommand(@{@"item":item}); });
    CHECK(!host.dismissed && !ui->_workSwitcher.selectedSegment && ui->_pageThreadText.selectedRange.length);
    PendingCommand(@"work_sync");
    CompleteCommand(@{@"attention":@1});
    keep();
    DeliverCommand(@{@"item":item});
    CHECK(!host.dismissed && !ui->_workSwitcher.selectedSegment && !ui->_selectedWorkId);
    CHECK(![PendingCommand(@"work_sync")[@"acknowledge"] boolValue]);
    CompleteCommand(@{@"items":@[item], @"attention":@1});
    CHECK(!ui->_workAttention.hidden && !other->_workAttention.hidden && !ui->_workSwitcher.selectedSegment);
    keep();
    Choose(host, ^{ DeliverCommand(@{@"item":item}); });
    CHECK(host.dismissed && ui->_workSwitcher.selectedSegment == 1 && !ui->_sideWork.hidden);
    CHECK(![PendingCommand(@"work_sync")[@"acknowledge"] boolValue]);
    CompleteCommand(@{@"items":@[item], @"attention":@1});
    CHECK([ui->_sideWorkPicker.selectedItem.representedObject isEqual:item]);
    NSRange selection = [ui->_sideWorkText.string rangeOfString:@"A first reply"];
    CHECK(selection.location != NSNotFound);
    ui->_sideWorkText.selectedRange = selection;
    // An inbox update while inactive leaves the current claim and selection intact.
    gWorkStamp = nil;
    SyncWorkInbox(ui, NO);
    CHECK(![PendingCommand(@"work_sync")[@"acknowledge"] boolValue]);
    CompleteCommand(@{@"items":@[item, @{@"id":@"more", @"title":@"Another item", @"revision":@1}], @"attention":@2});
    CHECK([ui->_sideWorkPicker.selectedItem.representedObject isEqual:item]);
    CHECK(NSEqualRanges(ui->_sideWorkText.selectedRange, selection));
    Choose(ui->_window, ^{ [ui dismissWork:nil]; });
    CHECK([PendingCommand(@"work_sync")[@"acknowledge"] boolValue]);
    CompleteCommand(@{@"attention":@0});
    CHECK(ui->_workAttention.hidden && other->_workAttention.hidden);
    // A review cannot follow focus into a different window.
    Choose(ui->_window, ^{ [ui reviewItem:item decision:@"approved" label:@"Approve" window:ui->_window]; });
    CHECK(ui->_reviewSheet && !ShellMayEdit());
    AnswerPicker(other->_window, NSAlertFirstButtonReturn);
    CHECK(!gUiRequest && !ui->_reviewSheet);
    ui->_workSwitcher.selectedSegment = 0;
    [ui switchAgentView:nil];

    // Private results stay with their original page, including while a
    // different tab is selected. Closing it cannot resurrect an inbox.
    NSMutableDictionary *profile = ProfileForId(@"sample");
    profile[@"isIncognito"] = @YES;
    host.dismissed = NO;
    NSMutableDictionary *local = [turn mutableCopy];
    local[@"id"] = @"pt_private_test";
    gPrivatePageSessions = [@{@"ps_one":@{@"id":@"ps_one", @"tabId":@"one", @"isPrivate":@YES, @"turns":@[local]}} mutableCopy];
    RefreshPageThreadPanel(ui);
    NSMutableDictionary *privateItem = [item mutableCopy];
    privateItem[@"id"] = @"work_private_kept_pt_private_test";
    privateItem[@"isPrivate"] = @YES;
    keep();
    CHECK([PendingCommand(@"keep_reply")[@"is_private"] boolValue]);
    SelectTab(ui, @"saved");
    CompleteCommand(@{@"item":privateItem});
    CHECK(!ScopedWork(ui).count && [gPrivateWork[@"ps_one"] containsObject:privateItem]);
    CHECK(!host.dismissed && !ui->_workSwitcher.selectedSegment);
    SelectTab(ui, @"one");
    Choose(ui->_window, ^{ [ui reviewItem:privateItem decision:@"approved" label:@"Approve" window:ui->_window]; });
    AnswerPicker(ui->_window, NSAlertFirstButtonReturn);
    CHECK(gUiRequest && gUiReply);
    NSMutableDictionary *updated = [privateItem mutableCopy];
    updated[@"state"] = @"approved";
    updated[@"revision"] = @2;
    [gPrivatePageSessions removeObjectForKey:@"ps_one"];
    [gPrivateWork removeObjectForKey:@"ps_one"];
    CompleteCommand(@{@"item":updated});
    CHECK(!gPrivateWork[@"ps_one"] && ![gWorkItems containsObject:updated]);
    profile[@"isIncognito"] = @NO;
    ui->_pageThreadText = nil;
    ui->_pageThreadPanel = nil;
    ui->_pageThreadTabId = nil;
    CHECK([ui->_chatInput.stringValue isEqual:@"Unsent reply"]);
    puts("Work: only the chosen thread switches panes; inactive updates preserve unread counts, drafts and selection.");
}
