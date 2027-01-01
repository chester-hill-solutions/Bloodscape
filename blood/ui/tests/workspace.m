// Standalone test only: run the production window, delegate and shell paths.
// No test switches in the app, IPC protocol or web content.
#import <LocalAuthentication/LocalAuthentication.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <WebKit/WebKit.h>

// The app compiled into this fixture can never present a real Mac login.
@interface TestOwnerContext : NSObject
@property(nonatomic, readonly) LABiometryType biometryType;
- (BOOL)canEvaluatePolicy:(LAPolicy)policy error:(NSError **)error;
- (void)evaluatePolicy:(LAPolicy)policy localizedReason:(NSString *)reason reply:(void (^)(BOOL, NSError *))reply;
- (void)invalidate;
@end

// Keep authorization off the desktop and route the two HTTPS requests
// through an in-memory URL protocol in this executable only.
@interface TestGoogleBrowser : ASWebAuthenticationSession
@property(nonatomic, strong) NSURL *authorizationURL;
@property(nonatomic, strong) ASWebAuthenticationSessionCallback *expectedCallback;
@property(nonatomic, copy) ASWebAuthenticationSessionCompletionHandler finishLogin;
@property(nonatomic) BOOL started;
@end
@interface NSURLSession (TestGoogle)
+ (NSURLSession *)fixtureSessionWithConfiguration:(NSURLSessionConfiguration *)config
        delegate:(id<NSURLSessionDelegate>)delegate delegateQueue:(NSOperationQueue *)queue;
@end

// Including a .m as a header otherwise enables header-only nullability warnings.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"
#define LAContext TestOwnerContext
#define SecretCall FixtureSecretCall
#define ASWebAuthenticationSession TestGoogleBrowser
#define sessionWithConfiguration fixtureSessionWithConfiguration
#import "../native/ui.m"
#undef sessionWithConfiguration
#undef ASWebAuthenticationSession
#undef SecretCall
#undef LAContext
#pragma clang diagnostic pop
#import <objc/runtime.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); exit(1); \
} } while (0)

@interface TestFrame : NSObject
@property (strong) WKSecurityOrigin *securityOrigin;
@end
@implementation TestFrame
@end

// Record confirmation sheets instead of presenting them. NSApp's foreground
// signal changes only during a synchronous action; no OS activation is sent.
static NSWindow *chosenWindow;
@interface TestSitePanel : CrabSiteData
@end
@implementation TestSitePanel
- (BOOL)isKeyWindow { return chosenWindow == self; }
- (BOOL)isVisible { return chosenWindow == self; }
@end

static NSAlert *confirmation;
static void (^answer)(NSModalResponse);
static void AsFrontmost(void (^perform)(void)) {
    Method active = class_getInstanceMethod(NSApplication.class, @selector(isActive));
    IMP signal = imp_implementationWithBlock(^BOOL(id app) { (void)app; return YES; });
    class_replaceMethod(CrabBrowserApplication.class, @selector(isActive), signal, method_getTypeEncoding(active));
    perform();
    class_replaceMethod(CrabBrowserApplication.class, @selector(isActive),
        method_getImplementation(active), method_getTypeEncoding(active));
    imp_removeBlock(signal);
    CHECK(!NSApp.active);
}

static NSWindow *finishingParent, *finishingSheet;

@interface TestWorkPanel : NSPanel
@property BOOL dismissed;
@end
@implementation TestWorkPanel
- (BOOL)isVisible { return !self.dismissed; }
- (BOOL)isKeyWindow { return chosenWindow == self; }
- (void)orderOut:(id)sender { (void)sender; self.dismissed = YES; }
@end

static void Choose(NSWindow *window, void (^perform)(void)) {
    chosenWindow = window;
    AsFrontmost(perform);
    chosenWindow = nil;
}

static void ResignApplication(void) {
    [gApplicationDelegate applicationDidResignActive:
        [NSNotification notificationWithName:NSApplicationDidResignActiveNotification object:NSApp]];
}

static NSWindow *minimized, *expectedHandoff;
static NSUInteger orders;
static NSImage *installedMark;

// Exercise actual field editors without ever putting a window on the desktop.
// Model only Window Server signals; leave first responder to AppKit.
static void OverrideWindow(SEL selector, id block) {
    Method method = class_getInstanceMethod(NSWindow.class, selector);
    CHECK(method && class_addMethod(CrabBrowserWindow.class, selector,
        imp_implementationWithBlock(block), method_getTypeEncoding(method)));
}

static void KeepOffscreen(void) {
    Method icon = class_getInstanceMethod(NSApplication.class, @selector(setApplicationIconImage:));
    CHECK(class_addMethod(CrabBrowserApplication.class, @selector(setApplicationIconImage:),
        imp_implementationWithBlock(^(id app, NSImage *image) { (void)app; installedMark = image; }), method_getTypeEncoding(icon)));
    Method key = class_getInstanceMethod(NSApplication.class, @selector(keyWindow));
    CHECK(class_addMethod(CrabBrowserApplication.class, @selector(keyWindow),
        imp_implementationWithBlock(^NSWindow *(id app) { (void)app; return chosenWindow; }), method_getTypeEncoding(key)));
    OverrideWindow(@selector(isKeyWindow), ^BOOL(NSWindow *window) { return window == chosenWindow; });
    OverrideWindow(@selector(isVisible), ^BOOL(NSWindow *window) {
        return window == chosenWindow || (window == finishingParent && chosenWindow == finishingSheet);
    });
    NSWindow *(*attached)(id,SEL) = (void *)class_getMethodImplementation(NSWindow.class, @selector(attachedSheet));
    OverrideWindow(@selector(attachedSheet), ^NSWindow *(NSWindow *window) {
        return window == finishingParent ? finishingSheet : attached(window, @selector(attachedSheet));
    });
    Method modal = class_getInstanceMethod(NSAlert.class, @selector(runModal));
    method_setImplementation(modal, imp_implementationWithBlock(^NSModalResponse(NSAlert *alert) {
        (void)alert;
        CHECK(!"unexpected modal alert");
        return NSModalResponseAbort;
    }));
    Method begin = class_getInstanceMethod(NSAlert.class, @selector(beginSheetModalForWindow:completionHandler:));
    method_setImplementation(begin, imp_implementationWithBlock(^(NSAlert *alert, NSWindow *parent, void (^reply)(NSModalResponse)) {
        CHECK(!confirmation && NSApp.active && !gLocked);
        if ([parent isKindOfClass:CrabSiteData.class]) {
            CHECK([(CrabSiteData *)parent current] && parent == chosenWindow);
            CHECK([alert.buttons.firstObject.title isEqual:@"Cancel"] && alert.buttons.lastObject.hasDestructiveAction);
        }
        else CHECK(([parent isKindOfClass:CrabBrowserWindow.class] || [parent isKindOfClass:TestWorkPanel.class]) &&
            parent == chosenWindow && !parent.miniaturized);
        confirmation = alert;
        answer = [reply copy];
    }));
    OverrideWindow(@selector(orderBack:), ^(NSWindow *window, id sender) {
        CHECK(!NSApp.active && !window.keyWindow && !sender);
        orders++;
    });
    OverrideWindow(@selector(isMiniaturized), ^BOOL(NSWindow *window) { return window == minimized; });
    OverrideWindow(@selector(makeKeyAndOrderFront:), ^(NSWindow *window, id sender) {
        CHECK(window == expectedHandoff && NSApp.active && !sender);
        chosenWindow = window;
        expectedHandoff = nil;
    });
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification
        object:nil queue:nil usingBlock:^(NSNotification *event) {
            (void)event;
            CHECK(!"browser activated");
        }];
}

static uint64_t Remember(const void *bytes, size_t length, uint64_t title) {
    // Stand in for the metadata callback tested in ui_tests.blood.
    (void)title;
    return ![Text(bytes,length) isEqual:@"https://review.example.test/oauth?code=example"];
}

static NSDictionary *Space(NSString *name) {
    NSString *other = [name stringByAppendingString:@"-other"];
    return @{@"id":name, @"windowId":name, @"title":name, @"profileId":@"sample",
        @"profileUUID":@"", @"active":name, @"activePane":@"main",
        @"tabs":@[@{@"id":name, @"title":@"Page", @"url":@"about:blank", @"movable":@YES},
                  @{@"id":other, @"title":@"Other", @"url":@"about:blank", @"movable":@YES}],
        @"panes":@{@"main":name}, @"layout":@{@"kind":@"pane", @"paneID":@"main"}, @"recentlyClosed":@[]};
}

static NSDictionary *ShellRequest(NSString *op, NSString *window, NSString *tab, NSString *url) {
    NSDictionary *request = @{@"op":op, @"window_id":window, @"target_window":@"two",
        @"tab_id":tab, @"url":url};
    NSString *line = [[NSString alloc] initWithData:Encoded(request) encoding:NSUTF8StringEncoding];
    NSString *reply = HandleShellControlRequest(FrontWindow(), line);
    NSDictionary *result = [NSJSONSerialization JSONObjectWithData:[reply dataUsingEncoding:NSUTF8StringEncoding]
        options:0 error:nil];
    CHECK([result[@"op"] isEqual:op] && result[@"ok"]);
    return result;
}

static NSDictionary *ShellTab(NSString *op, NSString *window, NSString *tab) {
    return ShellRequest(op,window,tab,@"about:blank");
}

static NSDictionary *Shell(NSString *op, NSString *window) {
    return ShellTab(op,window,[window stringByAppendingString:@"-other"]);
}

static void RefuseEdits(NSString *window) {
    for (NSString *op in @[@"navigate", @"select_tab", @"close_tab", @"new_tab", @"split", @"new_window",
                           @"focus_window", @"close_window", @"tear_out"]) {
        NSDictionary *result = Shell(op, window);
        CHECK(![result[@"ok"] boolValue] && [result[@"notice"] hasPrefix:@"Browser in use"]);
    }
}

static void TestPaneCommands(CrabWindowController *ui, CrabWindowController *other) {
    NSWindow *window = ui->_window;
    NSRect frame = window.frame;
    NSAppearance *original = window.appearance;
    WKWebView *page = gViews[ui->_activeTab];
    NSView *host = page.superview;
    NSDictionary *placement = WindowPlacement(other);
    NSString *address = ui->_address.stringValue;
    ui->_address.stringValue = [@"https://example.test/" stringByPaddingToLength:1600 withString:@"long-path/" startingAtIndex:0];
    CHECK(window.contentMinSize.width == 900 && window.contentMinSize.height == 520);
    for (NSString *name in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
        window.appearance = [NSAppearance appearanceNamed:name];
        for (NSNumber *width in @[@1280,@1180,@1150,@1149,@900]) {
            [window setContentSize:NSMakeSize(width.doubleValue,520)];
            [ui windowDidResize:[NSNotification notificationWithName:NSWindowDidResizeNotification object:window]];
            CHECK(ui->_chatPane.hidden == (width.integerValue < 1150) && !ui->_sidebarView.hidden);
            CHECK(NSWidth(ui->_paneHost.bounds) >= 600 && NSWidth(ui->_address.frame) >= 320);
            CHECK(NSEqualRects(host.frame,ui->_paneHost.bounds));
            for (NSView *child in host.subviews) if ([child isKindOfClass:CrabStartView.class]) {
                [child layoutSubtreeIfNeeded];
                CHECK(fabs(NSMidX(((CrabStartView *)child).mark.frame)-NSMidX(host.bounds)) <= 1);
            }
            BOOL resumeHidden = ui->_resumeAddress.hidden;
            ui->_resumeAddress.hidden = NO;
            [window.contentView layoutSubtreeIfNeeded];
            CHECK(NSWidth(ui->_address.frame) >= 320);
            NSStackView *bar = (id)ui->_address.superview;
            CGFloat edge = 0;
            for (NSView *control in bar.arrangedSubviews) {
                if (control.hidden) continue;
                CHECK(NSMinX(control.frame) >= edge && NSMaxX(control.frame) <= NSWidth(bar.bounds));
                edge = NSMaxX(control.frame);
            }
            ui->_resumeAddress.hidden = resumeHidden;
        }
    }
    CHECK([gAgentPaneMenu.title isEqual:@"Show Agent"] && [gSidebarMenu.title isEqual:@"Hide Sidebar"]);
    Choose(window, ^{
        [ui toggleAgent:nil];
        CHECK(ui->_sidebarView.hidden && !ui->_chatPane.hidden && NSWidth(ui->_paneHost.bounds) == 600);
        CHECK([ui->_agentToggle.accessibilityLabel isEqual:gAgentPaneMenu.title]);
        CHECK(NSHeight(ui->_contextScroll.frame) >= 18 && NSHeight(ui->_contextScroll.frame) <= 104);
        CHECK(NSWidth(ui->_chatInput.frame) == 276 && NSMinY(ui->_chatInput.frame) > NSMaxY(ui->_sharePageButton.frame));
        CHECK(NSMaxX(ui->_sharePageButton.frame) < NSMinX(ui->_chatPrimary.frame));
        CHECK(NSMidY([ui->_sharePageButton alignmentRectForFrame:ui->_sharePageButton.frame]) == NSMidY([ui->_chatPrimary alignmentRectForFrame:ui->_chatPrimary.frame]));
        NSString *before = ui->_chatInput.stringValue;
        ui->_chatInput.stringValue = [@"Many lines " stringByPaddingToLength:1600 withString:@"long text " startingAtIndex:0];
        FitChatDraft(ui);
        [window.contentView layoutSubtreeIfNeeded];
        CHECK(NSHeight(ui->_chatInput.frame) <= 112 && NSHeight(ui->_chatScroll.frame) > 0);
        ui->_chatInput.stringValue = before;
        FitChatDraft(ui);
        [ui toggleSidebar:nil];
        CHECK(!ui->_sidebarView.hidden && ui->_chatPane.hidden);
        [ui toggleSidebar:nil];
        CHECK(ui->_sidebarView.hidden && !ui->_chatPane.hidden);
        [ui toggleAgent:nil];
        CHECK(ui->_sidebarView.hidden && ui->_chatPane.hidden);
        [window setContentSize:NSMakeSize(1300,700)];
        [ui windowDidResize:[NSNotification notificationWithName:NSWindowDidResizeNotification object:window]];
        RefreshAgentMode(ui);
        CHECK(ui->_sidebarView.hidden && ui->_chatPane.hidden && ui->_sessionsButton.window == window);
        CHECK([WindowPlacement(ui)[@"agentHidden"] boolValue]);
        [ui toggleAgent:nil];
        [ui toggleSidebar:nil];
    });
    CHECK(page == gViews[ui->_activeTab] && page.superview == host && [placement isEqual:WindowPlacement(other)]);
    window.appearance = original;
    ui->_address.stringValue = address;
    [window setFrame:frame display:NO];
    [ui windowDidResize:[NSNotification notificationWithName:NSWindowDidResizeNotification object:window]];
}
static void CheckVisibleDraftLines(NSTextField *field, CGFloat cap, NSUInteger minimum, BOOL atEnd) {
    NSTextView *editor = (id)field.currentEditor;
    NSLayoutManager *layout = editor.layoutManager;
    [layout ensureLayoutForTextContainer:editor.textContainer];
    NSRect visible = editor.visibleRect;
    CGFloat top = NSMinY(visible) - editor.textContainerOrigin.y, bottom = top + NSHeight(visible);
    NSUInteger whole = 0, partial = 0;
    NSRect last = NSZeroRect;
    for (NSUInteger glyph = 0; glyph < layout.numberOfGlyphs;) {
        NSRange range;
        last = [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:&range];
        glyph = NSMaxRange(range);
        if (NSMaxY(last) <= top || NSMinY(last) >= bottom) continue;
        if (NSMinY(last) >= top && NSMaxY(last) <= bottom) whole++;
        else partial++;
    }
    NSLog(@"Draft lines: field %@ clip %@ visible %@ origin %@ font %@ default %.3f last %@ whole %lu partial %lu caret %lu/%lu",
        NSStringFromRect(field.bounds), NSStringFromRect(editor.superview.frame), NSStringFromRect(visible),
        NSStringFromPoint(editor.textContainerOrigin), editor.font, [layout defaultLineHeightForFont:editor.font],
        NSStringFromRect(last), whole, partial, editor.selectedRange.location, editor.string.length);
    CHECK(NSHeight(field.frame) <= cap && whole >= minimum && !partial);
    if (atEnd) CHECK(top > 0 && NSMinY(last) >= top && NSMaxY(last) <= bottom && editor.selectedRange.location == editor.string.length);
}

static void CheckDraftLines(NSTextField *field, CGFloat cap, NSUInteger minimum) {
    CheckVisibleDraftLines(field,cap,minimum,YES);
}

static void TestChatRecovery(CrabWindowController *ui) {
    NSString *path = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    NSDictionary *saved = ReadJSONFile(path);
    NSNumber *epoch = gCooperation[@"agentEpoch"] ?: @0;
    NSDictionary *reader = @{@"id":@"reader", @"pid":@(getpid()), @"epoch":epoch, @"readOnly":@YES,
        @"grants":@[@"ask:user",@"act:page"], @"eventChannel":@YES};
    NSMutableDictionary *writer = [reader mutableCopy];
    writer[@"readOnly"] = @NO;
    writer[@"id"] = @"writer";
    NSWindow *window = ui->_window;
    NSResponder *focus = window.firstResponder;
    CHECK(!ui->_setupPanel && !ui->_chatInput.stringValue.length && !ui->_chatPane.hidden);
    CHECK(ui->_workSwitcher.accessibilityLabel.length);
    // Capture only the ordering request. No panel may reach Window Server.
    Method order = class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:));
    __block NSWindow *shown = nil;
    IMP capture = imp_implementationWithBlock(^(NSWindow *panel, id sender) {
        CHECK(!sender && !shown && (panel == ui->_setupPanel || panel == ui->_agentPanel));
        shown = panel;
    });
    IMP original = method_setImplementation(order,capture);
    void (^checkAction)(NSString *) = ^(NSString *title) {
        RefreshAgentMode(ui);
        CHECK(ui->_chatPrimary.enabled && [ui->_chatPrimary.title isEqual:title]);
        CHECK(ui->_chatPrimary.bezelStyle == NSBezelStyleRounded && [ui->_chatPrimary.bezelColor isEqual:NSColor.controlAccentColor]);
        CHECK(!ui->_chatPrimary.keyEquivalent.length);
        CHECK([ui->_chatPrimary.accessibilityLabel isEqual:title] && ui->_chatPrimary.accessibilityHelp.length);
    };
    CHECK(WritePrivateJSON(path,@{@"sessions":@[]}));
    NSString *draft = @"Keep this draft";
    ui->_chatInput.stringValue = draft;
    RecordChatEdit(ui,nil);
    checkAction(@"Connect…");
    NSFont *originalFont = ui->_chatInput.font;
    for (NSNumber *points in @[@11,@15,@16]) {
        ui->_chatInput.font = [NSFont systemFontOfSize:points.doubleValue];
        CHECK([window makeFirstResponder:ui->_chatInput]);
        NSTextView *live = (id)ui->_chatInput.currentEditor;
        Choose(window, ^{
            NSString *lines = [@"" stringByPaddingToLength:600 withString:@"draft line\n" startingAtIndex:0];
            [live insertText:lines replacementRange:NSMakeRange(0,live.string.length)];
            [window.contentView layoutSubtreeIfNeeded];
            CheckDraftLines(ui->_chatInput,112,5);
            [live insertText:draft replacementRange:NSMakeRange(0,live.string.length)];
        });
        CHECK([window makeFirstResponder:nil]);
    }
    ui->_chatInput.font = originalFont;
    CHECK([window makeFirstResponder:ui->_chatInput]);
    Choose(window, ^{
        NSString *lines = [@"" stringByPaddingToLength:359 withString:@"line text\n" startingAtIndex:0];
        NSTextView *live = (id)ui->_chatInput.currentEditor;
        [live insertText:lines replacementRange:NSMakeRange(0,live.string.length)];
        for (NSValue *value in @[[NSValue valueWithRange:NSMakeRange(160,4)], [NSValue valueWithRange:NSMakeRange(164,0)],
                                 [NSValue valueWithRange:NSMakeRange(lines.length,0)],
                                 [NSValue valueWithRange:NSMakeRange(7,7)]]) {
            NSRange range = value.rangeValue;
            live.selectedRange = range;
            [live scrollRangeToVisible:range];
            [ui toggleAgent:nil];
            CHECK(ui->_chatPane.hidden && !ui->_chatInput.currentEditor);
            CrabWebView *page = ActiveBrowserPage(ui);
            CHECK([window makeFirstResponder:page]);
            [ui toggleAgent:nil];
            CHECK(!ui->_chatPane.hidden && window.firstResponder == page);
            CHECK([window makeFirstResponder:ui->_chatInput]);
            [window.contentView layoutSubtreeIfNeeded];
            live = (id)ui->_chatInput.currentEditor;
            CHECK(live == window.firstResponder && [live.string isEqual:lines] && NSEqualRanges(live.selectedRange,range));
            NSUInteger glyph = [live.layoutManager glyphIndexForCharacterAtIndex:MIN(range.location,lines.length-1)];
            NSRect row = [live.layoutManager lineFragmentRectForGlyphAtIndex:glyph effectiveRange:nil];
            row.origin.y += live.textContainerOrigin.y;
            CHECK(NSMinY(row) >= NSMinY(live.visibleRect) && NSMaxY(row) <= NSMaxY(live.visibleRect));
            CheckVisibleDraftLines(ui->_chatInput,112,5,NO);
        }
        NSString *revised = @"Question 2: do all trips include the train connection?";
        [live insertText:revised replacementRange:NSMakeRange(0,live.string.length)];
        NSRange caret = live.selectedRange;
        CHECK(NSEqualRanges(caret,NSMakeRange(revised.length,0)));
        CHECK([window makeFirstResponder:ActiveBrowserPage(ui)]);
        [ui toggleAgent:nil];
        [ui toggleAgent:nil];
        CHECK([window makeFirstResponder:ui->_chatInput]);
        CHECK([ui->_chatInput.stringValue isEqual:revised] && NSEqualRanges(ui->_chatInput.currentEditor.selectedRange,caret));
        NSRange moved = [revised rangeOfString:@"train"];
        ui->_chatInput.currentEditor.selectedRange = moved;
        CHECK([window makeFirstResponder:ActiveBrowserPage(ui)]);
        CHECK([window makeFirstResponder:ui->_chatInput]);
        CHECK(NSEqualRanges(ui->_chatInput.currentEditor.selectedRange,moved));
    });
    NSTextView *editor = (id)ui->_chatInput.currentEditor;
    Choose(window, ^{
        NSString *shortWrap = @"x 7 bikes arriving by noon  7 bikes arriving by";
        [editor insertText:shortWrap replacementRange:NSMakeRange(0,editor.string.length)];
        [window.contentView layoutSubtreeIfNeeded];
        NSRect used = [editor.layoutManager usedRectForTextContainer:editor.textContainer];
        CHECK(NSHeight(used) > 30 && NSHeight(editor.visibleRect) >= NSHeight(used) && NSMinY(editor.visibleRect) == 0);
        NSString *paste = [@"One long question " stringByPaddingToLength:600 withString:@"about this page " startingAtIndex:0];
        [editor insertText:paste replacementRange:NSMakeRange(0,editor.string.length)];
        [window.contentView layoutSubtreeIfNeeded];
        CheckDraftLines(ui->_chatInput,112,5);
        CHECK([gChatDrafts[ui->_activeTab] isEqual:paste]);
        [editor insertText:@"" replacementRange:NSMakeRange(0,editor.string.length)];
        CHECK(ui->_draftHeight.constant == 30);
        [editor insertText:draft replacementRange:NSMakeRange(0,editor.string.length)];
        CHECK(ui->_draftHeight.constant == 30 && [editor.string isEqual:draft]);
    });
    editor.selectedRange = NSMakeRange(2,4);
    Choose(window, ^{
        CHECK([ui control:ui->_chatInput textView:editor doCommandBySelector:@selector(insertNewline:)]);
    });
    [ui chatSend:ui->_chatPrimary];
    CHECK(!shown && !ui->_setupPanel && !confirmation);
    Choose(window, ^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK(shown && shown == ui->_setupPanel && !ui->_setupPanel.chosen.length);
    CHECK(editor == window.firstResponder && NSEqualRanges(editor.selectedRange,NSMakeRange(2,4)));
    ui->_setupPanel = nil;
    shown = nil;
    CHECK(WritePrivateJSON(path,@{@"sessions":@[reader]}));
    checkAction(@"Connect…");
    CHECK(ui->_sessionRows.count == 1);
    [editor setMarkedText:@"かな" selectedRange:NSMakeRange(1,0) replacementRange:editor.selectedRange];
    NSRange mark = editor.markedRange;
    Choose(window, ^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK(!shown && editor.hasMarkedText && NSEqualRanges(mark,editor.markedRange));
    [editor unmarkText];
    [editor insertText:draft replacementRange:NSMakeRange(0,editor.string.length)];
    editor.selectedRange = NSMakeRange(2,4);
    CHECK(SetAgentControl(YES,NO));
    checkAction(@"Sessions…");
    Choose(window, ^{ [ui chatSend:ui->_chatInput]; });
    CHECK(!shown);
    Choose(window, ^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK(shown && shown == ui->_agentPanel);
    shown = nil;
    CHECK(SetAgentControl(NO,NO));
    CHECK(WritePrivateJSON(path,@{@"sessions":@[writer]}));
    checkAction(@"Review Request…");
    CHECK(!shown && !confirmation && !ui->_pageConsent && [editor.string isEqual:draft]);
    CHECK(editor == window.firstResponder && NSEqualRanges(editor.selectedRange,NSMakeRange(2,4)));
    method_setImplementation(order,original);
    imp_removeBlock(capture);
    CHECK([window makeFirstResponder:focus]);
    ui->_chatInput.stringValue = @"";
    RecordChatEdit(ui,nil);
    CHECK(WritePrivateJSON(path,saved ?: @{}));
    RefreshAgentMode(ui);
}

// Legacy ICNS frames can decode at the right size and still contain noise.
// Compare premultiplied pixels so transparent RGB and rounding don't matter.
static void CheckSmallIcons(NSString *source) {
    for (NSString *name in @[@"icon_16x16.png", @"icon_32x32.png"]) {
        NSBitmapImageRep *(^bitmap)(NSString *) = ^(NSString *dir) {
            NSData *data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:name]];
            return [[NSBitmapImageRep alloc] initWithData:data];
        };
        NSBitmapImageRep *a = bitmap(source), *b = bitmap(@"check.iconset");
        CHECK(a && b && a.pixelsWide == b.pixelsWide && a.pixelsHigh == b.pixelsHigh);
        CGFloat error = 0;
        for (NSInteger y = 0; y < a.pixelsHigh; y++) for (NSInteger x = 0; x < a.pixelsWide; x++) {
            NSColor *p = [[a colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            NSColor *q = [[b colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            CHECK(p && q);
            error += fabs(p.alphaComponent - q.alphaComponent);
            for (NSInteger i = 0; i < 3; i++)
                error += fabs(CGColorGetComponents(p.CGColor)[i] * p.alphaComponent -
                              CGColorGetComponents(q.CGColor)[i] * q.alphaComponent);
        }
        CHECK(error / (4 * a.pixelsWide * a.pixelsHigh) < 0.03);
    }
}

static BOOL QuietLaunchReady(void) {
    NSRunningApplication *process = NSRunningApplication.currentApplication;
    NSApplicationActivationPolicy appKit = NSApp.activationPolicy;
    NSApplicationActivationPolicy system = process.activationPolicy;
    CHECK(!NSApp.active && !process.active);
    CHECK(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != getpid());
    CHECK(appKit != NSApplicationActivationPolicyRegular && system != NSApplicationActivationPolicyRegular);
    return appKit == NSApplicationActivationPolicyAccessory && system == NSApplicationActivationPolicyAccessory;
}

static void TestQuietLaunch(void) {
    CrabWindowController *one = WindowWithID(@"one"), *two = WindowWithID(@"two");
    CHECK(one && two && FrontWindow() == one && orders == 2);
    CrabStartView *start = [[CrabStartView alloc] initWithFrame:one->_paneHost.bounds controller:one];
    CHECK(CrabBrandImage().valid && start.mark.image == CrabBrandImage());
    CHECK(installedMark == start.mark.image);
    NSString *original = NSProcessInfo.processInfo.environment[@"CRAB_TEST_MARK"];
    if (original) CHECK([[[NSImage alloc] initWithContentsOfFile:original].TIFFRepresentation isEqual:start.mark.image.TIFFRepresentation]);
    if (getenv("CRAB_TEST_ICONSET")) CheckSmallIcons(original.stringByDeletingLastPathComponent);
    QuietLaunchReady();
    TestPaneCommands(one,two);
    ShowWithoutActivation(one->_window);
    CHECK(orders == 3 && !one->_window.visible && !two->_window.visible);
}

static void TestWindowCheckpoints(void);

static void TestAttention(void) {
    CrabWindowController *one = WindowWithID(@"one"), *two = WindowWithID(@"two");
    WKWebView *web = gViews[@"two"];
    CHECK(web.UIDelegate && !web.configuration.websiteDataStore.persistent);

    NSNumber *expiry = @(NSDate.date.timeIntervalSince1970 + 120);
    CHECK(BNKWritePrivateData(PromptReplyPath(@"q_1"), NSData.data));
    CHECK(AppendPrivateLine(ChatLogPath(), @{@"role":@"question", @"id":@"q_1", @"text":@"First?",
        @"page_session_id":@"ps_one", @"expiresAt":expiry}));
    RefreshChatPane(one);
    CHECK(one->_table.selectedRow == 0 && [one->_activeTab isEqual:@"one"]);
    NSRange reading = [one->_chatText.string rangeOfString:@"First?"];
    CHECK(reading.location != NSNotFound);
    one->_chatText.selectedRange = reading;
    one->_chatInput.stringValue = @"Unsent reply";
    [one controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:one->_chatInput]];
    CHECK([gDraftQuestions[@"one"] isEqual:@"q_1"]);

    CHECK([one->_window makeFirstResponder:one->_address]);
    NSTextView *editor = (NSTextView *)one->_address.currentEditor;
    CHECK(editor && editor == one->_window.firstResponder);
    editor.string = @"address being edited";
    editor.selectedRange = NSMakeRange(8, 5);
    RefuseEdits(@"one");
    CHECK(NSEqualRanges(editor.selectedRange, NSMakeRange(8, 5)));
    [editor setMarkedText:@"かな" selectedRange:NSMakeRange(1, 0) replacementRange:editor.selectedRange];
    NSRange mark = editor.markedRange, selection = editor.selectedRange;
    NSString *text = [editor.string copy];
    CHECK(editor.hasMarkedText && mark.length == 2);
    NSResponder *inactiveFocus = two->_window.firstResponder;
    NSPoint origin = one->_table.visibleRect.origin;
    PageRequestsChanged();
    CHECK(one->_table.selectedRow == 0 && two->_table.selectedRow == 0);
    CHECK(two->_window.firstResponder == inactiveFocus && NSEqualPoints(origin,one->_table.visibleRect.origin));
    [one menuWillOpen:one->_profilePopup.menu];
    PageRequestsChanged();
    CHECK(one->_table.selectedRow == -1 && [one->_activeTab isEqual:@"one"]);
    [one menuDidClose:one->_profilePopup.menu];
    CHECK(one->_table.selectedRow == 0 && !gViews[@"one-other"]);
    TestWindowCheckpoints();
    CHECK(editor == one->_window.firstResponder && [editor.string isEqual:text]);
    CHECK(editor.hasMarkedText && NSEqualRanges(mark, editor.markedRange) && NSEqualRanges(selection, editor.selectedRange));

    // Real WebKit UI delegate; a background tab can only queue a request.
    __block int replies = 0;
    [web.UIDelegate webView:web runJavaScriptConfirmPanelWithMessage:@"Private site message"
        initiatedByFrame:(id)[TestFrame new] completionHandler:^(BOOL accepted) { CHECK(!accepted); replies++; }];
    CHECK(BNKWritePrivateData([gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"],
        Encoded(@{@"sessions":@[@{@"id":@"agent", @"pid":@(getpid())}]})));
    CHECK(BNKWritePrivateData(AgentApprovalPath(), Encoded(@{@"requests":@[@{@"sessionID":@"agent",
        @"request":@{@"id":@3, @"tool":@"fill_secret", @"tabId":@"two", @"expiresAt":expiry}}]})));
    CHECK(BNKWritePrivateData(PromptReplyPath(@"q_2"), NSData.data));
    CHECK(AppendPrivateLine(ChatLogPath(), @{@"role":@"question", @"id":@"q_2", @"text":@"Second?",
        @"page_session_id":@"ps_one", @"expiresAt":expiry}));
    for (CrabWindowController *ui in gWindows) {
        RefreshSiteRequests(ui);
        RefreshChatPane(ui);
        RefreshAgentMode(ui);
    }
    CHECK(two->_pageRequests.count == 1 && !two->_requestsButton.hidden && !one->_pageRequests.count);
    CHECK(![two->_pageRequests.description containsString:@"Private site message"]);
    CHECK(two->_approvalRows.count == 1 && !one->_approvalRows.count);
    CHECK([one->_chatText.string containsString:@"Second?"]);
    CHECK(NSEqualRanges(one->_chatText.selectedRange, reading));
    [two showPageRequests:nil];
    [two reviewAgent:nil];
    CHECK(![Shell(@"review_request", @"two")[@"ok"] boolValue]);
    CHECK(!replies && !two->_approvalSheet && !two->_window.attachedSheet && !one->_window.attachedSheet);
    RefuseEdits(@"two");
    CHECK(![Shell(@"quit", @"one")[@"ok"] boolValue] && !gClosed);
    NSDictionary *snapshot = Shell(@"state", @"one");
    CHECK([snapshot[@"ok"] boolValue] && [snapshot[@"address"] isEqual:@""]);
    CHECK([one->_chatInput.stringValue isEqual:@"Unsent reply"] && [gChatDrafts[@"one"] isEqual:@"Unsent reply"]);
    CHECK([one->_chatPendingPrompt isEqual:@"q_1"] && [gDraftQuestions[@"one"] isEqual:@"q_1"]);
    BindWindowCommands(two);
    CHECK(gQuestionMenu.target == two && !gQuestionMenu.enabled);
    Choose(two->_window, ^{ [one reviewQuestion:nil]; [two reviewQuestion:nil]; });
    BindWindowCommands(one);
    CHECK(gQuestionMenu.target == one && gQuestionMenu.enabled);
    Choose(one->_window, ^{ [one reviewQuestion:gQuestionMenu]; });
    CHECK(!confirmation && editor.hasMarkedText && NSEqualRanges(mark, editor.markedRange));
    // Error feedback belongs to the chosen window. Never interrupt a
    // composition, show an alert, or move focus back to the source field.
    NSString *before = one->_window.subtitle;
    Choose(two->_window, ^{ [one chatSend:nil]; [one toggleMute:nil]; [one showCommands:nil]; });
    CHECK([one->_window.subtitle isEqual:before] && !one->_chooser);
    Choose(one->_window, ^{ PanelNotice(one->_window, @"Draft retained"); });
    CHECK([one->_window.subtitle isEqual:@"Draft retained"] && !confirmation);
    CHECK(editor == one->_window.firstResponder && [editor.string isEqual:text]);
    CHECK(editor.hasMarkedText && NSEqualRanges(mark, editor.markedRange) && NSEqualRanges(selection, editor.selectedRange));
    BNKCancelPageRequests(@"two");
    RefreshSiteRequests(two);
    CHECK(replies == 1 && two->_requestsButton.hidden);

    // Losing key status hides suggestions. It must not behave like Escape.
    OpenChooser(one, ChoiceAddress);
    [one windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:one->_window]];
    CHECK(!one->_chooser && editor == one->_window.firstResponder && [editor.string isEqual:text]);
    CHECK(editor.hasMarkedText && NSEqualRanges(mark, editor.markedRange) && NSEqualRanges(selection, editor.selectedRange));
    [editor unmarkText];
    // History recovery can disable recording. An address edit must still
    // offer the other tab and a visible chooser must still block the shell.
    CHECK(!gHistory && ChoiceRows(one, ChoiceAddress).count == 1);
    OpenChooser(one, ChoiceAddress);
    CHECK(one->_chooser && !ShellMayEdit());
    DismissChooser(one, NO);
    CHECK([one->_window makeFirstResponder:nil]);
    CHECK(!ShellMayEdit() && !one->_resumeAddress.hidden);
    CHECK(![Shell(@"quit", @"one")[@"ok"] boolValue] && !gClosed);
    Choose(one->_window, ^{
        [one->_resumeAddress performClick:nil];
        CHECK([one->_address.currentEditor.string isEqual:text]);
        [one->_address.currentEditor doCommandBySelector:@selector(cancelOperation:)];
    });
    CHECK(ShellMayEdit());
    // A review completed in another window cannot send or dismiss a reply.
    Choose(one->_window, ^{ [one reviewQuestion:gQuestionMenu]; });
    CHECK(confirmation && answer);
    Choose(two->_window, ^{ answer(NSAlertSecondButtonReturn); });
    confirmation = nil;
    answer = nil;
    CHECK(WaitingForReply(@"q_1", NO) && [one->_chatInput.stringValue isEqual:@"Unsent reply"]);
    minimized = two->_window;
    RefuseEdits(@"two");
    CHECK(![Shell(@"move_tab_to_window", @"one")[@"ok"] boolValue]);
    CHECK(FrontWindow() == one && one->_tabs.count == 2 && two->_tabs.count == 2);
    CHECK([one->_activeTab isEqual:@"one"] && [two->_activeTab isEqual:@"two"]);
    minimized = nil;
    CHECK([Shell(@"move_tab_to_window", @"one")[@"ok"] boolValue]);
    CHECK(one->_tabs.count == 1 && two->_tabs.count == 3 && !NSApp.active);
    CHECK([two->_activeTab isEqual:@"one-other"]);
    AsFrontmost(^{
        CHECK(NSApp.active && !ShellMayEdit());
        RefuseEdits(@"one");
    });
}

#define Until(...) WaitFor(__LINE__, __VA_ARGS__)
static void WaitFor(int line, BOOL (^ready)(void)) {
    BOOL active = NSApp.active;
    // Removal and the following readback each have their own 15s deadline.
    // The fixture must let both finish, even on a busy offscreen runner.
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 35;
    while (!ready() && NSProcessInfo.processInfo.systemUptime < deadline) {
        @autoreleasepool {
            [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
    }
    if (!ready()) { fprintf(stderr, "%s:%d: timed out\n", __FILE__, line); exit(1); }
    CHECK(NSApp.active == active);
}

static NSDictionary *PendingCommand(NSString *kind);
static void CompleteCommand(NSDictionary *reply);
static void TestWindowCheckpoints(void) {
    CrabWindowController *one = WindowWithID(@"one"), *two = WindowWithID(@"two");
    NSString *originalPath = gPatchPath;
    NSMutableArray *originalOps = gOps;
    BOOL pending = gLibraryPending;
    gOps = [NSMutableArray array];
    gPatchPath = [gSupportPath stringByAppendingPathComponent:@"window-checkpoint.json"];
    NSString *callback = @"https://review.example.test/oauth?code=example";
    NSMutableDictionary *closed = BlankTab(callback);
    [two->_space[@"recentlyClosed"] addObject:closed];
    NSMutableDictionary *secret = [@{@"id":@"private-profile", @"isIncognito":@YES,
        @"spaces":@[Space(@"private-window")]} mutableCopy];
    [gProfiles addObject:secret];
    AppendOp(@{@"kind":@"tab_title", @"tab_id":@"private-window", @"title":@"private edit"});
    AppendOp(@{@"kind":@"history_add", @"profile_id":@"private-profile", @"url":@"https://private-visit.test/"});
    CHECK(!gCheckpointDue && !gOps.count);
    AppendOp(@{@"kind":@"history_add", @"profile_id":@"sample", @"url":@"https://visit.test/", @"at":@1});
    CHECK(gCheckpointDue && gOps.count == 1);
    NewBrowserTab(two,callback,YES);
    NSMutableDictionary *created = two->_tabs.lastObject;
    CHECK(gCheckpointDue && !gViews[created[@"id"]]);
    NSTimeInterval due = gCheckpointDue;
    AppendOp(@{@"kind":@"tab_pin", @"tab_id":created[@"id"], @"pinned":@YES});
    CHECK(gCheckpointDue == due);
    CheckpointWindows(due-0.05);
    CHECK(!gCheckpointWriting);
    gLocked = YES;
    CheckpointWindows(due);
    gLocked = NO;
    CHECK(gCheckpointDue == due && !gCheckpointWriting);
    CheckpointWindows(due);
    CHECK(gCheckpointWriting && !gCheckpointDue);
    // Mutate the next revision before the first write completes.
    created[@"url"] = @"https://later.test/";
    created[@"title"] = @"Résumé 🦀";
    created[@"renamed"] = @YES;
    WorkspaceChanged();
    Until(^BOOL{ return !gCheckpointWriting; });
    CHECK(gCheckpointDue && !gUiRequest && !confirmation && one == FrontWindow());
    NSDictionary *first = ReadJSONFile(gPatchPath);
    struct stat st;
    CHECK(!lstat(gPatchPath.fileSystemRepresentation,&st) && (st.st_mode & 0777) == 0600);
    CHECK([first[@"windows"] count] == 2 && [first[@"windowPlacements"] count] == 2 && [first[@"profiles"] count] == 1);
    CHECK([first[@"ops"] count] == 1 && [first[@"ops"][0][@"kind"] isEqual:@"tab_pin"]);
    CHECK([first[@"libraryLaunch"] isEqual:gLibraryLaunch] && [first[@"pendingLibrary"] isEqual:@[gOps.firstObject]]);
    CHECK([first[@"pendingLibrary"][0][@"sequence"] unsignedLongLongValue] && [first[@"pendingLibrary"][0][@"url"] isEqual:@"https://visit.test/"]);
    CHECK([first[@"batchID"] length] && [first[@"baseBatchID"] isEqual:@"previous"] && [first[@"focusedWindow"] isEqual:@"one"]);
    NSString *wire = [[NSString alloc] initWithData:Encoded(first) encoding:NSUTF8StringEncoding];
    for (NSString *excluded in @[@"private-", @"private edit", @"code=example", @"address being", @"Unsent reply", @"later.test"])
        CHECK(![wire containsString:excluded]);
    NSDictionary *space = first[@"profiles"][0][@"spaces"][1];
    CHECK([space[@"tabs"][2][@"url"] isEqual:@"about:blank"] && [space[@"recentlyClosed"][0][@"url"] isEqual:@"about:blank"]);
    CHECK([closed[@"url"] isEqual:callback] && !gViews[created[@"id"]]);
    // A failure keeps the previous revision and schedules a quiet retry.
    NSString *path = gPatchPath;
    gPatchPath = [path stringByAppendingPathComponent:@"blocked"];
    CheckpointWindows(gCheckpointDue);
    Until(^BOOL{ return !gCheckpointWriting; });
    CHECK(gCheckpointDue && [ReadJSONFile(path) isEqual:first] && [two->_window.subtitle containsString:@"retry"]);
    gPatchPath = path;
    CheckpointWindows(gCheckpointDue);
    Until(^BOOL{ return !gCheckpointWriting; });
    NSDictionary *second = ReadJSONFile(path);
    NSDictionary *tab = second[@"profiles"][0][@"spaces"][1][@"tabs"][2];
    CHECK([tab[@"title"] isEqual:created[@"title"]] && [tab[@"url"] isEqual:created[@"url"]]);
    CHECK(![second[@"batchID"] isEqual:first[@"batchID"]] && !two->_window.subtitle.length);
    SyncLibrary(1);
    NSDictionary *request = PendingCommand(@"library_sync");
    CHECK([request[@"launch"] isEqual:first[@"libraryLaunch"]] && [request[@"ops"] isEqual:first[@"pendingLibrary"]]);
    CompleteCommand(@{@"saved":@YES});
    CHECK(gCheckpointDue && gOps.count == 1);
    CheckpointWindows(gCheckpointDue);
    CHECK(gCheckpointWriting);
    [two->_tabs removeLastObject];
    [two->_space[@"recentlyClosed"] removeLastObject];
    CHECK(SavePatch());
    Until(^BOOL{ return !gCheckpointWriting; });
    NSDictionary *final = ReadJSONFile(path);
    CHECK(![final[@"pendingLibrary"] count] && ![final.description containsString:@"visit.test"]);
    CHECK([final[@"ops"] isEqual:gOps] && [final[@"profiles"][0][@"spaces"][1][@"tabs"] count] == 2);
    CHECK(![final.description containsString:@"later.test"] && ![final.description containsString:@"private-window"]);
    CHECK(!unlink(path.fileSystemRepresentation));
    [gProfiles removeObjectIdenticalTo:secret];
    [two->_table noteNumberOfRowsChanged];
    gPatchPath = originalPath;
    gOps = originalOps;
    gLibraryPending = pending;
    gCheckpointDue = 0;
    puts("Window recovery: private data, marked text, changed tabs, retry, atomic saves and final write ordering passed.");
}

static NSString *PageString(WKWebView *page, NSString *script) {
    __block NSString *value;
    [page evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        if (error) fprintf(stderr, "%s\n", error.description.UTF8String);
        CHECK(!error && [result isKindOfClass:NSString.class]);
        value = result;
    }];
    Until(^BOOL{ return value != nil; });
    return value;
}

// Let the real NSTableView, NSMenu and actions run. Supply only the row
// AppKit would identify during a secondary click, without opening a menu.
static void InspectTabMenu(CrabWindowController *ui, NSInteger row) {
    Method clicked = class_getInstanceMethod(NSTableView.class,@selector(clickedRow));
    IMP signal = imp_implementationWithBlock(^NSInteger(NSTableView *table) {
        return table == ui->_table ? row : -1;
    });
    IMP original = method_setImplementation(clicked,signal);
    [ui menuNeedsUpdate:ui->_tabMenu];
    method_setImplementation(clicked,original);
    imp_removeBlock(signal);
}

static NSMenuItem *TabMenuItem(CrabWindowController *ui, SEL action) {
    for (NSMenuItem *item in ui->_tabMenu.itemArray) if (item.action == action) return item;
    CHECK(!"missing tab action");
    return nil;
}

#import "commands.h"
#import "prompts.h"
#import "cooperation.h"
#import "capture.h"
#import "downloads.h"
#import "navigation.h"

static void PutCookie(WKWebsiteDataStore *store, NSString *domain) {
    NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:@{
        NSHTTPCookieName:@"session", NSHTTPCookieValue:@"fixture-only", NSHTTPCookieDomain:domain,
        NSHTTPCookiePath:@"/", NSHTTPCookieSecure:@"TRUE", @"HttpOnly":@"TRUE",
        NSHTTPCookieExpires:[NSDate dateWithTimeIntervalSinceNow:600]}];
    CHECK(cookie && cookie.HTTPOnly);
    __block BOOL saved = NO;
    [store.httpCookieStore setCookie:cookie completionHandler:^{ saved = YES; }];
    Until(^BOOL{ return saved; });
}

static NSArray<NSHTTPCookie *> *FixtureCookies(WKWebsiteDataStore *store, int line) {
    __block NSArray<NSHTTPCookie *> *items;
    [store.httpCookieStore getAllCookies:^(NSArray *cookies) { items = cookies; }];
    WaitFor(line, ^BOOL{ return items != nil; });
    return items;
}

#define CountCookies(store) FixtureCookies(store, __LINE__).count

// A live document in each store exercises the same WebKit network process
// lifetime as an open tab. The inline page loads no external resources.
static WKWebView *PreferencePage(WKWebsiteDataStore *store, BOOL seed) {
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    // This fixture is deliberately detached from every window. Keep the
    // document running while WebKit commits the initial site preferences.
    config.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicyNone;
    config.websiteDataStore = store;
    WKWebView *page = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:config];
    NSString *html = seed ? @"<script>localStorage.setItem('theme','blue');document.title='Ready'</script>" :
        @"<title>Ready</title>";
    [page loadHTMLString:html baseURL:[NSURL URLWithString:@"https://mail.example.org/"]];
    Until(^BOOL{ return [page.title isEqual:@"Ready"]; });
    return page;
}

static void CheckPreference(WKWebView *page, BOOL cleared) {
    __block BOOL checked = NO;
    [page evaluateJavaScript:@"localStorage.getItem('theme')" completionHandler:^(id result, NSError *error) {
        CHECK(!error && [result isEqual:(cleared ? (id)NSNull.null : @"blue")]);
        checked = YES;
    }];
    Until(^BOOL{ return checked; });
}

#define WaitForWebsiteData(panel) CheckWebsiteData(panel, __LINE__)
static void CheckWebsiteData(CrabSiteData *panel, int line) {
    NSString *operation = panel.status.stringValue;
    WaitFor(line, ^BOOL{ return !panel.busy; });
    if (!panel.rows || [panel.status.stringValue hasPrefix:@"Some data remains"]) {
        NSLog(@"Website Data at line %d (%@): %@ (%@)", line, operation, panel.status.stringValue, panel.records.allKeys);
        for (NSString *name in panel.records) NSLog(@"%@: %@", name, SiteDataKinds(panel.records[name]));
    }
    CHECK(panel.rows && (panel.showingCookies ? !panel.records : panel.records != nil));
}

static void ShowCookies(CrabSiteData *panel, BOOL cookies) {
    CHECK(panel.section.enabled);
    panel.section.selectedSegment = cookies ? 1 : 0;
    CHECK([panel.section sendAction:panel.section.action to:panel.section.target]);
    CHECK(panel.busy && !panel.section.enabled && !panel.removeAll.enabled && !panel.removeSite.enabled);
    WaitForWebsiteData(panel);
    [panel.contentView layoutSubtreeIfNeeded];
    CHECK(panel.showingCookies == cookies && panel.table.numberOfColumns == (cookies ? 4 : 2));
    CHECK(panel.removeSite.hidden == cookies && panel.removeAll.hidden == cookies);
    CHECK(panel.table.enclosingScrollView.frame.size.height > 100 && !panel.table.enclosingScrollView.hasAmbiguousLayout);
    CHECK(NSMaxX([panel.table rectOfColumn:panel.table.numberOfColumns - 1]) <= NSMaxX(panel.table.visibleRect));
    if (cookies) {
        CHECK([panel.table tableColumnWithIdentifier:@"Protection"].width >= 110);
        CHECK([panel.table tableColumnWithIdentifier:@"Expires"].width >= 150);
    }
    CHECK(panel.initialFirstResponder == panel.search && panel.section.enabled);
}

static void TestChatTranscript(CrabWindowController *ui) {
    NSTextView *view = ui->_chatText;
    NSScrollView *scroll = ui->_chatScroll;
    NSAttributedString *saved = view.attributedString.copy;
    NSMutableAttributedString *body = [NSMutableAttributedString new];
    AppendChatBlock(body,@"You",@"Snip\nWhich ferry has room for two bikes?",NSColor.systemBlueColor);
    AppendChatBlock(body,@"Answer · Atlas",@"Take the 2:15 pm ferry. It has four bicycle spaces left and arrives at 2:50 pm.",NSColor.labelColor);
    RefreshReadingText(view,body,NO,YES);
    [ui->_window.contentView layoutSubtreeIfNeeded];
    NSTextLayoutManager *layout = view.textLayoutManager;
    [layout ensureLayoutForRange:layout.textContentManager.documentRange];
    NSRect clip = scroll.documentVisibleRect;
    NSLog(@"Transcript: clip %@ document %@ container %@",NSStringFromRect(clip),NSStringFromRect(view.frame),
          NSStringFromSize(view.textContainer.size));
    CHECK(!scroll.hasHorizontalScroller && NSMinX(clip) == 0 && NSWidth(view.frame) == NSWidth(clip));
    CHECK(view.textContainer.size.width == NSWidth(clip) - 2 * view.textContainerInset.width);
    __block NSUInteger lines = 0;
    [layout enumerateTextLayoutFragmentsFromLocation:nil options:0 usingBlock:^BOOL(NSTextLayoutFragment *fragment) {
        for (NSTextLineFragment *line in fragment.textLineFragments) {
            if (!NSWidth(line.typographicBounds)) continue;
            CGFloat x = view.textContainerOrigin.x + NSMinX(fragment.layoutFragmentFrame) + NSMinX(line.typographicBounds);
            CHECK(x >= view.textContainerInset.width && x + NSWidth(line.typographicBounds) <= NSWidth(clip));
            lines++;
        }
        return YES;
    }];
    CHECK(lines >= 6 && [view.string containsString:@"2:50 pm."]);

    for (int i = 0; i < 50; i++) AppendChatBlock(body,@"Atlas",@"Later departure",NSColor.labelColor);
    RefreshReadingText(view,body,YES,YES);
    [layout ensureLayoutForRange:layout.textContentManager.documentRange];
    [ui->_window.contentView layoutSubtreeIfNeeded];
    NSRange selected = [view.string rangeOfString:@"Later departure"];
    view.selectedRange = selected;
    [view scrollPoint:NSMakePoint(0,60)];
    NSPoint reading = scroll.documentVisibleRect.origin;
    CHECK(reading.y > 0 && NSWidth(view.frame) == NSWidth(scroll.documentVisibleRect));
    ui->_workSwitcher.selectedSegment = 1;
    [ui switchAgentView:nil];
    PendingCommand(@"work_sync");
    CompleteCommand(@{@"items":@[], @"attention":@0});
    AppendChatBlock(body,@"Atlas",@"New arrival",NSColor.labelColor);
    RefreshReadingText(view,body,YES,YES);
    CHECK(scroll.hidden && !ui->_sideWork.hidden);
    ui->_workSwitcher.selectedSegment = 0;
    [ui switchAgentView:nil];
    [ui->_window.contentView layoutSubtreeIfNeeded];
    ui->_chatInput.stringValue = [@"" stringByPaddingToLength:600 withString:@"more text " startingAtIndex:0];
    FitChatDraft(ui);
    [ui->_window.contentView layoutSubtreeIfNeeded];
    CHECK(!scroll.hidden && NSEqualPoints(scroll.documentVisibleRect.origin,reading) && NSEqualRanges(view.selectedRange,selected));
    ui->_chatInput.stringValue = @"";
    FitChatDraft(ui);
    [ui->_window.contentView layoutSubtreeIfNeeded];
    CHECK(NSEqualPoints(scroll.documentVisibleRect.origin,reading) && NSEqualRanges(view.selectedRange,selected));
    RefreshReadingText(view,saved,NO,YES);
}

static void TestCookieList(CrabSiteData *panel) {
    CHECK(!AgentProxyAllowedCall(@"preview_cookies") && !AgentProxyAllowedCall(@"preview_set_cookies"));
    NSHTTPCookie *session = [NSHTTPCookie cookieWithProperties:@{
        NSHTTPCookieName:@"preference", NSHTTPCookieValue:@"value-not-for-display", NSHTTPCookieDomain:@"example.org",
        NSHTTPCookiePath:@"/callback/path-not-for-display"}];
    NSDictionary *summary = CookieSummary(session);
    CHECK(([summary isEqual:@{@"Website":@"example.org", @"Name":@"preference", @"Protection":@"—", @"Expires":@"Session"}]));
    ShowCookies(panel, YES);
    CHECK(panel.matches.count == 2 && !panel.removeAll.enabled);
    NSDictionary *row = panel.matches.firstObject;
    CHECK(row.count == 4 && [row[@"Website"] isEqual:@"mail.example.org"] && [row[@"Name"] isEqual:@"session"]);
    CHECK([row[@"Protection"] isEqual:@"Secure, HttpOnly"] && [row[@"Expires"] length] && ![row[@"Expires"] isEqual:@"Session"]);
    CHECK(![panel.rows.description containsString:@"fixture-only"]);
    for (NSTableColumn *column in panel.table.tableColumns) {
        NSTextField *cell = (id)[panel tableView:panel.table viewForTableColumn:column row:0];
        CHECK([cell.stringValue isEqual:row[column.identifier]] && [cell.toolTip isEqual:cell.stringValue]);
    }
    [panel.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    CHECK(!panel.selectedSite && !panel.removeSite.enabled);
    Choose(panel, ^{ [panel confirmRemoval:panel.removeSite]; [panel confirmRemoval:panel.removeAll]; });
    CHECK(!confirmation && !panel.busy);
    panel.search.stringValue = @"fixture-only";
    [panel filter];
    CHECK(!panel.matches.count && [panel.status.stringValue hasPrefix:@"No cookies match"]);
    panel.search.stringValue = @"SESSION";
    [panel filter];
    CHECK(panel.matches.count == 2);
    panel.search.stringValue = @"ORG";
    [panel filter];
    CHECK(panel.matches.count == 1 && [panel.status.stringValue isEqual:@"1 cookie"]);
    ShowCookies(panel, NO);
    CHECK([panel.search.stringValue isEqual:@"ORG"] && panel.matches.count == 1 && !panel.removeAll.enabled);
}

// Consume the sheet calls without ordering a window on the real desktop.
// The pane, script world, form edit, page requests and profile store are real.
static void TestHandoff(CrabWindowController *ui, NSUUID *uuid) {
    __block void (^done)(NSModalResponse);
    OverrideWindow(@selector(beginSheet:completionHandler:), ^(NSWindow *window, NSWindow *sheet, void (^finish)(NSModalResponse)) {
        CHECK([sheet isKindOfClass:CrabHandoff.class] && !done && !finishingParent && ChosenWindow(window));
        finishingParent = window;
        finishingSheet = sheet;
        done = [finish copy];
    });
    OverrideWindow(@selector(endSheet:returnCode:), ^(NSWindow *window, NSWindow *sheet, NSModalResponse code) {
        CHECK(window == finishingParent && sheet == finishingSheet && done);
        finishingParent = finishingSheet = nil;
        void (^finish)(NSModalResponse) = done;
        done = nil;
        finish(code);
    });
    Method visible = class_getInstanceMethod(NSWindow.class, @selector(isVisible));
    CHECK(class_addMethod(CrabHandoff.class, @selector(isVisible), imp_implementationWithBlock(^BOOL(id sheet) {
        return sheet == finishingSheet;
    }), method_getTypeEncoding(visible)));
    Method parent = class_getInstanceMethod(NSWindow.class, @selector(sheetParent));
    CHECK(class_addMethod(CrabHandoff.class, @selector(sheetParent), imp_implementationWithBlock(^NSWindow *(id sheet) {
        return sheet == finishingSheet ? finishingParent : nil;
    }), method_getTypeEncoding(parent)));
    NSWindow *window = ui->_window, *other = WindowWithID(@"two")->_window;
    NSString *original = ui->_activeTab, *savedUUID = ui->_profileUUID;
    ui->_profileUUID = uuid.UUIDString;
    NewBrowserTab(ui, nil, NO);
    NSString *tab = ui->_activeTab;
    CrabWebView *page = (id)gViews[tab];
    CHECK(page && page == BNKView(tab) && [page.configuration.websiteDataStore.identifier isEqual:uuid]);
    CHECK([window makeFirstResponder:page]);
    NSURL *url = [NSURL URLWithString:@"https://handoff.example.test:8443/edit?draft=local"];
    [page loadHTMLString:@"<title>Editor</title><label for='draft'>Message</label><input id='draft'>" baseURL:url];
    Until(^BOOL{ return !page.loading && [page.title isEqual:@"Editor"] && [page.URL isEqual:url]; });
    CHECK([PageString(page,@"document.getElementById('draft').value='Unsent'") isEqual:@"Unsent"]);
    NSView *pane = page.superview;
    NSNumber *version = gTabDocumentVersions[tab];
    void (^open)(void) = ^{ [ui handoff:nil]; };
    Choose(other, open);
    minimized = window;
    Choose(window, open);
    minimized = nil;
    NSMutableDictionary *profile = ProfileForId(ui->_space[@"profileId"]);
    profile[@"isIncognito"] = @YES;
    Choose(window, open);
    profile[@"isIncognito"] = @NO;
    profile[@"isAgent"] = @YES;
    Choose(window, open);
    profile[@"isAgent"] = @NO;
    NSString *ownerUUID = profile[@"uuid"];
    profile[@"uuid"] = NSUUID.UUID.UUIDString;
    Choose(window, open);
    profile[@"uuid"] = ownerUUID;
    NSDictionary *root = LoadCooperationRoot();
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *state, NSMutableArray *shares) {
        (void)state;
        [shares addObject:@{@"tabID":tab, @"sessionID":@"writer", @"takenOver":@NO}];
        return YES;
    }));
    Choose(window, open);
    CHECK([window.subtitle containsString:@"Take over"] && WritePrivateJSON(CooperationFilePath(),root));
    RefreshCooperation();
    CHECK(!done && page.superview == pane && !ui->_handoff);
    Choose(window, open);
    CrabHandoff *sheet = ui->_handoff;
    CHECK(done && sheet && sheet == window.attachedSheet && page.window == sheet && sheet.page == page);
    CHECK([sheet.origin.stringValue isEqual:@"https://handoff.example.test:8443"] && !ShellMayEdit());
    CHECK(!CanMoveBrowserTab(ui, tab, nil) && !confirmation);
    [sheet.contentView layoutSubtreeIfNeeded];
    CHECK(NSWidth(page.frame) > 300 && NSHeight(page.frame) > 210);
    CHECK([PageString(page,@"document.getElementById('draft').value += ' edit'") isEqual:@"Unsent edit"]);
    Choose(other, ^{ [sheet finish:nil]; });
    AttachPaneItems(ui);
    CHECK(done && page.window == sheet);
    __block BOOL cancelled = NO;
    [page.UIDelegate webView:page runJavaScriptConfirmPanelWithMessage:@"Local test" initiatedByFrame:(id)[TestFrame new]
        completionHandler:^(BOOL accept) { CHECK(!accept); cancelled = YES; }];
    RefreshSiteRequests(ui);
    CHECK([sheet.back.title containsString:@"Review"] && !cancelled && !confirmation);
    Choose(sheet, ^{ CHECK([sheet.back sendAction:sheet.back.action to:sheet.back.target]); });
    CHECK(!done && !ui->_handoff && page.window == window && page.superview == pane && !cancelled);
    BNKCancelPageRequests(tab);
    CHECK(cancelled && [version isEqual:gTabDocumentVersions[tab]]);
    CHECK([PageString(page,@"document.getElementById('draft').value") isEqual:@"Unsent edit"]);
    Choose(window, open);
    CHECK(done && ui->_handoff != sheet);
    Choose(ui->_handoff, ^{ [sheet performClose:nil]; });
    CHECK(done && page.window == ui->_handoff);
    Choose(ui->_handoff, ^{ [ui->_handoff performClose:nil]; });
    CHECK(!done && page.superview == pane);
    Choose(window, open);
    CHECK(done);
    NSMutableDictionary *initial = ui->_space;
    NSMutableDictionary *temporary = [ui makeEmptySpaceForProfile:profile title:@"Temporary"];
    RefreshProfileMenus();
    SwitchToSpace(ui, temporary);
    CHECK(!done && !ui->_handoff && !page.window);
    SwitchToSpace(ui, initial);
    [profile[@"spaces"] removeObjectIdenticalTo:temporary];
    RefreshProfileMenus();
    CHECK(page.window == window && [version isEqual:gTabDocumentVersions[tab]]);
    Choose(window, open);
    CHECK(done);
    SelectTab(ui, original);
    CHECK(!done && !ui->_handoff && [ui->_activeTab isEqual:original] && [version isEqual:gTabDocumentVersions[tab]]);
    ui->_profileUUID = savedUUID;
    ReleaseBrowserTab(ui, tab);
    RemoveTabRow(ui, tab);
    CHECK(!gViews[tab] && !BNKView(tab));
    puts("Handoff: same persistent document, unsent edit, origin, queued request, exclusive control, close, space and tab changes passed.");
}

static void TestWebsiteData(void) {
    CrabWindowController *ui = WindowWithID(@"one");
    NSMutableDictionary *profile = ProfileForId(@"sample");
    NSString *otherStorage = UniqueUIId(@"web");
    NSUUID *otherID = [[NSUUID alloc] initWithUUIDString:NativeProfileUUID(otherStorage)];
    NSString *storage = UniqueUIId(@"web");
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:NativeProfileUUID(storage)];
    @autoreleasepool {
        // No valid ID: never read or clear the default store as a fallback.
        CHECK(!SiteStores(profile));
        profile[@"storageID"] = storage;
        profile[@"uuid"] = uuid.UUIDString.lowercaseString;
        WKWebsiteDataStore *regular = SiteStores(profile).firstObject;
        WKWebsiteDataStore *other = [WKWebsiteDataStore dataStoreForIdentifier:otherID];
        CHECK(regular.persistent && [regular.identifier isEqual:uuid]);
        TestHandoff(ui, uuid);
        [ui showSiteData:nil];
        [ui showCookies:nil];
        CHECK(!ui->_siteData);
        CrabSiteData *panel = [[TestSitePanel alloc] initForWindow:ui];
        ui->_siteData = panel;
        [panel.contentView layoutSubtreeIfNeeded];
        [panel reload:nil];
        CHECK(panel.canBecomeKeyWindow && panel.busy && !panel.removeAll.enabled);
        WaitForWebsiteData(panel);
        CHECK(!panel.matches.count && !panel.removeSite.enabled);
        CHECK([panel.status.stringValue hasPrefix:@"No website data"]);
        WKWebView *page = PreferencePage(regular, YES);
        WKWebView *peer = PreferencePage(other, YES);
        PutCookie(regular, @"mail.example.org");
        PutCookie(regular, @"shop.example.com");
        PutCookie(other, @"mail.example.org");
        [panel reload:nil];
        WaitForWebsiteData(panel);
        // The network process batches writes after setCookie completes.
        // Ensure both cookies have reached disk before testing deletion
        // across relaunch. Inspect only file names in the isolated home.
        Until(^BOOL{
            BOOL a = NO, b = NO;
            for (NSString *path in [NSFileManager.defaultManager enumeratorAtPath:NSHomeDirectory()]) {
                if (![path.pathExtension isEqual:@"binarycookies"]) continue;
                if ([path localizedCaseInsensitiveContainsString:uuid.UUIDString]) a = YES;
                if ([path localizedCaseInsensitiveContainsString:otherID.UUIDString]) b = YES;
            }
            return a && b;
        });
        CHECK(panel.matches.count == 2 && panel.removeAll.enabled && !panel.removeSite.enabled);
        CHECK([SiteDataKinds(panel.records[@"example.org"]) containsString:@"Cookies"]);
        CHECK([SiteDataKinds(panel.records[@"example.org"]) containsString:@"Storage"]);
        TestCookieList(panel);
        [panel.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        CHECK([panel.selectedSite isEqual:@"example.org"] && panel.removeSite.enabled);
        // Real inactive actions and stale confirmations cannot start deletion.
        [panel confirmRemoval:panel.removeSite];
        CHECK(!confirmation && !panel.busy);
        Choose(panel, ^{ [panel confirmRemoval:panel.removeSite]; });
        CHECK([confirmation.messageText containsString:@"example.org"] && [confirmation.messageText containsString:@"Sample"]);
        AnswerPicker(panel, NSAlertFirstButtonReturn);
        CHECK(!panel.busy && CountCookies(regular) == 2);
        Choose(panel, ^{ [panel confirmRemoval:panel.removeSite]; });
        AnswerPicker(WindowWithID(@"two")->_window, NSAlertSecondButtonReturn);
        CHECK(!panel.busy && CountCookies(regular) == 2 && CountCookies(other) == 1);
        for (NSString *key in @[@"storageID", @"uuid", @"isIncognito"]) {
            id original = profile[key];
            Choose(panel, ^{ [panel confirmRemoval:panel.removeSite]; });
            profile[key] = [key isEqual:@"isIncognito"] ? (id)@YES : otherID.UUIDString;
            AnswerPicker(panel, NSAlertSecondButtonReturn);
            CHECK(!panel.busy && CountCookies(regular) == 2 && CountCookies(other) == 1);
            profile[key] = original;
        }
        Choose(panel, ^{ [panel confirmRemoval:panel.removeSite]; });
        gLocked = YES;
        AnswerPicker(panel, NSAlertSecondButtonReturn);
        gLocked = NO;
        CHECK(!panel.busy && CountCookies(regular) == 2);
        Choose(panel, ^{ [panel confirmRemoval:panel.removeSite]; });
        AnswerPicker(panel, NSAlertSecondButtonReturn);
        CHECK(panel.busy);
        WaitForWebsiteData(panel);
        CHECK(panel.records.count == 1 && panel.records[@"example.com"] && !panel.matches.count);
        CHECK(CountCookies(regular) == 1 && CountCookies(other) == 1);
        CheckPreference(page, YES);
        CheckPreference(peer, NO);
        panel.search.stringValue = @"";
        [panel filter];
        CHECK(panel.removeAll.enabled);
        Choose(panel, ^{ [panel confirmRemoval:panel.removeAll]; });
        CHECK([confirmation.messageText containsString:@"all website data"]);
        AnswerPicker(panel, NSAlertSecondButtonReturn);
        WaitForWebsiteData(panel);
        CHECK(!panel.records.count && [panel.status.stringValue hasPrefix:@"All website data removed"]);
        CHECK(!CountCookies(regular) && CountCookies(other) == 1);
        ShowCookies(panel, YES);
        CHECK(!panel.matches.count && [panel.status.stringValue hasPrefix:@"No cookies in"]);
        [panel done:nil];

        // Multiple private tabs have separate memory stores for the same site.
        profile[@"isIncognito"] = @YES;
        profile[@"uuid"] = @"";
        NSArray *temporary = SiteStores(profile);
        CHECK(temporary.count >= 2);
        for (WKWebsiteDataStore *store in temporary) {
            CHECK(!store.persistent);
            PutCookie(store, @"shop.example.org");
        }
        CrabSiteData *session = [[TestSitePanel alloc] initForWindow:ui];
        ui->_siteData = session;
        ShowCookies(session, YES);
        CHECK(session.matches.count == temporary.count);
        ForgetPrivateStore(gViews[@"two"]);
        CHECK(!session.matches.count && !session.rows && !session.stores);
        ShowCookies(session, NO);
        CHECK([session.records[@"example.org"] count] == temporary.count);
        session.search.stringValue = @"example";
        [session filter];
        [session.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        Choose(session, ^{ [session confirmRemoval:session.removeSite]; });
        ForgetPrivateStore(gViews[@"two"]);
        AnswerPicker(session, NSAlertSecondButtonReturn);
        CHECK(!session.busy && !session.records && !session.stores && session.current);
        CHECK([session.search.stringValue isEqual:@"example"] && !session.removeSite.enabled);
        for (WKWebsiteDataStore *store in temporary) CHECK(CountCookies(store) == 1);
        [session reload:nil];
        WaitForWebsiteData(session);
        [session.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        Choose(session, ^{ [session confirmRemoval:session.removeSite]; });
        AnswerPicker(session, NSAlertSecondButtonReturn);
        WaitForWebsiteData(session);
        for (WKWebsiteDataStore *store in temporary) CHECK(!CountCookies(store));
        CHECK(CountCookies(other) == 1);
        session.section.selectedSegment = 1;
        [session reload:session.section];
        CloseSiteDataFor(ui);
        CHECK(!ui->_siteData && !session.current && !session.rows && !session.matches);
        profile[@"isIncognito"] = @NO;
        profile[@"storageID"] = @"sample";
    }
    CHECK(BNKWritePrivateData([gSupportPath stringByAppendingPathComponent:@"stores.json"],
        Encoded(@{@"storageID":storage, @"uuid":uuid.UUIDString, @"other":otherStorage})));
    puts("Website data: cookie metadata, hidden values, local storage, site removal, whole profile, private tabs and isolation passed.");
}

// The runner removes this entire temporary home after both processes exit.
// WebKit can keep the first store open in the network process until then.
static void TestRelaunch(NSString *support) {
    StartQuietApplication();
    NSDictionary *profile = ReadJSONFile([support stringByAppendingPathComponent:@"stores.json"]);
    WKWebsiteDataStore *regular = SiteStores(profile).firstObject;
    NSMutableDictionary *retained = [@{@"id":@"retained", @"name":@"Retained", @"storageID":profile[@"other"],
        @"uuid":NativeProfileUUID(profile[@"other"])} mutableCopy];
    WKWebsiteDataStore *other = SiteStores(retained).firstObject;
    CHECK(regular && other && ![regular.identifier isEqual:other.identifier]);
    // Opening Cookies before any page has loaded must work on macOS 15.
    gProfiles = [NSMutableArray arrayWithObject:retained];
    CrabWindowController *ui = [CrabWindowController new];
    ui->_space = [@{@"profileId":retained[@"id"]} mutableCopy];
    ui->_siteData = [[TestSitePanel alloc] initForWindow:ui];
    ShowCookies(ui->_siteData, YES);
    CHECK(ui->_siteData.rows.count == 1 && [ui->_siteData.rows.firstObject[@"Name"] isEqual:@"session"]);
    CloseSiteDataFor(ui);
    for (WKWebsiteDataStore *store in @[regular, other]) {
        // On macOS 15, getAllCookies can return an empty array if WebKit
        // hasn't started this store's network process. Open a read-only
        // page first, just as a restored browser tab does.
        WKWebView *page = PreferencePage(store, NO);
        NSArray<NSHTTPCookie *> *cookies = FixtureCookies(store, __LINE__);
        NSUInteger expected = store == regular ? 0 : 1;
        if (cookies.count != expected)
            fprintf(stderr, "Relaunch: expected %lu cookies, found %lu\n", (unsigned long)expected, (unsigned long)cookies.count);
        CHECK(cookies.count == expected);
        if (expected) {
            NSHTTPCookie *cookie = cookies.firstObject;
            CHECK(cookie.HTTPOnly && cookie.secure && [cookie.domain isEqual:@"mail.example.org"]);
            CHECK([cookie.name isEqual:@"session"] && [cookie.value isEqual:@"fixture-only"]);
        }
        __block NSArray *stored;
        [store fetchDataRecordsOfTypes:[NSSet setWithObject:WKWebsiteDataTypeLocalStorage]
            completionHandler:^(NSArray *records) { stored = records; }];
        Until(^BOOL{ return stored != nil; });
        CHECK(stored.count == expected);
        CheckPreference(page, store == regular);
    }
    puts("Relaunch: cleared profile stayed empty and the other profile kept its cookie and preference.");
}

#import "authentication.h"

static void TestSeparation(void) {
    CrabWindowController *ui = WindowWithID(@"one");
    CHECK(ClosingWork(nil,nil)[@"edits"][@"unsent messages"][@"one"]);
    CrabLockPanel *lock = [CrabLockPanel new];
    [lock quit:nil];
    CHECK(!lock.finished && [lock.note.stringValue containsString:@"Unlock"] && !gClosed && !confirmation);
    NSMutableDictionary *profile = ProfileForId(@"sample");
    NSString *legacy = UniqueUIId(@"legacy");
    profile[@"storageID"] = legacy;
    profile[@"uuid"] = NativeProfileUUID(legacy);
    gLegacyProfiles = @[@{@"id":@{@"rawValue":@"sample"}, @"name":@"Sample", @"storageID":legacy, @"isAgentProfile":@NO},
        @{@"id":@{@"rawValue":@"pf_agent"}, @"name":@"Agent", @"storageID":@"agent", @"isAgentProfile":@YES}];
    expectedAccount = AccountScope(ui);
    CHECK(expectedAccount.length);
    CrabSiteData *panel = [[TestSitePanel alloc] initForWindow:ui];
    ui->_siteData = panel;
    [panel.contentView layoutSubtreeIfNeeded];
    CHECK(panel.separate && !panel.checked && !linkLookups);
    CHECK(panel.table.enclosingScrollView.frame.size.height > 100 && !panel.table.enclosingScrollView.hasAmbiguousLayout);
    CHECK(BNKWritePrivateData([gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"],
        Encoded(@{@"sessions":@[@{@"id":@"agent", @"pid":@(getpid()), @"epoch":gCooperation[@"agentEpoch"] ?: @0}]})));
    [panel checkLinks];
    CHECK(!panel.checking && !linkLookups && [panel.legacyNote.stringValue containsString:@"Disconnect"]);
    CHECK(BNKWritePrivateData([gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"], Encoded(@{@"sessions":@[]})));
    Choose(panel, ^{ [panel separate:nil]; });
    CHECK([panel.legacyNote.stringValue containsString:@"unfinished work"] && !panel.checking && !linkLookups);
    ClearSentDraft(ui, @"one");
    CHECK(!ClosingWork(nil,nil));
    CHECK(BNKWritePrivateData(gAccessPath, [NSData data]));
    Choose(panel, ^{ [panel separate:nil]; });
    CHECK(!panel.checking && !linkLookups && [panel.legacyNote.stringValue containsString:@"protection changed"]);
    CHECK(!unlink(gAccessPath.fileSystemRepresentation));
    CrabWindowController *second = WindowWithID(@"two");
    second->_siteData = [[TestSitePanel alloc] initForWindow:second];
    Choose(panel, ^{ [panel separate:nil]; });
    CHECK(second->_siteData.current && !panel.checking && !linkLookups);
    CloseSiteDataFor(second);
    CHECK(panel.current && !second->_siteData);
    for (NSDictionary *reply in @[@{@"error":@"locked"}, @{@"accounts":@[expectedAccount]}, @{@"accounts":@[]}]) {
        linkReply = reply;
        Choose(panel, ^{ [panel separate:nil]; });
        CHECK(panel.checking);
        Until(^BOOL{ return !panel.checking; });
        CHECK(!gClosed && !crab_ui_separate_storage() && !confirmation);
        CHECK(panel.checked == (!reply[@"error"] && ![reply[@"accounts"] count]));
    }
    CHECK(linkLookups == 3 && panel.checked);
    Choose(panel, ^{ [panel separate:nil]; });
    CHECK([confirmation.informativeText containsString:@"Sample, Agent"]);
    AnswerPicker(panel, NSAlertFirstButtonReturn);
    CHECK(!crab_ui_separate_storage() && !gClosed);
    Choose(panel, ^{ [panel separate:nil]; });
    AnswerPicker(second->_window, NSAlertSecondButtonReturn);
    CHECK(!crab_ui_separate_storage() && !gClosed && panel.checked);
    Choose(panel, ^{ [panel separate:nil]; });
    gLinkRevision++;
    AnswerPicker(panel, NSAlertSecondButtonReturn);
    CHECK(!panel.checked && !crab_ui_separate_storage() && !gClosed);
    Choose(panel, ^{ [panel separate:nil]; });
    Until(^BOOL{ return panel.checked; });
    Choose(panel, ^{ [panel separate:nil]; });
    AnswerPicker(panel, NSAlertSecondButtonReturn);
    CHECK(gClosed && crab_ui_separate_storage() == 1);
    // Crash recovery must only be able to replay normal workspace edits.
    NSDictionary *patch = ReadJSONFile(gPatchPath);
    CHECK([patch[@"batchID"] length] && !patch[@"legacyProfiles"] && !patch[@"separateStorage"]);
    [panel done:nil];
    puts("Legacy storage: connected agent, unavailable Keychain, linked account, cancellation, stale check and explicit quit passed.");
}

// An older CLI could save arbitrary text as a tab URL. Selecting the row
// must still give the person a working address field and Close command.
static void TestUnsupportedTab(CrabWindowController *ui) {
    NSString *initial = ui->_activeTab;
    NSMutableDictionary *legacy = BlankTab(@"file:///document/test");
    legacy[@"title"] = @"Reference";
    legacy[@"renamed"] = @YES;
    [ui->_tabs addObject:legacy];
    [ui->_table noteNumberOfRowsChanged];
    SelectTab(ui,legacy[@"id"]);
    CrabWebView *page = (id)gViews[legacy[@"id"]];
    CHECK(page && page.window == ui->_window && ui->_closeButton.enabled);
    CHECK(!page.loading && !page.URL && !gUiRequest && !confirmation);
    CHECK([legacy[@"url"] isEqual:@"about:blank"] && [legacy[@"title"] isEqual:@"Reference"]);
    CHECK(!ui->_address.stringValue.length && !ui->_statusBanner.hidden && !ui->_dismissNotice.hidden);
    CHECK(![ui->_statusLabel.stringValue containsString:@"document/test"]);
    Choose(ui->_window, ^{ [ui openAddress:[NSURL URLWithString:@"about:blank"]]; });
    Until(^BOOL{ return !page.loading && [page.URL.absoluteString isEqual:@"about:blank"] && !page.pageError; });
    [ui closeTab:nil];
    CHECK(!BNKView(legacy[@"id"]) && !NSApp.active);
    SelectTab(ui,initial);
}

// Exercise the real WebKit registry without launching dozens of network
// loads. An agent at its limit must not strand the person's next tab.
static void TestBrowserTabCapacity(CrabWindowController *ui) {
    NSString *initial = ui->_activeTab;
    WKWebView *original = gViews[initial];
    CHECK(original && gViews.count < 32);
    while (gViews.count < 32) {
        NewBrowserTab(ui,nil,YES);
        NSDictionary *row = ui->_tabs.lastObject;
        CHECK(!gViews[row[@"id"]] && EmbeddedView(ui,row,nil));
    }
    SetSidebarCollapsedState(ui,NO);
    [ui->_window.contentView layoutSubtreeIfNeeded];
    NSClipView *clip = ui->_table.enclosingScrollView.contentView;
    [ui->_table scrollRowToVisible:ui->_table.numberOfRows-1];
    NSPoint scrolled = clip.bounds.origin;
    CHECK(scrolled.y > 0);
    RefreshWindowRequests(ui);
    CHECK(NSEqualPoints(scrolled,clip.bounds.origin));
    SetSidebarCollapsedState(ui,YES);
    CHECK(ui->_table.selectedRow == (NSInteger)TabIndex(ui,initial));
    __block NSDictionary *result;
    WebCall(@"preview_open", @{@"tabId":@"agent-overflow", @"url":@"about:blank"}, @"", ^(Object reply) { result = reply; });
    CHECK(result[@"error"] && !BNKView(@"agent-overflow") && gViews.count == 32);
    NewBrowserTab(ui,nil,NO);
    NSString *fresh = ui->_activeTab;
    CHECK(![initial isEqual:fresh] && ui->_tabs.lastObject == TabForId(ui,fresh));
    CHECK(gViews[fresh] && gViews[fresh].window == ui->_window && ui->_closeButton.enabled);
    CHECK(gViews[initial] == original && BNKView(initial) == original);
    CHECK(BNKOpenEmbeddedTab(@{@"url":@"about:blank", @"tabId":fresh},gPageHook,CrabWebView.class)[@"error"]);
    [ui closeTab:nil];
    CHECK(!BNKView(fresh) && !gViews[fresh] && !NSApp.active);
    SelectTab(ui, initial);
    CHECK(gViews[initial] == original && original.window == ui->_window);
    puts("Browser tabs: opened and closed a 33rd view, preserved the original page and kept the automation limit.");
}

// Each half runs in a separate process. The first exits without invoking
// the quit path. Blood consumes only its checkpoint before the second opens.
static void TestInterruptedLaunch(NSString *support, BOOL recovered) {
    NSMutableDictionary *state = [ReadJSONFile(recovered ? @"recovered.json" : @"scene.json") mutableCopy];
    NSArray *hooks = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@"hooks.json"] options:0 error:nil];
    state[@"support"] = support;
    state[@"patch"] = [support stringByAppendingPathComponent:@"ui-patch.json"];
    state[@"pageHook"] = hooks[0];
    state[@"frameHook"] = hooks[1];
    for (NSDictionary *profile in state[@"scene"][@"profiles"]) {
        CHECK(![profile[@"uuid"] length]);
        for (NSDictionary *space in profile[@"spaces"]) CHECK(![space[@"profileUUID"] length]);
    }
    NSData *data = Encoded(state);
    CHECK(crab_ui_open_workspace(data.bytes,data.length,Remember));
    CrabWindowController *first = WindowWithID(@"ws_1");
    CHECK(first && !NSApp.active && !gViews[@"si_personal"].configuration.websiteDataStore.persistent);
    if (!recovered) {
        CHECK(gWindows.count == 1 && gCheckpointDue);
        Choose(first->_window, ^{ [first renameTab:nil]; });
        CrabNameField *name = (id)confirmation.window.initialFirstResponder;
        name.stringValue = @"Reference 📚";
        AnswerPicker(first->_window,NSAlertFirstButtonReturn);
        [first togglePinTab:nil];
        [first splitRight:nil];
        CHECK(first->_paneItems.count == 2);
        SetSidebarCollapsedState(first,YES);
        Choose(first->_window, ^{ [first toggleAgent:nil]; });
        CHECK(first->_agentHidden && first->_chatPane.hidden);
        NewBrowserTab(first,@"https://read.example.test/later",YES);
        NewBrowserTab(first,@"https://review.example.test/oauth?code=example",YES);
        [first newTab:nil];
        [first closeTab:nil];
        CHECK([first->_space[@"recentlyClosed"] count] == 1);
        // This profile does not exist on disk. No WebKit view is created
        // for its background tab; only the checkpoint can carry its edits.
        NSMutableDictionary *original = first->_space;
        Choose(first->_window, ^{ [first handleProfileMenuTag:1002]; });
        CrabNameField *profileName = (id)confirmation.window.initialFirstResponder;
        profileName.stringValue = @"Reading";
        AnswerPicker(first->_window,NSAlertFirstButtonReturn);
        NSString *pid = first->_space[@"profileId"];
        CHECK(![pid isEqual:original[@"profileId"]] && !first->_tabs.count);
        NSString *read = @"https://reading.example.test/a";
        NewBrowserTab(first,read,YES);
        NSString *lazy = first->_tabs[0][@"id"];
        CHECK(!gViews[lazy]);
        RecordHistoryVisit(lazy,read,@"https://review.example.test/oauth?code=example");
        AppendOp(@{@"kind":@"bookmark_add", @"profile_id":pid, @"url":read, @"title":@"Book", @"at":@3});
        AppendOp(@{@"kind":@"download_record", @"profile_id":pid, @"id":@"report", @"file_name":@"report.txt",
            @"state":@"completed", @"started_at":@4});
        SyncLibrary(1);
        CHECK(!gUiRequest && !gLibraryPending);
        SwitchToSpace(first,original);
        CrabWindowController *second = NewBrowserWindow(first,nil,nil);
        CHECK(second && gWindows.count == 2 && FrontWindow() == second);
        Choose(second->_window, ^{
            [second focusLocation:nil];
            NSTextView *field = (id)second->_address.currentEditor;
            [field insertText:@"window draft" replacementRange:field.selectedRange];
        });
        DismissChooser(second,NO);
        Choose(second->_window, ^{ [second handleProfileMenuTag:1003]; });
        CHECK(ActiveProfileIncognito(second) && second->_resumeAddress.hidden && !second->_address.stringValue.length);
        Choose(second->_window, ^{
            [second newTab:nil];
            NSTextView *field = (id)second->_address.currentEditor;
            [field insertText:@"private draft" replacementRange:field.selectedRange];
            CHECK([second->_window makeFirstResponder:nil]);
            CHECK([ActiveBrowserPage(second).addressDraft isEqual:@"private draft"]);
        });
        NewBrowserTab(second,@"https://private.example.test/secret",YES);
        CrabWebView *privatePage = ActiveBrowserPage(second);
        [privatePage loadHTMLString:@"<title>Confidential notes</title>" baseURL:[NSURL URLWithString:@"https://private.example.test/notes"]];
        Until(^BOOL{ return !privatePage.loading && [privatePage.title isEqual:@"Confidential notes"]; });
        second->_space[@"title"] = @"Personal diary";
        for (NSString *op in @[@"state",@"navigate"]) {
            NSDictionary *snapshot = Shell(op,second->_windowId);
            CHECK([snapshot[@"ok"] boolValue] == [op isEqual:@"state"]);
            CHECK([snapshot[@"private"] boolValue] && [snapshot[@"tabs"] count] == 2);
            CHECK(![snapshot.description containsString:@"private.example.test"] && ![snapshot.description containsString:@"Confidential"]);
            CHECK(![snapshot.description containsString:@"Personal diary"] && ![snapshot.description containsString:@"private draft"]);
            CHECK(![snapshot[@"url"] length] && ![snapshot[@"title"] length] && ![snapshot[@"address"] length]);
        }
        AppendOp(@{@"kind":@"bookmark_add", @"profile_id":second->_space[@"profileId"], @"url":@"https://private.example.test/bookmark", @"at":@5});
        CheckpointWindows(gCheckpointDue);
        CHECK(gCheckpointWriting);
        Until(^BOOL{ return !gCheckpointWriting; });
        NSString *wire = [NSString stringWithContentsOfFile:gPatchPath encoding:NSUTF8StringEncoding error:nil];
        CHECK([wire containsString:@"read.example.test"] && ![wire containsString:@"private.example.test"]);
        CHECK(![wire containsString:@"window draft"] && ![wire containsString:@"private draft"]);
        CHECK(![wire containsString:@"code=example"] && ![wire containsString:second->_space[@"id"]]);
        CHECK(!gClosed && !gSaving && !NSApp.active);
        _exit(0);
    }
    CHECK(gBaseBatchID.length && gWindows.count == 2 && FrontWindow() != first);
    CHECK(gProfiles.count == 2 && !ActiveProfileIncognito(FrontWindow()) && FrontWindow()->_tabs.count == 1);
    CHECK(FrontWindow()->_resumeAddress.hidden && !ActiveBrowserPage(FrontWindow()).addressDraft);
    NSString *reading = gProfiles.lastObject[@"id"];
    CHECK([gProfiles.lastObject[@"name"] isEqual:@"Reading"] && !gViews[gProfiles.lastObject[@"spaces"][0][@"tabs"][0][@"id"]]);
    CHECK(gHistory.count == 1 && [RowProfileId(gHistory[0]) isEqual:reading] && [gHistory[0][@"title"] isEqual:@"Sign in"]);
    CHECK(gBookmarks.count == 1 && [RowProfileId(gBookmarks[0]) isEqual:reading] && [gBookmarks[0][@"title"] isEqual:@"Book"]);
    CHECK(gDownloads.count == 1 && [RowProfileId(gDownloads[0]) isEqual:reading] && [gDownloads[0][@"fileName"] isEqual:@"report.txt"]);
    NSMutableDictionary *original = first->_space, *shelf = gProfiles.lastObject[@"spaces"][0];
    CHECK([shelf[@"tabs"][0][@"url"] isEqual:gHistory[0][@"url"]]);
    shelf[@"tabs"][0][@"url"] = @"about:blank";
    SwitchToSpace(first,shelf);
    RefreshWindowRequests(first);
    CHECK(!first->_activeTab && !gViews[first->_tabs[0][@"id"]] && first->_table.selectedRow == -1);
    NewBrowserTab(first,nil,YES);
    NSString *unused = first->_tabs.lastObject[@"id"];
    CHECK(!gViews[unused] && [ShellTab(@"close_tab",first->_windowId,unused)[@"ok"] boolValue]);
    CHECK(!first->_activeTab && !gViews[first->_tabs[0][@"id"]] && first->_table.selectedRow == -1);
    // A person can click the address field in an empty pane. Typing
    // should start a separate tab, leaving the restored one unloaded.
    Choose(first->_window, ^{
        CHECK([first->_window makeFirstResponder:first->_address]);
        NSTextView *field = (id)first->_address.currentEditor;
        CHECK(!first->_activeTab && first->_tabs.count == 1);
        [field setMarkedText:@"京都" selectedRange:NSMakeRange(1,0) replacementRange:field.selectedRange];
        CHECK(field == first->_window.firstResponder && field.hasMarkedText && [field.string isEqual:@"京都"]);
        [field insertText:@"about:blank" replacementRange:field.markedRange];
        CHECK(first->_tabs.count == 2 && [first->_activeTab isEqual:first->_tabs.lastObject[@"id"]]);
        CHECK([field.string isEqual:@"about:blank"] && !field.hasMarkedText && !gViews[first->_tabs[0][@"id"]]);
        [field doCommandBySelector:@selector(insertNewline:)];
        NSDictionary *request = PendingCommand(@"address");
        CHECK([request[@"tab"] isEqual:first->_activeTab] && [request[@"input"] isEqual:@"about:blank"]);
        CompleteCommand(@{@"tab":first->_activeTab, @"address":@"about:blank"});
        CHECK(!first->_address.currentEditor && !first->_address.stringValue.length && !gViews[first->_tabs[0][@"id"]]);
    });
    SwitchToSpace(first,original);
    CHECK(first->_agentHidden && first->_chatPane.hidden);
    CHECK(first->_sidebarCollapsed && first->_tabs.count == 4 && first->_paneItems.count == 2);
    CHECK([first->_layout[@"kind"] isEqual:@"split"] && [first->_space[@"recentlyClosed"] count] == 1);
    CHECK([first->_tabs[0][@"title"] isEqual:@"Reference 📚"] && [first->_tabs[0][@"pinned"] boolValue]);
    CHECK([first->_tabs[2][@"url"] isEqual:@"https://read.example.test/later"] && !gViews[first->_tabs[2][@"id"]]);
    CHECK([first->_tabs[3][@"url"] isEqual:@"about:blank"] && !gViews[first->_tabs[3][@"id"]]);
    CHECK(!gUiRequest && !confirmation && !NSApp.active);
    TestNavigation(FrontWindow());
    TestWebsiteSignIn(FrontWindow());
    TestFind(FrontWindow());
    TestShellTabs(FrontWindow());
    TestTabMenu(FrontWindow());
    TestTabKeys(FrontWindow());
    TestChooserFocus(FrontWindow());
    TestWebsiteEdits(FrontWindow());
    TestSetupQuestions(FrontWindow());
    TestClosingWork(FrontWindow());
    TestUnsupportedTab(first);
    TestBrowserTabCapacity(first);
    TestReviewedQuit();
    RegisterAgentWindow(NO);
    crab_ui_stop();
    puts("Interrupted launch: Blood restored both windows, a new profile, its Library, panes, focus, pins, lazy tabs and undo without private or sign-in data.");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *home = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"home"];
        CHECK([NSHomeDirectory().stringByResolvingSymlinksInPath isEqual:home.stringByResolvingSymlinksInPath]);
        KeepOffscreen();
        if (argc == 3 && (!strcmp(argv[2], "--checkpoint") || !strcmp(argv[2], "--recovered"))) {
            TestInterruptedLaunch([NSString stringWithUTF8String:argv[1]], !strcmp(argv[2], "--recovered"));
            return 0;
        }
        if (argc == 3 && !strcmp(argv[2], "--relaunch")) {
            TestRelaunch([NSString stringWithUTF8String:argv[1]]);
            return 0;
        }
        CHECK(argc == 3);
        NSDictionary *profile = @{@"id":@"sample", @"name":@"Sample", @"storageID":@"sample", @"uuid":@"",
            @"spaces":@[Space(@"one"), Space(@"two")]};
        NSArray *hooks = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@"hooks.json"] options:0 error:nil];
        CHECK(hooks.count == 2 && [hooks[0] length] && [hooks[1] length]);
        NSData *scene = Encoded(@{@"pageHook":hooks[0], @"frameHook":hooks[1],
            @"support":[NSString stringWithUTF8String:argv[1]], @"toolNames":@[@"fill_secret",@"navigate",@"open_tab"],
            @"scene":@{@"focusedWindow":@"one", @"baseBatchID":@"previous", @"profiles":@[profile],
                @"windows":@[@{@"id":@"one", @"activeSpace":@"one"}, @{@"id":@"two", @"activeSpace":@"two"}]}});
        NSString *marker = [[NSString stringWithUTF8String:argv[1]] stringByAppendingPathComponent:@"browser-lock"];
        CHECK(crab_ui_begin_access(marker.UTF8String, [marker lengthOfBytesUsingEncoding:NSUTF8StringEncoding], 0));
        CHECK(crab_ui_open_workspace(scene.bytes, scene.length, Remember));
        CrabWindowController *restored = FrontWindow();
        CHECK([restored->_activeTab isEqual:@"one"] && restored->_table.selectedRow == 0);
        CHECK(!restored->_snipButton.enabled);
        TestQuietLaunch();
        Until(^BOOL{
            QuietLaunchReady();
            return ActiveBrowserPage(FrontWindow()) && !ActiveBrowserPage(FrontWindow()).loading;
        });
        // AppKit can still report Prohibited after WebKit finishes loading.
        // Keep the successful post-load sample for WaitFor's final predicate call.
        __block BOOL accessory = NO;
        Until(^BOOL{
            if (!accessory) accessory = QuietLaunchReady();
            return accessory;
        });
        TestChatTranscript(FrontWindow());
        TestChatRecovery(FrontWindow());
        if (!strcmp(argv[2], "--review")) {
            // Exercise the cooperation and review controls without a live
            // agent, system login, download, or persistent website store.
            TestAttention();
            TestDelayedCommands();
            @autoreleasepool { TestPageActions(YES); }
            TestWorkReplies();
            crab_ui_stop();
            crab_ui_end_access();
            CHECK(!NSApp.active);
            puts("Offscreen review: page consent, takeover, handback, drafts and Work passed.");
            return 0;
        }
        TestApprovalBridge([NSString stringWithUTF8String:argv[2]]);
        TestAttention();
        TestAgentApproval();
        TestAgentActivity();
        TestDelayedCommands();
        TestNamingSheets();
        TestHistoryReview();
        TestLibraryActions();
        TestSavedConversations([NSString stringWithUTF8String:argv[2]]);
        TestSettingsPanels();
        TestDownloads();
        @autoreleasepool { TestPageActions(NO); }
        TestWorkReplies();
        id activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
            reason:@"Checking persistent WebKit stores offscreen"];
        TestWebsiteData();
        [NSProcessInfo.processInfo endActivity:activity];
        TestAuthentication();
        TestEndSessions();
        gPatchPath = [gSupportPath stringByAppendingPathComponent:@"ui-patch.json"];
        TestSeparation();
        RegisterAgentWindow(NO);
        crab_ui_stop();
        crab_ui_end_access();
        CHECK(!NSApp.active);
        puts("Attention: two windows, field editor, IME, drafts, pending reviews and shell guards passed.");
    }
}
