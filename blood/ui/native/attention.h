// No app activation, Dock bounce or modal run loop on launch, recovery,
// background CLI requests or wake. An explicit click may make a window key.
static void StartQuietApplication(void) {
    [CrabBrowserApplication sharedApplication];
    if (gLaunched) return;
    // Unbundled command-line launches start in the background. Register as
    // an ordinary Dock app only when macOS activates a person-chosen window.
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [NSApp finishLaunching];
    gLaunched = YES;
}

static void ShowWithoutActivation(NSWindow *window) {
    window.level = NSNormalWindowLevel;
    window.hidesOnDeactivate = NO;
    if (NSApp.active) [window makeKeyAndOrderFront:nil];
    else [window orderBack:nil];
}

static BOOL BrowserWindowAvailable(CrabWindowController *ui) {
    return ui && !ui->_retired && ChosenWindow(ui->_window) && !ui->_handoff && !ui->_markup && !ui->_pageConsent;
}

static BOOL BrowserWindowReady(CrabWindowController *ui) {
    return BrowserWindowAvailable(ui) && !ui->_chooser;
}

// A deliberate shortcut may leave address suggestions, but must let the
// input method finish composition before switching or closing the tab.
static BOOL CanUseTabCommands(CrabWindowController *ui) {
    return BrowserWindowAvailable(ui) && !ComposingText(ui->_window);
}

static BOOL PanelReady(CrabWindowController *ui, NSWindow *panel) {
    return ui && !ui->_retired && !ui->_window.miniaturized && !ui->_window.attachedSheet && ChosenWindow(panel);
}

static BOOL EditingText(NSWindow *window) {
    if (ComposingText(window)) return YES;
    NSResponder *responder = window.firstResponder;
    if (![responder isKindOfClass:NSTextView.class]) return NO;
    NSTextView *editor = (NSTextView *)responder;
    return editor.editable && editor.string.length;
}

// Feedback stays in the panel that received the action. Never create a
// second window or take the field editor away from the person typing.
static void PanelNotice(NSWindow *host, NSString *message) {
    if (!ChosenWindow(host) || ![message isKindOfClass:NSString.class] || !message.length) return;
    host.subtitle = message;
    if (!EditingText(host))
        NSAccessibilityPostNotificationWithUserInfo(host, NSAccessibilityAnnouncementRequestedNotification,
            @{NSAccessibilityAnnouncementKey:message, NSAccessibilityPriorityKey:@(NSAccessibilityPriorityLow)});
}

// A confirmed export may finish in the background, but never in another
// profile or a replacement tab. Snapshot the mutable profile's identity.
static InteractionCheck TrackTab(CrabWindowController *ui) {
    NSDictionary *space = ui->_space;
    NSString *pid = space[@"profileId"], *tab = ui->_activeTab;
    NSDictionary *profile = ProfileForId(pid);
    NSString *uuid = profile[@"uuid"] ?: @"", *storage = profile[@"storageID"] ?: @"";
    BOOL isPrivate = [profile[@"isIncognito"] boolValue];
    return ^BOOL{
        return !ui->_retired && !gClosed && !gLocked && ui->_space == space &&
            [pid isEqual:space[@"profileId"]] && profile && profile == ProfileForId(pid) &&
            [uuid isEqual:profile[@"uuid"] ?: @""] && [storage isEqual:profile[@"storageID"] ?: @""] &&
            isPrivate == [profile[@"isIncognito"] boolValue] && (tab == ui->_activeTab || [tab isEqual:ui->_activeTab]);
    };
}

// A WebKit read and a Blood reply can both outlive the interaction that
// started them, even when the same tab is frontmost again on completion.
static InteractionCheck TrackInteraction(CrabWindowController *ui, NSWindow *host, NSTextField *submitted) {
    NSUInteger input = gInputRevision, intent = ui->_captureIntent;
    InteractionCheck sameTab = TrackTab(ui);
    NSResponder *responder = host.firstResponder;
    NSTextView *editor = [responder isKindOfClass:NSTextView.class] ? (id)responder : nil;
    NSRange selection = editor.selectedRange;
    return ^BOOL{
        if (input != gInputRevision || intent != ui->_captureIntent || !sameTab()) return NO;
        BOOL focus = responder == host.firstResponder && !ComposingText(host) &&
            (!editor || NSEqualRanges(selection, editor.selectedRange));
        // A field action can run between ending the edit and AppKit
        // reselecting the submitted field. Accept only that transition.
        if (submitted && responder == host && submitted.currentEditor == host.firstResponder) {
            NSTextView *field = (id)submitted.currentEditor;
            return field && !field.hasMarkedText && NSEqualRanges(field.selectedRange, NSMakeRange(0, field.string.length));
        }
        return focus;
    };
}

// A completed save still belongs to its destination even after focus moves.
static void RequestForWindow(CrabWindowController *ui, NSWindow *host, NSData *data, void (^reply)(NSDictionary *, BOOL)) {
    if (!ui || ui->_retired || gLocked) return;
    InteractionCheck current = TrackInteraction(ui, host, nil);
    QueueUIRequest(data, ^(NSDictionary *result) {
        if (!ui->_retired && !gClosed) reply(result, current());
    });
}

// A completion can run before AppKit has detached its sheet and handed
// the key window back. Allow that transition once, never a later refocus.
static void AfterSheet(CrabWindowController *ui, NSWindow *host, NSWindow *sheet, void (^confirmed)(void)) {
    if (!ui || !host || gLocked || gClosed || ui->_retired || !NSApp.active || ui->_window.miniaturized ||
        (host.attachedSheet && host.attachedSheet != sheet) ||
        (NSApp.keyWindow && NSApp.keyWindow != host && NSApp.keyWindow != sheet)) return;
    NSUInteger intent = ui->_captureIntent, input = gInputRevision;
    void (^finish)(void) = ^{
        if (!ui->_retired && !ui->_window.miniaturized && ChosenWindow(host) &&
            intent == ui->_captureIntent && input == gInputRevision) confirmed();
    };
    if (ChosenWindow(host)) finish();
    else dispatch_async(dispatch_get_main_queue(), finish);
}

// Keep invalid input editable in the original sheet. Revalidate on Save:
// another window may have taken the name while this one was open.
typedef NS_ENUM(NSInteger, CrabNameKind) { TabName, SpaceName, ProfileName, BookmarkName };
@interface CrabNameField : NSTextField <NSTextFieldDelegate>
@property(nonatomic) CrabNameKind kind;
@property(nonatomic,weak) NSDictionary *profile;
@property(nonatomic,weak) NSTextField *hint;
@property(nonatomic,weak) NSButton *save;
- (NSString *)validName;
@end
@implementation CrabNameField
- (NSString *)validName {
    NSString *name = [self.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *error = nil;
    if ([name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
        error = @"Remove control characters from the name.";
    else if (_kind == ProfileName && [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 64)
        error = @"Use at most 64 UTF-8 bytes for a profile name.";
    else if (TransientMetadata(name, YES)) error = @"Choose a name without a sign-in link.";
    else if (_kind == ProfileName && name.length) {
        BOOL taken = gAgentProfileName.length && [gAgentProfileName caseInsensitiveCompare:name] == NSOrderedSame;
        for (NSDictionary *profile in gProfiles)
            if (profile != _profile && [profile[@"name"] caseInsensitiveCompare:name] == NSOrderedSame) taken = YES;
        if (taken) error = @"That profile name is already in use.";
    }
    _hint.stringValue = error ?: @"";
    _save.enabled = name.length && !error && ![(NSTextView *)self.currentEditor hasMarkedText];
    return _save.enabled ? name : nil;
}
- (void)controlTextDidChange:(NSNotification *)notification { [self validName]; }
@end

static BOOL LibraryReady(CrabWindowController *ui);

static void NameSheet(CrabWindowController *ui, CrabNameKind kind, NSString *initial, void (^apply)(NSString *)) {
    BOOL bookmark = kind == BookmarkName;
    if (!(bookmark ? LibraryReady(ui) : BrowserWindowReady(ui))) return;
    NSWindow *host = bookmark ? ui->_libraryPanel : ui->_window;
    if (ComposingText(host)) return;
    BOOL create = initial == nil;
    NSDictionary *profile = ProfileForId(ui->_space[@"profileId"]);
    NSString *oldProfile = profile[@"name"], *oldSpace = ui->_space[@"title"];
    InteractionCheck current = TrackTab(ui);
    NSUInteger intent = ++ui->_captureIntent;
    NSString *noun = bookmark ? @"Bookmark" : kind == TabName ? @"Tab" : kind == SpaceName ? @"Space" : @"Profile";
    NSAlert *sheet = [NSAlert new];
    sheet.messageText = [NSString stringWithFormat:@"%@ %@", create ? @"New" : @"Rename", noun];
    NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0,0,320,51)];
    CrabNameField *field = [[CrabNameField alloc] initWithFrame:NSMakeRect(0,23,320,26)];
    field.kind = kind;
    field.profile = create ? nil : profile;
    field.placeholderString = field.accessibilityLabel = [noun stringByAppendingString:@" name"];
    field.stringValue = initial ?: @"";
    field.usesSingleLineMode = YES;
    field.delegate = field;
    NSTextField *hint = [NSTextField labelWithString:@""];
    hint.frame = NSMakeRect(0,0,320,18);
    hint.font = [NSFont systemFontOfSize:12];
    field.hint = hint;
    [box addSubview:field];
    [box addSubview:hint];
    sheet.accessoryView = box;
    field.save = [sheet addButtonWithTitle:create ? @"Create" : @"Rename"];
    [sheet addButtonWithTitle:@"Cancel"];
    sheet.window.initialFirstResponder = field;
    [field validName];
    [sheet beginSheetModalForWindow:host completionHandler:^(NSModalResponse result) {
        if (result != NSAlertFirstButtonReturn || !field.validName) return;
        AfterSheet(ui, host, sheet.window, ^{
            if (!current() || !(bookmark ? LibraryReady(ui) : BrowserWindowReady(ui)) || intent != ui->_captureIntent ||
                ![oldProfile isEqual:profile[@"name"]] || ![oldSpace isEqual:ui->_space[@"title"]]) return;
            NSString *name = field.validName;
            if (name && ![name isEqual:initial]) apply(name);
        });
    }];
}

static void DispatchQuietEvent(void) {
    @autoreleasepool {
        NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
    }
}

@interface CrabNotice : NSObject
@property(nonatomic) NSModalResponse response;
@end
@implementation CrabNotice
- (void)choose:(NSButton *)button { self.response = button.tag; }
@end

static NSModalResponse QuietChoice(NSAlert *alert) {
    CrabNotice *choice = [CrabNotice new];
    [alert layout];
    NSInteger answer = NSAlertFirstButtonReturn;
    for (NSButton *button in alert.buttons) {
        button.tag = answer++;
        button.target = choice;
        button.action = @selector(choose:);
    }
    NSWindow *window = alert.window;
    [window center];
    ShowWithoutActivation(window);
    while (!choice.response && window.visible) DispatchQuietEvent();
    [window orderOut:nil];
    return choice.response;
}

// The site delegate holds the callbacks. Chrome only keeps identifiers,
// request types and verified origins, never site messages or form values.
// The current space owns this list; reviewing does not select a tab.
static NSString *PageRequestLabel(NSString *kind) {
    if ([kind isEqual:@"alert"]) return @"Page alert";
    if ([kind isEqual:@"prompt"]) return @"Page prompt";
    if ([kind isEqual:@"confirm"]) return @"Confirmation";
    if ([kind isEqual:@"beforeunload"]) return @"Leave page";
    if ([kind isEqual:@"http_auth"]) return @"Website sign-in";
    if ([kind isEqual:@"file_chooser"]) return @"Choose files";
    return BNKPermissionLabel(kind);
}

static void RefreshSiteRequests(CrabWindowController *ui) {
    if (gLocked || !ui || ui->_retired || !ui->_requestsButton) return;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *tab in ui->_tabs) {
        NSString *tid = tab[@"id"];
        if (!gViews[tid]) continue;
        for (NSDictionary *request in BNKPageRequests(tid))
            [rows addObject:@{@"tab":tid, @"request":request}];
    }
    if ([rows isEqual:ui->_pageRequests]) return;
    NSArray *before = ui->_pageRequests;
    ui->_pageRequests = rows;
    [ui->_handoff refresh];
    NSMutableSet *changed = [NSMutableSet setWithArray:[before valueForKey:@"tab"] ?: @[]];
    [changed addObjectsFromArray:[rows valueForKey:@"tab"]];
    NSMutableIndexSet *indexes = [NSMutableIndexSet indexSet];
    for (NSUInteger i=0; i<MIN(ui->_tabs.count,(NSUInteger)ui->_table.numberOfRows); ++i)
        if ([changed containsObject:ui->_tabs[i][@"id"]]) [indexes addIndex:i];
    if (indexes.count) [ui->_table reloadDataForRowIndexes:indexes columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    NSUInteger n = rows.count;
    NSButton *button = ui->_requestsButton;
    button.title = n > 1 ? [NSString stringWithFormat:@"Review %lu Page Requests…",(unsigned long)n] : @"Review Page Request…";
    button.toolTip = @"A page is waiting for a response (⌥⌘R)";
    button.hidden = !n;
    ui->_requestsHeight.constant = n ? 32 : 0;
    if (ui->_activeTab.length)
        ui->_stopButton.enabled = gViews[ui->_activeTab].loading || BNKPageRequests(ui->_activeTab).count;
    // Leave the address editor, pane frames and selection alone, including
    // when the sidebar is hidden. The site icon remains the same width.
    ui->_recentPermission = @{};
    UpdateSiteButton(ui);
    if (n && !before.count && BrowserWindowReady(ui) && !EditingText(ui->_window))
        NSAccessibilityPostNotificationWithUserInfo(ui->_siteButton, NSAccessibilityAnnouncementRequestedNotification,
            @{NSAccessibilityAnnouncementKey:@"Page waiting for a response. Review in the View menu.",
              NSAccessibilityPriorityKey:@(NSAccessibilityPriorityLow)});
}

static BOOL CanReviewPageRequest(CrabWindowController *ui) {
    return BrowserWindowReady(ui) && !ComposingText(ui->_window);
}

@implementation CrabWindowController (PageRequests)
- (void)reviewPageRequest:(NSMenuItem *)sender {
    if (!CanReviewPageRequest(self)) return;
    NSDictionary *row = sender.representedObject;
    RefreshSiteRequests(self);
    if (![_pageRequests containsObject:row]) return;
    BNKReviewPageRequest(row[@"tab"], row[@"request"][@"id"], _window);
}
- (void)showPageRequests:(id)sender {
    if (!CanReviewPageRequest(self)) return;
    RefreshSiteRequests(self);
    if (!_pageRequests.count) return;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Pages waiting for a response"];
    for (NSDictionary *row in _pageRequests) {
        NSDictionary *request = row[@"request"];
        NSString *origin = request[@"origin"];
        NSString *label = [NSString stringWithFormat:@"%@  ·  %@",
            PageRequestLabel(request[@"kind"]), origin.length ? origin : @"Unverified origin"];
        NSMenuItem *item = [menu addItemWithTitle:label action:@selector(reviewPageRequest:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = row;
        if ([row[@"tab"] isEqual:_activeTab]) item.state = NSControlStateValueOn;
        NSDictionary *tab = TabForId(self,row[@"tab"]);
        item.toolTip = [NSString stringWithFormat:@"Waiting in %@",SingleLineLabel(tab[@"title"] ?: @"Untitled tab",100)];
    }
    if (menu.numberOfItems == 1) { [self reviewPageRequest:menu.itemArray.firstObject]; return; }
    NSButton *anchor = sender == _requestsButton ? _requestsButton : _siteButton;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,NSMaxY(anchor.bounds)) inView:anchor];
}
@end
