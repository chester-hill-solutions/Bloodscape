static void TestNamingSheets(void) {
    CrabWindowController *ui = WindowWithID(@"one"), *other = WindowWithID(@"two");
    NSWindow *window = ui->_window;
    NSMutableDictionary *space = ui->_space, *profile = ProfileForId(@"sample");
    NSString *tabID = ui->_activeTab;
    NSMutableDictionary *tab = (id)TabForId(ui, tabID);
    NSDictionary *original = tab.copy;
    NSMutableArray *ops = gOps;
    gOps = [NSMutableArray array];
    NSUInteger before = gProfiles.count, spaces = [profile[@"spaces"] count];
    CrabNameField *(^ask)(NSInteger, NSString *) = ^CrabNameField *(NSInteger tag, NSString *text) {
        Choose(window, ^{
            if (tag) [ui handleProfileMenuTag:tag];
            else [ui renameTab:nil];
        });
        CrabNameField *field = (id)confirmation.window.initialFirstResponder;
        CHECK([field isKindOfClass:CrabNameField.class] && field.accessibilityLabel.length);
        field.stringValue = text;
        [field controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:field]];
        return field;
    };
    [ui renameTab:nil];
    Choose(other->_window, ^{ [ui handleProfileMenuTag:1001]; });
    minimized = window;
    Choose(window, ^{ [ui handleProfileMenuTag:1002]; });
    minimized = nil;
    CHECK(!confirmation);
    CHECK([window makeFirstResponder:ui->_address]);
    NSTextView *editor = (id)ui->_address.currentEditor;
    [editor setMarkedText:@"京都" selectedRange:NSMakeRange(1,0) replacementRange:editor.selectedRange];
    Choose(window, ^{ [ui renameTab:nil]; });
    CHECK(!confirmation && editor.hasMarkedText && editor == window.firstResponder);
    [editor unmarkText];
    DismissChooser(ui, NO);
    CHECK([window makeFirstResponder:gViews[tabID]]);
    UpdateAddress(ui);
    for (NSNumber *tag in @[@0,@1001,@1002,@1004,@1005]) {
        CHECK(ask(tag.integerValue, @"Proposed").save.enabled);
        AnswerPicker(window, NSAlertSecondButtonReturn);
        ask(tag.integerValue, @"Ignored");
        AnswerPicker(other->_window, NSAlertFirstButtonReturn);
        CHECK(!gOps.count && ui->_space == space && [tab isEqual:original]);
    }
    CHECK(gProfiles.count == before && [profile[@"spaces"] count] == spaces);
    CHECK(!ask(1002, @"  saMPle ").save.enabled);
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK(!ask(1005, [@"" stringByPaddingToLength:34 withString:@"é" startingAtIndex:0]).save.enabled);
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK(!ask(0, @"https://review.example.test/oauth?code=example").save.enabled);
    AnswerPicker(window, NSAlertFirstButtonReturn);
    ask(0, @"Stale");
    gTabDocumentVersions[tabID] = @([gTabDocumentVersions[tabID] unsignedLongLongValue]+1);
    AnswerPicker(window, NSAlertFirstButtonReturn);
    ask(1005, @"Earlier name");
    profile[@"name"] = @"Edited elsewhere";
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK([profile[@"name"] isEqual:@"Edited elsewhere"] && !gOps.count && [tab isEqual:original]);
    profile[@"name"] = @"Sample";
    ask(0, @"  Notes  ");
    NSResponder *responder = window.firstResponder;
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK([tab[@"title"] isEqual:@"Notes"] && [tab[@"renamed"] boolValue] && [window.title containsString:@"Notes"]);
    CHECK(window.firstResponder == responder && [gOps.lastObject[@"tab_id"] isEqual:tabID]);
    [tab setDictionary:original];
    UpdateWindowTitle(ui);
    ask(1004, @"Research");
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK([space[@"title"] isEqual:@"Research"] && [gOps.lastObject[@"kind"] isEqual:@"rename_space"]);
    space[@"title"] = @"one";
    ask(1005, @"Office");
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK([profile[@"name"] isEqual:@"Office"] && [other->_space[@"profileName"] isEqual:@"Office"]);
    ask(1005, @"Sample");
    AnswerPicker(window, NSAlertFirstButtonReturn);
    ask(1001, @"Another space");
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK([ui->_space[@"title"] isEqual:@"Another space"] && [ui->_space[@"profileId"] isEqual:@"sample"]);
    NSDictionary *added = ui->_space;
    SwitchToSpace(ui, space);
    [(NSMutableArray *)profile[@"spaces"] removeObjectIdenticalTo:added];
    ask(1002, @"Another profile");
    AnswerPicker(window, NSAlertFirstButtonReturn);
    NSMutableDictionary *made = ProfileForId(ui->_space[@"profileId"]);
    CHECK(gProfiles.count == before+1 && [made[@"name"] isEqual:@"Another profile"] && [made[@"storageID"] hasPrefix:@"web_"]);
    SwitchToSpace(ui, space);
    [gProfiles removeObjectIdenticalTo:made];
    RefreshProfileMenus();
    CHECK([ui->_activeTab isEqual:tabID] && [profile[@"spaces"] count] == spaces && [profile[@"name"] isEqual:@"Sample"]);
    gOps = ops;
    puts("Naming: tab, space, profile, duplicate validation, document changes, IME and cancellation passed.");
}

// Commands are initiated from real, offscreen AppKit controls. The stand-in
// for Blood returns only the revision and count, never any browsing data.
static void TestHistoryReview(void) {
    CrabWindowController *ui = WindowWithID(@"one"), *other = WindowWithID(@"two");
    NSMutableArray *history = gHistory, *ops = gOps;
    NSString *kind = ui->_libraryKind, *query = ui->_libraryQuery;
    NSPanel *previous = ui->_libraryPanel;
    TestWorkPanel *panel = [TestWorkPanel new];
    ui->_libraryPanel = panel;
    ui->_libraryKind = @"history";
    ui->_libraryQuery = @"hidden by filter";
    NSDictionary *unrelated = @{@"profileID":@{@"rawValue":@"work"}, @"url":@"https://other.test"};
    NSDictionary *bookmark = @{@"kind":@"bookmark_add", @"profile_id":@"sample", @"url":@"https://kept.test"};
    gHistory = [@[unrelated] mutableCopy];
    gOps = [@[bookmark] mutableCopy];
    RecordHistoryVisit(ui->_activeTab, @"https://first.test", @"First");
    RefreshLibraryTable(ui);
    CHECK(gHistory.count == 2 && gOps.count == 2 && !ui->_libraryRows.count);
    NSDictionary *review = @{@"revision":@"one", @"count":@4, @"cleared":@NO};
    NSDictionary *cleared = @{@"revision":@"one", @"count":@4, @"cleared":@YES};
    void (^start)(void) = ^{
        [ui libraryClearHistory:nil];
        NSDictionary *packet = PendingCommand(@"history_review");
        CHECK([packet[@"profile"] isEqual:@"sample"] && packet.count == 2);
    };
    void (^ask)(void) = ^{
        Choose(panel, ^{ start(); CompleteCommand(review); });
        CHECK([confirmation.messageText containsString:@"Sample"] && [confirmation.buttons.firstObject.title isEqual:@"Cancel"]);
        CHECK(confirmation.buttons[1].hasDestructiveAction && !confirmation.buttons[1].keyEquivalent.length);
    };
    void (^confirm)(void) = ^{
        ask();
        AnswerPicker(panel, NSAlertSecondButtonReturn);
        Choose(panel, ^{
            NSDictionary *packet = PendingCommand(@"history_clear");
            CHECK([packet[@"profile"] isEqual:@"sample"] && [packet[@"revision"] isEqual:@"one"] && packet.count == 3);
        });
    };
    [ui libraryClearHistory:nil];
    Choose(other->_window, ^{ [ui libraryClearHistory:nil]; });
    minimized = ui->_window;
    Choose(panel, ^{ [ui libraryClearHistory:nil]; });
    minimized = nil;
    CHECK(!gUiRequest && !confirmation);
    Choose(panel, start);
    Choose(other->_window, ^{ CompleteCommand(review); });
    Choose(panel, start);
    ++gInputRevision;
    Choose(panel, ^{ CompleteCommand(review); });
    CHECK(!confirmation);
    ask();
    AnswerPicker(panel, NSAlertFirstButtonReturn);
    ask();
    AnswerPicker(other->_window, NSAlertSecondButtonReturn);
    ask();
    ui->_libraryKind = @"bookmarks";
    AnswerPicker(panel, NSAlertSecondButtonReturn);
    ui->_libraryKind = @"history";
    ask();
    ui->_space[@"profileId"] = @"another";
    AnswerPicker(panel, NSAlertSecondButtonReturn);
    ui->_space[@"profileId"] = @"sample";
    CHECK(!gUiRequest && gHistory.count == 2 && gOps.count == 2);
    ask();
    RecordHistoryVisit(other->_activeTab, @"https://second.test", @"Another window");
    AnswerPicker(panel, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest && gHistory.count == 3 && [panel.subtitle containsString:@"wasn’t cleared"]);
    ask();
    AnswerPicker(panel, NSAlertSecondButtonReturn);
    CHECK(gUiMaySend && gUiRequest);
    NSMutableData *out = [NSMutableData dataWithLength:gUiRequest.length];
    Choose(other->_window, ^{ CHECK(!crab_ui_read_request(out.mutableBytes, out.length)); });
    CompleteCommand(@{});
    confirm();
    Choose(panel, ^{ CompleteCommand(@{}); });
    CHECK(gHistory.count == 3 && gOps.count == 3 && [panel.subtitle containsString:@"wasn’t cleared"]);
    confirm();
    Choose(panel, ^{ CompleteCommand(cleared); });
    CHECK(gHistory.count == 1 && gHistory.firstObject == unrelated && [gOps isEqual:@[bookmark]]);
    CHECK([panel.subtitle containsString:@"history cleared"] && [ui->_libraryQuery isEqual:@"hidden by filter"]);
    RecordHistoryVisit(ui->_activeTab, @"https://first.test", @"First");
    confirm();
    RecordHistoryVisit(other->_activeTab, @"https://first.test", @"Newer");
    Choose(other->_window, ^{ CompleteCommand(cleared); });
    CHECK(gHistory.count == 2 && [gHistory.firstObject[@"title"] isEqual:@"Newer"] && gOps.count == 2);
    CHECK(!panel.subtitle.length && !other->_window.attachedSheet);
    gOps = ops;
    gHistory = history;
    ui->_libraryPanel = previous;
    ui->_libraryKind = kind;
    ui->_libraryQuery = query;
    RefreshLibraryTable(ui);
    puts("History: wrong panel, stale review, filter, profile, later visits and confirmed deletion passed.");
}

// Intercept the final load so a successful Library action cannot leave the
// fixture. Use real table selections, field editors and browser controls.
@interface TestLibraryPage : CrabWebView
@property(nonatomic,copy) NSURLRequest *opened;
@end
@implementation TestLibraryPage
- (WKNavigation *)loadRequest:(NSURLRequest *)request {
    CHECK(!_opened);
    _opened = request;
    return nil;
}
@end

static void TestLibraryActions(void) {
    CrabWindowController *ui = WindowWithID(@"one");
    NSWindow *window = ui->_window, *other = WindowWithID(@"two")->_window;
    NSString *tab = ui->_activeTab, *kind = ui->_libraryKind, *query = ui->_libraryQuery;
    WKWebView *original = gViews[tab];
    NSMutableArray *bookmarks = gBookmarks, *downloads = gDownloads, *ops = gOps;
    NSUInteger count = ui->_tabs.count;
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    TestLibraryPage *page = [[TestLibraryPage alloc] initWithFrame:NSMakeRect(0,0,440,320) configuration:config];
    page.tabID = tab;
    NSURL *before = [NSURL URLWithString:@"https://reading.example.test/current"];
    [page loadHTMLString:@"<title>Reading</title>" baseURL:before];
    Until(^BOOL{ return !page.loading && [page.URL isEqual:before]; });
    gViews[tab] = page;
    [window.contentView addSubview:page];
    CHECK([window makeFirstResponder:page]);
    UpdateAddress(ui);
    [ui buildLibraryPanel];
    NSPanel *real = ui->_libraryPanel;
    TestWorkPanel *panel = [TestWorkPanel new];
    panel.contentView = real.contentView;
    ui->_libraryPanel = panel;
    NSDictionary *profile = @{@"rawValue":@"sample"};
    NSString *target = @"https://library.example.test/read?a=one%20two#part";
    NSDictionary *a = @{@"id":@"b-1", @"url":@"https://older.example.test", @"profileID":profile};
    NSDictionary *b = @{@"id":@"b-1", @"url":target, @"profileID":profile};
    gBookmarks = [@[a,b] mutableCopy];
    gOps = [NSMutableArray array];
    ui->_libraryQuery = @"";
    void (^select)(NSUInteger) = ^(NSUInteger index) {
        [ui->_libraryTable selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
        CHECK(ui->_libraryTable.selectedRow == (NSInteger)index);
    };
    void (^open)(void) = ^{ [ui libraryOpenSelected:ui->_libraryOpenButton]; };
    Choose(panel, ^{ [ui showBookmarks:nil]; });
    CHECK(ui->_libraryRows.count == 2 && !ui->_libraryOpenButton.enabled);
    ui->_librarySearch.stringValue = @"missing";
    Choose(panel, ^{ [ui librarySearchChanged:nil]; });
    CHECK(!ui->_libraryRows.count && !ui->_libraryNotice.hidden && [ui->_libraryNotice.stringValue containsString:@"No matches"]);
    ui->_librarySearch.stringValue = @"";
    Choose(panel, ^{ [ui librarySearchChanged:nil]; });
    CHECK(ui->_libraryNotice.hidden);
    select(1);
    RefreshLibraryTable(ui);
    CHECK(ui->_libraryTable.selectedRow == 1 && ui->_libraryOpenButton.enabled);
    Choose(other, ^{ [ui showHistory:nil]; [ui navigate:nil]; [ui toggleBookmark:nil]; open(); [ui libraryRemoveSelected:nil]; });
    minimized = window;
    Choose(panel, open);
    minimized = nil;
    Choose(panel, ^{ [ui libraryOpenSelected:ui->_libraryTable]; });
    CHECK(!page.opened && !panel.dismissed && !gUiRequest && !gOps.count && [ui->_libraryKind isEqual:@"bookmarks"]);
    [gBookmarks removeObjectIdenticalTo:b];
    Choose(panel, open);
    CHECK(!page.opened && !panel.dismissed && ui->_libraryTable.selectedRow == -1);
    CHECK([panel.subtitle containsString:@"changed"] && !gUiRequest);
    [gBookmarks addObject:b];
    RefreshLibraryTable(ui);
    select(1);
    NSString *pid = ui->_space[@"profileId"];
    ui->_space[@"profileId"] = @"another";
    Choose(panel, ^{ [ui libraryRemoveSelected:nil]; });
    ui->_space[@"profileId"] = pid;
    CHECK(gBookmarks.count == 2 && !gOps.count);
    for (NSString *invalid in @[@"text for a search", @"file:///private", @"https://guest@example.test/",
                                @"https://review.example.test/oauth?code=example"]) {
        [gBookmarks addObject:@{@"id":@"invalid", @"profileID":profile, @"url":invalid}];
        RefreshLibraryTable(ui);
        select(2);
        Choose(panel, open);
        CHECK(!page.opened && !gUiRequest && !panel.dismissed && [ui->_address.stringValue isEqual:before.absoluteString]);
        [gBookmarks removeLastObject];
    }
    RefreshLibraryTable(ui);
    select(1);
    CHECK(QueueUIRequest(Encoded(@{@"kind":@"agent_tabs"}), ^(NSDictionary *reply) { (void)reply; }));
    Choose(panel, open);
    CHECK(!page.opened && !panel.dismissed && [panel.subtitle containsString:@"in progress"]);
    CompleteCommand(@{});

    CHECK([window makeFirstResponder:ui->_address]);
    NSTextView *editor = (id)ui->_address.currentEditor;
    editor.string = @"Unsubmitted search";
    OpenChooser(ui,ChoiceAddress);
    NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(-10,-10)
        modifierFlags:0 timestamp:0 windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
    CHECK(!ChooserContainsClick(ui,click) && !ui->_chooser && editor == window.firstResponder);
    [editor setMarkedText:@"かな" selectedRange:NSMakeRange(1,0) replacementRange:NSMakeRange(2,2)];
    NSString *draft = [editor.string copy];
    NSRange mark = editor.markedRange, selection = editor.selectedRange;
    UpdateLibraryButtons(ui);
    CHECK([ui->_libraryOpenButton.title containsString:@"Background"]);
    Choose(panel, open);
    NSDictionary *background = ui->_tabs.lastObject;
    CHECK(!page.opened && !gUiRequest && !panel.dismissed && ui->_tabs.count == count+1);
    CHECK([ui->_activeTab isEqual:tab] && [background[@"url"] isEqual:target] && !gViews[background[@"id"]]);
    CHECK(editor == window.firstResponder && [editor.string isEqual:draft] && editor.hasMarkedText);
    CHECK(NSEqualRanges(editor.markedRange,mark) && NSEqualRanges(editor.selectedRange,selection));
    [editor unmarkText];
    CHECK([window makeFirstResponder:page]);
    ui->_address.stringValue = @"Unsubmitted search";
    CHECK([Shell(@"state", @"one")[@"address"] isEqual:before.absoluteString]);
    [ui->_tabs removeLastObject];
    [ui->_table noteNumberOfRowsChanged];
    UpdateAddress(ui);
    CHECK(page.window == window);
    CHECK(!EditingText(window) && !ui->_chooser);
    CHECK(!LibraryOpensInBackground(ui));
    CHECK(ui->_libraryTable.selectedRow == 1 && ui->_libraryRows[1] == b);
    expectedHandoff = window;
    Choose(panel, open);
    CHECK(!expectedHandoff);
    CHECK(panel.dismissed);
    CHECK([page.opened.URL.absoluteString isEqual:target]);
    CHECK([ui->_address.stringValue isEqual:target] && !gUiRequest && [ui->_activeTab isEqual:tab]);
    panel.dismissed = NO;
    NSString *file = CooperationFilePath();
    CHECK([NSFileManager.defaultManager fileExistsAtPath:file]);
    NSMutableDictionary *record = [@{@"profileID":profile, @"id":@"d", @"state":@"receiving",
        @"destination":[NSURL fileURLWithPath:file].path} mutableCopy];
    gDownloads = [NSMutableArray arrayWithObject:record];
    Choose(panel, ^{ [ui showDownloads:nil]; });
    select(0);
    CHECK(!ui->_libraryOpenButton.enabled && !ui->_libraryRemoveButton.enabled);
    Choose(panel, ^{ [ui libraryRemoveSelected:nil]; });
    CHECK(gDownloads.count == 1 && !gOps.count && !RevealableDownload(record));
    record[@"state"] = @"canceled";
    CHECK(!RevealableDownload(record));
    record[@"state"] = @"completed";
    CHECK(RevealableDownload(record));
    NSView *root = panel.contentView;
    panel.contentView = nil;
    real.contentView = root;
    ui->_libraryPanel = real;
    ui->_libraryKind = kind;
    ui->_libraryQuery = query;
    gBookmarks = bookmarks;
    gDownloads = downloads;
    gOps = ops;
    gViews[tab] = original;
    [page removeFromSuperview];
    CHECK([window makeFirstResponder:original]);
    UpdateAddress(ui);
    RefreshLibraryTable(ui);
    puts("Library: exact selection, profile, duplicate IDs, IME, background tab, explicit open and finished files passed.");
}

static void TestSavedConversations(NSString *executable) {
    CrabWindowController *ui = WindowWithID(@"one"), *other = WindowWithID(@"two");
    NSString *support = gSupportPath, *kind = ui->_libraryKind, *query = ui->_libraryQuery;
    NSString *active = ui->_activeTab, *draft = ui->_chatInput.stringValue, *error = gConversationsArchiveError;
    NSString *tab = @"open";
    CHECK(TabForId(ui, tab) && draft.length);
    NSPanel *previous = ui->_libraryPanel;
    TestWorkPanel *panel = [TestWorkPanel new];
    ui->_libraryPanel = panel;
    ui->_libraryKind = @"saved";
    ui->_libraryQuery = @"";
    NSMutableArray *saved = gSavedConversations;
    NSMutableDictionary *drafts = gChatDrafts, *questions = gDraftQuestions;
    NSMutableSet *edited = gChatDraftEdited;
    gChatDrafts = [NSMutableDictionary dictionary];
    gDraftQuestions = [NSMutableDictionary dictionary];
    gChatDraftEdited = [NSMutableSet set];
    gSupportPath = [support stringByAppendingPathComponent:@"saved-test"];
    CHECK([NSFileManager.defaultManager createDirectoryAtPath:gSupportPath withIntermediateDirectories:NO attributes:nil error:nil]);
    gPageStamp = nil;
    NSString *longAnswer = [[@"" stringByPaddingToLength:9200 withString:@"passage " startingAtIndex:0] stringByAppendingString:@"end 🦀"];
    NSDictionary *(^make)(NSString *, NSString *) = ^NSDictionary *(NSString *tid, NSString *text) {
        return @{@"id":[@"ps_" stringByAppendingString:tid], @"tabId":tid, @"profileId":@"sample", @"draft":text,
            @"requests":@[@{@"id":[@"pt_" stringByAppendingString:tid], @"question":@"Can I read it?",
                @"answer":longAnswer, @"state":@"answered", @"context":@{@"text":@"Snapshot"}}]};
    };
    CHECK(!WriteConversationsRoot([@{@"schemaVersion":@1, @"threads":@[make(active,@"Archived draft"), make(tab,@"京都"), make(@"closed",@"Closed")]} mutableCopy]));
    RefreshLibraryTable(ui);
    CHECK(ui->_libraryRows.count == 3);
    NSDictionary *archived = ui->_libraryRows[0], *target = ui->_libraryRows[1], *closed = ui->_libraryRows[2];
    NSDictionary *success = @{@"opened":@YES};
    void (^open)(NSDictionary *, BOOL) = ^(NSDictionary *row, BOOL restore) {
        Choose(panel, ^{
            OpenSavedThread(ui, row);
            NSDictionary *packet = PendingCommand(@"conversation_open");
            CHECK([packet[@"thread"] isEqual:row] && [packet[@"restore"] boolValue] == restore);
        });
    };
    Choose(other->_window, ^{ OpenSavedThread(ui, target); [ui toggleSaveConversation:nil]; });
    minimized = ui->_window;
    Choose(panel, ^{ OpenSavedThread(ui, target); });
    minimized = nil;
    CHECK(!gUiRequest && !confirmation && !gChatDraftEdited.count);
    open(closed, NO);
    Choose(other->_window, ^{ CompleteCommand(success); });
    CHECK(!confirmation && !panel.dismissed);
    for (NSDictionary *row in @[closed,archived]) {
        open(row, NO);
        Choose(panel, ^{ CompleteCommand(success); });
        NSScrollView *scroll = (id)confirmation.accessoryView;
        NSTextView *text = scroll.documentView;
        CHECK(scroll.hasVerticalScroller && text.selectable && !text.editable && text.accessibilityLabel.length);
        CHECK([text.string containsString:@"end 🦀"] && [text.string containsString:row[@"draft"]]);
        CHECK([ui->_activeTab isEqual:active] && [ui->_chatInput.stringValue isEqual:draft]);
        AnswerPicker(panel, NSAlertFirstButtonReturn);
    }
    open(target, YES);
    Choose(panel, ^{ CompleteCommand(@{}); });
    CHECK(!gChatDrafts[tab] && !panel.dismissed && [panel.subtitle containsString:@"Couldn’t"]);
    open(target, YES);
    gTabDocumentVersions[tab] = @([gTabDocumentVersions[tab] unsignedLongLongValue]+1);
    Choose(panel, ^{
        CHECK(!gUiMaySend());
        CompleteCommand(success);
    });
    CHECK(!gChatDrafts[tab]);
    open(target, YES);
    gChatDrafts[tab] = @"Started typing";
    Choose(panel, ^{ CompleteCommand(success); });
    CHECK([gChatDrafts[tab] isEqual:@"Started typing"]);
    [gChatDrafts removeObjectForKey:tab];
    open(target, YES);
    Choose(panel, ^{ CompleteCommand(success); });
    CHECK([gChatDrafts[tab] isEqual:@"京都"] && [gDraftQuestions[tab] isEqual:@""]);
    CHECK([ui->_activeTab isEqual:active] && [ui->_chatInput.stringValue isEqual:draft] && !panel.dismissed);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:ChatLogPath()]);
    // Saving a later draft must retain archived requests absent from the page
    // store. Two debounced edits in the same window both reach the archive.
    gChatDrafts[active] = draft;
    [gChatDraftEdited addObjectsFromArray:@[active,tab]];
    gChatDrafts[tab] = @"Newer draft";
    ScheduleSavedConversationSync(ui, active);
    ScheduleSavedConversationSync(ui, tab);
    CHECK(ui->_savedSyncs.count == 2);
    Until(^BOOL{ return !ui->_savedSyncs.count; });
    LoadSavedConversationsFromDisk();
    CHECK([gSavedConversations[0][@"draft"] isEqual:draft] && [gSavedConversations[1][@"draft"] isEqual:@"Newer draft"]);
    CHECK([gSavedConversations[1][@"requests"] isEqual:target[@"requests"]]);
    CHECK(EditConversation(target, nil).length && gSavedConversations.count == 3);
    NSDictionary *fresh = gSavedConversations[1];
    gChatDrafts[tab] = @"Last edit just before Stop Saving";
    ScheduleSavedConversationSync(ui, tab);
    CHECK([RunCLI(executable, (@[@"conversations", @"stop", fresh[@"id"]]))[@"removed"] boolValue]);
    Until(^BOOL{ return !ui->_savedSyncs.count; });
    LoadSavedConversationsFromDisk();
    CHECK(gSavedConversations.count == 2 && !FindSavedThreadInArchive(gSavedConversations, fresh[@"id"], @"sample"));
    CHECK([gSavedConversations[0][@"requests"][0][@"answer"] isEqual:longAnswer]);
    Choose(ui->_window, ^{ [ui toggleSaveConversation:nil]; });
    CHECK(gSavedConversations.count == 1 && [ui->_chatInput.stringValue isEqual:draft]);
    Choose(ui->_window, ^{ [ui toggleSaveConversation:nil]; });
    CHECK(gSavedConversations.count == 2 && [gSavedConversations.lastObject[@"draft"] isEqual:draft]);
    // Simulate the stored reply returned from Blood. It belongs to this
    // page only, with no new chat log records or delivery target.
    NSDictionary *past = @{@"id":@"pt_old", @"question":@"Only here", @"answer":@"Past reply", @"state":@"answered"};
    NSDictionary *session = @{@"id":[@"ps_" stringByAppendingString:active], @"tabId":active,
        @"profileId":@"sample", @"turns":@[past]};
    CHECK(WritePrivateJSON(PageSessionsPath(), @{@"sessions":@[session]}));
    RefreshLibraryTable(ui);
    ui->_chatInput.stringValue = @"";
    [gChatDrafts removeObjectForKey:active];
    [gChatDraftEdited removeObject:active];
    open(gSavedConversations.lastObject, YES);
    Choose(panel, ^{ CompleteCommand(success); });
    CHECK([ui->_chatInput.stringValue isEqual:draft] && [gDraftQuestions[active] isEqual:@""]);
    CHECK([ui->_chatText.string containsString:@"Past reply"] && [ui->_chatText.string containsString:@"Only here"]);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:ChatLogPath()]);
    SelectTab(ui, tab);
    CHECK(![ui->_chatText.string containsString:@"Only here"]);
    SelectTab(ui, active);
    [ui->_savedSyncs removeAllObjects];
    CHECK([NSFileManager.defaultManager removeItemAtPath:gSupportPath error:nil]);
    gSupportPath = support;
    gPageStamp = nil;
    gSavedConversations = saved;
    gConversationsArchiveError = error;
    gChatDrafts = drafts;
    gDraftQuestions = questions;
    gChatDraftEdited = edited;
    ui->_chatRaw = nil;
    RefreshChatPane(ui);
    ui->_libraryPanel = previous;
    ui->_libraryKind = kind;
    ui->_libraryQuery = query;
    RefreshLibraryTable(ui);
    UpdateChatSaveButton(ui);
    puts("Saved: complete transcript, draft protection, delayed restore, per-tab autosave and stale deletion passed.");
}
