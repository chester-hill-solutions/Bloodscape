#import <PDFKit/PDFKit.h>

@interface TestPrint : NSObject
@property BOOL showsPrintPanel, showsProgressPanel;
@property(weak) NSWindow *parent;
@end
@implementation TestPrint
- (void)runOperationModalForWindow:(NSWindow *)window delegate:(id)delegate didRunSelector:(SEL)selector contextInfo:(void *)context {
    CHECK(!_parent && ChosenWindow(window) && !delegate && !selector && !context);
    CHECK(_showsPrintPanel && _showsProgressPanel);
    _parent = window;
}
@end

// Hold the result of a real, isolated WebKit read until the test delivers
// it. Actions in between use the browser's own address and chat editors.
@interface TestCapturePage : CrabWebView
@property(copy) void (^deliver)(void);
@property BOOL failSnapshot;
@property BOOL simulateLoading;
@property NSUInteger exports;
@property(strong) TestPrint *print;
@end

@implementation TestCapturePage
- (BOOL)isLoading { return _simulateLoading || super.isLoading; }
- (void)evaluateJavaScript:(NSString *)script inFrame:(WKFrameInfo *)frame inContentWorld:(WKContentWorld *)world
        completionHandler:(void (^)(id, NSError *))reply {
    CHECK(world == WKContentWorld.defaultClientWorld && !frame && reply);
    [super evaluateJavaScript:script inFrame:frame inContentWorld:world completionHandler:^(id value, NSError *error) {
        CHECK(!error && value && !self.deliver);
        self.deliver = ^{ reply(value, nil); };
    }];
}
- (void)takeSnapshotWithConfiguration:(WKSnapshotConfiguration *)config completionHandler:(void (^)(NSImage *, NSError *))reply {
    CHECK(NSEqualRects(config.rect, self.bounds));
    if (_failSnapshot) {
        _failSnapshot = NO;
        self.deliver = ^{ reply(nil, [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]); };
        return;
    }
    [super takeSnapshotWithConfiguration:config completionHandler:^(NSImage *image, NSError *error) {
        CHECK(image && !error && !self.deliver);
        self.deliver = ^{ reply(image, nil); };
    }];
}
- (NSPrintOperation *)printOperationWithPrintInfo:(NSPrintInfo *)info {
    CHECK(!_print && info.horizontalPagination == NSPrintingPaginationModeFit);
    _print = [TestPrint new];
    return (id)_print;
}
- (void)createPDFWithConfiguration:(WKPDFConfiguration *)config completionHandler:(void (^)(NSData *, NSError *))reply {
    _exports++;
    [super createPDFWithConfiguration:config completionHandler:^(NSData *data, NSError *error) {
        CHECK(data.length && !error && !self.deliver);
        self.deliver = ^{ reply(data, nil); };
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

static CrabSnip *TestSnip(CrabWindowController *ui, TestCapturePage *page) {
    NSWindow *window = ui->_window, *other = WindowWithID(@"one")->_window;
    UpdateControlAvailability(ui);
    NSButton *button = ui->_snipButton;
    CHECK(button.enabled && [button.title isEqual:@"Snip"] && [button.accessibilityLabel isEqual:button.title]);
    CHECK(button.image.valid && NSEqualSizes(button.image.size,NSMakeSize(16,16)));
    CrabPointRead *read = [CrabPointRead new];
    read.clicked = NSProcessInfo.processInfo.systemUptime;
    read.finished = YES;
    page.contextRead = read;
    NSMenu *menu = [NSMenu new];
    NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:NSZeroPoint modifierFlags:0
        timestamp:read.clicked windowNumber:window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
    // The synthetic launch omits the point hook. Supply an inert one for
    // menu construction; the completed read above needs no page script.
    NSString *hook = gSharePoint;
    gSharePoint = @"return null;";
    [page willOpenMenu:menu withEvent:click];
    gSharePoint = hook;
    NSMenuItem *snipItem = [menu itemWithTitle:button.title];
    CHECK(snipItem.target == ui && snipItem.action == button.action && button.action == @selector(snip:));
    CHECK(snipItem.image.valid && NSEqualSizes(snipItem.image.size,button.image.size));
    Choose(other, ^{ [ui snip:nil]; });
    CHECK(!ui->_markup && !page.deliver);
    Choose(window, ^{ [ui snip:nil]; });
    CHECK(ui->_markup && window.firstResponder == ui->_markup);
    DeliverRead(page, window);
    CrabMarkup *editor = ui->_markup;
    CHECK([editor current] && editor.frozen);
    Choose(window, ^{ [editor captureDetails:nil]; });
    CHECK(confirmation == editor.details);
    AnswerPicker(other, NSAlertFirstButtonReturn);
    CHECK(NSIsEmptyRect(editor.crop));
    Choose(window, ^{ [editor captureDetails:nil]; });
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK(NSEqualRects(editor.crop, editor.bounds) && editor.preview.enabled);

    // Render the real frozen image, then switch to typing while the
    // background crop is still in flight.
    Choose(window, ^{ [editor previewImage:nil]; });
    CHECK(editor.rendering && [window makeFirstResponder:ui->_address]);
    NSTextView *field = (id)ui->_address.currentEditor;
    CHECK(field && field == window.firstResponder);
    field.string = @"still writing";
    field.selectedRange = NSMakeRange(2,5);
    Until(^BOOL{ return !editor.rendering; });
    CHECK(editor.review.png.length && field == window.firstResponder);
    CHECK(NSEqualRanges(field.selectedRange, NSMakeRange(2,5)));
    NSEvent *enter = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:window.windowNumber context:nil characters:@"\r" charactersIgnoringModifiers:@"\r"
        isARepeat:NO keyCode:36];
    Choose(window, ^{ CHECK(![editor performKeyEquivalent:enter]); });
    Choose(window, ^{ [editor keyDown:enter]; });
    Choose(other, ^{ [editor attach:nil]; });
    CHECK(!gClipDrafts[page.tabID] && ui->_markup == editor);
    Choose(window, ^{ PageClipsChanged(page.tabID); });
    CHECK(!ui->_markup && field == window.firstResponder && [field.string isEqual:@"still writing"]);
    CHECK(NSEqualRanges(field.selectedRange, NSMakeRange(2,5)));

    CHECK([window makeFirstResponder:page]);
    page.failSnapshot = YES;
    Choose(window, ^{ [ui snip:nil]; });
    DeliverRead(page, other);
    CHECK(!ui->_markup && !gClipDrafts[page.tabID]);
    CHECK(!ui->_statusBanner.hidden && [ui->_statusLabel.stringValue containsString:@"capture"]);
    CHECK(ui->_reviewPopup.hidden && !ui->_dismissNotice.hidden);
    Choose(other, ^{ [ui dismissNotice:nil]; });
    CHECK(page.pageError);
    Choose(window, ^{
        BlockLink(page, PageSource(ui, page), NO);
        CHECK(page.blockedLink && [ui->_statusLabel.stringValue isEqual:@"Pop-up blocked"]);
        [ui dismissNotice:nil];
    });
    CHECK(!page.blockedLink && [ui->_statusLabel.stringValue isEqual:page.pageError]);
    Choose(window, ^{ [ui->_dismissNotice performClick:nil]; });
    CHECK(ui->_statusBanner.hidden);

    // A cancelled read cannot restore the overlay or create a draft.
    Choose(window, ^{
        [ui snip:nil];
        [ui->_markup cancelOperation:nil];
        CHECK(!ui->_markup && window.firstResponder == page);
    });
    DeliverRead(page, window);
    CHECK(!ui->_markup && !gClipDrafts[page.tabID]);
    // A deliberate Return still previews and attaches to the same chat.
    BOOL hidden = ui->_chatPane.hidden;
    ui->_chatPane.hidden = NO;
    Choose(window, ^{ [ui snip:nil]; });
    DeliverRead(page, window);
    editor = ui->_markup;
    Choose(window, ^{
        editor.crop = editor.bounds;
        [editor update];
        [editor keyDown:enter];
        CHECK(editor.rendering);
        Until(^BOOL{ return !editor.rendering; });
        CHECK(editor.review && [editor ownsFocus]);
        [editor keyDown:enter];
    });
    CHECK(!ui->_markup && gClipDrafts[page.tabID].snip == editor.review);
    CHECK(![PageSessionRecordForTab(page.tabID)[@"turns"] count]);
    DiscardClips(page.tabID);
    CHECK([window makeFirstResponder:page]);
    ui->_chatPane.hidden = hidden;
    puts("Snip: real capture, sheet ownership, background preview, draft focus and passive failure passed.");
    return editor.review;
}

// Replace the system destination picker, never its web page or PDF data.
@interface TestSavePanel : TestWorkPanel
@property(copy) NSString *nameFieldStringValue, *message;
@property(copy) NSArray *allowedFileTypes, *URLs;
@property(copy) NSURL *URL, *directoryURL;
@property BOOL canChooseFiles, canChooseDirectories, canCreateDirectories, allowsMultipleSelection;
@property(copy) void (^finish)(NSModalResponse);
@end
@implementation TestSavePanel
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))handler {
    CHECK(NSApp.active && chosenWindow == window && !self.finish);
    if (self.canChooseDirectories) CHECK(!self.canChooseFiles && !self.allowsMultipleSelection && self.canCreateDirectories);
    else if (self.canChooseFiles) CHECK(!self.allowsMultipleSelection && self.URLs.count == 1);
    else CHECK([self.allowedFileTypes isEqual:@[@"pdf"]] && [self.nameFieldStringValue isEqual:@"Page.pdf"]);
    self.finish = handler;
}
@end

static void TestPreferences(CrabWindowController *ui, TestWorkPanel *panel, NSWindow *other) {
    NSDictionary *initial = gSettings;
    NSArray *ops = gOps.copy;
    WKWebView *web = gViews[ui->_activeTab];
    double zoom = web.pageZoom;
    NSString *folder = [[NSURL fileURLWithPath:gSupportPath].path stringByAppendingPathComponent:@"Test Downloads"];
    CHECK(web && web == BNKView(ui->_activeTab) && ![NSFileManager.defaultManager fileExistsAtPath:folder]);
    CHECK([web conformsToProtocol:@protocol(BNKDownloadHost)]);
    ui->_settingsZoomField = [NSTextField new];
    ui->_settingsRestoreCheckbox = [NSButton checkboxWithTitle:@"Restore" target:nil action:nil];
    [panel.contentView addSubview:ui->_settingsSearchField];
    DisplayPreferences(ui);
    NSDictionary *original = ui->_settingsSnapshot;
    NSMutableDictionary *latest = original.mutableCopy;
    latest[@"defaultZoom"] = @1.125;
    Choose(panel, ^{
        [ui refreshPreferences];
        PendingCommand(@"settings_read");
        CompleteCommand(@{@"status":@"loaded", @"preferences":latest});
    });
    CHECK([ui->_settingsZoomField.stringValue isEqual:@"1.125"] && [ui->_settingsSnapshot isEqual:latest]);
    NSString *search = @"https://search.example.test/find?q=%s";
    ui->_settingsSearchField.stringValue = search;
    ui->_settingsRestoreCheckbox.state = NSControlStateValueOff;
    ui->_settingsDownloadField.stringValue = folder;
    CHECK(ClosingWork(ui,nil)[@"edits"][@"Settings changes"] && !ClosingWork(ui,ui->_activeTab)[@"edits"][@"Settings changes"]);
    gHiddenWindows = @[panel];
    panel.dismissed = YES;
    CHECK(ClosingWork(nil,nil)[@"edits"][@"Settings changes"]);
    panel.dismissed = NO;
    gHiddenWindows = nil;
    RefuseEdits(ui->_windowId);
    CHECK(![Shell(@"close_window",ui->_windowId)[@"ok"] boolValue] && !ui->_retired);
    CHECK(![Shell(@"quit",ui->_windowId)[@"ok"] boolValue] && !gClosed);
    void (^save)(void) = ^{ [ui settingsSave:nil]; };
    Choose(other, ^{ save(); [ui settingsCancel:nil]; });
    minimized = ui->_window;
    Choose(panel, save);
    minimized = nil;
    CHECK(!panel.dismissed && !gUiRequest);
    Choose(panel, ^{
        CHECK([panel makeFirstResponder:ui->_settingsSearchField]);
        NSTextView *editor = (id)ui->_settingsSearchField.currentEditor;
        [editor setMarkedText:@"あ" selectedRange:NSMakeRange(1,0) replacementRange:NSMakeRange(8,2)];
        save();
        [ui settingsCancel:nil];
        CHECK(editor.hasMarkedText && editor == panel.firstResponder && !gUiRequest && !panel.dismissed);
        [editor unmarkText];
        CHECK([panel makeFirstResponder:nil]);
    });
    ui->_settingsSearchField.stringValue = search;
    NSDictionary *fields = SettingsFields(ui);
    NSDictionary *desired = @{@"searchTemplate":search, @"defaultZoom":@1.125, @"downloadDir":folder, @"restoreSessionOnLaunch":@NO};
    Choose(panel, ^{
        save();
        NSDictionary *request = PendingCommand(@"settings_save");
        CHECK([request[@"previous"] isEqual:latest] && [request[@"next"] isEqual:desired]);
        CHECK(![NSFileManager.defaultManager fileExistsAtPath:folder]);
        CompleteCommand(@{@"status":@"folder", @"preferences":latest});
        CHECK([panel.subtitle containsString:@"folder"] && !panel.dismissed);
        save();
        CompleteCommand(@{});
        CHECK([panel.subtitle containsString:@"Couldn’t save"] && [fields isEqual:SettingsFields(ui)]);
        save();
        ui->_settingsZoomField.stringValue = @"1.375";
        CHECK(gUiMaySend && !gUiMaySend());
        CompleteCommand(@{});
        CHECK([ui->_settingsZoomField.stringValue isEqual:@"1.375"]);
        save();
        PendingCommand(@"settings_save");
        CompleteCommand(@{@"status":@"changed", @"preferences":original});
        CHECK([panel.subtitle containsString:@"changed elsewhere"] && !panel.dismissed);
        CHECK([ui->_settingsSnapshot isEqual:latest] && [ui->_settingsZoomField.stringValue isEqual:@"1.375"]);
        [ui settingsCancel:nil];
        CHECK(panel.dismissed && !ui->_settingsSnapshot);
    });
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:folder] && [gSettings isEqual:original]);
    panel.dismissed = NO;
    DisplayPreferences(ui);
    Choose(panel, ^{
        [ui refreshPreferences];
        ui->_settingsSearchField.stringValue = search;
        CompleteCommand(@{@"status":@"loaded", @"preferences":latest});
        CHECK([ui->_settingsSearchField.stringValue isEqual:search] && [ui->_settingsSnapshot isEqual:original]);
        DisplayPreferences(ui);
        ui->_settingsSearchField.stringValue = search;
        ui->_settingsRestoreCheckbox.state = NSControlStateValueOff;
        ui->_settingsDownloadField.stringValue = folder;
        save();
        PendingCommand(@"settings_save");
    });
    // A confirmed save finishes after focus moves, without closing either
    // panel, resetting the zoom of an existing page, or losing later input.
    CHECK([NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:nil]);
    ui->_settingsZoomField.stringValue = @"1.375";
    Choose(other, ^{ CompleteCommand(@{@"status":@"saved", @"preferences":desired}); });
    CHECK(!panel.dismissed && [ui->_settingsZoomField.stringValue isEqual:@"1.375"]);
    CHECK([gSettings isEqual:desired] && [ui->_settingsSnapshot isEqual:desired] && web.pageZoom == zoom);
    CHECK([[(CrabWebView *)web bnkDownloadDirectory] isEqual:folder]);
    Choose(panel, ^{
        save();
        NSDictionary *request = PendingCommand(@"settings_save");
        CHECK([request[@"previous"] isEqual:desired] && [request[@"next"][@"defaultZoom"] isEqual:@1.375]);
        CompleteCommand(@{@"status":@"saved", @"preferences":request[@"next"]});
        CHECK(panel.dismissed && [gSettings isEqual:request[@"next"]]);
    });
    CHECK([gOps isEqual:ops] && ApplyPreferences(original));
    CHECK(![[(CrabWebView *)web bnkDownloadDirectory] isEqual:folder]);
    CHECK([NSFileManager.defaultManager removeItemAtPath:folder error:nil]);
    gSettings = initial;
    ui->_settingsZoomField = nil;
    ui->_settingsRestoreCheckbox = nil;
    ui->_settingsSnapshot = nil;
    puts("Preferences: exact save, CLI conflict, failure, IME, delayed editing and live download destination passed.");
}

static void TestSettingsPanels(void) {
    CrabWindowController *ui = WindowWithID(@"one"), *other = WindowWithID(@"two");
    NSWindow *window = ui->_window;
    CHECK(!ui->_settingsPanel && !ui->_permissionPanel && !confirmation);
    TestWorkPanel *settings = [TestWorkPanel new];
    ui->_settingsPanel = settings;
    ui->_settingsDownloadField = [NSTextField new];
    ui->_settingsDownloadField.stringValue = @"/original";
    ui->_settingsSearchField = [NSTextField new];
    ui->_settingsSearchField.stringValue = @"https://%s.example.test";
    Choose(other->_window, ^{ [ui settingsSave:nil]; [ui settingsChooseDownload:nil]; });
    CHECK(!settings.subtitle.length);
    Choose(settings, ^{ [ui settingsSave:nil]; [ui showSettings:nil]; });
    CHECK([settings.subtitle containsString:@"after the host"] && [ui->_settingsDownloadField.stringValue isEqual:@"/original"]);
    TestSavePanel *picker = [TestSavePanel new];
    picker.URL = [NSURL fileURLWithPath:@"/chosen" isDirectory:YES];
    Method open = class_getClassMethod(NSOpenPanel.class, @selector(openPanel));
    IMP fixture = imp_implementationWithBlock(^id(id type) { (void)type; return picker; });
    IMP original = method_setImplementation(open, fixture);
    void (^choose)(NSWindow *, NSModalResponse, NSString *) = ^(NSWindow *parent, NSModalResponse response, NSString *edit) {
        Choose(settings, ^{ [ui settingsChooseDownload:nil]; });
        CHECK(picker.finish && [picker.directoryURL.path isEqual:ui->_settingsDownloadField.stringValue]);
        if (edit) ui->_settingsDownloadField.stringValue = edit;
        Choose(parent, ^{ picker.finish(response); });
        picker.finish = nil;
    };
    choose(other->_window, NSModalResponseOK, nil);
    choose(settings, NSModalResponseCancel, nil);
    CHECK([ui->_settingsDownloadField.stringValue isEqual:@"/original"]);
    choose(settings, NSModalResponseOK, @"/change");
    CHECK([ui->_settingsDownloadField.stringValue isEqual:@"/change"]);
    choose(settings, NSModalResponseOK, nil);
    CHECK([ui->_settingsDownloadField.stringValue isEqual:@"/chosen"]);
    method_setImplementation(open, original);
    imp_removeBlock(fixture);
    TestPreferences(ui,settings,other->_window);
    ui->_settingsDownloadField = ui->_settingsSearchField = nil;
    ui->_settingsPanel = nil;

    TestWorkPanel *permissions = [TestWorkPanel new];
    ui->_permissionPanel = permissions;
    ui->_permissionProfile = [NSPopUpButton new];
    ui->_permissionSite = [NSPopUpButton new];
    ui->_permissionStatus = [NSTextField new];
    ui->_permissionClear = [NSButton new];
    ui->_permissionForget = [NSButton new];
    NSString *support = gSupportPath;
    gSupportPath = [[NSURL fileURLWithPath:support].path stringByAppendingPathComponent:@"permission-test"];
    CHECK([NSFileManager.defaultManager createDirectoryAtPath:gSupportPath withIntermediateDirectories:NO attributes:nil error:nil]);
    NSMutableDictionary *profile = ProfileForId(@"sample");
    NSString *old = profile[@"uuid"], *scope = NativeProfileUUID(@"sample");
    profile[@"uuid"] = scope;
    NSDictionary *sites = @{@"https://example.test":@{@"camera":@"allowed",@"microphone":@"denied"}};
    NSDictionary *store = @{@"schemaVersion":@1, @"scopes":@{scope:sites, @"other":sites}};
    CHECK(WritePrivateJSON(SitePermissionPath(), store));
    LoadPermissionProfiles(ui);
    CHECK(ui->_permissionRows.count == 2 && [ui->_permissionProfile.selectedItem.representedObject isEqual:scope]);
    void (^ask)(void) = ^{
        Choose(permissions, ^{ [ui forgetSitePermission:ui->_permissionClear]; });
        CHECK(confirmation && [confirmation.messageText containsString:@"Sample"] &&
            [confirmation.buttons.firstObject.title isEqual:@"Cancel"] && confirmation.buttons.lastObject.hasDestructiveAction &&
            !confirmation.buttons.lastObject.keyEquivalent.length);
    };
    Choose(other->_window, ^{ [ui forgetSitePermission:ui->_permissionClear]; });
    minimized = window;
    Choose(permissions, ^{ [ui forgetSitePermission:ui->_permissionClear]; });
    minimized = nil;
    CHECK(!confirmation);
    ask(); AnswerPicker(other->_window, NSAlertSecondButtonReturn);
    ask(); AnswerPicker(permissions, NSAlertFirstButtonReturn);
    ask(); RefreshSitePermissions(ui, nil); AnswerPicker(permissions, NSAlertSecondButtonReturn);
    CHECK([ui->_permissionStatus.stringValue containsString:@"changed"]);
    ask(); profile[@"uuid"] = @"changed"; AnswerPicker(permissions, NSAlertSecondButtonReturn);
    profile[@"uuid"] = scope;
    LoadPermissionProfiles(ui);
    CHECK([ReadJSONFile(SitePermissionPath()) isEqual:store]);
    Choose(permissions, ^{ [ui forgetSitePermission:ui->_permissionForget]; });
    [ui->_permissionSite selectItemAtIndex:1];
    AnswerPicker(permissions, NSAlertSecondButtonReturn);
    CHECK(ui->_permissionRows.count == 2);
    Choose(permissions, ^{ [ui forgetSitePermission:ui->_permissionForget]; });
    AnswerPicker(permissions, NSAlertSecondButtonReturn);
    CHECK(ui->_permissionRows.count == 1 && [ui->_permissionRows.firstObject[@"kind"] isEqual:@"camera"]);
    ask(); FinishPicker(permissions, permissions);
    CHECK(!ui->_permissionRows.count && [ReadJSONFile(SitePermissionPath())[@"scopes"][@"other"] isEqual:sites]);
    profile[@"uuid"] = old;
    ui->_permissionPanel = nil;
    ui->_permissionProfile = ui->_permissionSite = nil;
    ui->_permissionStatus = nil;
    ui->_permissionClear = ui->_permissionForget = nil;
    ui->_permissionRows = nil;
    CHECK([NSFileManager.defaultManager removeItemAtPath:gSupportPath error:nil]);
    gSupportPath = support;
    puts("Settings: quiet validation, folder selection, permission snapshots, owner changes and explicit deletion passed.");
}

static void TestExport(CrabWindowController *ui, TestCapturePage *page) {
    NSWindow *window = ui->_window, *other = WindowWithID(@"one")->_window;
    TestSavePanel *save = [TestSavePanel new];
    save.URL = [NSURL fileURLWithPath:[gSupportPath stringByAppendingPathComponent:@"test.pdf"]];
    Method open = class_getClassMethod(NSSavePanel.class, @selector(savePanel));
    IMP fixture = imp_implementationWithBlock(^id(id type) { (void)type; return save; });
    IMP original = method_setImplementation(open, fixture);
    void (^attempt)(void) = ^{ [ui printPage:nil]; [ui exportPDF:nil]; };
    Choose(other, attempt);
    minimized = window;
    Choose(window, attempt);
    minimized = nil;
    MetadataPolicy policy = gRememberMetadata;
    gRememberMetadata = NULL; // Treat the page as a sensitive sign-in URL.
    Choose(window, attempt);
    gRememberMetadata = policy;
    CHECK(!page.print && !save.finish);
    Choose(window, ^{ [ui printPage:nil]; });
    CHECK(page.print.parent == window);
    void (^export)(NSWindow *, NSModalResponse) = ^(NSWindow *key, NSModalResponse result) {
        Choose(window, ^{ [ui exportPDF:nil]; });
        CHECK(save.finish);
        Choose(key, ^{ save.finish(result); });
        save.finish = nil;
    };
    export(window, NSModalResponseCancel);
    export(other, NSModalResponseOK);
    Choose(window, ^{ [ui exportPDF:nil]; });
    NSNumber *version = gTabDocumentVersions[page.tabID];
    gTabDocumentVersions[page.tabID] = @(version.unsignedLongLongValue+1);
    Choose(window, ^{ save.finish(NSModalResponseOK); });
    save.finish = nil;
    gTabDocumentVersions[page.tabID] = version;
    CHECK(!page.exports && ![NSFileManager.defaultManager fileExistsAtPath:save.URL.path]);

    // The OK reply can run one turn before the sheet detaches.
    Choose(window, ^{ [ui exportPDF:nil]; });
    finishingParent = window;
    finishingSheet = save;
    Choose(save, ^{ save.finish(NSModalResponseOK); });
    save.finish = nil;
    finishingParent = finishingSheet = nil;
    Choose(window, ^{ Until(^BOOL{ return page.exports == 1; }); });
    DeliverRead(page, other);
    NSData *pdf = [NSData dataWithContentsOfURL:save.URL];
    PDFDocument *document = [[PDFDocument alloc] initWithData:pdf];
    CHECK(document.pageCount == 1 && [document.string containsString:@"A short passage."]);
    struct stat info;
    CHECK(!stat(save.URL.fileSystemRepresentation, &info) && (info.st_mode & 0777) == 0600);
    NSURL *saved = save.URL;
    save.URL = [saved URLByAppendingPathComponent:@"missing.pdf"];
    export(window, NSModalResponseOK);
    DeliverRead(page, other);
    save.URL = saved;
    CHECK([pdf isEqual:[NSData dataWithContentsOfURL:save.URL]]);
    CHECK(!ui->_statusBanner.hidden && [ui->_statusLabel.stringValue containsString:@"PDF"]);
    Choose(window, ^{ [ui->_dismissNotice performClick:nil]; });
    CHECK(ui->_statusBanner.hidden);
    CHECK([NSFileManager.defaultManager removeItemAtURL:save.URL error:nil]);

    export(window, NSModalResponseOK);
    gTabDocumentVersions[page.tabID] = @(version.unsignedLongLongValue+1);
    DeliverRead(page, other);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:save.URL.path]);
    gTabDocumentVersions[page.tabID] = version;
    NSMutableDictionary *profile = ProfileForId(ui->_space[@"profileId"]);
    profile[@"isIncognito"] = @YES;
    Choose(window, ^{ [ui exportPDF:nil]; });
    CHECK([save.message containsString:@"private"]);
    profile[@"isIncognito"] = @NO;
    Choose(window, ^{ save.finish(NSModalResponseOK); });
    save.finish = nil;
    CHECK(page.exports == 3);
    save.URL = [NSURL URLWithString:@"https://example.test/not-a-file"];
    export(window, NSModalResponseOK);
    CHECK(page.exports == 3 && page.pageError);
    save.URL = saved;
    export(window, NSModalResponseOK);
    NSString *storage = profile[@"storageID"];
    profile[@"storageID"] = @"different";
    DeliverRead(page, window);
    profile[@"storageID"] = storage;
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:save.URL.path] && !page.pageError);
    method_setImplementation(open, original);
    imp_removeBlock(fixture);
    puts("Export: wrong window, cancellation, real PDF, private file mode, write failure and changed document passed.");
}

static void TestFollowUp(CrabWindowController *ui, TestWorkPanel *review, NSDictionary *agent, void (^dismiss)(void)) {
    NSString *tab = ui->_activeTab;
    NSString *sessions = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    NSWindow *other = WindowWithID(@"one")->_window;
    TestWorkPanel *host = [TestWorkPanel new];
    ui->_pageThreadPanel = host;
    ui->_pageThreadTabId = tab;
    ui->_pageThreadText = [[NSTextView alloc] initWithFrame:NSMakeRect(0,36,540,280)];
    ui->_pageThreadText.editable = NO;
    ui->_followUpButton = [NSButton buttonWithTitle:@"Follow Up" target:ui action:@selector(followUp:)];
    ui->_reviseButton = [NSButton buttonWithTitle:@"Revise" target:ui action:@selector(followUp:)];
    [ui->_followUpButton sizeToFit];
    [ui->_reviseButton sizeToFit];
    host.contentView = [[NSView alloc] initWithFrame:NSMakeRect(0,0,540,320)];
    [host.contentView addSubview:ui->_pageThreadText];
    [host.contentView addSubview:ui->_followUpButton];
    [host.contentView addSubview:ui->_reviseButton];
    NSMutableDictionary *reply = [PageSessionRecordForTab(tab)[@"turns"][0] mutableCopy];
    void (^answerWith)(NSString *) = ^(NSString *text) {
        NSMutableDictionary *root = LoadPageSessionsRoot();
        NSMutableArray *sessions = [root[@"sessions"] mutableCopy];
        NSUInteger index = [[sessions valueForKey:@"tabId"] indexOfObject:tab];
        CHECK(index != NSNotFound);
        NSMutableDictionary *page = [sessions[index] mutableCopy];
        reply[@"answer"] = text;
        page[@"turns"] = @[reply.copy];
        sessions[index] = page;
        root[@"sessions"] = sessions;
        CHECK(SavePageSessionsRoot(root));
    };
    NSData *log = [NSData dataWithContentsOfFile:ChatLogPath()];
    reply[@"createdAt"] = @(NSDate.date.timeIntervalSince1970 - 301);
    reply[@"state"] = @"received";
    answerWith(@"");
    RefreshPageRequests(YES);
    CHECK([ui->_chatText.string containsString:@"Expired · Test writer"] && !ui->_turnStatus);
    CHECK([log isEqual:[NSData dataWithContentsOfFile:ChatLogPath()]]);
    reply[@"state"] = @"answered";
    reply[@"answeredAt"] = @1;
    NSString *text = @"A 🦀 passage to review";
    answerWith(text);
    RefreshPageThreadPanel(ui);
    CHECK(ui->_latestAnswerRange.length == text.length);
    ui->_chatInput.stringValue = @"Keep this draft";
    Choose(other, ^{ [ui followUp:ui->_followUpButton]; });
    minimized = ui->_window;
    Choose(host, ^{ [ui followUp:ui->_followUpButton]; });
    minimized = nil;
    Choose(host, ^{ [ui followUp:ui->_reviseButton]; });
    CHECK(!ui->_pageConsent && !confirmation && !host.dismissed);
    answerWith(@"Changed before the click");
    Choose(host, ^{ [ui followUp:ui->_followUpButton]; });
    CHECK(!ui->_pageConsent && [host.subtitle containsString:@"reply changed"]);
    answerWith(text);
    RefreshPageThreadPanel(ui);
    CrabShareEditor *(^open)(NSButton *) = ^CrabShareEditor *(NSButton *button) {
        Choose(host, ^{ [ui followUp:button]; });
        CrabShareEditor *editor = (id)ui->_pageConsent.contentViewController;
        CHECK(editor.host == host && !host.dismissed && !editor.note.stringValue.length && !editor.send.enabled);
        CHECK(editor.reviewedAnswer && !editor.recipientMenu.enabled && [editor.fixedRecipient isEqual:agent]);
        editor.note.stringValue = @"Please explain.";
        [editor refreshRecipient:NO];
        CHECK(editor.send.enabled);
        return editor;
    };
    CrabShareEditor *follow = open(ui->_followUpButton);
    Choose(ui->_window, ^{ [follow submit:follow.send]; });
    CHECK(!follow.sending);
    answerWith(@"Same ID, new answer");
    Choose(review, ^{ [follow submit:follow.send]; });
    CHECK(!follow.sending && !follow.send.enabled && [follow.status.stringValue containsString:@"changed"]);
    dismiss();
    answerWith(text);
    RefreshPageThreadPanel(ui);
    follow = open(ui->_followUpButton);
    NSMutableDictionary *replacement = agent.mutableCopy;
    replacement[@"connectedAt"] = @55;
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[replacement]}));
    Choose(review, ^{ [follow submit:follow.send]; });
    CHECK(!follow.sending && !follow.send.enabled);
    dismiss();
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[agent]}));
    CHECK([PageSessionRecordForTab(tab)[@"turns"] count] == 1);
    NSRange wanted = [text rangeOfString:@"🦀 passage"];
    NSRange selected = NSMakeRange(ui->_latestAnswerRange.location+wanted.location, wanted.length);
    ui->_pageThreadText.selectedRange = selected;
    CrabShareEditor *revise = open(ui->_reviseButton);
    CHECK([revise.revision[@"targetQuote"] isEqual:@"🦀 passage"]);
    CHECK([revise.revision[@"startUTF16"] unsignedIntegerValue] == wanted.location);
    Choose(review, ^{ [revise submit:revise.send]; });
    CHECK(revise.sending && !host.dismissed && NSEqualRanges(ui->_pageThreadText.selectedRange, selected));
    dismiss();
    NSArray *turns = PageSessionRecordForTab(tab)[@"turns"];
    CHECK(turns.count == 2 && [turns[1][@"revisionOf"] isEqual:reply[@"id"]]);
    CHECK([turns[1][@"lengthUTF16"] unsignedIntegerValue] == wanted.length);
    follow = open(ui->_followUpButton);
    Choose(review, ^{ [follow submit:follow.send]; });
    dismiss();
    turns = PageSessionRecordForTab(tab)[@"turns"];
    CHECK(follow.sending && turns.count == 3 && !turns[2][@"revisionOf"]);
    CHECK([turns[2][@"recipientSessionID"] isEqual:@"reader"] && [ui->_chatInput.stringValue isEqual:@"Keep this draft"]);
    NSMenuItem *cancel = [NSMenuItem new];
    NSMutableDictionary *changed = [turns[2] mutableCopy];
    changed[@"recipientSessionID"] = @"replacement";
    cancel.representedObject = changed;
    Choose(host, ^{ [ui cancelTurnFromMenu:cancel]; });
    CHECK([host.subtitle containsString:@"changed"] && [PageSessionRecordForTab(tab)[@"turns"] isEqual:turns]);
    cancel.representedObject = turns[2];
    Choose(ui->_window, ^{ [ui cancelTurnFromMenu:cancel]; });
    CHECK([PageSessionRecordForTab(tab)[@"turns"] isEqual:turns]);
    Choose(host, ^{ [ui cancelTurnFromMenu:cancel]; });
    NSArray *after = PageSessionRecordForTab(tab)[@"turns"];
    CHECK(!host.subtitle.length && [after[1] isEqual:turns[1]] && [after[2][@"state"] isEqual:@"cancelled"]);
    ui->_chatInput.stringValue = @"";
    ui->_pageThreadPanel = nil;
    ui->_pageThreadTabId = nil;
    ui->_latestAnswer = nil;
    ui->_pageThreadText = nil;
    ui->_followUpButton = ui->_reviseButton = nil;
    puts("Follow-up: same panel, exact answer, recipient replacement, UTF-16 selection and preserved draft passed.");
}

static id ReviewControl(NSView *view, SEL action) {
    for (NSView *child in view.subviews) {
        if ([child isKindOfClass:NSControl.class] && [(NSControl *)child action] == action) return child;
        id found = ReviewControl(child,action);
        if (found) return found;
    }
    return nil;
}

static void TestClipCollision(CrabWindowController *ui, TestWorkPanel *panel, void (^dismiss)(void)) {
    NSString *tab = ui->_activeTab, *page = [@"ps_" stringByAppendingString:tab];
    CrabClipDraft *clip = gClipDrafts[tab];
    CrabSnip *snip = clip.snip;
    NSString *note = clip.note;
    NSData *log = [NSData dataWithContentsOfFile:ChatLogPath()];
    CrabWindowController *focused = gFocusedWindow;
    BOOL hidden = ui->_chatPane.hidden;
    BOOL priorPermission = ui->_chatPermission;
    ui->_chatPane.hidden = NO;
    CHECK(snip && note.length && !clip.composerNote.length && !gDraftQuestions[tab]);
    for (NSString *qid in @[@"q_801", @"q_802"]) {
        BOOL permission = [qid isEqual:@"q_802"];
        NSString *reply = permission ? @"Approve" : @"Only for the asking agent";
        NSString *slot = PromptReplyPath(qid);
        CHECK(![NSFileManager.defaultManager fileExistsAtPath:slot]);
        CHECK(BNKWritePrivateData(slot, NSData.data));
        CHECK(AppendPrivateLine(ChatLogPath(), @{@"role":@"question", @"id":qid, @"sessionID":@"reader",
            @"page_session_id":page, @"expiresAt":@(NSDate.date.timeIntervalSince1970 + 120),
            @"kind":permission ? @"permission" : @"question", @"capability":@"read:page", @"text":@"Continue?"}));
        NSData *pendingLog = [NSData dataWithContentsOfFile:ChatLogPath()];
        RefreshChatPane(ui);
        CHECK([ui->_chatPendingPrompt isEqual:qid] && ui->_chatPermission == permission);
        Choose(ui->_window, ^{
            // The reply was already addressed to this agent when the Snip arrived.
            [gClipDrafts removeObjectForKey:tab];
            ClipsChanged(tab);
            CHECK([ui->_window makeFirstResponder:ui->_chatInput]);
            NSTextView *field = (id)ui->_chatInput.currentEditor;
            [field insertText:reply replacementRange:NSMakeRange(0,field.string.length)];
            CHECK([gDraftQuestions[tab] isEqual:qid]);
            gClipDrafts[tab] = clip;
            ClipsChanged(tab);
            CHECK([ui->_chatStatus.stringValue containsString:@"Reply draft"] && [ui->_chatStatus.stringValue containsString:@"Separate"]);
            CHECK([gDraftQuestions[tab] isEqual:qid]);
            if (!permission) {
                NSDictionary *active = gCooperation;
                NSMutableDictionary *paused = [active mutableCopy];
                paused[@"agentsPaused"] = @YES;
                gCooperation = paused;
                CHECK(UpdateChatAction(ui) == ChatSessions);
                [ui chatSend:ui->_chatInput];
                gCooperation = active;
                CHECK(!ui->_pageConsent && !confirmation && WaitingForReply(qid,NO));
                NSString *path = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
                NSDictionary *connected = ReadJSONFile(path);
                CHECK(WritePrivateJSON(path, @{@"sessions":@[]}));
                RefreshAgentMode(ui);
                CHECK(!ui->_hasRecipient);
                [ui chatSend:ui->_chatInput];
                CHECK(!ui->_pageConsent && !confirmation && WaitingForReply(qid,NO));
                CHECK(WritePrivateJSON(path, connected));
                RefreshAgentMode(ui);
                CHECK(ui->_hasRecipient && [field.string isEqual:reply] && gClipDrafts[tab] == clip);
            }
            NSUInteger intent = ui->_captureIntent;
            CHECK([ui control:ui->_chatInput textView:field doCommandBySelector:@selector(insertNewline:)]);
            CHECK(ui->_captureIntent == intent && !ui->_pageConsent && !confirmation && WaitingForReply(qid,NO));
            CHECK([field.string isEqual:reply] && ui->_chatPrimary.enabled);
            [ui chatSend:ui->_chatPrimary];
        });
        CrabShareEditor *review = (id)ui->_pageConsent.contentViewController;
        CHECK(review.clip && review.draft == clip && !review.sending && !confirmation);
        CHECK([review.note.stringValue isEqual:note] && !clip.composerNote.length);
        if (!permission) {
            Choose(panel, ^{
                CHECK([panel makeFirstResponder:review.note]);
                NSTextView *field = (id)review.note.currentEditor;
                [field insertText:@" once" replacementRange:NSMakeRange(field.string.length,0)];
            });
            note = [note stringByAppendingString:@" once"];
            CHECK([clip.note isEqual:note]);
        }
        dismiss();
        BindWindowCommands(ui);
        CHECK(gQuestionMenu.enabled && gQuestionMenu.target == ui);
        Choose(ui->_window, ^{ [ui reviewQuestion:gQuestionMenu]; });
        CHECK(confirmation && confirmation == ui->_questionSheet && !ui->_pageConsent);
        AnswerPicker(ui->_window, NSModalResponseAbort);
        CHECK(WaitingForReply(qid,NO) && [pendingLog isEqual:[NSData dataWithContentsOfFile:ChatLogPath()]]);
        CHECK([gDraftQuestions[tab] isEqual:qid] && [gChatDrafts[tab] isEqual:reply] && [ui->_chatInput.stringValue isEqual:reply]);
        CHECK(gClipDrafts[tab] == clip && clip.snip == snip && [clip.note isEqual:note] && !clip.composerNote.length);
        CHECK(![PageSessionRecordForTab(tab)[@"turns"] count] && !SharedContextsForSession(page,NO).count);
        CHECK([ui->_window makeFirstResponder:gViews[tab]]);
        ClearSentDraft(ui,tab);
        // Starting a fresh draft with the Snip attached targets the clip.
        // Leave it unsubmitted so the existing review note stays independent.
        Choose(ui->_window, ^{
            CHECK([ui->_window makeFirstResponder:ui->_chatInput]);
            NSTextView *field = (id)ui->_chatInput.currentEditor;
            [field insertText:@"A separate Snip note" replacementRange:NSMakeRange(0,field.string.length)];
            CHECK([gDraftQuestions[tab] isEqual:@""] && [ui->_chatPendingPrompt isEqual:qid]);
            CHECK(ui->_hasRecipient && ui->_chatPrimary.enabled && [ui->_chatPrimary.title isEqual:@"Review Snip…"]);
            CHECK([ui->_window makeFirstResponder:gViews[tab]]);
        });
        ClearSentDraft(ui,tab);
        CHECK([clip.note isEqual:note] && !clip.composerNote.length && WaitingForReply(qid,NO));
        CHECK(!ui->_pageConsent && !confirmation);
        CHECK([NSFileManager.defaultManager removeItemAtPath:slot error:nil]);
    }
    if (log) CHECK(BNKWritePrivateData(ChatLogPath(),log));
    else CHECK([NSFileManager.defaultManager removeItemAtPath:ChatLogPath() error:nil]);
    RefreshChatPane(ui);
    ui->_chatPermission = priorPermission;
    UpdateChatAction(ui);
    BindWindowCommands(focused);
    ui->_chatPane.hidden = hidden;
}

static void TestAttachmentNote(CrabWindowController *ui, TestWorkPanel *panel, CrabSnip *snip, void (^dismiss)(void)) {
    NSString *tab = ui->_activeTab;
    CrabShareEditor *editor = (id)ui->_pageConsent.contentViewController;
    CrabClipDraft *draft = editor.draft;
    NSTextField *note = editor.note;
    NSString *message = @"Check 🔍 this passage";
    NSTextView *field = (id)note.currentEditor;
    CHECK(field && field == panel.firstResponder && draft == gClipDrafts[tab]);
    [field insertText:message replacementRange:field.selectedRange];
    NSRange selected = [message rangeOfString:@"🔍"];
    field.selectedRange = selected;
    CHECK([draft.note isEqual:message]);
    NSSegmentedControl *format = ReviewControl(editor.view,@selector(changeFormat:));
    CHECK([format isEnabledForSegment:1]);
    format.selectedSegment = 1;
    Choose(WindowWithID(@"one")->_window, ^{ [editor changeFormat:format]; });
    CHECK(!draft.asElements && format.selectedSegment == 0);
    [field setMarkedText:@"かな" selectedRange:NSMakeRange(1,0) replacementRange:selected];
    NSRange composition = field.markedRange;
    NSButton *remove = ReviewControl(editor.view,@selector(remove:));
    Choose(panel, ^{
        format.selectedSegment = 1;
        [editor changeFormat:format];
        [editor remove:remove];
        [editor cancelOperation:nil];
    });
    CHECK(field.hasMarkedText && NSEqualRanges(field.markedRange,composition) && !draft.asElements && draft.items.count);
    [field insertText:@"🔍" replacementRange:field.markedRange];
    field.selectedRange = selected;
    format.selectedSegment = 1;
    Choose(panel, ^{ [editor changeFormat:format]; });
    CHECK(draft.asElements && editor.note == note && field == note.currentEditor && field == panel.firstResponder);
    CHECK(NSEqualRanges(field.selectedRange,selected) && [field.string isEqual:message]);
    draft.snip = snip;
    while (draft.items.count < 4) [draft.items addObject:draft.items.firstObject];
    [editor updatePreviews];
    NSButton *zoom = ReviewControl(editor.view,@selector(toggleSnip:));
    CHECK(editor.preferredContentSize.height <= 440 && zoom.enclosingScrollView.hasVerticalScroller);
    // The offscreen host doesn't follow NSPopover.contentSize automatically.
    [panel setContentSize:editor.preferredContentSize];
    CHECK(NSContainsRect(editor.previewScroll.documentVisibleRect,
        [zoom convertRect:zoom.bounds toView:editor.previewScroll.documentView]));
    Choose(panel, ^{ [editor toggleSnip:zoom]; });
    CHECK(editor.enlarged && editor.preferredContentSize.height <= 440 && field == panel.firstResponder);
    NSView *stack = editor.previewScroll.documentView;
    [stack scrollPoint:NSZeroPoint];
    CHECK(NSContainsRect(editor.previewScroll.documentVisibleRect,stack.subviews.lastObject.frame));
    CHECK(NSEqualRanges(field.selectedRange,selected) && !note.enclosingScrollView && !editor.send.enclosingScrollView);
    [draft.items removeObjectsInRange:NSMakeRange(1,3)];
    draft.snip = nil;
    [editor updatePreviews];
    [editor.recipientMenu selectItemAtIndex:1];
    Choose(WindowWithID(@"one")->_window, ^{ [editor choose:editor.recipientMenu]; });
    CHECK(!draft.recipient && !editor.send.enabled && !editor.recipientMenu.selectedItem.representedObject);
    Choose(panel, ^{
        [editor remove:remove]; // Detached control from the Text preview.
        [editor.recipientMenu selectItemAtIndex:1];
        [editor choose:editor.recipientMenu];
        CHECK(draft.items.count && editor.send.enabled && draft.recipient);
        [editor cancelOperation:nil];
    });
    CHECK(gClipDrafts[tab] == draft && [draft.note isEqual:message]);
    dismiss();
    Choose(ui->_window, ^{ [ui reviewClips:nil]; });
    CrabShareEditor *reopened = (id)ui->_pageConsent.contentViewController;
    CHECK([reopened.note.stringValue isEqual:message] && reopened.send.enabled);
    DocumentChanged(ui,tab);
    CHECK([gClipDrafts[tab].note isEqual:message] && !gClipDrafts[tab].items.count);
    CHECK(!reopened.send.enabled && [reopened.status.stringValue isEqual:@"Page changed"]);
    Choose(panel, ^{ [reopened submit:reopened.send]; });
    CHECK(!reopened.sending && !reopened.send.enabled && !draft.recipient);
    CHECK(![PageSessionRecordForTab(tab)[@"turns"] count]);
    dismiss();
    Choose(ui->_window, ^{ [ui reviewClips:nil]; });
    CrabShareEditor *recovered = (id)ui->_pageConsent.contentViewController;
    CHECK(recovered && [recovered.note.stringValue isEqual:message] && !recovered.send.enabled);
    CHECK(recovered.draft != draft && !recovered.draft.recipient && !recovered.draft.items.count);
    dismiss();
    NSButton *resume = ReviewControl(ui->_clipHost,@selector(reviewClips:));
    Choose(ui->_window, ^{ [ui reviewClips:resume]; });
    CHECK(ui->_pageConsent && [(CrabShareEditor *)ui->_pageConsent.contentViewController draft] == recovered.draft);
    dismiss();
    recovered.draft.snip = snip;
    ClipsChanged(tab);
    Choose(ui->_window, ^{ [ui reviewClips:ReviewControl(ui->_clipHost,@selector(reviewClips:))]; });
    CrabShareEditor *image = (id)ui->_pageConsent.contentViewController;
    NSTextView *typing = (id)image.note.currentEditor;
    CHECK(typing && [typing.string isEqual:message]);
    typing.selectedRange = selected;
    NSButton *enlarge = ReviewControl(image.view,@selector(toggleSnip:));
    CGFloat height = image.preferredContentSize.height;
    Choose(panel, ^{ [image toggleSnip:enlarge]; });
    CHECK(image.enlarged && image.preferredContentSize.height > height);
    CHECK(typing == image.note.currentEditor && NSEqualRanges(typing.selectedRange,selected));
    dismiss();
    TestClipCollision(ui,panel,dismiss);
    message = [message stringByAppendingString:@" once"];
    NSButton *removeImage = ReviewControl(ui->_clipHost,@selector(removeClips:));
    CHECK(removeImage && [removeImage.accessibilityLabel isEqual:@"Remove attachments"]);
    Choose(WindowWithID(@"one")->_window, ^{ [ui removeClips:removeImage]; });
    CHECK(gClipDrafts[tab].snip == snip);
    Choose(ui->_window, ^{
        [ui removeClips:removeImage];
        [ui removeClips:removeImage]; // A detached button cannot delete the remaining note.
    });
    CHECK(!gClipDrafts[tab].snip && [gClipDrafts[tab].note isEqual:message]);
    NSButton *removeNote = ReviewControl(ui->_clipHost,@selector(removeClips:));
    CHECK([removeNote.accessibilityLabel isEqual:@"Remove unsent note"]);
    Choose(ui->_window, ^{ [ui removeClips:removeNote]; });
    CHECK(!gClipDrafts[tab]);
    puts("Attachments: note selection, composition, Text/Element, Snip, Close and page replacement passed.");
}

static void TestPageActions(BOOL reviewOnly) {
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
    NSDictionary *agent = @{@"id":@"reader", @"name":@"Test writer", @"pid":@(getpid()),
        @"grants":@[@"ask:user", @"act:page", @"read:page"], @"eventChannel":@YES};
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[agent]}));
    RefreshAgentMode(ui);
    CHECK(!ExistingConversation(ui) && PersonRecipient(@"reader"));
    CHECK(!SharedContextsForSession(psid, NO).count);
    CrabSnip *snip = nil;
    if (!reviewOnly) {
        snip = TestSnip(ui, page);
        TestExport(ui, page);
    }
    TestTabConsent(ui, page, ^{ DeliverRead(page,ui->_observationPanel); });
    if (reviewOnly) {
        CHECK(WritePrivateJSON(sessions, before));
        gViews[tid] = original;
        [page removeFromSuperview];
        RefreshAgentMode(ui);
        return;
    }

    // Mount the real review in a hidden test panel. The popover must never
    // reach the Window Server, even if the action under test regresses.
    TestWorkPanel *review = [TestWorkPanel new];
    Method show = class_getInstanceMethod(NSPopover.class, @selector(showRelativeToRect:ofView:preferredEdge:));
    IMP intercept = imp_implementationWithBlock(^(NSPopover *popover, NSRect rect, NSView *anchor, NSRectEdge edge) {
        (void)rect; (void)edge;
        NSWindow *expected = [(CrabShareEditor *)popover.contentViewController reviewedAnswer] ? ui->_pageThreadPanel : window;
        CHECK(anchor.window == expected && chosenWindow == expected && NSApp.active && popover == ui->_pageConsent);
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

    void (^ask)(void) = ^{ Choose(window, ^{ PreparePageRequest(ui, @"Read this", nil); }); };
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
    Choose(review, ^{ [request choose:request.recipientMenu]; });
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
        read.ready(@{@"text":@"A short passage.", @"element":@{@"role":@"paragraph", @"tag":@"p",
            @"box":@{@"x":@1, @"y":@2, @"width":@90, @"height":@21}, @"text":@"A short passage."}});
    });
    read.ready = nil;
    CHECK([gClipDrafts[tid].items.firstObject[@"text"] isEqual:@"A short passage."]);
    TestAttachmentNote(ui,review,snip,dismiss);
    gSharePoint = share;

    TestAgentSetup *setup = [[TestAgentSetup alloc] initForWindow:ui];
    ui->_setupPanel = setup;
    setup.chosen = @"reader";
    CrabClipDraft *staged = DraftForPage(PageSource(ui,page));
    staged.snip = snip;
    ClipsChanged(tid);
    [setup refresh];
    CHECK(ExistingConversation(ui) && [setup.review.title isEqual:@"Return to Snip…"] && !setup.question.enabled);
    CHECK(!ui->_pageConsent && !staged.recipient && !ui->_chatInput.stringValue.length);
    BOOL hiddenBeforeSetup = ui->_chatPane.hidden;
    ui->_chatPane.hidden = NO;
    expectedHandoff = window;
    Choose(setup, ^{ [setup prepareQuestion:setup.review]; });
    CHECK(setup.dismissed && !expectedHandoff && !setup.reading && !ui->_pageConsent && !staged.recipient);
    CHECK(ui->_chatInput.currentEditor == window.firstResponder && !ui->_pageThreadPanel.visible);
    [window.contentView layoutSubtreeIfNeeded];
    NSButton *thumbnail = ReviewControl(ui->_clipHost,@selector(reviewClips:));
    CHECK([[thumbnail.attributedTitle attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:nil] isEqual:NSColor.labelColor]);
    for (NSButton *control in @[ReviewControl(ui->_clipHost,@selector(retakeSnip:)), ReviewControl(ui->_clipHost,@selector(removeClips:))])
        CHECK(NSWidth(control.frame) >= 28 && NSHeight(control.frame) >= 28);
    Choose(window, ^{
        NSTextView *field = (id)ui->_chatInput.currentEditor;
        [field insertText:@"Two bikes?" replacementRange:field.selectedRange];
        [ui reviewClips:ReviewControl(ui->_clipHost,@selector(reviewClips:))];
    });
    CrabShareEditor *clipReview = (id)ui->_pageConsent.contentViewController;
    CHECK(clipReview.clip && [clipReview.note.stringValue isEqual:@"Two bikes?"] && !clipReview.send.enabled);
    Choose(review, ^{
        NSTextView *field = (id)clipReview.note.currentEditor;
        CHECK([clipReview.send.keyEquivalent isEqual:@"\r"] && clipReview.send.keyEquivalentModifierMask == NSEventModifierFlagCommand);
        NSString *longNote = [@"First line\n" stringByPaddingToLength:650 withString:@"second line wraps " startingAtIndex:0];
        [field insertText:longNote replacementRange:NSMakeRange(0,field.string.length)];
        CHECK([staged.note isEqual:longNote] && [ui->_chatInput.stringValue isEqual:longNote]);
        CheckDraftLines(clipReview.note,76,3);
        [field doCommandBySelector:@selector(insertNewline:)];
        CHECK([field.string hasSuffix:@"\n"] && !clipReview.sending);
        [clipReview.recipientMenu selectItemAtIndex:1];
        [clipReview choose:clipReview.recipientMenu];
        CHECK(clipReview.send.enabled);
        NSString *limit = [@"" stringByPaddingToLength:4000 withString:@"é" startingAtIndex:0];
        [field insertText:limit replacementRange:NSMakeRange(0,field.string.length)];
        CHECK(clipReview.send.enabled);
        [field insertText:@"x" replacementRange:field.selectedRange];
        CHECK(!clipReview.send.enabled && [clipReview.status.stringValue isEqual:@"Note is too long"]);
        [field insertText:@"Three bikes?" replacementRange:NSMakeRange(0,field.string.length)];
        CHECK(clipReview.send.enabled);
    });
    dismiss();
    CHECK([ui->_chatInput.stringValue isEqual:@"Three bikes?"] && [gChatDrafts[tid] isEqual:@"Three bikes?"]);
    Choose(window, ^{
        CHECK([window makeFirstResponder:ui->_chatInput]);
        NSTextView *field = (id)ui->_chatInput.currentEditor;
        [field insertText:@"Four bikes?" replacementRange:NSMakeRange(0,field.string.length)];
        [ui chatSend:ui->_chatPrimary];
    });
    clipReview = (id)ui->_pageConsent.contentViewController;
    CHECK(clipReview.draft == staged && [clipReview.note.stringValue isEqual:@"Four bikes?"]);
    page.simulateLoading = YES;
    SyncWebViewState(ui,tid);
    DocumentChanged(ui,tid);
    CHECK(!clipReview.send.enabled && !staged.recipient);
    dismiss();
    CHECK([window makeFirstResponder:page]);
    NSButton *stale = ReviewControl(ui->_clipHost,@selector(reviewClips:));
    CHECK([stale.title isEqual:@"Page changed"] && [ui->_chatPrimary.title isEqual:@"Retake Snip"]);
    CHECK(!ui->_snipButton.enabled && !ui->_chatPrimary.enabled);
    NSString *signature = ui->_chatContextSignature;
    NSString *loadingStatus = ui->_chatStatus.stringValue;
    page.simulateLoading = NO;
    SyncWebViewState(ui,tid);
    CHECK(signature && signature == ui->_chatContextSignature && window.firstResponder == page);
    CHECK(ui->_snipButton.enabled && ui->_chatPrimary.enabled && ui->_chatPrimary.tag == ChatRetake);
    CHECK([loadingStatus isEqual:@"Page changed · Loading…"]);
    CHECK([ui->_chatStatus.stringValue isEqual:@"Page changed · Retake needed"]);
    CHECK(!stale.enabled && !ReviewControl(ui->_clipHost,@selector(retakeSnip:)));
    CHECK([ReviewControl(ui->_clipHost,@selector(removeClips:)) isEnabled]);
    page.simulateLoading = YES;
    SyncWebViewState(ui,tid);
    CHECK(!ui->_snipButton.enabled && !ui->_chatPrimary.enabled && [ui->_chatStatus.stringValue isEqual:loadingStatus]);
    page.simulateLoading = NO;
    SyncWebViewState(ui,tid);
    CHECK(ui->_chatPrimary.enabled && window.firstResponder == page);
    Choose(window, ^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK(ui->_markup && !ui->_pageConsent);
    DeliverRead(page,window);
    CrabMarkup *retake = ui->_markup;
    Choose(window, ^{
        retake.crop = retake.bounds;
        [retake update];
        [retake previewImage:nil];
        Until(^BOOL{ return !retake.rendering; });
        [retake attach:nil];
    });
    CrabClipDraft *fresh = gClipDrafts[tid];
    CHECK(fresh != staged && fresh.snip && fresh.snip == retake.review && !fresh.stale && !fresh.recipient);
    CHECK([fresh.note isEqual:@"Four bikes?"] && ui->_chatPrimary.tag == ChatReviewClip && !ui->_pageConsent);
    CHECK(![PageSessionRecordForTab(tid)[@"turns"] count]);
    CHECK([window makeFirstResponder:page]);
    DiscardClips(tid);
    ClearSentDraft(ui,tid);
    ui->_chatPane.hidden = hiddenBeforeSetup;
    setup.dismissed = NO;
    [setup refresh];
    setup.question.stringValue = @"My question";
    CHECK(ClosingWork(ui,tid)[@"edits"][@"unsent questions"]);
    CHECK(UnsentWork(ui,tid));
    RefuseEdits(ui->_windowId);
    CHECK([setup.question.stringValue isEqual:@"My question"] && !setup.dismissed);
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
    CHECK([fixed.fixedRecipient isEqual:agent] && !fixed.recipientMenu.enabled && fixed.send.enabled);
    CHECK([fixed.note.stringValue isEqual:@"My question"]);
    NSString *revision = @"My revised question 🦀";
    Choose(review,^{
        CHECK([review makeFirstResponder:fixed.note]);
        NSTextView *field = (id)fixed.note.currentEditor;
        [field setMarkedText:@"かな" selectedRange:NSMakeRange(1,0) replacementRange:NSMakeRange(0,field.string.length)];
        CHECK(field.hasMarkedText && [setup.question.stringValue isEqual:@"My question"]);
        [field insertText:revision replacementRange:NSMakeRange(0,field.string.length)];
        CHECK(!field.hasMarkedText && [fixed.draft.note isEqual:revision] && fixed.send.enabled);
        setup.chosen = @"another-reader";
        [fixed refreshRecipient:NO];
        CHECK(!fixed.send.enabled);
        [fixed submit:fixed.send];
        CHECK(!fixed.sending && [setup.question.stringValue isEqual:revision]);
        setup.chosen = @"reader";
    });
    dismiss();
    CHECK([setup.question.stringValue isEqual:revision] && ![PageSessionRecordForTab(tid)[@"turns"] count]);
    fixed.note.stringValue = @"Detached edit";
    Choose(review, ^{ [fixed controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:fixed.note]]; });
    CHECK([setup.question.stringValue isEqual:revision]);
    setup.question.stringValue = @"";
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
    Choose(review,^{
        CHECK([review makeFirstResponder:typed.note]);
        NSTextView *field = (id)typed.note.currentEditor;
        ui->_chatPendingPrompt = @"new question";
        [field insertText:revision replacementRange:NSMakeRange(0,field.string.length)];
        CHECK([typed.draft.note isEqual:revision] && [gDraftQuestions[tid] isEqual:@""]);
        ui->_chatPendingPrompt = nil;
        ui->_chatInput.stringValue = @"A newer message";
        [field insertText:@"!" replacementRange:field.selectedRange];
        CHECK([ui->_chatInput.stringValue isEqual:@"A newer message"]);
        ui->_chatInput.stringValue = revision;
    });
    dismiss();
    CHECK([ui->_chatInput.stringValue isEqual:revision] && [gChatDrafts[tid] isEqual:revision]);
    CHECK(![PageSessionRecordForTab(tid)[@"turns"] count]);
    CHECK([window makeFirstResponder:page]);
    ClearSentDraft(ui,tid);
    ui->_chatPane.hidden = hidden;

    Choose(window, ^{ [ui shareActivePageWithChat:nil]; });
    DeliverRead(page, window);
    NSArray *contexts = SharedContextsForSession(psid, NO);
    CHECK(contexts.count == 1 && [contexts.firstObject[@"text"] isEqual:@"A short passage."]);
    ui->_chatPane.hidden = NO;
    RefreshChatContextStrip(ui);
    CHECK(!ui->_chatInput.stringValue.length && UpdateChatAction(ui) == ChatReviewPage);
    Choose(window, ^{ [ui chatSend:ui->_chatPrimary]; });
    DeliverRead(page, window);
    request = (id)ui->_pageConsent.contentViewController;
    CHECK(!request.note.stringValue.length && [request.attachments isEqual:contexts]);
    [request.recipientMenu selectItemAtIndex:1];
    Choose(review, ^{ [request choose:request.recipientMenu]; });
    CHECK(request.send.enabled && ![PageSessionRecordForTab(tid)[@"turns"] count]);
    dismiss();
    ui->_chatPane.hidden = hidden;
    ask();
    DeliverRead(page, window);
    request = (id)ui->_pageConsent.contentViewController;
    CHECK([request.attachments isEqual:contexts]);
    [request.recipientMenu selectItemAtIndex:1];
    Choose(review, ^{ [request choose:request.recipientMenu]; });
    Choose(review, ^{ [request submit:request.send]; });
    NSArray *turns = PageSessionRecordForTab(tid)[@"turns"];
    CHECK(request.sending && turns.count == 1);
    CHECK([ui->_chatStatus.stringValue hasPrefix:@"Waiting for reply"] &&
        [ui->_chatStatus.stringValue containsString:turns[0][@"recipientName"]]);
    CHECK([turns[0][@"sharedContexts"] isEqual:contexts] && [turns[0][@"recipientSessionID"] isEqual:@"reader"]);
    dismiss();
    TestFollowUp(ui, review, agent, dismiss);
    CHECK(WritePrivateJSON(sessions, before));
    method_setImplementation(show, present);
    imp_removeBlock(intercept);
    gViews[tid] = original;
    [page removeFromSuperview];
    RefreshAgentMode(ui);
    puts("Sharing: real WebKit reads respect editor, cursor, IME, session and foreground changes.");
}
