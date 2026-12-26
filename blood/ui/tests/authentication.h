// The real policy and account panels run offscreen. Substitute only the
// OS authentication result, window-server signals and the Keychain boundary.
typedef void (^OwnerReply)(BOOL, NSError *);
static OwnerReply ownerReply;
static BOOL ownerAvailable, touchID;
@implementation TestOwnerContext
- (LABiometryType)biometryType { return touchID ? LABiometryTypeTouchID : LABiometryTypeNone; }
- (BOOL)canEvaluatePolicy:(LAPolicy)policy error:(NSError **)error {
    (void)error;
    return ownerAvailable && (policy == LAPolicyDeviceOwnerAuthentication ||
        (policy == LAPolicyDeviceOwnerAuthenticationWithBiometrics && touchID));
}
- (void)evaluatePolicy:(LAPolicy)policy localizedReason:(NSString *)reason reply:(OwnerReply)reply {
    CHECK(policy == LAPolicyDeviceOwnerAuthentication && reason.length && !ownerReply);
    ownerReply = [reply copy];
}
- (void)invalidate { ownerReply = nil; }
@end

static NSString *expectedAccount, *savedLink;
static NSDictionary *linkReply;
static NSUInteger linkLookups;
Object FixtureSecretCall(NSString *operation, Object args) {
    CHECK([args[@"service"] isEqual:@"com.crabscape.profile-google.v1"]);
    CHECK([args[@"account"] isEqual:expectedAccount]);
    if ([operation isEqual:@"preview_secret_set"]) {
        CHECK(!savedLink && [args[@"createOnly"] boolValue]);
        savedLink = args[@"value"];
        NSDictionary *identity = [NSJSONSerialization JSONObjectWithData:[savedLink dataUsingEncoding:NSUTF8StringEncoding]
            options:0 error:nil];
        CHECK(([identity isEqual:@{@"subject":@"123", @"email":@"sample@example.test"}]));
        return @{@"stored":@YES};
    }
    CHECK(!args[@"value"]);
    if ([operation isEqual:@"preview_secret_get"])
        return savedLink ? @{@"value":savedLink} : @{@"code":@"not_found"};
    if ([operation isEqual:@"preview_secret_delete"]) {
        CHECK(savedLink);
        savedLink = nil;
        return @{@"deleted":@YES};
    }
    CHECK([operation isEqual:@"preview_secret_list"]);
    linkLookups++;
    return linkReply;
}

@interface TestSecurityPanel : CrabSecurityPanel
@end
@implementation TestSecurityPanel
- (BOOL)isKeyWindow { return chosenWindow == self; }
- (BOOL)isVisible { return chosenWindow == self; }
- (NSWindow *)sheetParent { return self == gSecurity ? self.owner->_window : nil; }
@end

// The tested implementation cannot send the fixture to another application.
static void TestExternalSignIn(CrabWindowController *ui, NSMutableDictionary *profile) {
    __block NSURL *sent = nil;
    Method open = class_getInstanceMethod(NSWorkspace.class, @selector(openURL:));
    IMP capture = imp_implementationWithBlock(^BOOL(NSWorkspace *workspace, NSURL *url) {
        CHECK(workspace == NSWorkspace.sharedWorkspace && !sent);
        sent = url;
        return YES;
    });
    IMP original = method_setImplementation(open, capture);
    CHECK([NSWorkspace.sharedWorkspace methodForSelector:@selector(openURL:)] == capture);
    NSString *tid = ui->_activeTab;
    WKWebView *originalView = gViews[tid];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    WKWebView *web = [[WKWebView alloc] initWithFrame:NSMakeRect(0,0,640,480) configuration:config];
    NSURL *url = [NSURL URLWithString:@"https://sign-in.example.test:8443/oauth/return?code=fixture-only#private"];
    [web loadHTMLString:@"<title>Continue</title>" baseURL:url];
    Until(^BOOL{ return !web.loading && [web.URL isEqual:url]; });
    gViews[tid] = web;
    void (^review)(void) = ^{
        Choose(ui->_window, ^{ [ui openSiteExternally:nil]; });
        CHECK([confirmation.buttons[0].title isEqual:@"Cancel"] && [confirmation.buttons[1].title isEqual:@"Open Site"]);
        CHECK([confirmation.informativeText containsString:@"https://sign-in.example.test:8443/"]);
        CHECK(![confirmation.informativeText containsString:@"fixture-only"] && ![confirmation.informativeText containsString:@"oauth"]);
    };
    NSWindow *other = WindowWithID(@"two")->_window;
    profile[@"isIncognito"] = @YES;
    Choose(ui->_window, ^{ [ui openSiteExternally:nil]; });
    CHECK(!confirmation && !sent);
    profile[@"isIncognito"] = @NO;
    review();
    AnswerPicker(ui->_window, NSAlertFirstButtonReturn);
    CHECK(!sent);
    review();
    AnswerPicker(other, NSAlertSecondButtonReturn);
    CHECK(!sent);
    review();
    NSString *uuid = profile[@"uuid"];
    profile[@"uuid"] = NSUUID.UUID.UUIDString;
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    CHECK(!sent);
    profile[@"uuid"] = uuid;
    review();
    NSNumber *document = gTabDocumentVersions[tid];
    gTabDocumentVersions[tid] = @(document.unsignedLongLongValue + 1);
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    CHECK(!sent);
    gTabDocumentVersions[tid] = document;
    review();
    FinishPicker(ui->_window, ui->_window);
    CHECK([sent.absoluteString isEqual:@"https://sign-in.example.test:8443/"]);
    gViews[tid] = originalView;
    method_setImplementation(open, original);
    imp_removeBlock(capture);
    puts("External sign-in: only the confirmed HTTPS origin reached the test URL handler.");
}

static void AccountClick(CrabAccount *account, AccountAction action) {
    CHECK(account.action.tag == action && !account.action.hidden);
    Choose(account.action.window, ^{ [account act:account.action]; });
}

static void TestGooglePresentation(CrabAccount *account) {
    // Stop at the AuthenticationServices boundary. No window, network,
    // identity provider or real Google configuration is involved.
    __block NSUInteger starts = 0;
    Method start = class_getInstanceMethod(ASWebAuthenticationSession.class, @selector(start));
    IMP capture = imp_implementationWithBlock(^BOOL(ASWebAuthenticationSession *session) {
        CHECK(session.presentationContextProvider == account && session.prefersEphemeralWebBrowserSession);
        CHECK([account presentationAnchorForWebAuthenticationSession:session] == chosenWindow);
        starts++;
        return YES;
    });
    IMP original = method_setImplementation(start, capture);
    for (NSUInteger step = 0; step < 3; step++) {
        AccountClick(account, AccountBegin);
        CHECK(gAccountEvent && crab_ui_run());
        NSString *attempt = account.attempt;
        if (step == 1) ResignApplication();
        Choose(step == 0 ? WindowWithID(@"two")->_window : gSecurity, ^{
            CompleteCommand(@{@"account":@"authorize", @"attempt":attempt, @"scheme":@"com.example.test",
                @"payload":@"https://accounts.example.test/authorize"});
        });
        if (step < 2) CHECK(!starts && !account.browser && !account.attempt);
        else {
            CHECK(starts == 1 && account.browser && [account.attempt isEqual:attempt]);
            [account cancel:nil];
        }
        CHECK(account.action.tag == AccountBegin && !account.identity && gAccountEvent && crab_ui_run());
        CHECK([PendingCommand(@"google")[@"op"] isEqual:@"cancel"]);
        CompleteCommand(@{@"account":@"cancelled"});
    }
    method_setImplementation(start, original);
    imp_removeBlock(capture);
}

static void TestProfileDeletion(CrabWindowController *ui) {
    NSMutableDictionary *initial = ui->_space;
    NSString *storage = UniqueUIId(@"web");
    NSMutableDictionary *profile = [@{@"id":@"removable", @"storageID":storage, @"uuid":NativeProfileUUID(storage),
        @"name":@"Temporary", @"spaces":[NSMutableArray array]} mutableCopy];
    [gProfiles addObject:profile];
    NSMutableDictionary *space = [ui makeEmptySpaceForProfile:profile title:@"Temporary"];
    RefreshProfileMenus();
    [ui buildLibraryPanel];
    ui->_libraryQuery = ui->_librarySearch.stringValue = @"original profile";
    ui->_libraryPanel.subtitle = @"old notice";
    SwitchToSpace(ui, space);
    CHECK(!ui->_librarySearch.stringValue.length && !ui->_libraryQuery.length && !ui->_libraryPanel.subtitle.length);
    CHECK(!ui->_libraryRows.count && ui->_libraryTable.selectedRow == -1);
    expectedAccount = AccountScope(ui);
    linkReply = @{@"accounts":@[]};
    void (^review)(void) = ^{
        Choose(ui->_window, ^{ [ui handleProfileMenuTag:1006]; });
        CHECK([confirmation.messageText containsString:@"Temporary"] && confirmation.buttons[1].hasDestructiveAction);
        CHECK([confirmation.buttons[0].title isEqual:@"Cancel"]);
    };
    review();
    AnswerPicker(WindowWithID(@"two")->_window, NSAlertSecondButtonReturn);
    CHECK(!linkLookups && ProfileForId(@"removable") == profile);
    review();
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    ResignApplication();
    // A second read on the same serial queue completes after the first
    // callback has run. Refocusing must not replay the old deletion.
    __block BOOL returned = NO;
    ProfileKeychain(expectedAccount, @"preview_secret_get", nil, ^(NSDictionary *result) {
        CHECK([result[@"code"] isEqual:@"not_found"]);
        returned = YES;
    });
    Choose(ui->_window, ^{ Until(^BOOL{ return returned; }); });
    CHECK(linkLookups == 1 && ProfileForId(@"removable") == profile && ui->_space == space);
    review();
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    Choose(ui->_window, ^{ Until(^BOOL{ return !ProfileForId(@"removable"); }); });
    CHECK(linkLookups == 2 && ui->_space == initial);
    linkLookups = 0;
    linkReply = nil;
    puts("Profile deletion: wrong window, late Keychain reply and explicit confirmation passed.");
}

// Blood independently exercises the OAuth exchange. Feed only the final
// verified identity to the native review, without launching a browser.
static void ReviewGoogle(CrabAccount *account) {
    AccountClick(account, AccountBegin);
    CHECK(gAccountEvent && !gUiRequest && crab_ui_run() && !gAccountEvent);
    NSDictionary *event = PendingCommand(@"google");
    CHECK([event[@"op"] isEqual:@"begin"] && [event[@"profile"] isEqual:expectedAccount]);
    CHECK([event[@"attempt"] isEqual:account.attempt] && account.attempt.length);
    [account receive:@{@"account":@"review", @"attempt":@"old"}];
    CHECK(!account.identity && account.action.tag == AccountBusy);
    CompleteCommand(@{@"account":@"review", @"attempt":account.attempt,
        @"email":@"sample@example.test", @"subject":@"123"});
    CHECK(account.action.tag == AccountReview && !savedLink);
}

static void TestAccount(CrabWindowController *ui) {
    CrabAccount *account = gSecurity.account;
    expectedAccount = AccountScope(ui);
    CHECK(expectedAccount.length && account.current && account.action.tag == AccountLoad);
    [account act:account.action];
    CHECK(account.action.tag == AccountLoad && !gAccountEvent);
    AccountClick(account, AccountLoad);
    Until(^BOOL{ return account.action.tag == AccountBegin; });
    TestGooglePresentation(account);

    ReviewGoogle(account);
    Choose(WindowWithID(@"two")->_window, ^{ [account act:account.action]; });
    CHECK(!gLinkRevision && account.action.tag == AccountReview);
    [account cancel:nil];
    CHECK(!account.identity && !account.attempt && gAccountEvent && !gLinkRevision);
    ReviewGoogle(account);
    account.deadline = 0;
    AccountClick(account, AccountReview);
    CHECK(!account.identity && !account.attempt && gAccountEvent && !gLinkRevision);
    ReviewGoogle(account);
    NSMutableDictionary *profile = ProfileForId(ui->_space[@"profileId"]);
    NSString *uuid = profile[@"uuid"];
    profile[@"uuid"] = NSUUID.UUID.UUIDString;
    AccountClick(account, AccountReview);
    CHECK(!account.current && !gLinkRevision);
    profile[@"uuid"] = uuid;
    AccountClick(account, AccountReview);
    Until(^BOOL{ return account.action.tag == AccountRemove; });
    CHECK(savedLink && gLinkRevision == 1);
    [gSecurity done:nil];
    gSecurity = [[TestSecurityPanel alloc] initForWindow:ui];
    account = gSecurity.account;
    CHECK(!account.identity);
    AccountClick(account, AccountLoad);
    Until(^BOOL{ return account.action.tag == AccountRemove; });
    CHECK([account.identity[@"email"] isEqual:@"sample@example.test"]);
    AccountClick(account, AccountRemove);
    [account cancel:nil];
    CHECK(savedLink && gLinkRevision == 1);
    AccountClick(account, AccountRemove);
    AccountClick(account, AccountConfirm);
    Until(^BOOL{ return account.action.tag == AccountBegin; });
    CHECK(!savedLink && gLinkRevision == 2);
    puts("Google review: stale reply, cancellation, expiry, confirmed link, reload and unlink passed with a test Keychain.");
}

static void OwnerResult(BOOL ok) {
    CHECK(gOwnerCheck && ownerReply);
    ownerReply(ok, ok ? nil : [NSError errorWithDomain:LAErrorDomain code:LAErrorUserCancel userInfo:nil]);
    Until(^BOOL{ return !gOwnerCheck; });
    CHECK(!ownerReply);
}

static void TestAuthentication(void) {
    // Observe the real device's capability without asking for access.
    LAContext *device = [LAContext new];
    ownerAvailable = [device canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:nil];
    touchID = [device canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:nil] &&
        device.biometryType == LABiometryTypeTouchID;
    printf("Mac owner policy: %s. Passkey entitlement: %s. No authentication requested.\n",
        ownerAvailable ? OwnerMethod().UTF8String : "unavailable", BrowserPasskeyEntitlement() ? "present" : "absent");

    OverrideWindow(@selector(endSheet:), ^(NSWindow *window, NSWindow *sheet) {
        CHECK(sheet == gSecurity && window == gSecurity.owner->_window);
    });
    CrabWindowController *ui = WindowWithID(@"one");
    NSMutableDictionary *profile = ProfileForId(@"sample");
    profile[@"uuid"] = NativeProfileUUID(profile[@"storageID"]);
    TestExternalSignIn(ui, profile);
    TestProfileDeletion(ui);
    Choose(WindowWithID(@"two")->_window, ^{ [ui showSecurity:nil]; [ui showSiteData:nil]; });
    CHECK(!gSecurity && !ui->_siteData);
    gGoogleConfigured = YES;
    ownerAvailable = touchID = YES;
    gSecurity = [[TestSecurityPanel alloc] initForWindow:ui];
    CHECK(gSecurity.passkeys.stringValue.length && (BrowserPasskeyEntitlement() || gSecurity.allowPasskeys.hidden));
    CHECK([gSecurity.note.stringValue containsString:@"Touch ID"]);
    TestAccount(ui);

    void (^change)(void) = ^{ [gSecurity changeLock:gSecurity.protect]; };
    change();
    CHECK(!gOwnerCheck && !ownerReply);
    Choose(WindowWithID(@"two")->_window, change);
    CHECK(!gOwnerCheck && !ownerReply);
    ownerAvailable = NO;
    Choose(gSecurity, change);
    CHECK(!ownerReply && gSecurity.protect.enabled && gAccessFD < 0);
    ownerAvailable = YES;
    touchID = NO;
    Choose(gSecurity, change);
    OwnerResult(NO);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:gAccessPath] && gAccessFD < 0);
    Choose(gSecurity, change);
    OwnerReply stale = ownerReply;
    CHECK(stale);
    LockWorkspace();
    CHECK(!ownerReply && !gLocked);
    Choose(gSecurity, change);
    stale(YES, nil);
    OwnerResult(NO);
    CHECK(gAccessFD < 0 && ![NSFileManager.defaultManager fileExistsAtPath:gAccessPath]);
    Choose(gSecurity, change);
    OwnerResult(YES);
    CHECK(ValidLockFile(gAccessFD) && gSecurity.lockNow.enabled);
    CHECK([gSecurity.note.stringValue containsString:@"your Mac password"] && ![gSecurity.note.stringValue containsString:@"Touch ID"]);
    Choose(gSecurity, change);
    OwnerResult(NO);
    CHECK(ValidLockFile(gAccessFD));
    Choose(WindowWithID(@"two")->_window, ^{ [gSecurity lock:nil]; });
    CHECK(gSecurity && !gLocked && ValidLockFile(gAccessFD));

    // A separate person-owned page must return to its pane on lock. Use
    // the disposable test store even when the account panel has a fixed ID.
    NSString *uuid = profile[@"uuid"];
    profile[@"uuid"] = NativeProfileUUID(UniqueUIId(@"web"));
    CrabWindowController *third = NewBrowserWindow(ui,nil,nil);
    CHECK(third && third->_activeTab);
    NSString *tab = third->_activeTab;
    WKWebView *handoffPage = gViews[tab];
    [handoffPage loadHTMLString:@"<title>Form</title>" baseURL:[NSURL URLWithString:@"https://form.example.test/"]];
    Until(^BOOL{ return !handoffPage.loading && [handoffPage.title isEqual:@"Form"]; });
    CHECK([third->_window makeFirstResponder:handoffPage]);
    Choose(third->_window, ^{ [third handoff:nil]; });
    CHECK(third->_handoff && handoffPage.window == third->_handoff);
    CrabHandoff *ended = third->_handoff;
    profile[@"uuid"] = uuid;
    BindWindowCommands(ui);
    StartShellControlServer(gSupportPath);
    CHECK(gAgentProxyListenFd >= 0 && gShellListenFd >= 0);
    WKWebView *web = gViews[@"two"];
    __block BOOL denied = NO;
    [web.UIDelegate webView:web runJavaScriptConfirmPanelWithMessage:@"Cancel on lock"
        initiatedByFrame:(id)[TestFrame new] completionHandler:^(BOOL ok) { denied = !ok; }];
    CHECK(BNKPageRequests(@"two").count == 1);
    ui->_siteData = [[TestSitePanel alloc] initForWindow:ui];
    CrabWindowController *other = WindowWithID(@"two");
    CrabMarkup *capture = [CrabMarkup new];
    capture.owner = other;
    [other->_window.contentView addSubview:capture];
    other->_markup = capture;
    ((CrabWebView *)web).pageError = @"Test notice";
    ReviewGoogle(gSecurity.account);
    CHECK(QueueUIRequest(Encoded(@{@"kind":@"agent_tabs"}), ^(NSDictionary *reply) {
        (void)reply;
        CHECK(!"a pending command crossed the lock");
    }));
    [gApplicationDelegate lockForSleep:nil];
    CHECK(gLocked && !gSecurity && !gAccount && !ui->_siteData && gAccessFD < 0 && !savedLink);
    CHECK(!third->_handoff && !finishingSheet && handoffPage.window == third->_window);
    CHECK([gLockSheets containsObject:ended]);
    CHECK(!capture.superview && !other->_markup && !((CrabWebView *)web).pageError);
    CHECK(gShellListenFd < 0 && gAgentProxyListenFd < 0 && !ShellMayEdit());
    CHECK(denied && !BNKPageRequests(@"two").count && !LiveAgentSessions(YES).count);
    CHECK(gAccountEvent && gUiRequest && crab_ui_run() && !gAccountEvent);
    NSDictionary *cancel = PendingCommand(@"google");
    CHECK([cancel[@"op"] isEqual:@"cancel"] && [gCooperation[@"agentEpoch"] unsignedIntegerValue] == 1);
    CompleteCommand(@{@"account":@"cancelled"});

    Method back = class_getInstanceMethod(NSWindow.class, @selector(orderBack:));
    CHECK(class_addMethod(CrabLockPanel.class, @selector(orderBack:), imp_implementationWithBlock(^(CrabLockPanel *panel, id sender) {
        CHECK(!NSApp.active && panel == gLockWindow && !sender && !ownerReply);
        void (^unlock)(void) = ^{ [panel unlock:panel.unlock]; };
        Choose(panel, unlock);
        OwnerResult(NO);
        CHECK(!panel.finished && panel.unlock.enabled && gAccessFD < 0);
        Choose(panel, unlock);
        OwnerResult(YES);
        CHECK(panel.finished && ValidLockFile(gAccessFD));
    }), method_getTypeEncoding(back)));
    PresentBrowserLock();
    CHECK(!gLocked && !NSApp.active && ValidLockFile(gAccessFD) && gShellListenFd >= 0 && gAgentProxyListenFd >= 0);
    profile[@"uuid"] = third->_profileUUID;
    Choose(third->_window, ^{ [third handoff:nil]; });
    CHECK(third->_handoff && handoffPage.window == third->_handoff);
    RetireWindow(third);
    profile[@"uuid"] = uuid;
    CHECK(third->_retired && !third->_handoff && !finishingSheet && !handoffPage.window && !BNKView(tab));
    gSecurity = [[TestSecurityPanel alloc] initForWindow:ui];
    Choose(gSecurity, change);
    OwnerResult(YES);
    CHECK(gAccessFD < 0 && ![NSFileManager.defaultManager fileExistsAtPath:gAccessPath]);
    [gSecurity done:nil];
    puts("Mac lock: simulated owner decisions, stale replies, sleep, request cancellation, agent revocation and unlock passed.");
}
