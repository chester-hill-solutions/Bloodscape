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

static NSWindow *chosenWindow;
static void Choose(NSWindow *window, void (^perform)(void)) {
    chosenWindow = window;
    AsFrontmost(perform);
    chosenWindow = nil;
}

@interface TestSecurityPanel : CrabSecurityPanel
@end
@implementation TestSecurityPanel
- (BOOL)isKeyWindow { return chosenWindow == self; }
- (NSWindow *)sheetParent { return self == gSecurity ? self.owner->_window : nil; }
@end

static void AccountClick(CrabAccount *account, AccountAction action) {
    CHECK(account.action.tag == action && !account.action.hidden);
    Choose(account.action.window, ^{ [account act:account.action]; });
}

// Blood independently exercises the OAuth exchange. Feed only the final
// verified identity to the native review, without launching a browser.
static void ReviewGoogle(CrabAccount *account) {
    AccountClick(account, AccountBegin);
    NSDictionary *event = [NSJSONSerialization JSONObjectWithData:gAccountEvent options:0 error:nil];
    CHECK([event[@"op"] isEqual:@"begin"] && [event[@"profile"] isEqual:expectedAccount]);
    CHECK([event[@"attempt"] isEqual:account.attempt] && account.attempt.length);
    gAccountEvent = nil;
    [account receive:@{@"account":@"review", @"attempt":@"old"}];
    CHECK(!account.identity && account.action.tag == AccountBusy);
    [account receive:@{@"account":@"review", @"attempt":account.attempt,
        @"email":@"sample@example.test", @"subject":@"123"}];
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

    Method key = class_getInstanceMethod(NSApplication.class, @selector(keyWindow));
    CHECK(class_addMethod(CrabBrowserApplication.class, @selector(keyWindow),
        imp_implementationWithBlock(^NSWindow *(id app) { (void)app; return chosenWindow; }), method_getTypeEncoding(key)));
    OverrideWindow(@selector(endSheet:), ^(NSWindow *window, NSWindow *sheet) {
        CHECK(sheet == gSecurity && window == gSecurity.owner->_window);
    });
    CrabWindowController *ui = WindowWithID(@"one");
    NSMutableDictionary *profile = ProfileForId(@"sample");
    profile[@"uuid"] = NativeProfileUUID(profile[@"storageID"]);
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

    StartShellControlServer(gSupportPath);
    CHECK(gAgentProxyListenFd >= 0 && gShellListenFd >= 0);
    WKWebView *web = gViews[@"two"];
    __block BOOL denied = NO;
    [web.UIDelegate webView:web runJavaScriptConfirmPanelWithMessage:@"Cancel on lock"
        initiatedByFrame:(id)[TestFrame new] completionHandler:^(BOOL ok) { denied = !ok; }];
    CHECK(BNKPageRequests(@"two").count == 1);
    ui->_siteData = [[TestSitePanel alloc] initForWindow:ui];
    ReviewGoogle(gSecurity.account);
    [gApplicationDelegate lockForSleep:nil];
    CHECK(gLocked && !gSecurity && !gAccount && !ui->_siteData && gAccessFD < 0 && !savedLink);
    CHECK(gShellListenFd < 0 && gAgentProxyListenFd < 0 && !ShellMayEdit());
    CHECK(denied && !BNKPageRequests(@"two").count && !LiveAgentSessions(YES).count);
    NSDictionary *cancel = [NSJSONSerialization JSONObjectWithData:gAccountEvent options:0 error:nil];
    CHECK([cancel[@"op"] isEqual:@"cancel"] && [gCooperation[@"agentEpoch"] unsignedIntegerValue] == 1);
    gAccountEvent = nil;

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
    gSecurity = [[TestSecurityPanel alloc] initForWindow:ui];
    Choose(gSecurity, change);
    OwnerResult(YES);
    CHECK(gAccessFD < 0 && ![NSFileManager.defaultManager fileExistsAtPath:gAccessPath]);
    [gSecurity done:nil];
    puts("Mac lock: simulated owner decisions, stale replies, sleep, request cancellation, agent revocation and unlock passed.");
}
