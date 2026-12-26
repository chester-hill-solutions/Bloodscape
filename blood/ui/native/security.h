// LocalAuthentication owns every password and biometric prompt. The app
// stores no PIN or biometric template. The lock file contains no credential.
#import <LocalAuthentication/LocalAuthentication.h>

static int gAccessFD = -1;
static NSString *gAccessPath;
static NSSet<NSWindow *> *gLockSheets;
static NSMenu *gUnlockedMenu;
static BOOL gRestoreShell;
static BOOL gNeedsRevocation;
static LAContext *gOwnerCheck;

static BOOL ValidLockFile(int fd) {
    struct stat held, current;
    return fd >= 0 && !fstat(fd,&held) && S_ISREG(held.st_mode) && held.st_nlink == 1 &&
        held.st_uid == geteuid() && (held.st_mode & 0777) == 0600 && !held.st_size &&
        !lstat(gAccessPath.fileSystemRepresentation,&current) &&
        held.st_dev == current.st_dev && held.st_ino == current.st_ino;
}

static void DropBrowserAccess(void) {
    if (gAccessFD >= 0) close(gAccessFD);
    gAccessFD = -1;
}

static BOOL TakeBrowserAccess(BOOL create) {
    if (!gAccessPath.length || gAccessFD >= 0) return NO;
    // On restart the previous process may have died before ending sessions.
    // Do this after owner verification, before the unlocked lease is visible.
    if (!create && gNeedsRevocation) {
        gSupportPath = gAccessPath.stringByDeletingLastPathComponent;
        if (!SetAgentControl(NO, YES)) return NO;
        gNeedsRevocation = NO;
    }
    int flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | O_EXLOCK;
    int fd = open(gAccessPath.fileSystemRepresentation, flags | (create ? O_CREAT | O_EXCL : 0), 0600);
    if (!ValidLockFile(fd)) {
        if (fd >= 0) close(fd);
        return NO;
    }
    gAccessFD = fd;
    return YES;
}

static void CancelOwnerCheck(void) {
    [gOwnerCheck invalidate];
    gOwnerCheck = nil;
}

static NSString *OwnerMethod(void) {
    LAContext *context = [LAContext new];
    return [context canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:nil] &&
        context.biometryType == LABiometryTypeTouchID ? @"Touch ID or your Mac password" : @"your Mac password";
}

// A fresh context for each decision. Never retry a failed check with a
// weaker app-supplied prompt or accept a callback from a previous panel.
static void CheckOwner(NSWindow *window, NSString *reason, void (^reply)(BOOL, NSString *)) {
    if (!NSApp.active || NSApp.keyWindow != window || window.attachedSheet) {
        reply(NO, @"Choose this window and try again.");
        return;
    }
    CancelOwnerCheck();
    LAContext *context = [LAContext new];
    if (![context canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:nil]) {
        reply(NO, @"Mac authentication is unavailable. Check your login password in System Settings.");
        return;
    }
    gOwnerCheck = context;
    [context evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:reason reply:^(BOOL ok, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gOwnerCheck != context) return;
            CancelOwnerCheck();
            reply(ok && !error, error.code == LAErrorUserCancel ? @"Cancelled. No changes made." :
                @"Couldn’t verify your identity. Try again with your Mac password.");
        });
    }];
}

static NSStackView *SecurityStack(NSView *content, NSArray<NSView *> *views, CGFloat inset) {
    NSStackView *stack = [NSStackView stackViewWithViews:views];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];
    [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:inset].active = YES;
    [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-inset].active = YES;
    [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:inset].active = YES;
    for (NSView *v in views) [v.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
    return stack;
}

@interface CrabLockPanel : NSPanel
@property(nonatomic, strong) NSTextField *note;
@property(nonatomic, strong) NSButton *unlock;
@property(nonatomic) BOOL finished;
@end
@implementation CrabLockPanel
- (instancetype)init {
    self = [super initWithContentRect:NSMakeRect(0,0,418,175) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    if (!self) return nil;
    self.title = @"CrabScape";
    self.releasedWhenClosed = NO;
    self.hidesOnDeactivate = NO;
    self.level = NSNormalWindowLevel;
    NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"lock.fill" accessibilityDescription:nil]];
    icon.contentTintColor = NSColor.secondaryLabelColor;
    NSStackView *title = SetupRow(@[icon,SetupLabel(@"CrabScape is locked",YES)]);
    _note = SetupLabel([NSString stringWithFormat:@"Use %@ to open your browser windows.",OwnerMethod()],NO);
    [_note.heightAnchor constraintEqualToConstant:48].active = YES;
    _unlock = [NSButton buttonWithTitle:@"Unlock" target:self action:@selector(unlock:)];
    _unlock.keyEquivalent = @"\r";
    NSButton *quit = [NSButton buttonWithTitle:@"Quit" target:self action:@selector(quit:)];
    quit.keyEquivalent = @"\e";
    SecurityStack(self.contentView,@[title,_note,SetupRow(@[[NSView new],quit,_unlock])],24);
    return self;
}
- (void)unlock:(id)sender {
    if (gLockWindow != self || !_unlock.enabled || _finished || !gLocked) return;
    _unlock.enabled = NO;
    _note.stringValue = @"Waiting for macOS…";
    CheckOwner(self, @"unlock CrabScape on this Mac", ^(BOOL ok, NSString *message) {
        if (gLockWindow != self || !gLocked || self.finished) return;
        if (ok && TakeBrowserAccess(NO)) { self.finished = YES; return; }
        self.note.stringValue = ok ? @"Couldn’t open the browser lock. Check the support folder permissions." : message;
        self.unlock.enabled = YES;
    });
}
- (void)performClose:(id)sender { [self quit:sender]; }
- (void)quit:(id)sender {
    CancelOwnerCheck();
    NSDictionary *work = ClosingWork(nil,nil);
    if (work) {
        _note.stringValue = [work[@"downloads"] count] ? @"Wait for downloads to finish or unlock to manage them in Library." :
            @"Unlock to review unfinished work before quitting.";
        _unlock.enabled = YES;
        return;
    }
    if (!gWindows.count || FinishQuit()) _finished = YES;
    else {
        _note.stringValue = @"Couldn’t save your windows. Check free space, then try quitting again.";
        _unlock.enabled = YES;
    }
}
@end

static BOOL AwaitUnlock(void) {
    CrabLockPanel *panel = [CrabLockPanel new];
    gLockWindow = panel;
    [panel center];
    ShowWithoutActivation(panel);
    while (!panel.finished && !gClosed) DispatchQuietEvent();
    CancelOwnerCheck();
    [panel orderOut:nil];
    gLockWindow = nil;
    return !gClosed && ValidLockFile(gAccessFD);
}

static void InstallBrowserDelegate(void);
void crab_ui_end_access(void);

uint64_t crab_ui_begin_access(const void *path, size_t length, uint64_t required) {
    @autoreleasepool {
        gAccessPath = Text(path,length);
        if (!gAccessPath.length || !NSThread.isMainThread) return 0;
        if (!required) return 1;
        gNeedsRevocation = YES;
        StartQuietApplication();
        InstallBrowserDelegate();
        gLocked = YES;
        BOOL ok = AwaitUnlock();
        gLocked = NO;
        if (!ok) crab_ui_end_access();
        return ok;
    }
}

void crab_ui_end_access(void) {
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:gApplicationDelegate];
    CancelOwnerCheck();
    DropBrowserAccess();
    gAccessPath = nil;
}

static void LockWorkspace(void);
@interface CrabSecurityPanel : NSPanel
@property(nonatomic, weak) CrabWindowController *owner;
@property(nonatomic, strong) NSButton *protect, *lockNow;
@property(nonatomic, strong) NSTextField *note, *passkeys;
@property(nonatomic, strong) NSButton *allowPasskeys;
@property(nonatomic, strong) CrabAccount *account;
- (void)done:(id)sender;
@end
static CrabSecurityPanel *gSecurity;

static void CloseSecurityFor(CrabWindowController *ui) {
    if (gSecurity.owner == ui) [gSecurity done:nil];
}

static NSBox *SecurityDivider(void) {
    NSBox *line = [NSBox new];
    line.boxType = NSBoxSeparator;
    return line;
}

@implementation CrabSecurityPanel
- (instancetype)initForWindow:(CrabWindowController *)owner {
    self = [super initWithContentRect:NSMakeRect(0,0,528,458) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    if (!self) return nil;
    _owner = owner;
    self.title = @"Account & Security";
    self.releasedWhenClosed = NO;
    self.hidesOnDeactivate = NO;
    _protect = [NSButton checkboxWithTitle:@"Require Mac authentication" target:self action:@selector(changeLock:)];
    _lockNow = [NSButton buttonWithTitle:@"Lock Now" target:self action:@selector(lock:)];
    _note = SetupLabel(@"",NO);
    [_note.heightAnchor constraintEqualToConstant:38].active = YES;
    _account = [CrabAccount new];
    _passkeys = SetupLabel(@"",NO);
    [_passkeys.heightAnchor constraintGreaterThanOrEqualToConstant:50].active = YES;
    _allowPasskeys = [NSButton buttonWithTitle:@"Allow Passkeys…" target:self action:@selector(allowPasskeys:)];
    DescribePasskeys(_passkeys,_allowPasskeys);
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(done:)];
    done.keyEquivalent = @"\r";
    NSMutableArray *views = [NSMutableArray arrayWithObjects:SetupLabel(@"Browser lock",YES),
        SetupRow(@[_protect,[NSView new],_lockNow]),_note,SecurityDivider(),nil];
    [views addObjectsFromArray:[_account viewsFor:owner]];
    [views addObjectsFromArray:@[SecurityDivider(),SetupRow(@[SetupLabel(@"Website passkeys",YES),[NSView new],_allowPasskeys]),
        _passkeys,[NSView new],SetupRow(@[[NSView new],done])]];
    NSStackView *stack = SecurityStack(self.contentView,views,22);
    [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-22].active = YES;
    [self refresh];
    return self;
}
- (void)allowPasskeys:(id)sender {
    if (self != gSecurity || !ChosenWindow(self) || !BrowserPasskeyEntitlement()) return;
    _allowPasskeys.enabled = NO;
    ASAuthorizationWebBrowserPublicKeyCredentialManager *manager = [ASAuthorizationWebBrowserPublicKeyCredentialManager new];
    [manager requestAuthorizationForPublicKeyCredentials:^(ASAuthorizationWebBrowserPublicKeyCredentialManagerAuthorizationState state) {
        (void)state;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self != gSecurity || gLocked) return;
            self.allowPasskeys.enabled = YES;
            DescribePasskeys(self.passkeys,self.allowPasskeys);
        });
    }];
}
- (void)refresh {
    _protect.enabled = YES;
    _protect.state = gAccessFD >= 0 ? NSControlStateValueOn : NSControlStateValueOff;
    _lockNow.enabled = gAccessFD >= 0;
    _note.stringValue = [NSString stringWithFormat:@"Use %@ at launch and after sleep. Locking hides every window and ends agent sessions.",OwnerMethod()];
}
- (void)changeLock:(id)sender {
    if (self != gSecurity || gLocked || !self.sheetParent || !_protect.enabled) return;
    BOOL enable = gAccessFD < 0;
    _protect.state = enable ? NSControlStateValueOff : NSControlStateValueOn;
    _protect.enabled = _lockNow.enabled = NO;
    _note.stringValue = @"Waiting for macOS…";
    CheckOwner(self, enable ? @"turn on the CrabScape browser lock" : @"turn off the CrabScape browser lock",
        ^(BOOL ok, NSString *message) {
            if (self != gSecurity || gLocked || !self.sheetParent) return;
            BOOL saved = NO;
            if (ok && enable) saved = TakeBrowserAccess(YES);
            if (ok && !enable && ValidLockFile(gAccessFD) && !unlink(gAccessPath.fileSystemRepresentation)) {
                DropBrowserAccess();
                saved = YES;
            }
            [self refresh];
            if (!ok) self.note.stringValue = message;
            else if (!saved) self.note.stringValue = @"Couldn’t update browser protection. Check the support folder and try again.";
        });
}
- (void)lock:(id)sender {
    if (self != gSecurity || !ChosenWindow(self) || !_lockNow.enabled) return;
    LockWorkspace();
}
- (void)cancelOperation:(id)sender { [self done:nil]; }
- (void)done:(id)sender {
    [_account close];
    CancelOwnerCheck();
    [self.sheetParent endSheet:self];
    if (self == gSecurity) gSecurity = nil;
}
@end

// The UI lease drops before hiding or waiting on any other process. New
// commands fail closed and active clients observe revocation on their next
// poll, even if the cooperation store is unavailable.
static void LockWorkspace(void) {
    CancelOwnerCheck();
    if (gSecurity.account.attempt) [gSecurity.account cancel:nil];
    if (gSecurity && gAccessFD < 0) [gSecurity refresh];
    if (gLocked && gLockWindow) {
        CrabLockPanel *panel = (id)gLockWindow;
        if (gAccessFD >= 0) {
            DropBrowserAccess();
            panel.finished = NO;
        }
        panel.unlock.enabled = YES;
        panel.note.stringValue = [NSString stringWithFormat:@"Use %@ to open your browser windows.",OwnerMethod()];
    }
    if (gLocked || gClosed || gAccessFD < 0) return;
    gLocked = YES;
    DropBrowserAccess();
    // An ended sheet can remain visible during its dismissal animation.
    // Hide it with the rest, but never reopen it as a standalone window.
    NSMutableSet *sheets = [NSMutableSet set];
    for (NSWindow *window in NSApp.windows) if (window.sheetParent) [sheets addObject:window];
    CloseSiteDataFor(nil);
    [gSecurity done:nil];
    NSWindow *modal = NSApp.modalWindow;
    if (modal) { [NSApp abortModal]; [modal orderOut:nil]; }
    gRestoreShell = gShellListenFd >= 0;
    ShutdownShellControl();
    ShutdownAgentProxy();
    for (CrabWindowController *ui in gWindows) {
        EndHandoff(ui);
        DismissChooser(ui,NO);
        StopMarkup(ui);
        [ui->_pageConsent close];
        NSWindow *approval = ui->_approvalSheet.window;
        if (approval.sheetParent) [approval.sheetParent endSheet:approval returnCode:NSModalResponseAbort];
        ++ui->_captureIntent;
    }
    for (NSString *tid in gViews.allKeys) {
        CrabWebView *view = (CrabWebView *)gViews[tid];
        [view clearLinkInput];
        view.blockedLink = nil;
        view.pageError = nil;
        view.failedAddress = nil;
        BNKSetPageLocked(tid, YES);
    }
    [gSentSnips removeAllObjects];
    // orderedWindows omits panels, sheets and minimized windows.
    NSMutableOrderedSet *hidden = [NSMutableOrderedSet orderedSetWithArray:NSApp.orderedWindows];
    for (NSWindow *window in NSApp.windows) {
        if (window.sheetParent) [sheets addObject:window];
        if (window.visible || window.miniaturized || window.sheetParent) [hidden addObject:window];
    }
    gLockSheets = sheets;
    gHiddenWindows = hidden.array;
    gUnlockedMenu = NSApp.mainMenu;
    NSApp.mainMenu = [NSMenu new];
    for (NSWindow *window in gHiddenWindows) {
        window.accessibilityHidden = YES;
        if (!window.sheetParent) [window orderOut:nil];
    }
    gNeedsRevocation = !SetAgentControl(NO, YES);
}

static void PresentBrowserLock(void) {
    if (!AwaitUnlock()) return;
    gLocked = NO;
    for (NSString *tid in gViews.allKeys) BNKSetPageLocked(tid, NO);
    for (CrabWindowController *ui in gWindows)
        if ([ui->_libraryKind isEqual:@"downloads"]) RefreshLibraryTable(ui);
    NSApp.mainMenu = gUnlockedMenu;
    NSWindow *front = nil;
    for (NSWindow *window in gHiddenWindows.reverseObjectEnumerator) {
        window.accessibilityHidden = NO;
        if (!window.sheetParent && !window.miniaturized && ![gLockSheets containsObject:window]) {
            if (NSApp.active) [window orderFront:nil];
            else [window orderBack:nil];
            front = window;
        }
    }
    if (NSApp.active && front) ShowWithoutActivation(front);
    gHiddenWindows = nil;
    gLockSheets = nil;
    gUnlockedMenu = nil;
    if (gRestoreShell) StartShellControlServer(gSupportPath);
    StartAgentProxyServer(gSupportPath);
    for (CrabWindowController *ui in gWindows) {
        UpdateNavigationBanner(ui);
        RefreshAgentMode(ui);
    }
}

@implementation CrabApplicationDelegate (Security)
- (void)lockForSleep:(NSNotification *)notification { LockWorkspace(); }
@end

static void InstallBrowserDelegate(void) {
    if (gApplicationDelegate) return;
    gApplicationDelegate = [CrabApplicationDelegate new];
    [NSApp setDelegate:gApplicationDelegate];
    NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSString *event in @[NSWorkspaceWillSleepNotification,NSWorkspaceScreensDidSleepNotification,NSWorkspaceSessionDidResignActiveNotification])
        [center addObserver:gApplicationDelegate selector:@selector(lockForSleep:) name:event object:nil];
}

@implementation CrabWindowController (Security)
- (void)showSecurity:(id)sender {
    NSWindow *parent = [sender isKindOfClass:NSView.class] && [sender window] == _settingsPanel ? _settingsPanel : _window;
    if (_retired || !ChosenWindow(parent)) return;
    if (gSecurity) { if (gSecurity.owner == self) ShowWithoutActivation(gSecurity); return; }
    gSecurity = [[CrabSecurityPanel alloc] initForWindow:self];
    [parent beginSheet:gSecurity completionHandler:nil];
}
- (void)lockBrowser:(id)sender {
    if (gAccessFD < 0) [self showSecurity:sender];
    else LockWorkspace();
}
@end
