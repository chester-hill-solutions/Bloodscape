// The real policy and account panels run offscreen. Substitute the OS
// prompts, Google responses, window-server signals and Keychain boundary.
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

@implementation TestGoogleBrowser
- (instancetype)initWithURL:(NSURL *)url callback:(ASWebAuthenticationSessionCallback *)callback
        completionHandler:(ASWebAuthenticationSessionCompletionHandler)completion {
    self = [super initWithURL:url callback:callback completionHandler:completion];
    CHECK([self isKindOfClass:TestGoogleBrowser.class]);
    _authorizationURL = url;
    _expectedCallback = callback;
    _finishLogin = [completion copy];
    return self;
}
- (BOOL)start {
    CHECK(!self.started && self.presentationContextProvider == gAccount && self.prefersEphemeralWebBrowserSession);
    CHECK(chosenWindow == gSecurity && [gAccount presentationAnchorForWebAuthenticationSession:self] == chosenWindow);
    self.started = YES;
    return YES;
}
- (void)cancel { self.finishLogin = nil; }
@end

static NSDictionary *GoogleFields(NSString *form) {
    NSURLComponents *parts = [NSURLComponents new];
    parts.percentEncodedQuery = [form stringByReplacingOccurrencesOfString:@"+" withString:@"%20"];
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in parts.queryItems) {
        CHECK(item.value && !fields[item.name]);
        fields[item.name] = item.value;
    }
    return fields;
}

static NSString * const googleClient = @"123-example.apps.googleusercontent.com";
static NSString * const googleRedirect = @"com.googleusercontent.apps.123-example:/oauth2redirect";

// Every request in the account session terminates here, including unexpected
// ones. Keep the real URLSession delegate, response checks and cancellation.
@interface TestGoogleProtocol : NSURLProtocol
@end
@implementation TestGoogleProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { (void)request; return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)stopLoading {}
- (void)startLoading {
    NSURLRequest *request = self.request;
    CHECK([[request valueForHTTPHeaderField:@"Accept"] isEqual:@"application/json"]);
    CHECK(![request valueForHTTPHeaderField:@"Cookie"]);
    NSString *auth = [request valueForHTTPHeaderField:@"Authorization"];
    NSDictionary *result;
    if ([request.URL.absoluteString isEqual:@"https://oauth2.googleapis.com/token"]) {
        CHECK([request.HTTPMethod isEqual:@"POST"] && !auth);
        CHECK([[request valueForHTTPHeaderField:@"Content-Type"] isEqual:@"application/x-www-form-urlencoded"]);
        NSData *bytes = request.HTTPBody;
        if (!bytes) {
            NSInputStream *stream = request.HTTPBodyStream;
            [stream open];
            NSMutableData *body = [NSMutableData data];
            uint8_t buf[512];
            NSInteger n;
            while ((n = [stream read:buf maxLength:sizeof(buf)]) > 0) [body appendBytes:buf length:n];
            [stream close];
            CHECK(!n && body.length);
            bytes = body;
        }
        NSDictionary *form = GoogleFields([[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding]);
        CHECK(form.count == 5 && [form[@"client_id"] isEqual:googleClient] && [form[@"redirect_uri"] isEqual:googleRedirect]);
        CHECK([form[@"grant_type"] isEqual:@"authorization_code"] && [form[@"code_verifier"] length] == 43);
        CHECK([form[@"code"] isEqual:@"test+&/"] || [form[@"code"] isEqual:@"unverified"]);
        result = @{@"access_token":[form[@"code"] isEqual:@"unverified"] ? @"unverified" : @"fixture",
            @"token_type":@"Bearer", @"refresh_token":@"discard"};
    } else {
        CHECK([request.URL.absoluteString isEqual:@"https://openidconnect.googleapis.com/v1/userinfo"]);
        CHECK([request.HTTPMethod isEqual:@"GET"] && !request.HTTPBody && !request.HTTPBodyStream);
        CHECK([auth isEqual:@"Bearer fixture"] || [auth isEqual:@"Bearer unverified"]);
        result = @{@"email":@"sample@example.test", @"sub":@"123", @"email_verified":@([auth isEqual:@"Bearer fixture"])};
    }
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:200
        HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type":@"application/json; charset=utf-8"}];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:Encoded(result)];
    [self.client URLProtocolDidFinishLoading:self];
}
@end

@implementation NSURLSession (TestGoogle)
+ (NSURLSession *)fixtureSessionWithConfiguration:(NSURLSessionConfiguration *)config
        delegate:(id<NSURLSessionDelegate>)delegate delegateQueue:(NSOperationQueue *)queue {
    CHECK([delegate isKindOfClass:CrabGoogleRequest.class] && queue == NSOperationQueue.mainQueue);
    CHECK(!config.HTTPCookieStorage && !config.HTTPShouldSetCookies && !config.URLCredentialStorage && !config.URLCache);
    config.protocolClasses = @[TestGoogleProtocol.class];
    return [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:queue];
}
@end

// Cross the same AppKit → Blood → AppKit boundary used by the window loop.
// This child has one in-flight request and produces one reply per event.
static NSDictionary *GoogleReply(NSTask *fixture, NSString *operation) {
    Until(^BOOL{ return gAccountEvent != nil; });
    CHECK((!gUiRequest || gLocked) && crab_ui_run() && !gAccountEvent);
    NSDictionary *event = PendingCommand(@"google");
    CHECK([event[@"op"] isEqual:operation] && [event[@"profile"] isEqual:expectedAccount]);
    CHECK([event[@"attempt"] length] && ([operation isEqual:@"cancel"] || [event[@"attempt"] isEqual:gAccount.attempt]));
    SendLine(fixture.standardInput, event);
    NSDictionary *reply = ReceiveLine(fixture.standardOutput, [NSMutableData data], NULL);
    CHECK([reply[@"account"] isEqual:@"ignored"] || [reply[@"attempt"] isEqual:event[@"attempt"]]);
    return reply;
}

static void TestGooglePresentation(CrabAccount *account, NSTask *fixture) {
    ASWebAuthenticationSessionCompletionHandler late = nil;
    for (NSUInteger step = 0; step < 4; step++) {
        AccountClick(account, AccountBegin);
        NSDictionary *reply = GoogleReply(fixture, @"begin");
        if (step == 1) ResignApplication();
        Choose(step == 0 ? WindowWithID(@"two")->_window : gSecurity, ^{ CompleteCommand(reply); });
        if (step < 2) CHECK(!account.browser && !account.attempt);
        else {
            CHECK(account.browser.started && account.attempt);
            if (step == 2) {
                late = account.browser.finishLogin;
                [account cancel:nil];
            } else {
                // A completion from the cancelled presentation can arrive
                // after the person has begun another sign-in.
                late([NSURL URLWithString:googleRedirect], nil);
                __block BOOL delivered = NO;
                dispatch_async(dispatch_get_main_queue(), ^{ delivered = YES; });
                Until(^BOOL{ return delivered; });
                CHECK(!gAccountEvent && account.browser.finishLogin);
                account.browser.finishLogin(nil, [NSError errorWithDomain:ASWebAuthenticationSessionErrorDomain
                    code:ASWebAuthenticationSessionErrorCodeCanceledLogin userInfo:nil]);
            }
        }
        NSDictionary *cancelled = GoogleReply(fixture, @"cancel");
        CHECK([cancelled[@"account"] isEqual:@"cancelled"] && account.action.tag == AccountBegin && !account.identity);
        CompleteCommand(cancelled);
    }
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
    // Even a hidden space in the profile can own something unsaved.
    NSMutableDictionary *other = [ui makeEmptySpaceForProfile:profile title:@"Writing"];
    RefreshProfileMenus();
    SwitchToSpace(ui,other);
    NewBrowserTab(ui,nil,NO);
    NSString *tab = ui->_activeTab;
    CrabWebView *page = ActiveBrowserPage(ui);
    page.addressDraft = @"an unfinished search";
    SwitchToSpace(ui,space);
    Choose(ui->_window, ^{ [ui handleProfileMenuTag:1006]; });
    CHECK(!confirmation && !linkLookups && [ui->_window.subtitle containsString:@"unfinished"]);
    CHECK(![ui->_window.subtitle containsString:@"search"] && !page.window);
    page.addressDraft = nil;
    review();
    gChatDrafts[tab] = @"a new unsent question";
    FinishPicker(ui->_window,ui->_window);
    CHECK(!linkLookups && ProfileForId(@"removable") == profile && gViews[tab] == page);
    CHECK([gChatDrafts[tab] isEqual:@"a new unsent question"]);
    [gChatDrafts removeObjectForKey:tab];
    review();
    [other[@"tabs"] addObject:BlankTab(@"about:blank")];
    FinishPicker(ui->_window,ui->_window);
    CHECK(!linkLookups && ProfileForId(@"removable") == profile && [ui->_window.subtitle containsString:@"changed"]);
    [other[@"tabs"] removeLastObject];
    review();
    AnswerPicker(WindowWithID(@"two")->_window, NSAlertSecondButtonReturn);
    CHECK(!linkLookups && ProfileForId(@"removable") == profile);
    review();
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    ResignApplication();
    // A second read on the same serial queue completes after the first
    // callback has run. Refocusing must not replay the old deletion.
    void (^finishLookup)(void) = ^{
        __block BOOL returned = NO;
        ProfileKeychain(expectedAccount, @"preview_secret_get", nil, ^(NSDictionary *result) {
            CHECK([result[@"code"] isEqual:@"not_found"]);
            returned = YES;
        });
        Choose(ui->_window, ^{ Until(^BOOL{ return returned; }); });
    };
    finishLookup();
    CHECK(linkLookups == 1 && ProfileForId(@"removable") == profile && ui->_space == space);
    review();
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    // A parked draft can appear while the Keychain lookup is in flight,
    // without a foreground interaction or a change of application.
    page.setupQuestion = @"question while checking";
    finishLookup();
    CHECK(linkLookups == 2 && ProfileForId(@"removable") == profile && [ui->_window.subtitle containsString:@"unfinished"]);
    CHECK([SetupQuestion(ui,tab) isEqual:page.setupQuestion]);
    page.setupQuestion = nil;
    review();
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    profile[@"name"] = @"Renamed during lookup";
    finishLookup();
    CHECK(linkLookups == 3 && ProfileForId(@"removable") == profile && [ui->_window.subtitle containsString:@"changed"]);
    profile[@"name"] = @"Temporary";
    review();
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    Choose(ui->_window, ^{ Until(^BOOL{ return !ProfileForId(@"removable"); }); });
    CHECK(linkLookups == 4 && ui->_space == initial && !gViews[tab]);
    // Private profiles have no account lookup, but still require the
    // exact same work check at confirmation.
    Choose(ui->_window, ^{ [ui handleProfileMenuTag:1003]; });
    NSString *privateID = ui->_space[@"profileId"];
    CHECK(ActiveProfileIncognito(ui) && !ui->_tabs.count);
    NewBrowserTab(ui,nil,NO);
    CrabWebView *privatePage = ActiveBrowserPage(ui);
    Choose(ui->_window, ^{ [ui handleProfileMenuTag:1006]; });
    CHECK(confirmation && ![confirmation.informativeText containsString:@"Keychain"]);
    privatePage.setupQuestion = @"private review";
    FinishPicker(ui->_window,ui->_window);
    CHECK(ActiveProfileIncognito(ui) && ActiveBrowserPage(ui) == privatePage && linkLookups == 4);
    CHECK([ui->_window.subtitle containsString:@"unfinished"] && ![ui->_window.subtitle containsString:@"private review"]);
    privatePage.setupQuestion = nil;
    Choose(ui->_window, ^{ [ui handleProfileMenuTag:1006]; });
    FinishPicker(ui->_window,ui->_window);
    CHECK(!ProfileForId(privateID) && linkLookups == 4 && ui->_space == initial);
    linkLookups = 0;
    linkReply = nil;
    puts("Profile deletion: private and hidden drafts, changed tabs, wrong window, late Keychain reply and explicit confirmation passed.");
}

static void ReviewGoogle(CrabAccount *account, NSTask *fixture, BOOL verified) {
    AccountClick(account, AccountBegin);
    NSDictionary *reply = GoogleReply(fixture, @"begin");
    [account receive:@{@"account":@"review", @"attempt":@"old"}];
    CHECK(!account.identity && account.action.tag == AccountBusy);
    Choose(gSecurity, ^{ CompleteCommand(reply); });
    TestGoogleBrowser *browser = account.browser;
    CHECK(browser.started && [browser.authorizationURL.absoluteString hasPrefix:@"https://accounts.google.com/o/oauth2/v2/auth?"]);
    NSDictionary *fields = GoogleFields(browser.authorizationURL.query);
    CHECK([fields[@"client_id"] isEqual:googleClient] && [fields[@"redirect_uri"] isEqual:googleRedirect]);
    CHECK([fields[@"scope"] isEqual:@"openid email"] && [fields[@"response_type"] isEqual:@"code"]);
    CHECK([fields[@"code_challenge_method"] isEqual:@"S256"] && [fields[@"code_challenge"] length] == 43);
    CHECK([fields[@"state"] length] == 43 && !fields[@"code_verifier"] && !fields[@"client_secret"]);
    NSString *code = verified ? @"test%2B%26%2F" : @"unverified";
    NSURL *callback = [NSURL URLWithString:[NSString stringWithFormat:@"%@?state=%@&code=%@",googleRedirect,fields[@"state"],code]];
    CHECK([browser.expectedCallback matchesURL:callback]);
    browser.finishLogin(callback, nil);
    for (NSString *op in @[@"callback", @"token", @"identity"]) {
        NSDictionary *next = GoogleReply(fixture, op);
        if ([op isEqual:@"identity"]) CHECK([next[@"account"] isEqual:verified ? @"review" : @"failed"]);
        CompleteCommand(next);
    }
    CHECK(!account.request && !account.browser && !savedLink && !NSApp.active);
    if (verified) {
        CHECK(account.action.tag == AccountReview && [account.status.stringValue containsString:@"sample@example.test"]);
    } else {
        CHECK(account.action.tag == AccountBegin && !account.identity && !account.attempt);
        CompleteCommand(GoogleReply(fixture, @"cancel"));
    }
}

static void TestAccount(CrabWindowController *ui, NSTask *fixture) {
    CrabAccount *account = gSecurity.account;
    expectedAccount = AccountScope(ui);
    CHECK(expectedAccount.length && account.current && account.action.tag == AccountLoad);
    [account act:account.action];
    CHECK(account.action.tag == AccountLoad && !gAccountEvent);
    AccountClick(account, AccountLoad);
    Until(^BOOL{ return account.action.tag == AccountBegin; });
    TestGooglePresentation(account, fixture);
    ReviewGoogle(account, fixture, NO);

    ReviewGoogle(account, fixture, YES);
    Choose(WindowWithID(@"two")->_window, ^{ [account act:account.action]; });
    CHECK(!gLinkRevision && account.action.tag == AccountReview);
    [account cancel:nil];
    CHECK(!account.identity && !account.attempt && gAccountEvent && !gLinkRevision);
    CompleteCommand(GoogleReply(fixture, @"cancel"));
    ReviewGoogle(account, fixture, YES);
    account.deadline = 0;
    AccountClick(account, AccountReview);
    CHECK(!account.identity && !account.attempt && gAccountEvent && !gLinkRevision);
    CompleteCommand(GoogleReply(fixture, @"cancel"));
    ReviewGoogle(account, fixture, YES);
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
    puts("Google review: Blood OAuth, simulated provider, unverified email, cancellation, expiry, link, reload and unlink passed.");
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
    NSTask *fixture = [NSTask new];
    fixture.executableURL = [NSURL fileURLWithPath:@"fixture"];
    fixture.arguments = @[@"google"];
    NSMutableDictionary *environment = NSProcessInfo.processInfo.environment.mutableCopy;
    environment[@"CRAB_GOOGLE_CLIENT_ID"] = googleClient;
    fixture.environment = environment;
    fixture.standardInput = [NSPipe pipe];
    fixture.standardOutput = [NSPipe pipe];
    CHECK([fixture launchAndReturnError:nil]);
    TestAccount(ui, fixture);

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
    ReviewGoogle(gSecurity.account, fixture, YES);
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
    CHECK(gAccountEvent && gUiRequest && [gCooperation[@"agentEpoch"] unsignedIntegerValue] == 1);
    CompleteCommand(GoogleReply(fixture, @"cancel"));
    [[fixture.standardInput fileHandleForWriting] closeFile];
    Until(^BOOL{ return !fixture.running; });
    CHECK(!fixture.terminationStatus);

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
