// Standalone test only: run the production window, delegate and shell paths.
// No test switches in the app, IPC protocol or web content.
// Including a .m as a header otherwise enables header-only nullability warnings.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"
#import "../native/ui.m"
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

static NSWindow *minimized;
static NSUInteger orders;

// Exercise actual field editors without ever putting a window on the desktop.
// Only model the Window Server's minimized bit; leave first responder to AppKit.
static void OverrideWindow(SEL selector, id block) {
    Method method = class_getInstanceMethod(NSWindow.class, selector);
    CHECK(method && class_addMethod(CrabBrowserWindow.class, selector,
        imp_implementationWithBlock(block), method_getTypeEncoding(method)));
}

static void KeepOffscreen(void) {
    OverrideWindow(@selector(orderBack:), ^(NSWindow *window, id sender) {
        CHECK(!NSApp.active && !window.keyWindow && !sender);
        orders++;
    });
    OverrideWindow(@selector(isMiniaturized), ^BOOL(NSWindow *window) { return window == minimized; });
    OverrideWindow(@selector(makeKeyAndOrderFront:), ^(NSWindow *window, id sender) {
        (void)window; (void)sender;
        CHECK(!"background window requested focus");
    });
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification
        object:nil queue:nil usingBlock:^(NSNotification *event) {
            (void)event;
            CHECK(!"browser activated");
        }];
}

static uint64_t Remember(const void *bytes, size_t length, uint64_t title) {
    (void)bytes; (void)length; (void)title;
    return 1;
}

static NSDictionary *Space(NSString *name) {
    NSString *other = [name stringByAppendingString:@"-other"];
    return @{@"id":name, @"windowId":name, @"title":name, @"profileId":@"sample",
        @"profileUUID":@"", @"active":name, @"activePane":@"main",
        @"tabs":@[@{@"id":name, @"title":@"Page", @"url":@"about:blank", @"movable":@YES},
                  @{@"id":other, @"title":@"Other", @"url":@"about:blank", @"movable":@YES}],
        @"panes":@{@"main":name}, @"layout":@{@"kind":@"pane", @"paneID":@"main"}, @"recentlyClosed":@[]};
}

static NSDictionary *Shell(NSString *op, NSString *window) {
    NSDictionary *request = @{@"op":op, @"window_id":window, @"target_window":@"two",
        @"tab_id":[window stringByAppendingString:@"-other"], @"url":@"about:blank"};
    NSString *line = [[NSString alloc] initWithData:Encoded(request) encoding:NSUTF8StringEncoding];
    NSString *reply = HandleShellControlRequest(FrontWindow(), line);
    NSDictionary *result = [NSJSONSerialization JSONObjectWithData:[reply dataUsingEncoding:NSUTF8StringEncoding]
        options:0 error:nil];
    CHECK([result[@"op"] isEqual:op] && result[@"ok"]);
    return result;
}

static void RefuseEdits(NSString *window) {
    for (NSString *op in @[@"navigate", @"select_tab", @"close_tab", @"new_tab", @"split", @"new_window",
                           @"focus_window", @"close_window", @"tear_out"]) {
        NSDictionary *result = Shell(op, window);
        CHECK(![result[@"ok"] boolValue] && [result[@"notice"] hasPrefix:@"Browser in use"]);
    }
}

static void TestAttention(void) {
    CrabWindowController *one = WindowWithID(@"one"), *two = WindowWithID(@"two");
    CHECK(one && two && FrontWindow() == one && orders == 2);
    CHECK(NSApp.activationPolicy == NSApplicationActivationPolicyAccessory && !NSApp.active);
    ShowWithoutActivation(one->_window);
    CHECK(orders == 3 && !one->_window.visible && !two->_window.visible);
    WKWebView *web = gViews[@"two"];
    CHECK(web.UIDelegate && !web.configuration.websiteDataStore.persistent);

    NSNumber *expiry = @(NSDate.date.timeIntervalSince1970 + 120);
    CHECK(AppendPrivateLine(ChatLogPath(), @{@"role":@"question", @"id":@"original", @"text":@"First?",
        @"page_session_id":@"ps_one", @"expiresAt":expiry}));
    RefreshChatPane(one);
    NSRange reading = [one->_chatText.string rangeOfString:@"First?"];
    CHECK(reading.location != NSNotFound);
    one->_chatText.selectedRange = reading;
    one->_chatInput.stringValue = @"Unsent reply";
    [one controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:one->_chatInput]];
    CHECK([gDraftQuestions[@"one"] isEqual:@"original"]);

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

    // Real WebKit UI delegate; a background tab can only queue a request.
    __block int replies = 0;
    [web.UIDelegate webView:web runJavaScriptConfirmPanelWithMessage:@"Private site message"
        initiatedByFrame:(id)[TestFrame new] completionHandler:^(BOOL accepted) { CHECK(!accepted); replies++; }];
    CHECK(BNKWritePrivateData([gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"],
        Encoded(@{@"sessions":@[@{@"id":@"agent", @"pid":@(getpid())}]})));
    CHECK(BNKWritePrivateData(AgentApprovalPath(), Encoded(@{@"requests":@[@{@"sessionID":@"agent",
        @"request":@{@"id":@3, @"tool":@"fill_secret", @"tabId":@"two", @"expiresAt":expiry}}]})));
    CHECK(AppendPrivateLine(ChatLogPath(), @{@"role":@"question", @"id":@"later", @"text":@"Second?",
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
    ShowNextApproval(two);
    CHECK(![Shell(@"review_request", @"two")[@"ok"] boolValue]);
    CHECK(!replies && !two->_approvalSheet && !two->_window.attachedSheet && !one->_window.attachedSheet);
    RefuseEdits(@"two");
    CHECK(![Shell(@"quit", @"one")[@"ok"] boolValue] && !gClosed);
    NSDictionary *snapshot = Shell(@"state", @"one");
    CHECK([snapshot[@"ok"] boolValue] && [snapshot[@"address"] isEqual:@""]);
    CHECK([one->_chatInput.stringValue isEqual:@"Unsent reply"] && [gChatDrafts[@"one"] isEqual:@"Unsent reply"]);
    CHECK([one->_chatPendingPrompt isEqual:@"original"] && [gDraftQuestions[@"one"] isEqual:@"original"]);
    CHECK(editor == one->_window.firstResponder && [editor.string isEqual:text]);
    CHECK(editor.hasMarkedText && NSEqualRanges(mark, editor.markedRange) && NSEqualRanges(selection, editor.selectedRange));
    BNKCancelPageRequests(@"two");
    RefreshSiteRequests(two);
    CHECK(replies == 1 && two->_requestsButton.hidden);

    [editor unmarkText];
    // History recovery can disable recording. An address edit must still
    // offer the other tab and a visible chooser must still block the shell.
    CHECK(!gHistory && ChoiceRows(one, ChoiceAddress).count == 1);
    OpenChooser(one, ChoiceAddress);
    CHECK(one->_chooser && !ShellMayEdit());
    DismissChooser(one, NO);
    CHECK([one->_window makeFirstResponder:nil]);
    CHECK(ShellMayEdit());
    minimized = two->_window;
    RefuseEdits(@"two");
    CHECK(![Shell(@"move_tab_to_window", @"one")[@"ok"] boolValue]);
    CHECK(FrontWindow() == one && one->_tabs.count == 2 && two->_tabs.count == 2);
    CHECK([one->_activeTab isEqual:@"one"] && [two->_activeTab isEqual:@"two"]);
    minimized = nil;
    CHECK([Shell(@"move_tab_to_window", @"one")[@"ok"] boolValue]);
    CHECK(one->_tabs.count == 1 && two->_tabs.count == 3 && !NSApp.active);
    // Simulate the foreground signal without actually activating the app.
    Method active = class_getInstanceMethod(NSApplication.class, @selector(isActive));
    CHECK(class_addMethod(CrabBrowserApplication.class, @selector(isActive),
        imp_implementationWithBlock(^BOOL(id app) { (void)app; return YES; }), method_getTypeEncoding(active)));
    CHECK(NSApp.active && !ShellMayEdit());
    RefuseEdits(@"one");
    class_replaceMethod(CrabBrowserApplication.class, @selector(isActive),
        method_getImplementation(active), method_getTypeEncoding(active));
}

int main(int argc, char **argv) {
    @autoreleasepool {
        CHECK(argc == 2);
        KeepOffscreen();
        NSDictionary *profile = @{@"id":@"sample", @"name":@"Sample", @"storageID":@"sample", @"uuid":@"",
            @"spaces":@[Space(@"one"), Space(@"two")]};
        NSData *scene = Encoded(@{@"support":[NSString stringWithUTF8String:argv[1]], @"toolNames":@[@"fill_secret"],
            @"scene":@{@"focusedWindow":@"one", @"profiles":@[profile],
                @"windows":@[@{@"id":@"one", @"activeSpace":@"one"}, @{@"id":@"two", @"activeSpace":@"two"}]}});
        CHECK(crab_ui_open_workspace(scene.bytes, scene.length, Remember));
        TestAttention();
        RegisterAgentWindow(NO);
        crab_ui_stop();
        CHECK(!NSApp.active);
        puts("Attention: two windows, field editor, IME, drafts, pending reviews and shell guards passed.");
    }
}
