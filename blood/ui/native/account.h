// Blood owns the OAuth state machine and constructs the two wire requests.
// These are person-only platform adapters. No URL handler, WebKit script,
// shell operation or agent tool can submit account events.
#import <AuthenticationServices/AuthenticationServices.h>
#import <Security/SecTask.h>

uint64_t crab_ui_bundled(void) {
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        return [bundle.bundleURL.pathExtension isEqual:@"app"] && [bundle.infoDictionary[@"CFBundlePackageType"] isEqual:@"APPL"];
    }
}

uint64_t crab_ui_google_client(void *out, size_t capacity) {
    @autoreleasepool {
        id client = NSBundle.mainBundle.infoDictionary[@"GIDClientID"];
        if (![client isKindOfClass:NSString.class] || !out || [client length] > capacity) return 0;
        NSData *value = [client dataUsingEncoding:NSASCIIStringEncoding];
        if (value.length > capacity) return 0;
        [value getBytes:out length:value.length];
        return value.length;
    }
}

uint64_t crab_ui_sha256(const void *bytes, size_t length, void *out, size_t capacity) {
    if (!bytes || !out || length > UINT32_MAX || capacity != CC_SHA256_DIGEST_LENGTH) return 0;
    return CC_SHA256(bytes, (CC_LONG)length, out) ? CC_SHA256_DIGEST_LENGTH : 0;
}

static NSDictionary *RegularProfile(CrabWindowController *ui) {
    if (!ui || ui->_retired || !gSupportPath.length) return nil;
    NSDictionary *profile = ProfileForId(ui->_space[@"profileId"]);
    if (![profile[@"uuid"] length] || [profile[@"isIncognito"] boolValue] || [profile[@"isAgent"] boolValue]) return nil;
    return profile;
}

static NSString *ProfileAccountScope(NSDictionary *profile) {
    if (!profile || !gSupportPath.length || ![profile[@"uuid"] length]) return nil;
    // The default profile ID can repeat across independent support folders.
    NSString *path = [NSURL fileURLWithPath:gSupportPath isDirectory:YES].URLByResolvingSymlinksInPath.path;
    return AuditHexDigest([NSJSONSerialization dataWithJSONObject:@[path,profile[@"id"],profile[@"uuid"]] options:0 error:nil]);
}

static NSString *AccountScope(CrabWindowController *ui) {
    return ProfileAccountScope(RegularProfile(ui));
}

// Serialize link, unlink and profile deletion, including work completing
// after a panel closes. Only an explicit person action enters Keychain.
static NSUInteger gLinkRevision;
static void ProfileKeychain(NSString *scope, NSString *operation, NSDictionary *identity, void (^done)(NSDictionary *)) {
    if ([operation isEqual:@"preview_secret_set"] || [operation isEqual:@"preview_secret_delete"]) gLinkRevision++;
    NSMutableDictionary *args = [@{@"service":@"com.crabscape.profile-google.v1", @"account":scope} mutableCopy];
    if (identity) {
        NSData *value = [NSJSONSerialization dataWithJSONObject:identity options:0 error:nil];
        args[@"value"] = [[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding];
        args[@"createOnly"] = @YES;
    }
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.crabscape.profile-keychain",DISPATCH_QUEUE_SERIAL); });
    dispatch_async(queue, ^{
        NSDictionary *result = SecretCall(operation,args);
        dispatch_async(dispatch_get_main_queue(), ^{ done(result); });
    });
}

// A fresh short-lived session for each fixed Google endpoint. Refuse
// redirects before the POST body or bearer could be forwarded elsewhere.
@interface CrabGoogleRequest : NSObject <NSURLSessionDataDelegate>
@property(nonatomic,strong) NSURLSession *session;
@property(nonatomic,strong) NSMutableData *body;
@property(nonatomic,copy) void (^completion)(NSString *);
- (void)start:(NSString *)op payload:(NSString *)payload done:(void (^)(NSString *))done;
- (void)cancel;
@end

@implementation CrabGoogleRequest
- (void)start:(NSString *)op payload:(NSString *)payload done:(void (^)(NSString *))done {
    BOOL exchange = [op isEqual:@"exchange"];
    if (!payload.length || (!exchange && ![op isEqual:@"identify"])) { done(nil); return; }
    NSURL *url = [NSURL URLWithString:exchange ? @"https://oauth2.googleapis.com/token" : @"https://openidconnect.googleapis.com/v1/userinfo"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (exchange) {
        request.HTTPMethod = @"POST";
        request.HTTPBody = [payload dataUsingEncoding:NSUTF8StringEncoding];
        [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    } else {
        [request setValue:[@"Bearer " stringByAppendingString:payload] forHTTPHeaderField:@"Authorization"];
    }
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCache = nil;
    config.URLCredentialStorage = nil;
    config.HTTPCookieStorage = nil;
    config.HTTPShouldSetCookies = NO;
    config.timeoutIntervalForResource = 30;
    config.timeoutIntervalForRequest = 15;
    self.completion = done;
    self.session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:NSOperationQueue.mainQueue];
    [[self.session dataTaskWithRequest:request] resume];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completion {
    completion(nil);
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
        completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))complete {
    BOOL tls = [challenge.protectionSpace.authenticationMethod isEqual:NSURLAuthenticationMethodServerTrust];
    complete(tls ? NSURLSessionAuthChallengePerformDefaultHandling : NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response
        completionHandler:(void (^)(NSURLSessionResponseDisposition))completion {
    BOOL ok = self.completion && [response isKindOfClass:NSHTTPURLResponse.class] &&
        [(NSHTTPURLResponse *)response statusCode] == 200 && [response.URL isEqual:task.originalRequest.URL] &&
        [response.MIMEType.lowercaseString isEqual:@"application/json"] && response.expectedContentLength <= 65536;
    if (ok) self.body = [NSMutableData data];
    completion(ok ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (!self.body || data.length > 65536 - self.body.length) {
        self.body = nil;
        [task cancel];
    } else [self.body appendData:data];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    void (^done)(NSString *) = self.completion;
    NSString *text = !error && self.body.length ? [[NSString alloc] initWithData:self.body encoding:NSUTF8StringEncoding] : nil;
    [self cancel];
    if (done) done(text);
}
- (void)cancel {
    self.completion = nil;
    self.body = nil;
    [self.session invalidateAndCancel];
    self.session = nil;
}
@end

static BOOL gGoogleConfigured;
static NSData *gAccountEvent;
@class CrabAccount;
static __weak CrabAccount *gAccount;

// The delete confirmation authorizes checking the presence of this one
// item. Only Account & Security can read its value or remove the link.
static void CheckProfileLinkBeforeDeletion(CrabWindowController *ui, InteractionCheck unchanged) {
    NSString *scope = AccountScope(ui);
    if (!scope || !BrowserWindowReady(ui)) return;
    NSUInteger input = gInputRevision, intent = ui->_captureIntent, links = gLinkRevision;
    ProfileKeychain(scope, @"preview_secret_list", nil, ^(NSDictionary *result) {
        if (!BrowserWindowReady(ui) || input != gInputRevision || intent != ui->_captureIntent ||
            links != gLinkRevision || ![scope isEqual:AccountScope(ui)]) return;
        if (gAccount) { PanelNotice(ui->_window, @"Finish reviewing Account & Security first."); return; }
        if (result[@"error"] || ![result[@"accounts"] isKindOfClass:NSArray.class]) {
            PanelNotice(ui->_window, @"Couldn’t check this profile’s Google link. Check Keychain access before deleting the profile.");
            return;
        }
        if ([result[@"accounts"] count]) {
            PanelNotice(ui->_window, @"Unlink this profile’s Google account in Account & Security before deleting the profile.");
            return;
        }
        if (unchanged()) [ui deleteConfirmedProfile];
    });
}

typedef NS_ENUM(NSInteger, AccountAction) { AccountBusy, AccountLoad, AccountBegin, AccountReview, AccountRemove, AccountConfirm };

@interface CrabAccount : NSObject <ASWebAuthenticationPresentationContextProviding>
@property(nonatomic,weak) CrabWindowController *owner;
@property(nonatomic,strong) NSTextField *title, *status;
@property(nonatomic,strong) NSButton *action, *cancelButton;
@property(nonatomic,copy) NSString *scope, *attempt;
@property(nonatomic,strong) NSDictionary *identity;
@property(nonatomic,strong) ASWebAuthenticationSession *browser;
@property(nonatomic,strong) CrabGoogleRequest *request;
@property(nonatomic,strong) NSTimer *timeout;
@property(nonatomic) NSTimeInterval deadline;
@property(nonatomic) NSUInteger beginInput;
- (NSArray *)viewsFor:(CrabWindowController *)ui;
- (void)receive:(NSDictionary *)reply;
- (void)close;
@end

@implementation CrabAccount
- (BOOL)current {
    return !gLocked && !gClosed && gAccount == self && [_scope isEqual:AccountScope(_owner)];
}
- (BOOL)chosen {
    return self.current && ChosenWindow(self.action.window);
}
- (void)display:(NSString *)message action:(AccountAction)act {
    _status.stringValue = message;
    _status.toolTip = message;
    _action.tag = act;
    _action.title = @[@"Please Wait", @"Check Google Link", @"Link Google Account…", @"Link Account", @"Unlink…", @"Unlink Account"][act];
    _action.hidden = act == AccountBusy;
    _cancelButton.hidden = !_attempt && act != AccountReview && act != AccountConfirm;
}
- (void)showAccount {
    if (_identity) [self display:[NSString stringWithFormat:@"Linked on this Mac: %@", _identity[@"email"]] action:AccountRemove];
    else if (!gGoogleConfigured) [self display:@"Google linking needs a registered client ID. Website sign-in is separate." action:AccountBusy];
    else [self display:@"Verify your email with Google and link it on this Mac. This won’t sign you into websites." action:AccountBegin];
}
- (NSArray *)viewsFor:(CrabWindowController *)ui {
    gAccount = self;
    _owner = ui;
    _scope = AccountScope(ui);
    NSString *name = ProfileDisplayName(ProfileForId(ui->_space[@"profileId"]));
    _title = SetupLabel([NSString stringWithFormat:@"Google account · %@",SingleLineLabel(name,32)],YES);
    _status = SetupLabel(@"",NO);
    _status.lineBreakMode = NSLineBreakByWordWrapping;
    [_status.heightAnchor constraintGreaterThanOrEqualToConstant:36].active = YES;
    _action = [NSButton buttonWithTitle:@"Link Google Account…" target:self action:@selector(act:)];
    _cancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    // Legacy Mac keychains can ask for authorization even on a read. A
    // person chooses this operation separately from opening browser settings.
    if (_scope) [self display:gGoogleConfigured
        ? @"Check Keychain to manage this profile’s Google account. Website sign-ins stay separate."
        : @"Linking needs a Google client ID. You can still check or remove an existing link on this Mac." action:AccountLoad];
    else [self display:@"Choose a regular profile to link a Google account." action:AccountBusy];
    return @[_title, _status, SetupRow(@[_action,_cancelButton,[NSView new]])];
}
- (void)readAccount {
    [self display:@"Checking this profile’s Keychain entry…" action:AccountBusy];
    ProfileKeychain(_scope, @"preview_secret_get", nil, ^(NSDictionary *result) {
        if (!self.current) return;
        if ([result[@"code"] isEqual:@"not_found"]) {
            self.identity = nil;
            [self showAccount];
            return;
        }
        NSData *bytes = [result[@"value"] dataUsingEncoding:NSUTF8StringEncoding];
        id record = bytes.length && bytes.length <= 2048 ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
        if (![record isKindOfClass:NSDictionary.class] || !ConversationString(record,@"subject").length ||
            !ConversationString(record,@"email").length || ![SingleLineLabel(record[@"email"],254) isEqual:record[@"email"]]) {
            [self display:@"Can’t read the Google link. Check Keychain access and try again." action:AccountLoad];
            return;
        }
        self.identity = record;
        [self showAccount];
    });
}
- (void)post:(NSString *)operation payload:(NSString *)payload {
    if (!_attempt) return;
    gAccountEvent = [NSJSONSerialization dataWithJSONObject:@{@"kind":@"google", @"op":operation, @"profile":_scope,
        @"attempt":_attempt, @"payload":payload ?: @""} options:0 error:nil];
}
- (void)finish {
    _attempt = nil;
    _deadline = 0;
    [_timeout invalidate];
    _timeout = nil;
    [_browser cancel];
    _browser = nil;
    [_request cancel];
    _request = nil;
}
- (void)close {
    if (gAccount != self) return;
    [self post:@"cancel" payload:nil];
    [self finish];
    _identity = nil;
    gAccount = nil;
}
- (void)cancel:(id)sender {
    if (_attempt) [self post:@"cancel" payload:nil];
    [self finish];
    if (_action.tag == AccountReview) _identity = nil;
    [self showAccount];
}
- (void)expire {
    [self cancel:nil];
    [self display:@"Google sign-in expired. Try again." action:AccountBegin];
}
- (void)act:(NSButton *)sender {
    if (!self.chosen) return;
    // A tracking loop can delay an NSTimer. Never commit a reviewed
    // identity after the deadline even if the timer has not fired yet.
    if (_attempt && NSProcessInfo.processInfo.systemUptime >= _deadline) { [self expire]; return; }
    switch ((AccountAction)sender.tag) {
        case AccountBusy: return;
        case AccountLoad: [self readAccount]; return;
        case AccountBegin: {
            if (_attempt || !gGoogleConfigured || _identity) return;
            _attempt = NSUUID.UUID.UUIDString;
            _beginInput = gInputRevision;
            _deadline = NSProcessInfo.processInfo.systemUptime + 300;
            [self display:@"Waiting for Google in the system browser…" action:AccountBusy];
            [self post:@"begin" payload:nil];
            __weak CrabAccount *weak = self;
            _timeout = [NSTimer scheduledTimerWithTimeInterval:300 repeats:NO block:^(NSTimer *timer) {
                CrabAccount *account = weak;
                if (account.timeout != timer) return;
                [account expire];
            }];
            return;
        }
        case AccountRemove:
            [self display:[NSString stringWithFormat:@"Remove %@ from this profile? This leaves website sessions and your Google account unchanged.",_identity[@"email"]] action:AccountConfirm];
            return;
        case AccountReview:
        case AccountConfirm: {
            BOOL remove = sender.tag == AccountConfirm;
            if (!_identity || (!remove && !_attempt)) return;
            [self finish];
            [self display:remove ? @"Removing the link…" : @"Saving to Keychain…" action:AccountBusy];
            ProfileKeychain(_scope, remove ? @"preview_secret_delete" : @"preview_secret_set", remove ? nil : _identity, ^(NSDictionary *result) {
                if (!self.current) return;
                if (result[@"error"] || ![result[remove ? @"deleted" : @"stored"] boolValue]) {
                    self.identity = nil;
                    [self display:@"The Keychain change failed. Check access, then reload the account." action:AccountLoad];
                    return;
                }
                if (remove) self.identity = nil;
                [self showAccount];
            });
            return;
        }
    }
}
- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
    return self.status.window;
}
- (void)receive:(NSDictionary *)reply {
    if (!self.current || !_attempt || _action.tag != AccountBusy || ![_attempt isEqual:reply[@"attempt"]]) return;
    if (NSProcessInfo.processInfo.systemUptime >= _deadline) { [self expire]; return; }
    NSString *command = reply[@"account"], *payload = reply[@"payload"], *attempt = _attempt;
    if ([command isEqual:@"authorize"]) {
        if (!self.chosen || _beginInput != gInputRevision) { [self cancel:nil]; return; }
        NSURL *url = [NSURL URLWithString:payload];
        __weak CrabAccount *weak = self;
        ASWebAuthenticationSessionCompletionHandler completion = ^(NSURL *result, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                CrabAccount *account = weak;
                if (![account.attempt isEqual:attempt] || !account.current) return;
                account.browser = nil;
                if ([error.domain isEqual:ASWebAuthenticationSessionErrorDomain] && error.code == ASWebAuthenticationSessionErrorCodeCanceledLogin) {
                    [account cancel:nil];
                    return;
                }
                [account post:@"callback" payload:!error && result.absoluteString.length <= 8192 ? result.absoluteString : nil];
            });
        };
        ASWebAuthenticationSessionCallback *callback = [ASWebAuthenticationSessionCallback callbackWithCustomScheme:reply[@"scheme"]];
        _browser = [[ASWebAuthenticationSession alloc] initWithURL:url callback:callback completionHandler:completion];
        _browser.presentationContextProvider = self;
        _browser.prefersEphemeralWebBrowserSession = YES;
        if ([_browser start]) return;
    } else if ([command isEqual:@"exchange"] || [command isEqual:@"identify"]) {
        [self display:@"Verifying your Google account…" action:AccountBusy];
        _request = [CrabGoogleRequest new];
        __weak CrabAccount *weak = self;
        NSString *op = [command isEqual:@"exchange"] ? @"token" : @"identity";
        [_request start:command payload:payload done:^(NSString *text) {
            CrabAccount *account = weak;
            if (![account.attempt isEqual:attempt] || !account.current) return;
            account.request = nil;
            [account post:op payload:text];
        }];
        return;
    } else if ([command isEqual:@"review"]) {
        // Keep the five-minute deadline through confirmation. Sleep, lock
        // or closing this panel discards the unconfirmed identity.
        _identity = @{@"subject":reply[@"subject"],@"email":reply[@"email"]};
        [self display:[NSString stringWithFormat:@"Link %@ to this profile? Only your Google ID and verified email are saved in Keychain.",_identity[@"email"]] action:AccountReview];
        return;
    }
    [self post:@"cancel" payload:nil];
    [self finish];
    [self display:@"Couldn’t verify the Google account. Check your connection and client configuration, then try again." action:AccountBegin];
}
@end

// Browser-wide passkey access is a managed entitlement. Avoid requesting
// permission or enumerating credentials simply to show the status.
static BOOL BrowserPasskeyEntitlement(void) {
    SecTaskRef task = SecTaskCreateFromSelf(NULL);
    if (!task) return NO;
    CFTypeRef value = SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.developer.web-browser.public-key-credential"), NULL);
    CFRelease(task);
    BOOL enabled = value && CFEqual(value, kCFBooleanTrue);
    if (value) CFRelease(value);
    return enabled;
}

static void DescribePasskeys(NSTextField *label, NSButton *allow) {
    allow.hidden = YES;
    if (!BrowserPasskeyEntitlement()) {
        label.stringValue = @"Apple hasn’t enabled browser-wide passkeys for this build. For sites that need them, choose View → Open Site in Default Browser.";
        return;
    }
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260200
    if (@available(macOS 26.2, *)) {
        if (![ASAuthorizationWebBrowserPublicKeyCredentialManager isDeviceConfiguredForPasskeys]) {
            label.stringValue = @"Set up passkeys on this Mac in System Settings. Website support also depends on WebKit.";
            return;
        }
    }
#endif
    ASAuthorizationWebBrowserPublicKeyCredentialManager *manager = [ASAuthorizationWebBrowserPublicKeyCredentialManager new];
    switch (manager.authorizationStateForPlatformCredentials) {
        case ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationStateAuthorized:
            label.stringValue = @"macOS allows passkey access. Availability on individual sites depends on WebKit.";
            break;
        case ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationStateDenied:
            label.stringValue = @"macOS denied passkey access. Check System Settings or use your default browser.";
            break;
        case ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationStateNotDetermined:
            label.stringValue = @"Ask macOS to allow access to passkeys for supported websites.";
            allow.hidden = NO;
            break;
    }
}

// Send only the HTTPS origin. Redirect parameters, URL credentials,
// private windows, browser cookies, and OAuth callbacks stay in their host.
static NSURL *WebsiteOrigin(NSURL *url) {
    if (![url.scheme.lowercaseString isEqual:@"https"] || !url.host.length || url.user || url.password) return nil;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    parts.path = @"/";
    parts.query = nil;
    parts.fragment = nil;
    return parts.URL;
}

uint64_t crab_ui_check_site_home(const void *input, size_t length, void *out, size_t capacity) {
    @autoreleasepool {
        NSURL *home = WebsiteOrigin([NSURL URLWithString:Text(input,length)]);
        NSData *data = [home.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
        if (!data || data.length > capacity) return 0;
        [data getBytes:out length:data.length];
        return data.length;
    }
}

static NSURL *SiteHome(CrabWindowController *ui) {
    if (gLocked || !RegularProfile(ui) || !ui->_activeTab) return nil;
    WKWebView *web = gViews[ui->_activeTab];
    return web.loading ? nil : WebsiteOrigin(web.URL);
}

@implementation CrabWindowController (WebsiteAuthentication)
- (void)openSiteExternally:(id)sender {
    NSURL *home = SiteHome(self);
    if (!home || !BrowserWindowReady(self)) return;
    NSString *tid = _activeTab, *scope = AccountScope(self);
    NSNumber *document = gTabDocumentVersions[tid];
    WKWebView *web = gViews[tid];
    NSAlert *sheet = [NSAlert new];
    sheet.messageText = @"Open this site in your default browser?";
    sheet.informativeText = [NSString stringWithFormat:@"%@\n\nOnly the site’s home address will open. Sign in there if the provider requires a different browser. Your session and cookies stay in that browser.",home.absoluteString];
    [sheet addButtonWithTitle:@"Cancel"].keyEquivalent = @"\e";
    [sheet addButtonWithTitle:@"Open Site"];
    [sheet beginSheetModalForWindow:_window completionHandler:^(NSModalResponse result) {
        if (result != NSAlertSecondButtonReturn) return;
        AfterSheet(self, self->_window, sheet.window, ^{
            if (!BrowserWindowReady(self) || ![scope isEqual:AccountScope(self)] || ![tid isEqual:self->_activeTab] ||
                web != gViews[tid] || ![document isEqual:gTabDocumentVersions[tid]] || ![home isEqual:SiteHome(self)]) return;
            if (![NSWorkspace.sharedWorkspace openURL:home]) PanelNotice(self->_window, @"Couldn’t open this site. Check the default browser in System Settings.");
        });
    }];
}
@end
