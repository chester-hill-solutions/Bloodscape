#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <sys/stat.h>
#import <sys/file.h>
#import <unistd.h>
#import <fcntl.h>
#import <poll.h>
#import <errno.h>

#import "../../native-kit/runtime/native/host.h"

static NSString * const CrabTabType = @"com.crabscape.tab";

#import "window_controller.h"

@class CrabPointRead;
@interface CrabWebView : WKWebView
@property (nonatomic, copy) NSString *tabID;
@property (nonatomic, strong) CrabPointRead *contextRead;
@property (nonatomic, copy) NSString *playback;
@property (nonatomic) NSTimeInterval mediaDue;
@property (nonatomic) NSUInteger mediaRequest;
@property (nonatomic) BOOL muted, changingPlayback;
@property (nonatomic, strong) WKNavigation *activeLoad, *restoredLoad;
@property (nonatomic, copy) NSString *failedAddress;
@property (nonatomic) BNKNavigationResult loadResult;
@property (nonatomic, copy) NSString *pageError;
@property (nonatomic, copy) NSString *findQuery;
@property (nonatomic, copy) NSString *addressDraft;
@property (nonatomic) NSRange addressSelection;
@property (nonatomic, strong) NSValue *replySelection;
@property (nonatomic, copy) NSDictionary *draftRecipient;
@property (nonatomic, copy) NSString *setupQuestion;
@property (nonatomic, copy) NSString *setupRecipient;
@property (nonatomic) NSRange setupSelection;
@property (nonatomic, strong) NSEvent *linkEvent;
@property (nonatomic, copy) NSString *activatedLink;
@property (nonatomic, copy) NSDictionary *blockedLink;
@property (nonatomic, copy) NSDictionary *sharedRead;
@property (nonatomic) NSUInteger shareRevision;
@end
@interface CrabWebView (Navigation) <BNKNavigationHost, WKScriptMessageHandler>
- (void)clearLinkInput;
@end
@interface CrabWebView (Downloads) <BNKDownloadHost>
@end

@interface CrabHandoff : NSPanel
@property(nonatomic,weak) CrabWindowController *owner;
@property(nonatomic,weak) CrabWebView *page;
@property(nonatomic,strong) NSTextField *origin;
@property(nonatomic,strong) NSButton *back;
- (void)refresh;
@end
static void RequestLink(CrabWebView *web, NSURL *url, NSString *via, NSString *method, NSEvent *event);
@class CrabClipDraft;
static NSMutableDictionary<NSString *, CrabClipDraft *> *gClipDrafts;
static NSMutableDictionary<NSString *, NSDictionary *> *gSentSnips;
static void StopMarkup(CrabWindowController *ui);
static void SetSidebarCollapsedState(CrabWindowController *ui, BOOL collapsed);
static BOOL ChooserContainsClick(CrabWindowController *ui, NSEvent *event);
static void DismissChooser(CrabWindowController *ui, BOOL restore);
static void PageClipsChanged(NSString *tab);
static NSView *ClipDraftRow(CrabWindowController *ui);
static void DiscardClips(NSString *tab);
static BOOL ReviewClips(CrabWindowController *ui);
static NSString *RequestSummary(NSDictionary *turn);
static NSString *PageTurnStateLabel(NSString *state);

static NSMutableArray<CrabWindowController *> *gWindows;
static BOOL gRestoringWindows;
static __weak CrabWindowController *gFocusedWindow;
static NSMutableOrderedSet<NSString *> *gClosedWindows;
static NSMutableArray<NSDictionary *> *gReopenWindows;
static NSMutableDictionary<NSString *, NSArray *> *gDiscardedTabs;
static NSString *gPageHook, *gFrameHook, *gSharePoint, *gFindCount;
static NSMutableDictionary<NSString *, NSDictionary *> *gWindowPlacements;
static BOOL gSaving;
static BOOL OpenBrowserWindow(CrabWindowController *ui, NSString *activeSpace);
static NSDictionary *SettingsEdits(CrabWindowController *ui);
static BOOL ShellMayEdit(void);
static BOOL ResolveNavigation(CrabWindowController *ui, NSString *input, BOOL typed);
static BOOL MoveBrowserTab(CrabWindowController *from, NSString *tab, CrabWindowController *to, NSString *pane, NSInteger position);
static BOOL CanMoveBrowserTab(CrabWindowController *from, NSString *tid, CrabWindowController *to);
static void NewBrowserTab(CrabWindowController *ui, NSString *address, BOOL background);
static void ChooseTabAt(CrabWindowController *ui, NSUInteger index);
static CrabWindowController *NewBrowserWindow(CrabWindowController *from, NSString *tab, NSString *url);
static CrabWindowController *ReopenBrowserWindow(void);

static CrabWindowController *WindowWithID(NSString *wid) {
    for (CrabWindowController *win in gWindows) if ([win->_windowId isEqual:wid]) return win;
    return nil;
}

static CrabWindowController *FrontWindow(void) {
    return gFocusedWindow ?: gWindows.lastObject;
}

static NSMutableDictionary<NSString *, WKWebView *> *gViews = nil;
static NSString *gPatchPath = nil;
static NSString *gBaseBatchID;
static dispatch_queue_t gPatchWriter;
static NSTimeInterval gCheckpointDue;
static BOOL gCheckpointWriting;
static BOOL gClosed = NO;
static BOOL gLaunched = NO;
static BOOL gLocked;
static NSWindow *gLockWindow;
static NSArray<NSWindow *> *gHiddenWindows;
static void PresentBrowserLock(void);
static void ShowWithoutActivation(NSWindow *window);
typedef BOOL (^InteractionCheck)(void);
static InteractionCheck TrackTab(CrabWindowController *ui);
static InteractionCheck TrackInteraction(CrabWindowController *ui, NSWindow *host, NSTextField *submitted);
static BOOL BrowserWindowReady(CrabWindowController *ui);
static BOOL CanUseTabCommands(CrabWindowController *ui);
static BOOL EditingText(NSWindow *window);
static NSDictionary *RegularProfile(CrabWindowController *ui);
static void EndHandoff(CrabWindowController *ui);
static void PanelNotice(NSWindow *host, NSString *message);
static void AfterSheet(CrabWindowController *ui, NSWindow *host, NSWindow *sheet, void (^confirmed)(void));
static NSURL *SiteHome(CrabWindowController *ui);
static void CloseSecurityFor(CrabWindowController *ui);
static void CloseSiteDataFor(CrabWindowController *ui);
static void ForgetPrivateStore(WKWebView *web);
static void CheckProfileLinkBeforeDeletion(CrabWindowController *ui, InteractionCheck unchanged);
static BOOL gDraggingTab = NO;
static NSMutableArray<NSMutableDictionary *> *gProfiles = nil;
static NSString *gAgentProfileName;
static NSMutableArray *gHistory = nil;
static NSMutableArray *gBookmarks = nil;
static NSMutableArray *gDownloads = nil;
static NSMutableArray *gWorkItems = nil;
static NSDictionary *gSettings = nil;
static NSString *gSupportPath = nil;
static NSMutableArray<NSDictionary *> *gOps = nil;
static NSString *gLibraryLaunch;
static uint64_t gLibrarySequence;
static BOOL gLibraryPending;
static NSMutableDictionary<NSString *, NSDictionary *> *gLibraryRetries;
static NSString *NativeProfileUUID(NSString *storageId) {
    NSString *input = [@"crab-native-profile-v1|" stringByAppendingString:storageId ?: @""];
    NSData *data = [input dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    static const char hex[] = "0123456789abcdef";
    char raw[33];
    for (int i = 0; i < 32; i++) {
        unsigned char byte = digest[i / 2];
        raw[i] = (i % 2 == 0) ? hex[byte >> 4] : hex[byte & 0x0f];
    }
    raw[12] = '4';
    raw[16] = '8';
    raw[32] = 0;
    return [NSString stringWithFormat:@"%.8s-%.4s-%.4s-%.4s-%.12s", raw, raw + 8, raw + 12, raw + 16, raw + 20];
}
static NSString *UniqueUIId(NSString *prefix) {
    return [NSString stringWithFormat:@"%@_ui_%@", prefix, NSUUID.UUID.UUIDString.lowercaseString];
}

static NSMutableDictionary<NSString *, NSMutableArray *> *gPrivateWork;
// One Blood command may be outstanding. Its caller owns the only reply
// handler, even if a different window becomes key during the round trip.
static NSData *gUiRequest;
static NSUInteger gInputRevision;
static void (^gUiReply)(NSDictionary *);
static InteractionCheck gUiMaySend;
static BOOL QueueUIRequest(NSData *data, void (^reply)(NSDictionary *)) {
    if (!data.length || gUiRequest || gClosed) return NO;
    gUiRequest = data;
    gUiReply = reply;
    return YES;
}

static BOOL ChosenWindow(NSWindow *window) {
    return !gLocked && !gClosed && NSApp.active && window && window == NSApp.keyWindow &&
        window.visible && !window.miniaturized && !window.attachedSheet;
}

static BOOL ComposingText(NSWindow *window) {
    NSResponder *responder = window.firstResponder;
    return [responder respondsToSelector:@selector(hasMarkedText)] && [(id<NSTextInputClient>)responder hasMarkedText];
}

static NSDictionary *gWorkStamp;
static NSMenuItem *gDismissWork;
static NSString *gWorkLoadError;
static NSTimeInterval gWorkNextUpdate;
static NSMutableDictionary<NSString *, NSMutableDictionary *> *gWorkObservations = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gWorkObservationTokens = nil;
static NSString *gAgentPermissionScope;
static NSMutableDictionary *gPrivateQuestions;
static BOOL WakePrivateRecipients(void);
static NSDictionary *gCooperation;
static void RefreshCooperation(void);
static void UpdateSharingCommands(CrabWindowController *ui);
static NSArray *ConnectedAgentSessions(void);
static BOOL CanAnswerQuestions(NSDictionary *session);
static NSNumber *ConversationNumber(NSDictionary *dict, NSString *key);
static BOOL WaitingTurn(NSDictionary *turn);
static NSDictionary *PageSessionRecordForTab(NSString *tabId);
static NSString *ConversationString(NSDictionary *dict, NSString *key);
static NSMutableDictionary<NSString *, NSNumber *> *gTabDocumentVersions = nil;
static NSMutableDictionary<NSString *, NSMutableArray *> *gPrivateSharedContexts = nil;
static NSMutableArray<NSMutableDictionary *> *gSavedConversations = nil;
static NSMutableDictionary<NSString *, NSString *> *gChatDrafts = nil;
static NSMutableDictionary<NSString *, NSString *> *gDraftQuestions;
static NSMutableSet<NSString *> *gChatDraftEdited = nil;
static NSMutableSet<NSString *> *gSeenTurnIds = nil;
static NSString *gConversationsArchiveError = nil;
static int gShellListenFd = -1;
static NSString *gShellSocketPath = nil;
static NSMutableDictionary<NSNumber *, NSMutableData *> *gShellClients = nil;
static int gAgentProxyListenFd = -1;
static NSString *gAgentProxySocketPath = nil;
static NSString *gAgentProxyTokenPath = nil;
static NSString *gAgentProxyToken = nil;
static NSMutableDictionary<NSNumber *, NSMutableData *> *gAgentProxyClients = nil;
static NSMutableSet<NSNumber *> *gAgentProxyWaiting;
static NSMutableSet<NSNumber *> *gAgentProxyWriting;
static NSMutableDictionary<NSString *, id> *gWebObservers = nil;
static char CrabWebKVO;

static NSImage *SymbolImage(NSString *symbol, NSString *label, CGFloat pointSize, NSFontWeight weight, NSColor *color) {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
    NSImageSymbolConfiguration *config = [NSImageSymbolConfiguration configurationWithPointSize:pointSize weight:weight];
    NSImageSymbolConfiguration *colorConfig = [NSImageSymbolConfiguration configurationWithHierarchicalColor:color];
    return [image imageWithSymbolConfiguration:[config configurationByApplyingConfiguration:colorConfig]];
}

static NSColor *SidebarFillColor(void) {
    return [NSColor colorWithName:@"CrabSidebarFill" dynamicProvider:^NSColor *(NSAppearance *appearance) {
        NSString *match = [appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
        if ([match isEqualToString:NSAppearanceNameDarkAqua]) {
            return [NSColor colorWithSRGBRed:0.118 green:0.118 blue:0.137 alpha:1.0];
        }
        return [NSColor colorWithSRGBRed:0.945 green:0.945 blue:0.957 alpha:1.0];
    }];
}

@interface CrabSidebarFadeView : NSView
@end
@implementation CrabSidebarFadeView
- (BOOL)isOpaque { return NO; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)drawRect:(NSRect)dirtyRect {
    if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency) return;
    NSColor *base = SidebarFillColor();
    NSGradient *gradient = [[NSGradient alloc] initWithStartingColor:base endingColor:[base colorWithAlphaComponent:0.0]];
    [gradient drawInRect:self.bounds angle:90];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}
@end

// Keep floating controls legible over arbitrary page colours. Resolve
// semantic colours in the view's own appearance, including after a switch.
@interface CrabPanelView : NSVisualEffectView
@end
@implementation CrabPanelView
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.material = NSVisualEffectMaterialPopover;
    self.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    self.state = NSVisualEffectStateActive;
    self.wantsLayer = YES;
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(refreshContrast:)
        name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    [self refreshContrast:nil];
    return self;
}
- (void)refreshContrast:(NSNotification *)note {
    (void)note;
    NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.layer.backgroundColor = workspace.accessibilityDisplayShouldReduceTransparency
            ? NSColor.windowBackgroundColor.CGColor : NULL;
        self.layer.borderColor = NSColor.labelColor.CGColor;
        self.layer.borderWidth = workspace.accessibilityDisplayShouldIncreaseContrast ? 1 : 0;
    }];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self refreshContrast:nil];
}
@end

@interface CrabSidebarView : CrabPanelView
@end
@implementation CrabSidebarView
- (void)refreshContrast:(NSNotification *)note {
    [super refreshContrast:note];
    self.material = NSVisualEffectMaterialSidebar;
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        CGFloat opacity = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency ? 1 : .72;
        self.layer.backgroundColor = [SidebarFillColor() colorWithAlphaComponent:opacity].CGColor;
    }];
}
@end

static NSUInteger TabIndex(CrabWindowController *ui, NSString *tid) {
    for (NSUInteger i = 0; i < ui->_tabs.count; i++)
        if ([ui->_tabs[i][@"id"] isEqual:tid]) return i;
    return NSNotFound;
}

// Metadata can change while the profile menu suppresses selection or a
// different window owns the editor. Only structural changes rebuild the table.
static void RefreshTabRows(CrabWindowController *ui, NSString *tabID) {
    NSUInteger count = MIN(ui->_tabs.count, (NSUInteger)ui->_table.numberOfRows);
    NSUInteger first = tabID ? TabIndex(ui,tabID) : 0;
    if (first >= count) return;
    NSIndexSet *rows = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(first,tabID ? 1 : count)];
    [ui->_table reloadDataForRowIndexes:rows columnIndexes:[NSIndexSet indexSetWithIndex:0]];
}

static NSDictionary *TabForId(CrabWindowController *ui, NSString *tabId) {
    NSUInteger index = TabIndex(ui,tabId);
    return index == NSNotFound ? nil : ui->_tabs[index];
}

static NSString *RowProfileId(NSDictionary *row) {
    NSDictionary *pid = row[@"profileID"];
    if ([pid isKindOfClass:NSDictionary.class]) return pid[@"rawValue"] ?: @"";
    return @"";
}

static NSString *ProfileDisplayName(NSDictionary *profile) {
    NSString *name = profile[@"name"] ?: @"";
    if ([profile[@"isIncognito"] boolValue] && name.length && [name rangeOfString:@"Private"].location == NSNotFound) {
        return [NSString stringWithFormat:@"%@ (Private)", name];
    }
    return name;
}

static BOOL ActiveProfileIncognito(CrabWindowController *ui) {
    NSString *pid = ui->_space[@"profileId"];
    for (NSDictionary *profile in gProfiles) {
        if ([profile[@"id"] isEqual:pid]) return [profile[@"isIncognito"] boolValue];
    }
    return NO;
}

static NSString *FormatWhen(id value) {
    if (![value isKindOfClass:NSNumber.class]) return @"";
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:[value doubleValue]];
    static NSDateFormatter *fmt = nil;
    if (!fmt) {
        fmt = [NSDateFormatter new];
        fmt.dateStyle = NSDateFormatterMediumStyle;
        fmt.timeStyle = NSDateFormatterShortStyle;
    }
    return [fmt stringFromDate:date] ?: @"";
}

static NSString *FormatBytes(id value) {
    if (![value isKindOfClass:NSNumber.class]) return @"";
    unsigned long long total = [value unsignedLongLongValue];
    if (total < 1024) return [NSString stringWithFormat:@"%llu B", total];
    if (total < 1024 * 1024) return [NSString stringWithFormat:@"%.1f kB", total / 1024.0];
    return [NSString stringWithFormat:@"%.1f MB", total / (1024.0 * 1024.0)];
}

static NSString *WorkGeneration(NSDictionary *item) {
    if (![item isKindOfClass:NSDictionary.class]) return @"";
    NSArray *tabs = [item[@"tabIDs"] isKindOfClass:NSArray.class] ? item[@"tabIDs"] : @[];
    NSMutableArray *norm = [NSMutableArray array];
    for (id tab in tabs) if ([tab isKindOfClass:NSString.class]) [norm addObject:tab];
    NSData *td = [NSJSONSerialization dataWithJSONObject:norm options:0 error:nil];
    NSString *tabJson = td ? [[NSString alloc] initWithData:td encoding:NSUTF8StringEncoding] : @"[]";
    NSNumber *rev = [item[@"revision"] isKindOfClass:NSNumber.class] ? item[@"revision"] : @0;
    NSNumber *claim = [item[@"claimRevision"] isKindOfClass:NSNumber.class] ? item[@"claimRevision"] : @0;
    NSString *author = [item[@"authorSessionID"] isKindOfClass:NSString.class] ? item[@"authorSessionID"] : @"";
    BOOL priv = [item[@"isPrivate"] boolValue];
    return [NSString stringWithFormat:@"%@|%@|%@|%@|%d|%@", item[@"id"] ?: @"", item[@"submittedRevision"] ?: (claim.unsignedLongLongValue ? claim : rev), claim, author, priv ? 1 : 0, tabJson];
}

static NSDictionary *FindWorkItem(NSString *wid) {
    if (!wid.length || !gWorkItems) return nil;
    for (NSDictionary *row in gWorkItems) {
        if ([row[@"id"] isEqual:wid]) return row;
    }
    return nil;
}

static NSMutableDictionary *WorkObservationForWork(NSDictionary *item) {
    if (!item || !gWorkObservations) return nil;
    id obs = gWorkObservations[item[@"id"] ?: @""];
    if (![obs isKindOfClass:NSMutableDictionary.class]) return nil;
    if (![obs[@"generation"] isEqual:WorkGeneration(item)]) return nil;
    return obs;
}

static void StoreWorkObservation(NSString *wid, NSMutableDictionary *obs) {
    if (!wid.length || !obs) return;
    if (!gWorkObservations) gWorkObservations = [NSMutableDictionary dictionary];
    gWorkObservations[wid] = obs;
    if (gWorkObservations.count > 20) {
        NSArray *keys = [gWorkObservations keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            id av = a[@"checkedAt"] ?: @0;
            id bv = b[@"checkedAt"] ?: @0;
            return [av compare:bv];
        }];
        NSUInteger drop = gWorkObservations.count - 20;
        for (NSUInteger i = 0; i < drop && i < keys.count; i++) [gWorkObservations removeObjectForKey:keys[i]];
    }
}

static NSDictionary *FindTabOwner(NSString *tabId) {
    if (!tabId.length || !gProfiles) return nil;
    for (NSDictionary *profile in gProfiles) {
        for (NSDictionary *space in profile[@"spaces"] ?: @[]) {
            for (NSDictionary *tab in space[@"tabs"] ?: @[]) {
                if ([tab[@"id"] isEqual:tabId]) {
                    return @{
                        @"profileId": profile[@"id"] ?: @"",
                        @"spaceId": space[@"id"] ?: @"",
                        @"windowId": space[@"windowId"] ?: @"",
                        @"profileUUID": profile[@"uuid"] ?: @"",
                        @"isIncognito": profile[@"isIncognito"] ?: @NO,
                        @"tab": tab
                    };
                }
            }
        }
    }
    return nil;
}

static CrabWindowController *ControllerForTab(NSString *tab) {
    return WindowWithID(FindTabOwner(tab)[@"windowId"]);
}

static void RefreshObservationPanel(CrabWindowController *ui);
static void UpdateWorkDetail(CrabWindowController *ui);
static void UpdateSideWork(CrabWindowController *ui);
static void RefreshCheckViews(void) {
    for (CrabWindowController *ui in gWindows) {
        if (ui->_observationPanel.visible) RefreshObservationPanel(ui);
        if ([ui->_libraryKind isEqual:@"work"]) UpdateWorkDetail(ui);
        if (ui->_workSwitcher.selectedSegment == 1) UpdateSideWork(ui);
    }
}
static NSString *WorkStatus(NSDictionary *item);
static void InvalidateWorkObservation(CrabWindowController *ui, NSString *wid) {
    if (!wid.length) return;
    if (!gWorkObservationTokens) gWorkObservationTokens = [NSMutableDictionary dictionary];
    NSInteger next = [gWorkObservationTokens[wid] integerValue] + 1;
    gWorkObservationTokens[wid] = @(next);
    if (gWorkObservations) [gWorkObservations removeObjectForKey:wid];
    if (ui->_observationPanel.visible && [ui->_observationWorkId isEqual:wid]) RefreshObservationPanel(ui);
}

static void MarkObservationsForTabChanged(NSString *tabId, NSString *reason) {
    if (!tabId.length || !gWorkObservations.count) return;
    BOOL changed = NO;
    for (NSString *wid in gWorkObservations.allKeys) {
        NSMutableDictionary *obs = gWorkObservations[wid];
        NSArray *pages = [obs[@"pages"] isKindOfClass:NSArray.class] ? obs[@"pages"] : @[];
        NSMutableArray *updated = [NSMutableArray array];
        for (NSDictionary *page in pages) {
            NSMutableDictionary *pm = [page mutableCopy];
            if ([pm[@"tabId"] isEqual:tabId] && [pm[@"status"] isEqual:@"captured"] && ![pm[@"historical"] boolValue]) {
                pm[@"historical"] = @YES;
                pm[@"historicalReason"] = reason ?: @"Page changed after the check.";
                changed = YES;
            }
            [updated addObject:pm];
        }
        obs[@"pages"] = updated;
    }
    if (changed) RefreshCheckViews();
}

static NSString *TruncateText(NSString *text, NSUInteger maxChars) {
    if (![text isKindOfClass:NSString.class] || text.length <= maxChars) return text ?: @"";
    NSRange range = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, maxChars)];
    return [text substringWithRange:range];
}

// NSString indices count UTF-16 units. Keep a whole UTF-8 prefix both for
// transport budgets and for the exact excerpt the person will review.
static NSString *Excerpt(NSString *text, NSUInteger bytes) {
    if (![text isKindOfClass:NSString.class]) return @"";
    NSMutableData *buffer = [NSMutableData dataWithLength:bytes];
    NSUInteger used = 0;
    [text getBytes:buffer.mutableBytes maxLength:bytes usedLength:&used encoding:NSUTF8StringEncoding options:0
             range:NSMakeRange(0, text.length) remainingRange:NULL];
    return [[NSString alloc] initWithBytes:buffer.bytes length:used encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString *ObservationTime(id value) {
    return FormatWhen(value);
}

static NSString *const WorkAdvice = @"A request may have reached the site. Don’t submit again. Check the site’s history for missing or duplicate entries.";

// Work has no transaction receipt. Keep the person's local capture bound
// to its claim, profile and window, independently of any agent grant.
static NSDictionary *LocalCheck(CrabWindowController *ui, NSDictionary *item) {
    NSDictionary *obs = WorkObservationForWork(item);
    return [obs[@"window"] isEqual:ui->_windowId] && [obs[@"profile"] isEqual:ui->_space[@"profileId"]] &&
        !ActiveProfileIncognito(ui) && ![item[@"isPrivate"] boolValue] ? obs : nil;
}

static NSDictionary *ReviewedClaim(CrabWindowController *ui) {
    NSDictionary *item = FindWorkItem(ui->_observationWorkId);
    if (gLocked || gClosed || ui->_retired || gWorkLoadError || !item || [item[@"isPrivate"] boolValue] ||
        ActiveProfileIncognito(ui) || ![ui->_observationProfile isEqual:ui->_space[@"profileId"]] ||
        ![ui->_observationGeneration isEqual:WorkGeneration(item)]) return nil;
    return item;
}

static NSString *CaptureStatus(NSDictionary *obs) {
    NSUInteger captured = 0;
    BOOL historical = NO, partial = NO;
    for (NSDictionary *page in obs[@"pages"]) {
        if (![page[@"status"] isEqual:@"captured"]) continue;
        captured++;
        historical |= [page[@"historical"] boolValue];
        partial |= [page[@"truncated"] boolValue];
    }
    if (!captured) return @"Page text unavailable";
    NSString *status = partial || captured < [obs[@"referencedCount"] unsignedIntegerValue] ?
        @"Partial page text" : @"Page text captured";
    return historical ? [status stringByAppendingString:@" · historical capture (page changed after the check)"] : status;
}

static void RefreshObservationPanel(CrabWindowController *ui) {
    if (!ui->_observationPanel) return;
    NSDictionary *item = ReviewedClaim(ui);
    BOOL canRead = [item[@"tabIDs"] count] > 0;
    ui->_observationCheck.enabled = ui->_observationPhrase.enabled = canRead;
    ui->_observationStatus.stringValue = @"Local only · Check tab sharing for current control.";
    if (!item) {
        ui->_observationClaim.stringValue = @"Review expired · Site outcome unverified";
        ui->_observationPhrase.stringValue = @"";
        ui->_observationText.string = [WorkAdvice stringByAppendingString:@"\n\nReopen the current claim in Work."];
        return;
    }
    ui->_observationClaim.stringValue = [NSString stringWithFormat:@"Site outcome unverified · Claim %@ · %@\n%@",
        item[@"claimRevision"] ?: item[@"revision"] ?: @0,
        [item[@"state"] isEqual:@"readyForReview"] ? @"Awaiting your review" : WorkStatus(item), WorkAdvice];
    NSDictionary *obs = LocalCheck(ui,item);
    NSString *claim = [NSString stringWithFormat:@"\n\nAgent report · Unverified\n%@\n%@\n\n",
        TruncateText(item[@"title"] ?: @"Work", 90), TruncateText(item[@"summary"] ?: @"", 400)];
    NSMutableString *out = [NSMutableString string];
    if (!obs) {
        [out appendString:canRead ?
            @"No local check yet. Check Result reads text from eligible pages already open in this window. It cannot confirm a save, payment or submission." :
            @"Page text unavailable. This work item has no referenced pages to check."];
        [out appendString:claim];
        ui->_observationText.string = out;
        return;
    }
    NSArray *pages = obs[@"pages"];
    NSInteger referenced = [obs[@"referencedCount"] integerValue];
    NSUInteger captured = 0, found = 0, missing = 0;
    for (NSDictionary *page in pages) {
        if (![page[@"status"] isEqual:@"captured"]) continue;
        captured++;
        if ([page[@"matched"] isKindOfClass:NSNumber.class]) {
            if ([page[@"matched"] boolValue]) found++; else missing++;
        }
    }
    NSString *phrase = obs[@"checkedPhrase"];
    [out appendFormat:@"Check Result · %@\n%@. This check cannot confirm a server-side change.\n",
        ObservationTime(obs[@"checkedAt"]), CaptureStatus(obs)];
    if (phrase.length) [out appendFormat:@"Checked phrase: “%@”\n", phrase];
    else [out appendString:@"Checked phrase: none entered\n"];
    if (captured > 0) {
        if (phrase.length) {
            [out appendFormat:@"Phrase matches: %lu found · %lu missing across %lu captured page(s)\n", (unsigned long)found, (unsigned long)missing, (unsigned long)captured];
        } else {
            [out appendFormat:@"Captured pages: %lu of %ld referenced\n", (unsigned long)captured, (long)referenced];
        }
    }
    NSString *note = [obs[@"note"] isKindOfClass:NSString.class] ? obs[@"note"] : @"";
    if (note.length) [out appendFormat:@"Note: %@\n", note];
    [out appendString:claim];
    NSUInteger idx = 0;
    for (NSDictionary *page in pages) {
        idx += 1;
        NSString *status = page[@"status"] ?: @"unavailable";
        if ([status isEqual:@"captured"]) {
            [out appendFormat:@"Page %lu · %@ · Captured\n", (unsigned long)idx, page[@"origin"] ?: @"Website"];
            [out appendFormat:@"Captured: %@\n", ObservationTime(page[@"capturedAt"])];
            if (phrase.length) {
                BOOL matched = [page[@"matched"] isKindOfClass:NSNumber.class] && [page[@"matched"] boolValue];
                [out appendFormat:@"Page text match: %@\n", matched ? @"found in capture" : @"missing from capture"];
            }
            if ([page[@"historical"] boolValue]) {
                [out appendFormat:@"Changed after capture: %@\n", page[@"historicalReason"] ?: @"Page changed after the check."];
            }
            NSString *text = [page[@"text"] isKindOfClass:NSString.class] ? page[@"text"] : @"";
            if ([page[@"truncated"] boolValue]) [out appendFormat:@"Capture: %@ characters (excerpt truncated)\n", page[@"total"] ?: @0];
            else [out appendFormat:@"Capture: %lu characters\n", (unsigned long)text.length];
            [out appendString:@"--- captured page text ---\n"];
            [out appendString:text];
            if (![text hasSuffix:@"\n"]) [out appendString:@"\n"];
            [out appendString:@"--- end capture ---\n\n"];
        } else if ([status isEqual:@"changed"]) {
            [out appendFormat:@"Page %lu · Changed page\n", (unsigned long)idx];
            [out appendFormat:@"Reason: %@\n", page[@"reason"] ?: @"The page changed while it was being read."];
            [out appendFormat:@"Checked: %@\n\n", ObservationTime(page[@"capturedAt"])];
        } else {
            [out appendFormat:@"Page %lu · Unavailable\n", (unsigned long)idx];
            [out appendFormat:@"Reason: %@\n", page[@"reason"] ?: @"The page could not be read."];
            [out appendFormat:@"Checked: %@\n\n", ObservationTime(page[@"capturedAt"])];
        }
    }
    [out appendString:@"Scope: This reads rendered page text from existing tabs only. It does not verify form fields, payments, server-side saves or submissions. Matching a phrase means only that the capture contained that literal text at check time."];
    ui->_observationText.string = out;
}

static NSString *ChatLogPath(void) {
    if (!gSupportPath.length) return @"";
    return [gSupportPath stringByAppendingPathComponent:@"chat.jsonl"];
}

static NSString *PromptReplyPath(NSString *qid) {
    if (!gSupportPath.length || ![qid hasPrefix:@"q_"] ||
        [qid rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"q_0123456789"].invertedSet].location != NSNotFound) return nil;
    return [gSupportPath stringByAppendingPathComponent:[NSString stringWithFormat:@"prompt-%@.answer", qid]];
}

static BOOL WaitingForReply(NSString *qid, BOOL private) {
    if (private) return gPrivateQuestions[qid] && !gPrivateQuestions[qid][@"reply"];
    NSData *empty;
    return BNKReadStore(PromptReplyPath(qid), 0, &empty) && empty;
}

static BOOL PromptControlCurrent(NSDictionary *event) {
    return gCooperation.count && ![gCooperation[@"agentsPaused"] boolValue] &&
        (!event[@"controlRevision"] || [event[@"controlRevision"] isEqual:gCooperation[@"controlRevision"] ?: @0]) &&
        (!event[@"agentEpoch"] || [event[@"agentEpoch"] isEqual:gCooperation[@"agentEpoch"] ?: @0]);
}

static BOOL AppendPrivateLine(NSString *path, NSDictionary *event) {
    if (!path.length || !event) return NO;
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:event options:0 error:nil] mutableCopy];
    if (!line) return NO;
    [line appendBytes:"\n" length:1];
    int fd = open(path.fileSystemRepresentation, O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_WRONLY, 0600);
    if (fd < 0) return NO;
    ssize_t n;
    do { n = write(fd, line.bytes, line.length); } while (n < 0 && errno == EINTR);
    close(fd);
    return n == (ssize_t)line.length;
}

static void AppendChatLine(CrabWindowController *ui, NSDictionary *event) {
    if (AppendPrivateLine(ChatLogPath(), event)) ui->_chatRaw = nil;
}

// Field editor insets vary by SDK and can change when AppKit resizes the
// clip. Measure the laid-out text, including a trailing empty caret line.
static CGFloat DraftViewport(NSTextField *field, CGFloat limit, BOOL grow) {
    NSTextView *editor = (id)field.currentEditor;
    NSLayoutManager *layout = editor.layoutManager;
    [layout ensureLayoutForTextContainer:editor.textContainer];
    CGFloat inset = NSHeight(field.bounds) - NSHeight(editor.superview.bounds) + 2 * editor.textContainerInset.height;
    CGFloat used = MAX(NSMaxY([layout usedRectForTextContainer:editor.textContainer]), NSMaxY(layout.extraLineFragmentRect));
    if (grow && used + inset <= limit) return MAX(30,ceil(used + inset));

    // Count complete fragments back from the end. A fallback font can
    // make individual rows taller than the default font's line height.
    CGFloat height = NSHeight(layout.extraLineFragmentRect);
    for (NSUInteger glyph = layout.numberOfGlyphs; glyph;) {
        NSRange range;
        NSRect row = [layout lineFragmentRectForGlyphAtIndex:glyph-1 effectiveRange:&range];
        if (height + NSHeight(row) + inset > limit) break;
        height += NSHeight(row);
        glyph = range.location;
    }
    if (!grow && used + inset <= limit) {
        CGFloat line = layout.numberOfGlyphs ? NSHeight([layout lineFragmentRectForGlyphAtIndex:0 effectiveRange:nil])
                                            : [layout defaultLineHeightForFont:field.font];
        if (line > 0) height += floor((limit - inset - height) / line) * line;
    }
    return height > 0 ? MIN(limit,height + inset) : limit;
}

static void FitDraftEditor(NSTextField *field, CGFloat limit, NSLayoutConstraint *constraint) {
    NSTextView *editor = (id)field.currentEditor;
    if (!editor || editor.hasMarkedText) return;
    for (int pass = 0; pass < 2; pass++) {
        CGFloat height = DraftViewport(field,limit,constraint != nil);
        if (constraint) {
            constraint.constant = height;
            [field.superview layoutSubtreeIfNeeded];
        } else {
            if (height == NSHeight(field.frame)) break;
            [field setFrameSize:NSMakeSize(NSWidth(field.frame),height)];
        }
    }
    [editor scrollRangeToVisible:editor.selectedRange];
}

static void FitChatDraft(CrabWindowController *ui) {
    NSTextField *field = ui->_chatInput;
    if (!field || !ui->_draftHeight) return;
    if (field.currentEditor) {
        FitDraftEditor(field,112,ui->_draftHeight);
        return;
    }
    // Before focus only the cell is available. Refit when editing begins.
    CGFloat width = NSWidth(field.bounds) > 40 ? NSWidth(field.bounds) : 276;
    NSSize size = [field.cell cellSizeForBounds:NSMakeRect(0,0,width,CGFLOAT_MAX)];
    ui->_draftHeight.constant = MIN(112,MAX(30,ceil(size.height) + 6));
}

static CrabWebView *ActiveBrowserPage(CrabWindowController *ui) {
    WKWebView *web = ui->_activeTab ? gViews[ui->_activeTab] : nil;
    return [web isKindOfClass:CrabWebView.class] ? (id)web : nil;
}

static CrabWebView *FindPage(CrabWindowController *ui) {
    if (!BrowserWindowReady(ui) || !ui->_activeTab.length || !ui->_findBar || ComposingText(ui->_window)) return nil;
    CrabWebView *web = ActiveBrowserPage(ui);
    return web.window == ui->_window ? web : nil;
}

// Keep the last query on this live view. Never copy it into a tab row,
// undo history or a profile.
static void DismissFind(CrabWindowController *ui) {
    if (!ui->_findBar || ui->_findBar.hidden) return;
    CrabWebView *web = ActiveBrowserPage(ui);
    ++ui->_findGeneration;
    web.findQuery = ui->_findField.stringValue;
    [ui->_findField abortEditing];
    ui->_findBar.hidden = YES;
    ui->_findField.stringValue = ui->_findStatus.stringValue = @"";
    if (web && web.window == ui->_window && !web.loading)
        [web findString:@"" withConfiguration:nil completionHandler:^(WKFindResult *result) { (void)result; }];
}

static void ClearPagePresentation(CrabWindowController *ui) {
    DismissChooser(ui,NO);
    if (ui->_address.currentEditor) [ui->_window makeFirstResponder:nil];
    DismissFind(ui);
    StopMarkup(ui);
    ui->_chatRaw = nil;
    ui->_chatPendingPrompt = nil;
    ui->_chatPromptEvent = nil;
    ui->_questionDraft = nil;
    ui->_chatInput.stringValue = @"";
    FitChatDraft(ui);
    ui->_chatText.string = @"";
    ui->_captureIntent++;
    if (ui->_pageThreadPanel && [ui->_pageThreadTabId isEqual:ui->_activeTab]) {
        [ui->_pageThreadPanel orderOut:nil];
        ui->_pageThreadTabId = nil;
        ui->_latestAnswer = nil;
        ui->_pageThreadText.string = @"";
        ui->_pageThreadHeader.stringValue = @"";
        ui->_pageThreadStatus.stringValue = @"";
    }
}

static void ScheduleSavedConversationSync(CrabWindowController *ui, NSString *tabId);
static void RefreshPageThreadPanel(CrabWindowController *ui);

static void AppendChatBlock(NSMutableAttributedString *out, NSString *label, NSString *text, NSColor *roleColor) {
    NSDictionary *roleAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
            (void)appearance;
            return [roleColor blendedColorWithFraction:0.65 ofColor:NSColor.labelColor] ?: NSColor.labelColor;
        }]
    };
    NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
    para.paragraphSpacing = 4;
    para.lineBreakMode = NSLineBreakByWordWrapping;
    NSDictionary *textAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightRegular],
        NSForegroundColorAttributeName: NSColor.labelColor,
        NSParagraphStyleAttributeName: para
    };
    if (label.length) [out appendAttributedString:[[NSAttributedString alloc] initWithString:[label stringByAppendingString:@"\n"] attributes:roleAttrs]];
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:[text stringByAppendingString:@"\n\n"] attributes:textAttrs]];
}

// Keep the passage being read when the agent adds a turn or another claim.
// Only a conversation already at the end should follow incoming text.
static void RefreshReadingText(NSTextView *view, NSAttributedString *body, BOOL same, BOOL conversation) {
    if (!view || (same && [view.string isEqual:body.string])) return;
    // A hidden transcript has an empty visibleRect, but its clip retains
    // the reading position while Work or the page is frontmost.
    NSRect visible = view.enclosingScrollView.documentVisibleRect;
    NSRange selection = view.selectedRange;
    BOOL follow = conversation && (!same || (!selection.length && NSMaxY(visible) >= NSHeight(view.bounds)-2));
    BOOL selected = same && selection.length && NSMaxRange(selection) <= body.length &&
        [[view.string substringWithRange:selection] isEqual:[body.string substringWithRange:selection]];
    [view.textStorage setAttributedString:body];
    if (selected) view.selectedRange = selection;
    if (follow && body.length) [view scrollRangeToVisible:NSMakeRange(body.length, 0)];
    else [view scrollPoint:same ? visible.origin : NSZeroPoint];
}

static NSString *QuestionText(NSDictionary *ev) {
    NSString *text = ConversationString(ev, @"text");
    NSString *options = [ev[@"options"] isKindOfClass:NSString.class] ? ev[@"options"] : @"";
    if (options.length) {
        NSArray *parsed = nil;
        NSData *odata = [options dataUsingEncoding:NSUTF8StringEncoding];
        id obj = odata ? [NSJSONSerialization JSONObjectWithData:odata options:0 error:nil] : nil;
        if ([obj isKindOfClass:NSArray.class]) parsed = obj;
        if (parsed.count) {
            NSMutableArray *labels = [NSMutableArray array];
            for (id item in parsed) if ([item isKindOfClass:NSString.class]) [labels addObject:item];
            text = [NSString stringWithFormat:@"%@\n%@", text, [labels componentsJoinedByString:@"  ·  "]];
        } else {
            text = [NSString stringWithFormat:@"%@\n%@", text, options];
        }
    }
    return text;
}

typedef NS_ENUM(NSInteger, ChatAction) { ChatUnavailable, ChatReviewPage, ChatReviewClip, ChatRetake, ChatReviewQuestion, ChatReply, ChatConnect, ChatSessions };
static ChatAction UpdateChatAction(CrabWindowController *ui);
static BOOL StaleSnip(CrabClipDraft *draft);
static NSString *SingleLineLabel(NSString *text, NSUInteger limit);
static void RefreshChatPane(CrabWindowController *ui) {
    if (!ui->_chatText) return;
    BOOL private = ActiveProfileIncognito(ui);
    NSString *currentPage = [@"ps_" stringByAppendingString:ui->_activeTab ?: @""];
    NSString *path = ChatLogPath();
    NSString *raw = !private && path.length ? ([NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"") : @"";
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if ([ui->_chatPage isEqual:currentPage] && [ui->_chatRaw isEqualToString:raw] &&
        (!ui->_chatPendingPrompt || (ui->_chatPromptExpiry > now && WaitingForReply(ui->_chatPendingPrompt,private)))) return;
    ui->_chatRaw = raw;
    NSArray *lines = [raw componentsSeparatedByString:@"\n"];
    NSMutableArray *events = [NSMutableArray array];
    for (NSString *line in lines) {
        NSString *trim = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!trim.length) continue;
        NSData *data = [trim dataUsingEncoding:NSUTF8StringEncoding];
        id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSString *page = ConversationString(obj, @"page_session_id");
        if (page.length && ![page isEqual:currentPage]) continue;
        if (!page.length && [obj isKindOfClass:NSDictionary.class] && obj[@"restored"]) continue;
        if ([obj isKindOfClass:NSDictionary.class]) [events addObject:obj];
    }
    // Render restored turns from this page only. Do not copy a historical
    // question into the global chat log or duplicate an existing answer.
    NSMutableArray *history = [NSMutableArray array];
    NSMutableSet *questions = [NSMutableSet set], *answers = [NSMutableSet set];
    for (NSDictionary *event in events) {
        NSString *turn = ConversationString(event, @"turn_id");
        if (!turn.length) continue;
        if ([event[@"role"] isEqual:@"person"]) [questions addObject:turn];
        if ([event[@"role"] isEqual:@"agent"]) [answers addObject:turn];
    }
    NSMutableDictionary *recipients = [NSMutableDictionary dictionary];
    NSMutableDictionary *ended = [NSMutableDictionary dictionary];
    NSArray *turns = PageSessionRecordForTab(ui->_activeTab)[@"turns"];
    ui->_turnStatus = nil;
    for (NSDictionary *turn in turns) {
        NSString *tid = ConversationString(turn, @"id");
        NSString *name = SingleLineLabel(ConversationString(turn, @"recipientName"), 64);
        if (!name.length) name = ConversationString(turn, @"recipientSessionID");
        if (tid.length && name.length) recipients[tid] = name;
        NSString *state = ConversationString(turn, @"state");
        if (tid.length && ([state isEqual:@"expired"] || [state isEqual:@"disconnected"]))
            ended[tid] = PageTurnStateLabel(state);
        if (WaitingTurn(turn)) ui->_turnStatus = name.length ?
            [@"Waiting for reply · " stringByAppendingString:name] : @"Waiting for reply";
        if (!private && ConversationString(turn, @"recipientSessionID").length) continue;
        if (![questions containsObject:tid]) [history addObject:@{@"role":@"person", @"turn_id":tid, @"text":RequestSummary(turn)}];
        if ([turn[@"state"] isEqual:@"answered"] && ![answers containsObject:tid])
            [history addObject:@{@"role":@"agent", @"turn_id":tid, @"text":ConversationString(turn, @"answer")}];
    }
    if (history.count) { [history addObjectsFromArray:events]; events = history; }
    if (private) {
        for (NSDictionary *event in gPrivateQuestions.allValues) {
            if ([event[@"page_session_id"] isEqual:currentPage] && !event[@"reply"]) [events addObject:event];
        }
    }
    NSMutableSet *replied = [NSMutableSet set];
    for (NSDictionary *ev in events) {
        if (([ev[@"role"] isEqual:@"person"] || [ev[@"role"] isEqual:@"cancelled"]) && [ev[@"reply_to"] isKindOfClass:NSString.class]) [replied addObject:ev[@"reply_to"]];
    }
    NSString *pending = nil;
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    for (NSDictionary *ev in events) {
        NSString *role = [ev[@"role"] isKindOfClass:NSString.class] ? ev[@"role"] : @"";
        NSString *text = [ev[@"text"] isKindOfClass:NSString.class] ? ev[@"text"] : @"";
        NSString *tid = ConversationString(ev, @"turn_id");
        NSString *name = recipients[tid];
        NSString *label = name.length ? [@"Answer · " stringByAppendingString:name] : @"Agent";
        NSColor *roleColor = NSColor.secondaryLabelColor;
        if ([role isEqual:@"person"]) {
            label = @"You";
            roleColor = NSColor.systemBlueColor;
            // Keep delivery feedback on its own request. The original text
            // stays in place, even while someone is selecting it.
            if (ended[tid]) {
                AppendChatBlock(out,label,text,roleColor);
                NSString *status = name.length ? [NSString stringWithFormat:@"%@ · %@",ended[tid],name] : ended[tid];
                AppendChatBlock(out,status,@"",NSColor.systemOrangeColor);
                continue;
            }
        } else if ([role isEqual:@"question"]) {
            NSString *session = ConversationString(ev, @"sessionID");
            BOOL permission = [ev[@"kind"] isEqual:@"permission"];
            label = [NSString stringWithFormat:@"%@ · Session %@",
                permission ? [@"Permission: " stringByAppendingString:ConversationString(ev, @"capability")] : @"Agent question",
                session.length ? session : @"unknown"];
            roleColor = NSColor.systemOrangeColor;
            NSString *qid = [ev[@"id"] isKindOfClass:NSString.class] ? ev[@"id"] : @"";
            NSTimeInterval expires = [ev[@"expiresAt"] isKindOfClass:NSNumber.class] ? [ev[@"expiresAt"] doubleValue] : 0;
            if (!pending && qid.length && ![replied containsObject:qid] && expires > now && WaitingForReply(qid,private)) {
                pending = qid;
                label = [@"Open · ⌥⌘Y · " stringByAppendingString:label];
                ui->_chatPromptEvent = ev;
                ui->_chatPermission = permission;
                ui->_chatPromptExpiry = expires;
            }
            text = QuestionText(ev);
        } else if ([role isEqual:@"cancelled"]) { label = @"Cancelled"; }
        else if ([role isEqual:@"activity"]) { label = @"Activity"; }
        else if ([role isEqual:@"feedback"]) { label = @"Feedback"; roleColor = NSColor.systemOrangeColor; }
        else if ([role isEqual:@"work"]) { label = @"Work"; roleColor = NSColor.systemGreenColor; }
        AppendChatBlock(out, label, text, roleColor);
    }
    if (!events.count) {
        CrabClipDraft *clip = gClipDrafts[ui->_activeTab ?: @""];
        NSString *hint = StaleSnip(clip) ? @"Retake or remove the old snip. You can keep any note." :
            clip ? @"Review the attachment before sending." : @"Ask about this page or attach a Snip.";
        AppendChatBlock(out, @"", hint, NSColor.secondaryLabelColor);
    }
    if (![pending isEqual:ui->_chatPendingPrompt]) {
        ui->_questionDraft = nil;
        // Leave the editor and any marked text alone. An open review can
        // never follow the queue to a different person's request.
        NSAlert *review = ui->_questionSheet;
        if (review) {
            review.buttons[0].enabled = review.buttons[1].enabled = NO;
            review.buttons[2].title = @"Close";
            review.messageText = @"This question has closed.";
        }
    }
    ui->_chatPendingPrompt = pending;
    if (!pending) ui->_chatPromptEvent = nil;
    UpdateChatAction(ui);
    RefreshReadingText(ui->_chatText, out, [ui->_chatPage isEqual:currentPage], YES);
    ui->_chatPage = currentPage;
    if (ui->_chatRawInitialized && ui->_activeTab.length) ScheduleSavedConversationSync(ui, ui->_activeTab);
    ui->_chatRawInitialized = YES;
    if (ui->_pageThreadPanel.visible) RefreshPageThreadPanel(ui);
    else RefreshTabRows(ui,ui->_activeTab);
}

static NSString *AuditHexDigest(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    static const char hex[] = "0123456789abcdef";
    char out[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        out[i * 2] = hex[digest[i] >> 4];
        out[i * 2 + 1] = hex[digest[i] & 0x0f];
    }
    out[CC_SHA256_DIGEST_LENGTH * 2] = 0;
    return [NSString stringWithUTF8String:out];
}

static NSString *AuditArgumentsDigest(NSString *tool, NSArray<NSArray<NSString *> *> *args) {
    NSArray *sorted = [args sortedArrayUsingComparator:^NSComparisonResult(NSArray<NSString *> *a, NSArray<NSString *> *b) {
        return [a[0] compare:b[0]];
    }];
    NSMutableData *buf = [NSMutableData data];
    [buf appendData:[@"crab-audit-v1" dataUsingEncoding:NSUTF8StringEncoding]];
    [buf appendBytes:"\0" length:1];
    [buf appendData:[(tool ?: @"") dataUsingEncoding:NSUTF8StringEncoding]];
    [buf appendBytes:"\0" length:1];
    for (NSUInteger i = 0; i < sorted.count; i++) {
        NSArray<NSString *> *pair = sorted[i];
        if (i > 0) [buf appendBytes:"\0" length:1];
        [buf appendData:[(pair.count > 0 ? pair[0] : @"") dataUsingEncoding:NSUTF8StringEncoding]];
        [buf appendBytes:"=" length:1];
        [buf appendData:[(pair.count > 1 ? pair[1] : @"") dataUsingEncoding:NSUTF8StringEncoding]];
    }
    return AuditHexDigest(buf);
}

static void RecordPersonAudit(NSString *tool, NSArray<NSString *> *targetIds, NSArray<NSArray<NSString *> *> *args) {
    if (!gSupportPath.length || !tool.length) return;
    static NSDateFormatter *fmt = nil;
    if (!fmt) {
        fmt = [NSDateFormatter new];
        fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        fmt.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'";
        fmt.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
    }
    NSMutableArray *targets = [NSMutableArray array];
    for (id t in targetIds) if ([t isKindOfClass:NSString.class] && ((NSString *)t).length) [targets addObject:t];
    NSDictionary *entry = @{
        @"timestamp": [fmt stringFromDate:[NSDate date]],
        @"transport": @"person",
        @"tool": tool,
        @"argumentsDigest": AuditArgumentsDigest(tool, args ?: @[]),
        @"targetIDs": targets,
        @"outcome": @"allowed",
        @"initiator": @"person"
    };
    AppendPrivateLine([gSupportPath stringByAppendingPathComponent:@"audit.jsonl"], entry);
}


// Store the selection with the live page, never with persisted chat history.
@interface CrabReplyField : NSTextField
@property(nonatomic,weak) CrabWebView *editingPage;
@end
@implementation CrabReplyField
- (void)rememberSelection:(NSTextView *)editor {
    CrabWindowController *ui = (id)self.delegate;
    CrabWebView *page = self.editingPage;
    if (ui && page && page == ActiveBrowserPage(ui) && !editor.hasMarkedText &&
        editor.string.length && [editor.string isEqual:gChatDrafts[ui->_activeTab]])
        page.replySelection = [NSValue valueWithRange:editor.selectedRange];
}
- (void)textDidEndEditing:(NSNotification *)notification {
    // Selection-only moves don't trigger control:textShouldEndEditing:.
    [self rememberSelection:notification.object];
    self.editingPage = nil;
    [super textDidEndEditing:notification];
}
- (BOOL)becomeFirstResponder {
    if (![super becomeFirstResponder]) return NO;
    CrabWindowController *ui = (id)self.delegate;
    CrabWebView *page = ActiveBrowserPage(ui);
    self.editingPage = page;
    NSValue *saved = page.replySelection;
    NSTextView *editor = (id)self.currentEditor;
    if (editor && !editor.hasMarkedText) page.replySelection = nil;
    BOOL restore = saved && editor && !editor.hasMarkedText && NSMaxRange(saved.rangeValue) <= editor.string.length &&
        [editor.string isEqual:gChatDrafts[ui->_activeTab]];
    if (restore) editor.selectedRange = saved.rangeValue;
    FitChatDraft(ui);
    // AppKit can center a restored line between two half-visible rows.
    // Start at the first complete row if the selection still fits.
    NSRect visible = editor.visibleRect;
    if (restore && NSMinY(visible) > 0 && NSMaxY(visible) < NSHeight(editor.bounds) &&
        NSMaxRange(saved.rangeValue) < editor.string.length) {
        NSLayoutManager *layout = editor.layoutManager;
        CGFloat origin = editor.textContainerOrigin.y;
        CGFloat top = NSMinY(visible) - origin;
        NSUInteger first = [layout glyphIndexForPoint:NSMakePoint(0,top) inTextContainer:editor.textContainer];
        NSUInteger selected = [layout glyphIndexForCharacterAtIndex:saved.rangeValue.location];
        if (first < selected) {
            NSRange glyphs;
            NSRect row = [layout lineFragmentRectForGlyphAtIndex:first effectiveRange:&glyphs];
            if (NSMinY(row) < top && selected >= NSMaxRange(glyphs))
                [editor scrollPoint:NSMakePoint(NSMinX(visible),origin + NSMaxY(row))];
        }
    }
    return YES;
}
@end

static NSArray *SendableContexts(NSString *psid, BOOL private);

@interface CrabChatPrimaryButton : NSButton
@property(nonatomic) NSInteger pressedAction;
@end
@implementation CrabChatPrimaryButton
- (void)mouseDown:(NSEvent *)event {
    self.pressedAction = self.tag;
    [super mouseDown:event];
    self.pressedAction = 0;
}
@end

static void RecordChatEdit(CrabWindowController *ui, NSString *target);

static void ClearSentDraft(CrabWindowController *ui, NSString *tabId) {
    if (!tabId.length) return;
    gChatDrafts[tabId] = @"";
    [gDraftQuestions removeObjectForKey:tabId];
    [gChatDraftEdited addObject:tabId];
    if ([ui->_activeTab isEqual:tabId]) {
        ActiveBrowserPage(ui).replySelection = nil;
        ActiveBrowserPage(ui).draftRecipient = nil;
        ui->_chatInput.stringValue = @"";
        FitChatDraft(ui);
    }
    ScheduleSavedConversationSync(ui, tabId);
}

static void PreparePageRequest(CrabWindowController *ui, NSString *question, NSString *recipient);

// Menu review and the composer share one delivery path. A nil reply means
// the person chose Dismiss Question; no answer text is reserved.
static BOOL DeliverPrompt(CrabWindowController *ui, NSDictionary *event, NSString *text) {
    NSString *pending = ConversationString(event, @"id");
    NSString *page = ConversationString(event, @"page_session_id");
    RefreshCooperation();
    RefreshChatPane(ui);
    if (!pending.length || ![event isEqual:ui->_chatPromptEvent] || !PromptControlCurrent(event) ||
        ConversationNumber(event, @"expiresAt").doubleValue <= NSDate.date.timeIntervalSince1970 ||
        (page.length && ![page isEqual:[@"ps_" stringByAppendingString:ui->_activeTab ?: @""]])) {
        PanelNotice(ui->_window, @"This question is no longer waiting.");
        return NO;
    }
    if (text && (!text.length || [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 262144)) {
        PanelNotice(ui->_window, @"Enter a reply of up to 262,144 UTF-8 bytes.");
        return NO;
    }
    if ([event[@"kind"] isEqual:@"permission"] && ![@[@"approve", @"decline", @"cancel"] containsObject:text.lowercaseString]) {
        PanelNotice(ui->_window, @"Reply with Approve, Decline or Cancel to decide this permission.");
        return NO;
    }
    if (ActiveProfileIncognito(ui)) {
        BOOL recipientLive = NO;
        for (NSDictionary *session in ConnectedAgentSessions()) {
            if ([session[@"id"] isEqual:event[@"sessionID"]] && CanAnswerQuestions(session)) { recipientLive = YES; break; }
        }
        if (!recipientLive || ![gPrivateQuestions[pending] isEqual:event] || event[@"reply"] || !page.length) {
            PanelNotice(ui->_window, @"This question is no longer waiting.");
            return NO;
        }
        NSMutableDictionary *answered = [event mutableCopy];
        answered[@"reply"] = text ?: NSNull.null;
        gPrivateQuestions[pending] = answered;
        if (!WakePrivateRecipients()) {
            gPrivateQuestions[pending] = event;
            PanelNotice(ui->_window, @"The agent could not be reached. Try again.");
            return NO;
        }
    } else {
        NSString *path = PromptReplyPath(pending);
        if (!(text ? BNKFillPrivateReply(path, [text dataUsingEncoding:NSUTF8StringEncoding]) : BNKDismissPrivateReply(path))) {
            RefreshChatPane(ui);
            PanelNotice(ui->_window, [ui->_chatPendingPrompt isEqual:pending] ?
                @"Could not send the reply. Try again." : @"The question has closed.");
            return NO;
        }
        if (text) AppendChatLine(ui, @{@"role":@"person", @"text":text, @"reply_to":pending, @"page_session_id":page});
    }
    ui->_chatRaw = nil;
    RefreshChatPane(ui);
    return YES;
}

static void SendChatMessage(CrabWindowController *ui, NSString *raw) {
    if (!BrowserWindowReady(ui) || [(NSTextView *)ui->_chatInput.currentEditor hasMarkedText]) return;
    NSString *text = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *pending = ui->_chatPendingPrompt;
    // Keep the target of a draft fixed through asynchronous inbox changes.
    // Only a new draft can answer a newly arrived question.
    NSString *target = ui->_activeTab ? gDraftQuestions[ui->_activeTab] : nil;
    if (target && !target.length) pending = nil;
    if (target.length && ![target isEqual:pending]) {
        PanelNotice(ui->_window, @"The question you were answering has closed. Your draft is still here. Clear it to start a new reply.");
        return;
    }
    if (gClipDrafts[ui->_activeTab ?: @""]) return;
    if (!text.length && !ui->_chatContextRows.count) return;
    if (!pending.length) {
        PreparePageRequest(ui, text, nil);
        return;
    }
    if (DeliverPrompt(ui, ui->_chatPromptEvent, text)) ClearSentDraft(ui, ui->_activeTab);
}

static void LayoutPanes(CrabWindowController *ui);
static NSMenuItem *gSidebarMenu, *gAgentPaneMenu;

static void UpdatePaneCommand(NSButton *button, NSMenuItem *item, NSString *title) {
    button.toolTip = button.accessibilityLabel = title;
    item.title = title;
}

static void UpdatePaneCommands(CrabWindowController *ui) {
    BOOL front = ui == FrontWindow();
    UpdatePaneCommand(ui->_sidebarToggle, front ? gSidebarMenu : nil,
        ui->_sidebarView.hidden ? @"Show Sidebar" : @"Hide Sidebar");
    UpdatePaneCommand(ui->_agentToggle, front ? gAgentPaneMenu : nil,
        ui->_chatPane.hidden ? @"Show Agent" : @"Hide Agent");
}

// Keep the pane contents at their natural width, even offscreen. Collapsing
// their children to zero would rewrap text and lose the reader's position.
static void UpdateChatVisibility(CrabWindowController *ui) {
    if (!ui->_chatPane || !ui->_window || !ui->_sidebarInset) return;
    BOOL sidebar = !ui->_sidebarCollapsed, agent = !ui->_agentHidden;
    if (sidebar && agent && ui->_window.contentView.bounds.size.width < 1150) {
        agent = ui->_agentFirst || ui->_chatInput.currentEditor != nil;
        sidebar = !agent;
    }
    ui->_sidebarView.hidden = ui->_sidebarDividerView.hidden = !sidebar;
    ui->_chatPane.hidden = ui->_chatDivider.hidden = !agent;
    ui->_sidebarInset.constant = sidebar ? 0 : -250;
    ui->_agentInset.constant = agent ? 0 : 300;
    [ui->_window.contentView layoutSubtreeIfNeeded];
    LayoutPanes(ui);
    UpdatePaneCommands(ui);
}

static NSString *LibraryStore(NSDictionary *op) {
    NSString *kind = op[@"kind"];
    if ([kind isEqual:@"download_record"] || [kind isEqual:@"downloads_remove"]) return @"downloads";
    if ([kind isEqual:@"history_add"] || [kind isEqual:@"history_remove"]) return @"history";
    if ([kind isEqual:@"bookmark_add"] || [kind isEqual:@"bookmark_remove"] || [kind isEqual:@"bookmark_rename"]) return @"bookmarks";
    return nil;
}

// Coalesce rapid changes without continually pushing a save into the future.
static void WorkspaceChanged(void) {
    if (!gRestoringWindows && !gSaving && !gClosed && !gCheckpointDue && gPatchPath.length)
        gCheckpointDue = NSProcessInfo.processInfo.systemUptime + 1;
}

static void AppendOp(NSDictionary *op) {
    if (!op || [op[@"incognito"] boolValue]) return;
    NSString *owner = op[@"profile_id"];
    if (!owner && op[@"tab_id"]) owner = FindTabOwner(op[@"tab_id"])[@"profileId"];
    for (NSDictionary *profile in gProfiles) {
        if (![profile[@"isIncognito"] boolValue]) continue;
        if ([profile[@"id"] isEqual:owner]) return;
        if (op[@"space_id"] && [[profile[@"spaces"] valueForKey:@"id"] containsObject:op[@"space_id"]]) return;
    }
    if (!gOps) gOps = [NSMutableArray array];
    if (LibraryStore(op)) {
        NSMutableDictionary *edit = op.mutableCopy;
        edit[@"sequence"] = @(++gLibrarySequence);
        op = edit.copy;
        gLibraryPending = YES;
    }
    WorkspaceChanged();
    [gOps addObject:op];
}

typedef uint64_t (*MetadataPolicy)(const void *, size_t, uint64_t);
static MetadataPolicy gRememberMetadata;

static BOOL TransientMetadata(NSString *text, BOOL title) {
    if (![text isKindOfClass:NSString.class] || !text.length) return NO;
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    return !bytes || !gRememberMetadata || !gRememberMetadata(bytes.bytes,bytes.length,title);
}

static BOOL TransientAddress(NSString *url) {
    return TransientMetadata(url, NO);
}

static NSString *PageTitle(NSString *title) {
    if (![title isKindOfClass:NSString.class]) return @"";
    return TransientMetadata(title, YES) ? @"Sign in" : title;
}

// WebKit publishes the destination in URL before a server responds. The
// current history item still identifies the displayed document then.
static NSString *CommittedAddress(WKWebView *web) {
    NSURL *url = web.loading ? web.backForwardList.currentItem.URL : web.URL;
    return url.absoluteString;
}

// A site can change its URL and title independently. Filter the live title
// before it becomes a tab label, a review prompt or a saved visit.
static NSString *WebTitle(WKWebView *web, NSString *fallback) {
    if (TransientAddress(web.URL.absoluteString)) return @"Sign in";
    NSString *title = web.title;
    return PageTitle(title.length ? title : fallback);
}

static BOOL CanSaveWebURL(NSString *url) {
    if (!url.length) return NO;
    return ([url hasPrefix:@"http://"] || [url hasPrefix:@"https://"]) && !TransientAddress(url);
}

// The native editor also reads conversations written by earlier versions.
// Scrub page-supplied metadata on decoded copies, preserving text and drafts.
static void OmitSignInMetadata(NSMutableDictionary *row) {
    if (![row isKindOfClass:NSMutableDictionary.class]) return;
    if (TransientAddress(row[@"url"])) {
        row[@"url"] = @"about:blank";
        row[@"title"] = @"Sign in";
    } else if (TransientMetadata(row[@"title"], YES)) row[@"title"] = @"Sign in";
}

static void OmitConversationSignIns(NSDictionary *record) {
    if (![record isKindOfClass:NSDictionary.class]) return;
    OmitSignInMetadata((id)record);
    OmitSignInMetadata(record[@"context"]);
    NSArray *contexts = record[@"sharedContexts"];
    if ([contexts isKindOfClass:NSArray.class])
        for (NSMutableDictionary *context in contexts) OmitSignInMetadata(context);
}


static NSString *PageSessionsPath(void) {
    if (!gSupportPath.length) return @"";
    return [gSupportPath stringByAppendingPathComponent:@"page-sessions.json"];
}

// Page requests can change in other processes. Keep the read version with
// each edit and compare it under the same sibling lock as the Blood provider.
static NSDictionary *gPageSnapshot, *gPageStamp;
static NSDate *gNextPageExpiry;
static NSMutableDictionary *gPrivatePageSessions;
static BOOL WritePrivateJSON(NSString *path, id root);

static NSDictionary *StoreStamp(NSString *path) {
    NSDictionary *file = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    return file ? @{@"i":file[NSFileSystemFileNumber], @"size":file[NSFileSize], @"time":file[NSFileModificationDate]} : @{};
}

static NSMutableDictionary *LoadPageSessionsRoot(void) {
    NSString *path = PageSessionsPath();
    NSDictionary *stamp = StoreStamp(path);
    if (stamp.count && [stamp isEqual:gPageStamp] && gPageSnapshot) return [gPageSnapshot mutableCopy];
    NSData *data;
    if (!BNKReadStore(path, 16 * 1024 * 1024, &data)) return nil;
    id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    if (data && (![obj isKindOfClass:NSDictionary.class] || ![obj[@"sessions"] isKindOfClass:NSArray.class])) return nil;
    NSArray *sessions = obj[@"sessions"] ?: @[];
    for (id session in sessions) {
        if (![session isKindOfClass:NSDictionary.class] || (session[@"isPrivate"] && ![session[@"isPrivate"] isEqual:@NO]) ||
            ![session[@"turns"] isKindOfClass:NSArray.class]) return nil;
        OmitConversationSignIns(session);
        for (id turn in session[@"turns"]) {
            if (![turn isKindOfClass:NSDictionary.class]) return nil;
            OmitConversationSignIns(turn);
        }
    }
    gPageStamp = stamp;
    gPageSnapshot = @{@"sessions":sessions, @"base":data ?: NSNull.null};
    return [gPageSnapshot mutableCopy];
}

static BOOL SavePageSessionsRoot(NSDictionary *root) {
    NSString *path = PageSessionsPath();
    if (!path.length || !root[@"base"]) return NO;
    BOOL saved = BNKWithStoreLock(path, ^BOOL{
        NSData *now;
        if (!BNKReadStore(path, 16 * 1024 * 1024, &now)) return NO;
        if (![(now ?: NSNull.null) isEqual:root[@"base"]]) return NO;
        if ([root[@"sessions"] count] > 100) return NO;
        NSData *encoded = [NSJSONSerialization dataWithJSONObject:@{@"sessions":root[@"sessions"]} options:0 error:nil];
        return encoded.length && encoded.length <= 16 * 1024 * 1024 && BNKWritePrivateData(path, encoded);
    });
    gPageStamp = nil;
    return saved;
}

static NSArray *SharedContextsForSession(NSString *psid, BOOL isPrivate) {
    if (!psid.length) return @[];
    if (isPrivate) {
        NSArray *rows = gPrivateSharedContexts[psid];
        return [rows isKindOfClass:NSArray.class] ? rows : @[];
    }
    NSMutableDictionary *root = LoadPageSessionsRoot();
    for (NSDictionary *s in root[@"sessions"]) {
        if ([s isKindOfClass:NSDictionary.class] && [s[@"id"] isEqual:psid]) {
            return [s[@"sharedContexts"] isKindOfClass:NSArray.class] ? s[@"sharedContexts"] : @[];
        }
    }
    return @[];
}

static BOOL SaveSharedContextsForSession(NSString *psid, NSArray *contexts, BOOL isPrivate, NSDictionary *targetTab, NSString *profileId, NSString *title, NSString *url) {
    if (!psid.length) return NO;
    NSMutableArray *bounded = [NSMutableArray array];
    for (NSDictionary *c in contexts) if ([c isKindOfClass:NSDictionary.class]) [bounded addObject:c];
    if (bounded.count > 8) [bounded removeObjectsInRange:NSMakeRange(0, bounded.count - 8)];
    if (isPrivate) {
        if (!gPrivateSharedContexts) gPrivateSharedContexts = [NSMutableDictionary dictionary];
        gPrivateSharedContexts[psid] = bounded;
        return YES;
    }
    NSMutableDictionary *root = LoadPageSessionsRoot();
    if (!root) return NO;
    NSMutableArray *sessions = [NSMutableArray arrayWithArray:root[@"sessions"]];
    NSMutableDictionary *session = nil;
    NSUInteger foundIdx = NSNotFound;
    for (NSUInteger i = 0; i < sessions.count; i++) {
        if ([sessions[i] isKindOfClass:NSDictionary.class] && [sessions[i][@"id"] isEqual:psid]) {
            session = [sessions[i] mutableCopy];
            foundIdx = i;
            break;
        }
    }
    if (!session) {
        session = [NSMutableDictionary dictionaryWithDictionary:@{
            @"id": psid,
            @"tabId": targetTab[@"id"] ?: @"",
            @"profileId": profileId ?: @"",
            @"title": @"",
            @"url": @"",
            @"isPrivate": @NO,
            @"turns": [NSMutableArray array],
            @"sharedContexts": [NSMutableArray array],
            @"lastActiveAt": @0
        }];
    }
    if (title.length) session[@"title"] = title;
    if (url.length) session[@"url"] = url;
    OmitSignInMetadata(session);
    NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
    session[@"lastActiveAt"] = now;
    session[@"sharedContexts"] = bounded;
    if (foundIdx != NSNotFound) sessions[foundIdx] = session; else [sessions addObject:session];
    if (sessions.count > 100) {
        for (NSDictionary *t in sessions.firstObject[@"turns"]) if (WaitingTurn(t)) return NO;
        [sessions removeObjectAtIndex:0];
    }
    root[@"sessions"] = sessions;
    return SavePageSessionsRoot(root);
}

static void RefreshChatContextStrip(CrabWindowController *ui);

static void MarkSharedContextsStaleForTab(CrabWindowController *ui, NSString *tabId, NSString *reason) {
    if (!tabId.length) return;
    NSNumber *gen = gTabDocumentVersions[tabId];
    NSString *currentURL = @"";
    WKWebView *web = gViews[tabId];
    if (web) currentURL = web.URL.absoluteString ?: @"";
    if (!currentURL.length) currentURL = TabForId(ui, tabId)[@"url"] ?: @"";
    BOOL force = [reason isEqualToString:@"tab_closed"] || [reason isEqualToString:@"profile_deleted"];
    NSMutableArray *audits = [NSMutableArray array];
    if (gSupportPath.length) {
        NSMutableDictionary *root = LoadPageSessionsRoot();
        NSMutableArray *sessions = [NSMutableArray arrayWithArray:root[@"sessions"] ?: @[]];
        BOOL changed = NO;
        for (NSUInteger si = 0; si < sessions.count; si++) {
            NSDictionary *s = sessions[si];
            if (![s isKindOfClass:NSDictionary.class]) continue;
            NSArray *contexts = [s[@"sharedContexts"] isKindOfClass:NSArray.class] ? s[@"sharedContexts"] : @[];
            if (!contexts.count) continue;
            NSMutableArray *updated = [NSMutableArray array];
            BOOL sessionChanged = NO;
            for (NSDictionary *c in contexts) {
                NSMutableDictionary *cm = [c mutableCopy];
                if ([cm[@"tabId"] isEqual:tabId] && ![cm[@"stale"] boolValue]) {
                    BOOL versionChanged = gen && [cm[@"documentVersion"] isKindOfClass:NSNumber.class] &&
                        [cm[@"documentVersion"] unsignedLongLongValue] != [gen unsignedLongLongValue];
                    BOOL urlChanged = currentURL.length && [cm[@"url"] isKindOfClass:NSString.class] &&
                        ![(NSString *)cm[@"url"] isEqualToString:currentURL];
                    if (force || versionChanged || urlChanged) {
                        cm[@"stale"] = @YES;
                        sessionChanged = YES;
                        changed = YES;
                        [audits addObject:@{@"pageSessionId": s[@"id"] ?: @"", @"tabId": tabId, @"contextId": cm[@"id"] ?: @""}];
                    }
                }
                [updated addObject:cm];
            }
            if (sessionChanged) {
                NSMutableDictionary *sm = [s mutableCopy];
                sm[@"sharedContexts"] = updated;
                sessions[si] = sm;
            }
        }
        if (changed) {
            root[@"sessions"] = sessions;
            if (!SavePageSessionsRoot(root)) {
                // A concurrent answer must not resurrect a superseded snapshot.
                // The delivery path also compares generation and URL directly.
                [audits removeAllObjects];
                if (![reason isEqual:@"retry"]) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                        MarkSharedContextsStaleForTab(ui, tabId, @"retry");
                    });
                }
            }
        }
    }
    if (gPrivateSharedContexts.count) {
        for (NSString *psid in gPrivateSharedContexts.allKeys) {
            NSArray *contexts = gPrivateSharedContexts[psid];
            if (![contexts isKindOfClass:NSArray.class]) continue;
            NSMutableArray *updated = [NSMutableArray array];
            BOOL sessionChanged = NO;
            for (NSDictionary *c in contexts) {
                NSMutableDictionary *cm = [c mutableCopy];
                if ([cm[@"tabId"] isEqual:tabId] && ![cm[@"stale"] boolValue]) {
                    BOOL versionChanged = gen && [cm[@"documentVersion"] isKindOfClass:NSNumber.class] &&
                        [cm[@"documentVersion"] unsignedLongLongValue] != [gen unsignedLongLongValue];
                    BOOL urlChanged = currentURL.length && [cm[@"url"] isKindOfClass:NSString.class] &&
                        ![(NSString *)cm[@"url"] isEqualToString:currentURL];
                    if (force || versionChanged || urlChanged) {
                        cm[@"stale"] = @YES;
                        sessionChanged = YES;
                        [audits addObject:@{@"pageSessionId": psid, @"tabId": tabId, @"contextId": cm[@"id"] ?: @""}];
                    }
                }
                [updated addObject:cm];
            }
            if (sessionChanged) gPrivateSharedContexts[psid] = updated;
        }
    }
    for (NSDictionary *a in audits) {
        if (gPrivateSharedContexts[a[@"pageSessionId"]]) continue;
        RecordPersonAudit(@"invalidate_page_context", @[a[@"pageSessionId"] ?: @"", a[@"tabId"] ?: @""],
            @[@[@"context_id", a[@"contextId"] ?: @""], @[@"page_session_id", a[@"pageSessionId"] ?: @""], @[@"tab_id", a[@"tabId"] ?: @""]]);
    }
    if (audits.count) {
        RefreshChatContextStrip(ui);
        if (ui->_pageThreadPanel.visible) RefreshPageThreadPanel(ui);
    }
}

static void RefreshChatContextStrip(CrabWindowController *ui) {
    if (!ui->_chatContextStack) return;
    BOOL isPrivate = ActiveProfileIncognito(ui);
    NSString *tabId = ui->_activeTab ?: @"";
    NSString *psid = tabId.length ? [@"ps_" stringByAppendingString:tabId] : @"";
    NSArray *contexts = tabId.length ? SharedContextsForSession(psid, isPrivate) : @[];
    WKWebView *web = tabId.length ? gViews[tabId] : nil;
    NSDictionary *tab = tabId.length ? TabForId(ui, tabId) : nil;
    NSString *ownUrl = web.URL.absoluteString ?: (tab[@"url"] ?: @"");
    NSString *ownTitle = WebTitle(web, tab[@"title"] ?: ownUrl);
    NSData *ctxData = [NSJSONSerialization dataWithJSONObject:contexts options:0 error:nil];
    NSString *ctxJson = ctxData ? [[NSString alloc] initWithData:ctxData encoding:NSUTF8StringEncoding] : @"";
    NSString *signature = [NSString stringWithFormat:@"%@|%@|%@|%d|%@", tabId, ownTitle, ownUrl, isPrivate ? 1 : 0, ctxJson];
    if (ui->_chatContextSignature && [ui->_chatContextSignature isEqualToString:signature]) return;
    ui->_chatContextSignature = signature;
    ui->_chatContextRows = [contexts copy];
    for (NSView *v in ui->_chatContextStack.arrangedSubviews.copy) {
        [ui->_chatContextStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    ui->_sharePageButton.enabled = (tabId.length > 0);
    ui->_contextScroll.hidden = !tabId.length || ui->_workSwitcher.selectedSegment == 1;
    ui->_contextHeight.constant = 0;
    for (NSView *old in ui->_clipHost.subviews.copy) [old removeFromSuperview];
    NSView *clips = ClipDraftRow(ui);
    ui->_emptyClipHeight.active = !clips;
    if (clips) {
        [ui->_clipHost addSubview:clips];
        clips.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[
            [clips.leadingAnchor constraintEqualToAnchor:ui->_clipHost.leadingAnchor],
            [clips.trailingAnchor constraintEqualToAnchor:ui->_clipHost.trailingAnchor],
            [clips.topAnchor constraintEqualToAnchor:ui->_clipHost.topAnchor],
            [clips.bottomAnchor constraintEqualToAnchor:ui->_clipHost.bottomAnchor],
        ]];
    }
    if (!tabId.length) { UpdateChatAction(ui); return; }
    NSMutableArray<NSView *> *rows = [NSMutableArray array];
    NSView *ownRow = [[NSView alloc] initWithFrame:NSZeroRect];
    ownRow.translatesAutoresizingMaskIntoConstraints = NO;
    NSTextField *ownLabel = [NSTextField labelWithString:[NSString stringWithFormat:@"This page · %@", ownTitle.length ? ownTitle : @"Untitled"]];
    ownLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
    ownLabel.textColor = NSColor.labelColor;
    ownLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    ownLabel.maximumNumberOfLines = 1;
    ownLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [ownLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    if (ownUrl.length) ownLabel.toolTip = ownUrl;
    [ownRow addSubview:ownLabel];
    [ownRow.heightAnchor constraintEqualToConstant:18].active = YES;
    [ownLabel.leadingAnchor constraintEqualToAnchor:ownRow.leadingAnchor].active = YES;
    [ownLabel.trailingAnchor constraintLessThanOrEqualToAnchor:ownRow.trailingAnchor].active = YES;
    [ownLabel.centerYAnchor constraintEqualToAnchor:ownRow.centerYAnchor].active = YES;
    [rows addObject:ownRow];
    for (NSUInteger i = 0; i < contexts.count; i++) {
        NSDictionary *ctx = contexts[i];
        BOOL stale = [ctx[@"stale"] boolValue];
        NSString *title = [ctx[@"title"] isKindOfClass:NSString.class] && ((NSString *)ctx[@"title"]).length ? ctx[@"title"] :
            ([ctx[@"url"] isKindOfClass:NSString.class] && ((NSString *)ctx[@"url"]).length ? ctx[@"url"] : @"Shared page");
        NSString *text = stale ? [NSString stringWithFormat:@"From the previous page · %@", title] : [NSString stringWithFormat:@"Attached · %@", title];
        NSView *row = [[NSView alloc] initWithFrame:NSZeroRect];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        NSTextField *label = [NSTextField labelWithString:text];
        label.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        label.textColor = NSColor.labelColor;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.maximumNumberOfLines = 1;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        if ([ctx[@"url"] isKindOfClass:NSString.class]) label.toolTip = stale ? [NSString stringWithFormat:@"%@ — Excluded from new requests. Remove this excerpt and share the page again to update it.", ctx[@"url"]] : ctx[@"url"];
        [row addSubview:label];
        NSButton *remove = [NSButton buttonWithTitle:@"×" target:ui action:NSSelectorFromString(@"removeSharedContext:")];
        remove.bezelStyle = NSBezelStyleInline;
        remove.bordered = NO;
        remove.tag = (NSInteger)i;
        remove.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
        remove.contentTintColor = NSColor.secondaryLabelColor;
        remove.toolTip = @"Remove shared page context";
        [remove setAccessibilityLabel:@"Remove shared page context"];
        remove.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:remove];
        [row.heightAnchor constraintEqualToConstant:18].active = YES;
        [label.leadingAnchor constraintEqualToAnchor:row.leadingAnchor].active = YES;
        [label.centerYAnchor constraintEqualToAnchor:row.centerYAnchor].active = YES;
        [remove.trailingAnchor constraintEqualToAnchor:row.trailingAnchor].active = YES;
        [remove.centerYAnchor constraintEqualToAnchor:row.centerYAnchor].active = YES;
        [remove.widthAnchor constraintEqualToConstant:18].active = YES;
        [remove.heightAnchor constraintEqualToConstant:18].active = YES;
        [label.trailingAnchor constraintLessThanOrEqualToAnchor:remove.leadingAnchor constant:-4].active = YES;
        [rows addObject:row];
    }
    for (NSView *row in rows) {
        [ui->_chatContextStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:ui->_chatContextStack.widthAnchor].active = YES;
    }
    ui->_contextHeight.constant = MIN(104, ui->_chatContextStack.fittingSize.height);
    UpdateChatAction(ui);
}

static void ShareTabWithPageChat(CrabWindowController *ui, NSString *sourceTabId, NSString *targetTabId) {
    if (!BrowserWindowReady(ui) || !sourceTabId.length || ![targetTabId isEqual:ui->_activeTab]) return;
    NSDictionary *sourceOwner = FindTabOwner(sourceTabId);
    NSDictionary *targetOwner = FindTabOwner(targetTabId);
    if (!sourceOwner || !targetOwner) {
        PanelNotice(ui->_window, @"That page is not open in this window.");
        return;
    }
    NSString *profileId = targetOwner[@"profileId"] ?: @"";
    if (![sourceOwner[@"profileId"] ?: @"" isEqual:profileId]) {
        PanelNotice(ui->_window, @"Shared page context must come from the same profile.");
        return;
    }
    BOOL isPrivate = [targetOwner[@"isIncognito"] boolValue];
    if ([sourceOwner[@"isIncognito"] boolValue] != isPrivate) {
        PanelNotice(ui->_window, @"Shared page context cannot cross private and persistent profiles.");
        return;
    }
    WKWebView *web = gViews[sourceTabId];
    if (!web) {
        PanelNotice(ui->_window, @"That page is not loaded in this window.");
        return;
    }
    NSString *expectedURL = web.URL.absoluteString ?: @"";
    if (TransientAddress(expectedURL)) { PanelNotice(ui->_window, @"Finish signing in before sharing this page."); return; }
    NSString *sourceProfile = sourceOwner[@"profileId"] ?: @"";
    NSString *sourceSpace = sourceOwner[@"spaceId"] ?: @"";
    NSNumber *docVersion = gTabDocumentVersions[sourceTabId] ?: @0;
    NSNumber *targetVersion = gTabDocumentVersions[targetTabId] ?: @0;
    WKWebView *targetWeb = gViews[targetTabId];
    NSString *targetAddress = targetWeb.URL.absoluteString ?: @"";
    ++ui->_captureIntent;
    InteractionCheck current = TrackInteraction(ui, ui->_window, nil);
    NSString *psid = [@"ps_" stringByAppendingString:targetTabId];
    NSString *script = @"(function(){var t=document.body?(document.body.innerText||''):'';var cap=t.slice(0,8000);return JSON.stringify({url:location.href||'',title:document.title||'',text:cap,ready:document.readyState||''});})()";
    [web evaluateJavaScript:script inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!current() || !BrowserWindowReady(ui) || targetWeb != gViews[targetTabId] ||
                ![targetAddress isEqual:targetWeb.URL.absoluteString ?: @""] ||
                ![targetVersion isEqual:gTabDocumentVersions[targetTabId] ?: @0] ||
                web != gViews[sourceTabId] || ![expectedURL isEqual:web.URL.absoluteString ?: @""] ||
                ![docVersion isEqual:gTabDocumentVersions[sourceTabId] ?: @0]) return;
            if (error || ![result isKindOfClass:NSString.class]) {
                PanelNotice(ui->_window, @"The page could not be read for sharing.");
                return;
            }
            NSData *data = [(NSString *)result dataUsingEncoding:NSUTF8StringEncoding];
            id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (![parsed isKindOfClass:NSDictionary.class]) {
                PanelNotice(ui->_window, @"The page could not be read for sharing.");
                return;
            }
            NSDictionary *nowOwner = FindTabOwner(sourceTabId);
            NSString *nowProfile = nowOwner ? (nowOwner[@"profileId"] ?: @"") : @"";
            NSString *nowSpace = nowOwner ? (nowOwner[@"spaceId"] ?: @"") : @"";
            if (!nowOwner || ![nowProfile isEqual:sourceProfile] || ![nowSpace isEqual:sourceSpace] ||
                [nowOwner[@"isIncognito"] boolValue] != isPrivate) return;
            NSString *url = [parsed[@"url"] isKindOfClass:NSString.class] ? parsed[@"url"] : @"";
            if (TransientAddress(url)) { PanelNotice(ui->_window, @"Finish signing in before sharing this page."); return; }
            NSString *title = PageTitle(parsed[@"title"]);
            NSString *text = [parsed[@"text"] isKindOfClass:NSString.class] ? parsed[@"text"] : @"";
            if (web.loading || [parsed[@"ready"] isEqual:@"loading"] || ![expectedURL isEqual:url]) {
                PanelNotice(ui->_window, @"The page was still loading or changed before it could be shared.");
                return;
            }
            NSDictionary *nowTarget = FindTabOwner(targetTabId);
            if (!nowTarget || ![nowTarget[@"profileId"] ?: @"" isEqual:profileId]) return;
            if ([nowTarget[@"isIncognito"] boolValue] != isPrivate) return;
            text = Excerpt(text, 8000);
            NSString *cid = UniqueUIId(@"sc");
            NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
            NSMutableDictionary *ctx = [@{
                @"id": cid,
                @"tabId": sourceTabId,
                @"url": url,
                @"title": title,
                @"text": text,
                @"documentVersion": @([docVersion unsignedLongLongValue]),
                @"stale": @NO,
                @"createdAt": now
            } mutableCopy];
            NSArray *existing = SharedContextsForSession(psid, isPrivate);
            NSMutableArray *updated = [NSMutableArray arrayWithArray:existing];
            [updated addObject:ctx];
            NSDictionary *targetTab = TabForId(ui, targetTabId);
            NSString *targetTitle = WebTitle(targetWeb, targetTab[@"title"] ?: @"");
            NSString *targetURL = targetWeb.URL.absoluteString ?: (targetTab[@"url"] ?: @"");
            if (!SaveSharedContextsForSession(psid, updated, isPrivate, targetTab, profileId, targetTitle, targetURL)) {
                PanelNotice(ui->_window, @"Could not save the shared page context.");
                return;
            }
            if (!isPrivate) RecordPersonAudit(@"share_page_context", @[psid, sourceTabId], @[
                @[@"context_id", cid],
                @[@"page_session_id", psid],
                @[@"tab_id", sourceTabId]
            ]);
            RefreshChatContextStrip(ui);
        });
    }];
}


static void SelectTab(CrabWindowController *ui, NSString *tabId);

static const NSUInteger kSavedMaxThreads = 100;
static const NSUInteger kSavedMaxRequests = 100;
static const NSUInteger kSavedMaxBytes = 16 * 1024 * 1024;

static NSString *ConversationString(NSDictionary *dict, NSString *key) {
    if (![dict isKindOfClass:NSDictionary.class]) return @"";
    id value = dict[key];
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSNumber *ConversationNumber(NSDictionary *dict, NSString *key) {
    if (![dict isKindOfClass:NSDictionary.class]) return @0;
    id value = dict[key];
    return [value isKindOfClass:NSNumber.class] ? value : @0;
}

static NSString *ConversationsPath(void) {
    if (!gSupportPath.length) return @"";
    return [gSupportPath stringByAppendingPathComponent:@"conversations.json"];
}

static NSMutableArray<NSMutableDictionary *> *NormalizeSavedThreads(NSArray *rawThreads) {
    NSMutableArray *out = [NSMutableArray array];
    for (id item in rawThreads ?: @[]) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *thread = item;
        if ([thread[@"isPrivate"] boolValue]) continue;
        NSString *tid = ConversationString(thread, @"id");
        if (!tid.length) continue;
        NSMutableDictionary *tm = [thread mutableCopy];
        NSArray *rawRequests = [tm[@"requests"] isKindOfClass:NSArray.class] ? tm[@"requests"] : @[];
        NSMutableArray *requests = [NSMutableArray array];
        for (id ri in rawRequests) {
            if (![ri isKindOfClass:NSDictionary.class]) continue;
            NSMutableDictionary *rm = [ri mutableCopy];
            NSString *state = ConversationString(rm, @"state");
            if (!state.length || [state isEqualToString:@"pending"] || [state isEqualToString:@"received"]) rm[@"state"] = @"disconnected";
            if (![rm[@"answerMode"] isKindOfClass:NSString.class] || !((NSString *)rm[@"answerMode"]).length) rm[@"answerMode"] = @"full_answer";
            if (![rm[@"sourceQuotes"] isKindOfClass:NSArray.class]) rm[@"sourceQuotes"] = @[];
            if (![rm[@"context"] isKindOfClass:NSDictionary.class]) rm[@"context"] = @{};
            [requests addObject:rm];
        }
        tm[@"requests"] = requests;
        if (!ConversationNumber(tm, @"revision").unsignedIntegerValue) tm[@"revision"] = @1;
        if (![tm[@"draft"] isKindOfClass:NSString.class]) tm[@"draft"] = @"";
        if (![tm[@"context"] isKindOfClass:NSDictionary.class]) tm[@"context"] = @{};
        [out addObject:tm];
    }
    return out;
}

static NSString *ValidateConversationsRoot(NSDictionary *root);

static NSString *ReadConversationsRoot(NSMutableDictionary **outRoot, BOOL preserveDamage) {
    *outRoot = nil;
    NSString *path = ConversationsPath();
    NSData *data;
    if (!BNKReadStore(path, 64 * 1024 * 1024, &data))
        return @"Couldn’t read conversations.json. Check permissions and the size of the archive.";
    if (!data) {
        *outRoot = [@{@"schemaVersion":@1, @"threads":@[]} mutableCopy];
        return nil;
    }
    id obj = data.length <= kSavedMaxBytes ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    NSNumber *version = [obj isKindOfClass:NSDictionary.class] ? ConversationNumber(obj, @"schemaVersion") : nil;
    NSString *reason = nil;
    if (data.length > kSavedMaxBytes) reason = @"The saved conversation archive exceeds 16 MiB.";
    else if (version.integerValue > 1) reason = @"The saved conversation archive uses a newer format.";
    else if (![version isEqual:@1] || CFGetTypeID((__bridge CFTypeRef)version) == CFBooleanGetTypeID())
        reason = @"The saved conversation archive is damaged.";
    else reason = ValidateConversationsRoot(obj);
    if (reason.length) {
        if (!preserveDamage) return reason;
        if (!BNKPreserveStore(path, data)) return @"Couldn’t back up conversations.json. The original is untouched. Check permissions and free space.";
        return [reason stringByAppendingString:@" A recovery copy is in the support folder. Saving is paused."];
    }
    for (NSDictionary *thread in obj[@"threads"]) {
        OmitConversationSignIns(thread);
        for (NSDictionary *request in thread[@"requests"]) OmitConversationSignIns(request);
    }
    *outRoot = [obj mutableCopy];
    return nil;
}

static void LoadSavedConversationsFromDisk(void) {
    NSMutableDictionary *root = nil;
    NSString *err = ReadConversationsRoot(&root, YES);
    gConversationsArchiveError = err;
    if (err.length) {
        gSavedConversations = [NSMutableArray array];
        return;
    }
    NSArray *raw = [root[@"threads"] isKindOfClass:NSArray.class] ? root[@"threads"] : @[];
    gSavedConversations = NormalizeSavedThreads(raw);
}

static NSDictionary *FindSavedThreadInArchive(NSArray *threads, NSString *psid, NSString *profileId) {
    if (!psid.length) return nil;
    for (NSDictionary *thread in threads ?: @[]) {
        if (![thread isKindOfClass:NSDictionary.class]) continue;
        if (![ConversationString(thread, @"id") isEqualToString:psid]) continue;
        if (profileId.length && ![ConversationString(thread, @"profileId") isEqualToString:profileId]) continue;
        return thread;
    }
    return nil;
}

static NSDictionary *SourceFromConversationContext(NSDictionary *ctx, NSString *fallbackTabId) {
    NSDictionary *c = [ctx isKindOfClass:NSDictionary.class] ? ctx : @{};
    NSString *tabId = ConversationString(c, @"tabId");
    if (!tabId.length) tabId = fallbackTabId ?: @"";
    return @{
        @"tabId": tabId,
        @"url": ConversationString(c, @"url"),
        @"title": ConversationString(c, @"title"),
        @"text": ConversationString(c, @"text"),
        @"selectedText": ConversationString(c, @"selectedText"),
        @"documentVersion": ConversationNumber(c, @"documentVersion")
    };
}

static NSMutableDictionary *SavedRequestFromTurn(NSDictionary *turn, NSString *fallbackTabId) {
    NSString *state = ConversationString(turn, @"state");
    if (!state.length || [state isEqualToString:@"pending"] || [state isEqualToString:@"received"]) state = @"disconnected";
    NSString *answerMode = ConversationString(turn, @"answerMode");
    if (!answerMode.length) answerMode = @"full_answer";
    NSArray *quotes = [turn[@"sourceQuotes"] isKindOfClass:NSArray.class] ? turn[@"sourceQuotes"] : @[];
    NSMutableDictionary *req = [@{
        @"id": ConversationString(turn, @"id"),
        @"question": ConversationString(turn, @"question"),
        @"context": SourceFromConversationContext(turn[@"context"], fallbackTabId),
        @"answerMode": answerMode,
        @"state": state,
        @"answer": ConversationString(turn, @"answer"),
        @"startUTF16": ConversationNumber(turn, @"startUTF16"),
        @"lengthUTF16": ConversationNumber(turn, @"lengthUTF16"),
        @"sourceQuotes": quotes,
        @"createdAt": ConversationNumber(turn, @"createdAt"),
        @"updatedAt": ConversationNumber(turn, @"updatedAt"),
        @"answeredAt": ConversationNumber(turn, @"answeredAt")
    } mutableCopy];
    NSString *revisionOf = ConversationString(turn, @"revisionOf");
    if (revisionOf.length) req[@"revisionOf"] = revisionOf;
    NSString *targetQuote = ConversationString(turn, @"targetQuote");
    if (targetQuote.length) req[@"targetQuote"] = targetQuote;
    return req;
}

static NSDictionary *PageSessionForTab(NSString *psid) {
    if (!psid.length || !gSupportPath.length) return nil;
    if (gPrivatePageSessions[psid]) return gPrivatePageSessions[psid];
    NSMutableDictionary *root = LoadPageSessionsRoot();
    for (id item in root[@"sessions"] ?: @[]) {
        if ([item isKindOfClass:NSDictionary.class] && [ConversationString(item, @"id") isEqualToString:psid]) return item;
    }
    return nil;
}

static NSMutableDictionary *BuildSavedConversationForTab(NSString *tabId, NSDictionary *existing) {
    if (!tabId.length) return nil;
    NSDictionary *owner = FindTabOwner(tabId);
    if (!owner || [owner[@"isIncognito"] boolValue]) return nil;
    NSString *profileId = owner[@"profileId"] ?: @"";
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
    NSString *draft = nil;
    if (gChatDraftEdited && [gChatDraftEdited containsObject:tabId]) draft = gChatDrafts[tabId];
    if (![draft isKindOfClass:NSString.class]) draft = ConversationString(existing, @"draft");
    if (![draft isKindOfClass:NSString.class]) draft = @"";
    NSDictionary *root = LoadPageSessionsRoot(), *session = nil;
    if (!root) return nil;
    for (NSDictionary *page in root[@"sessions"]) {
        if (![page[@"id"] isEqual:psid] && ![page[@"tabId"] isEqual:tabId]) continue;
        if (session || ![page[@"id"] isEqual:psid] || ![page[@"tabId"] isEqual:tabId] || ![page[@"profileId"] isEqual:profileId]) return nil;
        session = page;
    }
    NSArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? session[@"turns"] : @[];
    NSMutableArray *requests = [NSMutableArray array];
    // An evicted page or turn cannot erase its archived history on autosave.
    NSSet *live = [NSSet setWithArray:[turns valueForKey:@"id"]];
    for (NSDictionary *request in existing[@"requests"])
        if (![live containsObject:request[@"id"]]) [requests addObject:request];
    NSDictionary *lastContext = requests.lastObject[@"context"];
    for (id item in turns) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *request = SavedRequestFromTurn(item, tabId);
        if (!ConversationString(item, @"recipientSessionID").length) {
            for (NSDictionary *archived in existing[@"requests"]) {
                if ([archived[@"id"] isEqual:item[@"id"]]) { request = archived; break; }
            }
        }
        [requests addObject:request];
        lastContext = request[@"context"];
    }
    WKWebView *web = gViews[tabId];
    NSDictionary *tab = owner[@"tab"];
    NSString *liveTitle = WebTitle(web, tab[@"title"] ?: @"");
    NSString *liveUrl = web.URL.absoluteString ?: (tab[@"url"] ?: @"");
    NSString *title = liveTitle.length ? liveTitle : ConversationString(existing, @"title");
    if (!title.length) title = liveUrl;
    NSString *url = liveUrl.length ? liveUrl : ConversationString(existing, @"url");
    NSMutableDictionary *context = lastContext ? [SourceFromConversationContext(lastContext, tabId) mutableCopy] : [SourceFromConversationContext(nil, tabId) mutableCopy];
    if (!lastContext) {
        if (url.length) context[@"url"] = url;
        if (title.length) context[@"title"] = title;
    }
    NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
    NSNumber *savedAt = existing && [existing[@"savedAt"] isKindOfClass:NSNumber.class] ? existing[@"savedAt"] : now;
    NSUInteger revision = ConversationNumber(existing, @"revision").unsignedIntegerValue;
    NSMutableDictionary *thread = [@{
        @"id": psid,
        @"tabId": tabId,
        @"profileId": profileId,
        @"title": title ?: @"",
        @"url": url ?: @"",
        @"draft": draft ?: @"",
        @"context": context,
        @"requests": requests,
        @"savedAt": savedAt,
        @"updatedAt": existing[@"updatedAt"] ?: now,
        @"revision": @(revision),
        @"isPrivate": @NO
    } mutableCopy];
    OmitSignInMetadata(thread);
    OmitSignInMetadata(context);
    if (![thread isEqual:existing]) {
        thread[@"revision"] = @(revision + 1);
        thread[@"updatedAt"] = now;
    }
    return thread;
}

static NSString *ValidateConversationsRoot(NSDictionary *root) {
    if (![root isKindOfClass:NSDictionary.class]) return @"The saved conversation archive is malformed.";
    NSArray *threads = [root[@"threads"] isKindOfClass:NSArray.class] ? root[@"threads"] : nil;
    if (!threads) return @"The saved conversation archive is malformed.";
    if (threads.count > kSavedMaxThreads) return @"Saved conversations are limited to 100 threads.";
    NSUInteger requestCount = 0;
    NSMutableSet *ids = [NSMutableSet set];
    for (id item in threads) {
        if (![item isKindOfClass:NSDictionary.class]) return @"The saved conversation archive is malformed.";
        NSDictionary *thread = item;
        NSString *tid = ConversationString(thread, @"id");
        if (!tid.length || !ConversationString(thread, @"profileId").length || !ConversationString(thread, @"tabId").length ||
            [ids containsObject:tid]) return @"The saved conversation archive has missing or duplicate identifiers.";
        [ids addObject:tid];
        if (thread[@"isPrivate"] && ![thread[@"isPrivate"] isEqual:@NO]) return @"Private conversations are not saved.";
        id reqs = thread[@"requests"];
        if (reqs && ![reqs isKindOfClass:NSArray.class]) return @"The saved conversation archive is malformed.";
        NSMutableSet *turns = [NSMutableSet set];
        for (id ri in reqs ?: @[]) {
            if (![ri isKindOfClass:NSDictionary.class]) return @"The saved conversation archive is malformed.";
            NSString *turn = ConversationString(ri, @"id");
            if (!turn.length || [turns containsObject:turn]) return @"A saved question has a missing or duplicate identifier.";
            [turns addObject:turn];
            requestCount += 1;
            if (requestCount > kSavedMaxRequests) return @"Saved conversations are limited to 100 requests.";
            NSString *question = ConversationString(ri, @"question");
            if ([question lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 4096) return @"A saved question exceeds the 4 KiB limit.";
        }
    }
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
    if (!encoded) return @"The saved conversation archive could not be encoded.";
    if (encoded.length > kSavedMaxBytes) return @"Saved conversations exceed the 16 MiB archive limit.";
    return nil;
}

static NSString *WriteConversationsRoot(NSMutableDictionary *root) {
    NSString *error = ValidateConversationsRoot(root);
    if (error.length) return error;
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
    if (!encoded) return @"The saved conversation archive could not be encoded.";
    NSString *path = ConversationsPath();
    if (!path.length) return @"No support directory is available for saved conversations.";
    if (!BNKWritePrivateData(path, encoded)) return @"Couldn’t write conversations.json. Check permissions and free space.";
    gConversationsArchiveError = nil;
    NSArray *raw = [root[@"threads"] isKindOfClass:NSArray.class] ? root[@"threads"] : @[];
    gSavedConversations = NormalizeSavedThreads(raw);
    return nil;
}

// Re-read inside the same per-file lock used by the CLI. A background
// update must not recreate a thread the person stopped saving elsewhere.
static NSString *EditConversation(NSDictionary *prior, NSDictionary *thread) {
    NSString *tid = ConversationString(prior ?: thread, @"id");
    if (!tid.length) return @"The conversation has no identifier.";
    __block NSString *error;
    BOOL acquired = BNKWithStoreLock(ConversationsPath(), ^BOOL{
        NSMutableDictionary *root;
        error = ReadConversationsRoot(&root, YES);
        if (error) return YES;
        NSMutableArray *threads = [root[@"threads"] mutableCopy];
        NSUInteger i = [threads indexOfObjectPassingTest:^BOOL(NSDictionary *row, __unused NSUInteger idx, __unused BOOL *stop) {
            return [ConversationString(row, @"id") isEqual:tid];
        }];
        gSavedConversations = NormalizeSavedThreads(threads);
        if (i == NSNotFound ? prior != nil : ![gSavedConversations[i] isEqual:prior]) {
            error = @"Saved conversations changed. Review the latest version and try again.";
            return YES;
        }
        if (!thread) [threads removeObjectAtIndex:i];
        else if (i == NSNotFound) [threads addObject:thread];
        else threads[i] = thread;
        root[@"threads"] = threads;
        error = WriteConversationsRoot(root);
        return YES;
    });
    if (!acquired) error = @"Couldn’t lock the saved conversation archive. Try again.";
    gConversationsArchiveError = error;
    return error;
}

static void SyncSavedConversationForTabIfSaved(CrabWindowController *ui, NSString *tabId);

static void ScheduleSavedConversationSync(CrabWindowController *ui, NSString *tabId) {
    if (!tabId.length || !gSupportPath.length) return;
    if (!FindSavedThreadInArchive(gSavedConversations, [@"ps_" stringByAppendingString:tabId], FindTabOwner(tabId)[@"profileId"])) return;
    if (!ui->_savedSyncs) ui->_savedSyncs = [NSMutableDictionary dictionary];
    NSObject *token = [NSObject new];
    ui->_savedSyncs[tabId] = token;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (gClosed || ui->_retired || token != ui->_savedSyncs[tabId]) return;
        SyncSavedConversationForTabIfSaved(ui, tabId);
    });
}

static void UpdateChatSaveButton(CrabWindowController *ui);

static void SyncSavedConversationForTabIfSaved(CrabWindowController *ui, NSString *tabId) {
    if (!tabId.length || !gSupportPath.length) return;
    [ui->_savedSyncs removeObjectForKey:tabId];
    NSDictionary *owner = FindTabOwner(tabId);
    if (!owner || [owner[@"isIncognito"] boolValue]) return;
    NSString *profileId = owner[@"profileId"] ?: @"";
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    NSDictionary *existing = FindSavedThreadInArchive(gSavedConversations, psid, profileId);
    if (!existing) return;
    NSDictionary *thread = BuildSavedConversationForTab(tabId, existing);
    if ([thread isEqual:existing]) return;
    if (thread) EditConversation(existing, thread);
    else gConversationsArchiveError = @"Couldn’t read this page’s conversation. Your archive is unchanged.";
    UpdateChatSaveButton(ui);
}

static void UpdateChatSaveButton(CrabWindowController *ui) {
    if (!ui->_saveConversation) return;
    NSString *tabId = ui->_activeTab ?: @"";
    NSDictionary *owner = tabId.length ? FindTabOwner(tabId) : nil;
    BOOL unavailable = (!tabId.length || !owner || [owner[@"isIncognito"] boolValue]);
    if (ui->_pageThread) ui->_pageThread.enabled = tabId.length > 0;
    if (unavailable) {
        ui->_saveConversation.title = @"Save Conversation";
        ui->_saveConversation.state = NSControlStateValueOff;
        ui->_saveConversation.enabled = NO;
        ui->_saveConversation.toolTip = tabId.length ? @"Private conversations are not saved" : @"Open a page to save its conversation";
        [ui->_saveConversation setAccessibilityLabel:ui->_saveConversation.toolTip];
        return;
    }
    NSString *profileId = owner[@"profileId"] ?: @"";
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    BOOL saved = FindSavedThreadInArchive(gSavedConversations, psid, profileId) != nil;
    ui->_saveConversation.enabled = YES;
    ui->_saveConversation.title = saved ? @"Stop Saving Conversation" : @"Save Conversation";
    ui->_saveConversation.state = saved ? NSControlStateValueOn : NSControlStateValueOff;
    ui->_saveConversation.toolTip = gConversationsArchiveError ?: (saved ? @"Saved on this Mac — click to stop saving" : @"Save this conversation on this Mac");
    [ui->_saveConversation setAccessibilityLabel:saved ? @"Stop saving conversation" : @"Save conversation"];
}

static NSString *CooperationFilePath(void) {
    return gSupportPath.length ? [gSupportPath stringByAppendingPathComponent:@"cooperation.json"] : @"";
}

// Cooperating processes lock the stable sibling, never the inode being replaced.
static BOOL WritePrivateJSON(NSString *path, id root) {
    if (!path.length || ![NSJSONSerialization isValidJSONObject:root]) return NO;
    return BNKWritePrivateData(path, [NSJSONSerialization dataWithJSONObject:root options:0 error:nil]);
}

static NSString *WebOrigin(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    NSString *host = url.host.lowercaseString;
    if (!host.length || !([scheme isEqual:@"http"] || [scheme isEqual:@"https"])) return @"";
    NSString *origin = [NSString stringWithFormat:@"%@://%@", scheme, host];
    if (url.port && url.port.integerValue != ([scheme isEqual:@"https"] ? 443 : 80))
        origin = [origin stringByAppendingFormat:@":%@", url.port];
    return origin;
}

static NSURL *WebDestination(NSString *address) {
    if (![address isKindOfClass:NSString.class] || !address.length) return nil;
    NSURL *url = [NSURL URLWithString:address];
    return WebOrigin(url).length && !url.user && !url.password && url.port.unsignedIntegerValue <= 65535 ? url : nil;
}

static NSURL *TabDestination(NSString *address) {
    return [address isEqual:@"about:blank"] ? [NSURL URLWithString:address] : WebDestination(address);
}

static NSDictionary *ReadJSONFile(NSString *path) {
    NSData *data;
    if (!BNKReadStore(path, 16 * 1024 * 1024, &data)) return nil;
    id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [obj isKindOfClass:NSDictionary.class] ? obj : nil;
}

static NSDictionary *LoadCooperationRoot(void) {
    NSString *path = CooperationFilePath();
    NSData *data;
    if (!BNKReadStore(path, 16 * 1024 * 1024, &data)) return nil;
    if (!data) return @{@"schemaVersion":@1, @"paused":@NO, @"shares":@[]};
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:NSDictionary.class]) return nil;
    if (![ConversationNumber(root, @"schemaVersion") isEqual:@1] || ![root[@"shares"] isKindOfClass:NSArray.class] ||
        ![root[@"paused"] isKindOfClass:NSNumber.class]) return nil;
    for (id s in root[@"shares"]) {
        if (!ConversationString(s, @"tabID").length || !ConversationString(s, @"sessionID").length) return nil;
    }
    return root;
}

static NSDictionary *ShareInRoot(NSDictionary *root, NSString *tabId);

static void RefreshCooperation(void) {
    NSDictionary *latest = LoadCooperationRoot() ?: @{};
    if ([latest isEqual:gCooperation]) return;
    for (NSDictionary *prior in gCooperation[@"shares"]) {
        NSString *tid = prior[@"tabID"];
        if (![prior isEqual:ShareInRoot(latest,tid)] || [latest[@"paused"] boolValue] ||
            [latest[@"agentsPaused"] boolValue] || ![latest[@"agentEpoch"] isEqual:gCooperation[@"agentEpoch"]])
            BNKClearAgentMarker(tid);
    }
    gCooperation = latest;
    UpdateSharingCommands(FrontWindow());
    for (CrabWindowController *browser in gWindows) RefreshTabRows(browser,nil);
}

static BOOL UpdateCooperation(BOOL (^change)(NSMutableDictionary *, NSMutableArray *)) {
    NSString *path = CooperationFilePath();
    BOOL ok = BNKWithStoreLock(path, ^BOOL{
        NSMutableDictionary *root = [LoadCooperationRoot() mutableCopy];
        if (!root) return NO;
        NSMutableArray *shares = [root[@"shares"] mutableCopy];
        if (!change(root, shares)) return NO;
        root[@"shares"] = shares;
        return WritePrivateJSON(path, root);
    });
    RefreshCooperation();
    return ok;
}

static NSDictionary *ShareInRoot(NSDictionary *root, NSString *tabId) {
    for (NSDictionary *share in root[@"shares"]) {
        if ([share[@"tabID"] isEqual:tabId]) return share;
    }
    return nil;
}

static NSUInteger CooperationGeneration(NSDictionary *share) {
    return MAX(1, ConversationNumber(share, @"generation").unsignedIntegerValue);
}

static NSString *CooperationBadgeForTab(NSString *tid) {
    NSDictionary *share = ShareInRoot(gCooperation, tid);
    if (!share) return @"";
    NSString *state = [share[@"takenOver"] boolValue] ? @"Your turn" :
        ([gCooperation[@"paused"] boolValue] || [gCooperation[@"agentsPaused"] boolValue]) ? @"Paused" :
        ConversationString(share, @"handbackNote").length ? @"Handback" : @"Shared";
    return [NSString stringWithFormat:@"%@ · #%lu", state, (unsigned long)CooperationGeneration(share)];
}

static NSString *const SiteEffectWarning = @"Actions already sent to a website may continue. Check the site’s history. Don’t submit again.";

static NSString *CooperationDetailForTab(NSString *tid) {
    NSDictionary *share = ShareInRoot(gCooperation, tid);
    if (!share) return @"";
    NSString *note = ConversationString(share, @"handbackNote");
    NSMutableArray *lines = [NSMutableArray arrayWithObjects:CooperationBadgeForTab(tid),
        [NSString stringWithFormat:@"Session: %@", ConversationString(share, @"sessionID")],
        ConversationString(share, @"origin"), nil];
    BOOL held = [share[@"takenOver"] boolValue];
    BOOL paused = [gCooperation[@"paused"] boolValue] || [gCooperation[@"agentsPaused"] boolValue];
    if (held) [lines addObject:@"You control this tab. Hand back to restore sharing or stop sharing."];
    if (paused) [lines addObject:@"Agent access is paused."];
    if (!held && !paused) [lines addObject:@"Shared with this session within its permissions. You can take over."];
    [lines addObject:SiteEffectWarning];
    if (note.length) [lines addObject:[NSString stringWithFormat:@"Handback note: %@", note]];
    return [lines componentsJoinedByString:@"\n"];
}

static NSArray *LiveAgentSessions(BOOL includeObservers) {
    if (!gSupportPath.length) return @[];
    NSString *path = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    NSDictionary *obj = ReadJSONFile(path);
    NSArray *raw = [obj[@"sessions"] isKindOfClass:NSArray.class] ? obj[@"sessions"] : @[];
    NSMutableArray *out = [NSMutableArray array];
    for (id item in raw) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        pid_t pid = ConversationNumber(item, @"pid").intValue;
        if (pid < 1 || (kill(pid, 0) < 0 && errno == ESRCH)) continue;
        uint64_t start = ConversationNumber(item, @"hostStart").unsignedLongLongValue;
        if (start && start != bnk_host_process_start(pid)) continue;
        pid_t peer = ConversationNumber(item, @"peerPid").intValue;
        if (peer < 0 || (peer && kill(peer, 0) < 0 && errno == ESRCH)) continue;
        uint64_t peerStart = ConversationNumber(item, @"peerStart").unsignedLongLongValue;
        if (peerStart && peerStart != bnk_host_process_start(peer)) continue;
        if (![ConversationNumber(item, @"epoch") isEqual:ConversationNumber(gCooperation, @"agentEpoch")]) continue;
        if (!includeObservers && [ConversationNumber(item, @"readOnly") boolValue]) continue;
        if (item[@"grants"] && ![item[@"grants"] isKindOfClass:NSArray.class]) continue;
        NSString *sid = ConversationString(item, @"id");
        if (!sid.length || (!includeObservers && [sid hasPrefix:@"mcp_read_"])) continue;
        // Request timestamps change often; availability and grants drive this picker.
        NSMutableDictionary *session = [item mutableCopy];
        [session removeObjectForKey:@"lastRequest"];
        [out addObject:session];
    }
    return out;
}

static NSArray *ConnectedAgentSessions(void) {
    NSArray *rows = LiveAgentSessions(NO);
    NSCountedSet *ids = [NSCountedSet setWithArray:[rows valueForKey:@"id"]];
    if (ids.count == rows.count) return rows;
    NSMutableArray *unique = [NSMutableArray array];
    for (NSDictionary *row in rows) if ([ids countForObject:row[@"id"]] == 1) [unique addObject:row];
    return unique;
}

static NSUInteger LoopbackHTTPPort(void) {
    if (!gSupportPath.length || [gCooperation[@"agentsPaused"] boolValue]) return 0;
    NSDictionary *map = ReadJSONFile([gSupportPath stringByAppendingPathComponent:@"agent-surface.json"]);
    if (![ConversationNumber(map, @"httpListening") boolValue] || ![map[@"endpoints"] isKindOfClass:NSArray.class]) return 0;
    for (NSDictionary *ep in map[@"endpoints"]) {
        if (![ep isKindOfClass:NSDictionary.class] || ![ConversationString(ep, @"transport") isEqual:@"http"]) continue;
        if (![ConversationNumber(ep, @"epoch") isEqual:ConversationNumber(gCooperation, @"agentEpoch")]) continue;
        uint64_t start = ConversationNumber(ep, @"processStart").unsignedLongLongValue;
        if (!start || start != bnk_host_process_start(ConversationNumber(ep, @"pid").unsignedLongLongValue)) continue;
        NSUInteger port = ConversationNumber(ep, @"port").unsignedIntegerValue;
        if (port && port <= 65535) return port;
    }
    return 0;
}

// A closed tab or a change of origin revokes access immediately, even if
// another process holds the store lock. Only retire that grant on retry.
static NSMutableDictionary<NSString *, NSDictionary *> *gRevokedShares;
static NSMutableDictionary<NSString *, NSDictionary *> *gChangedShares;

static void RetireShare(NSMutableDictionary *root, NSMutableArray *shares, NSDictionary *share) {
    [shares removeObject:share];
    // Match CooperationFile.remove_share: a shared Agent tab stays under
    // personal control after automatic revocation, too.
    if ([share[@"profileID"] isEqual:@"pf_agent"]) {
        NSMutableOrderedSet *personal = [NSMutableOrderedSet orderedSetWithArray:root[@"personTabs"] ?: @[]];
        [personal addObject:share[@"tabID"]];
        root[@"personTabs"] = personal.array;
    }
}

static void FlushRevocations(void) {
    if (!gRevokedShares.count && !gChangedShares.count) return;
    NSDictionary *pending = gRevokedShares.copy, *changes = gChangedShares.copy;
    __block BOOL unchanged = NO;
    BOOL saved = UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        unchanged = YES;
        for (NSDictionary *share in shares.copy) {
            NSString *tid = share[@"tabID"];
            NSDictionary *prior = pending[tid];
            if ([prior[@"sessionID"] isEqual:share[@"sessionID"]] &&
                [ConversationNumber(prior, @"sharedAt") isEqual:ConversationNumber(share, @"sharedAt")]) {
                RetireShare(root, shares, share);
                unchanged = NO;
            } else if ([changes[tid] isEqual:share]) {
                // Only a read of the previous page needs invalidation. Keep
                // the grant, handback note and any navigation wait intact.
                NSMutableDictionary *next = share.mutableCopy;
                next[@"pageRevision"] = NSUUID.UUID.UUIDString;
                shares[[shares indexOfObjectIdenticalTo:share]] = next;
                unchanged = NO;
            }
        }
        return !unchanged;
    });
    if (saved || unchanged) {
        [gRevokedShares removeObjectsForKeys:pending.allKeys ?: @[]];
        [gChangedShares removeObjectsForKeys:changes.allKeys ?: @[]];
    }
}

static void InvalidateSharedRead(CrabWebView *web) {
    BNKClearAgentMarker(web.tabID);
    web.shareRevision++;
    NSDictionary *grant = web.sharedRead[@"grant"];
    if (!grant) return;
    web.sharedRead = nil;
    if (!gChangedShares) gChangedShares = [NSMutableDictionary dictionary];
    gChangedShares[web.tabID] = grant;
    FlushRevocations();
}

static void RevokeShare(NSDictionary *share) {
    if (!share) return;
    BNKClearAgentMarker(share[@"tabID"]);
    if (!gRevokedShares) gRevokedShares = [NSMutableDictionary dictionary];
    gRevokedShares[share[@"tabID"]] = share;
    FlushRevocations();
}

static NSDictionary *PageSessionRecordForTab(NSString *tabId) {
    if (!tabId.length || !gSupportPath.length) return nil;
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    return PageSessionForTab(psid);
}

static NSUInteger UnreadCountForTab(NSString *tabId) {
    if (!tabId.length) return 0;
    if (!gSeenTurnIds) gSeenTurnIds = [NSMutableSet set];
    NSDictionary *session = PageSessionRecordForTab(tabId);
    NSArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? session[@"turns"] : @[];
    NSUInteger unread = 0;
    for (NSDictionary *turn in turns) {
        if (![turn isKindOfClass:NSDictionary.class]) continue;
        NSString *tid = ConversationString(turn, @"id");
        if (tid.length && [ConversationString(turn, @"state") isEqualToString:@"answered"] && ![gSeenTurnIds containsObject:tid]) unread += 1;
    }
    return unread;
}

static BOOL MarkAnsweredTurnsSeenForTab(NSString *tabId) {
    if (!tabId.length) return NO;
    if (!gSeenTurnIds) gSeenTurnIds = [NSMutableSet set];
    NSDictionary *session = PageSessionRecordForTab(tabId);
    NSArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? session[@"turns"] : @[];
    BOOL changed = NO;
    for (NSDictionary *turn in turns) {
        if (![turn isKindOfClass:NSDictionary.class]) continue;
        NSString *tid = ConversationString(turn, @"id");
        if (!tid.length || ![ConversationString(turn, @"state") isEqualToString:@"answered"]) continue;
        if (![gSeenTurnIds containsObject:tid]) {
            [gSeenTurnIds addObject:tid];
            changed = YES;
        }
    }
    return changed;
}

static NSString *PageTurnStateLabel(NSString *state) {
    if ([state isEqualToString:@"pending"]) return @"Waiting";
    if ([state isEqualToString:@"received"]) return @"Seen by agent";
    if ([state isEqualToString:@"answered"]) return @"Answered";
    if ([state isEqualToString:@"cancelled"]) return @"Cancelled";
    if ([state isEqualToString:@"expired"]) return @"Expired";
    if ([state isEqualToString:@"disconnected"]) return @"Disconnected";
    return state.length ? state : @"Unknown";
}

static NSString *CancelPersonTurn(CrabWindowController *ui, NSDictionary *reviewed) {
    NSString *tab = ui->_pageThreadTabId, *turnId = ConversationString(reviewed, @"id");
    NSString *stale = @"This request changed. Review the current thread and try again.";
    if (!tab.length || !turnId.length || !WaitingTurn(reviewed) || ![tab isEqual:ui->_activeTab]) return stale;
    BOOL private = ActiveProfileIncognito(ui);
    NSString *page = [@"ps_" stringByAppendingString:tab];
    NSMutableDictionary *root = private ? nil : LoadPageSessionsRoot();
    NSMutableArray *sessions = [root[@"sessions"] mutableCopy];
    NSUInteger index = private ? NSNotFound : [[sessions valueForKey:@"id"] indexOfObject:page];
    NSDictionary *session = private ? gPrivatePageSessions[page] : index < sessions.count ? sessions[index] : nil;
    if (![session[@"tabId"] isEqual:tab] || ![session[@"id"] isEqual:page] ||
        ![session[@"profileId"] isEqual:ui->_space[@"profileId"]] || private != [session[@"isPrivate"] boolValue]) return stale;
    NSMutableArray *turns = [session[@"turns"] mutableCopy];
    NSUInteger position = [turns indexOfObject:reviewed];
    if (position >= turns.count) return stale;
    NSMutableDictionary *cancelled = [reviewed mutableCopy], *updated = [session mutableCopy];
    cancelled[@"state"] = @"cancelled";
    cancelled[@"updatedAt"] = @(NSDate.date.timeIntervalSince1970);
    turns[position] = cancelled;
    updated[@"turns"] = turns;
    updated[@"lastActiveAt"] = cancelled[@"updatedAt"];
    if (private) gPrivatePageSessions[page] = updated;
    else {
        sessions[index] = updated;
        root[@"sessions"] = sessions;
        if (!SavePageSessionsRoot(root)) return stale;
        NSString *snippet = TruncateText(ConversationString(reviewed, @"question"), 80);
        NSString *text = snippet.length ? [@"Request cancelled: " stringByAppendingString:snippet] : @"Request cancelled";
        AppendChatLine(ui, @{@"role":@"activity", @"text":text, @"turn_id":turnId, @"page_session_id":page});
        RecordPersonAudit(@"person_turn", @[page, tab, turnId], @[
            @[@"action", @"cancel"], @[@"page_session_id", page], @[@"tab_id", tab], @[@"turn_id", turnId]
        ]);
        ScheduleSavedConversationSync(ui, tab);
    }
    [gSentSnips removeObjectForKey:turnId];
    ui->_chatRaw = nil;
    return nil;
}

static NSDictionary *LatestAnswer(NSArray *turns) {
    NSDictionary *latest = nil;
    for (NSDictionary *t in turns) {
        if ([t[@"state"] isEqual:@"answered"] &&
            ConversationNumber(t, @"answeredAt").doubleValue >= ConversationNumber(latest, @"answeredAt").doubleValue) latest = t;
    }
    return latest;
}

static void RefreshPageThreadPanel(CrabWindowController *ui) {
    if (!ui->_pageThreadPanel) return;
    NSString *tabId = ui->_pageThreadTabId ?: @"";
    NSDictionary *tab = TabForId(ui, tabId);
    NSDictionary *session = PageSessionRecordForTab(tabId);
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    WKWebView *web = gViews[tabId];
    NSString *title = WebTitle(web, ConversationString(tab, @"title").length ? ConversationString(tab, @"title") : @"New Tab");
    NSString *url = web.URL.absoluteString ?: ConversationString(tab, @"url");
    NSString *sessionTitle = ConversationString(session, @"title");
    NSString *sessionUrl = ConversationString(session, @"url");
    if (sessionTitle.length) title = sessionTitle;
    if (sessionUrl.length) url = sessionUrl;
    ui->_pageThreadHeader.stringValue = [NSString stringWithFormat:@"%@\n%@", title, url.length ? url : @"(no address)"];
    NSArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? session[@"turns"] : @[];
    NSArray *contexts = SharedContextsForSession(psid, [FindTabOwner(tabId)[@"isIncognito"] boolValue]);
    NSUInteger waiting = 0;
    for (NSDictionary *turn in turns) {
        if (![turn isKindOfClass:NSDictionary.class]) continue;
        NSString *state = ConversationString(turn, @"state");
        if ([state isEqualToString:@"pending"] || [state isEqualToString:@"received"]) waiting += 1;
    }
    BOOL private = [FindTabOwner(tabId)[@"isIncognito"] boolValue];
    ui->_pageThreadStatus.stringValue = [NSString stringWithFormat:@"%@%lu request%@ · %lu waiting · %lu attached",
        private ? @"Private · In memory only · " : @"", (unsigned long)turns.count, turns.count == 1 ? @"" : @"s", (unsigned long)waiting, (unsigned long)contexts.count];
    ui->_pageThreadCancelButton.enabled = (waiting > 0);
    NSDictionary *latest = LatestAnswer(turns);
    ui->_latestAnswer = latest.copy;
    ui->_keepReply.enabled = ConversationString(latest, @"id").length && [tabId isEqual:ui->_activeTab] && ConversationString(latest, @"recipientSessionID").length;
    ui->_latestAnswerRange = NSMakeRange(NSNotFound, 0);
    ui->_followUpButton.enabled = ui->_reviseButton.enabled = [tabId isEqual:ui->_activeTab] && ConversationString(latest, @"recipientSessionID").length;
    NSMutableString *out = [NSMutableString string];
    if (contexts.count) {
        [out appendString:@"Context\n"];
        [out appendFormat:@"• This page — %@\n", title];
        for (NSDictionary *ctx in contexts) {
            if (![ctx isKindOfClass:NSDictionary.class]) continue;
            NSString *ctxTitle = ConversationString(ctx, @"title");
            if (!ctxTitle.length) ctxTitle = ConversationString(ctx, @"url");
            if (!ctxTitle.length) ctxTitle = @"Shared page";
            [out appendFormat:@"• Shared — %@%@\n", ctxTitle, [ctx[@"stale"] boolValue] ? @" — From the previous page" : @""];
        }
        [out appendString:@"\n"];
    }
    if (!turns.count) {
        [out appendString:@"No requests on this page yet.\n\nQuestions sent from the chat composer appear here; replies and cancellation stay with this page. Shared context is managed in the chat context strip."];
    }
    NSUInteger idx = 0;
    for (NSDictionary *turn in turns) {
        if (![turn isKindOfClass:NSDictionary.class]) continue;
        idx += 1;
        NSString *state = ConversationString(turn, @"state");
        NSString *question = ConversationString(turn, @"question");
        NSString *answer = ConversationString(turn, @"answer");
        NSDictionary *context = [turn[@"context"] isKindOfClass:NSDictionary.class] ? turn[@"context"] : @{};
        NSString *recipient = ConversationString(turn, @"recipientName");
        [out appendFormat:@"Request %lu · %@%@%@\n", (unsigned long)idx, PageTurnStateLabel(state), recipient.length ? @" · " : @"", recipient];
        if (question.length) [out appendFormat:@"Question: %@\n", question];
        [out appendFormat:@"Asked: %@\n", FormatWhen(turn[@"createdAt"])];
        NSString *ctxTitle = ConversationString(context, @"title");
        NSString *ctxUrl = ConversationString(context, @"url");
        if (ctxUrl.length || ctxTitle.length) [out appendFormat:@"Context: %@%@\n", ctxTitle, ctxUrl.length ? [NSString stringWithFormat:@" — %@", ctxUrl] : @""];
        NSString *excerpt = ConversationString(context, @"text");
        if (excerpt.length) [out appendFormat:@"Captured excerpt: %@\n", TruncateText([excerpt stringByReplacingOccurrencesOfString:@"\n" withString:@" "], 500)];
        NSString *revisionOf = ConversationString(turn, @"revisionOf");
        NSString *targetQuote = ConversationString(turn, @"targetQuote");
        if (revisionOf.length || targetQuote.length) {
            [out appendFormat:@"Revision: %@%@\n", revisionOf.length ? [NSString stringWithFormat:@"of %@", revisionOf] : @"targeted", targetQuote.length ? [NSString stringWithFormat:@" — replace “%@”", TruncateText(targetQuote, 120)] : @""];
        }
        if (answer.length) {
            [out appendString:@"Reply:\n"];
            if (turn == latest) ui->_latestAnswerRange = NSMakeRange(out.length, answer.length);
            [out appendFormat:@"%@\nAnswered: %@\n", answer, FormatWhen(turn[@"answeredAt"])];
            NSArray *quotes = [turn[@"sourceQuotes"] isKindOfClass:NSArray.class] ? turn[@"sourceQuotes"] : @[];
            for (NSString *quote in quotes) {
                if (![quote isKindOfClass:NSString.class]) continue;
                [out appendFormat:@"Source quote: “%@”\n", TruncateText(quote, 200)];
            }
        }
        [out appendString:@"\n"];
    }
    if (ui->_pageThreadText && ![ui->_pageThreadText.string isEqual:out]) {
        NSAttributedString *body = [[NSAttributedString alloc] initWithString:out attributes:ui->_pageThreadText.typingAttributes];
        RefreshReadingText(ui->_pageThreadText, body, YES, NO);
    }
    BOOL changed = ChosenWindow(ui->_pageThreadPanel) && MarkAnsweredTurnsSeenForTab(tabId);
    if (changed) RefreshTabRows(ui,tabId);
}

static void OpenPageThreadPanel(CrabWindowController *ui) {
    if (!BrowserWindowReady(ui) || !ui->_activeTab.length || ui->_pageThreadPanel.attachedSheet) return;
    if (![ui->_pageThreadTabId isEqual:ui->_activeTab]) ui->_pageThreadText.string = @"";
    ui->_pageThreadTabId = ui->_activeTab;
    if (!ui->_pageThreadPanel) {
        ui->_pageThreadPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 660, 500)
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
            backing:NSBackingStoreBuffered defer:NO];
        ui->_pageThreadPanel.title = @"Page Thread";
        ui->_pageThreadPanel.releasedWhenClosed = NO;
        ui->_pageThreadPanel.minSize = NSMakeSize(614, 340);
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 560, 500)];
        ui->_pageThreadPanel.contentView = root;
        ui->_pageThreadHeader = [NSTextField labelWithString:@""];
        ui->_pageThreadHeader.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_pageThreadHeader.lineBreakMode = NSLineBreakByWordWrapping;
        ui->_pageThreadHeader.maximumNumberOfLines = 3;
        ui->_pageThreadHeader.cell.wraps = YES;
        ui->_pageThreadHeader.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        ui->_pageThreadHeader.textColor = NSColor.labelColor;
        [ui->_pageThreadHeader setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [root addSubview:ui->_pageThreadHeader];
        ui->_pageThreadStatus = [NSTextField labelWithString:@""];
        ui->_pageThreadStatus.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_pageThreadStatus.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        ui->_pageThreadStatus.textColor = NSColor.secondaryLabelColor;
        ui->_pageThreadStatus.lineBreakMode = NSLineBreakByTruncatingTail;
        [root addSubview:ui->_pageThreadStatus];
        NSScrollView *scroll = [NSTextView scrollableTextView];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.borderType = NSBezelBorder;
        ui->_pageThreadText = scroll.documentView;
        ui->_pageThreadText.editable = NO;
        ui->_pageThreadText.selectable = YES;
        ui->_pageThreadText.richText = NO;
        ui->_pageThreadText.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
        ui->_pageThreadText.textColor = NSColor.labelColor;
        ui->_pageThreadText.backgroundColor = NSColor.textBackgroundColor;
        ui->_pageThreadText.textContainerInset = NSMakeSize(8, 8);
        [ui->_pageThreadText setAccessibilityLabel:@"Page thread conversation"];
        [root addSubview:scroll];
        ui->_pageThreadCancelButton = [NSButton buttonWithTitle:@"Cancel Request…" target:ui action:@selector(showCancelTurnMenu:)];
        ui->_pageThreadCancelButton.bezelStyle = NSBezelStyleTexturedRounded;
        ui->_pageThreadCancelButton.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:ui->_pageThreadCancelButton];
        ui->_followUpButton = [NSButton buttonWithTitle:@"Follow Up…" target:ui action:@selector(followUp:)];
        ui->_reviseButton = [NSButton buttonWithTitle:@"Revise Selection…" target:ui action:@selector(followUp:)];
        ui->_followUpButton.toolTip = @"Ask the same agent about the latest answer using the original excerpt";
        ui->_reviseButton.toolTip = @"Select a passage in the latest answer, then request a replacement";
        ui->_keepReply = [NSButton buttonWithTitle:@"Keep Reply…" target:ui action:@selector(keepReply:)];
        for (NSButton *button in @[ui->_followUpButton, ui->_reviseButton, ui->_keepReply]) {
            button.bezelStyle = NSBezelStyleTexturedRounded;
            button.translatesAutoresizingMaskIntoConstraints = NO;
            [root addSubview:button];
            [button.centerYAnchor constraintEqualToAnchor:ui->_pageThreadCancelButton.centerYAnchor].active = YES;
        }
        [ui->_followUpButton.leadingAnchor constraintEqualToAnchor:ui->_pageThreadCancelButton.trailingAnchor constant:8].active = YES;
        [ui->_reviseButton.leadingAnchor constraintEqualToAnchor:ui->_followUpButton.trailingAnchor constant:8].active = YES;
        [ui->_keepReply.leadingAnchor constraintEqualToAnchor:ui->_reviseButton.trailingAnchor constant:8].active = YES;
        NSButton *closeButton = [NSButton buttonWithTitle:@"Close" target:ui action:@selector(closePageThread:)];
        closeButton.bezelStyle = NSBezelStyleTexturedRounded;
        closeButton.translatesAutoresizingMaskIntoConstraints = NO;
        closeButton.keyEquivalent = @"\e";
        [root addSubview:closeButton];
        [NSLayoutConstraint activateConstraints:@[
            [ui->_pageThreadHeader.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [ui->_pageThreadHeader.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [ui->_pageThreadHeader.topAnchor constraintEqualToAnchor:root.topAnchor constant:14],
            [ui->_pageThreadStatus.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [ui->_pageThreadStatus.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [ui->_pageThreadStatus.topAnchor constraintEqualToAnchor:ui->_pageThreadHeader.bottomAnchor constant:6],
            [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [scroll.topAnchor constraintEqualToAnchor:ui->_pageThreadStatus.bottomAnchor constant:8],
            [scroll.bottomAnchor constraintEqualToAnchor:ui->_pageThreadCancelButton.topAnchor constant:-10],
            [ui->_pageThreadCancelButton.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [ui->_pageThreadCancelButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [closeButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [closeButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [closeButton.widthAnchor constraintEqualToConstant:80],
        ]];
    }
    if (!ui->_pageThreadPanel.visible) [ui->_pageThreadPanel center];
    ui->_pageThreadPanel.subtitle = @"";
    ShowWithoutActivation(ui->_pageThreadPanel);
    RefreshPageThreadPanel(ui);
}

static void RefreshProfileLibrary(NSString *profile, NSString *kind);

static void RecordHistoryVisit(NSString *tid, NSString *url, NSString *title) {
    if (!gHistory || !CanSaveWebURL(url)) return;
    NSDictionary *owner = FindTabOwner(tid);
    if (!owner || [owner[@"isIncognito"] boolValue]) return;
    title = PageTitle(title);
    NSString *pid = owner[@"profileId"];
    unsigned long long count = 1;
    for (NSInteger i = (NSInteger)gHistory.count - 1; i >= 0; i--) {
        NSDictionary *row = gHistory[(NSUInteger)i];
        if (![row[@"url"] isEqual:url] || ![RowProfileId(row) isEqual:pid]) continue;
        unsigned long long prior = [row[@"visitCount"] unsignedLongLongValue];
        count = prior == ULLONG_MAX ? prior : prior + 1;
        [gHistory removeObjectAtIndex:(NSUInteger)i];
    }
    NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
    NSDictionary *row = @{@"id": UniqueUIId(@"h"), @"url": url, @"title": title ?: @"", @"visitedAt": now, @"visitCount": @(count), @"profileID": @{@"rawValue": pid}};
    [gHistory insertObject:row atIndex:0];
    AppendOp(@{@"kind": @"history_add", @"url": url, @"title": title ?: @"", @"profile_id": pid, @"at": now});
    RefreshProfileLibrary(pid,@"history");
}

static BOOL ProfileHasBookmark(NSString *url, NSString *pid) {
    for (NSDictionary *row in gBookmarks) {
        if ([row[@"url"] isEqual:url] && [RowProfileId(row) isEqual:pid]) return YES;
    }
    return NO;
}

static void UpdateBookmarkState(CrabWindowController *ui) {
    if (!ui->_bookmarkButton) return;
    WKWebView *web = ui->_activeTab ? gViews[ui->_activeTab] : nil;
    NSString *url = CommittedAddress(web);
    NSString *pid = ui->_space[@"profileId"] ?: @"";
    BOOL marked = ProfileHasBookmark(url, pid);
    ui->_bookmarkButton.image = SymbolImage(marked ? @"star.fill" : @"star",
        marked ? @"Remove Bookmark" : @"Bookmark", 13, NSFontWeightMedium,
        marked ? NSColor.systemYellowColor : NSColor.controlTextColor);
    ui->_bookmarkButton.toolTip = marked ? @"Remove Bookmark" : @"Bookmark";
    [ui->_bookmarkButton setAccessibilityLabel:ui->_bookmarkButton.toolTip];
    ui->_bookmarkButton.enabled = !web.loading && CanSaveWebURL(url);
}

static NSArray *ScopedWork(CrabWindowController *ui);
static NSArray<NSString *> *LibraryKinds(void) {
    return @[@"history", @"bookmarks", @"downloads", @"work", @"saved"];
}

static NSMutableArray *LibrarySource(NSString *kind) {
    if ([kind isEqual:@"history"]) return gHistory;
    if ([kind isEqual:@"bookmarks"]) return gBookmarks;
    if ([kind isEqual:@"downloads"]) return gDownloads;
    return nil;
}

static NSArray *LibraryRowsForKind(CrabWindowController *ui, NSString *kind) {
    NSMutableArray *out = [NSMutableArray array];
    NSString *pid = ui->_space[@"profileId"] ?: @"";
    NSString *q = [ui->_libraryQuery lowercaseString];
    if ([kind isEqual:@"saved"]) {
        for (NSDictionary *row in gSavedConversations) {
            if (![ConversationString(row, @"profileId") isEqualToString:pid]) continue;
            if (q.length) {
                NSString *hay = [NSString stringWithFormat:@"%@ %@ %@", ConversationString(row, @"title"), ConversationString(row, @"url"), ConversationString(row, @"draft")];
                if ([hay rangeOfString:q options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
            }
            [out addObject:row];
        }
        return out;
    }
    if ([kind isEqual:@"work"]) {
        for (NSDictionary *row in ScopedWork(ui)) {
            if ([row[@"state"] isEqual:@"done"] && ui->_showCompleted.state != NSControlStateValueOn) continue;
            if (q.length) {
                NSString *hay = [NSString stringWithFormat:@"%@ %@ %@", row[@"title"] ?: @"", row[@"summary"] ?: @"", row[@"state"] ?: @""];
                if ([hay rangeOfString:q options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
            }
            [out addObject:row];
        }
        return out;
    }
    for (NSDictionary *row in LibrarySource(kind)) {
        if (![RowProfileId(row) isEqual:pid]) continue;
        if (q.length) {
            NSString *hay = @"";
            if ([kind isEqual:@"history"] || [kind isEqual:@"bookmarks"]) hay = [NSString stringWithFormat:@"%@ %@", row[@"title"] ?: @"", row[@"url"] ?: @""];
            else hay = [NSString stringWithFormat:@"%@ %@", row[@"fileName"] ?: @"", row[@"sourceURL"] ?: @""];
            if ([hay rangeOfString:q options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        }
        [out addObject:row];
    }
    return out;
}

static NSDictionary *DisplayedWork(CrabWindowController *ui) {
    NSInteger row = ui->_libraryTable.selectedRow;
    return [ui->_libraryKind isEqual:@"work"] && row >= 0 && (NSUInteger)row < ui->_libraryRows.count ? ui->_libraryRows[(NSUInteger)row] : nil;
}

static NSString *WorkStatus(NSDictionary *item) {
    if ([item[@"state"] isEqual:@"drafted"] && [item[@"stalledAt"] isKindOfClass:NSNumber.class]) return @"Draft · Agent disconnected";
    return @{@"drafted":@"Draft", @"running":@"Running", @"readyForReview":@"Ready for review",
             @"changesRequested":@"Changes requested", @"approved":@"Approved", @"done":@"Done",
             @"discarded":@"Discarded"}[ConversationString(item, @"state")] ?: @"Unknown";
}

static NSString *AgentName(NSDictionary *session);
static NSArray *gAgentRows;

static NSAttributedString *WorkDetail(CrabWindowController *ui, NSDictionary *item, BOOL side) {
    NSMutableAttributedString *body = [NSMutableAttributedString new];
    if (gWorkLoadError.length) {
        AppendChatBlock(body, @"Work unavailable", gWorkLoadError, NSColor.systemOrangeColor);
    } else if (!item) {
        NSString *help = (!side && ui->_libraryRows.count) ? @"Select an item to read the agent’s claim and review it." :
            !side && ui->_libraryQuery.length ? @"Try a different search or show completed work." :
            @"Work appears here when an agent submits a draft or a result.";
        AppendChatBlock(body, (!side && ui->_libraryRows.count) ? @"Work inbox" : @"No work to show", help, NSColor.secondaryLabelColor);
    } else {
        BOOL private = [item[@"isPrivate"] boolValue];
        NSDictionary *check = LocalCheck(ui,item);
        NSString *evidence = check ? [NSString stringWithFormat:@"%@ · %@", CaptureStatus(check), ObservationTime(check[@"checkedAt"])] :
            private ? @"Private · Page checks are unavailable." : [item[@"tabIDs"] count] ?
            @"No local check yet · Check Result reads open pages only" : @"No referenced pages to check";
        AppendChatBlock(body, [@"Site outcome unverified · " stringByAppendingString:evidence], WorkAdvice, NSColor.labelColor);
        if (side && ![item[@"state"] isEqual:@"readyForReview"])
            AppendChatBlock(body, WorkStatus(item), ConversationString(item, @"title"), NSColor.labelColor);
        NSString *headline = [NSString stringWithFormat:@"%@Agent report · Claim %@ · Unverified",
            private ? @"Private · " : @"", item[@"claimRevision"] ?: item[@"revision"] ?: @0];
        NSString *report = ConversationString(item, @"summary");
        AppendChatBlock(body, headline, report.length ? report : @"No summary provided.", NSColor.secondaryLabelColor);
        if ([item[@"state"] isEqual:@"readyForReview"])
            AppendChatBlock(body, @"Your decision", @"Approve, request changes or discard this claim. Approval records your review; it does not save or submit anything on the site.", NSColor.labelColor);
        if (private) AppendChatBlock(body, @"Only in this tab", @"Closing this private tab discards the work and your review.", NSColor.systemPurpleColor);
        if (ConversationString(item, @"reviewComment").length) AppendChatBlock(body, @"Your note", item[@"reviewComment"], NSColor.systemBlueColor);
        if (!private) AppendChatBlock(body, @"Sharing", @"Use the browser’s Agent menu to take over the current tab or pause sharing across tabs. Neither cancels a website action.", NSColor.secondaryLabelColor);
    }
    return body;
}

static NSArray *ScopedWork(CrabWindowController *ui) {
    NSString *key = [@"ps_" stringByAppendingString:ui->_activeTab ?: @""];
    return ActiveProfileIncognito(ui) ? gPrivateWork[key] ?: @[] : gWorkItems;
}

static BOOL WorkCanPersonTransition(NSDictionary *item, NSString *to) {
    NSString *state = ConversationString(item, @"state");
    if ([state isEqual:@"drafted"] || [state isEqual:@"running"]) return [to isEqual:@"discarded"];
    if ([state isEqual:@"readyForReview"])
        return [to isEqual:@"approved"] || [to isEqual:@"changesRequested"] || [to isEqual:@"discarded"];
    if ([state isEqual:@"changesRequested"])
        return [to isEqual:@"discarded"] || [to isEqual:@"done"];
    if ([state isEqual:@"approved"] || [state isEqual:@"discarded"]) return [to isEqual:@"done"];
    return NO;
}

static BOOL CurrentScopedWork(CrabWindowController *ui, NSDictionary *snapshot) {
    NSString *wid = ConversationString(snapshot, @"id");
    if (!wid.length || [snapshot[@"isPrivate"] boolValue] != ActiveProfileIncognito(ui)) return NO;
    BOOL matched = NO;
    for (NSDictionary *item in ScopedWork(ui)) {
        if (![item[@"id"] isEqual:wid]) continue;
        if (matched || ![item isEqual:snapshot]) return NO;
        matched = YES;
    }
    return matched;
}

static void UpdateSideWork(CrabWindowController *ui) {
    if (!ui->_sideWorkPicker) return;
    NSString *previous = [ui->_sideWorkPicker.selectedItem.representedObject objectForKey:@"id"];
    NSString *selected = ui->_selectedWorkId ?: previous;
    [ui->_sideWorkPicker removeAllItems];
    if (ui->_workSwitcher.selectedSegment != 1) { ui->_sideWorkText.string = @""; return; }
    for (NSDictionary *item in ScopedWork(ui).reverseObjectEnumerator) {
        if ([item[@"state"] isEqual:@"done"]) continue;
        NSMenuItem *entry = [[NSMenuItem alloc] initWithTitle:ConversationString(item, @"title") action:nil keyEquivalent:@""];
        entry.representedObject = item;
        [ui->_sideWorkPicker.menu addItem:entry];
        if ([selected isEqual:item[@"id"]]) { [ui->_sideWorkPicker selectItem:entry]; ui->_selectedWorkId = nil; }
    }
    NSDictionary *item = ui->_sideWorkPicker.selectedItem.representedObject;
    ui->_sideWorkPicker.enabled = item != nil;
    ui->_sideReview.enabled = item != nil && !gWorkLoadError;
    ui->_sideWorkPicker.hidden = !item;
    ui->_sideReview.hidden = !item;
    if (!item) {
        ui->_sideWorkText.string = gWorkLoadError ?: @"Choose Keep Reply in a page thread to save an answer here for review.";
        ui->_sideWorkText.textColor = NSColor.labelColor;
        return;
    }
    ui->_sideWorkText.textColor = NSColor.textColor;
    RefreshReadingText(ui->_sideWorkText, WorkDetail(ui, item, YES), [previous isEqual:item[@"id"]], NO);
}

static void UpdateWorkDetail(CrabWindowController *ui) {
    BOOL shown = [ui->_libraryKind isEqual:@"work"];
    ui->_workDetails.hidden = ui->_showCompleted.hidden = !shown;
    ui->_workDetailHeight.constant = shown ? 136 : 0;
    ui->_libraryPanel.title = shown ? @"Library — Work" : @"Library";
    if (!shown) { ui->_workDetailText.string = @""; ui->_workDetailId = nil; return; }
    NSDictionary *item = DisplayedWork(ui);
    RefreshReadingText(ui->_workDetailText, WorkDetail(ui, item, NO), [ui->_workDetailId isEqual:item[@"id"]], NO);
    ui->_workDetailId = item[@"id"];
}

static NSString *CurrentTabAddress(CrabWindowController *ui) {
    if (!ui->_activeTab.length) return @"";
    NSString *url = CommittedAddress(gViews[ui->_activeTab]);
    if (!url.length) url = TabForId(ui, ui->_activeTab)[@"url"];
    return [url isEqual:@"about:blank"] ? @"" : url ?: @"";
}

static NSString *UnfinishedAddress(CrabWindowController *ui, NSString *tab) {
    if ([ui->_activeTab isEqual:tab] && ui->_addressEdited) {
        NSString *input = ui->_address.stringValue;
        return input.length && ![input isEqual:CurrentTabAddress(ui)] ? input : nil;
    }
    return ((CrabWebView *)gViews[tab]).addressDraft;
}

static BOOL BrowserEditInProgress(CrabWindowController *ui) {
    return EditingText(ui->_window) || ui->_chooser || ui->_markup || ui->_pageConsent || ActiveBrowserPage(ui).addressDraft ||
        (ui->_address && ![ui->_address.stringValue isEqual:CurrentTabAddress(ui)]);
}

static BOOL LibraryOpensInBackground(CrabWindowController *ui) {
    return BrowserEditInProgress(ui) || (ui->_activeTab && BNKEditedDocuments(ui->_activeTab));
}

static NSString *DownloadFileIdentity(NSString *path) {
    struct stat file;
    if (!path.isAbsolutePath || lstat(path.fileSystemRepresentation, &file) || !S_ISREG(file.st_mode)) return nil;
    return [NSString stringWithFormat:@"%llu:%lld:%ld", (unsigned long long)file.st_ino,
        (long long)file.st_birthtimespec.tv_sec, file.st_birthtimespec.tv_nsec];
}

static NSURL *RevealableDownload(NSDictionary *row) {
    NSString *path = ConversationString(row, @"destination");
    if (![row[@"state"] isEqual:@"completed"]) return nil;
    NSString *expected = ConversationString(row, @"fileIdentity");
    NSString *current = DownloadFileIdentity(path);
    return current && (!expected.length || [expected isEqual:current]) ? [NSURL fileURLWithPath:path isDirectory:NO] : nil;
}

static void UpdateLibraryButtons(CrabWindowController *ui) {
    NSInteger selected = ui->_libraryTable ? ui->_libraryTable.selectedRow : -1;
    BOOL has = selected >= 0 && (NSUInteger)selected < ui->_libraryRows.count;
    BOOL downloadsKind = [ui->_libraryKind isEqual:@"downloads"];
    BOOL workKind = [ui->_libraryKind isEqual:@"work"];
    BOOL savedKind = [ui->_libraryKind isEqual:@"saved"];
    if (ui->_libraryOpenButton) {
        ui->_libraryOpenButton.hidden = workKind;
        ui->_libraryOpenButton.enabled = has;
        ui->_libraryOpenButton.title = downloadsKind ? @"Reveal" : savedKind ? @"Restore" :
            LibraryOpensInBackground(ui) ? @"Open in Background" : @"Open";
        if (downloadsKind && has) ui->_libraryOpenButton.enabled = RevealableDownload(ui->_libraryRows[(NSUInteger)selected]) != nil;
    }
    if (ui->_libraryRemoveButton) {
        ui->_libraryRemoveButton.enabled = has && !(downloadsKind && [ui->_libraryRows[(NSUInteger)selected][@"state"] isEqual:@"receiving"]);
        ui->_libraryRemoveButton.hidden = workKind;
        ui->_libraryRemoveButton.title = savedKind ? @"Stop Saving" : @"Remove";
    }
    ui->_libraryRenameButton.hidden = ![ui->_libraryKind isEqual:@"bookmarks"];
    ui->_libraryRenameButton.enabled = has;
    if (ui->_libraryCancelButton) {
        ui->_libraryCancelButton.hidden = !downloadsKind;
        BOOL active = downloadsKind && has && [ui->_libraryRows[(NSUInteger)selected][@"state"] isEqual:@"receiving"];
        ui->_libraryCancelButton.enabled = active;
    }
    UpdateWorkDetail(ui);
    ui->_workListBottom.constant = workKind ? -27 : -1;
    if (workKind && gWorkLoadError.length) has = NO;
    if (ui->_workCheckButton) {
        ui->_workCheckButton.hidden = !workKind;
        ui->_workCheckButton.enabled = workKind && has && !ActiveProfileIncognito(ui) && CurrentScopedWork(ui,DisplayedWork(ui));
    }
    if (ui->_libraryClearButton) ui->_libraryClearButton.hidden = !gHistory || ActiveProfileIncognito(ui) || ![ui->_libraryKind isEqual:@"history"];
    NSString *notice = savedKind ? gConversationsArchiveError : nil;
    if (!gHistory && [ui->_libraryKind isEqual:@"history"]) notice = @"History is unavailable. Check access to history.json and reopen CrabScape.";
    if (!notice.length && !workKind && !ui->_libraryRows.count) {
        if (ui->_libraryQuery.length) notice = @"No matches. Try a different search.";
        else if (downloadsKind) notice = @"Downloads for this profile will appear here.";
        else if (ActiveProfileIncognito(ui) && savedKind) notice = @"Private conversations can’t be saved.";
        else if (savedKind) notice = @"Choose Save in a page conversation to find it here.";
        else if ([ui->_libraryKind isEqual:@"bookmarks"]) notice = @"Press ⌘D on a page to bookmark it.";
        else if ([ui->_libraryKind isEqual:@"history"])
            notice = ActiveProfileIncognito(ui) ? @"Private browsing doesn’t record visits." : @"No pages visited in this profile yet.";
    }
    ui->_libraryNotice.hidden = !notice.length;
    ui->_libraryNotice.stringValue = notice ?: @"";
    NSDictionary *selectedWork = workKind && has ? ui->_libraryRows[(NSUInteger)selected] : nil;
    if (ui->_workApproveButton) { ui->_workApproveButton.hidden = !workKind; ui->_workApproveButton.enabled = workKind && has && WorkCanPersonTransition(selectedWork, @"approved"); }
    if (ui->_workChangesButton) { ui->_workChangesButton.hidden = !workKind; ui->_workChangesButton.enabled = workKind && has && WorkCanPersonTransition(selectedWork, @"changesRequested"); }
    if (ui->_workDiscardButton) { ui->_workDiscardButton.hidden = !workKind; ui->_workDiscardButton.enabled = workKind && has && WorkCanPersonTransition(selectedWork, @"discarded"); }
    if (ui->_workDoneButton) { ui->_workDoneButton.hidden = !workKind; ui->_workDoneButton.enabled = workKind && has && WorkCanPersonTransition(selectedWork, @"done"); }
    if (ui->_librarySearch && !ui->_librarySearch.currentEditor) ui->_librarySearch.stringValue = ui->_libraryQuery ?: @"";
    if (ui->_libraryTabs) {
        NSUInteger idx = [LibraryKinds() indexOfObject:ui->_libraryKind ?: @"history"];
        ui->_libraryTabs.selectedSegment = idx == NSNotFound ? 0 : (NSInteger)idx;
    }
}

static void RefreshLibraryTable(CrabWindowController *ui) {
    NSDictionary *selected = nil;
    NSInteger prevRow = ui->_libraryTable ? ui->_libraryTable.selectedRow : -1;
    if (prevRow >= 0 && (NSUInteger)prevRow < ui->_libraryRows.count) {
        selected = ui->_libraryRows[(NSUInteger)prevRow];
    }
    ui->_libraryRows = LibraryRowsForKind(ui, ui->_libraryKind ?: @"history");
    if (ui->_libraryTable) {
        ui->_updating = YES;
        [ui->_libraryTable reloadData];
        if (selected) {
            // Local rows retain identity. Older bookmarks can share an ID
            // when created in the same second. Work and Saved reload from disk.
            NSUInteger next = [ui->_libraryRows indexOfObjectIdenticalTo:selected];
            if (next == NSNotFound && selected[@"id"] && ([ui->_libraryKind isEqual:@"work"] || [ui->_libraryKind isEqual:@"saved"]))
                next = [[ui->_libraryRows valueForKey:@"id"] indexOfObject:selected[@"id"]];
            if (next == NSNotFound) [ui->_libraryTable deselectAll:nil];
            else if ((NSInteger)next != ui->_libraryTable.selectedRow)
                [ui->_libraryTable selectRowIndexes:[NSIndexSet indexSetWithIndex:next] byExtendingSelection:NO];
        }
        ui->_updating = NO;
    }
    UpdateLibraryButtons(ui);
}

// AppKit yields to the Blood owner of the review state machine. Watch atomic
// replacements, including ones made by another local bridge or the CLI.
static void PresentWorkInbox(CrabWindowController *ui, NSDictionary *reply);
static void SyncWorkInbox(CrabWindowController *ui, BOOL acknowledge) {
    if (!ui || ui->_retired || gLocked || gUiRequest || !gSupportPath.length) return;
    NSString *path = [gSupportPath stringByAppendingPathComponent:@"workspace.json"];
    NSDictionary *stamp = StoreStamp(path);
    BOOL refresh = ![stamp isEqual:gWorkStamp] || (acknowledge && gWorkLoadError.length);
    BOOL due = gWorkNextUpdate > 0 && NSDate.date.timeIntervalSince1970 >= gWorkNextUpdate;
    if (!refresh && !acknowledge && !due) return;
    gWorkStamp = stamp;
    BOOL seen = !ActiveProfileIncognito(ui) &&
        ((ChosenWindow(ui->_libraryPanel) && (acknowledge || [ui->_libraryKind isEqual:@"work"])) ||
         (ChosenWindow(ui->_window) && (acknowledge || (ui->_workSwitcher.selectedSegment == 1 && !ui->_chatPane.hidden))));
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"kind":@"work_sync", @"refresh":@(refresh), @"acknowledge":@(seen)} options:0 error:nil];
    QueueUIRequest(data, ^(NSDictionary *reply) { PresentWorkInbox(ui, reply); });
}

static void RefreshWorkScope(CrabWindowController *ui) {
    if (ui->_observationPanel.visible) RefreshObservationPanel(ui);
    UpdateSideWork(ui);
    if ([ui->_libraryKind isEqual:@"work"]) RefreshLibraryTable(ui);
}

static void PresentWorkInbox(CrabWindowController *ui, NSDictionary *reply) {
    if (gLocked || gClosed || ui->_retired) { gWorkStamp = nil; return; }
    if (reply[@"attention"]) {
        NSUInteger count = [reply[@"attention"] unsignedIntegerValue];
        for (CrabWindowController *window in gWindows) {
            window->_workAttention.stringValue = count ? [NSString stringWithFormat:@"●  %lu ready for review", (unsigned long)count] : @"";
            window->_workAttention.hidden = count == 0;
            window->_workAttentionHeight.constant = count ? 22 : 0;
        }
        gDismissWork.enabled = count != 0;
        NSTimeInterval next = [reply[@"next"] doubleValue];
        gWorkNextUpdate = next > NSDate.date.timeIntervalSince1970 ? next : 0;
        BOOL recovered = gWorkLoadError.length && [reply[@"items"] isKindOfClass:NSArray.class];
        if (recovered) gWorkLoadError = nil;
        if ([reply[@"items"] isKindOfClass:NSArray.class] && (recovered || ![reply[@"items"] isEqual:gWorkItems])) {
            gWorkItems = [reply[@"items"] mutableCopy];
            for (NSString *wid in gWorkObservations.allKeys) {
                if (![WorkGeneration(FindWorkItem(wid)) isEqual:gWorkObservations[wid][@"generation"]]) InvalidateWorkObservation(ui, wid);
            }
            for (CrabWindowController *other in gWindows) {
                RefreshWorkScope(other);
            }
        } else if (ui->_libraryPanel.visible) UpdateLibraryButtons(ui);
        return;
    }
    NSString *error = ConversationString(reply, @"error");
    gWorkLoadError = error.length ? error : @"Could not read the work inbox.";
    gWorkNextUpdate = 0;
    for (CrabWindowController *window in gWindows) RefreshWorkScope(window);
}

static void UpdateNavigationBanner(CrabWindowController *ui);
static void UpdateControlAvailability(CrabWindowController *ui);

static NSString *SettingsString(NSString *key, NSString *fallback) {
    id value = gSettings[key];
    return [value isKindOfClass:NSString.class] && ((NSString *)value).length ? value : fallback;
}

static double SettingsDefaultZoom(void) {
    id value = gSettings[@"defaultZoom"];
    if (![value isKindOfClass:NSNumber.class]) return 1.0;
    double z = [value doubleValue];
    if (!(z >= 0.25 && z <= 5.0)) return 1.0;
    return z;
}

static void ApplyDefaultZoom(WKWebView *web) {
    if (!web) return;
    double z = SettingsDefaultZoom();
    if (z < 0.999 || z > 1.001) web.pageZoom = z;
}


static void AttachPermissionArgs(CrabWindowController *ui, NSMutableDictionary *args) {
    if (!args) return;
    if (gSupportPath.length) args[@"permissionStore"] = [gSupportPath stringByAppendingPathComponent:@"web-permissions.json"];
    args[@"permissionScope"] = ui->_profileUUID.length ? ui->_profileUUID : @"private";
}


static void PageError(CrabWindowController *ui, CrabWebView *web, NSString *message);

static NSString *DownloadSummary(NSDictionary *item) {
    NSString *state = item[@"state"];
    NSString *label = [state isEqual:@"receiving"] ? @"Downloading" : [state capitalizedString];
    NSString *bytes = FormatBytes(item[@"receivedBytes"]);
    if ([state isEqual:@"receiving"] && [item[@"totalBytes"] unsignedLongLongValue] > 0)
        bytes = [NSString stringWithFormat:@"%@ of %@",bytes,FormatBytes(item[@"totalBytes"])];
    return [NSString stringWithFormat:@"%@ — %@ · %@",item[@"fileName"] ?: @"Download",label,bytes];
}

static void RefreshProfileLibrary(NSString *profile, NSString *kind) {
    if (gLocked || gClosed) return;
    for (CrabWindowController *ui in gWindows) {
        if (ui->_retired || ![ui->_space[@"profileId"] isEqual:profile]) continue;
        if ([kind isEqual:@"bookmarks"]) UpdateBookmarkState(ui);
        if (!ui->_libraryPanel.visible || ![ui->_libraryKind isEqual:kind]) continue;
        // Keep the same row at the top when another window inserts an item.
        NSTableView *table = ui->_libraryTable;
        NSPoint origin = table.visibleRect.origin;
        NSInteger first = [table rowAtPoint:origin];
        NSDictionary *anchor = first > 0 && (NSUInteger)first < ui->_libraryRows.count ? ui->_libraryRows[(NSUInteger)first] : nil;
        RefreshLibraryTable(ui);
        if (anchor) {
            NSUInteger next = [ui->_libraryRows indexOfObjectIdenticalTo:anchor];
            if (next != NSNotFound && next != (NSUInteger)first) {
                origin.y += ((NSInteger)next-first) * (table.rowHeight + table.intercellSpacing.height);
                [table scrollPoint:origin];
            }
        }
    }
}

static void EndPrivateLibrary(NSString *pid) {
    for (NSMutableArray *rows in @[gDownloads,gBookmarks])
        for (NSDictionary *row in rows.copy)
            if ([RowProfileId(row) isEqual:pid]) [rows removeObjectIdenticalTo:row];
}

// Keep edits in the checkpoint until Blood acknowledges them. A new
// profile must first be committed with the workspace that owns it.
static void SyncLibrary(NSTimeInterval now) {
    if (!gLibraryPending || gClosed || gLocked || gUiRequest) return;
    BOOL reviewing = NO;
    for (CrabWindowController *ui in gWindows)
        if ([ui->_libraryKind isEqual:@"history"] && ui->_libraryPanel.attachedSheet) reviewing = YES;
    NSMutableSet *newProfiles = [NSMutableSet set];
    NSMutableArray *batch = [NSMutableArray array];
    NSString *store = nil;
    BOOL deferred = NO;
    for (NSDictionary *op in gOps) {
        if ([op[@"kind"] isEqual:@"new_profile"]) [newProfiles addObject:op[@"profile_id"]];
        NSString *source = LibraryStore(op);
        if (!source || [newProfiles containsObject:op[@"profile_id"]]) continue;
        if ((reviewing && [source isEqual:@"history"]) || now < [gLibraryRetries[source][@"after"] doubleValue]) {
            deferred = YES;
            continue;
        }
        if (!store) store = source;
        if (![source isEqual:store]) continue;
        [batch addObject:op];
        if (batch.count == 100) break;
    }
    if (!batch.count) { gLibraryPending = deferred; return; }
    // Retry the identical packet. Newer changes get their own receipt.
    NSDictionary *request = gLibraryRetries[store][@"request"] ?:
        @{@"kind":@"library_sync", @"store":store, @"launch":gLibraryLaunch, @"batch_id":NSUUID.UUID.UUIDString, @"ops":batch};
    NSArray *sent = request[@"ops"];
    QueueUIRequest(Encoded(request), ^(NSDictionary *reply) {
        BOOL saved = [reply[@"saved"] isEqual:@YES];
        if (saved) {
            for (NSDictionary *op in sent) [gOps removeObjectIdenticalTo:op];
            [gLibraryRetries removeObjectForKey:store];
            WorkspaceChanged();
        } else gLibraryRetries[store] = @{@"request":request, @"after":@(now + 5)};
        NSString *message = [NSString stringWithFormat:@"Couldn’t save %@. CrabScape will retry.",store];
        for (CrabWindowController *ui in gWindows) {
            NSPanel *panel = ui->_libraryPanel;
            if (saved && [panel.subtitle isEqual:message]) panel.subtitle = @"";
            if (!saved && panel.visible && !panel.subtitle.length && [ui->_libraryKind isEqual:store] &&
                [[sent valueForKey:@"profile_id"] containsObject:ui->_space[@"profileId"]]) panel.subtitle = message;
        }
    });
}

static NSMutableDictionary *LiveDownload(NSString *tid, NSDictionary *info) {
    NSString *rid = ConversationString(info, @"id");
    if (!rid.length || !tid.length) return nil;
    for (NSMutableDictionary *row in gDownloads) {
        if ([row[@"_tabId"] isEqual:tid] && [row[@"id"] isEqual:rid] &&
            [row[@"state"] isEqual:@"receiving"] && [row[@"startedAt"] isEqual:info[@"startedAt"]] &&
            [RowProfileId(row) isEqual:FindTabOwner(tid)[@"profileId"]]) return row;
    }
    return nil;
}

static BOOL CancelDownloadRow(NSDictionary *row) {
    NSString *tid = row[@"_tabId"];
    if (!tid.length || !gViews[tid] || gViews[tid] != BNKView(tid) || LiveDownload(tid,row) != row) return NO;
    __block BOOL canceled = NO;
    WebCall(@"preview_download_status", @{@"tabId":tid}, @"", ^(Object status) {
        for (NSDictionary *info in status[@"downloads"]) {
            if (LiveDownload(tid,info) != row || ![info[@"path"] isEqual:row[@"destination"]]) continue;
            WebCall(@"preview_cancel_download", @{@"tabId":tid, @"id":row[@"id"]}, @"", ^(Object result) {
                canceled = [result[@"canceled"] boolValue];
            });
            break;
        }
    });
    return canceled;
}

static NSArray *ActiveDownloads(NSString *window, NSString *tab) {
    NSMutableArray *active = [NSMutableArray array];
    for (NSDictionary *row in gDownloads) {
        NSString *tid = row[@"_tabId"];
        if (!tid || (tab && ![tid isEqual:tab]) || (window && ![FindTabOwner(tid)[@"windowId"] isEqual:window])) continue;
        [active addObject:@{@"_tabId":tid, @"id":row[@"id"], @"profileID":row[@"profileID"], @"startedAt":row[@"startedAt"]}];
    }
    return active;
}

// Events arrive on the originating view, even after switching spaces or
// moving the tab. A destination is never an identifier: names can be reused.
@implementation CrabWebView (Downloads)
- (NSString *)bnkDownloadDirectory {
    if (gClosed || gLocked || !self.tabID.length || gViews[self.tabID] != self || !FindTabOwner(self.tabID)) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = SettingsString(@"downloadDir", @"");
    if (!dir.length) dir = [fm URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject.path;
    if (!dir.isAbsolutePath || ![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) return nil;
    return dir;
}
- (void)bnkDownloadEvent:(NSString *)type data:(NSDictionary *)data {
    NSString *tid = self.tabID;
    if (gClosed || !tid.length || gViews[tid] != self) return;
    NSDictionary *owner = FindTabOwner(tid);
    NSString *pid = owner[@"profileId"];
    if (!pid.length) return;
    NSString *rid = ConversationString(data,@"id"), *path = ConversationString(data,@"path");
    if (!rid.length || !path.isAbsolutePath) {
        CrabWindowController *ui = WindowWithID(owner[@"windowId"]);
        if (ui && !gLocked && [type isEqual:@"download.failed"])
            PageError(ui,self,@"Couldn’t save this download. Choose a folder in Settings.");
        return;
    }
    if ([type isEqual:@"download.started"]) {
        if (![data[@"startedAt"] isKindOfClass:NSNumber.class]) return;
        for (NSDictionary *existing in gDownloads)
            if ([existing[@"id"] isEqual:rid] && [RowProfileId(existing) isEqual:pid]) return;
        NSString *source = ConversationString(data,@"sourceURL");
        NSMutableDictionary *row = [@{@"id":rid, @"profileID":@{@"rawValue":pid}, @"_tabId":tid,
            @"fileName":path.lastPathComponent, @"destination":path, @"state":@"receiving",
            @"sourceURL":TransientAddress(source) ? @"" : source, @"startedAt":data[@"startedAt"],
            @"receivedBytes":@0, @"totalBytes":data[@"totalBytes"] ?: @0} mutableCopy];
        [gDownloads insertObject:row atIndex:0];
    } else {
        NSMutableDictionary *row = LiveDownload(tid,data);
        NSString *state = [type isEqual:@"download.finished"] ? @"completed" :
            [type isEqual:@"download.failed"] ? @"failed" : [type isEqual:@"download.canceled"] ? @"canceled" : nil;
        if (!row || !state || ![path.stringByDeletingLastPathComponent isEqual:[row[@"destination"] stringByDeletingLastPathComponent]]) return;
        row[@"fileName"] = path.lastPathComponent;
        row[@"destination"] = path;
        row[@"receivedBytes"] = data[@"receivedBytes"] ?: row[@"receivedBytes"];
        row[@"totalBytes"] = data[@"totalBytes"] ?: row[@"totalBytes"];
        row[@"state"] = state;
        if ([state isEqual:@"completed"]) row[@"fileIdentity"] = DownloadFileIdentity(path) ?: @"unavailable";
        [row removeObjectForKey:@"_tabId"];
        AppendOp(@{@"kind":@"download_record", @"id":rid, @"profile_id":pid, @"file_name":row[@"fileName"],
            @"source_url":row[@"sourceURL"], @"destination":path, @"state":state, @"started_at":row[@"startedAt"],
            @"file_identity":row[@"fileIdentity"] ?: @"",
            @"received_bytes":row[@"receivedBytes"], @"total_bytes":row[@"totalBytes"]});
    }
    RefreshProfileLibrary(pid,@"downloads");
}
@end

// Poll just the transfers displayed by an open Library, once per tab. No
// page event draining or table reload while the byte counters change.
static void RefreshDownloadProgress(void) {
    NSMutableSet *tabs = [NSMutableSet set];
    for (CrabWindowController *ui in gWindows) {
        if (!ui->_libraryPanel.visible || ![ui->_libraryKind isEqual:@"downloads"]) continue;
        for (NSDictionary *row in ui->_libraryRows) if (row[@"_tabId"]) [tabs addObject:row[@"_tabId"]];
    }
    for (NSString *tid in tabs) {
        if (!gViews[tid]) continue;
        WebCall(@"preview_download_status", @{@"tabId":tid}, @"", ^(Object result) {
            for (NSDictionary *info in result[@"downloads"]) {
                NSMutableDictionary *row = LiveDownload(tid,info);
                if (!row || ![row[@"destination"] isEqual:info[@"path"]] ||
                    ([row[@"receivedBytes"] isEqual:info[@"receivedBytes"]] && [row[@"totalBytes"] isEqual:info[@"totalBytes"]])) continue;
                row[@"receivedBytes"] = info[@"receivedBytes"];
                row[@"totalBytes"] = info[@"totalBytes"];
                for (CrabWindowController *ui in gWindows) {
                    if (!ui->_libraryPanel.visible || ![ui->_libraryKind isEqual:@"downloads"]) continue;
                    NSUInteger index = [ui->_libraryRows indexOfObjectIdenticalTo:row];
                    if (index == NSNotFound) continue;
                    NSTableCellView *cell = [ui->_libraryTable viewAtColumn:0 row:(NSInteger)index makeIfNecessary:NO];
                    cell.textField.stringValue = DownloadSummary(row);
                }
            }
        });
    }
}

static void LibraryRemoveRow(CrabWindowController *ui, NSDictionary *row, NSString *kind) {
    NSString *pid = ui->_space[@"profileId"];
    NSString *rid = ConversationString(row, @"id");
    if (!pid.length || !rid.length) return;
    if (![RowProfileId(row) isEqual:pid] || [LibrarySource(kind) indexOfObjectIdenticalTo:row] == NSNotFound) return;
    [LibrarySource(kind) removeObjectIdenticalTo:row];
    if ([kind isEqual:@"downloads"]) {
        AppendOp(@{@"kind":@"downloads_remove", @"id":rid, @"profile_id":pid, @"started_at":row[@"startedAt"] ?: @0});
    } else if ([kind isEqual:@"bookmarks"]) {
        AppendOp(@{@"kind":@"bookmark_remove", @"id":rid, @"url":row[@"url"] ?: @"",
                   @"profile_id":pid, @"seen_at":row[@"createdAt"] ?: @0, @"seen_title":row[@"title"] ?: @""});
    } else {
        AppendOp(@{@"kind":@"history_remove", @"id":rid, @"url":row[@"url"] ?: @"",
                   @"profile_id":pid, @"seen_at":row[@"visitedAt"] ?: @0, @"seen_count":row[@"visitCount"] ?: @1});
    }
    RefreshProfileLibrary(pid,kind);
}

static void SelectTab(CrabWindowController *ui, NSString *tabId);
static void AssignTabToPane(CrabWindowController *ui, NSString *paneId, NSString *tabId);
static void SplitTab(CrabWindowController *ui, NSString *tid, BOOL rowSplit);
static void SwitchToSpace(CrabWindowController *ui, NSMutableDictionary *space);

static void ProjectActiveSpace(CrabWindowController *ui, NSMutableDictionary *space) {
    space[@"tabs"] = ui->_tabs;
    space[@"panes"] = ui->_paneItems;
    space[@"layout"] = ui->_layout;
    space[@"active"] = ui->_activeTab ?: @"";
    space[@"activePane"] = ui->_activePane ?: @"";
}

static void SaveActiveSpaceState(CrabWindowController *ui) {
    if (!ui->_space) return;
    if (!ActiveProfileIncognito(ui)) {
        ui->_lastPublicSpace = ui->_space[@"id"];
        WorkspaceChanged();
    }
    ProjectActiveSpace(ui, ui->_space);
    for (NSMutableDictionary *tab in ui->_tabs) {
        NSString *tid = tab[@"id"];
        WKWebView *web = gViews[tid];
        NSString *address = CommittedAddress(web);
        if (address.length) tab[@"url"] = address;
        if (![tab[@"renamed"] boolValue]) tab[@"title"] = WebTitle(web, tab[@"title"]);
    }
}

static NSDictionary *WindowPlacement(CrabWindowController *ui) {
    return @{@"id":ui->_windowId, @"frame":ui->_window.stringWithSavedFrame,
             @"sidebarCollapsed":@(ui->_sidebarCollapsed), @"agentHidden":@(ui->_agentHidden),
             @"agentFirst":@(ui->_agentFirst)};
}

// Never modify a live tab or the undo stack while projecting a checkpoint.
// Page titles are recomputed on load. Only a person's custom name is needed.
static NSDictionary *SavedProfile(NSDictionary *profile) {
    NSMutableDictionary *copy = [profile mutableCopy];
    NSMutableArray *spaces = [NSMutableArray array];
    for (NSDictionary *space in profile[@"spaces"]) {
        NSMutableDictionary *snapshot = [space mutableCopy];
        CrabWindowController *ui = WindowWithID(space[@"windowId"]);
        if (ui && ui->_space == space) ProjectActiveSpace(ui,snapshot);
        for (NSString *key in @[@"tabs",@"recentlyClosed"]) {
            NSMutableArray *tabs = [snapshot[key] mutableCopy];
            if (!tabs) continue;
            for (NSUInteger i=0; i<tabs.count; ++i) {
                NSMutableDictionary *tab = [tabs[i] mutableCopy];
                NSString *url = [key isEqual:@"tabs"] ? CommittedAddress(gViews[tab[@"id"]]) : nil;
                if (!url.length) url = tab[@"url"];
                tab[@"url"] = !url.length || TransientAddress(url) ? @"about:blank" : url;
                tab[@"title"] = [tab[@"renamed"] boolValue] ? PageTitle(tab[@"title"]) : @"";
                tabs[i] = tab;
            }
            snapshot[key] = tabs;
        }
        [spaces addObject:snapshot];
    }
    copy[@"spaces"] = spaces;
    return copy;
}

// An in-flight save can overtake this snapshot. The store commits the
// launch and sequence with its edits, so recovery skips those already saved.
static NSData *WorkspacePatch(void) {
    if (!gPatchPath.length || !gWindows.count) return nil;
    NSMutableArray *windows = [NSMutableArray array];
    NSMutableDictionary *placements = gWindowPlacements.mutableCopy;
    for (CrabWindowController *ui in gWindows) {
        NSString *sid = ActiveProfileIncognito(ui) ? ui->_lastPublicSpace : ui->_space[@"id"];
        if (!sid.length || ui->_retired) return nil;
        [windows addObject:@{@"id":ui->_windowId, @"activeSpace":sid}];
        placements[ui->_windowId] = WindowPlacement(ui);
    }
    NSMutableArray *profiles = [NSMutableArray array];
    for (NSDictionary *profile in gProfiles) {
        if ([profile[@"isIncognito"] boolValue] || [profile[@"isAgent"] boolValue]) continue;
        [profiles addObject:SavedProfile(profile)];
    }
    NSMutableArray *ops = [NSMutableArray array], *pending = [NSMutableArray array];
    NSSet *owners = [NSSet setWithArray:[profiles valueForKey:@"id"]];
    for (NSDictionary *op in gOps) {
        if (!LibraryStore(op)) [ops addObject:op];
        else if ([owners containsObject:op[@"profile_id"]]) [pending addObject:op];
    }
    NSMutableArray *discarded = [NSMutableArray array];
    for (NSArray *ids in gDiscardedTabs.allValues) [discarded addObjectsFromArray:ids];
    [placements removeObjectsForKeys:gClosedWindows.array];
    NSDictionary *patch = @{@"batchID":NSUUID.UUID.UUIDString, @"baseBatchID":gBaseBatchID,
        @"libraryLaunch":gLibraryLaunch, @"pendingLibrary":pending,
        @"focusedWindow":FrontWindow()->_windowId, @"windowPlacements":placements.allValues,
        @"windows":windows, @"closedWindows":gClosedWindows.array, @"discardedTabs":discarded,
        @"profiles":profiles, @"ops":ops};
    NSData *data = [NSJSONSerialization dataWithJSONObject:patch options:0 error:nil];
    return data.length <= 64 * 1024 * 1024 ? data : nil;
}

static void CheckpointWindows(NSTimeInterval now) {
    if (!gCheckpointDue || now < gCheckpointDue || gCheckpointWriting || gSaving || gClosed ||
        gLocked || gRestoringWindows || gDraggingTab) return;
    for (CrabWindowController *ui in gWindows) if (ui->_window.inLiveResize) return;
    NSData *data = WorkspacePatch();
    NSString *path = gPatchPath;
    dispatch_queue_t writer = gPatchWriter;
    gCheckpointWriting = YES;
    gCheckpointDue = 0;
    // Only immutable bytes reach the worker. Edits during this write set
    // another deadline; completion must not mark those edits as saved.
    dispatch_async(writer, ^{
        BOOL saved = data && BNKWritePrivateData(path, data);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (writer != gPatchWriter) return;
            gCheckpointWriting = NO;
            if (gClosed) return;
            if (!saved) gCheckpointDue = NSProcessInfo.processInfo.systemUptime + 5;
            NSString *notice = @"Couldn’t save the windows. CrabScape will retry.";
            for (CrabWindowController *ui in gWindows) {
                NSWindow *window = ui->_window;
                if (saved && [window.subtitle isEqual:notice]) window.subtitle = @"";
                if (!saved && !gLocked && !window.subtitle.length) window.subtitle = notice;
            }
            if (saved && gCheckpointDue) CheckpointWindows(NSProcessInfo.processInfo.systemUptime);
        });
    });
}

static BOOL SavePatch(void) {
    for (CrabWindowController *ui in gWindows) {
        if (ui->_activeTab.length) SyncSavedConversationForTabIfSaved(ui, ui->_activeTab);
        for (NSString *tab in ui->_savedSyncs.allKeys) SyncSavedConversationForTabIfSaved(ui, tab);
    }
    NSData *data = WorkspacePatch();
    if (!data) return NO;
    // The final handoff always follows any checkpoint already in flight.
    __block BOOL saved;
    dispatch_sync(gPatchWriter, ^{ saved = BNKWritePrivateData(gPatchPath, data); });
    return saved;
}

static BOOL FinishQuit(void) {
    if (gClosed) return YES;
    if (gSaving || ActiveDownloads(nil,nil).count) return NO;
    gSaving = YES;
    if (!SavePatch()) {
        PanelNotice(NSApp.keyWindow, @"CrabScape couldn’t save the windows. Check the support folder and available disk space, then quit again.");
        gSaving = NO;
        return NO;
    }
    gClosed = YES;
    return YES;
}

static BOOL DropOnPane(CrabWindowController *ui, NSString *pid, id<NSDraggingInfo> sender) {
    NSView *target = ui->_paneViews[pid];
    if (!target || target.hidden) return NO;
    NSString *tid = [sender.draggingPasteboard stringForType:CrabTabType];
    CrabWindowController *from = ControllerForTab(tid);
    if (!from || sender.draggingSource != from->_table || !pid.length) return NO;
    if (from != ui) return MoveBrowserTab(from, tid, ui, pid, -1);
    AssignTabToPane(ui, pid, tid);
    return YES;
}

@interface CrabDropOverlay : NSView
@property (nonatomic, copy) NSString *paneId;
@end
@implementation CrabDropOverlay
- (NSView *)hitTest:(NSPoint)point {
    if (!gDraggingTab) return nil;
    return [super hitTest:point];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (![sender.draggingPasteboard stringForType:CrabTabType].length) return NSDragOperationNone;
    self.superview.layer.borderWidth = 2.0;
    self.superview.layer.borderColor = NSColor.controlAccentColor.CGColor;
    return NSDragOperationMove;
}
- (void)draggingExited:(nullable id<NSDraggingInfo>)sender {
    self.superview.layer.borderWidth = 0.0;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    CrabWindowController *ui = (id)self.window.delegate;
    if (!ui) return NO;
    self.superview.layer.borderWidth = 0.0;
    NSString *tid = [sender.draggingPasteboard stringForType:CrabTabType];
    if (!tid.length || !self.paneId.length) return NO;
    return DropOnPane(ui, self.paneId, sender);
}
@end

@interface CrabPaneView : NSView
@property (nonatomic, copy) NSString *paneId;
@property (nonatomic, strong) CrabDropOverlay *dropOverlay;
@end
@implementation CrabPaneView
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if ([sender.draggingPasteboard stringForType:CrabTabType].length) {
        self.layer.borderWidth = 2.0;
        self.layer.borderColor = NSColor.controlAccentColor.CGColor;
        return NSDragOperationMove;
    }
    return NSDragOperationNone;
}
- (void)draggingExited:(nullable id<NSDraggingInfo>)sender {
    self.layer.borderWidth = 0.0;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    CrabWindowController *ui = (id)self.window.delegate;
    if (!ui) return NO;
    self.layer.borderWidth = 0.0;
    NSString *tid = [sender.draggingPasteboard stringForType:CrabTabType];
    if (!tid.length || !self.paneId.length) return NO;
    return DropOnPane(ui, self.paneId, sender);
}
@end

// Focus follows a click inside WebKit, including a click on a form field.
// Let WebKit receive that same event after selecting the owning pane.
@interface CrabBrowserWindow : NSWindow
@end
static void RememberLinkInput(CrabBrowserWindow *window, NSEvent *event);
@implementation CrabBrowserWindow
- (void)sendEvent:(NSEvent *)event {
    if (gLocked) return;
    if (self.subtitle.length && (event.type == NSEventTypeKeyDown || event.type == NSEventTypeLeftMouseDown))
        self.subtitle = @"";
    if (event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeRightMouseDown ||
        (event.type == NSEventTypeOtherMouseDown && event.buttonNumber == 2)) {
        CrabWindowController *ui = (id)self.delegate;
        BOOL hit = ui && !ui->_retired && ChooserContainsClick(ui,event);
        if (!hit && ui && !ui->_retired && ui->_paneViews.count > 1 && !self.attachedSheet) {
            NSPoint point = [ui->_paneHost convertPoint:event.locationInWindow fromView:nil];
            for (NSString *pid in ui->_paneViews) {
                NSView *pane = ui->_paneViews[pid];
                if (pane.hidden || !NSPointInRect(point, pane.frame)) continue;
                NSString *tid = ui->_paneItems[pid];
                if (tid.length && ![tid isEqual:ui->_activeTab]) SelectTab(ui, tid);
                break;
            }
        }
    }
    RememberLinkInput(self,event);
    [super sendEvent:event];
}
@end

static void LayoutNode(CrabWindowController *ui, NSDictionary *node, NSRect rect) {
    if (![node isKindOfClass:NSDictionary.class]) return;
    NSString *kind = node[@"kind"];
    if ([kind isEqual:@"pane"]) {
        NSString *pid = node[@"paneID"];
        CrabPaneView *view = (id)ui->_paneViews[pid];
        view.frame = rect;
        BOOL multi = ui->_paneViews.count > 1;
        BOOL active = multi && [pid isEqual:ui->_activePane];
        view.dropOverlay.layer.borderWidth = multi ? (active ? 2.0 : 1.0) : 0.0;
        view.dropOverlay.layer.borderColor = (active ? NSColor.controlAccentColor :
            [NSColor.separatorColor colorWithAlphaComponent:0.55]).CGColor;
        return;
    }
    if (![kind isEqual:@"split"]) return;
    BOOL row = [node[@"arrangement"] isEqual:@"row"];
    double fraction = [node[@"fraction"] doubleValue];
    if (!(fraction > 0.000001)) fraction = 0.000001;
    if (fraction > 0.999999) fraction = 0.999999;
    double gap = 8.0;
    NSDictionary *first = node[@"first"];
    NSDictionary *second = node[@"second"];
    if (row) {
        double span = MAX(0.0, rect.size.width - gap);
        double lead = span * fraction;
        NSRect a = NSMakeRect(rect.origin.x, rect.origin.y, lead, rect.size.height);
        NSRect b = NSMakeRect(rect.origin.x + lead + gap, rect.origin.y, span - lead, rect.size.height);
        LayoutNode(ui, first, a);
        LayoutNode(ui, second, b);
    } else {
        double span = MAX(0.0, rect.size.height - gap);
        double lead = span * fraction;
        NSRect a = NSMakeRect(rect.origin.x, rect.origin.y + span - lead + gap, rect.size.width, lead);
        NSRect b = NSMakeRect(rect.origin.x, rect.origin.y, rect.size.width, span - lead);
        // AppKit's origin is at the bottom. Blood's first pane is the
        // top one and owns the leading fraction of the available height.
        LayoutNode(ui, first, a);
        LayoutNode(ui, second, b);
    }
}

static void LayoutPanes(CrabWindowController *ui) {
    if (!ui->_paneHost) return;

    // Hidden panes stay mounted, attached to their live WKWebViews, and keep
    // their last layout frames. Only visibility and interaction change.
    BOOL canHide = ui->_paneViews.count > 1 && ui->_activePane && ui->_paneViews[ui->_activePane];
    if (canHide && ui->_otherPanesHidden) ui->_paneViews[ui->_activePane].frame = ui->_paneHost.bounds;
    else LayoutNode(ui, ui->_layout, ui->_paneHost.bounds);
    if (!canHide) ui->_otherPanesHidden = NO;
    for (NSString *pid in ui->_paneViews) {
        NSView *pane = ui->_paneViews[pid];
        pane.hidden = canHide && ui->_otherPanesHidden && ![pid isEqual:ui->_activePane];
    }
}

static void TrackWebView(CrabWindowController *ui, NSString *tid, WKWebView *web);

static NSImage *SnipClaw(void);
#import "start.h"

// Create views lazily on display. Restoring a workspace never waits for a
// page load. Each tab keeps its view across selection and window transfers.
static WKWebView *EmbeddedView(CrabWindowController *ui, NSDictionary *tab, NSString **problem) {
    NSString *tid = tab[@"id"];
    if (!tid.length) return nil;
    if (gViews[tid]) return gViews[tid];
    // Create the view independently of its saved address. The first load
    // happens only after attachment, including on a recovered workspace.
    NSMutableDictionary *args = [@{@"url":@"about:blank", @"tabId":tid} mutableCopy];
    if (ui->_profileUUID.length) args[@"profile"] = ui->_profileUUID;
    AttachPermissionArgs(ui, args);
    args[@"frameHook"] = gFrameHook ?: @"";
    NSDictionary *result = BNKOpenEmbeddedTab(args, gPageHook, CrabWebView.class);
    CrabWebView *web = (CrabWebView *)BNKView(tid);
    if (result[@"error"] || !web) {
        if (problem) *problem = result[@"error"] ?: @"Could not create a browser view.";
        return nil;
    }
    web.tabID = tid;
    [web.configuration.userContentController addScriptMessageHandler:web contentWorld:WKContentWorld.defaultClientWorld name:@"crabLink"];
    gViews[tid] = web;
    TrackWebView(ui, tid, web);
    ApplyDefaultZoom(web);
    return web;
}

static void AttachWebView(WKWebView *web, NSView *container) {
    if (web.superview == container) return;
    [web removeFromSuperview];
    web.frame = container.bounds;
    web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [container addSubview:web];
}

static void AttachPaneItems(CrabWindowController *ui) {
    if (!ui->_paneViews) return;
    DismissChooser(ui,NO);
    if (ui->_markup && gViews[ui->_activeTab].superview != ui->_paneViews[ui->_activePane]) StopMarkup(ui);
    for (NSString *pid in ui->_paneViews) {
        NSView *container = ui->_paneViews[pid];
        NSString *item = ui->_paneItems[pid] ?: @"";
        if (ui->_handoff && [item isEqual:ui->_activeTab]) continue;
        NSMutableDictionary *tab = item.length ? (id)TabForId(ui, item) : nil;
        NSString *problem = nil;
        BOOL fresh = tab && !gViews[item];
        WKWebView *web = tab ? EmbeddedView(ui, tab, &problem) : nil;
        for (NSView *child in container.subviews.copy) {
            if (child != web && child != (NSView *)ui->_markup && ![child isKindOfClass:CrabDropOverlay.class]) [child removeFromSuperview];
        }
        if (web) {
            AttachWebView(web, container);
            if (fresh) {
                NSURL *url = TabDestination(tab[@"url"]);
                if (url) {
                    WKNavigation *load = [web loadRequest:[NSURLRequest requestWithURL:url]];
                    if (gRestoringWindows && [tab[@"existing"] boolValue]) ((CrabWebView *)web).restoredLoad = load;
                } else {
                    // Earlier versions could save arbitrary text here. Do
                    // not open it as a file or send it to the search engine.
                    tab[@"url"] = @"about:blank";
                    if (![tab[@"renamed"] boolValue]) tab[@"title"] = @"New Tab";
                    ((CrabWebView *)web).pageError = @"Couldn’t reopen this tab. Enter a web address to continue.";
                }
            }
            UpdateStartView(ui,web,web.URL.absoluteString ?: tab[@"url"]);
        } else {
            BOOL noTabs = (ui->_tabs.count == 0);
            NSImageView *icon = [[NSImageView alloc] initWithFrame:NSZeroRect];
            icon.image = SymbolImage(noTabs ? @"globe" : @"macwindow", @"Empty pane",
                noTabs ? 28 : 22, NSFontWeightRegular, NSColor.secondaryLabelColor);
            icon.translatesAutoresizingMaskIntoConstraints = NO;
            [icon.widthAnchor constraintEqualToConstant:34].active = YES;
            [icon.heightAnchor constraintEqualToConstant:34].active = YES;
            NSTextField *title = [NSTextField labelWithString:problem ? @"Tab unavailable" : noTabs ? @"No tabs open" : @"Empty pane"];
            title.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
            title.textColor = NSColor.labelColor;
            NSTextField *hint = [NSTextField labelWithString:problem ?: (noTabs ? @"Choose New Tab below to start browsing." : @"Drop a tab here to show it in this pane.")];
            hint.font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
            hint.textColor = NSColor.secondaryLabelColor;
            NSStackView *stack = [NSStackView stackViewWithViews:@[icon, title, hint]];
            stack.orientation = NSUserInterfaceLayoutOrientationVertical;
            stack.alignment = NSLayoutAttributeCenterX;
            stack.spacing = 6;
            stack.translatesAutoresizingMaskIntoConstraints = NO;
            [container addSubview:stack];
            [stack.centerXAnchor constraintEqualToAnchor:container.centerXAnchor].active = YES;
            [stack.centerYAnchor constraintEqualToAnchor:container.centerYAnchor].active = YES;
            [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:container.leadingAnchor constant:24].active = YES;
            [stack.trailingAnchor constraintLessThanOrEqualToAnchor:container.trailingAnchor constant:-24].active = YES;
        }
        CrabPaneView *pv = (CrabPaneView *)container;
        if (pv.dropOverlay) {
            pv.dropOverlay.frame = container.bounds;
            pv.dropOverlay.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            pv.dropOverlay.wantsLayer = YES;
            pv.dropOverlay.layer.cornerRadius = 8.0;
            pv.dropOverlay.layer.masksToBounds = YES;
            if (container.subviews.lastObject != pv.dropOverlay) [container addSubview:pv.dropOverlay];
        }
    }
    LayoutPanes(ui);
}

// A typed destination stays on the live page. The control belongs to the
// window and must identify the committed page whenever editing ends.
static void UpdateAddress(CrabWindowController *ui) {
    ui->_address.stringValue = CurrentTabAddress(ui);
    ui->_resumeAddress.hidden = !ActiveBrowserPage(ui).addressDraft;
}

static void DiscardAddressEdit(CrabWindowController *ui) {
    ui->_addressEdited = NO;
    ActiveBrowserPage(ui).addressDraft = nil;
    UpdateAddress(ui);
}

static void UpdateWindowTitle(CrabWindowController *ui) {
    if (!ui->_window) return;
    if (!ui->_activeTab.length) { ui->_window.title = @"CrabScape"; return; }
    NSDictionary *tab = TabForId(ui, ui->_activeTab);
    WKWebView *web = ui->_activeTab ? gViews[ui->_activeTab] : nil;
    NSString *title = [tab[@"renamed"] boolValue] ? PageTitle(tab[@"title"]) : WebTitle(web, tab[@"title"] ?: @"CrabScape");
    if (!title.length || [title isEqualToString:@"CrabScape"]) { ui->_window.title = @"CrabScape"; return; }
    ui->_window.title = [NSString stringWithFormat:@"CrabScape — %@", title];
}

static NSString *HostLabel(NSString *raw) {
    if (!raw.length) return @"page";
    NSURL *url = [NSURL URLWithString:raw];
    NSString *host = url.host;
    if (!host.length) return raw;
    if (url.port) return [NSString stringWithFormat:@"%@:%@", host, url.port];
    return host;
}

static void UpdateNavigationBanner(CrabWindowController *ui);
static void UpdateControlAvailability(CrabWindowController *ui);
static void SyncWebViewState(CrabWindowController *ui, NSString *tabId);

@interface CrabWebWatcher : NSObject
@property (nonatomic, weak) WKWebView *web;
@property (nonatomic, copy) NSString *tabId;
@end

static NSArray<NSString *> *WebProperties(void) {
    return @[@"loading", @"URL", @"title", @"canGoBack", @"canGoForward"];
}

static void DocumentChanged(CrabWindowController *ui, NSString *tab) {
    if ([gViews[tab] isKindOfClass:CrabWebView.class]) ((CrabWebView *)gViews[tab]).draftRecipient = nil;
    // Retire results from the old page without ending an edit or running
    // the previous query against the new document.
    if ([ui->_activeTab isEqual:tab]) {
        ++ui->_findGeneration;
        ui->_findStatus.stringValue = @"";
    }
    PageClipsChanged(tab);
    if (!gTabDocumentVersions) gTabDocumentVersions = [NSMutableDictionary dictionary];
    gTabDocumentVersions[tab] = @([gTabDocumentVersions[tab] integerValue] + 1);
    MarkObservationsForTabChanged(tab, @"The page changed after the check.");
    MarkSharedContextsStaleForTab(ui, tab, @"navigation");
}

@implementation CrabWebWatcher
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != &CrabWebKVO) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    NSString *tab = self.tabId;
    NSString *key = keyPath ?: @"";
    BOOL nowLoading = NO;
    id oldValue = change[NSKeyValueChangeOldKey];
    id newValue = change[NSKeyValueChangeNewKey];
    if ([newValue isKindOfClass:NSNumber.class]) nowLoading = [newValue boolValue];
    dispatch_async(dispatch_get_main_queue(), ^{
        CrabWindowController *ui = ControllerForTab(tab);
        if (!ui || gViews[tab] != self.web) return;
        // pushState can add another entry with exactly the same URL and
        // title. Do not refresh the address editor for a button change.
        if ([key isEqual:@"canGoBack"] || [key isEqual:@"canGoForward"]) {
            if ([ui->_activeTab isEqual:tab]) UpdateControlAvailability(ui);
            return;
        }
        if (([key isEqual:@"loading"] && nowLoading) || [key isEqual:@"URL"]) {
            CrabWebView *page = (CrabWebView *)self.web;
            [page clearLinkInput];
            page.blockedLink = nil;
            page.pageError = nil;
        }
        if ([key isEqualToString:@"loading"] && nowLoading) {
            DocumentChanged(ui,tab);
        } else if ([key isEqualToString:@"URL"]) {
            PageClipsChanged(tab);
            MarkObservationsForTabChanged(tab, @"Page address changed after the check.");
            MarkSharedContextsStaleForTab(ui, tab, @"address_changed");
            NSDictionary *share = ShareInRoot(LoadCooperationRoot(), tab);
            // A redirect can have moved on again before this queued callback.
            NSURL *url = [newValue isKindOfClass:NSURL.class] ? newValue : nil;
            if (share && (url.user || url.password || TransientAddress(url.absoluteString) || ![WebOrigin(url) isEqual:share[@"origin"]]))
                RevokeShare(share);
            else if (share && ![oldValue isEqual:newValue])
                InvalidateSharedRead((id)self.web);
        }
        SyncWebViewState(ui, tab);
    });
}
@end

static void TrackWebView(CrabWindowController *ui, NSString *tid, WKWebView *web) {
    if (!tid.length || !web) return;
    if (!gWebObservers) gWebObservers = [NSMutableDictionary dictionary];
    if (gWebObservers[tid]) return;
    if (!gTabDocumentVersions) gTabDocumentVersions = [NSMutableDictionary dictionary];
    gTabDocumentVersions[tid] = @((uint64_t)(NSDate.date.timeIntervalSince1970 * 1000000));
    MarkSharedContextsStaleForTab(ui, tid, @"new_document");
    CrabWebWatcher *watcher = [CrabWebWatcher new];
    watcher.web = web;
    watcher.tabId = tid;
    gWebObservers[tid] = watcher;
    for (NSString *key in WebProperties())
        [web addObserver:watcher forKeyPath:key options:NSKeyValueObservingOptionNew|NSKeyValueObservingOptionOld context:&CrabWebKVO];
}

static void SyncWebViewState(CrabWindowController *ui, NSString *tabId) {
    if (!tabId.length || !gViews) return;
    WKWebView *web = gViews[tabId];
    if (!web) return;
    NSDictionary *owner = FindTabOwner(tabId);
    NSMutableDictionary *row = owner[@"tab"];
    NSString *previous = row[@"url"];
    NSString *address = CommittedAddress(web);
    if (address.length && TabForId(ui,tabId)) UpdateStartView(ui,web,address);
    if (address.length && ![address isEqual:previous]) {
        row[@"url"] = address;
        if (![owner[@"isIncognito"] boolValue]) WorkspaceChanged();
    }
    NSString *title = WebTitle(web, row[@"title"]);
    if (![row[@"renamed"] boolValue] && title.length && ![title isEqual:row[@"title"]]) {
        row[@"title"] = title;
        RefreshTabRows(ui,tabId);
    }
    if ([ui->_activeTab isEqual:tabId]) {
        [ui->_handoff refresh];
        if (!ui->_address.currentEditor) UpdateAddress(ui);
        UpdateWindowTitle(ui);
        UpdateNavigationBanner(ui);
        UpdateControlAvailability(ui);
    }
    RefreshChatContextStrip(ui);
}

static void UpdateNavigationBanner(CrabWindowController *ui) {
    if (!ui->_statusBanner || !ui->_statusLabel) return;
    CrabWebView *web = ui->_activeTab ? (CrabWebView *)gViews[ui->_activeTab] : nil;
    NSString *errorURL = web.failedAddress;
    NSDictionary *blocked = web.blockedLink;
    ui->_reviewPopup.hidden = YES;
    ui->_editFailedAddress.hidden = YES;
    ui->_dismissNotice.hidden = YES;
    if (blocked || web.pageError || errorURL.length) {
        ui->_statusSpinner.hidden = YES;
        [ui->_statusSpinner stopAnimation:nil];
        ui->_statusIcon.hidden = blocked != nil;
        if (blocked) ui->_statusLabel.stringValue = @"Pop-up blocked";
        else if (web.pageError) ui->_statusLabel.stringValue = web.pageError;
        else {
            NSString *host = WebDestination(errorURL) ? HostLabel(errorURL) : @"this page";
            NSString *message;
            switch (web.loadResult) {
                case BNKNavigationFailedTrust: message = [NSString stringWithFormat:@"Couldn’t connect securely to %@.",host]; break;
                case BNKNavigationOffline: message = @"You’re offline. Check your connection and try again."; break;
                case BNKNavigationTimedOut: message = [NSString stringWithFormat:@"Loading %@ timed out.",host]; break;
                default: message = [NSString stringWithFormat:@"Couldn’t reach %@.",host]; break;
            }
            ui->_statusLabel.stringValue = message;
            ui->_editFailedAddress.hidden = !WebDestination(errorURL);
        }
        ui->_reviewPopup.hidden = !blocked[@"destination"];
        ui->_dismissNotice.accessibilityLabel = ui->_dismissNotice.toolTip = blocked ? @"Dismiss blocked pop-up" : @"Dismiss error";
        ui->_dismissNotice.hidden = NO;
    } else if (web.loading) {
        ui->_statusIcon.hidden = YES;
        ui->_statusSpinner.hidden = NO;
        [ui->_statusSpinner startAnimation:nil];
        NSString *target = web.URL.absoluteString ?: @"page";
        ui->_statusLabel.stringValue = [NSString stringWithFormat:@"Loading %@…", HostLabel(target)];
    } else {
        ui->_statusSpinner.hidden = YES;
        [ui->_statusSpinner stopAnimation:nil];
        ui->_statusIcon.hidden = YES;
        ui->_statusBanner.hidden = YES;
        return;
    }
    ui->_statusBanner.hidden = NO;
    ui->_statusBanner.accessibilityLabel = ui->_statusLabel.stringValue;
}

// A WebKit callback can arrive while another window is being used.
// Keep any failure on its own page, behind an outstanding pop-up review.
static void PageError(CrabWindowController *ui, CrabWebView *web, NSString *message) {
    if (!web || (web.pageError == nil && !message)) return;
    web.pageError = message;
    UpdateNavigationBanner(ui);
}

static void RefreshSiteRequests(CrabWindowController *ui);
static void UpdateSiteButton(CrabWindowController *ui) {
    if (ui->_pageRequests.count) {
        if (ui->_siteButton.action != @selector(showPageRequests:)) {
            ui->_siteButton.action = @selector(showPageRequests:);
            ui->_siteButton.image = SymbolImage(@"hand.raised.fill", @"Page Requests", 14, NSFontWeightMedium, NSColor.controlAccentColor);
            ui->_siteButton.accessibilityLabel = ui->_siteButton.toolTip = @"Review Page Requests (⌥⌘R)";
        }
        return;
    }
    ui->_siteButton.action = @selector(showPermissions:);
    NSDictionary *notice = BNKRecentPermission(ui->_activeTab);
    if (notice == ui->_recentPermission) return;
    ui->_recentPermission = notice;
    BOOL allowed = [notice[@"decision"] isEqual:@"allowed"];
    NSString *kind = notice[@"permission_kind"];
    NSString *icon = [kind isEqual:@"geolocation"] ? @"location" : [kind isEqual:@"microphone"] ? @"mic" : @"camera";
    NSString *label = notice ? [NSString stringWithFormat:@"Site Permissions: %@ · %@", notice[@"detail"],
        [notice[@"remembered"] boolValue] ? @"Saved decision" : @"Once"] : @"Site Permissions";
    ui->_siteButton.image = SymbolImage(notice ? [icon stringByAppendingString:allowed ? @".fill" : @".slash"] : @"slider.horizontal.3",
        label, 13, NSFontWeightMedium, !notice ? NSColor.controlTextColor : allowed ? NSColor.systemGreenColor : NSColor.systemOrangeColor);
    ui->_siteButton.accessibilityLabel = ui->_siteButton.toolTip = label;
}

// The toolbar reflects the attached page even when its window is inactive.
// Recheck the actual window and page on dispatch, including palette actions.
static BOOL NavigationAvailable(CrabWindowController *ui, SEL action) {
    WKWebView *web = ui->_activeTab ? gViews[ui->_activeTab] : nil;
    if (!web || web.window != ui->_window) return NO;
    if (action == @selector(back:)) return web.canGoBack;
    if (action == @selector(forward:)) return web.canGoForward;
    if (action == @selector(stop:)) return web.loading || BNKPageRequests(ui->_activeTab).count;
    return !web.loading && WebOrigin(web.URL).length > 0;
}

static WKBackForwardListItem *NavigationItem(WKWebView *web, SEL action) {
    if (action == @selector(back:)) return web.backForwardList.backItem;
    if (action == @selector(forward:)) return web.backForwardList.forwardItem;
    return web.backForwardList.currentItem;
}

// Only person-initiated browser commands can open this sheet. Do not
// consume the address draft, cancel a request or clear an edit on Stay.
// WebKit retires the old document only after a successful navigation.
static void ReviewPageEdits(CrabWindowController *ui, SEL action, void (^navigate)(void)) {
    NSString *tab = ui->_activeTab;
    NSDictionary *edits = BNKEditedDocuments(tab);
    if (!edits || action == @selector(stop:)) return navigate();
    NSWindow *window = ui->_window;
    CrabWebView *web = ActiveBrowserPage(ui);
    if (!BrowserWindowReady(ui) || ComposingText(window) || web.window != window) return;
    InteractionCheck same = TrackTab(ui);
    NSString *address = CommittedAddress(web) ?: @"", *draft = UnfinishedAddress(ui,tab) ?: @"";
    WKBackForwardListItem *item = NavigationItem(web,action);
    WKNavigation *load = web.activeLoad;
    BOOL reload = action == @selector(reload:) || action == @selector(reloadFromOrigin:);
    NSAlert *alert = [NSAlert new];
    alert.messageText = reload ? @"Reload this page?" : @"Leave this page?";
    alert.informativeText = @"You’ve edited this page. You may lose changes the website hasn’t saved.";
    [alert addButtonWithTitle:@"Stay"];
    NSButton *leave = [alert addButtonWithTitle:reload ? @"Reload" : @"Leave"];
    leave.hasDestructiveAction = YES;
    leave.keyEquivalent = @"";
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertSecondButtonReturn) return;
        AfterSheet(ui,window,alert.window,^{
            if (!same() || !BrowserWindowReady(ui) || ComposingText(window) ||
                web != ActiveBrowserPage(ui) || web.window != window) return;
            if (![edits isEqual:BNKEditedDocuments(tab)] || ![address isEqual:CommittedAddress(web) ?: @""] ||
                ![draft isEqual:UnfinishedAddress(ui,tab) ?: @""] || load != web.activeLoad ||
                item != NavigationItem(web,action) || (action != @selector(openAddress:) && !NavigationAvailable(ui,action))) {
                PanelNotice(window,@"The page or your edits changed. Try again.");
                return;
            }
            navigate();
        });
    }];
}

static void NavigatePage(CrabWindowController *ui, SEL action) {
    if (!BrowserWindowReady(ui) || ComposingText(ui->_window) || !NavigationAvailable(ui,action)) return;
    WKWebView *web = gViews[ui->_activeTab];
    ReviewPageEdits(ui,action,^{
        BNKCancelPageRequests(ui->_activeTab);
        if (action == @selector(back:)) [web goBack];
        else if (action == @selector(forward:)) [web goForward];
        else if (action == @selector(reload:)) [web reload];
        else if (action == @selector(reloadFromOrigin:)) [web reloadFromOrigin];
        else if (action == @selector(stop:)) [web stopLoading];
    });
}

static void UpdateReload(CrabWindowController *ui) {
    BOOL loading = NavigationAvailable(ui,@selector(stop:));
    SEL action = loading ? @selector(stop:) : @selector(reload:);
    NSButton *button = ui->_reloadButton;
    if (button.action != action) {
        button.action = action;
        button.toolTip = button.accessibilityLabel = loading ? @"Stop loading (⌘.)" : @"Reload page (⌘R)";
        button.image = SymbolImage(loading ? @"stop.fill" : @"arrow.clockwise", button.toolTip, 14, NSFontWeightMedium, NSColor.labelColor);
    }
    button.enabled = loading || NavigationAvailable(ui,@selector(reload:));
}
static void UpdateControlAvailability(CrabWindowController *ui) {
    UpdateSharingCommands(ui);
    RefreshSiteRequests(ui);
    UpdateSiteButton(ui);
    WKWebView *web = ui->_activeTab ? gViews[ui->_activeTab] : nil;
    BOOL hasTab = (ui->_activeTab.length > 0 && web != nil);
    if (ui->_closeButton) ui->_closeButton.enabled = ui->_activeTab.length > 0;
    if (ui->_snipButton) ui->_snipButton.enabled = hasTab && !web.loading && WebOrigin(web.URL).length > 0 && !TransientAddress(web.URL.absoluteString);
    // Loading can change while the URL, title and cached context stay identical.
    if (ui->_activeTab && StaleSnip(gClipDrafts[ui->_activeTab])) UpdateChatAction(ui);
    ui->_backButton.enabled = NavigationAvailable(ui,@selector(back:));
    ui->_forwardButton.enabled = NavigationAvailable(ui,@selector(forward:));
    UpdateReload(ui);
    UpdateBookmarkState(ui);
}

static void UpdateProfilePopup(CrabWindowController *ui) {
    if (!ui->_profilePopup || !ui->_space) return;
    NSString *sid = ui->_space[@"id"];
    for (NSUInteger i = 0; i < ui->_spaceChoices.count; i++) {
        if ([ui->_spaceChoices[i][@"id"] isEqual:sid]) {
            ui->_switching = YES;
            [ui->_profilePopup selectItemAtIndex:(NSInteger)i];
            ui->_switching = NO;
            break;
        }
    }
}

static void RebuildSpaceChoices(CrabWindowController *ui) {
    if (!ui->_spaceChoices || !gProfiles) return;
    [ui->_spaceChoices removeAllObjects];
    for (NSDictionary *profile in gProfiles) {
        NSString *pname = ProfileDisplayName(profile);
        for (NSMutableDictionary *sm in (NSArray *)profile[@"spaces"]) {
            if (![sm[@"windowId"] isEqual:ui->_windowId]) continue;
            sm[@"profileName"] = pname;
            NSString *stitle = sm[@"title"] ?: @"";
            NSString *label = pname;
            if (stitle.length) label = pname.length ? [NSString stringWithFormat:@"%@ — %@", pname, stitle] : stitle;
            if (!label.length) label = @"Profile";
            sm[@"choiceLabel"] = label;
            [ui->_spaceChoices addObject:sm];
        }
    }
}

static void RebuildProfilePopup(CrabWindowController *ui) {
    if (!ui->_profilePopup) return;
    ui->_switching = YES;
    [ui->_profilePopup removeAllItems];
    for (NSDictionary *choice in ui->_spaceChoices) {
        // NSPopUpButton suppresses duplicate titles. Keep row indices in
        // lockstep with the space array, including older duplicates.
        [ui->_profilePopup.menu addItemWithTitle:choice[@"choiceLabel"] ?: choice[@"title"] ?: @"Profile" action:nil keyEquivalent:@""];
    }
    [ui->_profilePopup.menu addItem:[NSMenuItem separatorItem]];
    NSSet *local = [NSSet setWithArray:[ui->_spaceChoices valueForKey:@"profileId"]];
    for (NSDictionary *profile in gProfiles) {
        if ([profile[@"isIncognito"] boolValue] || [local containsObject:profile[@"id"]]) continue;
        NSString *title = [NSString stringWithFormat:@"Open %@ Here", ProfileDisplayName(profile)];
        NSMenuItem *item = [ui->_profilePopup.menu addItemWithTitle:title action:nil keyEquivalent:@""];
        item.tag = 1000;
        item.representedObject = profile[@"id"];
    }
    NSArray *mgmt = @[@"New Space…", @"New Profile…", @"New Private Space…", @"Rename Space…", @"Rename Profile…", @"Delete Profile…"];
    for (NSInteger mi = 0; mi < (NSInteger)mgmt.count; mi++) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:mgmt[(NSUInteger)mi] action:nil keyEquivalent:@""];
        item.tag = 1001 + mi;
        [ui->_profilePopup.menu addItem:item];
    }
    ui->_profilePopup.menu.delegate = (id)ui;
    ui->_switching = NO;
    UpdateProfilePopup(ui);
}

static NSMutableDictionary *ProfileForId(NSString *pid) {
    for (NSMutableDictionary *p in gProfiles) if ([p[@"id"] isEqual:pid]) return p;
    return nil;
}

static void CreatePaneView(CrabWindowController *ui, NSString *pid) {
    CrabPaneView *container = [[CrabPaneView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
    container.paneId = pid;
    container.wantsLayer = YES;
    container.layer.cornerRadius = 8.0;
    container.layer.masksToBounds = YES;
    container.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    [container registerForDraggedTypes:@[CrabTabType]];
    CrabDropOverlay *overlay = [[CrabDropOverlay alloc] initWithFrame:container.bounds];
    overlay.paneId = pid;
    overlay.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [overlay registerForDraggedTypes:@[CrabTabType]];
    container.dropOverlay = overlay;
    ui->_paneViews[pid] = container;
    [ui->_paneHost addSubview:container];
}

static void BuildPaneHost(CrabWindowController *ui) {
    if (!ui->_paneHost) return;
    for (NSView *view in ui->_paneHost.subviews.copy) [view removeFromSuperview];
    [ui->_paneViews removeAllObjects];
    NSMutableArray *pending = [NSMutableArray arrayWithObject:ui->_layout ?: @{}];
    while (pending.count) {
        NSDictionary *node = pending.lastObject;
        [pending removeLastObject];
        if (![node isKindOfClass:NSDictionary.class]) continue;
        if ([node[@"kind"] isEqual:@"pane"]) {
            NSString *pid = node[@"paneID"];
            if (pid.length) CreatePaneView(ui, pid);
        } else if ([node[@"kind"] isEqual:@"split"]) {
            if (node[@"first"]) [pending addObject:node[@"first"]];
            if (node[@"second"]) [pending addObject:node[@"second"]];
        }
    }
    if (!ui->_paneItems.count && ui->_activeTab.length) {
        NSString *pid = ui->_activePane.length ? ui->_activePane : @"pn_main";
        ui->_paneItems[pid] = ui->_activeTab;
        if (!ui->_paneViews[pid]) {
            ui->_layout = @{@"kind": @"pane", @"paneID": pid};
            BuildPaneHost(ui);
            return;
        }
        ui->_activePane = pid;
    }
    AttachPaneItems(ui);
}

static NSDictionary *InsertSplit(NSDictionary *node, NSString *targetPane, NSString *newPane, BOOL rowSplit) {
    if (![node isKindOfClass:NSDictionary.class]) return node;
    if ([node[@"kind"] isEqual:@"pane"]) {
        if ([node[@"paneID"] isEqual:targetPane]) {
            NSString *splitId = UniqueUIId(@"split");
            return @{@"kind": @"split", @"id": splitId,
                     @"arrangement": rowSplit ? @"row" : @"column",
                     @"fraction": @0.5,
                     @"first": node,
                     @"second": @{@"kind": @"pane", @"paneID": newPane}};
        }
        return node;
    }
    if (![node[@"kind"] isEqual:@"split"]) return node;
    NSMutableDictionary *out = [node mutableCopy];
    out[@"first"] = InsertSplit(node[@"first"], targetPane, newPane, rowSplit);
    out[@"second"] = InsertSplit(node[@"second"], targetPane, newPane, rowSplit);
    return out;
}

@interface CrabDropHostView : NSView
@end
@implementation CrabDropHostView
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (![sender.draggingPasteboard stringForType:CrabTabType].length) return NSDragOperationNone;
    return NSDragOperationMove;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    CrabWindowController *ui = (id)self.window.delegate;
    if (!ui) return NSDragOperationNone;
    if (![sender.draggingPasteboard stringForType:CrabTabType].length) return NSDragOperationNone;
    NSPoint p = [self convertPoint:sender.draggingLocation fromView:nil];
    for (NSString *pid in ui->_paneViews) {
        NSView *view = ui->_paneViews[pid];
        BOOL inside = !view.hidden && NSPointInRect(p, view.frame);
        view.layer.borderWidth = inside ? 2.0 : 0.0;
        view.layer.borderColor = NSColor.controlAccentColor.CGColor;
    }
    return NSDragOperationMove;
}
- (void)draggingExited:(nullable id<NSDraggingInfo>)sender {
    CrabWindowController *ui = (id)self.window.delegate;
    if (!ui) return;
    for (NSString *pid in ui->_paneViews) ui->_paneViews[pid].layer.borderWidth = 0.0;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    CrabWindowController *ui = (id)self.window.delegate;
    if (!ui) return NO;
    for (NSString *pid in ui->_paneViews) ui->_paneViews[pid].layer.borderWidth = 0.0;
    NSString *tid = [sender.draggingPasteboard stringForType:CrabTabType];
    if (!tid.length) return NO;
    NSPoint p = [self convertPoint:sender.draggingLocation fromView:nil];
    for (NSString *pid in ui->_paneViews) {
        NSView *view = ui->_paneViews[pid];
        if (!view.hidden && NSPointInRect(p, view.frame)) {
            return DropOnPane(ui, pid, sender);
        }
    }
    return NO;
}
@end

@interface CrabTabRowView : NSTableRowView
@end
@implementation CrabTabRowView
- (BOOL)isEmphasized { return YES; }
- (NSBackgroundStyle)interiorBackgroundStyle { return self.selected ? NSBackgroundStyleEmphasized : NSBackgroundStyleNormal; }
- (BOOL)allowsVibrancy { return NO; }
- (void)drawSelectionInRect:(NSRect)dirtyRect {
    NSRect pill = NSInsetRect(self.bounds, 8.0, 2.0);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:6.0 yRadius:6.0];
    NSColor *fill = [NSColor colorWithSRGBRed:0.02 green:0.32 blue:0.68 alpha:1];
    [fill setFill];
    [path fill];
}
@end

@interface CrabTabCellView : NSTableCellView
@property (nonatomic, strong) NSTextField *coopBadge;
@property (nonatomic, strong) NSButton *speaker;
@property (nonatomic, strong) NSLayoutConstraint *speakerWidth;
@end
@implementation CrabTabCellView
- (void)setBackgroundStyle:(NSBackgroundStyle)style {
    [super setBackgroundStyle:style];
    NSColor *ink = style == NSBackgroundStyleEmphasized ? NSColor.whiteColor : NSColor.labelColor;
    self.textField.textColor = self.coopBadge.textColor = ink;
}
@end

// Only inspect already-created views. A sleeping tab stays asleep, and a
// moved tab's reply is routed to its current window.
static void ReadPlayback(NSString *tid, NSNumber *setMuted) {
    CrabWebView *web = (CrabWebView *)gViews[tid];
    if (![web isKindOfClass:CrabWebView.class] || web.changingPlayback) return;
    CrabWindowController *owner = setMuted ? ControllerForTab(tid) : nil;
    if (setMuted && (!BrowserWindowReady(owner) || !TabForId(owner, tid))) return;
    InteractionCheck current = owner ? TrackInteraction(owner, owner->_window, nil) : nil;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!setMuted && (web.mediaDue > now || web.loading || !WebOrigin(web.URL).length)) return;
    web.mediaDue = now+1.5;
    web.changingPlayback = setMuted != nil;
    NSUInteger token = ++web.mediaRequest;
    NSDictionary *args = setMuted ? @{@"tabId":tid,@"muted":setMuted} : @{@"tabId":tid,@"media":@YES};
    WebCall(setMuted ? @"preview_mute" : @"preview_status",args,@"",^(Object result) {
        if (web!=gViews[tid] || token!=web.mediaRequest) return;
        web.changingPlayback = NO;
        if (result[@"error"]) {
            if (current && current() && owner == ControllerForTab(tid))
                PanelNotice(owner->_window, @"Couldn’t change playback. Try again after the page loads.");
            return;
        }
        BOOL muted = [result[@"muted"] boolValue];
        NSString *state = ConversationString(result,@"playback");
        if (muted==web.muted && [state isEqual:web.playback]) return;
        web.muted = muted;
        web.playback = state;
        CrabWindowController *ui = ControllerForTab(tid);
        if (!ui || !TabForId(ui,tid)) return;
        RefreshTabRows(ui,tid);
    });
}

static NSString *MediaCommand(CrabWebView *web) {
    return web.muted ? @"Unmute Tab" : @"Mute Tab and Pause Media";
}

// Agent Mode shares only display-safe decisions across the process boundary.
// The caller, RPC id, arguments and action stay in the process that parked them.
static NSSet *gCatalogueNames;
static NSMenuItem *gPauseMenu, *gEndMenu, *gReviewMenu, *gQuestionMenu;
static NSMenuItem *gTakeTab, *gPauseSharing;

static NSString *AgentApprovalPath(void) {
    return [gSupportPath stringByAppendingPathComponent:@"agent-approvals.json"];
}

static NSArray *LiveApprovalRows(CrabWindowController *ui, NSArray *sessions, NSDictionary *queue) {
    if (![queue[@"requests"] isKindOfClass:NSArray.class]) return @[];
    NSSet *live = [NSSet setWithArray:[sessions valueForKey:@"id"]];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSMutableArray *rows = [NSMutableArray array];
    for (id row in queue[@"requests"]) {
        if (![live containsObject:ConversationString(row, @"sessionID")] || ConversationString(row, @"decision").length) continue;
        NSDictionary *request = row[@"request"];
        if (ConversationNumber(request, @"expiresAt").doubleValue <= now) continue;
        if (![gCatalogueNames containsObject:ConversationString(request, @"tool")]) continue;
        // Shared-page requests travel with the tab. Requests for app-owned
        // Agent tabs have one presentation owner even as focus changes.
        NSString *tid = ConversationString(request, @"tabId");
        if ((tid.length ? ControllerForTab(tid) : gWindows.firstObject) != ui) continue;
        [rows addObject:row];
        if (rows.count == 32) break;
    }
    return rows;
}

static BOOL DecideApproval(CrabWindowController *ui, NSDictionary *reviewed, NSString *decision) {
    RefreshCooperation();
    if (!gCooperation.count || [gCooperation[@"agentsPaused"] boolValue]) return NO;
    NSString *path = AgentApprovalPath();
    return BNKWithStoreLock(path, ^BOOL{
        NSDictionary *queue = ReadJSONFile(path);
        // Match the entire immutable card under the writer's lock, just
        // as Blood matches the parked call. IDs alone can be reused.
        if (![LiveApprovalRows(ui, LiveAgentSessions(YES), queue) containsObject:reviewed]) return NO;
        NSMutableArray *rows = [queue[@"requests"] mutableCopy];
        NSMutableDictionary *row = [reviewed mutableCopy];
        row[@"decision"] = decision;
        rows[[rows indexOfObject:reviewed]] = row;
        return WritePrivateJSON(path, @{@"requests":rows});
    });
}

static void RegisterAgentWindow(BOOL active) {
    if (!gSupportPath.length) return;
    BOOL ok = UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        int previous = ConversationNumber(root, @"uiPID").intValue;
        if (!active && previous != getpid()) return NO;
        if (previous != (active ? getpid() : 0)) {
            root[@"controlRevision"] = @(ConversationNumber(root, @"controlRevision").unsignedLongLongValue + 1);
        }
        root[@"uiPID"] = @(active ? getpid() : 0);
        if (!active || (previous && previous != getpid()))
            for (NSDictionary *share in shares.copy) RetireShare(root, shares, share);
        return YES;
    });
    if (active && !ok) fprintf(stderr, "crab: agent controls unavailable; check support folder permissions\n");
}

static BOOL SetAgentControl(BOOL pause, BOOL end) {
    return UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        if (!end && [root[@"agentsPaused"] boolValue] == pause) return YES;
        if (!end) root[@"agentsPaused"] = @(pause);
        root[@"controlRevision"] = @(ConversationNumber(root, @"controlRevision").unsignedLongLongValue + 1);
        root[@"activitySince"] = @(NSDate.date.timeIntervalSince1970);
        if (end) {
            root[@"agentEpoch"] = @(ConversationNumber(root, @"agentEpoch").unsignedLongLongValue + 1);
            for (NSDictionary *share in shares.copy) RetireShare(root, shares, share);
            NSMutableOrderedSet *detached = [NSMutableOrderedSet orderedSetWithArray:root[@"unclaimedTabs"] ?: @[]];
            for (NSDictionary *writer in root[@"writers"]) {
                NSString *tid = ConversationString(writer, @"tabID");
                if (tid.length) [detached addObject:tid];
            }
            root[@"unclaimedTabs"] = detached.array;
            root[@"writers"] = @[];
        } else if (pause) {
            for (NSUInteger i = 0; i < shares.count; i++) {
                NSMutableDictionary *share = [shares[i] mutableCopy];
                share[@"generation"] = @(CooperationGeneration(share) + 1);
                shares[i] = share;
            }
        }
        return YES;
    });
}

static NSString *SingleLineLabel(NSString *text, NSUInteger limit) {
    NSMutableCharacterSet *excluded = NSCharacterSet.controlCharacterSet.mutableCopy;
    [excluded formUnionWithCharacterSet:NSCharacterSet.newlineCharacterSet];
    [excluded addCharactersInRange:NSMakeRange(0x202A, 5)];
    [excluded addCharactersInRange:NSMakeRange(0x2066, 4)];
    return [[TruncateText(text, limit) componentsSeparatedByCharactersInSet:excluded] componentsJoinedByString:@" "];
}

static NSString *AgentName(NSDictionary *session) {
    NSString *name = ConversationString(session, @"name");
    return name.length ? SingleLineLabel(name, 80) : @"MCP";
}


static BOOL CanAnswerQuestions(NSDictionary *session) {
    return ![session[@"readOnly"] boolValue] && [session[@"grants"] containsObject:@"ask:user"] &&
        [session[@"grants"] containsObject:@"act:page"];
}

static NSArray *PersonRecipients(void) {
    if ([gCooperation[@"agentsPaused"] boolValue]) return @[];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *s in ConnectedAgentSessions()) {
        if (CanAnswerQuestions(s) && [s[@"eventChannel"] boolValue]) [rows addObject:s];
    }
    return rows;
}

static NSDictionary *PersonRecipient(NSString *sid) {
    for (NSDictionary *s in PersonRecipients()) if ([s[@"id"] isEqual:sid]) return s;
    return nil;
}

static BOOL WaitingTurn(NSDictionary *turn) {
    NSString *state = ConversationString(turn, @"state");
    return [state isEqual:@"pending"] || [state isEqual:@"received"];
}

static void RefreshWindowRequests(CrabWindowController *ui) {
    ui->_chatRaw = nil;
    RefreshChatPane(ui);
    RefreshChatContextStrip(ui);
    if (ui->_pageThreadPanel.visible) RefreshPageThreadPanel(ui);
    RefreshTabRows(ui,nil);
}

static void PageRequestsChanged(void) {
    for (CrabWindowController *browser in gWindows.copy) RefreshWindowRequests(browser);
}

static NSString *AttachmentName(CrabClipDraft *clip);
#import "agent_setup.h"

// The same recipient, editor, tab and document have to survive both the
// asynchronous WebKit read and the person's review of the exact snapshot.
static BOOL CaptureCurrent(CrabWindowController *ui, NSDictionary *context, WKWebView *web, NSUInteger intent) {
    NSString *tid = context[@"tabId"];
    if (gLocked || gClosed || !ui || ui->_retired || !web || !tid.length || ![tid isEqual:ui->_activeTab] || web != gViews[tid]) return NO;
    NSString *address = [context[@"scope"] length] ? WebOrigin(web.URL) : web.URL.absoluteString;
    return ui->_captureIntent == intent && !web.loading &&
        [context[@"documentVersion"] isEqual:gTabDocumentVersions[tid] ?: @0] &&
        [context[@"url"] isEqual:address ?: @""];
}

static NSArray *SendableContexts(NSString *psid, BOOL private) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *item in SharedContextsForSession(psid, private)) {
        if ([item[@"stale"] boolValue]) continue;
        NSString *tid = ConversationString(item, @"tabId");
        WKWebView *web = gViews[tid];
        if (!web || web.loading || ![ConversationString(item, @"url") isEqual:web.URL.absoluteString] ||
            ![ConversationNumber(item, @"documentVersion") isEqual:gTabDocumentVersions[tid] ?: @0]) continue;
        [out addObject:item];
    }
    return out;
}

static BOOL WakePrivateRecipients(void) {
    // Only a change counter crosses the file store.
    return UpdateCooperation(^BOOL(NSMutableDictionary *control, NSMutableArray *shares) {
        (void)shares;
        control[@"requestRevision"] = @(ConversationNumber(control, @"requestRevision").unsignedLongLongValue + 1);
        return YES;
    });
}

static void ExpirePrivatePrompts(NSSet *live) {
    NSUInteger count = gPrivateQuestions.count;
    for (NSString *qid in gPrivateQuestions.allKeys) {
        NSDictionary *event = gPrivateQuestions[qid];
        if (![live containsObject:event[@"sessionID"]] || !PromptControlCurrent(event) ||
            [event[@"expiresAt"] doubleValue] <= NSDate.date.timeIntervalSince1970) {
            [gPrivateQuestions removeObjectForKey:qid];
        }
    }
    if (count != gPrivateQuestions.count) PageRequestsChanged();
}

static BOOL EnqueueTurn(CrabWindowController *ui, NSDictionary *turn, BOOL private, NSDictionary *reviewedAnswer) {
    NSDictionary *ctx = turn[@"context"];
    NSString *tab = ctx[@"tabId"];
    if (gLocked || TransientAddress(ctx[@"url"]) || TransientAddress(gViews[tab].URL.absoluteString)) return NO;
    NSString *page = [@"ps_" stringByAppendingString:tab];
    NSMutableDictionary *root = private ? nil : LoadPageSessionsRoot();
    if (!private && !root) return NO;
    NSMutableArray *sessions = [root[@"sessions"] mutableCopy];
    NSUInteger index = NSNotFound;
    for (NSUInteger i = 0; i < sessions.count; i++) if ([sessions[i][@"id"] isEqual:page]) { index = i; break; }
    NSDictionary *existing = private ? gPrivatePageSessions[page] : index == NSNotFound ? nil : sessions[index];
    NSMutableDictionary *session = [existing mutableCopy] ?: [@{@"id":page, @"tabId":tab,
        @"profileId":ui->_space[@"profileId"] ?: @"", @"isPrivate":private ? @YES : @NO,
        @"sharedContexts":SharedContextsForSession(page, private)} mutableCopy];
    if (![session[@"profileId"] isEqual:ui->_space[@"profileId"]]) return NO;
    NSMutableArray *turns = [session[@"turns"] mutableCopy] ?: [NSMutableArray array];
    if (reviewedAnswer && (![reviewedAnswer isEqual:LatestAnswer(turns)] ||
        ![reviewedAnswer[@"recipientSessionID"] isEqual:turn[@"recipientSessionID"]])) return NO;
    if (turn[@"revisionOf"] && ![reviewedAnswer[@"id"] isEqual:turn[@"revisionOf"]]) return NO;
    [turns addObject:turn];
    if (turns.count > 100) {
        if (WaitingTurn(turns.firstObject)) return NO;
        [turns removeObjectAtIndex:0];
    }
    session[@"title"] = ctx[@"title"];
    session[@"url"] = ctx[@"url"];
    session[@"lastActiveAt"] = turn[@"createdAt"];
    session[@"turns"] = turns;
    if (private) {
        if (!gPrivatePageSessions) gPrivatePageSessions = [NSMutableDictionary dictionary];
        gPrivatePageSessions[page] = session;
    } else {
        if (index != NSNotFound) [sessions removeObjectAtIndex:index];
        [sessions addObject:session];
        if (sessions.count > 100) {
            for (NSDictionary *old in sessions.firstObject[@"turns"]) if (WaitingTurn(old)) return NO;
            [sessions removeObjectAtIndex:0];
        }
        root[@"sessions"] = sessions;
        if (!SavePageSessionsRoot(root)) return NO;
        AppendChatLine(ui, @{@"role":@"person", @"text":RequestSummary(turn), @"turn_id":turn[@"id"], @"page_session_id":page});
        RecordPersonAudit(@"person_turn", @[page, tab, turn[@"id"]], @[
            @[@"page_session_id", page], @[@"question", turn[@"question"]], @[@"tab_id", tab], @[@"turn_id", turn[@"id"]]
        ]);
    }
    if (private && !WakePrivateRecipients()) {
        if (existing) gPrivatePageSessions[page] = existing; else [gPrivatePageSessions removeObjectForKey:page];
        return NO;
    }
    gNextPageExpiry = nil;
    return YES;
}

#import "share.h"
#import "markup.h"

static NSString *AttachmentName(CrabClipDraft *clip) {
    return clip.snip ? @"Snip" : @"Attachments";
}

static ChatAction UpdateChatAction(CrabWindowController *ui) {
    NSString *tab = ui->_activeTab ?: @"";
    NSString *text = [ui->_chatInput.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *target = gDraftQuestions[tab];
    CrabClipDraft *clip = gClipDrafts[tab];
    BOOL pending = !clip && ui->_chatPendingPrompt.length && (!target || target.length);
    NSString *label, *help;
    ChatAction action = ChatUnavailable;
    if ([gCooperation[@"agentsPaused"] boolValue]) {
        label = @"Sessions…"; help = @"Open Agent Sessions to resume access. Your draft stays here.";
        action = ChatSessions;
    } else if (StaleSnip(clip)) {
        label = @"Retake Snip"; help = @"Capture a new snip from the current page.";
        if (ui->_snipButton.enabled) action = ChatRetake;
    } else if (clip && ui->_hasRecipient) {
        label = [NSString stringWithFormat:@"Review %@…", AttachmentName(clip)];
        help = target.length ? @"Review attachments separately. Answer the waiting question with ⌥⌘Y." :
            @"Check the preview and choose who receives it. Nothing is sent until you choose Send.";
        action = ChatReviewClip;
    } else if (!clip && target.length && ![target isEqual:ui->_chatPendingPrompt]) {
        label = @"Closed"; help = @"This question closed. Clear your draft to start a new message.";
    } else if (pending && !PromptControlCurrent(ui->_chatPromptEvent)) {
        label = @"Unavailable"; help = @"This session can no longer receive replies.";
    } else if (pending && (ui->_chatPermission || !text.length)) {
        label = ui->_chatPermission ? @"Review Permission…" : @"Review Question…"; help = ui->_chatPermission ? @"Review permission for this session" : @"Review the agent’s question";
        action = ChatReviewQuestion;
    } else if (pending) {
        label = @"Reply"; help = @"Send this answer to the asking session without page content";
        action = ChatReply;
    } else if (!tab.length) {
        label = @"No Page"; help = @"Open a page to ask about it.";
    } else if (!ui->_hasRecipient) {
        label = @"Connect…"; help = @"Open agent setup to connect an eligible recipient. Read-only sessions cannot receive questions.";
        action = ChatConnect;
    } else if (!text.length && (!ui->_chatContextRows.count ||
               !SendableContexts([@"ps_" stringByAppendingString:tab],ActiveProfileIncognito(ui)).count)) {
        label = @"Review Request…"; help = @"Write a question or attach a current page first.";
    } else if (!gViews[tab] || [gViews[tab] isLoading]) {
        label = @"Loading"; help = @"Wait for this page to finish loading.";
    } else {
        label = @"Review Request…"; help = @"Review the page snapshot and choose a recipient before sending";
        action = ChatReviewPage;
    }
    NSString *status = ui->_turnStatus;
    if ([gCooperation[@"agentsPaused"] boolValue]) status = @"Agents paused";
    else if (clip && target.length)
        status = clip.snip ? @"Reply draft · Separate from Snip" : @"Reply draft · Separate from attachments";
    else if (!status && ui->_chatPendingPrompt.length && !clip)
        status = ui->_chatPermission ? @"Permission waiting" : @"Question waiting";
    else if (!status && StaleSnip(clip))
        status = ui->_snipButton.enabled ? @"Page changed · Retake needed" :
            [gViews[tab] isLoading] ? @"Page changed · Loading…" : @"Page changed · Snip unavailable";
    else if (!status && !ui->_hasRecipient) status = @"No eligible agent connected";
    else if (!status && clip) status = @"Draft · Choose an agent in review";
    else if (!status) status = ui->_sessionRows.count == 1 ? AgentName(ui->_sessionRows.firstObject) : @"Choose an agent in review";
    ui->_chatStatus.stringValue = status;
    ui->_chatStatus.toolTip = status;
    ui->_chatInput.accessibilityLabel = clip && target.length ? status : @"Message the agent";
    ui->_chatInput.placeholderString = clip.snip ? @"Ask about this Snip…" : clip ? @"Add a note…" :
        pending ? (ui->_chatPermission ? @"Review this permission…" : @"Answer the agent…") : @"Ask about this page…";
    NSButton *button = ui->_chatPrimary;
    if (![button.title isEqual:label]) button.title = label;
    button.enabled = action != ChatUnavailable;
    button.bezelColor = button.enabled ? NSColor.controlAccentColor : nil;
    button.tag = action;
    button.accessibilityLabel = label;
    button.toolTip = button.accessibilityHelp = help;
    return action;
}
static void RecordChatEdit(CrabWindowController *ui, NSString *target) {
    NSString *tab = ui->_activeTab;
    if (!tab.length || !ui->_chatInput) return;
    ActiveBrowserPage(ui).replySelection = nil;
    FitChatDraft(ui);
    if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
    if (!gChatDraftEdited) gChatDraftEdited = [NSMutableSet set];
    CrabClipDraft *clip = gClipDrafts[tab];
    if (clip.composerNote && !gDraftQuestions[tab].length && ![(NSTextView *)ui->_chatInput.currentEditor hasMarkedText])
        clip.note = clip.composerNote = ui->_chatInput.stringValue;
    gChatDrafts[tab] = ui->_chatInput.stringValue ?: @"";
    if (!ui->_chatInput.stringValue.length) [gDraftQuestions removeObjectForKey:tab];
    else if (!gDraftQuestions[tab]) gDraftQuestions[tab] = clip ? @"" : (target ?: @"");
    [gChatDraftEdited addObject:tab];
    ScheduleSavedConversationSync(ui,tab);
    UpdateChatAction(ui);
}

static BOOL PageReviewReady(CrabWindowController *ui, NSWindow *host) {
    if (host == ui->_window) return BrowserWindowReady(ui);
    return host == ui->_setupPanel && ChosenWindow(host) && !ui->_retired &&
        !ui->_window.miniaturized && !ui->_window.attachedSheet && !ui->_markup && !ui->_chooser && !ExistingConversation(ui);
}

static void PreparePageRequest(CrabWindowController *ui, NSString *question, NSString *recipient) {
    BOOL setup = recipient.length > 0;
    NSWindow *host = setup ? ui->_setupPanel : ui->_window;
    if (!PageReviewReady(ui, host)) return;
    NSDictionary *writer = setup ? PersonRecipient(recipient) : nil;
    if (setup && !writer) return;
    if ([question lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 8000) { PanelNotice(host, @"Shorten the question to 8,000 bytes or less."); return; }
    if (!PersonRecipients().count) {
        PanelNotice(host, @"Connect an agent with questions enabled in Agent → Connect an Agent. Your draft is still here.");
        return;
    }
    NSString *tab = ui->_activeTab;
    WKWebView *web = gViews[tab];
    if (!web || web.loading) { PanelNotice(host, @"Wait for the page to finish loading, then send the question again."); return; }
    if (TransientAddress(web.URL.absoluteString)) { PanelNotice(host, @"Finish signing in before sharing this page."); return; }
    NSUInteger intent = ++ui->_captureIntent;
    if (setup) { ui->_setupPanel.reading = intent; [ui->_setupPanel refresh]; }
    NSString *originalDraft = setup ? ui->_setupPanel.question.stringValue : ui->_chatInput.stringValue;
    InteractionCheck current = TrackInteraction(ui, host, setup ? ui->_setupPanel.question : ui->_chatInput);
    NSDictionary *context = PageSource(ui, web);
    NSString *capture = @"(() => { const selected = document.activeElement?.matches('input,textarea') ? '' : (window.getSelection()?.toString() || '');"
        "return {selected: !!selected, text: (selected || document.body?.innerText || '').slice(0,16001)}; })()";
    [web evaluateJavaScript:capture inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id value, NSError *error) {
        if (setup) {
            if (host != ui->_setupPanel || ui->_setupPanel.reading != intent) return;
            ui->_setupPanel.reading = 0;
            if (ui->_retired || gLocked || gClosed) return;
            [ui->_setupPanel refresh];
            if (![recipient isEqual:ui->_setupPanel.chosen] || ![writer isEqual:PersonRecipient(recipient)]) return;
        }
        if (!current() || !PageReviewReady(ui, host) || !CaptureCurrent(ui, context, web, intent)) return;
        if (error || ![value isKindOfClass:NSDictionary.class] || ![value[@"text"] isKindOfClass:NSString.class]) { PanelNotice(host, @"Couldn’t read this page. Your question was not sent."); return; }
        NSMutableDictionary *ctx = [context mutableCopy];
        ctx[@"text"] = Excerpt(value[@"text"], 16000);
        if (setup && ![ctx[@"text"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
            PanelNotice(host, @"This page has no readable text. Open a page with text and review the excerpt again.");
            return;
        }
        if ([value[@"selected"] boolValue]) ctx[@"selectedText"] = ctx[@"text"];
        if (setup) {
            [host orderOut:nil];
            ShowWithoutActivation(ui->_window);
        }
        CrabShareEditor *editor = PageRequestEditor(ui, ctx, web, intent);
        editor.draft.note = question;
        editor.draft.composerNote = originalDraft;
        if (!setup) editor.draft.recipient = ActiveBrowserPage(ui).draftRecipient;
        editor.clearChat = !setup;
        editor.fixedRecipient = writer;
        [editor present];
    }];
}

static NSString *GrantLine(NSDictionary *session) {
    if (![session[@"grants"] isKindOfClass:NSArray.class]) return @"";
    NSMutableArray *safe = [NSMutableArray array];
    for (id grant in session[@"grants"]) if ([grant isKindOfClass:NSString.class]) [safe addObject:grant];
    return [safe componentsJoinedByString:@", "];
}

static void UpdateAgentGrant(CrabWindowController *ui) {
    NSDictionary *row = ui->_agentPicker.selectedItem.representedObject;
    NSString *grant = GrantLine(row);
    ui->_agentGrant.stringValue = grant.length ? grant : @"Connect an MCP client to see its permissions.";
    ui->_agentGrant.toolTip = grant;
    ui->_agentGrant.accessibilityLabel = ui->_agentGrant.stringValue;
}

// Read a bounded tail only while the panel is open. Construct the three
// columns from a timestamp and two allowlists. Never render the raw line.
static void RefreshAgentFeed(CrabWindowController *ui, BOOL paused) {
    NSTextView *feed = ui->_agentFeed;
    if (!feed || !ui->_agentPanel.visible) return;
    NSString *path = [gSupportPath stringByAppendingPathComponent:@"audit.jsonl"];
    NSDictionary *stamp = StoreStamp(path);
    unsigned long long size = [stamp[@"size"] unsignedLongLongValue];
    NSTimeInterval since = ConversationNumber(gCooperation, @"activitySince").doubleValue;
    NSTimeInterval earliest = DBL_MAX;
    for (NSDictionary *session in gAgentRows) earliest = MIN(earliest, ConversationNumber(session, @"connectedAt").doubleValue);
    since = MAX(since, earliest);
    NSDictionary *sig = @{@"file":stamp, @"since":@(since), @"paused":@(paused)};
    NSDictionary *previous = ui->_activitySignature;
    BOOL reading = feed.selectedRange.length || NSMinY(feed.visibleRect) > 1;
    if ([sig isEqual:previous] && (reading || ui->_latestActivity.hidden)) return;
    ui->_activitySignature = sig;
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    if (gAgentRows.count && !paused && size) {
        NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:[NSURL fileURLWithPath:path] error:nil];
        unsigned long long offset = size > 131072 ? size - 131072 : 0;
        NSData *data = [file seekToOffset:offset error:nil] ? [file readDataUpToLength:131072 error:nil] : nil;
        [file closeAndReturnError:nil];
        NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
        iso.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
        NSDateFormatter *time = [NSDateFormatter new];
        time.dateFormat = @"HH:mm:ss";
        NSDictionary *colors = @{@"allowed":NSColor.systemGreenColor, @"denied":NSColor.systemOrangeColor,
                                 @"failed":NSColor.systemRedColor, @"requested":NSColor.systemBlueColor};
        NSUInteger shown = 0;
        // Split before decoding. The first bytes may be the middle of
        // a UTF-8 character, and a torn record mustn't hide later calls.
        const unsigned char *bytes = data.bytes;
        NSUInteger end = data.length;
        while (end) {
            NSUInteger start = end;
            while (start && bytes[start-1] != '\n') start--;
            NSRange line = NSMakeRange(start, end-start);
            end = start ? start-1 : 0;
            if (!line.length || line.length > 8192) continue;
            NSDictionary *row = [NSJSONSerialization JSONObjectWithData:[data subdataWithRange:line] options:0 error:nil];
            NSString *tool = ConversationString(row, @"tool");
            NSString *outcome = ConversationString(row, @"outcome");
            if (![ConversationString(row, @"initiator") isEqual:@"agent"] || !colors[outcome] || ![gCatalogueNames containsObject:tool]) continue;
            NSDate *date = [iso dateFromString:ConversationString(row, @"timestamp")];
            if (!date || date.timeIntervalSince1970 + 0.001 < since) continue;
            NSString *stamp = [time stringFromDate:date];
            NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
            para.minimumLineHeight = 24;
            NSFont *mono = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
            [text appendAttributedString:[[NSAttributedString alloc] initWithString:[stamp stringByAppendingString:@"   "] attributes:@{NSFontAttributeName:mono, NSForegroundColorAttributeName:NSColor.secondaryLabelColor, NSParagraphStyleAttributeName:para}]];
            [text appendAttributedString:[[NSAttributedString alloc] initWithString:[outcome stringByPaddingToLength:12 withString:@" " startingAtIndex:0] attributes:@{NSFontAttributeName:mono, NSForegroundColorAttributeName:colors[outcome], NSParagraphStyleAttributeName:para}]];
            [text appendAttributedString:[[NSAttributedString alloc] initWithString:[tool stringByAppendingString:@"\n"] attributes:@{NSFontAttributeName:mono, NSForegroundColorAttributeName:NSColor.labelColor, NSParagraphStyleAttributeName:para}]];
            if (++shown == 20) break;
        }
    }
    // New rows arrive at the top. Hold the page while someone is reading
    // it, but never keep the previous session's activity after a reset.
    BOOL same = [sig[@"since"] isEqual:previous[@"since"]] && [sig[@"paused"] isEqual:previous[@"paused"]] &&
        [stamp[@"i"] isEqual:previous[@"file"][@"i"]] && size >= [previous[@"file"][@"size"] unsignedLongLongValue];
    if (!text.length) {
        NSString *empty = paused ? @"Activity is paused." : gAgentRows.count ? @"Connected. No calls yet." : @"Activity will appear when an agent connects.";
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:empty attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13], NSForegroundColorAttributeName:NSColor.secondaryLabelColor}]];
    }
    BOOL unchanged = same && [text.string isEqual:feed.string];
    ui->_latestActivity.hidden = !same || !reading || unchanged;
    if (unchanged || !ui->_latestActivity.hidden) return;
    RefreshReadingText(feed, text, NO, NO);
    feed.selectedRange = NSMakeRange(0,0);
}

static void RefreshPageRequests(BOOL sessionsChanged) {
    static NSDictionary *lastSnapshot;
    NSMutableDictionary *root = LoadPageSessionsRoot();
    BOOL changed = lastSnapshot != gPageSnapshot;
    if (!changed && !sessionsChanged && gNextPageExpiry && gNextPageExpiry.timeIntervalSinceNow > 0) return;
    lastSnapshot = gPageSnapshot;
    NSSet *live = [NSSet setWithArray:[gAgentRows valueForKey:@"id"]];
    [gAcceptedReplies intersectSet:live];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970, next = now + 300;
    NSMutableArray *sessions = [root[@"sessions"] mutableCopy] ?: [NSMutableArray array];
    NSUInteger diskCount = sessions.count;
    [sessions addObjectsFromArray:gPrivatePageSessions.allValues ?: @[]];
    BOOL persist = NO;
    NSMutableSet *keepImages = [NSMutableSet set];
    for (NSUInteger i = 0; i < sessions.count; i++) {
        NSDictionary *s = sessions[i];
        NSMutableArray *turns = [s[@"turns"] mutableCopy];
        BOOL dirty = NO;
        for (NSUInteger j = 0; j < turns.count; j++) {
            ObserveSetupReply(turns[j]);
            if (!WaitingTurn(turns[j])) continue;
            NSTimeInterval deadline = ConversationNumber(turns[j], @"createdAt").doubleValue + 300;
            BOOL connected = [live containsObject:ConversationString(turns[j], @"recipientSessionID")];
            if (connected && deadline > now) {
                if (gSentSnips[turns[j][@"id"]]) [keepImages addObject:turns[j][@"id"]];
                next = MIN(next, deadline);
                continue;
            }
            NSMutableDictionary *t = [turns[j] mutableCopy];
            t[@"state"] = connected ? @"expired" : @"disconnected";
            t[@"updatedAt"] = @(now);
            turns[j] = t;
            dirty = YES;
        }
        if (dirty) {
            NSMutableDictionary *page = [s mutableCopy];
            page[@"turns"] = turns;
            if (i < diskCount) { sessions[i] = page; persist = YES; }
            else gPrivatePageSessions[page[@"id"]] = page;
            changed = YES;
        }
    }
    for (NSString *tid in gSentSnips.allKeys) {
        NSDictionary *image = gSentSnips[tid];
        if ([image[@"expires"] doubleValue] <= now || ![live containsObject:image[@"recipient"]] ||
            ((root || [tid hasPrefix:@"pt_private_"]) && ![keepImages containsObject:tid])) [gSentSnips removeObjectForKey:tid];
        else next = MIN(next, [image[@"expires"] doubleValue]);
    }
    gNextPageExpiry = [NSDate dateWithTimeIntervalSince1970:next];
    if (persist) {
        root[@"sessions"] = [sessions subarrayWithRange:NSMakeRange(0, diskCount)];
        if (!SavePageSessionsRoot(root)) { gNextPageExpiry = nil; return; }
    }
    if (changed) {
        for (NSUInteger i = 0; i < diskCount; i++) {
            NSString *tab = ConversationString(sessions[i], @"tabId");
            CrabWindowController *owner = ControllerForTab(tab);
            if (owner) ScheduleSavedConversationSync(owner, tab);
        }
        PageRequestsChanged();
    }
}

static void RefreshAgentMode(CrabWindowController *ui) {
    if (!ui->_agentButton) return;
    NSArray *sessions = LiveAgentSessions(YES);
    BOOL paused = [gCooperation[@"agentsPaused"] boolValue];
    BOOL changed = ![ui->_sessionRows isEqual:sessions];
    gAgentRows = sessions;
    ui->_sessionRows = sessions;
    if (changed) {
        NSCountedSet *ids = [NSCountedSet setWithArray:[sessions valueForKey:@"id"]];
        ui->_hasRecipient = NO;
        for (NSDictionary *session in sessions) {
            if (CanAnswerQuestions(session) && [session[@"eventChannel"] boolValue] &&
                ![session[@"id"] hasPrefix:@"mcp_read_"] && [ids countForObject:session[@"id"]] == 1) {
                ui->_hasRecipient = YES;
                break;
            }
        }
    }
    if (changed && ui->_workSwitcher.selectedSegment == 1) UpdateSideWork(ui);
    if (gPrivateQuestions.count) ExpirePrivatePrompts([NSSet setWithArray:[sessions valueForKey:@"id"]]);
    RefreshPageRequests(changed);
    if (ui->_setupPanel.visible) [ui->_setupPanel refresh];
    if (ui->_pageConsent) [(CrabShareEditor *)ui->_pageConsent.contentViewController refreshRecipient:changed];
    ui->_approvalRows = paused ? @[] : LiveApprovalRows(ui, sessions, ReadJSONFile(AgentApprovalPath()));
    NSUInteger n = sessions.count, pending = ui->_approvalRows.count;
    NSUInteger httpPort = LoopbackHTTPPort();
    NSString *count = [NSString stringWithFormat:@"%lu connected", (unsigned long)n];
    NSString *identity = n ? AgentName(sessions.firstObject) : @"Agent";
    NSString *status = paused ? @"Agents paused" : n ? [NSString stringWithFormat:@"%@ · %@", identity, count] : @"No agent connected";
    if (httpPort) status = [NSString stringWithFormat:@"HTTP :%lu · %@", (unsigned long)httpPort, count];
    BOOL question = ui->_chatPendingPrompt.length && PromptControlCurrent(ui->_chatPromptEvent);
    NSString *title = pending ? [NSString stringWithFormat:@"Review %lu request%@", (unsigned long)pending, pending == 1 ? @"" : @"s"] :
        question ? @"Question waiting · ⌥⌘Y" : status;
    if (![ui->_agentButton.title isEqual:title] || changed) {
        ui->_agentButton.title = title;
        ui->_agentButton.image = SymbolImage(pending ? @"hand.raised.fill" : paused ? @"pause.circle.fill" : n ? @"person.2.fill" : @"person.2", @"Agent sessions", 14, NSFontWeightMedium, pending ? NSColor.systemOrangeColor : paused ? NSColor.systemYellowColor : n ? NSColor.systemGreenColor : NSColor.secondaryLabelColor);
        ui->_agentButton.accessibilityLabel = [@"Agent sessions: " stringByAppendingString:title];
        ui->_agentButton.toolTip = httpPort ? [NSString stringWithFormat:@"Local MCP on 127.0.0.1:%lu\n%@. Open Agent Sessions to pause or end access.", (unsigned long)httpPort, count] :
            n ? [NSString stringWithFormat:@"%@\n%@", status, GrantLine(sessions.firstObject)] : @"Agent sessions and recent activity";
        if (question && !pending) ui->_agentButton.toolTip = @"Choose Agent → Review Question… (⌥⌘Y) to answer. Click here for Agent Sessions.";
    }
    // Page requests already have their own site button.
    BOOL attention = pending || question;
    if (ui->_sessionsButton.tag != attention) {
        ui->_sessionsButton.tag = attention;
        ui->_sessionsButton.image = SymbolImage(attention ? @"hand.raised.fill" : @"person.2", @"Agent Sessions", 14, NSFontWeightMedium, attention ? NSColor.systemOrangeColor : NSColor.labelColor);
    }
    ui->_sessionsButton.action = pending ? @selector(reviewAgent:) : question ? @selector(reviewQuestion:) : @selector(showAgents:);
    ui->_sessionsButton.accessibilityLabel = pending ? @"Review Agent Request" : question ?
        (ui->_chatPermission ? @"Review Permission" : @"Review Question") : @"Agent Sessions";
    ui->_sessionsButton.toolTip = [ui->_sessionsButton.accessibilityLabel stringByAppendingString:
        pending ? @"" : question ? @" (⌥⌘Y)" : @" (⇧⌘J)"];
    UpdateChatAction(ui);
    NSUInteger total = 0;
    for (CrabWindowController *window in gWindows) total += window->_approvalRows.count;
    NSString *badge = total ? @(total).stringValue : nil;
    if (![NSApp.dockTile.badgeLabel isEqual:badge] && (badge || NSApp.dockTile.badgeLabel)) NSApp.dockTile.badgeLabel = badge;
    gPauseMenu.title = paused ? @"Resume Agents" : @"Pause Agents";
    gPauseMenu.accessibilityHelp = paused ? @"Allow agent sessions to continue within their existing permissions." :
        [@"Pause all agent sessions. " stringByAppendingString:SiteEffectWarning];
    BOOL launched = [NSFileManager.defaultManager fileExistsAtPath:[gSupportPath stringByAppendingPathComponent:@"blood-agent.json"]] ||
        [NSFileManager.defaultManager fileExistsAtPath:[gSupportPath stringByAppendingPathComponent:@"tcp.json"]];
    gPauseMenu.enabled = paused || n > 0 || launched || httpPort > 0;
    gEndMenu.enabled = gPauseMenu.enabled;
    if (ui == FrontWindow()) {
        gReviewMenu.enabled = pending > 0;
        gQuestionMenu.enabled = question;
    }
    if (ui->_agentPanel) {
        ui->_agentSummary.stringValue = paused ? @"Agent access is paused" : n ? [NSString stringWithFormat:@"%@ · this Mac", count] : @"No agent connected";
        if (httpPort) ui->_agentSummary.stringValue = [NSString stringWithFormat:@"Local HTTP :%lu · %@", (unsigned long)httpPort, count];
        ui->_agentPause.title = gPauseMenu.title;
        ui->_agentPause.accessibilityHelp = ui->_agentPause.toolTip = gPauseMenu.accessibilityHelp;
        ui->_agentPause.enabled = gPauseMenu.enabled;
        ui->_agentEnd.enabled = gEndMenu.enabled;
        if (changed || ui->_agentPicker.numberOfItems != (NSInteger)MAX(1, n)) {
            NSString *selected = ConversationString(ui->_agentPicker.selectedItem.representedObject, @"id");
            [ui->_agentPicker removeAllItems];
            if (!n) [ui->_agentPicker addItemWithTitle:@"No active sessions"];
            for (NSDictionary *row in gAgentRows) {
                NSString *sid = ConversationString(row, @"id");
                NSString *mode = [row[@"readOnly"] boolValue] ? @"Read only" : @"Own tabs";
                NSString *line = [NSString stringWithFormat:@"%@ · %@ · %@   %@", AgentName(row), mode, ConversationString(row, @"transport").uppercaseString, sid];
                [ui->_agentPicker addItemWithTitle:line];
                ui->_agentPicker.lastItem.representedObject = row;
                ui->_agentPicker.lastItem.toolTip = line;
                if ([sid isEqual:selected]) [ui->_agentPicker selectItem:ui->_agentPicker.lastItem];
            }
            ui->_agentPicker.enabled = n > 0;
            UpdateAgentGrant(ui);
        }
        ui->_reviewButton.enabled = pending > 0;
        ui->_reviewSummary.stringValue = pending ? [NSString stringWithFormat:@"%lu waiting for your decision", (unsigned long)pending] : @"No requests waiting";
        ui->_reviewSummary.textColor = pending ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
        RefreshAgentFeed(ui, paused);
    }
    if (ui->_approvalSheet) {
        NSTimeInterval left = ConversationNumber(ui->_visibleRequest[@"request"], @"expiresAt").doubleValue - NSDate.date.timeIntervalSince1970;
        if (![ui->_approvalRows containsObject:ui->_visibleRequest] || left <= 0) {
            [ui->_approvalSheet.window.sheetParent endSheet:ui->_approvalSheet.window returnCode:NSModalResponseAbort];
        } else {
            ui->_approvalTimer.stringValue = [NSString stringWithFormat:@"Expires in %ld seconds", (long)ceil(left)];
        }
    }
}

static NSWindow *AgentControlHost(CrabWindowController *ui, id sender) {
    if (!ui || ui->_retired || ui->_window.miniaturized) return nil;
    NSWindow *host = NSApp.keyWindow;
    if (host != ui->_agentPanel && host != ui->_window) return nil;
    if ([sender isKindOfClass:NSView.class] && [sender window] != host) return nil;
    return ChosenWindow(host) ? host : nil;
}

static void ShowNextApproval(CrabWindowController *ui, id sender) {
    NSWindow *host = AgentControlHost(ui, sender);
    if (!host) return;
    RefreshAgentMode(ui);
    if (!ui->_approvalRows.count || ui->_approvalSheet || ui->_window.attachedSheet) return;
    NSDictionary *row = ui->_approvalRows.firstObject;
    NSDictionary *req = row[@"request"];
    NSString *tool = ConversationString(req, @"tool");
    NSString *origin = ConversationString(req, @"origin");
    NSString *title = SingleLineLabel(ConversationString(req, @"title"), 150);
    NSString *reason = ConversationString(req, @"reason");
    NSString *sid = ConversationString(row, @"sessionID");
    NSString *name = @"Agent";
    for (NSDictionary *s in gAgentRows) if ([s[@"id"] isEqual:sid]) name = AgentName(s);
    BOOL sensitive = [ConversationString(req, @"capability") isEqual:@"act:page"];
    BOOL credential = [tool isEqual:@"fill_secret"] || [ConversationString(req, @"capability") isEqual:@"use:secret"];
    BOOL remember = origin.length && !sensitive && !credential && ConversationNumber(req, @"canAllowSession").boolValue;
    NSDictionary *verbs = @{@"click":@"Click on the page", @"click_at":@"Click on the page", @"fill":@"Fill a field", @"set_field":@"Change a field", @"type_text":@"Type into the page", @"navigate":@"Open a page", @"open_tab":@"Open a new tab", @"open_split":@"Open a split view"};
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    NSString *verb = credential ? @"fill a saved credential" : [(verbs[tool] ?: [tool stringByReplacingOccurrencesOfString:@"_" withString:@" "]) lowercaseString];
    alert.messageText = [NSString stringWithFormat:@"Allow %@ to %@?", TruncateText(name, 40), verb];
    NSString *why = sensitive ? @"This site is sensitive. Every action here needs your approval." : [origin isEqual:@"file://"] ? @"The agent wants to open a local file. A session approval covers local files until this agent disconnects." : reason;
    NSString *place = origin.length ? origin : @"No verified origin";
    alert.informativeText = [NSString stringWithFormat:@"Origin: %@\nPage title: %@\n\n%@\n\nRequested action: %@\nExact target and site outcome unavailable.\nSession: %@\nAllow Once permits a single attempt.",
        place, title.length ? title : @"Unavailable", why, tool, sid];
    NSButton *once = [alert addButtonWithTitle:@"Allow Once"];
    once.keyEquivalent = credential ? @"" : @"\r";
    if (remember) [alert addButtonWithTitle:@"Allow for This Session"];
    NSButton *deny = [alert addButtonWithTitle:@"Deny"];
    deny.keyEquivalent = @"\e";
    ui->_approvalTimer = [NSTextField labelWithString:@"Waiting for a decision"];
    ui->_approvalTimer.frame = NSMakeRect(0, 5, 192, 20);
    ui->_approvalTimer.textColor = NSColor.secondaryLabelColor;
    ui->_approvalTimer.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 316, 30)];
    [accessory addSubview:ui->_approvalTimer];
    NSButton *pause = [NSButton buttonWithTitle:@"Pause Agents" target:ui action:@selector(pauseAgents:)];
    pause.frame = NSMakeRect(193, 0, 123, 30);
    [accessory addSubview:pause];
    alert.accessoryView = accessory;
    ui->_visibleRequest = row;
    ui->_approvalSheet = alert;
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        ui->_approvalSheet = nil;
        ui->_visibleRequest = nil;
        ui->_approvalTimer = nil;
        if (response == NSModalResponseAbort) return;
        NSString *answer = response == NSAlertFirstButtonReturn ? @"allow_once" : (remember && response == NSAlertSecondButtonReturn) ? @"allow_session" : @"deny";
        AfterSheet(ui, host, alert.window, ^{
            BOOL saved = DecideApproval(ui, row, answer);
            RefreshAgentMode(ui);
            if (!saved && [ui->_approvalRows containsObject:row])
                PanelNotice(host, @"Couldn’t save your decision. Review the request again to retry.");
        });
    }];
    RefreshAgentMode(ui);
}

static NSTextField *PanelLabel(NSView *parent, NSString *text, CGFloat size, NSFontWeight weight) {
    NSTextField *label = [NSTextField labelWithString:text];
    label.font = [NSFont systemFontOfSize:size weight:weight];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    [parent addSubview:label];
    return label;
}

static NSPanel *AgentPanel(CrabWindowController *ui) {
    if (!ui->_agentPanel) {
        ui->_agentPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 520, 540) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
        ui->_agentPanel.title = @"Agent Sessions";
        ui->_agentPanel.minSize = NSMakeSize(480, 400);
        ui->_agentPanel.releasedWhenClosed = NO;
        NSView *view = ui->_agentPanel.contentView;
        ui->_agentSummary = PanelLabel(view, @"", 17, NSFontWeightSemibold);
        NSButton *setup = [NSButton buttonWithTitle:@"Connect an Agent…" target:ui action:@selector(showSetup:)];
        setup.translatesAutoresizingMaskIntoConstraints = NO;
        [view addSubview:setup];
        ui->_agentGrant = PanelLabel(view, @"", 12, NSFontWeightRegular);
        ui->_agentGrant.textColor = NSColor.secondaryLabelColor;
        ui->_reviewSummary = PanelLabel(view, @"", 13, NSFontWeightMedium);
        NSTextField *activity = PanelLabel(view, @"Recent activity", 14, NSFontWeightSemibold);
        ui->_latestActivity = [NSButton buttonWithTitle:@"Show Latest" target:ui action:@selector(showLatestActivity:)];
        ui->_latestActivity.hidden = YES;
        ui->_latestActivity.toolTip = @"Show new calls and return to the top of Recent activity";
        NSButton *keep = [NSButton buttonWithTitle:@"Keep Agent Tab…" target:ui action:@selector(keepAgentTab:)];
        keep.translatesAutoresizingMaskIntoConstraints = NO;
        [view addSubview:keep];
        ui->_agentPicker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        ui->_agentPicker.target = ui;
        ui->_agentPicker.action = @selector(changeAgent:);
        ui->_agentPicker.accessibilityLabel = @"Connected agent and session identifier";
        ui->_reviewButton = [NSButton buttonWithTitle:@"Review…" target:ui action:@selector(reviewAgent:)];
        ui->_agentPause = [NSButton buttonWithTitle:@"Pause Agents" target:ui action:@selector(pauseAgents:)];
        ui->_agentEnd = [NSButton buttonWithTitle:@"End Sessions…" target:ui action:@selector(endAgents:)];
        ui->_agentEnd.hasDestructiveAction = YES;
        NSScrollView *scroll = [NSTextView scrollableTextView];
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.borderType = NSBezelBorder;
        ui->_agentFeed = scroll.documentView;
        ui->_agentFeed.accessibilityLabel = @"Recent activity, newest first";
        ui->_agentFeed.textContainerInset = NSMakeSize(8, 8);
        ui->_agentFeed.editable = NO;
        ui->_agentFeed.selectable = YES;
        for (NSView *v in @[ui->_agentPicker, ui->_reviewButton, ui->_agentPause, ui->_agentEnd, ui->_latestActivity, scroll]) {
            v.translatesAutoresizingMaskIntoConstraints = NO;
            [view addSubview:v];
        }
        for (NSView *v in @[ui->_agentPicker, ui->_agentGrant, scroll]) {
            [v.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:20].active = YES;
            [v.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-20].active = YES;
        }
        [NSLayoutConstraint activateConstraints:@[
            [ui->_agentSummary.topAnchor constraintEqualToAnchor:view.topAnchor constant:18],
            [ui->_agentSummary.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:20],
            [setup.centerYAnchor constraintEqualToAnchor:ui->_agentSummary.centerYAnchor],
            [setup.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-20],
            [ui->_agentSummary.trailingAnchor constraintLessThanOrEqualToAnchor:setup.leadingAnchor constant:-8],
            [ui->_agentPicker.topAnchor constraintEqualToAnchor:ui->_agentSummary.bottomAnchor constant:12],
            [ui->_agentGrant.topAnchor constraintEqualToAnchor:ui->_agentPicker.bottomAnchor constant:5],
            [ui->_reviewButton.topAnchor constraintEqualToAnchor:ui->_agentGrant.bottomAnchor constant:14],
            [ui->_reviewButton.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [ui->_reviewSummary.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [ui->_reviewSummary.centerYAnchor constraintEqualToAnchor:ui->_reviewButton.centerYAnchor],
            [activity.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [activity.topAnchor constraintEqualToAnchor:ui->_reviewButton.bottomAnchor constant:18],
            [ui->_latestActivity.leadingAnchor constraintEqualToAnchor:activity.trailingAnchor constant:10],
            [ui->_latestActivity.centerYAnchor constraintEqualToAnchor:activity.centerYAnchor],
            [ui->_latestActivity.trailingAnchor constraintLessThanOrEqualToAnchor:keep.leadingAnchor constant:-8],
            [keep.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [keep.centerYAnchor constraintEqualToAnchor:activity.centerYAnchor],
            [scroll.topAnchor constraintEqualToAnchor:activity.bottomAnchor constant:10],
            [scroll.bottomAnchor constraintEqualToAnchor:ui->_agentPause.topAnchor constant:-18],
            [ui->_agentPause.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [ui->_agentPause.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:-18],
            [ui->_agentEnd.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [ui->_agentEnd.centerYAnchor constraintEqualToAnchor:ui->_agentPause.centerYAnchor]
        ]];
        [ui->_agentPanel center];
    }
    return ui->_agentPanel;
}

static void OpenAgentPanel(CrabWindowController *ui) {
    ShowWithoutActivation(AgentPanel(ui));
    RefreshAgentMode(ui);
}

static void ReleaseBrowserTab(CrabWindowController *ui, NSString *tid) {
    if (ui->_handoff && [ui->_activeTab isEqual:tid]) EndHandoff(ui);
    if ([ui->_activeTab isEqual:tid]) StopMarkup(ui);
    [ui->_setupPanel parkQuestionForTab:tid];
    ((CrabWebView *)gViews[tid]).setupQuestion = nil;
    ((CrabWebView *)gViews[tid]).setupRecipient = nil;
    DiscardClips(tid);
    MarkObservationsForTabChanged(tid, @"Tab was closed after the check.");
    MarkSharedContextsStaleForTab(ui, tid, @"tab_closed");
    NSString *pageID = [@"ps_" stringByAppendingString:tid];
    if (gPrivatePageSessions[pageID]) {
        for (NSString *qid in gPrivateQuestions.allKeys) {
            if ([gPrivateQuestions[qid][@"page_session_id"] isEqual:pageID]) [gPrivateQuestions removeObjectForKey:qid];
        }
        for (NSDictionary *t in gPrivatePageSessions[pageID][@"turns"]) {
            [gSentSnips removeObjectForKey:t[@"id"]];
            [gSeenTurnIds removeObject:t[@"id"]];
        }
        WakePrivateRecipients();
    }
    if (gPrivateWork[pageID]) {
        if (ui->_reviewSheet) [ui->_reviewSheet.window.sheetParent endSheet:ui->_reviewSheet.window returnCode:NSAlertSecondButtonReturn];
        [gPrivateWork removeObjectForKey:pageID];
        ui->_libraryQuery = @"";
        ui->_librarySearch.stringValue = @"";
        RefreshWorkScope(ui);
    }
    [gPrivatePageSessions removeObjectForKey:pageID];
    [gPrivateSharedContexts removeObjectForKey:pageID];
    [gChatDrafts removeObjectForKey:tid];
    [gDraftQuestions removeObjectForKey:tid];
    [gChatDraftEdited removeObject:tid];
    [gTabDocumentVersions removeObjectForKey:tid];
    RevokeShare(ShareInRoot(LoadCooperationRoot(), tid));
    if (gWebObservers[tid]) {
        CrabWebWatcher *watcher = gWebObservers[tid];
        for (NSString *key in WebProperties())
            [watcher.web removeObserver:watcher forKeyPath:key context:&CrabWebKVO];
        [gWebObservers removeObjectForKey:tid];
    }
    ForgetPrivateStore(gViews[tid]);
    [gViews[tid] removeFromSuperview];
    WebCall(@"preview_close", @{@"tabId":tid}, @"", ^(Object result) { (void)result; });
    [gViews removeObjectForKey:tid];
}

static NSMutableDictionary *BlankTab(NSString *url) {
    return [@{@"id":UniqueUIId(@"tab"), @"title":@"New Tab", @"url":url, @"pinned":@NO, @"existing":@NO} mutableCopy];
}

// A link already has a resolved, reviewed URL. Load it exactly once when its
// pane first appears, using the same lazy view path as session restoration.
static void NewBrowserTab(CrabWindowController *ui, NSString *address, BOOL background) {
    if (!ui || ui->_retired || ui->_window.attachedSheet) return;
    NSURL *url = WebDestination(address);
    NSMutableDictionary *tab = BlankTab(url.absoluteString ?: @"about:blank");
    if (url) tab[@"title"] = HostLabel(address);
    [ui->_tabs addObject:tab];
    [ui->_table noteNumberOfRowsChanged];
    if (background) {
        if (!ActiveProfileIncognito(ui)) WorkspaceChanged();
        NSAccessibilityPostNotificationWithUserInfo(ui->_table, NSAccessibilityAnnouncementRequestedNotification,
            @{NSAccessibilityAnnouncementKey:@"Link opened in a background tab", NSAccessibilityPriorityKey:@(NSAccessibilityPriorityMedium)});
        return;
    }
    [ui->_table scrollRowToVisible:ui->_tabs.count-1];
    SelectTab(ui,tab[@"id"]);
    if (url && NSApp.active) {
        [ui->_window makeFirstResponder:gViews[tab[@"id"]]];
    } else if (!url && address.length && ![address isEqual:@"about:blank"]) {
        ResolveNavigation(ui,address,NO);
    } else if (NSApp.active && !ui->_address.currentEditor) {
        [ui->_window makeFirstResponder:ui->_address];
        [ui->_address.currentEditor selectAll:nil];
    }
}

#import "chooser.h"
#import "windows.h"
#import "attention.h"
#import "agent_tabs.h"
#import "cooperation.h"

static void UpdateSharingCommands(CrabWindowController *ui) {
    if (!ui || ui != FrontWindow() || ui->_trackingAgentMenu || !gTakeTab) return;
    NSString *tid = ui->_activeTab;
    BOOL ready = !gLocked && !gClosed && !ui->_retired && tid.length && !ActiveProfileIncognito(ui);
    NSDictionary *share = ready ? ShareInRoot(gCooperation,tid) : nil;
    gTakeTab.enabled = share && !gRevokedShares[tid] && ![share[@"takenOver"] boolValue] &&
        [share[@"profileID"] isEqual:ui->_space[@"profileId"]];
    gTakeTab.representedObject = gTakeTab.enabled ? TabControlRequest(@"takeover",share) : nil;
    gPauseSharing.enabled = ready && [gCooperation[@"shares"] count] && ![gCooperation[@"paused"] boolValue];
    gPauseSharing.representedObject = gPauseSharing.enabled ? TabControlRequest(@"pause",nil) : nil;
}

#import "popups.h"

static BOOL LibraryReady(CrabWindowController *ui) {
    return ui && PanelReady(ui, ui->_libraryPanel) && ![(NSTextView *)ui->_librarySearch.currentEditor hasMarkedText];
}

static NSDictionary *LibrarySelection(CrabWindowController *ui, id sender) {
    if (!LibraryReady(ui) || !ui->_libraryTable) return nil;
    NSInteger row = ui->_libraryTable.selectedRow;
    if (row < 0 || (NSUInteger)row >= ui->_libraryRows.count ||
        (sender == ui->_libraryTable && row != ui->_libraryTable.clickedRow)) return nil;
    NSDictionary *item = ui->_libraryRows[(NSUInteger)row];
    if ([ui->_libraryKind isEqual:@"work"] || [ui->_libraryKind isEqual:@"saved"]) return item;
    NSArray *source = LibrarySource(ui->_libraryKind);
    if (!source || ![RowProfileId(item) isEqual:ui->_space[@"profileId"]] ||
        [source indexOfObjectIdenticalTo:item] == NSNotFound) {
        RefreshLibraryTable(ui);
        PanelNotice(ui->_libraryPanel, @"This list changed. Choose an item again.");
        return nil;
    }
    return item;
}

// The archive remains readable when the source tab is gone, the person is
// editing a different draft, or restoring would replace live work.
static void ShowSavedConversationTranscript(NSPanel *host, NSDictionary *thread, BOOL draftConflict) {
    NSMutableString *out = [NSMutableString string];
    NSString *title = ConversationString(thread, @"title");
    NSString *url = ConversationString(thread, @"url");
    if (title.length) [out appendFormat:@"%@\n", title];
    if (url.length) [out appendFormat:@"%@\n", url];
    [out appendFormat:@"Saved %@\n", FormatWhen(thread[@"updatedAt"] ?: thread[@"savedAt"])];
    NSString *draft = ConversationString(thread, @"draft");
    if (draft.length) [out appendFormat:@"\nDraft\n%@\n", draft];
    for (NSDictionary *req in thread[@"requests"]) {
        NSString *question = ConversationString(req, @"question");
        NSString *answer = ConversationString(req, @"answer");
        if (question.length) [out appendFormat:@"\nYou\n%@\n", question];
        if (answer.length) [out appendFormat:@"\nReply\n%@\n", answer];
    }
    NSAlert *sheet = [NSAlert new];
    sheet.messageText = @"Saved Conversation";
    sheet.informativeText = draftConflict ? @"Your current draft is unchanged. You can copy text from the saved conversation." :
        @"This tab isn’t open in this space. You can read and copy the conversation here.";
    sheet.accessoryView = ReadOnlyPreview(out, @"Saved conversation transcript", NSMakeRect(0,0,456,286));
    [sheet addButtonWithTitle:@"Done"];
    [sheet beginSheetModalForWindow:host completionHandler:^(__unused NSModalResponse result) {}];
}

static BOOL HasChatDraft(CrabWindowController *ui, NSString *tab) {
    return gChatDrafts[tab].length || ([ui->_activeTab isEqual:tab] && ui->_chatInput.stringValue.length);
}

static BOOL DraftInUse(CrabWindowController *ui, NSString *tab) {
    return [gChatDraftEdited containsObject:tab] || gDraftQuestions[tab] || HasChatDraft(ui,tab) ||
        ([ui->_activeTab isEqual:tab] && ui->_chatInput.currentEditor);
}

// A cleared draft can still count as an edit when restoring a conversation.
// Protect only actual unsent work when a background action could discard it.
static BOOL UnsentWork(CrabWindowController *ui, NSString *tab) {
    return HasChatDraft(ui,tab) || !EmptyClip(gClipDrafts[tab]) || BNKEditedDocuments(tab) || SetupQuestion(ui,tab);
}

static BOOL CanReplaceTabWithoutReview(CrabWindowController *ui, NSString *tab) {
    return tab.length && !UnfinishedAddress(ui,tab) && !UnsentWork(ui,tab) && !BNKPageRequests(tab).count;
}

// A profile confirmation covers removing the profile. Review unfinished
// work in its own tab before asking for deletion or consulting Keychain.
static NSArray *ProfileDeletionScope(CrabWindowController *ui, NSDictionary *profile) {
    if (!profile || [profile[@"isAgent"] boolValue] || !BrowserWindowReady(ui) ||
        ComposingText(ui->_window) || ComposingText(ui->_setupPanel)) return nil;
    NSMutableArray *scope = [NSMutableArray arrayWithObject:profile[@"name"] ?: @""];
    for (NSDictionary *space in profile[@"spaces"]) {
        if (![space[@"windowId"] isEqual:ui->_windowId]) {
            PanelNotice(ui->_window,@"Close other windows using this profile before deleting it.");
            return nil;
        }
        [scope addObject:@[space[@"id"],[space[@"tabs"] valueForKey:@"id"]]];
        for (NSDictionary *tab in space[@"tabs"]) {
            NSString *tid = tab[@"id"];
            if (!CanReplaceTabWithoutReview(ui,tid)) {
                PanelNotice(ui->_window,@"This profile has unfinished work. Finish editing or close the affected tabs before deleting it.");
                return nil;
            }
        }
    }
    for (NSDictionary *transfer in ActiveDownloads(nil,nil)) {
        if ([RowProfileId(transfer) isEqual:profile[@"id"]]) {
            PanelNotice(ui->_window,@"Finish or cancel this profile’s downloads before deleting it.");
            return nil;
        }
    }
    return scope;
}

// Only input submitted from the address field can become a search. Resolve
// shell destinations in Blood without putting raw input in the window.
static BOOL ResolveNavigation(CrabWindowController *ui, NSString *input, BOOL typed) {
    CrabWebView *web = ActiveBrowserPage(ui);
    NSString *raw = [input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!web || !raw.length) return NO;
    NSString *search = typed ? SettingsString(@"searchTemplate",@"https://duckduckgo.com/?q=%s") : @"";
    NSData *request = Encoded(@{@"kind":@"address", @"input":raw, @"search":search, @"tab":ui->_activeTab});
    InteractionCheck current = TrackInteraction(ui,ui->_window,typed ? ui->_address : nil);
    NSString *address = CommittedAddress(web);
    NSNumber *version = gTabDocumentVersions[ui->_activeTab] ?: @0;
    return QueueUIRequest(request, ^(NSDictionary *result) {
        if (!current() || web != ActiveBrowserPage(ui) || ![result[@"tab"] isEqual:ui->_activeTab]) return;
        if (typed) {
            if (!BrowserWindowReady(ui) || ![input isEqual:ui->_address.stringValue] ||
                [(NSTextView *)ui->_address.currentEditor hasMarkedText]) return;
        } else {
            if (!ShellMayEdit() || ui->_window.miniaturized || !CanReplaceTabWithoutReview(ui,ui->_activeTab)) return;
            if (address && (![address isEqual:CommittedAddress(web)] ||
                ![version isEqual:gTabDocumentVersions[ui->_activeTab] ?: @0])) return;
        }
        NSURL *url = TabDestination(ConversationString(result,@"address"));
        if (url) [ui openAddress:url];
        else if (typed) PanelNotice(ui->_window,@"Enter an HTTP or HTTPS address, or type words to search.");
    });
}

static void OpenSavedThread(CrabWindowController *ui, NSDictionary *thread) {
    if (!LibraryReady(ui) || ![ui->_libraryKind isEqual:@"saved"] || ActiveProfileIncognito(ui)) return;
    NSPanel *host = ui->_libraryPanel;
    NSString *tab = ConversationString(thread, @"tabId"), *profile = ui->_space[@"profileId"];
    if (!tab.length || ![thread[@"profileId"] isEqual:profile] || ![thread[@"id"] isEqual:[@"ps_" stringByAppendingString:tab]]) return;
    if (gUiRequest) { PanelNotice(host, @"Another browser update is in progress. Try again."); return; }
    NSDictionary *target = TabForId(ui, tab);
    NSString *draft = ConversationString(thread, @"draft");
    BOOL fill = target && draft.length && !DraftInUse(ui, tab);
    BOOL conflict = target && draft.length && !fill &&
        ![draft isEqual:[ui->_activeTab isEqual:tab] ? ui->_chatInput.stringValue : gChatDrafts[tab]];
    BOOL restore = target && !conflict;
    WKWebView *page = gViews[tab];
    NSNumber *version = gTabDocumentVersions[tab] ?: @0;
    InteractionCheck original = TrackInteraction(ui, host, nil);
    InteractionCheck current = ^BOOL{
        return original() && LibraryReady(ui) && host == ui->_libraryPanel && [ui->_libraryKind isEqual:@"saved"] &&
            [ui->_libraryRows containsObject:thread] && target == TabForId(ui, tab) && page == gViews[tab] &&
            [version isEqual:gTabDocumentVersions[tab] ?: @0] && (!fill || !DraftInUse(ui, tab));
    };
    host.subtitle = @"";
    NSDictionary *request = @{@"kind":@"conversation_open", @"restore":@(restore), @"thread":thread};
    NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    if (QueueUIRequest(data, ^(NSDictionary *reply) {
        if (!current()) return;
        if (![reply[@"opened"] boolValue]) {
            LoadSavedConversationsFromDisk();
            UpdateChatSaveButton(ui);
            RefreshLibraryTable(ui);
            PanelNotice(host, gConversationsArchiveError ?: @"Couldn’t open the conversation. Review Saved and try again.");
            return;
        }
        if (!restore) { ShowSavedConversationTranscript(host, thread, conflict); return; }
        if (fill) {
            if ([page isKindOfClass:CrabWebView.class]) ((CrabWebView *)page).replySelection = nil;
            gChatDrafts[tab] = draft;
            gDraftQuestions[tab] = @"";
            if ([ui->_activeTab isEqual:tab]) {
                ui->_chatInput.stringValue = draft;
                FitChatDraft(ui);
            }
        }
        gPageStamp = nil;
        if ([ui->_activeTab isEqual:tab]) {
            ui->_chatRaw = nil;
            RefreshChatPane(ui);
            RefreshChatContextStrip(ui);
        }
        PanelNotice(host, @"Conversation restored to its tab.");
    })) gUiMaySend = current;
}

// A visit in a second window can change the review without touching the
// history file. Include local additions and removals, even outside search.
static NSArray *ProfileHistory(NSArray *items, NSString *pid) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *item in items) {
        if ([item[@"kind"] hasPrefix:@"history_"] ? [item[@"profile_id"] isEqual:pid] : [RowProfileId(item) isEqual:pid])
            [rows addObject:item];
    }
    return rows;
}

static void ReviewHistory(CrabWindowController *ui) {
    if (!LibraryReady(ui) || !gHistory || ![ui->_libraryKind isEqual:@"history"] || ActiveProfileIncognito(ui)) return;
    NSPanel *host = ui->_libraryPanel;
    NSString *pid = ui->_space[@"profileId"];
    NSDictionary *profile = ProfileForId(pid);
    NSString *name = profile[@"name"];
    if (!pid.length || !name.length || [profile[@"isAgent"] boolValue]) return;
    if (gUiRequest) { PanelNotice(host, @"Another browser update is in progress. Try again."); return; }
    NSArray *rows = ProfileHistory(gHistory, pid), *pending = ProfileHistory(gOps, pid);
    InteractionCheck sameTab = TrackTab(ui);
    NSUInteger intent = ui->_captureIntent;
    InteractionCheck current = ^BOOL{
        return LibraryReady(ui) && ui->_libraryPanel == host && [ui->_libraryKind isEqual:@"history"] && sameTab() &&
            intent == ui->_captureIntent && [name isEqual:profile[@"name"]] && gHistory &&
            [rows isEqual:ProfileHistory(gHistory, pid)] && [pending isEqual:ProfileHistory(gOps, pid)];
    };
    host.subtitle = @"";
    NSData *review = [NSJSONSerialization dataWithJSONObject:@{@"kind":@"history_review", @"profile":pid} options:0 error:nil];
    RequestForWindow(ui, host, review, ^(NSDictionary *result, BOOL present) {
        if (!present || !current()) return;
        NSString *revision = ConversationString(result, @"revision");
        if (!revision.length) { PanelNotice(host, @"Couldn’t read history. Check file access and try again."); return; }
        if (!rows.count && ![result[@"count"] unsignedIntegerValue]) { PanelNotice(host, @"No browsing history to clear."); return; }
        NSAlert *sheet = [NSAlert new];
        sheet.messageText = [NSString stringWithFormat:@"Clear browsing history for %@?", name];
        sheet.informativeText = @"This removes all visits in this profile, including those outside the search results. Bookmarks, website data and open tabs stay unchanged.";
        [sheet addButtonWithTitle:@"Cancel"];
        NSButton *clear = [sheet addButtonWithTitle:@"Clear History"];
        clear.hasDestructiveAction = YES;
        clear.keyEquivalent = @"";
        [sheet beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
            if (response != NSAlertSecondButtonReturn) return;
            AfterSheet(ui, host, sheet.window, ^{
                if (!current() || gUiRequest) {
                    if (sameTab() && [ui->_libraryKind isEqual:@"history"]) PanelNotice(host, @"History wasn’t cleared. Review it again.");
                    return;
                }
                NSMutableDictionary *request = [@{@"kind":@"history_clear", @"profile":pid, @"revision":revision} mutableCopy];
                if (pending.count) {
                    request[@"launch"] = gLibraryLaunch;
                    request[@"through"] = pending.lastObject[@"sequence"];
                }
                NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
                if (QueueUIRequest(data, ^(NSDictionary *reply) {
                    BOOL show = current();
                    if (![reply[@"cleared"] boolValue] || ![revision isEqual:reply[@"revision"]]) {
                        if (show) PanelNotice(host, @"History wasn’t cleared. Review it again.");
                        return;
                    }
                    // Blood committed the deletion. Do not replay these visits
                    // on quit or remove any newer visits from another window.
                    [gHistory removeObjectsInArray:rows];
                    for (NSDictionary *op in pending) [gOps removeObjectIdenticalTo:op];
                    [gLibraryRetries removeObjectForKey:@"history"];
                    // The receipt prevents replay. Replace any older copy
                    // containing the cleared URLs as soon as the writer is free.
                    if (gPatchPath.length) {
                        gCheckpointDue = NSProcessInfo.processInfo.systemUptime;
                        CheckpointWindows(gCheckpointDue);
                    }
                    for (CrabWindowController *owner in gWindows) {
                        if (![pid isEqual:owner->_space[@"profileId"]]) continue;
                        if (owner->_chooser && owner->_chooser.mode == ChoiceAddress) DismissChooser(owner, NO);
                        if ([owner->_libraryKind isEqual:@"history"]) RefreshLibraryTable(owner);
                    }
                    if (show) PanelNotice(host, @"Browsing history cleared.");
                })) gUiMaySend = current;
            });
        }];
    });
}

// Blood has already saved a regular item. Private work belongs solely to
// its in-memory page. Changing what is on screen requires a current action.
static void SubmitWork(CrabWindowController *ui, NSWindow *host, NSDictionary *request, NSDictionary *reviewed) {
    NSString *page = [@"ps_" stringByAppendingString:ui->_activeTab ?: @""];
    BOOL private = reviewed ? [reviewed[@"isPrivate"] boolValue] : [request[@"is_private"] boolValue];
    NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    RequestForWindow(ui, host, data, ^(NSDictionary *reply, BOOL current) {
        BOOL present = current && ChosenWindow(host) && !ui->_window.miniaturized &&
            (reviewed || (host == ui->_pageThreadPanel && [ui->_pageThreadTabId isEqual:request[@"tab"]]));
        NSDictionary *item = reply[@"item"];
        NSString *error = ConversationString(reply, @"error");
        if (!private) gWorkStamp = nil;
        if (error.length || ![item isKindOfClass:NSDictionary.class] || !ConversationString(item, @"id").length ||
            private != [item[@"isPrivate"] boolValue] || (reviewed && ![reviewed[@"id"] isEqual:item[@"id"]])) {
            if (present) PanelNotice(host, error.length ? error : @"Couldn’t save your review. Read the latest work and try again.");
            return;
        }
        if (private) {
            if (!gPrivatePageSessions[page]) return;
            NSMutableArray *items = [gPrivateWork[page] mutableCopy] ?: [NSMutableArray array];
            if (reviewed) {
                NSUInteger idx = [items indexOfObject:reviewed];
                if (idx == NSNotFound) return;
                items[idx] = item;
            } else if (![[items valueForKey:@"id"] containsObject:item[@"id"]]) {
                [items addObject:item];
            }
            if (items.count > 100 || [NSJSONSerialization dataWithJSONObject:items options:0 error:nil].length > 4 * 1024 * 1024) {
                if (present) PanelNotice(host, @"The private work inbox is full.");
                return;
            }
            gPrivateWork[page] = items;
        }
        if (!reviewed && present) {
            ui->_selectedWorkId = item[@"id"];
            [host orderOut:nil];
        }
        if (current && (private || (!reviewed && present))) RefreshWorkScope(ui);
        if (!private) SyncWorkInbox(ui, NO);
    });
}

@implementation CrabWindowController
- (void)showCommands:(id)sender {
    if (!CanUseTabCommands(self)) return;
    if (self->_chooser.mode == ChoiceCommands) DismissChooser(self,YES);
    else OpenChooser(self,ChoiceCommands);
}
- (void)showTabs:(id)sender {
    if (!CanUseTabCommands(self)) return;
    if (_chooser.mode == ChoiceTabs) DismissChooser(self,YES);
    else OpenChooser(self,ChoiceTabs);
}
- (void)nextTab:(id)sender {
    NSUInteger index = TabIndex(self,_activeTab);
    ChooseTabAt(self,index == NSNotFound || index+1 >= _tabs.count ? 0 : index+1);
}
- (void)previousTab:(id)sender {
    NSUInteger index = TabIndex(self,_activeTab);
    if (_tabs.count) ChooseTabAt(self,index == NSNotFound || !index ? _tabs.count-1 : index-1);
}
- (void)selectNumberedTab:(NSMenuItem *)sender {
    if (sender.tag < 1 || sender.tag > 9 || sender.target != self || !_tabs.count) return;
    ChooseTabAt(self,sender.tag == 9 ? _tabs.count-1 : (NSUInteger)sender.tag-1);
}
- (void)focusLocation:(id)sender {
    if (!CanUseTabCommands(self)) return;
    CrabWebView *page = ActiveBrowserPage(self);
    if (sender == _resumeAddress && (_resumeAddress.hidden || !page.addressDraft)) return;
    DismissChooser(self,NO);
    if (!self->_activeTab.length) { [self newTab:nil]; return; }
    if (!_address.currentEditor && ![_window makeFirstResponder:_address]) return;
    if (page.addressDraft && !_addressEdited) {
        _address.stringValue = page.addressDraft;
        _addressEdited = YES;
        _resumeAddress.hidden = YES;
        if (sender == _resumeAddress && NSMaxRange(page.addressSelection) <= page.addressDraft.length) {
            _address.currentEditor.selectedRange = page.addressSelection;
            [_address.currentEditor scrollRangeToVisible:page.addressSelection];
            return;
        }
    }
    [_address.currentEditor selectAll:nil];
}
- (BOOL)leaveComposer {
    return !_chatInput.currentEditor || [_window makeFirstResponder:nil];
}
- (void)toggleSidebar:(id)sender {
    if (!CanUseTabCommands(self)) return;
    if (_sidebarView.hidden && _window.contentView.bounds.size.width < 1150 && ![self leaveComposer]) return;
    SetSidebarCollapsedState(self, !_sidebarView.hidden);
    [_chooser relayout];
}
- (void)toggleAgent:(id)sender {
    if (!CanUseTabCommands(self)) return;
    if (!_chatPane.hidden && ![self leaveComposer]) return;
    _agentHidden = !_chatPane.hidden;
    if (!_agentHidden) _agentFirst = YES;
    WorkspaceChanged();
    UpdateChatVisibility(self);
    [_chooser relayout];
}
- (void)actualSize:(id)sender {
    if (!self->_activeTab.length) return;
    gViews[self->_activeTab].pageZoom = 1;
    UpdateControlAvailability(self);
}
- (void)toggleMute:(id)sender {
    if (!BrowserWindowReady(self)) return;
    NSString *tid = [sender isKindOfClass:NSButton.class] ? [sender identifier] : TabForAction(self,sender);
    if (!tid.length || !TabForId(self,tid)) return;
    CrabWebView *web = (CrabWebView *)gViews[tid];
    if ([web isKindOfClass:CrabWebView.class]) ReadPlayback(tid,web.muted ? @NO : @YES);
}
- (void)printPage:(id)sender {
    WKWebView *web = LoadedWebPage(self);
    if (!web) return;
    NSPrintInfo *info = NSPrintInfo.sharedPrintInfo.copy;
    info.horizontalPagination = NSPrintingPaginationModeFit;
    NSPrintOperation *operation = [web printOperationWithPrintInfo:info];
    operation.showsPrintPanel = YES;
    operation.showsProgressPanel = YES;
    [operation runOperationModalForWindow:self->_window delegate:nil didRunSelector:NULL contextInfo:NULL];
}
- (void)exportPDF:(id)sender {
    CrabWebView *web = LoadedWebPage(self);
    if (!web) return;
    NSDictionary *source = PageSource(self,web);
    NSUInteger intent = ++self->_captureIntent;
    NSWindow *host = _window;
    InteractionCheck sameTab = TrackTab(self);
    NSSavePanel *save = NSSavePanel.savePanel;
    save.title = @"Export Page as PDF";
    save.allowedFileTypes = @[@"pdf"];
    save.nameFieldStringValue = @"Page.pdf";
    NSString *directory = SettingsString(@"downloadDir",@"");
    if (directory.isAbsolutePath) save.directoryURL = [NSURL fileURLWithPath:directory isDirectory:YES];
    save.message = ActiveProfileIncognito(self) ? @"This saves a copy of the private page on disk." : @"Save a copy of this page.";
    [save beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK) return;
        NSURL *destination = save.URL;
        AfterSheet(self, host, save, ^{
            if (!sameTab() || web != LoadedWebPage(self) || !CaptureCurrent(self,source,web,intent)) return;
            if (!destination.isFileURL) { PageError(self,web,@"Choose a folder on this Mac to save the PDF."); return; }
            PageError(self,web,nil);
            [web createPDFWithConfiguration:nil completionHandler:^(NSData *data,NSError *error) {
                // The person already confirmed this save. A different key
                // window may keep working while the same document finishes.
                if (!sameTab() || !CaptureCurrent(self,source,web,intent) || web.window != host) return;
                if (error || !data.length || !BNKWritePrivateData(destination.path,data))
                    PageError(self,web,@"Couldn’t save PDF. Try another location.");
            }];
        });
    }];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (control == _chatInput && (command == @selector(insertNewline:) || command == @selector(insertLineBreak:))) {
        if (editor.hasMarkedText || editor != control.currentEditor) return NO;
        if (command == @selector(insertLineBreak:) || (NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift))
            [editor insertNewlineIgnoringFieldEditor:nil];
        else [self chatSend:control];
        return YES;
    }
    if (control == self->_address) {
        if (editor.hasMarkedText || editor != control.currentEditor || !ChosenWindow(_window)) return NO;
        if (self->_chooser && [self->_chooser handle:command]) return YES;
        if (command == @selector(insertNewline:)) {
            [self navigate:control];
            return YES;
        }
        if (command == @selector(cancelOperation:)) {
            DiscardAddressEdit(self);
            [self->_window makeFirstResponder:self->_activeTab.length ? gViews[self->_activeTab] : nil];
            return YES;
        }
    }
    if (control == self->_findField) {
        if (editor.hasMarkedText || editor != control.currentEditor || _findBar.hidden || !BrowserWindowReady(self)) return NO;
        if (command == @selector(cancelOperation:)) { [self closeFind:control]; return YES; }
        if (command == @selector(insertNewline:) || command == @selector(insertLineBreak:)) {
            [self performFind:(NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift) != 0];
            return YES;
        }
    }
    return NO;
}
- (void)showSetup:(id)sender {
    [self->_agentPanel orderOut:nil];
    if (!self->_setupPanel) self->_setupPanel = [[CrabAgentSetup alloc] initForWindow:self];
    [self->_setupPanel refresh];
    ShowWithoutActivation(self->_setupPanel);
}
- (void)shareSelection:(id)sender { ShareSelection(self, sender); }
- (void)snip:(id)sender { BeginSnip(self); }
- (void)retakeSnip:(NSButton *)sender {
    if (!BrowserWindowReady(self) || ComposingText(_window) || !_activeTab || sender.window != _window ||
        !_snipButton.enabled || !gClipDrafts[_activeTab].snip || sender.cell.representedObject != gClipDrafts[_activeTab]) return;
    BeginSnip(self);
}
- (void)reviewClips:(id)sender {
    if ([sender isKindOfClass:NSButton.class] && (!_activeTab || [(NSButton *)sender window] != _window ||
        [(NSButton *)sender cell].representedObject != gClipDrafts[_activeTab])) return;
    ReviewClips(self);
}
- (void)removeClips:(NSButton *)sender {
    if (!BrowserWindowReady(self) || ComposingText(_window) || !_activeTab || sender.window != _window) return;
    CrabClipDraft *draft = gClipDrafts[_activeTab];
    if (!draft || sender.cell.representedObject != draft) return;
    if (!draft.note.length || [draft.composerNote isEqual:_chatInput.stringValue] || (!draft.snip && !draft.items.count)) { DiscardClips(_activeTab); return; }
    draft.snip = nil;
    [draft.items removeAllObjects];
    ClipsChanged(_activeTab);
}
- (void)keepAgentTab:(id)sender {
    if (gLocked || gClosed || _retired || !NSApp.active || _window.miniaturized || _window.attachedSheet) return;
    if (_agentPanel.keyWindow) {
        [_agentPanel orderOut:nil];
        ShowWithoutActivation(_window);
    }
    if (!BrowserWindowReady(self)) return;
    RequestAgentTabs(self, @{@"kind":@"agent_tabs"});
}
- (void)showAgents:(id)sender {
    if (sender == self->_agentButton && self->_approvalRows.count) { ShowNextApproval(self, sender); return; }
    OpenAgentPanel(self);
}
- (void)changeAgent:(id)sender { UpdateAgentGrant(self); }
- (void)showLatestActivity:(id)sender {
    if (_retired || !ChosenWindow(_agentPanel) || _latestActivity.hidden) return;
    _agentFeed.selectedRange = NSMakeRange(0,0);
    [_agentFeed scrollPoint:NSZeroPoint];
    RefreshCooperation();
    RefreshAgentMode(self);
}
- (void)reviewQuestion:(id)sender {
    if (_questionSheet || !BrowserWindowReady(self) || ComposingText(_window)) return;
    NSDictionary *event = _chatPromptEvent;
    RefreshCooperation();
    RefreshChatPane(self);
    if (!event || ![event isEqual:_chatPromptEvent] || !PromptControlCurrent(event)) {
        PanelNotice(_window, @"That question has closed.");
        return;
    }
    InteractionCheck sameTab = TrackTab(self);
    BOOL permission = [event[@"kind"] isEqual:@"permission"];
    NSAlert *sheet = [NSAlert new];
    sheet.messageText = permission ? [NSString stringWithFormat:@"Allow %@ for this session?", ConversationString(event, @"capability")] : @"Answer this agent?";
    sheet.informativeText = [NSString stringWithFormat:@"Session: %@\n%@", ConversationString(event, @"sessionID"),
        permission ? @"Browser actions may still require review. Message from the agent:" : @"Message from the agent:"];
    NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 360, permission ? 112 : 150)];
    NSScrollView *scroll = [NSTextView scrollableTextView];
    scroll.frame = NSMakeRect(0, permission ? 0 : 38, 360, 112);
    scroll.hasVerticalScroller = YES;
    NSTextView *message = scroll.documentView;
    message.editable = NO;
    message.accessibilityLabel = @"Agent message";
    message.string = QuestionText(event);
    [box addSubview:scroll];
    NSString *tab = _activeTab, *qid = _chatPendingPrompt;
    NSUInteger intent = _captureIntent;
    NSString *original = !permission && [gDraftQuestions[tab] isEqual:qid] ? _chatInput.stringValue.copy : nil;
    NSTextField *field = nil;
    if (!permission) {
        field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 360, 26)];
        field.placeholderString = field.accessibilityLabel = @"Your answer";
        field.stringValue = _questionDraft ?: original ?: @"";
        [box addSubview:field];
    }
    sheet.accessoryView = box;
    NSButton *send = [sheet addButtonWithTitle:permission ? @"Approve" : @"Send Answer"];
    [sheet addButtonWithTitle:permission ? @"Decline" : @"Dismiss Question"];
    NSButton *cancel = [sheet addButtonWithTitle:permission ? @"Cancel" : @"Later"];
    cancel.keyEquivalent = @"\e";
    // An incidental Return must never grant a capability.
    if (permission) { send.keyEquivalent = @""; sheet.window.initialFirstResponder = cancel; }
    else sheet.window.initialFirstResponder = field;
    _questionSheet = sheet;
    [sheet beginSheetModalForWindow:_window completionHandler:^(NSModalResponse choice) {
        self->_questionSheet = nil;
        if (![event isEqual:self->_chatPromptEvent]) return;
        if (choice < NSAlertFirstButtonReturn || choice > NSAlertThirdButtonReturn || ComposingText(sheet.window)) return;
        if (field) self->_questionDraft = field.stringValue;
        if (!permission && choice == NSAlertThirdButtonReturn) return;
        NSString *text = permission ? @[@"Approve", @"Decline", @"Cancel"][choice - NSAlertFirstButtonReturn] :
            choice == NSAlertSecondButtonReturn ? nil : [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        AfterSheet(self, self->_window, sheet.window, ^{
            if (!sameTab() || !BrowserWindowReady(self) || ComposingText(self->_window)) return;
            if (!DeliverPrompt(self, event, text)) return;
            // The sheet can send an independent answer. Consume only the
            // unchanged composer text that was actually delivered.
            if (original.length && intent == self->_captureIntent && [original isEqual:text] &&
                [gDraftQuestions[tab] isEqual:qid] && [original isEqual:gChatDrafts[tab]] &&
                [original isEqual:self->_chatInput.stringValue] && ![(NSTextView *)self->_chatInput.currentEditor hasMarkedText]) {
                ClearSentDraft(self,tab);
                UpdateChatAction(self);
            }
        });
    }];
}
- (void)reviewAgent:(id)sender { ShowNextApproval(self, sender); }
- (void)pauseAgents:(id)sender {
    // Pause inside an approval is a one-way stop, even if another
    // window has already paused access while the sheet was open.
    BOOL reviewing = _approvalSheet && !_retired && !_window.miniaturized &&
        [sender isKindOfClass:NSButton.class] && [sender window] == _approvalSheet.window &&
        ChosenWindow(_approvalSheet.window);
    NSWindow *host = reviewing ? _approvalSheet.window : AgentControlHost(self, sender);
    if (!host) return;
    BOOL pause = reviewing || ![gCooperation[@"agentsPaused"] boolValue];
    if (!SetAgentControl(pause, NO)) PanelNotice(host, @"Agent access could not be changed. Try again.");
    RefreshAgentMode(self);
}
- (void)endAgents:(id)sender {
    NSWindow *host = AgentControlHost(self, sender);
    if (!host) return;
    NSNumber *epoch = ConversationNumber(gCooperation, @"agentEpoch");
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"End all agent sessions?";
    alert.informativeText = @"This cancels pending approvals and stops access to shared tabs. Your pages stay open. Agents will need to launch a new connection.";
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"End Sessions"].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse choice) {
        if (choice != NSAlertSecondButtonReturn) return;
        AfterSheet(self, host, alert.window, ^{
            // A lock or another window can already have ended this launch.
            if (![epoch isEqual:ConversationNumber(gCooperation, @"agentEpoch")]) return;
            if (!SetAgentControl(NO, YES)) PanelNotice(host, @"Could not end the sessions. Try again.");
            RefreshAgentMode(self);
        });
    }];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    if (tableView == self->_libraryTable) return (NSInteger)self->_libraryRows.count;
    return (NSInteger)self->_tabs.count;
}
- (NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row {
    if (tableView == self->_libraryTable) return [[NSTableRowView alloc] initWithFrame:NSZeroRect];
    return [[CrabTabRowView alloc] initWithFrame:NSZeroRect];
}
- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    if (tableView == self->_libraryTable) {
        NSTableCellView *cell = [tableView makeViewWithIdentifier:@"CrabLibraryCell" owner:self];
        if (!cell) {
            cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 580, 30)];
            cell.identifier = @"CrabLibraryCell";
            NSTextField *field = [NSTextField labelWithString:@""];
            field.translatesAutoresizingMaskIntoConstraints = NO;
            field.lineBreakMode = NSLineBreakByTruncatingTail;
            field.maximumNumberOfLines = 1;
            field.font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
            field.textColor = NSColor.labelColor;
            [cell addSubview:field];
            cell.textField = field;
            [NSLayoutConstraint activateConstraints:@[
                [field.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:8],
                [field.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-8],
                [field.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            ]];
        }
        if (row >= 0 && (NSUInteger)row < self->_libraryRows.count) {
            NSDictionary *item = self->_libraryRows[(NSUInteger)row];
            NSString *label = @"";
            if ([self->_libraryKind isEqual:@"history"]) {
                label = [NSString stringWithFormat:@"%@ — %@", item[@"title"] ?: item[@"url"] ?: @"", FormatWhen(item[@"visitedAt"])];
            } else if ([self->_libraryKind isEqual:@"bookmarks"]) {
                label = [NSString stringWithFormat:@"%@ — %@", item[@"title"] ?: item[@"url"] ?: @"", item[@"url"] ?: @""];
            } else if ([self->_libraryKind isEqual:@"saved"]) {
                NSString *title = ConversationString(item, @"title");
                if (!title.length) title = ConversationString(item, @"url");
                if (!title.length) title = @"Saved conversation";
                label = [NSString stringWithFormat:@"%@ — Saved %@", title, FormatWhen(item[@"updatedAt"] ?: item[@"savedAt"])];
                NSString *draft = ConversationString(item, @"draft");
                if (draft.length) label = [NSString stringWithFormat:@"%@ · Draft: %@", label, TruncateText(draft, 60)];
            } else if ([self->_libraryKind isEqual:@"work"]) {
                label = [NSString stringWithFormat:@"%@%@  ·  %@", [item[@"isPrivate"] boolValue] ? @"Private · " : @"",
                    WorkStatus(item), ConversationString(item, @"title")];
            } else {
                label = DownloadSummary(item);
            }
            cell.textField.stringValue = label;
        } else {
            cell.textField.stringValue = @"";
        }
        return cell;
    }
    CrabTabCellView *cell = [tableView makeViewWithIdentifier:@"CrabTabCell" owner:self];
    if (!cell) {
        cell = [[CrabTabCellView alloc] initWithFrame:NSMakeRect(0, 0, 250, 36)];
        cell.identifier = @"CrabTabCell";
        NSTextField *field = [NSTextField labelWithString:@""];
        field.translatesAutoresizingMaskIntoConstraints = NO;
        field.lineBreakMode = NSLineBreakByTruncatingTail;
        field.maximumNumberOfLines = 1;
        field.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        field.textColor = NSColor.labelColor;
        [cell addSubview:field];
        cell.textField = field;
        NSTextField *badge = [NSTextField labelWithString:@""];
        badge.translatesAutoresizingMaskIntoConstraints = NO;
        badge.font = [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold];
        badge.textColor = NSColor.systemBlueColor;
        badge.alignment = NSTextAlignmentRight;
        badge.lineBreakMode = NSLineBreakByTruncatingTail;
        [cell addSubview:badge];
        cell.coopBadge = badge;
        NSButton *speaker = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleMute:)];
        speaker.imagePosition = NSImageOnly;
        speaker.bordered = NO;
        speaker.translatesAutoresizingMaskIntoConstraints = NO;
        cell.speaker = speaker;
        cell.speakerWidth = [speaker.widthAnchor constraintEqualToConstant:0];
        [cell addSubview:speaker];
        [field setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [badge setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:16],
            [field.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-10],
            [field.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            cell.speakerWidth,
            [speaker.heightAnchor constraintEqualToConstant:30],
            [speaker.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            [speaker.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-8],
            [badge.trailingAnchor constraintEqualToAnchor:speaker.leadingAnchor constant:-2],
            [badge.widthAnchor constraintLessThanOrEqualToConstant:108],
            [badge.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            [badge.leadingAnchor constraintGreaterThanOrEqualToAnchor:field.trailingAnchor constant:8],
        ]];
    }
    if (row >= 0 && (NSUInteger)row < self->_tabs.count) {
        NSDictionary *tab = self->_tabs[row];
        NSString *title = tab[@"title"] ?: @"New Tab";
        NSString *liveTitle = WebTitle(gViews[tab[@"id"]], nil);
        if (liveTitle.length && ![tab[@"renamed"] boolValue]) title = liveTitle;
        if (!title.length) title = tab[@"url"] ?: @"New Tab";
        if ([tab[@"pinned"] boolValue]) title = [@"★  " stringByAppendingString:title];
        if (BNKPageRequests(tab[@"id"]).count) title = [@"●  " stringByAppendingString:title];
        NSUInteger unread = UnreadCountForTab(tab[@"id"]);
        if (unread > 0) title = [title stringByAppendingFormat:@"  • %lu", (unsigned long)unread];
        cell.textField.stringValue = title;
        CrabWebView *web = (CrabWebView *)gViews[tab[@"id"]];
        BOOL audio = [web isKindOfClass:CrabWebView.class] && (web.muted || [web.playback isEqual:@"playing"]);
        cell.speaker.hidden = !audio;
        cell.speakerWidth.constant = audio ? 30 : 0;
        if (audio) {
            cell.speaker.identifier = tab[@"id"];
            cell.speaker.image = SymbolImage(web.muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill", @"", 13, NSFontWeightMedium, NSColor.labelColor);
            cell.speaker.toolTip = MediaCommand(web);
            cell.speaker.accessibilityLabel = [NSString stringWithFormat:@"%@ — %@", MediaCommand(web), title];
        }
        NSString *badgeText = CooperationBadgeForTab(tab[@"id"]);
        cell.coopBadge.stringValue = badgeText;
        cell.coopBadge.hidden = (badgeText.length == 0);
        BOOL attention = badgeText.length && ![badgeText hasPrefix:@"Shared"];
        cell.coopBadge.tag = attention ? 1 : 0;
        [cell setBackgroundStyle:cell.backgroundStyle];
        NSString *detail = CooperationDetailForTab(tab[@"id"]);
        cell.coopBadge.toolTip = detail;
        cell.coopBadge.accessibilityLabel = detail;
        cell.toolTip = detail.length ? [NSString stringWithFormat:@"%@\n%@", title, detail] : title;
    } else {
        cell.textField.stringValue = @"";
        cell.coopBadge.stringValue = @"";
        cell.coopBadge.hidden = YES;
        cell.speaker.hidden = YES;
        cell.toolTip = @"";
    }
    return cell;
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu == gPauseMenu.menu && !_trackingAgentMenu) {
        RefreshCooperation();
        UpdateSharingCommands(self);
    }
    // A repeat update during tracking must keep the exact row and grant
    // that were shown, even if the sidebar has since been reordered.
    if (menu == _tabMenu && !_trackingTabMenu) {
        NSInteger row = _table.clickedRow;
        NSDictionary *tab = row >= 0 && row < (NSInteger)_tabs.count ? _tabs[row] : nil;
        // Keyboard invocation has a selection but no clicked row. A click
        // below the last row must never offer to close the selected page.
        NSEventType event = NSApp.currentEvent.type;
        if (row == -1 && event != NSEventTypeRightMouseDown && event != NSEventTypeLeftMouseDown)
            tab = TabForId(self,_activeTab);
        _menuTab = tab;
        _menuIntent = _captureIntent;
        NSString *tid = tab[@"id"];
        BOOL selected = [tid isEqual:_activeTab];
        BOOL split = _activeTab.length && (selected || (tid && ![_paneItems.allValues containsObject:tid]));
        BOOL ready = tid.length && BrowserWindowReady(self) && !ComposingText(_window);
        BOOL pinned = [tab[@"pinned"] boolValue];
        RefreshCooperation();
        NSDictionary *share = tid ? ShareInRoot(gCooperation,tid) : nil;
        BOOL paused = [gCooperation[@"paused"] boolValue];
        BOOL taken = [share[@"takenOver"] boolValue];
        CrabWebView *page = selected ? ShareablePage(self) : nil;
        NSArray *writers = page ? TabWriters() : @[];
        for (NSMenuItem *item in menu.itemArray) {
            if (item.separatorItem) {
                if (item.tag == 901) item.hidden = !split;
                continue;
            }
            item.enabled = ready;
            if (item.action == @selector(showTab:)) {
                item.hidden = selected;
            } else if (item.action == @selector(showPageThread:) || item.action == @selector(shareActivePageWithChat:)) {
                item.hidden = !selected;
            } else if (item.action == @selector(splitRight:) || item.action == @selector(splitDown:)) {
                item.hidden = !split;
                BOOL right = item.action == @selector(splitRight:);
                item.title = selected ? (right ? @"Split Right" : @"Split Down") :
                    (right ? @"Show Tab on Right" : @"Show Tab Below");
            } else if (item.action == @selector(toggleMute:)) {
                CrabWebView *web = tid ? (id)gViews[tid] : nil;
                item.title = MediaCommand(web);
                item.enabled = ready && web && !web.changingPlayback;
            } else if (item.action == @selector(togglePinTab:)) {
                item.title = pinned ? @"Unpin Tab" : @"Pin Tab";
            } else if (item.tag == 900) {
                item.hidden = !share;
                item.title = share ? [NSString stringWithFormat:@"%@ · Website actions may continue", CooperationBadgeForTab(tid)] : @"";
                item.toolTip = share ? CooperationDetailForTab(tid) : nil;
                item.enabled = NO;
            } else if (item.action == @selector(shareTabWithAgent:)) {
                item.hidden = !selected;
                item.enabled = ready && writers.count > 0;
                item.title = share ? @"Share with Another Session…" : @"Share with Agent Session…";
            } else if (item.action == @selector(takeOverTab:)) {
                item.hidden = !share || taken;
                item.toolTip = item.accessibilityHelp = [@"Block agent access to this tab. " stringByAppendingString:SiteEffectWarning];
                item.representedObject = TabControlRequest(@"takeover",share);
            } else if (item.action == @selector(stopSharingTab:)) {
                item.hidden = !share;
                item.toolTip = item.accessibilityHelp = [@"End this tab’s share. Access requires a new share. " stringByAppendingString:SiteEffectWarning];
                item.representedObject = TabControlRequest(@"stop",share);
            } else if (item.action == @selector(handbackTabWithNote:)) {
                item.hidden = !selected || !share;
                item.enabled = ready && share && [[writers valueForKey:@"id"] containsObject:share[@"sessionID"]] &&
                    [WebOrigin(page.URL) isEqual:share[@"origin"]];
            } else if (item.action == @selector(togglePauseAgentShares:)) {
                item.title = paused ? @"Resume Agent Sharing" : @"Pause Agent Sharing";
                item.toolTip = item.accessibilityHelp = paused ? @"Restore sharing on eligible tabs. Tabs you took over stay under your control." : gPauseSharing.accessibilityHelp;
                item.representedObject = TabControlRequest(paused ? @"resume" : @"pause",nil);
                item.hidden = !paused && ![gCooperation[@"shares"] count];
            }
        }
        UpdateMoveMenu(self,ready ? tid : nil);
    }
}
- (void)menuWillOpen:(NSMenu *)menu {
    if (menu == gPauseMenu.menu) _trackingAgentMenu = YES;
    if (menu == _tabMenu) _trackingTabMenu = YES;
    if (menu == self->_profilePopup.menu) {
        self->_updating = YES;
        [self->_table deselectAll:nil];
        self->_updating = NO;
    }
}
- (void)menuDidClose:(NSMenu *)menu {
    if (menu == gPauseMenu.menu) _trackingAgentMenu = NO;
    // AppKit can dispatch the chosen action after closing its menu.
    if (menu == _tabMenu) _trackingTabMenu = NO;
    if (menu == self->_profilePopup.menu) SyncTabSelection(self,NO);
}
- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (notification.object == self->_libraryTable) {
        UpdateLibraryButtons(self);
        return;
    }
    if (self->_updating) return;
    NSInteger row = self->_table.selectedRow;
    if (row >= 0 && (NSUInteger)row < self->_tabs.count) {
        SelectTab(self, self->_tabs[row][@"id"]);
    }
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)tableView pasteboardWriterForRow:(NSInteger)row {
    if (tableView != self->_table) return nil;
    if (row < 0 || (NSUInteger)row >= self->_tabs.count) return nil;
    NSPasteboardItem *item = [NSPasteboardItem new];
    NSString *tid = self->_tabs[row][@"id"];
    if (!tid.length) return nil;
    [item setString:tid forType:CrabTabType];
    return item;
}
- (void)tableView:(NSTableView *)tableView draggingSession:(NSDraggingSession *)session willBeginAtPoint:(NSPoint)screenPoint forRowIndexes:(NSIndexSet *)rows {
    gDraggingTab = tableView == self->_table;
    if (gDraggingTab) session.animatesToStartingPositionsOnCancelOrFail = NO;
}
- (NSDragOperation)tableView:(NSTableView *)tableView validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)dropOperation {
    NSString *tid = [info.draggingPasteboard stringForType:CrabTabType];
    CrabWindowController *from = ControllerForTab(tid);
    if (!from || info.draggingSource != from->_table || tableView != self->_table ||
        (from != self && !CanMoveBrowserTab(from, tid, self))) return NSDragOperationNone;
    [tableView setDropRow:row dropOperation:NSTableViewDropAbove];
    return NSDragOperationMove;
}
- (BOOL)tableView:(NSTableView *)tableView acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)dropOperation {
    gDraggingTab = NO;
    NSString *tid = [info.draggingPasteboard stringForType:CrabTabType];
    if (!tid.length) return NO;
    CrabWindowController *source = ControllerForTab(tid);
    if (!source || info.draggingSource != source->_table || tableView != self->_table) return NO;
    if (source != self) return MoveBrowserTab(source, tid, self, nil, row);
    NSInteger from = TabIndex(self,tid);
    if (from == NSNotFound) return NO;
    ReorderTab(self,from,row > from ? row-1 : row);
    return YES;
}
- (void)tableView:(NSTableView *)tableView draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    gDraggingTab = NO;
    // When a drop misses every window AppKit may still consider mouseExited
    // the current event. Escape cancels while the primary button is down.
    if (operation != NSDragOperationNone || (NSEvent.pressedMouseButtons & 1) ||
        (NSApp.currentEvent.type == NSEventTypeKeyDown && NSApp.currentEvent.keyCode == 53)) return;
    for (NSWindow *window in NSApp.windows) if (window.visible && NSPointInRect(screenPoint, window.frame)) return;
    NSString *tid = [session.draggingPasteboard stringForType:CrabTabType];
    if (tid.length && tableView == self->_table) {
        CrabWindowController *next = NewBrowserWindow(self, tid, nil);
        if (next) {
            NSRect frame = next->_window.frame;
            frame.origin = NSMakePoint(screenPoint.x - 110, screenPoint.y - NSHeight(frame) + 20);
            [next->_window setFrame:[next->_window constrainFrameRect:frame toScreen:nil] display:YES];
        }
    }
}
- (void)windowDidBecomeMain:(NSNotification *)note { BindWindowCommands(self); }
- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (sender != self->_window) return YES;
    if (sender.attachedSheet) return NO;
    if (ReviewClosingWork(self,nil,NO,^{
        if (gWindows.count > 1 || FinishQuit()) [sender close];
    })) return NO;
    return gWindows.count > 1 || FinishQuit();
}
- (void)windowWillClose:(NSNotification *)note {
    if (note.object == self->_window && !self->_retired && !gClosed) RetireWindow(self);
}
- (void)closeWindow:(id)sender { if (!sender || CanUseTabCommands(self)) [_window performClose:sender]; }
- (void)newWindow:(id)sender { if (CanUseTabCommands(self)) NewBrowserWindow(self, nil, nil); }
- (void)reopenWindow:(id)sender { if (CanUseTabCommands(self)) ReopenBrowserWindow(); }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(lockBrowser:)) return !_retired && !gLocked;
    // Leave keyboard shortcuts such as ⇧⌘G to the frontmost system sheet.
    if (self->_retired || self->_window.attachedSheet) return NO;
    SEL action = item.action;
    WKWebView *web = self->_activeTab.length ? gViews[self->_activeTab] : nil;
    if (action == @selector(toggleOtherPanes:)) {
        item.title = _otherPanesHidden ? @"Restore Layout" : @"Hide Other Panes";
        return _paneViews.count > 1 && CanUseTabCommands(self);
    }
    if (action == @selector(toggleSidebar:) || action == @selector(toggleAgent:)) return CanUseTabCommands(self);
    if (action == @selector(showCommands:) || action == @selector(showTabs:) ||
        action == @selector(focusLocation:) || action == @selector(newTab:) ||
        action == @selector(newWindow:) || action == @selector(closeWindow:)) return CanUseTabCommands(self);
    if (action == @selector(nextTab:) || action == @selector(previousTab:))
        return _tabs.count > (_activeTab.length ? 1u : 0u) && CanUseTabCommands(self);
    if (action == @selector(selectNumberedTab:))
        return _tabs.count && (item.tag == 9 || (NSUInteger)item.tag <= _tabs.count) && CanUseTabCommands(self);
    if (action == @selector(splitRight:) || action == @selector(splitDown:) || action == @selector(closeTab:))
        return _activeTab.length && CanUseTabCommands(self);
    if (action == @selector(keepAgentTab:)) return !ActiveProfileIncognito(self);
    if (action == @selector(openSiteExternally:)) return SiteHome(self) != nil;
    if (action == @selector(printPage:) || action == @selector(exportPDF:))
        return LoadedWebPage(self) != nil;
    if (action == @selector(back:) || action == @selector(forward:) || action == @selector(stop:) ||
        action == @selector(reload:) || action == @selector(reloadFromOrigin:))
        return ChosenWindow(_window) && NavigationAvailable(self,action);
    if (action == @selector(toggleMute:)) {
        CrabWebView *view = (CrabWebView *)web;
        item.title = MediaCommand(view);
        return view && !view.changingPlayback;
    }
    if (action == @selector(handoff:)) return web && RegularProfile(self) && WebOrigin(web.URL).length;
    if (action == @selector(toggleBookmark:)) {
        item.title = ProfileHasBookmark(CommittedAddress(web),self->_space[@"profileId"]) ? @"Remove Bookmark" : @"Bookmark This Page";
        return self->_bookmarkButton.enabled;
    }
    if (action == @selector(togglePinTab:)) {
        item.title = web && [TabForId(self,self->_activeTab)[@"pinned"] boolValue] ? @"Unpin Tab" : @"Pin Tab";
        return web != nil;
    }
    if (action == @selector(showPageRequests:)) return self->_pageRequests.count && CanReviewPageRequest(self);
    if (action == @selector(zoomIn:)) return web && web.pageZoom < 3.99;
    if (action == @selector(zoomOut:)) return web && web.pageZoom > 0.26;
    if (action == @selector(showFind:) || action == @selector(findNext:) || action == @selector(findPrevious:))
        return web && web.window == _window && ChosenWindow(_window) && !ComposingText(_window);
    if (action == @selector(actualSize:) || action == @selector(renameTab:)) return web != nil;
    if (item.action == @selector(reviewClips:)) return self->_activeTab && gClipDrafts[self->_activeTab] && !self->_markup && !self->_window.attachedSheet;
    if (item.action == @selector(snip:)) return self->_snipButton.enabled && !self->_window.attachedSheet;
    if (item.action == @selector(shareSelection:)) return self->_activeTab.length && !self->_markup && !self->_window.attachedSheet;
    if (action == @selector(reopenWindow:)) return gReopenWindows.count && CanUseTabCommands(self);
    if (action == @selector(reopenTab:)) return [_space[@"recentlyClosed"] count] && !ActiveProfileIncognito(self) && CanUseTabCommands(self);
    return YES;
}
- (void)moveTabToWindow:(NSMenuItem *)sender {
    NSString *tid = TabForAction(self,_moveToWindow);
    if (!tid.length || sender.menu != _moveToWindow.submenu) return;
    NSString *wid = sender.representedObject;
    if (!wid.length) { NewBrowserWindow(self,tid,nil); return; }
    if (!MoveBrowserTab(self, tid, WindowWithID(wid), nil, -1))
        PanelNotice(_window, @"This tab can’t be moved to that window.");
}
- (void)windowDidResignKey:(NSNotification *)note {
    if (note.object != self->_window) return;
    _menuTab = nil;
    ++gInputRevision;
    // Hide suggestions without cancelling an address edit. A typed search
    // owns its own editor; removing it here also ends IME composition.
    if (_chooser.mode == ChoiceAddress || !_chooser.ownsFocus || !EditingText(_window)) DismissChooser(self,NO);
    CrabWebView *web = self->_activeTab ? (CrabWebView *)gViews[self->_activeTab] : nil;
    [web clearLinkInput];
}
- (void)windowDidEndSheet:(NSNotification *)note {
    if (note.object != self->_window) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_retired && NSApp.active && !NSApp.keyWindow && !self->_window.attachedSheet &&
            !gLocked && FrontWindow()==self && self->_window.visible) [self->_window makeKeyWindow];
    });
}
- (void)windowDidMove:(NSNotification *)note { WorkspaceChanged(); }
- (void)windowDidResize:(NSNotification *)note {
    WorkspaceChanged();
    UpdateChatVisibility(self);
    [self->_chooser relayout];
}
- (void)back:(id)sender { NavigatePage(self,_cmd); }
- (void)forward:(id)sender { NavigatePage(self,_cmd); }
- (void)reload:(id)sender { NavigatePage(self,_cmd); }
- (void)reloadFromOrigin:(id)sender { NavigatePage(self,_cmd); }
- (void)stop:(id)sender { NavigatePage(self,_cmd); }
- (void)zoomOut:(id)sender {
    WKWebView *web = self->_activeTab ? gViews[self->_activeTab] : nil;
    if (web) web.pageZoom = MAX(0.25, web.pageZoom / 1.2);
    UpdateControlAvailability(self);
}
- (void)zoomIn:(id)sender {
    WKWebView *web = self->_activeTab ? gViews[self->_activeTab] : nil;
    if (web) web.pageZoom = MIN(4.0, web.pageZoom * 1.2);
    UpdateControlAvailability(self);
}
- (void)navigate:(id)sender {
    if (_retired || !ChosenWindow(_window) || ComposingText(_window)) return;
    DismissChooser(self,NO);
    if (gUiRequest) { PanelNotice(_window, @"Another browser update is in progress. Try again."); return; }
    ResolveNavigation(self,_address.stringValue,YES);
}
- (void)openAddress:(NSURL *)url {
    CrabWebView *web = ActiveBrowserPage(self);
    if (!web || !url) return;
    ReviewPageEdits(self,_cmd,^{
        DiscardAddressEdit(self);
        BNKCancelPageRequests(self->_activeTab);
        if (BrowserWindowReady(self)) [self->_window makeFirstResponder:web];
        self->_address.stringValue = [url.absoluteString isEqual:@"about:blank"] ? @"" : url.absoluteString;
        [web loadRequest:[NSURLRequest requestWithURL:url]];
        UpdateNavigationBanner(self);
        UpdateControlAvailability(self);
    });
}
- (void)newTab:(id)sender { if (!sender || CanUseTabCommands(self)) NewBrowserTab(self,nil,NO); }
- (void)showTab:(id)sender { ChooseTabAt(self,TabIndex(self,TabForAction(self,sender))); }
- (void)closeTab:(id)sender {
    CloseBrowserTab(self,TabForAction(self,sender));
}
- (void)reopenTab:(id)sender {
    if (sender && !CanUseTabCommands(self)) return;
    NSMutableArray *closed = self->_space[@"recentlyClosed"];
    if (!closed.count || self->_window.attachedSheet || ActiveProfileIncognito(self)) return;
    NSMutableDictionary *tab = closed.lastObject;
    [closed removeLastObject];
    [self->_tabs addObject:tab];
    [self->_table reloadData];
    SelectTab(self, tab[@"id"]);
    FocusSelectedPage(self);
}
- (void)renameTab:(id)sender {
    if (!BrowserWindowReady(self)) return;
    NSString *tid = TabForAction(self,sender);
    NSMutableDictionary *tab = (id)TabForId(self, tid);
    if (!tab) return;
    WKWebView *web = gViews[tid];
    NSNumber *version = gTabDocumentVersions[tid] ?: @0;
    NSString *address = web.URL.absoluteString ?: tab[@"url"] ?: @"";
    NSString *title = tab[@"title"] ?: @"";
    NameSheet(self, TabName, title, ^(NSString *name) {
        if (tab != TabForId(self,tid) || ![title isEqual:tab[@"title"] ?: @""] || web != gViews[tid] ||
            ![version isEqual:gTabDocumentVersions[tid] ?: @0] ||
            ![address isEqual:web.URL.absoluteString ?: tab[@"url"] ?: @""]) return;
        tab[@"title"] = name;
        tab[@"renamed"] = @YES;
        AppendOp(@{@"kind":@"tab_title", @"tab_id":tid, @"title":name});
        [self->_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:[self->_tabs indexOfObjectIdenticalTo:tab]]
            columnIndexes:[NSIndexSet indexSetWithIndex:0]];
        if ([self->_activeTab isEqual:tid]) UpdateWindowTitle(self);
    });
}
- (void)togglePinTab:(id)sender {
    NSString *tid = TabForAction(self,sender);
    NSMutableDictionary *tab = (id)TabForId(self,tid);
    if (!tab) return;
    BOOL pinned = ![tab[@"pinned"] boolValue];
    tab[@"pinned"] = @(pinned);
    AppendOp(@{@"kind": @"tab_pin", @"tab_id":tid, @"pinned": @(pinned)});
    [self->_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:TabIndex(self,tid)]
        columnIndexes:[NSIndexSet indexSetWithIndex:0]];
}
- (void)toggleBookmark:(id)sender {
    if (!BrowserWindowReady(self) || !self->_activeTab.length) return;
    WKWebView *web = gViews[self->_activeTab];
    NSString *url = web.URL.absoluteString;
    if (web.window != _window || web.loading || !CanSaveWebURL(url)) return;
    NSDictionary *tab = TabForId(self, self->_activeTab);
    NSString *title = WebTitle(web, tab[@"title"] ?: url);
    NSString *pid = self->_space[@"profileId"] ?: @"";
    NSDictionary *existing = nil;
    for (NSDictionary *row in gBookmarks) {
        if ([row[@"url"] isEqual:url] && [RowProfileId(row) isEqual:pid]) { existing = row; break; }
    }
    if (existing) {
        LibraryRemoveRow(self,existing,@"bookmarks");
    } else {
        NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
        NSMutableDictionary *row = [@{@"id": UniqueUIId(@"b"), @"url": url, @"title": title, @"createdAt": now, @"profileID": @{@"rawValue": pid}} mutableCopy];
        [gBookmarks insertObject:row atIndex:0];
        AppendOp(@{@"kind": @"bookmark_add", @"url": url, @"title": title, @"profile_id": pid, @"at": now});
        RefreshProfileLibrary(pid,@"bookmarks");
    }
}
- (void)buildLibraryPanel {
    if (!self->_libraryPanel) {
        self->_libraryPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 640, 460)
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
            backing:NSBackingStoreBuffered defer:NO];
        self->_libraryPanel.title = @"Library";
        self->_libraryPanel.releasedWhenClosed = NO;
        self->_libraryPanel.minSize = NSMakeSize(610, 380);
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 640, 460)];
        self->_libraryPanel.contentView = root;
        self->_libraryTabs = [NSSegmentedControl segmentedControlWithLabels:@[@"History", @"Bookmarks", @"Downloads", @"Work", @"Saved"]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(libraryKindChanged:)];
        self->_libraryTabs.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:self->_libraryTabs];
        self->_librarySearch = [[NSSearchField alloc] initWithFrame:NSZeroRect];
        self->_librarySearch.placeholderString = @"Search";
        self->_librarySearch.translatesAutoresizingMaskIntoConstraints = NO;
        self->_librarySearch.target = self;
        self->_librarySearch.action = @selector(librarySearchChanged:);
        [root addSubview:self->_librarySearch];
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.borderType = NSBezelBorder;
        self->_libraryTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"library"];
        col.width = 580;
        col.resizingMask = NSTableColumnAutoresizingMask;
        [self->_libraryTable addTableColumn:col];
        self->_libraryTable.headerView = nil;
        self->_libraryTable.accessibilityLabel = @"Library results";
        self->_libraryTable.rowHeight = 30;
        self->_libraryTable.dataSource = self;
        self->_libraryTable.delegate = self;
        self->_libraryTable.target = self;
        self->_libraryTable.doubleAction = @selector(libraryOpenSelected:);
        scroll.documentView = self->_libraryTable;
        [root addSubview:scroll];
        self->_libraryNotice = [NSTextField wrappingLabelWithString:@""];
        self->_libraryNotice.textColor = NSColor.secondaryLabelColor;
        self->_libraryNotice.alignment = NSTextAlignmentCenter;
        self->_libraryNotice.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:self->_libraryNotice];
        [NSLayoutConstraint activateConstraints:@[
            [self->_libraryNotice.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
            [self->_libraryNotice.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:36],
            [self->_libraryNotice.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:-36]
        ]];
        self->_workDetails = [NSTextView scrollableTextView];
        self->_workDetails.translatesAutoresizingMaskIntoConstraints = NO;
        self->_workDetails.borderType = NSBezelBorder;
        self->_workDetails.hasVerticalScroller = YES;
        self->_workDetailText = self->_workDetails.documentView;
        self->_workDetailText.editable = NO;
        self->_workDetailText.textContainerInset = NSMakeSize(8, 6);
        self->_workDetailText.accessibilityLabel = @"Work summary and decision";
        [root addSubview:self->_workDetails];
        self->_showCompleted = [NSButton checkboxWithTitle:@"Show completed" target:self action:@selector(showCompleted:)];
        self->_showCompleted.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:self->_showCompleted];
        self->_workDetailHeight = [self->_workDetails.heightAnchor constraintEqualToConstant:0];
        self->_libraryOpenButton = [NSButton buttonWithTitle:@"Open" target:self action:@selector(libraryOpenSelected:)];
        self->_libraryCancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(libraryCancelSelected:)];
        self->_libraryRenameButton = [NSButton buttonWithTitle:@"Rename…" target:self action:@selector(libraryRenameSelected:)];
        self->_libraryRemoveButton = [NSButton buttonWithTitle:@"Remove" target:self action:@selector(libraryRemoveSelected:)];
        self->_libraryClearButton = [NSButton buttonWithTitle:@"Clear History…" target:self action:@selector(libraryClearHistory:)];
        self->_workApproveButton = [NSButton buttonWithTitle:@"Approve" target:self action:@selector(workApprove:)];
        self->_workChangesButton = [NSButton buttonWithTitle:@"Request Changes…" target:self action:@selector(workChanges:)];
        self->_workDiscardButton = [NSButton buttonWithTitle:@"Discard" target:self action:@selector(workDiscard:)];
        self->_workDoneButton = [NSButton buttonWithTitle:@"Done" target:self action:@selector(workDone:)];
        self->_workCheckButton = [NSButton buttonWithTitle:@"Check Result…" target:self action:@selector(workCheckResult:)];
        _workCheckButton.accessibilityHelp = _workCheckButton.toolTip = @"Review the claim first. Reading open pages takes a separate action.";
        _workCheckButton.keyEquivalent = @"i";
        _workCheckButton.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
        NSArray *buttons = @[_libraryOpenButton, _libraryRenameButton, _libraryCancelButton, _libraryRemoveButton,
            _workApproveButton, _workChangesButton, _workDiscardButton, _workDoneButton];
        for (NSButton *b in [buttons arrayByAddingObjectsFromArray:@[_libraryClearButton,_workCheckButton]])
            b.bezelStyle = NSBezelStyleTexturedRounded;
        NSStackView *bar = SetupRow([buttons arrayByAddingObjectsFromArray:@[[NSView new],_libraryClearButton,_workCheckButton]]);
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:bar];
        [NSLayoutConstraint activateConstraints:@[
            self->_workDetailHeight,
            [self->_workDetails.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [self->_workDetails.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [self->_workDetails.bottomAnchor constraintEqualToAnchor:bar.topAnchor constant:-10],
            [self->_showCompleted.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [self->_showCompleted.bottomAnchor constraintEqualToAnchor:self->_workDetails.topAnchor constant:-5],
        ]];
        [NSLayoutConstraint activateConstraints:@[
            [self->_libraryTabs.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14],
            [self->_libraryTabs.topAnchor constraintEqualToAnchor:root.topAnchor constant:12],
            [self->_libraryTabs.heightAnchor constraintEqualToConstant:26],
            [self->_librarySearch.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14],
            [self->_librarySearch.topAnchor constraintEqualToAnchor:root.topAnchor constant:11],
            [self->_librarySearch.leadingAnchor constraintGreaterThanOrEqualToAnchor:self->_libraryTabs.trailingAnchor constant:12],
            [self->_librarySearch.widthAnchor constraintGreaterThanOrEqualToConstant:160],
            [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14],
            [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14],
            [scroll.topAnchor constraintEqualToAnchor:self->_libraryTabs.bottomAnchor constant:10],
            (self->_workListBottom = [scroll.bottomAnchor constraintEqualToAnchor:self->_workDetails.topAnchor constant:-1]),
            [bar.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [bar.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [bar.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
        ]];
    }
}
- (void)openLibraryKind:(NSString *)kind {
    if (_retired || _libraryPanel.attachedSheet) return;
    if (ComposingText(_window)) return;
    if (ChosenWindow(_window) && _chooser && _chooser.mode == ChoiceAddress) DismissChooser(self, NO);
    if (!BrowserWindowReady(self) && !LibraryReady(self)) return;
    [self buildLibraryPanel];
    _libraryKind = kind ?: @"history";
    _libraryPanel.subtitle = @"";
    if ([_libraryKind isEqual:@"work"] && !ActiveProfileIncognito(self)) SyncWorkInbox(self, YES);
    if ([_libraryKind isEqual:@"saved"]) {
        LoadSavedConversationsFromDisk();
        UpdateChatSaveButton(self);
    }
    RefreshLibraryTable(self);
    if (!_libraryPanel.visible) [_libraryPanel center];
    if (!ChosenWindow(_libraryPanel)) ShowWithoutActivation(_libraryPanel);
}
- (void)libraryKindChanged:(id)sender {
    if (!LibraryReady(self)) return;
    NSArray *kinds = LibraryKinds();
    NSInteger idx = _libraryTabs.selectedSegment;
    if (idx >= 0 && (NSUInteger)idx < kinds.count) [self openLibraryKind:kinds[(NSUInteger)idx]];
}
- (void)librarySearchChanged:(id)sender {
    if (!LibraryReady(self)) return;
    _libraryPanel.subtitle = @"";
    self->_libraryQuery = [self->_librarySearch.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    RefreshLibraryTable(self);
}
- (void)libraryOpenSelected:(id)sender {
    NSDictionary *item = LibrarySelection(self, sender);
    if (!item) return;
    if ([self->_libraryKind isEqual:@"saved"]) {
        OpenSavedThread(self, item);
        return;
    }
    if ([self->_libraryKind isEqual:@"work"]) {
        [self workCheckResult:nil];
        return;
    }
    if ([self->_libraryKind isEqual:@"downloads"]) {
        NSURL *destination = RevealableDownload(item);
        if (!destination) { PanelNotice(_libraryPanel, @"No completed file is available here."); return; }
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[destination]];
        [self->_libraryPanel orderOut:nil];
        return;
    }
    // Stored destinations are already absolute. Never copy one into a
    // draft or send a malformed library row to the search provider.
    NSURL *url = WebDestination(item[@"url"]);
    if (!url || !CanSaveWebURL(url.absoluteString)) {
        PanelNotice(_libraryPanel, @"This saved address can’t be opened.");
        return;
    }
    if (gUiRequest) { PanelNotice(_libraryPanel, @"Another browser update is in progress. Try again."); return; }
    if (_activeTab.length && LibraryOpensInBackground(self)) {
        NewBrowserTab(self, url.absoluteString, YES);
        PanelNotice(_libraryPanel, @"Opened in a background tab. Your edit is unchanged.");
        return;
    }
    InteractionCheck same = TrackTab(self);
    WKWebView *web = _activeTab.length ? gViews[_activeTab] : nil;
    ShowWithoutActivation(_window);
    if (!same() || !BrowserWindowReady(self) || LibraryOpensInBackground(self) ||
        (web && (web != gViews[_activeTab] || web.window != _window))) return;
    [_libraryPanel orderOut:nil];
    if (web) [self openAddress:url];
    else NewBrowserTab(self, url.absoluteString, NO);
}
- (void)libraryRenameSelected:(id)sender {
    if (![_libraryKind isEqual:@"bookmarks"]) return;
    NSMutableDictionary *item = (id)LibrarySelection(self,sender);
    NSString *url = ConversationString(item,@"url");
    if (![item isKindOfClass:NSMutableDictionary.class] || !CanSaveWebURL(url)) return;
    NSDictionary *shown = item.copy;
    NSString *title = ConversationString(shown,@"title");
    NameSheet(self,BookmarkName,title.length ? title : url,^(NSString *name) {
        if (![self->_libraryKind isEqual:@"bookmarks"] || LibrarySelection(self,nil) != item || ![item isEqual:shown]) {
            PanelNotice(self->_libraryPanel,@"The bookmark changed. Choose it again.");
            return;
        }
        AppendOp(@{@"kind":@"bookmark_rename", @"url":url, @"profile_id":RowProfileId(shown),
            @"seen_title":title, @"seen_at":shown[@"createdAt"] ?: @0, @"title":name});
        item[@"title"] = name;
        RefreshProfileLibrary(RowProfileId(item),@"bookmarks");
    });
}
- (void)libraryRemoveSelected:(id)sender {
    NSDictionary *item = LibrarySelection(self, sender);
    if (!item || [_libraryKind isEqual:@"work"] || [item[@"state"] isEqual:@"receiving"]) return;
    if ([self->_libraryKind isEqual:@"saved"]) {
        if (ActiveProfileIncognito(self) || ![item[@"profileId"] isEqual:_space[@"profileId"]]) return;
        NSString *error = EditConversation(item, nil);
        PanelNotice(_libraryPanel, error ?: @"Stopped saving. Your live conversation is unchanged.");
        UpdateChatSaveButton(self);
        RefreshLibraryTable(self);
        return;
    }
    LibraryRemoveRow(self, item, self->_libraryKind);
}
- (void)libraryCancelSelected:(id)sender {
    if (![_libraryKind isEqual:@"downloads"]) return;
    NSDictionary *item = LibrarySelection(self, sender);
    if ([item[@"state"] isEqual:@"receiving"] && !CancelDownloadRow(item))
        PanelNotice(_libraryPanel, @"This transfer changed. Check the Downloads list.");
}
- (void)libraryClearHistory:(id)sender {
    ReviewHistory(self);
}
// WebKit owns Find highlighting, scrolling and the keyboard selection. It
// reports only a boolean. Count rendered text in an isolated world and omit
// the number when WebKit matched something outside that text (e.g. a frame).
- (void)performFind:(BOOL)backwards {
    CrabWebView *web = FindPage(self);
    if (!web) return;
    if (self->_findBar.hidden) [self showFind:nil];
    if (web.loading) return;
    NSString *query = self->_findField.stringValue ?: @"";
    NSString *tid = self->_activeTab;
    NSUInteger token = ++self->_findGeneration;
    InteractionCheck interaction = TrackInteraction(self, _window, nil);
    WKFindConfiguration *config = [WKFindConfiguration new];
    config.backwards = backwards;
    config.caseSensitive = NO;
    config.wraps = YES;
    if (!query.length) {
        self->_findStatus.stringValue = @"";
        [web findString:@"" withConfiguration:config completionHandler:^(WKFindResult *result) { (void)result; }];
        return;
    }
    self->_findStatus.stringValue = @"Searching…";
    BOOL (^current)(void) = ^BOOL{
        return !gLocked && !gClosed && !self->_retired && token==self->_findGeneration && !self->_findBar.hidden &&
            [tid isEqual:self->_activeTab] && web==gViews[tid] && web.window == self->_window && !web.loading &&
            [query isEqual:self->_findField.stringValue];
    };
    void (^report)(NSString *) = ^(NSString *text) {
        if (!current()) return;
        self->_findStatus.stringValue = text;
        if (!interaction() || !BrowserWindowReady(self)) return;
        NSAccessibilityPostNotificationWithUserInfo(self->_findStatus,NSAccessibilityAnnouncementRequestedNotification,
            @{NSAccessibilityAnnouncementKey:text,NSAccessibilityPriorityKey:@(NSAccessibilityPriorityLow)});
    };
    [web findString:query withConfiguration:config completionHandler:^(WKFindResult *result) {
        if (!current()) return;
        if (!result.matchFound) { report(@"No matches"); return; }
        if (!gFindCount.length) { report(@"Found"); return; }
        [web callAsyncJavaScript:gFindCount arguments:@{@"query":query} inFrame:nil
            inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id value,NSError *error) {
            NSInteger count = [value isKindOfClass:NSNumber.class] && !error ? [value integerValue] : 0;
            report(!count ? @"Found" : count==1 ? @"1 match" : count>999 ? @"999+ matches" :
                   [NSString stringWithFormat:@"%ld matches",(long)count]);
        }];
    }];
}
- (void)findAfterTyping {
    NSUInteger token = ++self->_findGeneration;
    self->_findStatus.stringValue = @"";
    if (_findBar.hidden || !FindPage(self) || _findField.currentEditor != _window.firstResponder) return;
    InteractionCheck current = TrackInteraction(self, _window, nil);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC),dispatch_get_main_queue(), ^{
        if (token==self->_findGeneration && current() && !self->_findBar.hidden &&
            self->_findField.currentEditor == self->_window.firstResponder)
            [self performFind:NO];
    });
}
- (void)chatSend:(id)sender {
    if (!BrowserWindowReady(self) || ComposingText(_window) || _workSwitcher.selectedSegment == 1) return;
    CrabChatPrimaryButton *button = (id)_chatPrimary;
    NSInteger requested = button.pressedAction ?: button.tag;
    ChatAction action = UpdateChatAction(self);
    if (sender == button && (requested != action || _chatPane.hidden)) return;
    if (action == ChatConnect || action == ChatSessions) {
        if (sender != button) return;
        if (action == ChatConnect) [self showSetup:sender];
        else [self showAgents:sender];
        return;
    }
    if (action == ChatReviewClip || action == ChatRetake) {
        BOOL answering = gDraftQuestions[_activeTab].length > 0;
        if (sender != button && (answering || action == ChatRetake)) return;
        ReviewClips(self);
    } else if (action == ChatReviewQuestion) [self reviewQuestion:sender];
    else if (action == ChatReviewPage || action == ChatReply) SendChatMessage(self, _chatInput.stringValue);
    else PanelNotice(_window, _chatPrimary.toolTip);
    UpdateChatAction(self);
}
- (BOOL)control:(NSControl *)control textShouldEndEditing:(NSText *)editor {
    if (control == _address && _addressEdited) {
        CrabWebView *page = ActiveBrowserPage(self);
        NSString *input = editor.string;
        page.addressDraft = input.length && ![input isEqual:CurrentTabAddress(self)] ? input : nil;
        page.addressSelection = editor.selectedRange;
    }
    return YES;
}
- (void)controlTextDidEndEditing:(NSNotification *)notification {
    if (notification.object != _address) return;
    _addressEdited = NO;
    // On Return AppKit still needs the submitted text for the field action.
    if ([notification.userInfo[NSTextMovementUserInfoKey] integerValue] == NSTextMovementReturn) return;
    ++gInputRevision;
    UpdateAddress(self);
    // A click on a suggestion can put the table in the responder chain
    // before its action runs. Let that click finish before removing it.
    CrabChooser *chooser = _chooser;
    if (chooser && chooser.mode == ChoiceAddress) dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_chooser == chooser && !self->_address.currentEditor && self->_window.firstResponder != chooser.table)
            DismissChooser(self,NO);
    });
}
- (void)controlTextDidChange:(NSNotification *)notification {
    ++gInputRevision;
    if (notification.object == self->_findField) { [self findAfterTyping]; return; }
    if (notification.object == self->_address) {
        _addressEdited = YES;
        _resumeAddress.hidden = YES;
        // A new space can contain only unselected background tabs. Give
        // the first edit its own blank page without restarting the IME.
        if (!_activeTab && _address.currentEditor && _address.stringValue.length && BrowserWindowReady(self))
            NewBrowserTab(self,nil,NO);
        if (!ChosenWindow(_window) || [(NSTextView *)_address.currentEditor hasMarkedText] ||
            !self->_address.stringValue.length) DismissChooser(self,NO);
        else if (self->_chooser && self->_chooser.mode==ChoiceAddress) [self->_chooser filter];
        else OpenChooser(self,ChoiceAddress);
        return;
    }
    if (notification.object != self->_chatInput || !self->_activeTab.length || !self->_chatInput) return;
    if (!self->_markup) self->_captureIntent++;
    RecordChatEdit(self,self->_chatPendingPrompt);
}
- (void)toggleSaveConversation:(id)sender {
    if (!BrowserWindowReady(self) || [(NSTextView *)_chatInput.currentEditor hasMarkedText]) return;
    NSString *tabId = self->_activeTab ?: @"";
    if (!tabId.length) return;
    if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
    if (!gChatDraftEdited) gChatDraftEdited = [NSMutableSet set];
    if (self->_chatInput) {
        gChatDrafts[tabId] = self->_chatInput.stringValue ?: @"";
        [gChatDraftEdited addObject:tabId];
    }
    NSDictionary *owner = FindTabOwner(tabId);
    if (!owner || [owner[@"isIncognito"] boolValue]) {
        PanelNotice(_window, @"Private conversations are not saved.");
        return;
    }
    NSString *profileId = owner[@"profileId"] ?: @"";
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    NSDictionary *existing = FindSavedThreadInArchive(gSavedConversations, psid, profileId);
    NSDictionary *thread = existing ? nil : BuildSavedConversationForTab(tabId, nil);
    if (!existing && !thread) { PanelNotice(_window, @"This conversation cannot be saved."); return; }
    NSString *error = EditConversation(existing, thread);
    if (error) PanelNotice(_window, error);
    else [_savedSyncs removeObjectForKey:tabId];
    UpdateChatSaveButton(self);
    if (self->_libraryPanel.visible && [self->_libraryKind isEqual:@"saved"]) RefreshLibraryTable(self);
}
- (void)sharePagePicker:(id)sender {
    if (!self->_activeTab.length || !BrowserWindowReady(self) || ComposingText(_window)) return;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Attach Page"];
    for (NSDictionary *tab in self->_tabs) {
        NSString *tid = tab[@"id"] ?: @"";
        if (!tid.length || [tid isEqual:_activeTab]) continue;
        NSString *title = tab[@"title"] ?: @"";
        if (!title.length) title = tab[@"url"] ?: tid;
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(shareTabToActiveChat:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = @{@"source":tid, @"target":_activeTab};
        item.toolTip = tab[@"url"] ?: @"";
        [menu addItem:item];
    }
    if (!menu.itemArray.count) {
        NSMenuItem *none = [[NSMenuItem alloc] initWithTitle:@"Open another page to attach it" action:nil keyEquivalent:@""];
        none.enabled = NO;
        [menu addItem:none];
    }
    NSButton *button = (NSButton *)sender;
    if ([button isKindOfClass:NSButton.class]) {
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, button.bounds.size.height) inView:button];
    } else {
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, 0) inView:self->_chatPane];
    }
}
- (void)shareTabToActiveChat:(id)sender {
    NSDictionary *binding = [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : nil;
    if ([binding isKindOfClass:NSDictionary.class]) ShareTabWithPageChat(self,binding[@"source"],binding[@"target"]);
}
- (void)shareActivePageWithChat:(id)sender {
    if ([TabForAction(self,sender) isEqual:_activeTab]) ShareTabWithPageChat(self,_activeTab,_activeTab);
}
- (void)removeSharedContext:(id)sender {
    if (!BrowserWindowReady(self)) return;
    NSButton *button = [sender isKindOfClass:NSButton.class] ? (NSButton *)sender : nil;
    NSString *tabId = self->_activeTab ?: @"";
    if (!button || !tabId.length || !self->_chatContextRows) return;
    NSInteger idx = button.tag;
    if (idx < 0 || (NSUInteger)idx >= self->_chatContextRows.count) return;
    NSDictionary *ctx = self->_chatContextRows[(NSUInteger)idx];
    NSString *cid = [ctx[@"id"] isKindOfClass:NSString.class] ? ctx[@"id"] : @"";
    if (!cid.length) return;
    BOOL isPrivate = ActiveProfileIncognito(self);
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    NSArray *existing = SharedContextsForSession(psid, isPrivate);
    NSMutableArray *updated = [NSMutableArray array];
    for (NSDictionary *c in existing) if (![c[@"id"] isEqual:cid]) [updated addObject:c];
    if (updated.count == existing.count) return;
    NSDictionary *targetTab = TabForId(self, tabId);
    WKWebView *web = gViews[tabId];
    NSString *title = WebTitle(web, targetTab[@"title"] ?: @"");
    NSString *url = web.URL.absoluteString ?: (targetTab[@"url"] ?: @"");
    if (!SaveSharedContextsForSession(psid, updated, isPrivate, targetTab, self->_space[@"profileId"] ?: @"", title, url)) {
        PanelNotice(_window, @"Could not remove the shared page context.");
        return;
    }
    NSString *sourceTabId = [ctx[@"tabId"] isKindOfClass:NSString.class] ? ctx[@"tabId"] : @"";
    if (!isPrivate) RecordPersonAudit(@"remove_page_context", @[psid, sourceTabId], @[
        @[@"context_id", cid],
        @[@"page_session_id", psid],
        @[@"tab_id", sourceTabId]
    ]);
    RefreshChatContextStrip(self);
}
- (void)showFind:(id)sender {
    CrabWebView *web = FindPage(self);
    if (!web) return;
    if (_findBar.hidden) _findField.stringValue = web.findQuery ?: @"";
    self->_findBar.hidden = NO;
    [self->_window makeFirstResponder:self->_findField];
    [self->_findField selectText:nil];
}
- (void)findNext:(id)sender { [self performFind:NO]; }
- (void)findPrevious:(id)sender { [self performFind:YES]; }
- (void)closeFind:(id)sender {
    CrabWebView *web = FindPage(self);
    if (!web || _findBar.hidden) return;
    BOOL editing = _findField.currentEditor == _window.firstResponder;
    DismissFind(self);
    if (editing && web.window == _window) [_window makeFirstResponder:web];
}
- (void)splitRight:(id)sender { SplitTab(self,TabForAction(self,sender),YES); }
- (void)splitDown:(id)sender { SplitTab(self,TabForAction(self,sender),NO); }
- (void)toggleOtherPanes:(id)sender {
    if (!CanUseTabCommands(self)) return;
    if (_paneViews.count < 2 || !_activePane.length || !_paneViews[_activePane]) return;
    _otherPanesHidden = !_otherPanesHidden;
    LayoutPanes(self);
    // Deliberately do not select/focus a WebView, alter the tree, or attach,
    // detach, navigate, or reload a page.
}
- (void)profileChanged:(id)sender {
    if (self->_switching || !BrowserWindowReady(self)) return;
    NSInteger idx = self->_profilePopup.indexOfSelectedItem;
    if (idx >= 0) {
        NSMenuItem *item = [self->_profilePopup itemAtIndex:idx];
        if (item.tag == 1000) {
            UpdateProfilePopup(self);
            NSMutableDictionary *profile = ProfileForId(item.representedObject);
            if (!profile || [profile[@"isIncognito"] boolValue]) return;
            NSMutableDictionary *space = [self makeEmptySpaceForProfile:profile title:profile[@"name"]];
            AppendOp(@{@"kind":@"new_space", @"window_id":self->_windowId, @"profile_id":profile[@"id"],
                       @"space_id":space[@"id"], @"title":space[@"title"]});
            RefreshProfileMenus();
            SwitchToSpace(self, space);
            return;
        }
        if (item && item.tag >= 1001) {
            UpdateProfilePopup(self);
            [self handleProfileMenuTag:item.tag];
            return;
        }
    }
    if (idx < 0 || (NSUInteger)idx >= self->_spaceChoices.count) return;
    SwitchToSpace(self, self->_spaceChoices[(NSUInteger)idx]);
}
- (NSMutableDictionary *)makeEmptySpaceForProfile:(NSDictionary *)profile title:(NSString *)title {
    NSString *sid = UniqueUIId(@"sp");
    NSString *paneId = UniqueUIId(@"pn");
    NSMutableDictionary *space = [NSMutableDictionary dictionaryWithDictionary:@{
        @"id": sid,
        @"windowId": self->_windowId,
        @"title": title,
        @"profileId": profile[@"id"] ?: @"",
        @"profileName": profile[@"name"] ?: @"",
        @"profileUUID": profile[@"uuid"] ?: @"",
        @"active": @"",
        @"activePane": paneId,
        @"layout": @{@"kind": @"pane", @"paneID": paneId},
        @"panes": [NSMutableDictionary dictionary],
        @"recentlyClosed": [NSMutableArray array],
        @"tabs": [NSMutableArray array],
    }];
    [(NSMutableArray *)profile[@"spaces"] addObject:space];
    return space;
}
- (void)handleProfileMenuTag:(NSInteger)tag {
    if (!BrowserWindowReady(self)) return;
    if (tag == 1001 || tag == 1002) {
        BOOL createProfile = tag == 1002;
        NameSheet(self, createProfile ? ProfileName : SpaceName, nil, ^(NSString *name) {
            NSMutableDictionary *profile = ProfileForId(self->_space[@"profileId"]);
            if (createProfile) {
                NSString *storage = UniqueUIId(@"web");
                profile = [@{@"id":UniqueUIId(@"pf"), @"name":name, @"storageID":storage, @"uuid":NativeProfileUUID(storage),
                             @"isIncognito":@NO, @"isAgent":@NO, @"spaces":[NSMutableArray array]} mutableCopy];
                [gProfiles addObject:profile];
            }
            NSMutableDictionary *space = [self makeEmptySpaceForProfile:profile title:name];
            if (createProfile)
                AppendOp(@{@"kind":@"new_profile", @"window_id":self->_windowId, @"profile_id":profile[@"id"],
                           @"storage_id":profile[@"storageID"], @"name":name, @"space_id":space[@"id"], @"space_title":name});
            else
                AppendOp(@{@"kind":@"new_space", @"window_id":self->_windowId, @"profile_id":profile[@"id"],
                           @"space_id":space[@"id"], @"title":name});
            RefreshProfileMenus();
            SwitchToSpace(self, space);
        });
    } else if (tag == 1003) {
        NSMutableDictionary *profile = nil;
        for (NSMutableDictionary *candidate in gProfiles) {
            if ([candidate[@"isIncognito"] boolValue]) { profile = candidate; break; }
        }
        if (!profile) {
            NSString *base = @"Private";
            NSString *name = base;
            NSInteger suffix = 2;
            while (YES) {
                BOOL used = NO;
                for (NSDictionary *candidate in gProfiles) {
                    if ([[candidate[@"name"] lowercaseString] isEqualToString:name.lowercaseString]) { used = YES; break; }
                }
                if (!used) break;
                name = [NSString stringWithFormat:@"%@ %ld", base, (long)suffix++];
            }
            NSString *pid = UniqueUIId(@"pf");
            NSString *storage = UniqueUIId(@"profile");
            profile = [NSMutableDictionary dictionaryWithDictionary:@{
                @"id": pid, @"name": name, @"storageID": storage, @"isIncognito": @YES, @"isAgent": @NO, @"uuid": @"", @"spaces": [NSMutableArray array]
            }];
            [gProfiles addObject:profile];
            NSMutableDictionary *space = [self makeEmptySpaceForProfile:profile title:name];
            AppendOp(@{@"kind": @"new_profile", @"window_id": self->_windowId, @"profile_id": pid, @"storage_id": storage, @"name": name, @"space_id": space[@"id"], @"space_title": name, @"incognito": @YES});
            RebuildSpaceChoices(self);
            RebuildProfilePopup(self);
            SwitchToSpace(self, space);
            return;
        }
        for (NSMutableDictionary *other in profile[@"spaces"]) {
            if ([other[@"windowId"] isEqual:self->_windowId]) { SwitchToSpace(self, other); return; }
        }
        NSString *title = profile[@"name"] ?: @"Private";
        NSMutableDictionary *space = [self makeEmptySpaceForProfile:profile title:title];
        AppendOp(@{@"kind": @"new_space", @"window_id": self->_windowId, @"profile_id": profile[@"id"] ?: @"", @"space_id": space[@"id"], @"title": title});
        RebuildSpaceChoices(self);
        RebuildProfilePopup(self);
        SwitchToSpace(self, space);
    } else if (tag == 1004) {
        NameSheet(self, SpaceName, _space[@"title"] ?: @"", ^(NSString *name) {
            self->_space[@"title"] = name;
            AppendOp(@{@"kind":@"rename_space", @"space_id":self->_space[@"id"], @"title":name});
            RebuildProfilePopup(self);
        });
    } else if (tag == 1005) {
        NSMutableDictionary *profile = ProfileForId(_space[@"profileId"]);
        if (!profile || [profile[@"isAgent"] boolValue]) return;
        NSString *old = profile[@"name"];
        NameSheet(self, ProfileName, old, ^(NSString *name) {
            profile[@"name"] = name;
            for (NSMutableDictionary *space in profile[@"spaces"]) {
                space[@"profileName"] = ProfileDisplayName(profile);
                if ([space[@"title"] isEqual:old]) space[@"title"] = name;
            }
            AppendOp(@{@"kind":@"rename_profile", @"profile_id":profile[@"id"], @"name":name});
            RefreshProfileMenus();
        });
    } else if (tag == 1006) {
        NSDictionary *profile = ProfileForId(_space[@"profileId"]);
        NSArray *review = ProfileDeletionScope(self,profile);
        if (!review) return;
        InteractionCheck same = TrackTab(self);
        InteractionCheck unchanged = ^BOOL{
            if (!same()) return NO;
            NSArray *scope = ProfileDeletionScope(self,profile);
            if (!scope) return NO;
            if ([review isEqual:scope]) return YES;
            PanelNotice(self->_window,@"The profile or its tabs changed. Review them before deleting the profile.");
            return NO;
        };
        BOOL private = ActiveProfileIncognito(self);
        NSAlert *alert = [NSAlert new];
        alert.messageText = [NSString stringWithFormat:@"Delete %@?", profile[@"name"] ?: @"Profile"];
        alert.informativeText = private
            ? @"Its private spaces and tabs will be closed."
            : @"Its spaces and tabs will be removed from this workspace. CrabScape will check Keychain for a Google link first. Unlink a connected account in Account & Security before deleting the profile.";
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:@"Delete Profile"].hasDestructiveAction = YES;
        [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
            if (response != NSAlertSecondButtonReturn) return;
            AfterSheet(self, self->_window, alert.window, ^{
                if (!unchanged()) return;
                if (private) [self deleteConfirmedProfile];
                else CheckProfileLinkBeforeDeletion(self,unchanged);
            });
        }];
    }
}
- (void)deleteConfirmedProfile {
    NSString *pid = self->_space[@"profileId"] ?: @"";
    NSMutableDictionary *profile = ProfileForId(pid);
    if (!profile) return;
    BOOL isPrivate = [profile[@"isIncognito"] boolValue];
    for (NSDictionary *window in gReopenWindows) {
        if ([gClosedWindows containsObject:window[@"id"]]) continue;
        if ([[window[@"spaces"] valueForKey:@"profileId"] containsObject:pid]) {
            PanelNotice(_window, @"A saved window uses this profile. Reopen that window and close it before deleting the profile.");
            return;
        }
    }
    NSMutableDictionary *fallback = nil;
    for (NSMutableDictionary *other in self->_spaceChoices) {
        NSDictionary *owner = ProfileForId(other[@"profileId"]);
        if (owner != profile && ![owner[@"isIncognito"] boolValue]) { fallback = other; break; }
    }
    if (!fallback) { PanelNotice(_window, @"Keep at least one regular profile in this window."); return; }
    SwitchToSpace(self, fallback);
    for (NSDictionary *space in profile[@"spaces"]) {
        for (NSDictionary *tab in space[@"tabs"]) ReleaseBrowserTab(self, tab[@"id"]);
    }
    if (isPrivate) { EndPrivateLibrary(pid); BNKEndPrivateSession(); }
    else AppendOp(@{@"kind":@"delete_profile", @"profile_id":pid});
    [gProfiles removeObject:profile];
    if (self->_permissionPanel.visible) [self closePermissions:nil];
    RefreshProfileMenus();
}
static BOOL SettingsReady(CrabWindowController *ui) {
    NSPanel *panel = ui->_settingsPanel;
    return PanelReady(ui, panel) && !ComposingText(panel);
}

static NSDictionary *SettingsFields(CrabWindowController *ui) {
    return @{@"searchTemplate":ui->_settingsSearchField.stringValue ?: @"",
             @"downloadDir":ui->_settingsDownloadField.stringValue ?: @"",
             @"defaultZoom":ui->_settingsZoomField.stringValue ?: @"",
             @"restoreSessionOnLaunch":@(ui->_settingsRestoreCheckbox.state == NSControlStateValueOn)};
}

// A checkbox or parked field may no longer have a field editor.
static NSDictionary *SettingsEdits(CrabWindowController *ui) {
    if (!ui->_settingsSnapshot || (!ui->_settingsPanel.visible && ![gHiddenWindows containsObject:ui->_settingsPanel])) return nil;
    NSMutableDictionary *shown = ui->_settingsSnapshot.mutableCopy;
    shown[@"defaultZoom"] = [shown[@"defaultZoom"] stringValue];
    NSDictionary *fields = SettingsFields(ui);
    return [shown isEqual:fields] ? nil : fields;
}

static void DisplayPreferences(CrabWindowController *ui) {
    // A fresh object identifies this presentation, including a close and
    // reopen with exactly the same values. Keep the full zoom precision.
    NSDictionary *p = @{@"searchTemplate":SettingsString(@"searchTemplate", @"https://duckduckgo.com/?q=%s"),
        @"defaultZoom":@(SettingsDefaultZoom()), @"downloadDir":SettingsString(@"downloadDir", @""),
        @"restoreSessionOnLaunch":gSettings[@"restoreSessionOnLaunch"] ?: @YES};
    ui->_settingsSnapshot = p;
    ui->_settingsSearchField.stringValue = p[@"searchTemplate"];
    ui->_settingsZoomField.stringValue = [p[@"defaultZoom"] stringValue];
    ui->_settingsDownloadField.stringValue = p[@"downloadDir"];
    ui->_settingsRestoreCheckbox.state = [p[@"restoreSessionOnLaunch"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
}

static BOOL ApplyPreferences(NSDictionary *p) {
    if (![p isKindOfClass:NSDictionary.class] || ![p[@"searchTemplate"] isKindOfClass:NSString.class] ||
        ![p[@"defaultZoom"] isKindOfClass:NSNumber.class] || ![p[@"downloadDir"] isKindOfClass:NSString.class] ||
        ![p[@"restoreSessionOnLaunch"] isKindOfClass:NSNumber.class]) return NO;
    gSettings = p;
    return YES;
}

- (void)settingsCancel:(id)sender {
    if (!SettingsReady(self)) return;
    _settingsSnapshot = nil;
    [_settingsPanel orderOut:nil];
}
- (void)settingsChooseDownload:(id)sender {
    NSPanel *host = _settingsPanel;
    if (!SettingsReady(self)) return;
    NSTextField *field = _settingsDownloadField;
    NSDictionary *snapshot = _settingsSnapshot;
    NSUInteger intent = _captureIntent;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = NO;
    panel.canCreateDirectories = YES;
    NSString *current = field.stringValue;
    if (current.length && current.isAbsolutePath) panel.directoryURL = [NSURL fileURLWithPath:current isDirectory:YES];
    [panel beginSheetModalForWindow:host completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK) return;
        NSURL *choice = panel.URL;
        AfterSheet(self, host, panel, ^{
            if (!choice.isFileURL || !choice.path.isAbsolutePath || !SettingsReady(self) || snapshot != self->_settingsSnapshot ||
                host != self->_settingsPanel || intent != self->_captureIntent || field != self->_settingsDownloadField ||
                ![current isEqual:field.stringValue]) return;
            field.stringValue = choice.path;
        });
    }];
}
- (void)settingsSave:(id)sender {
    if (!SettingsReady(self)) return;
    NSDictionary *fields = SettingsFields(self);
    NSString *search = [fields[@"searchTemplate"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURL *example = WebDestination([search stringByReplacingOccurrencesOfString:@"%s" withString:@"test"]);
    NSURL *other = WebDestination([search stringByReplacingOccurrencesOfString:@"%s" withString:@"other"]);
    if (![search containsString:@"%s"] || !example || ![WebOrigin(example) isEqual:WebOrigin(other)] ||
        [search rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) {
        PanelNotice(_settingsPanel, @"Use an HTTP or HTTPS address with %s after the host. Leave out usernames and passwords.");
        return;
    }
    NSString *zoomText = [fields[@"defaultZoom"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSScanner *scanner = [NSScanner scannerWithString:zoomText];
    double zoom = 0;
    if (![scanner scanDouble:&zoom] || !scanner.isAtEnd || !(zoom >= 0.25 && zoom <= 5.0)) {
        PanelNotice(_settingsPanel, @"Default zoom must be a number between 0.25 and 5.0.");
        return;
    }
    NSString *dir = fields[@"downloadDir"];
    if (dir.length && (![dir hasPrefix:@"/"] || [dir rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)) {
        PanelNotice(_settingsPanel, @"Choose a download folder or enter its full path.");
        return;
    }
    NSPanel *host = _settingsPanel;
    NSDictionary *previous = _settingsSnapshot;
    if (!previous) { PanelNotice(host, @"Reopen Settings to review the saved values."); return; }
    NSDictionary *next = @{@"searchTemplate":search, @"defaultZoom":@(zoom), @"downloadDir":dir,
        @"restoreSessionOnLaunch":fields[@"restoreSessionOnLaunch"]};
    NSData *request = Encoded(@{@"kind":@"settings_save", @"previous":previous, @"next":next});
    InteractionCheck current = TrackInteraction(self, host, nil);
    InteractionCheck unchanged = ^BOOL{
        return self->_settingsPanel == host && self->_settingsSnapshot == previous &&
            SettingsReady(self) && current() && [fields isEqual:SettingsFields(self)];
    };
    if (QueueUIRequest(request, ^(NSDictionary *reply) {
        NSDictionary *p = reply[@"preferences"];
        BOOL saved = [reply[@"status"] isEqual:@"saved"] && [next isEqual:p] && ApplyPreferences(p);
        BOOL changed = [reply[@"status"] isEqual:@"changed"] && ApplyPreferences(p);
        BOOL present = unchanged();
        if (saved && self->_settingsSnapshot == previous) self->_settingsSnapshot = p;
        if (!present) return;
        if (saved) [host orderOut:nil];
        else if (changed) PanelNotice(host, @"Settings changed elsewhere. Reopen to review the saved values.");
        else if ([reply[@"status"] isEqual:@"folder"]) PanelNotice(host, @"Can’t use this download folder. Choose another location.");
        else PanelNotice(host, @"Couldn’t save settings. Check the fields and try again.");
    })) gUiMaySend = unchanged;
    else PanelNotice(host, @"Another browser update is in progress. Try again.");
}
static NSString *SitePermissionPath(void) {
    return [gSupportPath stringByAppendingPathComponent:@"web-permissions.json"];
}

static void RefreshSitePermissions(CrabWindowController *ui, NSString *result) {
    NSString *scope = ui->_permissionProfile.selectedItem.representedObject;
    NSDictionary *selected = ui->_permissionSite.selectedItem.representedObject;
    [ui->_permissionSite removeAllItems];
    ui->_permissionRows = BNKSitePermissions(SitePermissionPath(), scope);
    for (NSDictionary *row in ui->_permissionRows) {
        NSString *title = [NSString stringWithFormat:@"%@  ·  %@  ·  %@", row[@"origin"],
            BNKPermissionLabel(row[@"kind"]), [row[@"decision"] isEqual:@"allowed"] ? @"Allowed" : @"Denied"];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
        item.representedObject = row;
        [ui->_permissionSite.menu addItem:item];
        if ([selected isEqual:row]) [ui->_permissionSite selectItem:item];
    }
    if (!ui->_permissionRows.count) [ui->_permissionSite addItemWithTitle:ui->_permissionRows ? @"No saved site decisions" : @"Permissions unavailable"];
    ui->_permissionSite.enabled = ui->_permissionForget.enabled = ui->_permissionClear.enabled = ui->_permissionRows.count > 0;
    if (!ui->_permissionRows) result = @"Couldn’t read this profile’s site permissions. No changes were made.";
    else if (!result.length) result = [scope isEqual:@"private"] ?
        @"Only in memory for this private session. Forgetting a decision lets the site ask again." :
        @"Sites can ask again after you forget a decision. Reload an open page to apply changes.";
    ui->_permissionStatus.stringValue = result;
}

static NSString *PermissionScopeForProfile(NSDictionary *profile) {
    return [profile[@"isIncognito"] boolValue] ? @"private" : ConversationString(profile, @"uuid");
}

static id PermissionOwner(NSString *scope) {
    if (!scope.length) return nil;
    for (NSDictionary *profile in gProfiles)
        if ([scope isEqual:PermissionScopeForProfile(profile)]) return profile;
    return [scope isEqual:gAgentPermissionScope] ? gAgentPermissionScope : nil;
}

static void LoadPermissionProfiles(CrabWindowController *ui) {
    [ui->_permissionProfile removeAllItems];
    for (NSDictionary *profile in gProfiles) {
        NSString *scope = PermissionScopeForProfile(profile);
        if (!scope.length) continue;
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:ProfileDisplayName(profile) action:nil keyEquivalent:@""];
        item.representedObject = scope;
        [ui->_permissionProfile.menu addItem:item];
        if ([profile[@"id"] isEqual:ui->_space[@"profileId"]]) [ui->_permissionProfile selectItem:item];
    }
    if (gAgentPermissionScope.length) {
        NSMenuItem *agent = [[NSMenuItem alloc] initWithTitle:@"Agent" action:nil keyEquivalent:@""];
        agent.representedObject = gAgentPermissionScope;
        [ui->_permissionProfile.menu addItem:agent];
    }
    RefreshSitePermissions(ui, nil);
}

- (void)permissionChange:(NSNotification *)notice {
    if (self->_permissionPanel.visible && [self->_permissionProfile.selectedItem.representedObject isEqual:notice.object])
        RefreshSitePermissions(self, @"Site permissions changed. Reload an open page to apply changes.");
}
- (void)permissionProfileChanged:(id)sender { RefreshSitePermissions(self, nil); }
- (void)forgetSitePermission:(id)sender {
    NSPanel *host = _permissionPanel;
    if (!PanelReady(self, host) || (sender != _permissionClear && sender != _permissionForget)) return;
    NSMenuItem *choice = _permissionProfile.selectedItem;
    NSString *scope = choice.representedObject;
    id owner = PermissionOwner(scope);
    NSDictionary *item = _permissionSite.selectedItem.representedObject;
    if (!owner || !item || ![_permissionRows containsObject:item]) return;
    BOOL all = sender == _permissionClear;
    NSArray *snapshot = _permissionRows;
    NSArray *rows = all ? snapshot : @[item];
    NSUInteger intent = _captureIntent;
    NSAlert *alert = [NSAlert new];
    alert.messageText = all ? [NSString stringWithFormat:@"Forget all site decisions for %@?", choice.title] :
        [NSString stringWithFormat:@"Forget the %@ decision for %@?", BNKPermissionLabel(item[@"kind"]).lowercaseString, item[@"origin"]];
    alert.informativeText = [NSString stringWithFormat:@"Sites can ask for access again in %@. Other profiles and macOS privacy settings stay unchanged.", choice.title];
    [alert addButtonWithTitle:@"Cancel"].keyEquivalent = @"\e";
    [alert addButtonWithTitle:all ? @"Forget All" : @"Forget"].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        if (response != NSAlertSecondButtonReturn) return;
        AfterSheet(self, host, alert.window, ^{
            if (host != self->_permissionPanel || !PanelReady(self, host) || intent != self->_captureIntent ||
                choice != self->_permissionProfile.selectedItem || ![scope isEqual:choice.representedObject]) return;
            if (owner != PermissionOwner(scope)) { LoadPermissionProfiles(self); return; }
            BOOL reviewed = snapshot == self->_permissionRows &&
                (all || [item isEqual:self->_permissionSite.selectedItem.representedObject]);
            BOOL changed = reviewed && BNKForgetSitePermissions(SitePermissionPath(), scope, rows);
            RefreshSitePermissions(self, changed ? @"Reload the page to let the site ask again." :
                @"The decisions changed or couldn’t be saved. Check the current list and try again.");
        });
    }];
}
- (void)closePermissions:(id)sender {
    [self->_permissionPanel orderOut:nil];
    [self->_permissionSite removeAllItems];
    self->_permissionRows = nil;
}
- (void)showPermissions:(id)sender {
    NSWindow *parent = [sender isKindOfClass:NSView.class] && [sender window] == _settingsPanel ? _settingsPanel : _window;
    if (!PanelReady(self, parent) || _permissionPanel.attachedSheet) return;
    if (!self->_permissionPanel) {
        self->_permissionPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 545, 240)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        self->_permissionPanel.minSize = NSMakeSize(490, 265);
        self->_permissionPanel.title = @"Site Permissions";
        self->_permissionPanel.releasedWhenClosed = NO;
        NSView *root = self->_permissionPanel.contentView;
        NSTextField *profile = [NSTextField labelWithString:@"Profile"];
        NSTextField *site = [NSTextField labelWithString:@"Saved decisions"];
        self->_permissionProfile = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self->_permissionSite = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        self->_permissionProfile.accessibilityLabel = @"Permission profile";
        self->_permissionSite.accessibilityLabel = @"Saved site permission";
        self->_permissionProfile.target = self;
        self->_permissionProfile.action = @selector(permissionProfileChanged:);
        self->_permissionStatus = [NSTextField wrappingLabelWithString:@""];
        self->_permissionStatus.textColor = NSColor.secondaryLabelColor;
        self->_permissionStatus.font = [NSFont systemFontOfSize:12];
        self->_permissionForget = [NSButton buttonWithTitle:@"Forget Decision…" target:self action:@selector(forgetSitePermission:)];
        self->_permissionClear = [NSButton buttonWithTitle:@"Clear All…" target:self action:@selector(forgetSitePermission:)];
        NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(closePermissions:)];
        done.keyEquivalent = @"\033";
        for (NSView *view in @[profile, site, self->_permissionProfile, self->_permissionSite, self->_permissionStatus, self->_permissionForget, self->_permissionClear, done]) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            [root addSubview:view];
        }
        for (NSView *view in @[profile,site,self->_permissionProfile,self->_permissionSite,self->_permissionStatus]) {
            [view.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20].active = YES;
            [view.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-20].active = YES;
            [view setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        }
        [NSLayoutConstraint activateConstraints:@[
            [profile.topAnchor constraintEqualToAnchor:root.topAnchor constant:16],
            [self->_permissionProfile.topAnchor constraintEqualToAnchor:profile.bottomAnchor constant:4],
            [site.topAnchor constraintEqualToAnchor:self->_permissionProfile.bottomAnchor constant:14],
            [self->_permissionSite.topAnchor constraintEqualToAnchor:site.bottomAnchor constant:4],
            [self->_permissionStatus.topAnchor constraintEqualToAnchor:self->_permissionSite.bottomAnchor constant:8],
            [self->_permissionForget.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:18],
            [self->_permissionForget.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-16],
            [self->_permissionClear.leadingAnchor constraintEqualToAnchor:self->_permissionForget.trailingAnchor constant:6],
            [self->_permissionClear.centerYAnchor constraintEqualToAnchor:self->_permissionForget.centerYAnchor],
            [done.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-18],
            [done.centerYAnchor constraintEqualToAnchor:self->_permissionForget.centerYAnchor],
        ]];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(permissionChange:) name:BNKSitePermissionChanged object:nil];
    }
    LoadPermissionProfiles(self);
    if (sender == self->_siteButton) {
        NSString *origin = self->_recentPermission[@"origin"] ?: WebOrigin(gViews[self->_activeTab].URL);
        for (NSMenuItem *entry in self->_permissionSite.itemArray) {
            NSDictionary *row = entry.representedObject;
            if (![row[@"origin"] isEqual:origin]) continue;
            [self->_permissionSite selectItem:entry];
            if ([row[@"kind"] isEqual:self->_recentPermission[@"permission_kind"]]) break;
        }
    }
    [self->_permissionPanel center];
    ShowWithoutActivation(self->_permissionPanel);
}

- (void)showSettings:(id)sender {
    if (_retired || gLocked || gClosed || _window.miniaturized || _window.attachedSheet || _settingsPanel.attachedSheet) return;
    if (NSApp.active && !ChosenWindow(_window) && !ChosenWindow(_settingsPanel)) return;
    if (_settingsPanel.visible) {
        if (NSApp.active && !ChosenWindow(_settingsPanel)) ShowWithoutActivation(_settingsPanel);
        return;
    }
    if (!self->_settingsPanel) {
        self->_settingsPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 560, 290)
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
            backing:NSBackingStoreBuffered defer:NO];
        self->_settingsPanel.title = @"Settings";
        self->_settingsPanel.releasedWhenClosed = NO;
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 560, 290)];
        self->_settingsPanel.contentView = root;
        NSArray *labels = @[@"Search template", @"Default zoom", @"Download directory"];
        for (NSUInteger i = 0; i < labels.count; i++) {
            NSTextField *label = [NSTextField labelWithString:labels[i]];
            label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
            label.textColor = NSColor.labelColor;
            label.translatesAutoresizingMaskIntoConstraints = NO;
            [root addSubview:label];
            [label.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16].active = YES;
            [label.topAnchor constraintEqualToAnchor:root.topAnchor constant:18 + i * 44].active = YES;
            [label.widthAnchor constraintEqualToConstant:130].active = YES;
        }
        self->_settingsSearchField = [[NSTextField alloc] initWithFrame:NSZeroRect];
        self->_settingsSearchField.placeholderString = @"https://duckduckgo.com/?q=%s";
        self->_settingsZoomField = [[NSTextField alloc] initWithFrame:NSZeroRect];
        self->_settingsZoomField.placeholderString = @"1.0";
        self->_settingsDownloadField = [[NSTextField alloc] initWithFrame:NSZeroRect];
        self->_settingsDownloadField.placeholderString = @"Default Downloads folder";
        self->_settingsSearchField.accessibilityLabel = labels[0];
        self->_settingsZoomField.accessibilityLabel = labels[1];
        self->_settingsDownloadField.accessibilityLabel = labels[2];
        NSButton *chooseButton = [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(settingsChooseDownload:)];
        chooseButton.bezelStyle = NSBezelStyleTexturedRounded;
        for (NSView *field in @[self->_settingsSearchField, self->_settingsZoomField, self->_settingsDownloadField, chooseButton]) {
            field.translatesAutoresizingMaskIntoConstraints = NO;
            [root addSubview:field];
        }
        self->_settingsRestoreCheckbox = [NSButton checkboxWithTitle:@"Restore previous session on launch" target:nil action:nil];
        self->_settingsRestoreCheckbox.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:self->_settingsRestoreCheckbox];
        NSButton *sites = [NSButton buttonWithTitle:@"Site Permissions…" target:self action:@selector(showPermissions:)];
        sites.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:sites];
        NSButton *data = [NSButton buttonWithTitle:@"Website Data…" target:self action:@selector(showSiteData:)];
        data.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:data];
        [data.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16].active = YES;
        [data.topAnchor constraintEqualToAnchor:self->_settingsRestoreCheckbox.bottomAnchor constant:18].active = YES;
        [sites.leadingAnchor constraintEqualToAnchor:data.trailingAnchor constant:8].active = YES;
        [sites.centerYAnchor constraintEqualToAnchor:data.centerYAnchor].active = YES;
        NSButton *security = [NSButton buttonWithTitle:@"Account & Security…" target:self action:@selector(showSecurity:)];
        security.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:security];
        [security.leadingAnchor constraintEqualToAnchor:sites.trailingAnchor constant:8].active = YES;
        [security.centerYAnchor constraintEqualToAnchor:sites.centerYAnchor].active = YES;
        NSButton *saveButton = [NSButton buttonWithTitle:@"Save" target:self action:@selector(settingsSave:)];
        saveButton.bezelStyle = NSBezelStyleTexturedRounded;
        saveButton.keyEquivalent = @"\r";
        saveButton.translatesAutoresizingMaskIntoConstraints = NO;
        NSButton *cancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(settingsCancel:)];
        cancelButton.bezelStyle = NSBezelStyleTexturedRounded;
        cancelButton.keyEquivalent = @"\033";
        cancelButton.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:saveButton];
        [root addSubview:cancelButton];
        [NSLayoutConstraint activateConstraints:@[
            [self->_settingsSearchField.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:156],
            [self->_settingsSearchField.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [self->_settingsSearchField.topAnchor constraintEqualToAnchor:root.topAnchor constant:14],
            [self->_settingsSearchField.heightAnchor constraintEqualToConstant:24],
            [self->_settingsZoomField.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:156],
            [self->_settingsZoomField.topAnchor constraintEqualToAnchor:root.topAnchor constant:58],
            [self->_settingsZoomField.widthAnchor constraintEqualToConstant:100],
            [self->_settingsZoomField.heightAnchor constraintEqualToConstant:24],
            [self->_settingsDownloadField.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:156],
            [self->_settingsDownloadField.trailingAnchor constraintEqualToAnchor:chooseButton.leadingAnchor constant:-8],
            [self->_settingsDownloadField.topAnchor constraintEqualToAnchor:root.topAnchor constant:102],
            [self->_settingsDownloadField.heightAnchor constraintEqualToConstant:24],
            [chooseButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [chooseButton.centerYAnchor constraintEqualToAnchor:self->_settingsDownloadField.centerYAnchor],
            [chooseButton.widthAnchor constraintEqualToConstant:84],
            [self->_settingsRestoreCheckbox.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:156],
            [self->_settingsRestoreCheckbox.topAnchor constraintEqualToAnchor:root.topAnchor constant:150],
            [saveButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [saveButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-14],
            [saveButton.widthAnchor constraintEqualToConstant:80],
            [cancelButton.trailingAnchor constraintEqualToAnchor:saveButton.leadingAnchor constant:-8],
            [cancelButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-14],
            [cancelButton.widthAnchor constraintEqualToConstant:80],
        ]];
    }
    _settingsPanel.subtitle = @"";
    DisplayPreferences(self);
    [self->_settingsPanel center];
    ShowWithoutActivation(self->_settingsPanel);
    if (!SettingsReady(self)) return;
    [_settingsPanel makeFirstResponder:_settingsSearchField];
    [self refreshPreferences];
}
- (void)refreshPreferences {
    if (!SettingsReady(self) || !_settingsSnapshot) return;
    NSPanel *host = _settingsPanel;
    NSDictionary *previous = _settingsSnapshot, *fields = SettingsFields(self);
    InteractionCheck current = TrackInteraction(self, host, nil);
    QueueUIRequest(Encoded(@{@"kind":@"settings_read"}), ^(NSDictionary *reply) {
        if (self->_settingsSnapshot != previous || self->_settingsPanel != host || !SettingsReady(self)) return;
        if (![reply[@"status"] isEqual:@"loaded"] || !ApplyPreferences(reply[@"preferences"])) {
            PanelNotice(host, @"Couldn’t refresh settings. Save will check again.");
        } else if (![previous isEqual:gSettings]) {
            if (current() && [fields isEqual:SettingsFields(self)]) DisplayPreferences(self);
            else PanelNotice(host, @"Settings changed elsewhere. Reopen to review the saved values.");
        }
    });
}
- (void)showMoreMenu:(NSButton *)sender {
    if (!BrowserWindowReady(self)) return;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"More"];
    // Reuse command labels, validation and keyboard equivalents from the menu bar.
    for (NSArray *group in @[@[@"showCookies:", @"showSiteData:", @"handoff:"],
                            @[@"zoomIn:", @"zoomOut:", @"actualSize:"],
                            @[@"showHistory:", @"showBookmarks:", @"showDownloads:", @"showWork:", @"showSaved:"]]) {
        if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
        for (NSString *name in group) {
            for (NSMenuItem *section in NSApp.mainMenu.itemArray) {
                if ([name isEqual:@"showWork:"] && ![section.submenu.title isEqual:@"Library"]) continue;
                NSInteger i = [section.submenu indexOfItemWithTarget:self andAction:NSSelectorFromString(name)];
                if (section.submenu && i >= 0) {
                    [menu addItem:[[section.submenu itemAtIndex:i] copy]];
                    break;
                }
            }
        }
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds)) inView:sender];
}
- (void)showChatMenu:(id)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Chat"];
    menu.autoenablesItems = NO;
    [menu addItem:[_pageThread copy]];
    [menu addItem:[_saveConversation copy]];
    NSButton *button = (NSButton *)sender;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, button.bounds.size.height) inView:button];
}
- (void)showHistory:(id)sender { [self openLibraryKind:@"history"]; }
- (void)showBookmarks:(id)sender { [self openLibraryKind:@"bookmarks"]; }
- (void)showDownloads:(id)sender { [self openLibraryKind:@"downloads"]; }
- (void)showWork:(id)sender { [self openLibraryKind:@"work"]; }
- (void)showSaved:(id)sender { [self openLibraryKind:@"saved"]; }
- (void)switchAgentView:(id)sender {
    if (ComposingText(_window)) { _workSwitcher.selectedSegment = _sideWork.hidden ? 0 : 1; return; }
    BOOL work = self->_workSwitcher.selectedSegment == 1;
    if (work && ![self leaveComposer]) { _workSwitcher.selectedSegment = 0; return; }
    self->_chatScroll.hidden = work;
    self->_sideWork.hidden = !work;
    self->_chatMenuButton.hidden = work;
    self->_contextScroll.hidden = work || !_activeTab.length;
    self->_chatStatus.hidden = work;
    self->_clipHost.hidden = work;
    self->_chatInput.hidden = work;
    self->_chatPrimary.hidden = work;
    self->_sharePageButton.hidden = work;
    if (work && !ActiveProfileIncognito(self)) SyncWorkInbox(self, YES);
    UpdateSideWork(self);
}
- (void)selectSideWork:(id)sender {
    [self->_sideWorkText.textStorage setAttributedString:WorkDetail(self, self->_sideWorkPicker.selectedItem.representedObject, YES)];
    [self->_sideWorkText scrollRangeToVisible:NSMakeRange(0, 0)];
}
- (NSMenu *)sideWorkMenu {
    NSDictionary *item = [self->_sideWorkPicker.selectedItem.representedObject copy];
    if (!item || !CurrentScopedWork(self,item) || gWorkLoadError) return nil;
    NSMenu *menu = [NSMenu new];
    if (![item[@"isPrivate"] boolValue]) {
        NSMenuItem *check = [menu addItemWithTitle:@"Check Result…" action:@selector(workCheckResult:) keyEquivalent:@""];
        check.target = self;
        check.representedObject = item;
        check.accessibilityHelp = @"Review the claim first. Reading open pages takes a separate action.";
        [menu addItem:NSMenuItem.separatorItem];
    }
    for (NSArray *choice in @[@[@"Approve", @"approved"],
            @[@"Request Changes…", @"changesRequested"], @[@"Discard…", @"discarded"], @[@"Done", @"done"]]) {
        if (!WorkCanPersonTransition(item, choice[1])) continue;
        NSMenuItem *option = [menu addItemWithTitle:choice[0] action:@selector(sideVerdict:) keyEquivalent:@""];
        option.target = self;
        option.representedObject = @{@"claim":item, @"decision":choice[1]};
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *open = [menu addItemWithTitle:@"Open in Library…" action:@selector(openSideClaim:) keyEquivalent:@""];
    open.target = self;
    open.representedObject = item;
    return menu;
}
- (void)reviewSideWork:(NSButton *)sender {
    if (!BrowserWindowReady(self) || ComposingText(_window)) return;
    [[self sideWorkMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.bounds.size.height) inView:sender];
}
- (void)sideVerdict:(NSMenuItem *)option {
    NSDictionary *selection = option.representedObject;
    NSDictionary *snapshot = selection[@"claim"];
    if (!BrowserWindowReady(self) || ComposingText(_window)) return;
    [self reviewItem:snapshot decision:selection[@"decision"]
        label:[option.title stringByReplacingOccurrencesOfString:@"…" withString:@""] window:self->_window];
}
- (void)openSideClaim:(id)sender {
    if (!BrowserWindowReady(self)) return;
    NSDictionary *snapshot = [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : nil;
    if (!CurrentScopedWork(self, snapshot) || ComposingText(_window) || _libraryPanel.attachedSheet || gWorkLoadError) return;
    self->_libraryQuery = @"";
    [self showWork:nil];
    for (NSUInteger i = 0; i < self->_libraryRows.count; i++) {
        if ([snapshot isEqual:self->_libraryRows[i]]) {
            [self->_libraryTable selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
            [self->_libraryTable scrollRowToVisible:i];
            break;
        }
    }
}
- (void)keepReply:(id)sender {
    NSWindow *host = self->_pageThreadPanel;
    if (gUiRequest || _retired || !ChosenWindow(host) || ![_pageThreadTabId isEqual:_activeTab]) return;
    NSDictionary *turn = LatestAnswer(PageSessionRecordForTab(self->_activeTab)[@"turns"]);
    if (![turn isEqual:_latestAnswer]) { RefreshPageThreadPanel(self); return; }
    BOOL private = ActiveProfileIncognito(self);
    NSString *tab = _activeTab;
    NSUInteger intent = _captureIntent;
    NSAlert *alert = [NSAlert new];
    alert.messageText = private ? @"Keep this reply in the private tab?" : @"Keep this reply in Work?";
    alert.informativeText = private ? @"Closing the tab discards the reply and any review." :
        @"The work inbox saves your question as a title and the latest reply as an unverified claim on this Mac. The page excerpt is excluded.";
    [alert addButtonWithTitle:@"Keep Reply"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse result) {
        if (result != NSAlertFirstButtonReturn) return;
        AfterSheet(self, host, alert.window, ^{
            if (intent != self->_captureIntent || ![tab isEqual:self->_activeTab] ||
                ![tab isEqual:self->_pageThreadTabId] || private != ActiveProfileIncognito(self)) return;
            if (gUiRequest || ![turn isEqual:LatestAnswer(PageSessionRecordForTab(tab)[@"turns"])]) {
                PanelNotice(host, @"The reply changed. Read it again before keeping it."); return;
            }
            NSDictionary *request = @{@"kind":@"keep_reply", @"turn":turn[@"id"], @"tab":tab,
                @"author":ConversationString(turn, @"recipientSessionID"), @"title":TruncateText(ConversationString(turn, @"question"), 200),
                @"answer":ConversationString(turn, @"answer"), @"is_private":@(private)};
            SubmitWork(self, host, request, nil);
        });
    }];
}
- (void)dismissWork:(id)sender { SyncWorkInbox(self, YES); }
- (void)showCompleted:(id)sender { RefreshLibraryTable(self); }
- (void)submitWorkReview:(NSString *)decision label:(NSString *)label {
    [self reviewItem:DisplayedWork(self) decision:decision label:label window:self->_libraryPanel];
}
- (void)reviewItem:(NSDictionary *)item decision:(NSString *)decision label:(NSString *)label window:(NSWindow *)host {
    item = [item copy];
    if (!item || !WorkCanPersonTransition(item, decision) || !CurrentScopedWork(self, item) ||
        gUiRequest || gWorkLoadError || _reviewSheet || _retired || !ChosenWindow(host)) return;
    NSUInteger intent = _captureIntent;
    BOOL private = [item[@"isPrivate"] boolValue];
    NSAlert *sheet = [NSAlert new];
    self->_reviewSheet = sheet;
    sheet.messageText = [NSString stringWithFormat:@"%@ · Revision %@", label, item[@"claimRevision"] ?: item[@"revision"]];
    sheet.informativeText = [NSString stringWithFormat:@"%@\n\n%@", TruncateText(ConversationString(item, @"title"), 200),
        private ? @"The agent can read your decision and note until you close this private tab." :
        [decision isEqual:@"discarded"] ? @"Discarding ends this review. The agent can no longer revise this item." :
        @"The agent can read your decision and note. This does not perform any page action."];
    NSTextField *note = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 310, 25)];
    note.placeholderString = @"Note for the agent (optional)";
    note.accessibilityLabel = @"Review note";
    sheet.accessoryView = note;
    sheet.window.initialFirstResponder = note;
    NSButton *confirm = [sheet addButtonWithTitle:label];
    if ([decision isEqual:@"discarded"]) confirm.hasDestructiveAction = YES;
    sheet.informativeText = [sheet.informativeText stringByAppendingFormat:@"\n\nSite outcome unverified. %@", WorkAdvice];
    confirm.keyEquivalent = @"";
    [sheet addButtonWithTitle:@"Cancel"].keyEquivalent = @"\e";
    [sheet beginSheetModalForWindow:host completionHandler:^(NSModalResponse result) {
        self->_reviewSheet = nil;
        if (result != NSAlertFirstButtonReturn) return;
        AfterSheet(self, host, sheet.window, ^{
            if (intent != self->_captureIntent || private != ActiveProfileIncognito(self)) return;
            if (gUiRequest || !CurrentScopedWork(self, item)) {
                PanelNotice(host, @"The work changed. Review the current claim and try again.");
                return;
            }
            NSMutableDictionary *request = [@{@"id":item[@"id"], @"author":item[@"authorSessionID"] ?: @"",
                @"decision":decision, @"note":note.stringValue, @"expected_revision":item[@"revision"],
                @"claim_revision":item[@"claimRevision"] ?: item[@"revision"]} mutableCopy];
            if (private) request[@"private_item"] = item;
            SubmitWork(self, host, request, item);
        });
    }];
}
- (void)workCheckResult:(id)sender {
    BOOL side = [sender isKindOfClass:NSMenuItem.class];
    NSDictionary *item = side ? [sender representedObject] : DisplayedWork(self);
    if (!item || gLocked || gClosed || _retired || gWorkLoadError || ActiveProfileIncognito(self) ||
        !CurrentScopedWork(self,item) || (side && (!BrowserWindowReady(self) || ComposingText(_window) ||
        ![item isEqual:_sideWorkPicker.selectedItem.representedObject]))) return;
    _observationWorkId = item[@"id"];
    _observationGeneration = WorkGeneration(item);
    _observationProfile = _space[@"profileId"];
    if (!self->_observationPanel) {
        self->_observationPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 580, 520)
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
            backing:NSBackingStoreBuffered defer:NO];
        self->_observationPanel.title = @"Check Result";
        self->_observationPanel.releasedWhenClosed = NO;
        self->_observationPanel.minSize = NSMakeSize(460, 360);
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 580, 520)];
        self->_observationPanel.contentView = root;
        self->_observationClaim = [NSTextField labelWithString:@""];
        self->_observationClaim.translatesAutoresizingMaskIntoConstraints = NO;
        self->_observationClaim.lineBreakMode = NSLineBreakByWordWrapping;
        self->_observationClaim.maximumNumberOfLines = 5;
        self->_observationClaim.cell.wraps = YES;
        self->_observationClaim.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
        self->_observationClaim.textColor = NSColor.labelColor;
        [self->_observationClaim setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [root addSubview:self->_observationClaim];
        self->_observationPhrase = [[NSTextField alloc] initWithFrame:NSZeroRect];
        self->_observationPhrase.translatesAutoresizingMaskIntoConstraints = NO;
        self->_observationPhrase.placeholderString = @"Find text on the page (optional)";
        [self->_observationPhrase setAccessibilityLabel:@"Find text on the page"];
        self->_observationPhrase.accessibilityHelp = @"A match only means the words appeared on the page.";
        [root addSubview:self->_observationPhrase];
        NSButton *checkButton = [NSButton buttonWithTitle:@"Check Result" target:self action:@selector(runWorkCheck:)];
        _observationCheck = checkButton;
        checkButton.accessibilityHelp = checkButton.toolTip = @"Read rendered text in open pages in this window. This cannot confirm what the site saved.";
        checkButton.bezelStyle = NSBezelStyleTexturedRounded;
        checkButton.translatesAutoresizingMaskIntoConstraints = NO;
        checkButton.keyEquivalent = @"\r";
        [root addSubview:checkButton];
        self->_observationStatus = [NSTextField labelWithString:@""];
        self->_observationStatus.translatesAutoresizingMaskIntoConstraints = NO;
        self->_observationStatus.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        self->_observationStatus.textColor = NSColor.secondaryLabelColor;
        self->_observationStatus.lineBreakMode = NSLineBreakByTruncatingTail;
        [root addSubview:self->_observationStatus];
        NSScrollView *scroll = [NSTextView scrollableTextView];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.borderType = NSBezelBorder;
        self->_observationText = scroll.documentView;
        self->_observationText.editable = NO;
        self->_observationText.selectable = YES;
        self->_observationText.richText = NO;
        self->_observationText.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
        self->_observationText.textColor = NSColor.labelColor;
        self->_observationText.backgroundColor = NSColor.textBackgroundColor;
        self->_observationText.textContainerInset = NSMakeSize(8, 8);
        [self->_observationText setAccessibilityLabel:@"Check Result · Local page text"];
        [root addSubview:scroll];
        NSButton *closeButton = [NSButton buttonWithTitle:@"Close" target:self action:@selector(closeObservation:)];
        closeButton.bezelStyle = NSBezelStyleTexturedRounded;
        closeButton.translatesAutoresizingMaskIntoConstraints = NO;
        closeButton.keyEquivalent = @"\e";
        [root addSubview:closeButton];
        _observationPanel.initialFirstResponder = _observationText;
        _observationText.nextKeyView = _observationPhrase;
        _observationPhrase.nextKeyView = checkButton;
        checkButton.nextKeyView = closeButton;
        closeButton.nextKeyView = _observationText;
        [NSLayoutConstraint activateConstraints:@[
            [self->_observationClaim.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [self->_observationClaim.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [self->_observationClaim.topAnchor constraintEqualToAnchor:root.topAnchor constant:14],
            [self->_observationPhrase.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [self->_observationPhrase.topAnchor constraintEqualToAnchor:self->_observationClaim.bottomAnchor constant:12],
            [self->_observationPhrase.heightAnchor constraintEqualToConstant:24],
            [checkButton.leadingAnchor constraintEqualToAnchor:self->_observationPhrase.trailingAnchor constant:8],
            [checkButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [checkButton.centerYAnchor constraintEqualToAnchor:self->_observationPhrase.centerYAnchor],
            [checkButton.widthAnchor constraintEqualToConstant:120],
            [self->_observationStatus.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [self->_observationStatus.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [self->_observationStatus.topAnchor constraintEqualToAnchor:self->_observationPhrase.bottomAnchor constant:10],
            [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [scroll.topAnchor constraintEqualToAnchor:self->_observationStatus.bottomAnchor constant:8],
            [scroll.bottomAnchor constraintEqualToAnchor:closeButton.topAnchor constant:-10],
            [closeButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [closeButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [closeButton.widthAnchor constraintEqualToConstant:80],
        ]];
    }
    NSDictionary *existing = LocalCheck(self,item);
    NSString *existingPhrase = [existing[@"checkedPhrase"] isKindOfClass:NSString.class] ? existing[@"checkedPhrase"] : @"";
    self->_observationPhrase.stringValue = existingPhrase;
    RefreshObservationPanel(self);
    [_observationText scrollRangeToVisible:NSMakeRange(0,0)];
    [self->_observationPanel center];
    ShowWithoutActivation(self->_observationPanel);
}
- (void)runWorkCheck:(id)sender {
    NSString *wid = self->_observationWorkId ?: @"";
    if (!wid.length) return;
    NSDictionary *item = ReviewedClaim(self);
    if (!item || ![item[@"tabIDs"] count]) { RefreshObservationPanel(self); return; }
    if (!PanelReady(self,_observationPanel) || ComposingText(_observationPanel)) return;
    NSString *generation = WorkGeneration(item);
    if (!gWorkObservationTokens) gWorkObservationTokens = [NSMutableDictionary dictionary];
    NSNumber *token = @([gWorkObservationTokens[wid] integerValue] + 1);
    gWorkObservationTokens[wid] = token;
    NSString *rawPhrase = self->_observationPhrase.stringValue ?: @"";
    NSString *phrase = rawPhrase.length > 500 ? TruncateText(rawPhrase, 500) : rawPhrase;
    NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
    NSMutableDictionary *obs = [@{
        @"workId": wid, @"window":_windowId, @"profile":_observationProfile,
        @"generation": generation,
        @"checkedPhrase": phrase,
        @"checkedAt": now,
        @"referencedCount": @0,
        @"pages": [NSMutableArray array],
        @"note": @""
    } mutableCopy];
    NSArray *rawRefs = [item[@"tabIDs"] isKindOfClass:NSArray.class] ? item[@"tabIDs"] : @[];
    NSMutableArray<NSString *> *tabIds = [NSMutableArray array];
    for (id ref in rawRefs) {
        if (![ref isKindOfClass:NSString.class] || !((NSString *)ref).length) continue;
        if (![tabIds containsObject:ref]) [tabIds addObject:ref];
    }
    obs[@"referencedCount"] = @(tabIds.count);
    if (!tabIds.count) {
        obs[@"note"] = @"This work item has no referenced pages to check.";
        StoreWorkObservation(wid, obs);
        RefreshObservationPanel(self);
        return;
    }
    NSUInteger limit = MIN(tabIds.count, (NSUInteger)8);
    if (tabIds.count > limit) obs[@"note"] = [NSString stringWithFormat:@"Only the first %lu referenced pages were checked.", (unsigned long)limit];
    NSMutableArray *slots = [NSMutableArray arrayWithCapacity:limit];
    for (NSUInteger i = 0; i < limit; i++) [slots addObject:[NSNull null]];
    __block NSUInteger pending = limit;
    __block BOOL finished = NO;
    void (^finish)(void) = ^{
        if (finished || pending > 0) return;
        finished = YES;
        if (![gWorkObservationTokens[wid] isEqual:token]) return;
        NSDictionary *latest = FindWorkItem(wid);
        if (!latest || ![WorkGeneration(latest) isEqual:generation] || self->_retired || gLocked || gClosed ||
            gWorkLoadError || ActiveProfileIncognito(self) || ![obs[@"profile"] isEqual:self->_space[@"profileId"]]) return;
        NSMutableArray *finalPages = [NSMutableArray array];
        for (id page in slots) if ([page isKindOfClass:NSDictionary.class]) [finalPages addObject:page];
        obs[@"pages"] = finalPages;
        StoreWorkObservation(wid, obs);
        RefreshCheckViews();
    };
    NSString *script = @"(function(){var t=document.body?(document.body.innerText||''):'';var cap=t.slice(0,8000);return JSON.stringify({url:location.href||'',text:cap,truncated:t.length>8000,total:t.length,ready:document.readyState||''});})()";
    for (NSUInteger i = 0; i < limit; i++) {
        NSString *tid = tabIds[i];
        NSNumber *capturedAt = @([[NSDate date] timeIntervalSince1970]);
        NSDictionary *owner = FindTabOwner(tid);
        if (![owner[@"windowId"] isEqual:_windowId] || ![owner[@"profileId"] isEqual:_observationProfile]) {
            slots[i] = @{@"tabId": tid, @"status": @"unavailable", @"reason": @"The tab is not available in this window.", @"capturedAt": capturedAt};
            pending -= 1;
            continue;
        }
        if ([owner[@"isIncognito"] boolValue]) {
            slots[i] = @{@"tabId": tid, @"status": @"unavailable", @"reason": @"Private profile tabs are not read.", @"capturedAt": capturedAt};
            pending -= 1;
            continue;
        }
        WKWebView *web = gViews[tid];
        if (!WebDestination(web.URL.absoluteString) || TransientAddress(web.URL.absoluteString) || web.loading) {
            slots[i] = @{@"tabId": tid, @"status": @"unavailable", @"reason": @"No eligible web page is loaded.", @"capturedAt": capturedAt};
            pending -= 1;
            continue;
        }
        NSString *expectedProfile = owner[@"profileId"] ?: @"";
        NSString *expectedSpace = owner[@"spaceId"] ?: @"";
        NSString *beforeURL = web.URL.absoluteString ?: @"";
        NSNumber *document = gTabDocumentVersions[tid] ?: @0;
        [web evaluateJavaScript:script inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id result, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSNumber *doneAt = @([[NSDate date] timeIntervalSince1970]);
                NSDictionary *page = nil;
                NSDictionary *nowOwner = FindTabOwner(tid);
                WKWebView *nowWeb = gViews[tid];
                BOOL sameOwner = [nowOwner[@"windowId"] isEqual:self->_windowId] && [nowOwner[@"profileId"] ?: @"" isEqual:expectedProfile] &&
                    [nowOwner[@"spaceId"] ?: @"" isEqual:expectedSpace] && ![nowOwner[@"isIncognito"] boolValue];
                if (error) {
                    page = @{@"tabId": tid, @"status": @"unavailable", @"reason": @"The page could not be read.", @"capturedAt": doneAt};
                } else if (nowWeb != web || !sameOwner) {
                    page = @{@"tabId": tid, @"status": @"unavailable", @"reason": @"The tab or profile changed while it was being read.", @"capturedAt": doneAt};
                } else if (![result isKindOfClass:NSString.class]) {
                    page = @{@"tabId": tid, @"status": @"unavailable", @"reason": @"The page returned no readable text.", @"capturedAt": doneAt};
                } else {
                    NSData *data = [(NSString *)result dataUsingEncoding:NSUTF8StringEncoding];
                    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                    if (![parsed isKindOfClass:NSDictionary.class]) {
                        page = @{@"tabId": tid, @"status": @"unavailable", @"reason": @"The page returned no readable text.", @"capturedAt": doneAt};
                    } else {
                        NSString *url = [parsed[@"url"] isKindOfClass:NSString.class] ? parsed[@"url"] : @"";
                        NSString *text = [parsed[@"text"] isKindOfClass:NSString.class] ? parsed[@"text"] : @"";
                        NSString *nowURL = nowWeb.URL.absoluteString ?: @"";
                        BOOL readyLoading = [parsed[@"ready"] isEqual:@"loading"];
                        BOOL urlChanged = (beforeURL.length && url.length && ![beforeURL isEqualToString:url]) ||
                            (beforeURL.length && nowURL.length && ![beforeURL isEqualToString:nowURL]);
                        if (![document isEqual:gTabDocumentVersions[tid] ?: @0] || nowWeb.loading || readyLoading || urlChanged) {
                            page = @{@"tabId": tid, @"status": @"changed", @"reason": @"The page was loading or changed address while it was being read.", @"capturedAt": doneAt};
                        } else {
                            if (text.length > 8000) text = TruncateText(text, 8000);
                            BOOL truncated = [parsed[@"truncated"] boolValue] || text.length >= 8000;
                            NSNumber *matched = nil;
                            if (phrase.length) matched = @([text containsString:phrase]);
                            NSMutableDictionary *pm = [@{
                                @"tabId": tid,
                                @"status": @"captured",
                                @"origin": WebOrigin(web.URL),
                                @"text": text,
                                @"truncated": @(truncated),
                                @"total": [parsed[@"total"] isKindOfClass:NSNumber.class] ? parsed[@"total"] : @(text.length),
                                @"capturedAt": doneAt,
                                @"historical": @NO
                            } mutableCopy];
                            if (matched) pm[@"matched"] = matched;
                            page = pm;
                        }
                    }
                }
                if (i < slots.count) slots[i] = page ?: @{@"tabId": tid, @"status": @"unavailable", @"reason": @"The page could not be read.", @"capturedAt": doneAt};
                pending -= 1;
                finish();
            });
        }];
    }
    finish();
}
- (void)closeObservation:(id)sender {
    if (self->_observationPanel) [self->_observationPanel orderOut:nil];
}
- (void)showPageThread:(id)sender {
    if ([TabForAction(self,sender) isEqual:_activeTab]) OpenPageThreadPanel(self);
}
- (void)shareTabWithAgent:(id)sender {
    if ([TabForAction(self,sender) isEqual:_activeTab]) ReviewTabConsent(self, NO);
}
- (void)takeOverTab:(id)sender {
    if (sender == gTakeTab && (!gTakeTab.enabled || ActiveProfileIncognito(self) || !_activeTab.length || gRevokedShares[_activeTab] ||
        ![gTakeTab.representedObject[@"previous"] isEqual:ShareInRoot(LoadCooperationRoot(),_activeTab)])) return;
    ApplyTabControl(self, sender, @"takeover");
}
- (void)stopSharingTab:(id)sender {
    ApplyTabControl(self, sender, @"stop");
}
- (void)handbackTabWithNote:(id)sender {
    if ([TabForAction(self,sender) isEqual:_activeTab]) ReviewTabConsent(self, YES);
}
- (void)togglePauseAgentShares:(id)sender {
    if (sender == gPauseSharing && (!gPauseSharing.enabled || ActiveProfileIncognito(self) ||
        ![gPauseSharing.representedObject[@"action"] isEqual:@"pause"])) return;
    ApplyTabControl(self, sender, nil);
}
- (void)closePageThread:(id)sender {
    if (self->_pageThreadPanel) [self->_pageThreadPanel orderOut:nil];
}
- (void)followUp:(id)sender {
    NSPanel *host = _pageThreadPanel;
    if (_retired || !ChosenWindow(host) || _window.miniaturized || _window.attachedSheet || _pageConsent ||
        _markup || _chooser || ![_pageThreadTabId isEqual:_activeTab] || !_latestAnswer) return;
    NSDictionary *turn = LatestAnswer(PageSessionRecordForTab(self->_activeTab)[@"turns"]);
    if (![turn isEqual:_latestAnswer]) {
        RefreshPageThreadPanel(self);
        PanelNotice(host, @"The reply changed. Review it before following up.");
        return;
    }
    NSDictionary *ctx = turn[@"context"];
    NSDictionary *recipient = PersonRecipient(ConversationString(turn, @"recipientSessionID"));
    if (![ctx isKindOfClass:NSDictionary.class]) {
        PanelNotice(host, @"Start a new question from the page.");
        return;
    }
    if (ctx[@"snip"]) {
        if (![ctx[@"text"] length]) {
            PanelNotice(host, @"The image expired. Use Snip to review a new one.");
            return;
        }
        NSMutableDictionary *remaining = [ctx mutableCopy];
        [remaining removeObjectForKey:@"snip"];
        ctx = remaining;
    }
    WKWebView *web = gViews[self->_activeTab];
    NSUInteger intent = ++self->_captureIntent;
    if (!recipient || !CaptureCurrent(self, ctx, web, intent)) {
        PanelNotice(host, @"Page or agent changed. Start a new question from the page.");
        return;
    }
    BOOL revise = sender && sender == self->_reviseButton;
    NSDictionary *revision = nil;
    if (revise) {
        NSRange range = self->_pageThreadText.selectedRange;
        if (!range.length || self->_latestAnswerRange.location == NSNotFound ||
            NSMaxRange(self->_latestAnswerRange) > self->_pageThreadText.string.length ||
            ![[self->_pageThreadText.string substringWithRange:self->_latestAnswerRange] isEqual:turn[@"answer"]] ||
            !NSEqualRanges(NSIntersectionRange(range, self->_latestAnswerRange), range) ||
            !NSEqualRanges([self->_pageThreadText.string rangeOfComposedCharacterSequencesForRange:range], range)) {
            PanelNotice(host, @"Select a passage within the latest reply.");
            return;
        }
        revision = @{@"answerMode":@"replace_passage", @"revisionOf":turn[@"id"],
            @"targetQuote":[self->_pageThreadText.string substringWithRange:range],
            @"startUTF16":@(range.location - self->_latestAnswerRange.location), @"lengthUTF16":@(range.length)};
    }
    host.subtitle = @"";
    CrabShareEditor *editor = PageRequestEditor(self, ctx, web, intent);
    editor.reviewedAnswer = turn;
    editor.fixedRecipient = recipient;
    editor.revision = revision;
    [editor present];
}
- (void)showCancelTurnMenu:(id)sender {
    if (!PanelReady(self, _pageThreadPanel) || ![_activeTab isEqual:_pageThreadTabId]) return;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Cancel Request"];
    NSDictionary *session = PageSessionRecordForTab(self->_pageThreadTabId ?: @"");
    NSArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? session[@"turns"] : @[];
    for (NSDictionary *turn in turns) {
        if (![turn isKindOfClass:NSDictionary.class]) continue;
        if (!WaitingTurn(turn) || !ConversationString(turn, @"id").length) continue;
        NSString *question = SingleLineLabel(RequestSummary(turn), 60);
        NSString *title = question.length ? [NSString stringWithFormat:@"Cancel: %@", question] : @"Cancel waiting request";
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(cancelTurnFromMenu:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = turn.copy;
        [menu addItem:item];
    }
    if (!menu.itemArray.count) {
        NSMenuItem *none = [[NSMenuItem alloc] initWithTitle:@"No waiting requests" action:nil keyEquivalent:@""];
        none.enabled = NO;
        [menu addItem:none];
    }
    NSButton *button = [sender isKindOfClass:NSButton.class] ? (NSButton *)sender : nil;
    if (button) [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, button.bounds.size.height) inView:button];
}
- (void)cancelTurnFromMenu:(id)sender {
    if (!PanelReady(self, _pageThreadPanel) || ![_activeTab isEqual:_pageThreadTabId]) return;
    NSDictionary *reviewed = [sender isKindOfClass:NSMenuItem.class] ? ((NSMenuItem *)sender).representedObject : nil;
    if (![reviewed isKindOfClass:NSDictionary.class]) return;
    NSString *error = CancelPersonTurn(self, reviewed);
    if (error.length) PanelNotice(_pageThreadPanel, error);
    else _pageThreadPanel.subtitle = @"";
    RefreshTabRows(self,_activeTab);
    RefreshPageThreadPanel(self);
}
- (void)workApprove:(id)sender { [self submitWorkReview:@"approved" label:@"Approve"]; }
- (void)workChanges:(id)sender { [self submitWorkReview:@"changesRequested" label:@"Request Changes"]; }
- (void)workDiscard:(id)sender { [self submitWorkReview:@"discarded" label:@"Discard"]; }
- (void)workDone:(id)sender { [self submitWorkReview:@"done" label:@"Done"]; }
- (void)handoff:(id)sender { BeginHandoff(self); }
@end

static void SelectTab(CrabWindowController *ui, NSString *tabId) {
    if (!tabId.length || ui->_retired || !TabForId(ui, tabId)) return;
    if (ui->_activeTab && ![ui->_activeTab isEqual:tabId] && ui->_address.currentEditor) [ui->_window makeFirstResponder:nil];
    if (!ActiveProfileIncognito(ui)) WorkspaceChanged();
    DismissChooser(ui,NO);
    if (![ui->_activeTab isEqual:tabId]) DismissFind(ui);
    if (![ui->_activeTab isEqual:tabId]) EndHandoff(ui);
    if (ui->_chatInput && ![ui->_activeTab isEqual:tabId]) {
        if (ui->_activeTab.length) {
            if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
            gChatDrafts[ui->_activeTab] = ui->_chatInput.stringValue ?: @"";
            // Tab shortcuts focus the destination page only after this field
            // has been filled with the destination draft.
            CrabReplyField *field = (id)ui->_chatInput;
            if (field.currentEditor) [field rememberSelection:(id)field.currentEditor];
        }
        NSString *draft = gChatDrafts ? gChatDrafts[tabId] : nil;
        ui->_chatInput.stringValue = [draft isKindOfClass:NSString.class] ? draft : @"";
        FitChatDraft(ui);
    }
    if (![ui->_activeTab isEqual:tabId]) {
        ui->_window.subtitle = @"";
        if (ui->_activeTab) [(CrabWebView *)gViews[ui->_activeTab] clearLinkInput];
        StopMarkup(ui);
        [ui->_pageConsent close];
        ui->_chatRaw = nil;
        ui->_captureIntent++;
    }
    ui->_activeTab = tabId;
    RefreshWorkScope(ui);
    RefreshChatPane(ui);
    NSDictionary *tab = TabForId(ui, tabId);
    for (NSString *pid in ui->_paneItems) {
        if ([ui->_paneItems[pid] isEqual:tabId]) { ui->_activePane = pid; break; }
    }
    if (ui->_activePane.length && tab) ui->_paneItems[ui->_activePane] = tabId;
    SyncTabSelection(ui,NO);
    AttachPaneItems(ui);
    if (ui->_setupPanel.visible) [ui->_setupPanel refresh];
    if (!ui->_address.currentEditor) UpdateAddress(ui);
    UpdateWindowTitle(ui);
    UpdateNavigationBanner(ui);
    UpdateControlAvailability(ui);
    RefreshChatContextStrip(ui);
    UpdateChatSaveButton(ui);
}

static void AssignTabToPane(CrabWindowController *ui, NSString *paneId, NSString *tabId) {
    if (!paneId.length || !tabId.length || !TabForId(ui, tabId)) return;
    if (!ui->_paneViews[paneId]) return;
    NSString *targetItem = ui->_paneItems[paneId] ?: @"";
    NSString *sourcePane = nil;
    for (NSString *pid in ui->_paneItems.allKeys) {
        if ([pid isEqual:paneId]) continue;
        if ([ui->_paneItems[pid] isEqual:tabId]) { sourcePane = pid; break; }
    }
    if (sourcePane.length) {
        ui->_paneItems[sourcePane] = targetItem;
    } else {
        for (NSString *pid in ui->_paneItems.allKeys) {
            if (![pid isEqual:paneId] && [ui->_paneItems[pid] isEqual:tabId]) ui->_paneItems[pid] = @"";
        }
    }
    ui->_paneItems[paneId] = tabId;
    ui->_activePane = paneId;
    SelectTab(ui, tabId);
}

static void SplitTab(CrabWindowController *ui, NSString *tid, BOOL rowSplit) {
    if (!tid.length || !ui->_activeTab.length || !TabForId(ui,tid)) return;
    if (!ui->_activePane.length || !ui->_paneViews[ui->_activePane]) {
        PanelNotice(ui->_window, @"Select a pane to split");
        return;
    }
    // Splitting the selected page opens a copy. Placing a different tab
    // beside it reuses the original view, history and form state.
    BOOL duplicate = [tid isEqual:ui->_activeTab];
    if (duplicate) {
        NSString *url = CommittedAddress(gViews[tid]) ?: TabForId(ui,tid)[@"url"] ?: @"about:blank";
        NSMutableDictionary *tab = BlankTab(TransientAddress(url) ? @"about:blank" : url);
        [ui->_tabs addObject:tab];
        [ui->_table noteNumberOfRowsChanged];
        tid = tab[@"id"];
    } else if ([ui->_paneItems.allValues containsObject:tid]) return;
    NSString *newPane = UniqueUIId(@"pn");
    ui->_paneItems[newPane] = tid;
    ui->_layout = InsertSplit(ui->_layout, ui->_activePane, newPane, rowSplit);
    ui->_space[@"layout"] = ui->_layout;
    CreatePaneView(ui, newPane);
    if (duplicate) SelectTab(ui,tid);
    else AttachPaneItems(ui);
    SaveActiveSpaceState(ui);
}

static void BuildAndSelectForSpace(CrabWindowController *ui) {
    // Hide-other-panes is presentation state for the current space only.
    ui->_otherPanesHidden = NO;
    BuildPaneHost(ui);
    [ui->_table reloadData];
    NSString *preferred = ui->_space[@"active"] ?: @"";
    if (preferred.length && TabForId(ui, preferred)) SelectTab(ui, preferred);
    else if (ui->_tabs.count && !ui->_space[@"active"]) SelectTab(ui, ui->_tabs[0][@"id"]);
    else {
        ui->_activeTab = nil;
        [ui->_table deselectAll:nil];
        AttachPaneItems(ui);
        if (ui->_setupPanel.visible) [ui->_setupPanel refresh];
        UpdateAddress(ui);
        UpdateWindowTitle(ui);
        UpdateNavigationBanner(ui);
        UpdateControlAvailability(ui);
        UpdateChatSaveButton(ui);
    }
    RefreshChatContextStrip(ui);
    UpdateProfilePopup(ui);
}

static void SwitchToSpace(CrabWindowController *ui, NSMutableDictionary *space) {
    if (!space || space == ui->_space || ![space[@"windowId"] isEqual:ui->_windowId]) return;
    EndHandoff(ui);
    CloseSecurityFor(ui);
    CloseSiteDataFor(ui);
    SaveActiveSpaceState(ui);
    if (ui->_activeTab.length && ui->_chatInput) {
        if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
        gChatDrafts[ui->_activeTab] = ui->_chatInput.stringValue ?: @"";
    }
    ClearPagePresentation(ui);
    if (![ui->_space[@"profileId"] isEqual:space[@"profileId"]] && ui->_libraryPanel) {
        NSPanel *panel = ui->_libraryPanel;
        if (panel.attachedSheet) [panel endSheet:panel.attachedSheet returnCode:NSModalResponseCancel];
        [panel orderOut:nil];
        panel.subtitle = @"";
        [ui->_librarySearch abortEditing];
        ui->_libraryQuery = ui->_librarySearch.stringValue = @"";
        ui->_libraryRows = @[];
        [ui->_libraryTable deselectAll:nil];
        [ui->_libraryTable reloadData];
        UpdateLibraryButtons(ui);
    }
    if (ActiveProfileIncognito(ui) && [ui->_libraryKind isEqual:@"work"]) {
        ui->_libraryQuery = ui->_librarySearch.stringValue = @"";
        if (ui->_reviewSheet) [ui->_reviewSheet.window.sheetParent endSheet:ui->_reviewSheet.window returnCode:NSAlertSecondButtonReturn];
    }
    ui->_space = space;
    ui->_tabs = ui->_space[@"tabs"];
    ui->_paneItems = ui->_space[@"panes"];
    ui->_layout = ui->_space[@"layout"] ?: @{@"kind": @"pane", @"paneID": @"pn_main"};
    ui->_profileUUID = ui->_space[@"profileUUID"] ?: @"";
    ui->_activeTab = nil;
    RefreshWorkScope(ui);
    ui->_activePane = ui->_space[@"activePane"] ?: ui->_paneItems.allKeys.firstObject ?: @"";
    if (!ui->_paneItems.count) {
        NSString *pid = ui->_activePane.length ? ui->_activePane : @"pn_main";
        ui->_paneItems[pid] = @"";
        ui->_layout = @{@"kind": @"pane", @"paneID": pid};
        ui->_activePane = pid;
    }
    BuildAndSelectForSpace(ui);
}

static NSButton *ToolbarIconButton(NSString *symbol, NSString *label, id target, SEL action) {
    NSImage *image = SymbolImage(symbol, label, 13, NSFontWeightMedium, NSColor.controlTextColor);
    NSButton *button = [NSButton buttonWithImage:image target:target action:action];
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.showsBorderOnlyWhileMouseInside = YES;
    button.imagePosition = NSImageOnly;
    button.toolTip = label;
    [button setAccessibilityLabel:label];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.widthAnchor constraintEqualToConstant:32].active = YES;
    [button.heightAnchor constraintEqualToConstant:32].active = YES;
    return button;
}

static void CancelProxyReplies(void) {
    // AppKit owns pending WebKit calls. The worker owns the final close
    // once a reply is being sent, including while a slow reader is blocked.
    for (NSNumber *key in gAgentProxyWaiting) close(key.intValue);
    [gAgentProxyWaiting removeAllObjects];
    @synchronized (gAgentProxyWriting) {
        for (NSNumber *key in gAgentProxyWriting) shutdown(key.intValue, SHUT_RDWR);
    }
}

static void ShutdownAgentProxy(void) {
    CancelProxyReplies();
    if (gAgentProxyClients) {
        for (NSNumber *key in gAgentProxyClients.allKeys) close(key.intValue);
        [gAgentProxyClients removeAllObjects];
    }
    if (gAgentProxyListenFd >= 0) {
        close(gAgentProxyListenFd);
        gAgentProxyListenFd = -1;
    }
    if (gAgentProxySocketPath.length) {
        unlink([gAgentProxySocketPath fileSystemRepresentation]);
        gAgentProxySocketPath = nil;
    }
    if (gAgentProxyTokenPath.length) {
        unlink([gAgentProxyTokenPath fileSystemRepresentation]);
        gAgentProxyTokenPath = nil;
    }
    gAgentProxyToken = nil;
}

// This route has no tab-control verbs. It crosses the authenticated local
// socket only and never serializes a private conversation into a store.
static NSDictionary *PrivateRequestCommand(NSDictionary *args) {
    NSString *sid = ConversationString(args, @"sessionID");
    NSString *op = ConversationString(args, @"operation");
    NSString *key = ConversationString(args, @"key");
    // A temporary SSE interruption stops new deliveries. An already addressed
    // private request still belongs to its authenticated session.
    if (!sid.length) return nil;
    if ([op isEqual:@"withdraw"]) {
        // Retirement can race Pause or disconnect. It can remove only
        // this recipient's own question and never returns the answer.
        if (![gPrivateQuestions[key][@"sessionID"] isEqual:sid]) return nil;
        [gPrivateQuestions removeObjectForKey:key];
        PageRequestsChanged();
        return @{@"cancelled":@YES};
    }
    if ([LoadCooperationRoot()[@"agentsPaused"] boolValue]) return nil;
    BOOL connected = NO;
    for (NSDictionary *s in ConnectedAgentSessions()) {
        if ([s[@"id"] isEqual:sid] && CanAnswerQuestions(s)) { connected = YES; break; }
    }
    if (!connected) return nil;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if ([op isEqual:@"snip"]) return SentSnipForRecipient(sid, key, now);
    if ([op isEqual:@"reply"]) {
        NSDictionary *event = gPrivateQuestions[key];
        if (![event[@"sessionID"] isEqual:sid] || [event[@"expiresAt"] doubleValue] <= now) return @{@"cancelled":@YES};
        if (!event[@"reply"]) return @{};
        [gPrivateQuestions removeObjectForKey:key];
        if (event[@"reply"] == NSNull.null) return @{@"dismissed":@YES};
        return @{@"answer":event[@"reply"]};
    }
    if ([op isEqual:@"prompt"] || [op isEqual:@"list_work"] || [op isEqual:@"submit_work"]) {
        NSDictionary *page = gPrivatePageSessions[key];
        BOOL authorized = NO;
        for (NSDictionary *turn in page[@"turns"]) {
            if ([turn[@"recipientSessionID"] isEqual:sid] && (WaitingTurn(turn) || [turn[@"state"] isEqual:@"answered"])) authorized = YES;
        }
        if (!authorized || ![page[@"isPrivate"] boolValue]) return nil;
        if ([op isEqual:@"list_work"]) {
            NSMutableArray *own = [NSMutableArray array];
            for (NSDictionary *item in gPrivateWork[key]) if ([item[@"authorSessionID"] isEqual:sid]) [own addObject:item];
            return @{@"items":own};
        }
        NSData *data = [ConversationString(args, @"changes") dataUsingEncoding:NSUTF8StringEncoding];
        id event = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([op isEqual:@"submit_work"]) {
            if (![event isKindOfClass:NSDictionary.class] || ![event[@"authorSessionID"] isEqual:sid] ||
                ![ConversationString(event, @"id") hasPrefix:@"work_private_"] || ![event[@"isPrivate"] isEqual:@YES] ||
                ![@[@"drafted", @"running", @"readyForReview"] containsObject:event[@"state"]] ||
                ![event[@"tabIDs"] isEqual:@[page[@"tabId"]]] || !ConversationString(event, @"title").length ||
                ![event[@"summary"] isKindOfClass:NSString.class]) return nil;
            NSMutableArray *items = [gPrivateWork[key] mutableCopy] ?: [NSMutableArray array];
            NSUInteger idx = [items indexOfObjectPassingTest:^BOOL(NSDictionary *old, NSUInteger i, BOOL *stop) {
                (void)i; (void)stop; return [old[@"id"] isEqual:event[@"id"]];
            }];
            if (idx == NSNotFound) {
                if (![event[@"revision"] isEqual:@1] || items.count >= 100) return nil;
                [items addObject:event];
            } else {
                NSDictionary *old = items[idx];
                if (![old[@"authorSessionID"] isEqual:sid] ||
                    [event[@"revision"] unsignedLongLongValue] != [old[@"revision"] unsignedLongLongValue] + 1 ||
                    [event[@"claimRevision"] unsignedLongLongValue] != [old[@"claimRevision"] unsignedLongLongValue] + 1) return nil;
                items[idx] = event;
            }
            if ([NSJSONSerialization dataWithJSONObject:items options:0 error:nil].length > 4 * 1024 * 1024) return @{@"full":@YES};
            gPrivateWork[key] = items;
            CrabWindowController *ui = ControllerForTab(page[@"tabId"]);
            if (ui && [page[@"tabId"] isEqual:ui->_activeTab]) RefreshWorkScope(ui);
            return @{@"accepted":@YES};
        }
        if (![event isKindOfClass:NSDictionary.class] || ![event[@"sessionID"] isEqual:sid] ||
            ![event[@"page_session_id"] isEqual:key] || ![event[@"role"] isEqual:@"question"] ||
            ![ConversationString(event, @"id") hasPrefix:@"q_"] || !ConversationString(event, @"text").length ||
            ConversationNumber(event, @"expiresAt").doubleValue <= now || gPrivateQuestions[event[@"id"]]) return nil;
        if (!gPrivateQuestions) gPrivateQuestions = [NSMutableDictionary dictionary];
        gPrivateQuestions[event[@"id"]] = event;
        PageRequestsChanged();
        return @{@"accepted":@YES};
    }
    NSMutableArray *pending = [NSMutableArray array];
    for (NSString *pageID in gPrivatePageSessions.allKeys) {
        NSDictionary *page = gPrivatePageSessions[pageID];
        if (![page[@"isPrivate"] boolValue]) continue;
        if (([op isEqual:@"read"] || [op isEqual:@"commit"]) && ![pageID isEqual:key]) continue;
        NSMutableArray *turns = [page[@"turns"] mutableCopy];
        NSMutableArray *own = [NSMutableArray array];
        for (NSDictionary *t in turns) {
            if (![ConversationString(t, @"recipientSessionID") isEqual:sid]) continue;
            if (WaitingTurn(t) && now < [t[@"createdAt"] doubleValue] + 300) [pending addObject:t[@"id"]];
            if ([op isEqual:@"select"] && ![t[@"id"] isEqual:key]) continue;
            [own addObject:t];
        }
        if (!own.count) continue;
        if ([op isEqual:@"select"] || [op isEqual:@"read"]) {
            return @{@"sessions":@[@{@"id":pageID, @"tabId":page[@"tabId"], @"profileId":page[@"profileId"],
                @"isPrivate":@YES, @"turns":own}]};
        }
        if (![op isEqual:@"commit"]) continue;
        NSData *data = [ConversationString(args, @"changes") dataUsingEncoding:NSUTF8StringEncoding];
        NSArray *updates = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![updates isKindOfClass:NSArray.class] || !updates.count || updates.count > 6) return nil;
        for (NSDictionary *delta in updates) {
            NSString *tid = ConversationString(delta, @"id");
            NSString *state = ConversationString(delta, @"state");
            if (![pending containsObject:tid] || !([state isEqual:@"received"] || [state isEqual:@"answered"])) return nil;
            NSUInteger idx = [turns indexOfObjectPassingTest:^BOOL(NSDictionary *t, NSUInteger i, BOOL *stop) {
                (void)i; (void)stop;
                return [t[@"id"] isEqual:tid] && [t[@"recipientSessionID"] isEqual:sid];
            }];
            if (idx == NSNotFound || !WaitingTurn(turns[idx])) return nil;
            NSMutableDictionary *turn = [turns[idx] mutableCopy];
            turn[@"state"] = state;
            turn[@"updatedAt"] = @(now);
            if ([state isEqual:@"answered"]) {
                if (turn[@"revisionOf"] && ![turn[@"revisionOf"] isEqual:LatestAnswer(turns)[@"id"]]) return nil;
                NSString *answer = ConversationString(delta, @"answer");
                if (!answer.length || [answer lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 16384 ||
                    ![delta[@"sourceQuotes"] isKindOfClass:NSArray.class]) return nil;
                turn[@"answer"] = answer;
                turn[@"answeredAt"] = @(now);
                turn[@"sourceQuotes"] = delta[@"sourceQuotes"];
            }
            turns[idx] = turn;
        }
        NSMutableDictionary *updated = [page mutableCopy];
        updated[@"turns"] = turns;
        updated[@"lastActiveAt"] = @(now);
        gPrivatePageSessions[pageID] = updated;
        for (NSDictionary *turn in turns) {
            if (!WaitingTurn(turn)) [gSentSnips removeObjectForKey:turn[@"id"]];
            ObserveSetupReply(turn);
        }
        PageRequestsChanged();
        return @{@"accepted":@YES};
    }
    return [op isEqual:@"notify"] ? @{@"ids":pending} : nil;
}

static BOOL AgentProxyAllowedCall(NSString *name) {
    static NSArray<NSString *> *allowed = nil;
    if (!allowed) {
        allowed = @[@"preview_status", @"preview_text", @"preview_snapshot", @"preview_act", @"preview_frames",
                    @"preview_wait_for", @"preview_navigate", @"preview_trace",
                    @"preview_capture", @"preview_evaluate", @"preview_dialog",
                    @"preview_dialog_resolve", @"preview_surfaces", @"preview_cancel_surface"];
    }
    return [allowed containsObject:name ?: @""];
}

static void AgentProxySendAndClose(int fd, NSDictionary *response) {
    NSData *body = [NSJSONSerialization dataWithJSONObject:response ?: @{} options:NSJSONWritingWithoutEscapingSlashes error:nil];
    NSMutableData *line = [NSMutableData dataWithData:body ?: [NSData data]];
    [line appendBytes:"\n" length:1];
    // Accepted local sockets inherit O_NONBLOCK. A PNG or a long private
    // reply routinely exceeds the Darwin 8 KiB send buffer. Bound the number
    // of slow readers and wait for space off the AppKit thread.
    static dispatch_semaphore_t slots;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        slots = dispatch_semaphore_create(8);
        gAgentProxyWriting = [NSMutableSet set];
    });
    if (line.length > 8 * 1024 * 1024 || dispatch_semaphore_wait(slots, DISPATCH_TIME_NOW)) { close(fd); return; }
    @synchronized (gAgentProxyWriting) { [gAgentProxyWriting addObject:@(fd)]; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        const uint8_t *bytes = line.bytes;
        NSUInteger remaining = line.length;
        NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 2;
        while (remaining) {
            NSTimeInterval left = deadline - NSProcessInfo.processInfo.systemUptime;
            if (left <= 0) break;
            ssize_t sent = send(fd, bytes, remaining, MSG_NOSIGNAL | MSG_DONTWAIT);
            if (sent < 0 && errno == EINTR) continue;
            if (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                struct pollfd socket = {.fd = fd, .events = POLLOUT};
                if (poll(&socket, 1, (int)ceil(left * 1000)) < 0 && errno != EINTR) break;
                continue;
            }
            if (sent <= 0) break;
            bytes += sent;
            remaining -= (NSUInteger)sent;
        }
        @synchronized (gAgentProxyWriting) {
            [gAgentProxyWriting removeObject:@(fd)];
            close(fd);
        }
        dispatch_semaphore_signal(slots);
    });
}

uint64_t crab_ui_check_proxy(void) {
    @autoreleasepool {
        int pair[2];
        if (socketpair(AF_UNIX,SOCK_STREAM,0,pair)) return 0;
        fcntl(pair[0],F_SETFL,O_NONBLOCK);
        NSString *content = [@"" stringByPaddingToLength:524288 withString:@"A/+b" startingAtIndex:0];
        AgentProxySendAndClose(pair[0], @{@"png":content});
        NSMutableData *data = [NSMutableData data];
        char chunk[4096];
        ssize_t n;
        while ((n = read(pair[1],chunk,sizeof(chunk))) > 0) [data appendBytes:chunk length:(NSUInteger)n];
        close(pair[1]);
        id result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        return [result[@"png"] isEqual:content];
    }
}

static void StartAgentProxyServer(NSString *support) {
    if (!support.length) return;
    ShutdownAgentProxy();
    NSString *path = [support stringByAppendingPathComponent:@"agent-tab.sock"];
    const char *cpath = path.fileSystemRepresentation;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (strlen(cpath) >= sizeof(addr.sun_path)) {
        fprintf(stderr, "crab: agent-tab proxy socket path is too long\n");
        return;
    }
    strlcpy(addr.sun_path, cpath, sizeof(addr.sun_path));
    unsigned char randomBytes[32];
    arc4random_buf(randomBytes, sizeof(randomBytes));
    NSMutableString *token = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < 32; i++) [token appendFormat:@"%02x", randomBytes[i]];
    NSString *tokenPath = [support stringByAppendingPathComponent:@"agent-tab.token"];
    NSData *tokenData = [[token stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (![tokenData writeToFile:tokenPath options:NSDataWritingAtomic error:nil]) return;
    [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:tokenPath error:nil];
    unlink(cpath);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) { close(fd); return; }
    chmod(cpath, 0600);
    if (listen(fd, 8) != 0) { close(fd); unlink(cpath); return; }
    gAgentProxyListenFd = fd;
    gAgentProxySocketPath = path;
    gAgentProxyTokenPath = tokenPath;
    gAgentProxyToken = token;
    gAgentProxyClients = [NSMutableDictionary dictionary];
    gAgentProxyWaiting = [NSMutableSet set];
}

static NSDictionary *ProxyGrant(NSDictionary *scope, NSString *tid, NSURL *destination) {
    if (gLocked || gClosed || !tid.length || gRevokedShares[tid] || ![scope isKindOfClass:NSDictionary.class] || ![tid isEqual:scope[@"tabId"]]) return nil;
    CrabWindowController *ui = ControllerForTab(tid);
    if (!ui || ui->_retired || (ui->_handoff && [tid isEqual:ui->_activeTab])) return nil;
    NSURL *url = gViews[tid].URL;
    if (url.user || url.password || destination.user || destination.password ||
        TransientAddress(url.absoluteString) || TransientAddress(destination.absoluteString)) return nil;
    NSDictionary *root = LoadCooperationRoot();
    NSDictionary *share = ShareInRoot(root, tid);
    NSDictionary *owner = FindTabOwner(tid);
    NSDictionary *writer = nil;
    for (NSDictionary *entry in TabWriters())
        if ([entry[@"id"] isEqual:share[@"sessionID"]]) writer = entry;
    if (!share || !owner || ConversationNumber(root, @"uiPID").intValue != getpid() ||
        ![ConversationNumber(root, @"agentEpoch") isEqual:ConversationNumber(gCooperation, @"agentEpoch")] ||
        !writer || ([scope[@"access"] isEqual:@"write"] && ![writer[@"grants"] containsObject:@"act:page"]) ||
        (destination && ![writer[@"grants"] containsObject:@"act:tabs(own)"]) ||
        [owner[@"isIncognito"] boolValue] || [root[@"paused"] boolValue] || [root[@"agentsPaused"] boolValue] ||
        [share[@"takenOver"] boolValue] || ![owner[@"profileId"] isEqual:share[@"profileID"]] ||
        ![share[@"profileID"] isEqual:scope[@"profileID"]] || ![share[@"origin"] isEqual:scope[@"origin"]] ||
        ![share[@"sessionID"] isEqual:scope[@"sessionID"]] ||
        CooperationGeneration(share) != (NSUInteger)ConversationString(scope, @"generation").integerValue ||
        fabs(ConversationNumber(share, @"sharedAt").doubleValue - ConversationString(scope, @"sharedAt").doubleValue) > 0.000001) return nil;
    NSString *origin = ConversationString(share, @"origin");
    if (!origin.length || ![origin isEqual:WebOrigin(url)] || (destination && ![origin isEqual:WebOrigin(destination)])) return nil;
    return share;
}

static BOOL SharedPageBusy(CrabWebView *web) {
    CrabWindowController *ui = ControllerForTab(web.tabID);
    if (!ui || ui->_retired || web.addressDraft || UnsentWork(ui,web.tabID) || ui->_window.attachedSheet) return YES;
    // A detached background tab has no editor or first responder to disturb.
    if (!web.window && ![web.tabID isEqual:ui->_activeTab]) return NO;
    NSWindow *window = ui->_window;
    return web.window != window || (NSApp.active && NSApp.keyWindow == window) ||
        ui->_reviewSheet || ui->_approvalSheet || ui->_handoff ||
        [window.firstResponder isKindOfClass:NSTextView.class] || BrowserEditInProgress(ui);
}

static void SharedPageCall(NSDictionary *scope, NSString *name, NSDictionary *args, NSString *script, Reply done) {
    NSString *tid = ConversationString(args, @"tabId");
    BOOL navigate = [name isEqual:@"preview_navigate"];
    NSURL *destination = navigate ? WebDestination(ConversationString(args, @"url")) : nil;
    NSDictionary *grant = ProxyGrant(scope,tid,destination);
    CrabWebView *web = (id)gViews[tid];
    NSDictionary *stale = @{@"ok":@NO, @"code":@"stale_authority", @"error":@"The shared page or its authority changed."};
    if (!grant || !web || web != BNKView(tid) || (navigate && !destination) ||
        args[@"output"] || [args[@"save"] boolValue] || ([args[@"clear"] boolValue] && [name isEqual:@"preview_trace"]) ||
        ([name isEqual:@"preview_wait_for"] && ![args[@"sample"] boolValue])) return done(stale);
    NSString *access = ConversationString(scope,@"access");
    BOOL scriptCall = [@[@"preview_evaluate",@"preview_text",@"preview_snapshot",@"preview_trace",@"preview_act"] containsObject:name];
    BOOL read = [access isEqual:@"read"] && (scriptCall || [name isEqual:@"preview_capture"] || [name isEqual:@"preview_frames"]);
    BOOL write = navigate || [name isEqual:@"preview_act"] || [name isEqual:@"preview_dialog_resolve"] ||
        [name isEqual:@"preview_cancel_surface"] || ([name isEqual:@"preview_evaluate"] && [access isEqual:@"write"]);
    if ((write && ![access isEqual:@"write"]) || (scriptCall && !read && !write) ||
        ([name isEqual:@"preview_capture"] && !read)) return done(stale);
    NSString *document = BNKMainDocument(tid);
    NSURL *address = web.URL;
    NSUInteger revision = web.shareRevision;
    NSDictionary *fresh = @{@"ok":@NO, @"code":@"fresh_read_required", @"error":@"Read the current shared page again before acting."};
    NSDictionary *busy = @{@"ok":@NO, @"code":@"person_busy", @"error":@"The person is using this page."};
    if (read || write) {
        if (gChangedShares[tid] || !document || web.loading ||
            ![ConversationString(grant,@"pageRevision") isEqual:scope[@"pageRevision"]]) return done(fresh);
        // WebKit can report a URL change before the queued KVO observer
        // runs. Never let a later read renew the previous approval.
        if ([web.sharedRead[@"grant"] isEqual:grant] && (![web.sharedRead[@"document"] isEqual:document] ||
            ![web.sharedRead[@"address"] isEqual:address])) {
            InvalidateSharedRead(web);
            return done(fresh);
        }
        if (write) {
            if (![web.sharedRead[@"grant"] isEqual:grant]) return done(fresh);
            if (SharedPageBusy(web)) return done(busy);
            [web clearLinkInput];
        }
    }
    NSMutableDictionary *scoped = args.mutableCopy;
    scoped[@"sharedOrigin"] = grant[@"origin"];
    // Even selector-only operations run against an isolated, identified
    // document. A replacement between dispatch and evaluation cannot inherit them.
    if (scriptCall || navigate) {
        if (!scoped[@"frameId"]) scoped[@"frameId"] = document;
        scoped[@"sharedDocument"] = document;
        scoped[@"sharedAddress"] = address.absoluteString;
        scoped[@"sharedWrite"] = @(write);
    }
    NSDictionary *(^check)(BOOL) = ^NSDictionary *(BOOL afterNavigation) {
        NSDictionary *current = ProxyGrant(scope,tid,destination);
        if (!current || gViews[tid] != web || web != BNKView(tid)) return stale;
        // A successful navigate names a new document by design. Its receipt
        // still requires the same session, generation, profile and origin.
        if ((read || write) && !afterNavigation && (web.loading || gChangedShares[tid] ||
            revision != web.shareRevision || ![current isEqual:grant] ||
            ![document isEqual:BNKMainDocument(tid)] || ![address isEqual:web.URL])) return fresh;
        return nil;
    };
    BOOL inputAction = [name isEqual:@"preview_act"];
    NSUInteger before = gInputRevision;
    Reply finish = ^(Object result) {
        NSDictionary *issue = check(navigate);
        if (inputAction && (issue || before != gInputRevision || SharedPageBusy(web))) {
            BNKClearAgentMarker(tid);
            if (!issue && [args[@"action"] isEqual:@"point"]) issue = busy;
        }
        if (issue) return done(issue);
        if (read && result && !result[@"error"])
            web.sharedRead = @{@"grant":grant, @"document":document, @"address":address};
        done(@{@"ok":@YES, @"result":result ?: @{}});
    };
    if (!navigate) return WebCall(name, scoped, script, finish);

    // A native navigation would discard a caret or selection even though
    // it needs no DOM input. Run the same isolated check before loading.
    NSUInteger input = gInputRevision;
    scoped[@"expression"] = @"true";
    scoped[@"timeoutMs"] = @1500;
    WebCall(@"preview_evaluate",scoped,@"",^(Object probe) {
        NSDictionary *issue = check(NO);
        if (issue) return done(issue);
        if (probe[@"error"]) return done(@{@"ok":@YES, @"result":probe});
        if (![probe[@"value"] isEqual:@YES] || gInputRevision != input || SharedPageBusy(web)) return done(busy);
        WebCall(name,args,script,finish);
    });
}

static void ProcessAgentProxy(void) {
    if (gAgentProxyListenFd < 0) return;
    if (!gAgentProxyClients) gAgentProxyClients = [NSMutableDictionary dictionary];
    struct pollfd pfds[65];
    int clientFds[64];
    int count = 0;
    pfds[count].fd = gAgentProxyListenFd;
    pfds[count].events = POLLIN;
    pfds[count].revents = 0;
    count += 1;
    for (NSNumber *key in gAgentProxyClients.allKeys) {
        if (count >= 65) break;
        int cfd = key.intValue;
        clientFds[count - 1] = cfd;
        pfds[count].fd = cfd;
        pfds[count].events = POLLIN;
        pfds[count].revents = 0;
        count += 1;
    }
    int ready = poll(pfds, (nfds_t)count, 0);
    if (ready <= 0) return;
    if (pfds[0].revents & POLLIN) {
        while (gAgentProxyClients.count + gAgentProxyWaiting.count < 64) {
            int client = accept(gAgentProxyListenFd, NULL, NULL);
            if (client < 0) break;
            gAgentProxyClients[@(client)] = [NSMutableData data];
        }
    }
    for (int i = 1; i < count; i++) {
        if (!(pfds[i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
        int cfd = clientFds[i - 1];
        NSNumber *key = @(cfd);
        NSMutableData *buffer = gAgentProxyClients[key];
        if (!buffer) continue;
        char tmp[8192];
        ssize_t n = recv(cfd, tmp, sizeof(tmp), 0);
        if (n <= 0) {
            close(cfd);
            [gAgentProxyClients removeObjectForKey:key];
            continue;
        }
        [buffer appendBytes:tmp length:(NSUInteger)n];
        const uint8_t *bytes = buffer.bytes;
        NSUInteger length = buffer.length;
        NSUInteger nl = NSNotFound;
        for (NSUInteger j = 0; j < length; j++) if (bytes[j] == '\n') { nl = j; break; }
        if (nl == NSNotFound) {
            if (length > 1024 * 1024) { close(cfd); [gAgentProxyClients removeObjectForKey:key]; }
            continue;
        }
        NSData *lineData = [buffer subdataWithRange:NSMakeRange(0, nl)];
        [gAgentProxyClients removeObjectForKey:key];
        id obj = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:nil];
        if (![obj isKindOfClass:NSDictionary.class]) {
            AgentProxySendAndClose(cfd, @{@"ok": @NO, @"error": @"Invalid proxy request"});
            continue;
        }
        NSDictionary *req = obj;
        NSString *token = [req[@"token"] isKindOfClass:NSString.class] ? req[@"token"] : @"";
        if (!gAgentProxyToken.length || ![token isEqualToString:gAgentProxyToken]) {
            AgentProxySendAndClose(cfd, @{@"ok": @NO, @"error": @"Unauthorized proxy request"});
            continue;
        }
        NSString *name = [req[@"name"] isKindOfClass:NSString.class] ? req[@"name"] : @"";
        NSDictionary *args = [req[@"args"] isKindOfClass:NSDictionary.class] ? req[@"args"] : @{};
        NSString *script = [req[@"script"] isKindOfClass:NSString.class] ? req[@"script"] : @"";
        if ([name isEqual:@"preview_person_turns"]) {
            NSDictionary *reply = PrivateRequestCommand(args);
            AgentProxySendAndClose(cfd, reply ? @{@"ok":@YES, @"result":reply} : @{@"ok":@NO, @"code":@"no_such_turn", @"error":@"No accessible request."});
            continue;
        }
        if (!AgentProxyAllowedCall(name)) {
            AgentProxySendAndClose(cfd, @{@"ok": @NO, @"error": @"Proxy operation is not allowed"});
            continue;
        }
        [gAgentProxyWaiting addObject:key];
        SharedPageCall(req[@"scope"], name, args, script, ^(Object reply) {
            // Lock already closed this descriptor. A new launch can reuse
            // the number, never the original proxy token.
            if (![token isEqual:gAgentProxyToken] || ![gAgentProxyWaiting containsObject:key]) return;
            [gAgentProxyWaiting removeObject:key];
            AgentProxySendAndClose(cfd, reply);
        });
    }
}

static NSString *ShellArgString(NSDictionary *req, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        id value = req[key];
        if ([value isKindOfClass:NSString.class]) return value;
    }
    return @"";
}

static BOOL ShellArgNumber(NSDictionary *req, NSArray<NSString *> *keys, double *out) {
    for (NSString *key in keys) {
        id value = req[key];
        if ([value isKindOfClass:NSNumber.class]) {
            if (out) *out = [value doubleValue];
            return YES;
        }
    }
    return NO;
}

static BOOL LayoutContainsPaneId(NSDictionary *node, NSString *paneId) {
    if (![node isKindOfClass:NSDictionary.class] || !paneId.length) return NO;
    NSString *kind = node[@"kind"] ?: @"";
    if ([kind isEqualToString:@"pane"]) return [node[@"paneID"] isEqualToString:paneId];
    if ([kind isEqualToString:@"split"]) {
        return LayoutContainsPaneId(node[@"first"], paneId) || LayoutContainsPaneId(node[@"second"], paneId);
    }
    return NO;
}

static NSDictionary *RotateLayoutNode(NSDictionary *node) {
    if (![node isKindOfClass:NSDictionary.class]) return node;
    if (![node[@"kind"] isEqualToString:@"split"]) return node;
    NSMutableDictionary *out = [node mutableCopy];
    NSString *arr = node[@"arrangement"] ?: @"";
    out[@"arrangement"] = [arr isEqualToString:@"row"] ? @"column" : @"row";
    if ([node[@"first"] isKindOfClass:NSDictionary.class]) out[@"first"] = RotateLayoutNode(node[@"first"]);
    if ([node[@"second"] isKindOfClass:NSDictionary.class]) out[@"second"] = RotateLayoutNode(node[@"second"]);
    return out;
}

static NSDictionary *EqualizeLayoutNode(NSDictionary *node, NSUInteger *count) {
    *count = 1;
    if (![node[@"kind"] isEqualToString:@"split"]) return node;
    NSUInteger first, second;
    NSMutableDictionary *out = [node mutableCopy];
    out[@"first"] = EqualizeLayoutNode(node[@"first"], &first);
    out[@"second"] = EqualizeLayoutNode(node[@"second"], &second);
    *count = first + second;
    out[@"fraction"] = @((double)first / (double)*count);
    return out;
}

static NSDictionary *ResizeLayoutNode(NSDictionary *node, NSString *paneId, double fraction, BOOL *changed) {
    if (![node isKindOfClass:NSDictionary.class]) return node;
    if (![node[@"kind"] isEqualToString:@"split"]) return node;
    NSMutableDictionary *out = [node mutableCopy];
    if ([node[@"first"] isKindOfClass:NSDictionary.class] && LayoutContainsPaneId(node[@"first"], paneId)) {
        NSDictionary *first = node[@"first"];
        if ([first[@"kind"] isEqualToString:@"split"] && !(*changed)) {
            out[@"first"] = ResizeLayoutNode(first, paneId, fraction, changed);
        }
        if (!(*changed)) { out[@"fraction"] = @(fraction); *changed = YES; }
    } else if ([node[@"second"] isKindOfClass:NSDictionary.class] && LayoutContainsPaneId(node[@"second"], paneId)) {
        NSDictionary *second = node[@"second"];
        if ([second[@"kind"] isEqualToString:@"split"] && !(*changed)) {
            out[@"second"] = ResizeLayoutNode(second, paneId, fraction, changed);
        }
        if (!(*changed)) { out[@"fraction"] = @(1.0 - fraction); *changed = YES; }
    }
    return out;
}

static void SetSidebarCollapsedState(CrabWindowController *ui, BOOL collapsed) {
    if (ui->_sidebarCollapsed != collapsed || (!collapsed && ui->_agentFirst)) WorkspaceChanged();
    ui->_sidebarCollapsed = collapsed;
    if (!collapsed) ui->_agentFirst = NO;
    UpdateChatVisibility(ui);
}

static NSString *ShellSnapshotJSON(CrabWindowController *ui, NSString *op, BOOL ok, NSString *notice) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"ok"] = @(ok);
    out[@"op"] = op ?: @"";
    out[@"window_id"] = ui->_windowId;
    out[@"focused_window"] = FrontWindow()->_windowId;
    NSMutableArray *windows = [NSMutableArray array];
    for (CrabWindowController *win in gWindows) {
        [windows addObject:@{@"id":win->_windowId, @"window_number":@(win->_window.windowNumber),
            @"active_tab":win->_activeTab ?: @"", @"space_id":win->_space[@"id"] ?: @"", @"tabs":@(win->_tabs.count)}];
    }
    out[@"windows"] = windows;
    out[@"window_number"] = @(ui->_window.windowNumber);
    out[@"agents"] = @{@"connected":@(gAgentRows.count), @"pending":@(ui->_approvalRows.count),
        @"paused":@([gCooperation[@"agentsPaused"] boolValue]), @"panel":@(ui->_agentPanel.visible ? ui->_agentPanel.windowNumber : 0),
        @"setup":@(ui->_setupPanel.visible ? ui->_setupPanel.windowNumber : 0),
        @"review":@(ui->_approvalSheet.window.visible ? ui->_approvalSheet.window.windowNumber : 0)};
    if (notice.length) out[@"notice"] = notice;
    out[@"active_tab"] = ui->_activeTab ?: @"";
    WKWebView *web = ui->_activeTab.length ? gViews[ui->_activeTab] : nil;
    NSDictionary *tab = ui->_activeTab.length ? TabForId(ui, ui->_activeTab) : nil;
    NSString *url = CommittedAddress(web) ?: (tab[@"url"] ?: @"");
    // Keep structural IDs for targeting. Even a refusal returns a snapshot,
    // so apply the same privacy rule to every operation and every tab.
    BOOL private = ActiveProfileIncognito(ui);
    out[@"private"] = @(private);
    BOOL hidden = private || TransientAddress(url);
    out[@"url"] = hidden ? @"" : (url ?: @"");
    // A resigned field editor can leave an unsubmitted address in the
    // control. The shell gets only the document's committed address.
    out[@"address"] = hidden || ui->_address.currentEditor ? @"" : CurrentTabAddress(ui);
    out[@"title"] = private ? @"" : hidden ? @"Sign in" : WebTitle(web, tab[@"title"]);
    out[@"space_id"] = ui->_space[@"id"] ?: @"";
    out[@"space_title"] = private ? @"" : ui->_space[@"title"] ?: @"";
    out[@"profile_id"] = ui->_space[@"profileId"] ?: @"";
    out[@"sidebar_collapsed"] = @(ui->_sidebarView.hidden);
    out[@"layout"] = ui->_layout ?: @{};
    NSMutableArray *tabs = [NSMutableArray array];
    for (NSDictionary *row in ui->_tabs) {
        BOOL hidden = private || TransientAddress(row[@"url"]);
        [tabs addObject:@{
            @"id": row[@"id"] ?: @"",
            @"title": private ? @"" : hidden ? @"Sign in" : PageTitle(row[@"title"]),
            @"url": hidden ? @"" : (row[@"url"] ?: @""),
            @"pinned": @([row[@"pinned"] boolValue]),
            @"sharing": CooperationBadgeForTab(row[@"id"])
        }];
    }
    out[@"tabs"] = tabs;
    NSMutableArray *panes = [NSMutableArray array];
    for (NSString *pid in [ui->_paneItems.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [panes addObject:@{
            @"id": pid ?: @"",
            @"tab_id": ui->_paneItems[pid] ?: @"",
            @"active": @([pid isEqualToString:ui->_activePane ?: @""])
        }];
    }
    out[@"panes"] = panes;
    NSData *data = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{\"ok\":false,\"notice\":\"snapshot encoding failed\"}";
}

static BOOL ShellMayCloseWindow(CrabWindowController *ui) {
    for (NSDictionary *space in ui->_spaceChoices)
        for (NSDictionary *row in space[@"tabs"])
            if (!CanReplaceTabWithoutReview(ui,row[@"id"])) return NO;
    return YES;
}

static BOOL ShellMayEdit(void) {
    // WebKit owns the page's editing state. Don't try to infer from its
    // DOM whether it is safe to take the foreground tab away from a person.
    if (NSApp.active || gLocked || gClosed || gUiRequest) return NO;
    // Quit and close can also discard edits on detached or private tabs.
    for (WKWebView *web in gViews.objectEnumerator)
        if ([web isKindOfClass:CrabWebView.class] && ((CrabWebView *)web).addressDraft) return NO;
    for (CrabWindowController *ui in gWindows) {
        if (ui->_handoff || ui->_window.attachedSheet || ui->_settingsPanel.attachedSheet || ui->_setupPanel.question.stringValue.length ||
            ui->_chooser || ui->_markup || ui->_pageConsent || ui->_reviewSheet || ui->_approvalSheet || EditingText(ui->_window)) return NO;
        if (SettingsEdits(ui)) return NO;
    }
    for (NSWindow *window in NSApp.windows) {
        if (window.visible && (window.attachedSheet || EditingText(window))) return NO;
    }
    return YES;
}

static NSString *HandleShellControlRequest(CrabWindowController *ui, NSString *line) {
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![obj isKindOfClass:NSDictionary.class]) {
        return @"{\"ok\":false,\"op\":\"\",\"notice\":\"Invalid JSON request\"}";
    }
    NSDictionary *req = obj;
    NSString *op = ShellArgString(req, @[@"op"]);
    NSString *wid = ShellArgString(req, @[@"window_id", @"window"]);
    if (wid.length) {
        CrabWindowController *target = WindowWithID(wid);
        if (!target) return ShellSnapshotJSON(ui, op, NO, @"Unknown window");
        ui = target;
    }
    if (!op.length) return ShellSnapshotJSON(ui, @"", NO, @"Missing op");
    if ([op isEqual:@"state"]) return ShellSnapshotJSON(ui, op, YES, @"");
    if ([op isEqual:@"review_request"])
        return ShellSnapshotJSON(ui, op, NO, @"Choose Agent → Review Request in CrabScape");
    if (!ShellMayEdit() || (ui->_window.miniaturized && ![op isEqual:@"quit"]))
        return ShellSnapshotJSON(ui, op, NO, @"Browser in use. Finish edits and reviews, then leave the window in the background.");
    NSString *busy = @"Browser in use. Finish pending edits and page requests first.";
    if ([op isEqual:@"new_window"] || [op isEqual:@"tear_out"]) {
        NSString *tid = ShellArgString(req, @[@"item", @"tab_id"]);
        BOOL tear = [op isEqual:@"tear_out"];
        if (tear && !tid.length) tid = ui->_activeTab;
        if (tear && !tid.length) return ShellSnapshotJSON(ui, op, NO, @"No tab to move");
        CrabWindowController *next = NewBrowserWindow(ui, tear ? tid : nil, ShellArgString(req, @[@"url"]));
        return ShellSnapshotJSON(next ?: ui, op, next != nil, next ? @"" : @"This tab cannot move to another window");
    }
    if ([op isEqual:@"move_tab_to_window"]) {
        NSString *tid = ShellArgString(req, @[@"item", @"tab_id"]);
        CrabWindowController *dest = WindowWithID(ShellArgString(req, @[@"target_window", @"target"]));
        BOOL ok = dest && !dest->_window.miniaturized &&
            MoveBrowserTab(ui, tid.length ? tid : ui->_activeTab, dest, ShellArgString(req, @[@"pane_id"]), -1);
        return ShellSnapshotJSON(ok ? dest : ui, op, ok, ok ? @"" : @"Choose an available window in the same profile");
    }
    if ([op isEqual:@"focus_window"]) {
        BindWindowCommands(ui);
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqual:@"close_window"]) {
        if (!ShellMayCloseWindow(ui)) return ShellSnapshotJSON(ui, op, NO, busy);
        if (ActiveDownloads(ui->_windowId,nil).count) return ShellSnapshotJSON(ui, op, NO, @"Downloads are active in this window.");
        [ui closeWindow:nil];
        return ShellSnapshotJSON(FrontWindow(), op, ui->_retired || gClosed, @"");
    }
    if ([op isEqual:@"reopen_window"]) {
        CrabWindowController *next = ReopenBrowserWindow();
        return ShellSnapshotJSON(next ?: ui, op, next != nil, next ? @"" : @"No recently closed window");
    }
    if ([op isEqualToString:@"navigate"]) {
        NSString *url = ShellArgString(req, @[@"url"]);
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (!url.length) return ShellSnapshotJSON(ui, op, NO, @"navigate needs url");
        if (!ui->_activeTab.length) return ShellSnapshotJSON(ui, op, NO, @"No active tab");
        if (tid.length && ![tid isEqual:ui->_activeTab]) return ShellSnapshotJSON(ui, op, NO, @"The selected tab changed.");
        if (!CanReplaceTabWithoutReview(ui,ui->_activeTab)) return ShellSnapshotJSON(ui, op, NO, busy);
        BOOL queued = ResolveNavigation(ui,url,NO);
        return ShellSnapshotJSON(ui, op, queued, queued ? @"navigation requested" : @"Couldn’t request navigation.");
    }
    if ([op isEqualToString:@"new_tab"]) {
        NSString *url = ShellArgString(req, @[@"url"]);
        NewBrowserTab(ui,url,NO);
        return ShellSnapshotJSON(ui, op, YES, @"new tab opening");
    }
    if ([op isEqual:@"reopen_tab"]) {
        BOOL ok = [ui->_space[@"recentlyClosed"] count] && !ui->_window.attachedSheet && !ActiveProfileIncognito(ui);
        if (ok) [ui reopenTab:nil];
        return ShellSnapshotJSON(ui, op, ok, ok ? @"" : @"No recently closed tab here");
    }
    if ([op isEqualToString:@"select_tab"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (!tid.length || !TabForId(ui, tid)) return ShellSnapshotJSON(ui, op, NO, @"Unknown tab");
        SelectTab(ui, tid);
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqualToString:@"close_tab"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (!tid.length) tid = ui->_activeTab;
        if (!tid.length) return ShellSnapshotJSON(ui, op, NO, @"No active tab");
        if (!TabForId(ui, tid)) return ShellSnapshotJSON(ui, op, NO, @"Unknown tab");
        if (!CanReplaceTabWithoutReview(ui,tid)) return ShellSnapshotJSON(ui, op, NO, busy);
        if (ActiveDownloads(ui->_windowId,tid).count)
            return ShellSnapshotJSON(ui, op, NO, @"This tab has an active download.");
        BOOL closed = CloseBrowserTab(ui,tid);
        return ShellSnapshotJSON(ui->_retired ? FrontWindow() : ui, op, closed, closed ? @"" : @"Couldn’t close the tab.");
    }
    if ([op isEqualToString:@"split"]) {
        if (!ui->_activeTab.length) return ShellSnapshotJSON(ui, op, NO, @"No active tab");
        NSString *arr = ShellArgString(req, @[@"arrangement", @"orientation", @"direction", @"axis"]);
        BOOL rowSplit = !([arr isEqualToString:@"column"] || [arr isEqualToString:@"down"]);
        if (rowSplit) [ui splitRight:nil]; else [ui splitDown:nil];
        return ShellSnapshotJSON(ui, op, YES, @"split requested");
    }
    if ([op isEqualToString:@"rotate_panes"]) {
        ui->_layout = RotateLayoutNode(ui->_layout ?: @{@"kind": @"pane", @"paneID": ui->_activePane ?: @"pn_main"});
        LayoutPanes(ui);
        SaveActiveSpaceState(ui);
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqualToString:@"equalize_panes"]) {
        NSUInteger count;
        ui->_layout = EqualizeLayoutNode(ui->_layout, &count);
        LayoutPanes(ui);
        SaveActiveSpaceState(ui);
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqualToString:@"resize_split"]) {
        double fraction = 0.5;
        if (!ShellArgNumber(req, @[@"fraction", @"ratio"], &fraction)) return ShellSnapshotJSON(ui, op, NO, @"resize_split needs fraction");
        if (fraction < 0.05 || fraction > 0.95) return ShellSnapshotJSON(ui, op, NO, @"fraction must be within 0.05..0.95");
        NSString *pane = ShellArgString(req, @[@"pane_id", @"pane", @"split"]);
        if (!pane.length) pane = ui->_activePane ?: @"";
        if (!pane.length || !ui->_paneViews[pane]) return ShellSnapshotJSON(ui, op, NO, @"Unknown pane");
        BOOL changed = NO;
        NSDictionary *next = ResizeLayoutNode(ui->_layout ?: @{}, pane, fraction, &changed);
        if (!changed) return ShellSnapshotJSON(ui, op, NO, @"No split contains that pane");
        ui->_layout = next;
        LayoutPanes(ui);
        SaveActiveSpaceState(ui);
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqualToString:@"focus_page"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (tid.length) {
            if (!TabForId(ui, tid)) return ShellSnapshotJSON(ui, op, NO, @"Unknown tab");
            SelectTab(ui, tid);
        }
        if (!ui->_activeTab.length) return ShellSnapshotJSON(ui, op, NO, @"No active tab");
        WKWebView *web = gViews[ui->_activeTab];
        if (web && ui->_window) [ui->_window makeFirstResponder:web];
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqualToString:@"move_tab"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (!tid.length) tid = ui->_activeTab ?: @"";
        NSInteger from = TabIndex(ui,tid);
        if (from == NSNotFound) return ShellSnapshotJSON(ui, op, NO, @"Unknown tab");
        NSInteger insert = from;
        NSString *dir = ShellArgString(req, @[@"direction", @"to"]);
        double indexNumber = 0;
        if (ShellArgNumber(req, @[@"index"], &indexNumber)) {
            insert = (NSInteger)indexNumber;
        } else if ([dir isEqualToString:@"later"] || [dir isEqualToString:@"next"] || [dir isEqualToString:@"right"]) {
            insert = from + 1;
        } else {
            insert = from - 1;
        }
        ReorderTab(ui,from,insert);
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqualToString:@"move_tab_beside"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (!tid.length) tid = ui->_activeTab ?: @"";
        if (!TabForId(ui, tid)) return ShellSnapshotJSON(ui, op, NO, @"Unknown tab");
        NSString *pane = ShellArgString(req, @[@"pane_id", @"pane", @"target"]);
        if (!pane.length) pane = ui->_activePane ?: @"";
        if (!pane.length || !ui->_paneViews[pane]) return ShellSnapshotJSON(ui, op, NO, @"Unknown pane");
        AssignTabToPane(ui, pane, tid);
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqualToString:@"toggle_sidebar"]) {
        double requested = 0;
        BOOL collapsed = ShellArgNumber(req, @[@"collapsed"], &requested) ? requested != 0.0 : !ui->_sidebarView.hidden;
        SetSidebarCollapsedState(ui, collapsed);
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqual:@"open_agents"]) {
        OpenAgentPanel(ui);
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqual:@"open_setup"]) {
        [ui showSetup:nil];
        return ShellSnapshotJSON(ui, op, YES, @"");
    }
    if ([op isEqualToString:@"open_settings"]) {
        [ui showSettings:nil];
        return ShellSnapshotJSON(ui, op, YES, @"Settings opened");
    }
    if ([op isEqualToString:@"quit"]) {
        if (ActiveDownloads(nil,nil).count) return ShellSnapshotJSON(ui, op, NO, @"Downloads are active.");
        for (CrabWindowController *owner in gWindows) if (!ShellMayCloseWindow(owner)) return ShellSnapshotJSON(ui, op, NO, busy);
        BOOL ok = RequestQuit();
        return ShellSnapshotJSON(ui, op, ok, ok ? @"quitting" : @"Couldn’t save the windows. Check available space and try again.");
    }
    return ShellSnapshotJSON(ui, op, NO, @"Unknown op");
}

static void ShutdownShellControl(void) {
    if (gShellClients) {
        for (NSNumber *key in gShellClients.allKeys) close(key.intValue);
        [gShellClients removeAllObjects];
    }
    if (gShellListenFd >= 0) {
        close(gShellListenFd);
        gShellListenFd = -1;
    }
    if (gShellSocketPath.length) {
        unlink([gShellSocketPath fileSystemRepresentation]);
        gShellSocketPath = nil;
    }
}

static void StartShellControlServer(NSString *support) {
    if (!support.length) return;
    ShutdownShellControl();
    NSString *path = [support stringByAppendingPathComponent:@"shell-control.sock"];
    const char *cpath = path.fileSystemRepresentation;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (strlen(cpath) >= sizeof(addr.sun_path)) {
        fprintf(stderr, "crab: shell-control socket path is too long\n");
        return;
    }
    strlcpy(addr.sun_path, cpath, sizeof(addr.sun_path));
    unlink(cpath);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return;
    }
    chmod(cpath, 0600);
    if (listen(fd, 8) != 0) {
        close(fd);
        unlink(cpath);
        return;
    }
    gShellListenFd = fd;
    gShellSocketPath = path;
    gShellClients = [NSMutableDictionary dictionary];
}

static void ProcessShellControl(CrabWindowController *ui) {
    if (gShellListenFd < 0) return;
    if (!gShellClients) gShellClients = [NSMutableDictionary dictionary];
    struct pollfd pfds[65];
    int clientFds[64];
    int count = 0;
    pfds[count].fd = gShellListenFd;
    pfds[count].events = POLLIN;
    pfds[count].revents = 0;
    count += 1;
    for (NSNumber *key in gShellClients.allKeys) {
        if (count >= 65) break;
        int cfd = key.intValue;
        clientFds[count - 1] = cfd;
        pfds[count].fd = cfd;
        pfds[count].events = POLLIN;
        pfds[count].revents = 0;
        count += 1;
    }
    int ready = poll(pfds, (nfds_t)count, 0);
    if (ready <= 0) return;
    if (pfds[0].revents & POLLIN) {
        while (gShellClients.count < 64) {
            int client = accept(gShellListenFd, NULL, NULL);
            if (client < 0) break;
            gShellClients[@(client)] = [NSMutableData data];
        }
    }
    for (int i = 1; i < count; i++) {
        if (!(pfds[i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
        int cfd = clientFds[i - 1];
        NSNumber *key = @(cfd);
        NSMutableData *buffer = gShellClients[key];
        if (!buffer) continue;
        char tmp[4096];
        ssize_t n = recv(cfd, tmp, sizeof(tmp), 0);
        if (n <= 0) {
            close(cfd);
            [gShellClients removeObjectForKey:key];
            continue;
        }
        [buffer appendBytes:tmp length:(NSUInteger)n];
        BOOL closed = buffer.length > 1024 * 1024;
        while (!closed) {
            const uint8_t *bytes = buffer.bytes;
            NSUInteger length = buffer.length;
            NSUInteger nl = NSNotFound;
            for (NSUInteger j = 0; j < length; j++) {
                if (bytes[j] == '\n') { nl = j; break; }
            }
            if (nl == NSNotFound) break;
            NSData *lineData = [buffer subdataWithRange:NSMakeRange(0, nl)];
            [buffer replaceBytesInRange:NSMakeRange(0, nl + 1) withBytes:NULL length:0];
            NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding] ?: @"";
            NSString *response = HandleShellControlRequest(ui, line);
            if (gLocked || gShellClients[key] != buffer) return;
            NSData *out = [[response stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
            const uint8_t *outBytes = out.bytes;
            NSUInteger remaining = out.length;
            while (remaining > 0) {
                ssize_t sent = send(cfd, outBytes, remaining, MSG_NOSIGNAL);
                if (sent <= 0) { closed = YES; break; }
                outBytes += sent;
                remaining -= (NSUInteger)sent;
            }
            if (gClosed) return;
        }
        if (closed) {
            close(cfd);
            [gShellClients removeObjectForKey:key];
        }
    }
}

#import "account.h"
#import "security.h"
#import "site_data.h"

static void InstallBrowserMenus(CrabWindowController *ui) {
    if (NSApp.mainMenu) return;
    NSMenu *main = [NSMenu new];
    NSMenuItem *appItem = [NSMenuItem new];
    [main addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"CrabScape"];
    NSMenuItem *settingsItem = [[NSMenuItem alloc] initWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","];
    settingsItem.target = ui;
    [appMenu addItem:settingsItem];
    [appMenu addItemWithTitle:@"Account & Security…" action:@selector(showSecurity:) keyEquivalent:@""].target = ui;
    NSMenuItem *lock = [appMenu addItemWithTitle:@"Lock CrabScape" action:@selector(lockBrowser:) keyEquivalent:@"l"];
    lock.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    lock.target = ui;
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit CrabScape" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    NSMenuItem *fileItem = [NSMenuItem new];
    [main addItem:fileItem];
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
    NSMenuItem *newItem = [[NSMenuItem alloc] initWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"];
    newItem.target = ui;
    [fileMenu addItem:newItem];
    [fileMenu addItemWithTitle:@"Reopen Closed Tab" action:@selector(reopenTab:) keyEquivalent:@"T"].target = ui;
    [fileMenu addItemWithTitle:@"New Window" action:@selector(newWindow:) keyEquivalent:@"n"].target = ui;
    [fileMenu addItemWithTitle:@"Reopen Closed Window" action:@selector(reopenWindow:) keyEquivalent:@"N"].target = ui;
    NSMenuItem *closeTabItem = [[NSMenuItem alloc] initWithTitle:@"Close Tab" action:@selector(closeTab:) keyEquivalent:@"w"];
    closeTabItem.target = ui;
    [fileMenu addItem:closeTabItem];
    NSMenuItem *closeWinItem = [[NSMenuItem alloc] initWithTitle:@"Close Window" action:@selector(closeWindow:) keyEquivalent:@"W"];
    closeWinItem.target = ui;
    [fileMenu addItem:closeWinItem];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *splitRightItem = [[NSMenuItem alloc] initWithTitle:@"Split Right" action:@selector(splitRight:) keyEquivalent:@"\\"];
    splitRightItem.target = ui;
    [fileMenu addItem:splitRightItem];
    NSMenuItem *splitDownItem = [[NSMenuItem alloc] initWithTitle:@"Split Down" action:@selector(splitDown:) keyEquivalent:@"\\"];
    splitDownItem.target = ui;
    splitDownItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [fileMenu addItem:splitDownItem];
    fileItem.submenu = fileMenu;
    NSMenuItem *editItem = [NSMenuItem new];
    [main addItem:editItem];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    NSMenuItem *findItem = [[NSMenuItem alloc] initWithTitle:@"Find…" action:@selector(showFind:) keyEquivalent:@"f"];
    findItem.target = ui;
    [editMenu addItem:findItem];
    editItem.submenu = editMenu;
    [fileMenu addItem:NSMenuItem.separatorItem];
    [fileMenu addItemWithTitle:@"Print…" action:@selector(printPage:) keyEquivalent:@"p"].target = ui;
    [fileMenu addItemWithTitle:@"Export as PDF…" action:@selector(exportPDF:) keyEquivalent:@""].target = ui;
    [editMenu insertItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z" atIndex:0];
    [editMenu insertItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z" atIndex:1];
    [editMenu insertItem:NSMenuItem.separatorItem atIndex:2];
    [editMenu insertItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x" atIndex:3];
    [editMenu insertItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c" atIndex:4];
    [editMenu insertItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v" atIndex:5];
    [editMenu insertItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a" atIndex:6];
    [editMenu insertItem:NSMenuItem.separatorItem atIndex:7];
    [editMenu addItemWithTitle:@"Find Next" action:@selector(findNext:) keyEquivalent:@"g"].target = ui;
    [editMenu addItemWithTitle:@"Find Previous" action:@selector(findPrevious:) keyEquivalent:@"G"].target = ui;
    NSMenuItem *viewItem = [NSMenuItem new];
    [main addItem:viewItem];
    NSMenu *viewMenu = [[NSMenu alloc] initWithTitle:@"View"];
    [viewMenu addItemWithTitle:@"Command Palette…" action:@selector(showCommands:) keyEquivalent:@"k"].target = ui;
    [viewMenu addItemWithTitle:@"Open Location…" action:@selector(focusLocation:) keyEquivalent:@"l"].target = ui;
    [viewMenu addItemWithTitle:@"Switch to Tab…" action:@selector(showTabs:) keyEquivalent:@"O"].target = ui;
    // Backtab is a different AppKit character. Using a shifted tab here
    // also matches Control-Tab, sending both shortcuts to the same item.
    NSMenuItem *previous = [viewMenu addItemWithTitle:@"Show Previous Tab" action:@selector(previousTab:) keyEquivalent:@"\x19"];
    previous.target = ui;
    previous.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagShift;
    NSMenuItem *next = [viewMenu addItemWithTitle:@"Show Next Tab" action:@selector(nextTab:) keyEquivalent:@"\t"];
    next.target = ui;
    next.keyEquivalentModifierMask = NSEventModifierFlagControl;
    // Let AppKit match the keyboard layout and deliver each shortcut once.
    for (NSInteger i = 1; i <= 9; ++i) {
        NSString *title = i == 9 ? @"Show Last Tab" : [NSString stringWithFormat:@"Show Tab %ld",(long)i];
        NSMenuItem *item = [viewMenu addItemWithTitle:title action:@selector(selectNumberedTab:) keyEquivalent:@(i).stringValue];
        item.target = ui;
        item.tag = i;
        item.hidden = YES;
        item.allowsKeyEquivalentWhenHidden = YES;
    }
    gSidebarMenu = [viewMenu addItemWithTitle:@"Hide Sidebar" action:@selector(toggleSidebar:) keyEquivalent:@"s"];
    gAgentPaneMenu = [viewMenu addItemWithTitle:@"Hide Agent" action:@selector(toggleAgent:) keyEquivalent:@"a"];
    gSidebarMenu.keyEquivalentModifierMask = gAgentPaneMenu.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    gSidebarMenu.target = gAgentPaneMenu.target = ui;
    NSMenuItem *isolate = [viewMenu addItemWithTitle:@"Hide Other Panes" action:@selector(toggleOtherPanes:) keyEquivalent:@"\\"];
    isolate.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    isolate.target = ui;
    [viewMenu addItem:NSMenuItem.separatorItem];
    [viewMenu addItemWithTitle:@"Back" action:@selector(back:) keyEquivalent:@"["].target = ui;
    [viewMenu addItemWithTitle:@"Forward" action:@selector(forward:) keyEquivalent:@"]"].target = ui;
    [viewMenu addItemWithTitle:@"Reload Page" action:@selector(reload:) keyEquivalent:@"r"].target = ui;
    [viewMenu addItemWithTitle:@"Reload from Origin" action:@selector(reloadFromOrigin:) keyEquivalent:@"R"].target = ui;
    [viewMenu addItemWithTitle:@"Stop Loading" action:@selector(stop:) keyEquivalent:@"."].target = ui;
    [viewMenu addItem:NSMenuItem.separatorItem];
    [viewMenu addItemWithTitle:@"Actual Size" action:@selector(actualSize:) keyEquivalent:@"0"].target = ui;
    [viewMenu addItemWithTitle:@"Zoom In" action:@selector(zoomIn:) keyEquivalent:@"="].target = ui;
    [viewMenu addItemWithTitle:@"Zoom Out" action:@selector(zoomOut:) keyEquivalent:@"-"].target = ui;
    [viewMenu addItem:NSMenuItem.separatorItem];
    [viewMenu addItemWithTitle:@"Rename Tab…" action:@selector(renameTab:) keyEquivalent:@""].target = ui;
    [viewMenu addItemWithTitle:@"Pin Tab" action:@selector(togglePinTab:) keyEquivalent:@""].target = ui;
    [viewMenu addItemWithTitle:@"Mute Tab and Pause Media" action:@selector(toggleMute:) keyEquivalent:@""].target = ui;
    [viewMenu addItemWithTitle:@"Bookmark This Page" action:@selector(toggleBookmark:) keyEquivalent:@"d"].target = ui;
    [viewMenu addItemWithTitle:@"Site Permissions…" action:@selector(showPermissions:) keyEquivalent:@""].target = ui;
    [viewMenu addItemWithTitle:@"Website Data…" action:@selector(showSiteData:) keyEquivalent:@""].target = ui;
    [viewMenu addItemWithTitle:@"Open Site in Default Browser…" action:@selector(openSiteExternally:) keyEquivalent:@""].target = ui;
    NSMenuItem *requests = [viewMenu addItemWithTitle:@"Review Page Requests…" action:@selector(showPageRequests:) keyEquivalent:@"r"];
    requests.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    requests.target = ui;
    [viewMenu addItemWithTitle:@"Cookies…" action:@selector(showCookies:) keyEquivalent:@"K"].target = ui;
    [viewMenu addItemWithTitle:@"Open in Sheet…" action:@selector(handoff:) keyEquivalent:@"U"].target = ui;
    viewItem.submenu = viewMenu;
    NSMenuItem *agentItem = [NSMenuItem new];
    [main addItem:agentItem];
    NSMenu *agentMenu = [[NSMenu alloc] initWithTitle:@"Agent"];
    agentMenu.autoenablesItems = NO;
    NSMenuItem *showAgent = [agentMenu addItemWithTitle:@"Agent Sessions…" action:@selector(showAgents:) keyEquivalent:@"J"];
    showAgent.target = ui;
    [agentMenu addItemWithTitle:@"Connect an Agent…" action:@selector(showSetup:) keyEquivalent:@""].target = ui;
    [agentMenu addItemWithTitle:@"Share Selection with Agent" action:@selector(shareSelection:) keyEquivalent:@"E"].target = ui;
    [agentMenu addItemWithTitle:@"Snip" action:@selector(snip:) keyEquivalent:@"S"].target = ui;
    [agentMenu addItemWithTitle:@"Review Attachments…" action:@selector(reviewClips:) keyEquivalent:@""].target = ui;
    gQuestionMenu = [agentMenu addItemWithTitle:@"Review Question…" action:@selector(reviewQuestion:) keyEquivalent:@"y"];
    gQuestionMenu.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    gQuestionMenu.target = ui;
    gReviewMenu = [agentMenu addItemWithTitle:@"Review Request…" action:@selector(reviewAgent:) keyEquivalent:@""];
    gReviewMenu.target = ui;
    [agentMenu addItemWithTitle:@"Keep Agent Tab…" action:@selector(keepAgentTab:) keyEquivalent:@""].target = ui;
    NSMenuItem *work = [agentMenu addItemWithTitle:@"Review Work…" action:@selector(showWork:) keyEquivalent:@"w"];
    work.accessibilityHelp = @"Open the Work inbox. This does not approve a claim or grant control.";
    gTakeTab = [agentMenu addItemWithTitle:@"Take Over Current Tab" action:@selector(takeOverTab:) keyEquivalent:@"t"];
    gTakeTab.accessibilityHelp = gTakeTab.toolTip = [@"Block agent access to the current shared tab. " stringByAppendingString:SiteEffectWarning];
    gPauseSharing = [agentMenu addItemWithTitle:@"Pause Agent Sharing" action:@selector(togglePauseAgentShares:) keyEquivalent:@"p"];
    gPauseSharing.accessibilityHelp = gPauseSharing.toolTip = [@"Pause agent access across shared tabs. " stringByAppendingString:SiteEffectWarning];
    for (NSMenuItem *item in @[work,gTakeTab,gPauseSharing]) {
        item.target = ui;
        item.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    }
    gTakeTab.enabled = gPauseSharing.enabled = NO;
    gDismissWork = [agentMenu addItemWithTitle:@"Dismiss Agent Alert" action:@selector(dismissWork:) keyEquivalent:@""];
    gDismissWork.target = ui;
    gDismissWork.enabled = NO;
    [agentMenu addItem:NSMenuItem.separatorItem];
    gPauseMenu = [agentMenu addItemWithTitle:@"Pause Agents" action:@selector(pauseAgents:) keyEquivalent:@""];
    gPauseMenu.target = ui;
    gEndMenu = [agentMenu addItemWithTitle:@"End Sessions…" action:@selector(endAgents:) keyEquivalent:@""];
    gEndMenu.target = ui;
    agentItem.submenu = agentMenu;
    NSMenuItem *libraryItem = [NSMenuItem new];
    [main addItem:libraryItem];
    NSMenu *libraryMenu = [[NSMenu alloc] initWithTitle:@"Library"];
    NSMenuItem *historyItem = [[NSMenuItem alloc] initWithTitle:@"History" action:@selector(showHistory:) keyEquivalent:@""];
    historyItem.target = ui;
    [libraryMenu addItem:historyItem];
    NSMenuItem *bookmarksItem = [[NSMenuItem alloc] initWithTitle:@"Bookmarks" action:@selector(showBookmarks:) keyEquivalent:@""];
    bookmarksItem.target = ui;
    [libraryMenu addItem:bookmarksItem];
    NSMenuItem *downloadsItem = [[NSMenuItem alloc] initWithTitle:@"Downloads" action:@selector(showDownloads:) keyEquivalent:@""];
    downloadsItem.target = ui;
    [libraryMenu addItem:downloadsItem];
    NSMenuItem *workItem = [[NSMenuItem alloc] initWithTitle:@"Work…" action:@selector(showWork:) keyEquivalent:@""];
    workItem.target = ui;
    [libraryMenu addItem:workItem];
    NSMenuItem *savedItem = [[NSMenuItem alloc] initWithTitle:@"Saved…" action:@selector(showSaved:) keyEquivalent:@""];
    savedItem.target = ui;
    [libraryMenu addItem:savedItem];
    libraryItem.submenu = libraryMenu;
    NSMenuItem *windowItem = [NSMenuItem new];
    [main addItem:windowItem];
    NSMenu *windowMenu = [[NSMenu alloc] initWithTitle:@"Window"];
    [windowMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [windowMenu addItemWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""];
    windowItem.submenu = windowMenu;
    [NSApp setMainMenu:main];
    [NSApp setWindowsMenu:windowMenu];
    LoadCommandUsage();
}

static BOOL OpenBrowserWindow(CrabWindowController *ui, NSString *activeSpace) {
    @autoreleasepool {
        ui->_paneViews = [NSMutableDictionary dictionary];
        ui->_spaceChoices = [NSMutableArray array];
        ui->_libraryQuery = @"";
        RebuildSpaceChoices(ui);
        for (NSMutableDictionary *space in ui->_spaceChoices) {
            if ([space[@"id"] isEqual:activeSpace]) { ui->_space = space; break; }
        }
        if (!ui->_space) return NO;
        ui->_lastPublicSpace = activeSpace;
        InstallBrowserMenus(ui);
        [gWindows addObject:ui];
        ui->_tabs = ui->_space[@"tabs"];
        ui->_paneItems = ui->_space[@"panes"];
        ui->_layout = ui->_space[@"layout"];
        ui->_profileUUID = ui->_space[@"profileUUID"] ?: @"";
        ui->_activePane = ui->_space[@"activePane"] ?: ui->_paneItems.allKeys.firstObject ?: @"";
        if (!ui->_paneItems.count) {
            NSString *pid = ui->_activePane.length ? ui->_activePane : @"pn_main";
            ui->_paneItems[pid] = ui->_tabs.count ? ui->_tabs[0][@"id"] : @"";
            ui->_layout = @{@"kind": @"pane", @"paneID": pid};
            ui->_activePane = pid;
        }
        NSRect frame = NSMakeRect(0, 0, 1280, 860);
        NSWindow *window = [[CrabBrowserWindow alloc] initWithContentRect:frame
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable)
            backing:NSBackingStoreBuffered defer:NO];
        window.title = @"CrabScape";
        if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion)
            window.animationBehavior = NSWindowAnimationBehaviorNone;
        window.tabbingMode = NSWindowTabbingModeDisallowed;
        window.releasedWhenClosed = NO;
        window.delegate = ui;
        ui->_window = window;
        NSView *root = [[NSView alloc] initWithFrame:frame];
        CrabSidebarView *sidebar = [[CrabSidebarView alloc] initWithFrame:NSMakeRect(0, 0, 250, 860)];
        sidebar.translatesAutoresizingMaskIntoConstraints = NO;
        NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(250, 0, 1030, 860)];
        content.translatesAutoresizingMaskIntoConstraints = NO;
        NSView *sidebarDivider = [[NSView alloc] initWithFrame:NSZeroRect];
        sidebarDivider.wantsLayer = YES;
        sidebarDivider.layer.backgroundColor = [NSColor.separatorColor colorWithAlphaComponent:0.55].CGColor;
        sidebarDivider.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_sidebarView = sidebar;
        ui->_sidebarDividerView = sidebarDivider;
        ui->_sidebarWidthConstraint = [sidebar.widthAnchor constraintEqualToConstant:250];
        ui->_sidebarCollapsed = NO;
        ui->_chatPane = [[CrabSidebarView alloc] initWithFrame:NSZeroRect];
        ui->_chatPane.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_chatPane.hidden = YES;
        ui->_chatDivider = [[NSView alloc] initWithFrame:NSZeroRect];
        ui->_chatDivider.wantsLayer = YES;
        ui->_chatDivider.layer.backgroundColor = [NSColor.separatorColor colorWithAlphaComponent:0.55].CGColor;
        ui->_chatDivider.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_chatDivider.hidden = YES;
        NSButton *chatMenuButton = ToolbarIconButton(@"ellipsis", @"Chat options", ui, @selector(showChatMenu:));
        ui->_chatMenuButton = chatMenuButton;
        [ui->_chatPane addSubview:chatMenuButton];
        ui->_sharePageButton = [NSButton buttonWithTitle:@"Attach Page…" target:ui action:@selector(sharePagePicker:)];
        ui->_sharePageButton.bezelStyle = NSBezelStyleTexturedRounded;
        ui->_sharePageButton.controlSize = NSControlSizeSmall;
        ui->_sharePageButton.image = [NSImage imageWithSystemSymbolName:@"paperclip" accessibilityDescription:nil];
        ui->_sharePageButton.imagePosition = NSImageLeading;
        ui->_sharePageButton.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_sharePageButton.toolTip = @"Attach a snapshot of another open page. Nothing is sent yet.";
        [ui->_sharePageButton setAccessibilityLabel:@"Attach Page"];
        [ui->_chatPane addSubview:ui->_sharePageButton];
        ui->_saveConversation = [[NSMenuItem alloc] initWithTitle:@"Save Conversation" action:@selector(toggleSaveConversation:) keyEquivalent:@""];
        ui->_saveConversation.target = ui;
        ui->_chatStatus = [NSTextField labelWithString:@"Idle"];
        ui->_chatStatus.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        ui->_chatStatus.textColor = NSColor.labelColor;
        ui->_chatStatus.lineBreakMode = NSLineBreakByTruncatingTail;
        [ui->_chatStatus setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        ui->_chatStatus.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_chatPane addSubview:ui->_chatStatus];
        ui->_pageThread = [[NSMenuItem alloc] initWithTitle:@"Page Thread…" action:@selector(showPageThread:) keyEquivalent:@""];
        ui->_pageThread.target = ui;
        ui->_chatContextStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
        ui->_chatContextStack.orientation = NSUserInterfaceLayoutOrientationVertical;
        ui->_chatContextStack.alignment = NSLayoutAttributeLeading;
        ui->_chatContextStack.spacing = 2;
        ui->_chatContextStack.translatesAutoresizingMaskIntoConstraints = NO;
        NSScrollView *contexts = [NSScrollView new];
        ui->_contextScroll = contexts;
        contexts.translatesAutoresizingMaskIntoConstraints = NO;
        contexts.hasVerticalScroller = YES;
        contexts.autohidesScrollers = YES;
        contexts.drawsBackground = NO;
        contexts.documentView = ui->_chatContextStack;
        ui->_contextHeight = [contexts.heightAnchor constraintEqualToConstant:0];
        [ui->_chatPane addSubview:contexts];
        // Let AppKit size the transcript with its clip from the first layout.
        NSScrollView *chatScroll = [NSTextView scrollableTextView];
        chatScroll.translatesAutoresizingMaskIntoConstraints = NO;
        chatScroll.hasVerticalScroller = YES;
        chatScroll.autohidesScrollers = YES;
        chatScroll.drawsBackground = NO;
        chatScroll.borderType = NSNoBorder;
        ui->_chatText = chatScroll.documentView;
        ui->_chatText.editable = NO;
        ui->_chatText.selectable = YES;
        ui->_chatText.drawsBackground = NO;
        ui->_chatText.richText = YES;
        ui->_chatText.textContainerInset = NSMakeSize(6, 8);
        [ui->_chatPane addSubview:chatScroll];
        ui->_chatScroll = chatScroll;
        ui->_workSwitcher = [NSSegmentedControl segmentedControlWithLabels:@[@"Chat", @"Work"]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:ui action:@selector(switchAgentView:)];
        ui->_workSwitcher.selectedSegment = 0;
        ui->_workSwitcher.accessibilityLabel = @"Agent view";
        ui->_workSwitcher.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_chatPane addSubview:ui->_workSwitcher];
        ui->_sideWork = [NSView new];
        ui->_sideWork.hidden = YES;
        ui->_sideWork.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_chatPane addSubview:ui->_sideWork];
        ui->_sideWorkPicker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        ui->_sideWorkPicker.accessibilityLabel = @"Work item";
        ui->_sideWorkPicker.target = ui;
        ui->_sideWorkPicker.action = @selector(selectSideWork:);
        [ui->_sideWorkPicker setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        ui->_sideReview = [NSButton buttonWithTitle:@"Review Work…" target:ui action:@selector(reviewSideWork:)];
        ui->_sideReview.accessibilityHelp = @"Open review options for the selected claim. No decision is made.";
        NSScrollView *detail = [NSTextView scrollableTextView];
        detail.borderType = NSNoBorder;
        detail.drawsBackground = NO;
        detail.hasVerticalScroller = YES;
        ui->_sideWorkText = detail.documentView;
        ui->_sideWorkText.editable = NO;
        ui->_sideWorkText.drawsBackground = NO;
        ui->_sideWorkText.textContainerInset = NSMakeSize(4, 8);
        ui->_sideWorkText.accessibilityLabel = @"Agent work";
        for (NSView *view in @[ui->_sideWorkPicker, ui->_sideReview, detail]) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            [ui->_sideWork addSubview:view];
        }
        [NSLayoutConstraint activateConstraints:@[
            [ui->_workSwitcher.leadingAnchor constraintEqualToAnchor:ui->_chatPane.leadingAnchor constant:12],
            [ui->_workSwitcher.trailingAnchor constraintEqualToAnchor:chatMenuButton.leadingAnchor constant:-6],
            [ui->_workSwitcher.topAnchor constraintEqualToAnchor:ui->_chatPane.topAnchor constant:12],
            [ui->_sideWork.leadingAnchor constraintEqualToAnchor:ui->_chatPane.leadingAnchor constant:10],
            [ui->_sideWork.trailingAnchor constraintEqualToAnchor:ui->_chatPane.trailingAnchor constant:-10],
            [ui->_sideWork.topAnchor constraintEqualToAnchor:ui->_workSwitcher.bottomAnchor constant:10],
            [ui->_sideWork.bottomAnchor constraintEqualToAnchor:ui->_chatPane.bottomAnchor constant:-8],
            [ui->_sideWorkPicker.leadingAnchor constraintEqualToAnchor:ui->_sideWork.leadingAnchor],
            [ui->_sideWorkPicker.trailingAnchor constraintEqualToAnchor:ui->_sideWork.trailingAnchor],
            [ui->_sideWorkPicker.topAnchor constraintEqualToAnchor:ui->_sideWork.topAnchor constant:4],
            [detail.topAnchor constraintEqualToAnchor:ui->_sideWorkPicker.bottomAnchor constant:6],
            [detail.leadingAnchor constraintEqualToAnchor:ui->_sideWork.leadingAnchor],
            [detail.trailingAnchor constraintEqualToAnchor:ui->_sideWork.trailingAnchor],
            [detail.bottomAnchor constraintEqualToAnchor:ui->_sideReview.topAnchor constant:-6],
            [ui->_sideReview.leadingAnchor constraintEqualToAnchor:ui->_sideWork.leadingAnchor],
            [ui->_sideReview.bottomAnchor constraintEqualToAnchor:ui->_sideWork.bottomAnchor constant:-4],
        ]];
        ui->_clipHost = [NSView new];
        ui->_clipHost.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_emptyClipHeight = [ui->_clipHost.heightAnchor constraintEqualToConstant:0];
        ui->_emptyClipHeight.active = YES;
        [ui->_chatPane addSubview:ui->_clipHost];
        ui->_chatInput = [[CrabReplyField alloc] initWithFrame:NSZeroRect];
        ui->_chatInput.placeholderString = @"Ask about this page…";
        ui->_chatInput.accessibilityLabel = @"Message the agent";
        ui->_chatInput.cell.wraps = YES;
        ui->_chatInput.cell.scrollable = NO;
        ui->_draftHeight = [ui->_chatInput.heightAnchor constraintEqualToConstant:30];
        [ui->_chatInput setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        ui->_chatInput.target = ui;
        ui->_chatInput.action = @selector(chatSend:);
        ui->_chatInput.delegate = ui;
        ui->_chatInput.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_chatPane addSubview:ui->_chatInput];
        NSButton *chatSendButton = [CrabChatPrimaryButton buttonWithTitle:@"Review Request…" target:ui action:@selector(chatSend:)];
        ui->_chatPrimary = chatSendButton;
        chatSendButton.bezelStyle = NSBezelStyleRounded;
        chatSendButton.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_chatPane addSubview:chatSendButton];
        [NSLayoutConstraint activateConstraints:@[
            [chatMenuButton.trailingAnchor constraintEqualToAnchor:ui->_chatPane.trailingAnchor constant:-10],
            [chatMenuButton.centerYAnchor constraintEqualToAnchor:ui->_workSwitcher.centerYAnchor],
            [ui->_sharePageButton.leadingAnchor constraintEqualToAnchor:ui->_chatPane.leadingAnchor constant:12],
            [ui->_sharePageButton.bottomAnchor constraintEqualToAnchor:ui->_chatPane.bottomAnchor constant:-12],
            [ui->_sharePageButton.heightAnchor constraintEqualToConstant:30],
            [ui->_chatStatus.leadingAnchor constraintEqualToAnchor:ui->_chatPane.leadingAnchor constant:14],
            [ui->_chatStatus.topAnchor constraintEqualToAnchor:ui->_workSwitcher.bottomAnchor constant:10],
            [ui->_chatStatus.trailingAnchor constraintEqualToAnchor:ui->_chatPane.trailingAnchor constant:-12],
            [contexts.leadingAnchor constraintEqualToAnchor:ui->_chatPane.leadingAnchor constant:12],
            [contexts.trailingAnchor constraintEqualToAnchor:ui->_chatPane.trailingAnchor constant:-12],
            [contexts.topAnchor constraintEqualToAnchor:ui->_chatStatus.bottomAnchor constant:6],
            ui->_contextHeight,
            [ui->_chatContextStack.widthAnchor constraintEqualToAnchor:contexts.contentView.widthAnchor],
            [ui->_chatContextStack.leadingAnchor constraintEqualToAnchor:contexts.contentView.leadingAnchor],
            [ui->_chatContextStack.topAnchor constraintEqualToAnchor:contexts.contentView.topAnchor],
            [chatScroll.leadingAnchor constraintEqualToAnchor:ui->_chatPane.leadingAnchor],
            [chatScroll.trailingAnchor constraintEqualToAnchor:ui->_chatPane.trailingAnchor],
            [chatScroll.topAnchor constraintEqualToAnchor:contexts.bottomAnchor constant:6],
            [chatScroll.bottomAnchor constraintEqualToAnchor:ui->_clipHost.topAnchor constant:-4],
            [ui->_clipHost.leadingAnchor constraintEqualToAnchor:ui->_chatInput.leadingAnchor],
            [ui->_clipHost.trailingAnchor constraintEqualToAnchor:ui->_chatInput.trailingAnchor],
            [ui->_clipHost.bottomAnchor constraintEqualToAnchor:ui->_chatInput.topAnchor constant:-4],
            [ui->_chatInput.leadingAnchor constraintEqualToAnchor:ui->_chatPane.leadingAnchor constant:12],
            [ui->_chatInput.bottomAnchor constraintEqualToAnchor:ui->_sharePageButton.topAnchor constant:-6],
            ui->_draftHeight,
            [ui->_chatInput.trailingAnchor constraintEqualToAnchor:ui->_chatPane.trailingAnchor constant:-12],
            [chatSendButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:ui->_sharePageButton.trailingAnchor constant:4],
            [chatSendButton.trailingAnchor constraintEqualToAnchor:ui->_chatPane.trailingAnchor constant:-12],
            [chatSendButton.centerYAnchor constraintEqualToAnchor:ui->_sharePageButton.centerYAnchor],
            [chatSendButton.widthAnchor constraintGreaterThanOrEqualToConstant:84],
            [chatSendButton.heightAnchor constraintEqualToConstant:30],
        ]];
        ui->_chatWidthConstraint = [ui->_chatPane.widthAnchor constraintEqualToConstant:300];

        ui->_profilePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 230, 28) pullsDown:NO];
        ui->_profilePopup.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_profilePopup.target = ui;
        ui->_profilePopup.action = @selector(profileChanged:);
        ui->_profilePopup.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        ui->_profilePopup.toolTip = @"Switch profile or space";
        [ui->_profilePopup setAccessibilityLabel:@"Profile and space"];
        RebuildProfilePopup(ui);
        [sidebar addSubview:ui->_profilePopup];
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 52, 250, 750)];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.scrollerStyle = NSScrollerStyleOverlay;
        scroll.drawsBackground = NO;
        scroll.contentView.drawsBackground = NO;
        ui->_table = [[NSTableView alloc] initWithFrame:scroll.bounds];
        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"tab"];
        col.width = 250;
        col.resizingMask = NSTableColumnAutoresizingMask;
        [ui->_table addTableColumn:col];
        ui->_table.headerView = nil;
        ui->_table.rowHeight = 36;
        ui->_table.intercellSpacing = NSMakeSize(0, 0);
        ui->_table.backgroundColor = NSColor.clearColor;
        ui->_table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
        ui->_table.dataSource = ui;
        ui->_table.delegate = ui;
        ui->_table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleRegular;
        [ui->_table registerForDraggedTypes:@[CrabTabType]];
        [ui->_table setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
        [ui->_table setDraggingSourceOperationMask:NSDragOperationNone forLocal:NO];
        scroll.documentView = ui->_table;
        scroll.scrollerStyle = NSScrollerStyleOverlay;
        scroll.autohidesScrollers = YES;
        scroll.drawsBackground = NO;
        scroll.contentView.drawsBackground = NO;
        ui->_table.backgroundColor = NSColor.clearColor;
        ui->_tabMenu = [[NSMenu alloc] initWithTitle:@"Tab"];
        NSMenuItem *ctxCoopStatus = [[NSMenuItem alloc] initWithTitle:@"Shared with agent" action:nil keyEquivalent:@""];
        ctxCoopStatus.tag = 900;
        ctxCoopStatus.hidden = YES;
        ui->_tabMenu.autoenablesItems = NO;
        [ui->_tabMenu addItem:ctxCoopStatus];
        [ui->_tabMenu addItemWithTitle:@"Show Tab" action:@selector(showTab:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Page Thread…" action:@selector(showPageThread:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Share with Agent Session…" action:@selector(shareTabWithAgent:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Stop Sharing" action:@selector(stopSharingTab:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Take Over Tab" action:@selector(takeOverTab:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Hand Back Tab with Note…" action:@selector(handbackTabWithNote:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Pause Agent Sharing" action:@selector(togglePauseAgentShares:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Share with This Page's Chat" action:@selector(shareActivePageWithChat:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItem:NSMenuItem.separatorItem];
        [ui->_tabMenu addItemWithTitle:@"Split Right" action:@selector(splitRight:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Split Down" action:@selector(splitDown:) keyEquivalent:@""].target = ui;
        NSMenuItem *splitDivider = NSMenuItem.separatorItem;
        splitDivider.tag = 901;
        [ui->_tabMenu addItem:splitDivider];
        [ui->_tabMenu addItemWithTitle:@"Mute Tab and Pause Media" action:@selector(toggleMute:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Rename Tab…" action:@selector(renameTab:) keyEquivalent:@""].target = ui;
        [ui->_tabMenu addItemWithTitle:@"Pin Tab" action:@selector(togglePinTab:) keyEquivalent:@""].target = ui;
        ui->_moveToWindow = [ui->_tabMenu addItemWithTitle:@"Move Tab to Window" action:nil keyEquivalent:@""];
        [ui->_tabMenu addItem:NSMenuItem.separatorItem];
        [ui->_tabMenu addItemWithTitle:@"Close Tab" action:@selector(closeTab:) keyEquivalent:@""].target = ui;
        ui->_tabMenu.delegate = ui;
        ui->_table.menu = ui->_tabMenu;
        [sidebar addSubview:scroll];
        NSButton *newBtn = [NSButton buttonWithTitle:@"New Tab" target:ui action:@selector(newTab:)];
        NSButton *closeBtn = [NSButton buttonWithTitle:@"Close" target:ui action:@selector(closeTab:)];
        ui->_closeButton = closeBtn;
        newBtn.bezelStyle = NSBezelStyleTexturedRounded;
        closeBtn.bezelStyle = NSBezelStyleTexturedRounded;
        newBtn.toolTip = @"New tab (⌘T)";
        closeBtn.toolTip = @"Close tab (⌘W)";
        newBtn.translatesAutoresizingMaskIntoConstraints = NO;
        closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [newBtn.heightAnchor constraintEqualToConstant:28].active = YES;
        [closeBtn.heightAnchor constraintEqualToConstant:28].active = YES;
        [sidebar addSubview:newBtn];
        [sidebar addSubview:closeBtn];
        ui->_agentButton = [NSButton buttonWithTitle:@"" target:ui action:@selector(showAgents:)];
        ui->_agentButton.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_agentButton.bezelStyle = NSBezelStyleTexturedRounded;
        ui->_agentButton.imagePosition = NSImageLeading;
        ui->_agentButton.alignment = NSTextAlignmentLeft;
        ui->_agentButton.lineBreakMode = NSLineBreakByTruncatingTail;
        ui->_agentButton.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        [sidebar addSubview:ui->_agentButton];
        ui->_requestsButton = [NSButton buttonWithTitle:@"Review Page Request…" target:ui action:@selector(showPageRequests:)];
        ui->_requestsButton.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_requestsButton.bezelStyle = NSBezelStyleTexturedRounded;
        ui->_requestsButton.font = ui->_agentButton.font;
        ui->_requestsButton.hidden = YES;
        ui->_requestsHeight = [ui->_requestsButton.heightAnchor constraintEqualToConstant:0];
        [sidebar addSubview:ui->_requestsButton];
        ui->_workAttention = [NSTextField labelWithString:@""];
        ui->_workAttention.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        ui->_workAttention.textColor = NSColor.secondaryLabelColor;
        ui->_workAttention.hidden = YES;
        ui->_workAttention.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_workAttentionHeight = [ui->_workAttention.heightAnchor constraintEqualToConstant:0];
        [sidebar addSubview:ui->_workAttention];
        CrabSidebarFadeView *fade = [[CrabSidebarFadeView alloc] initWithFrame:NSZeroRect];
        fade.translatesAutoresizingMaskIntoConstraints = NO;
        [sidebar addSubview:fade];
        [fade.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor].active = YES;
        [fade.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor].active = YES;
        [fade.bottomAnchor constraintEqualToAnchor:ui->_workAttention.topAnchor constant:-6].active = YES;
        [fade.heightAnchor constraintEqualToConstant:18].active = YES;

        NSView *bar = [[NSView alloc] initWithFrame:NSMakeRect(0, 816, 1030, 44)];
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        NSButton *back = ToolbarIconButton(@"chevron.left", @"Back (⌘[)", ui, @selector(back:));
        NSButton *forward = ToolbarIconButton(@"chevron.right", @"Forward (⌘])", ui, @selector(forward:));
        NSButton *reload = ToolbarIconButton(@"arrow.clockwise", @"Reload page (⌘R)", ui, @selector(reload:));
        ui->_siteButton = ToolbarIconButton(@"slider.horizontal.3", @"Site Permissions", ui, @selector(showPermissions:));
        ui->_resumeAddress = ToolbarIconButton(@"pencil", @"Resume Address Edit (⌘L)", ui, @selector(focusLocation:));
        ui->_resumeAddress.hidden = YES;
        ui->_bookmarkButton = ToolbarIconButton(@"star", @"Bookmark", ui, @selector(toggleBookmark:));
        ui->_address = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 500, 26)];
        ui->_address.placeholderString = @"Search or enter a website";
        ui->_address.accessibilityLabel = @"Address and search";
        ui->_address.bezelStyle = NSTextFieldRoundedBezel;
        ui->_address.focusRingType = NSFocusRingTypeExterior;
        ui->_address.delegate = ui;
        ui->_address.target = ui;
        ui->_address.action = @selector(navigate:);
        [ui->_address setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [ui->_address setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        ui->_snipButton = [NSButton buttonWithTitle:@"Snip" target:ui action:@selector(snip:)];
        ui->_snipButton.image = SnipClaw();
        ui->_snipButton.imagePosition = NSImageLeading;
        ui->_snipButton.toolTip = @"Capture and draw on part of this page (⇧⌘S)";
        ui->_snipButton.accessibilityLabel = @"Snip";
        ui->_backButton = back;
        ui->_forwardButton = forward;
        ui->_reloadButton = reload;
        ui->_sidebarToggle = ToolbarIconButton(@"sidebar.left", @"Hide Sidebar", ui, @selector(toggleSidebar:));
        ui->_agentToggle = ToolbarIconButton(@"sidebar.right", @"Hide Agent", ui, @selector(toggleAgent:));
        ui->_sessionsButton = ToolbarIconButton(@"person.2", @"Agent Sessions", ui, @selector(showAgents:));
        NSButton *more = ToolbarIconButton(@"ellipsis.circle", @"More: Site Data, Zoom and Library", ui, @selector(showMoreMenu:));
        ui->_snipButton.bezelStyle = NSBezelStyleTexturedRounded;
        ui->_snipButton.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_snipButton.heightAnchor constraintEqualToConstant:32].active = YES;
        [ui->_address.heightAnchor constraintEqualToConstant:32].active = YES;
        NSStackView *stack = [NSStackView stackViewWithViews:@[ui->_sidebarToggle, back, forward, reload, ui->_siteButton,
            ui->_address, ui->_resumeAddress, ui->_bookmarkButton, ui->_snipButton, more, ui->_sessionsButton, ui->_agentToggle]];
        stack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        stack.alignment = NSLayoutAttributeCenterY;
        stack.distribution = NSStackViewDistributionFill;
        stack.spacing = 6;
        stack.edgeInsets = NSEdgeInsetsMake(6, 8, 6, 8);
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [bar addSubview:stack];
        ui->_paneHost = [[CrabDropHostView alloc] initWithFrame:NSMakeRect(0, 0, 1030, 816)];
        ui->_paneHost.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_paneHost registerForDraggedTypes:@[CrabTabType]];
        [root addSubview:bar];
        [content addSubview:ui->_paneHost];
        ui->_statusBanner = [[CrabPanelView alloc] initWithFrame:NSMakeRect(0, 0, 360, 30)];
        ui->_statusBanner.layer.cornerRadius = 15;
        ui->_statusBanner.layer.masksToBounds = YES;
        ui->_statusBanner.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_statusBanner.hidden = YES;
        ui->_statusSpinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 14, 14)];
        ui->_statusSpinner.style = NSProgressIndicatorStyleSpinning;
        ui->_statusSpinner.controlSize = NSControlSizeSmall;
        ui->_statusSpinner.displayedWhenStopped = NO;
        ui->_statusSpinner.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_statusSpinner.widthAnchor constraintEqualToConstant:14].active = YES;
        [ui->_statusSpinner.heightAnchor constraintEqualToConstant:14].active = YES;
        ui->_statusIcon = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, 16, 16)];
        ui->_statusIcon.image = [NSImage imageWithSystemSymbolName:@"exclamationmark.triangle.fill" accessibilityDescription:@"Error"];
        ui->_statusIcon.contentTintColor = NSColor.systemOrangeColor;
        ui->_statusIcon.hidden = YES;
        ui->_statusIcon.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_statusIcon.widthAnchor constraintEqualToConstant:16].active = YES;
        [ui->_statusIcon.heightAnchor constraintEqualToConstant:16].active = YES;
        ui->_statusLabel = [NSTextField labelWithString:@""];
        ui->_statusLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        ui->_statusLabel.textColor = NSColor.labelColor;
        ui->_statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        ui->_statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_reviewPopup = [NSButton buttonWithTitle:@"Review…" target:ui action:@selector(reviewPopup:)];
        ui->_reviewPopup.accessibilityLabel = @"Review blocked pop-up";
        ui->_reviewPopup.bezelStyle = NSBezelStyleInline;
        ui->_editFailedAddress = [NSButton buttonWithTitle:@"Edit Address" target:ui action:@selector(editFailedAddress:)];
        ui->_editFailedAddress.bezelStyle = NSBezelStyleInline;
        ui->_dismissNotice = ShareIcon(@"xmark.circle.fill", @"Dismiss blocked pop-up", ui, @selector(dismissNotice:));
        ui->_reviewPopup.hidden = ui->_editFailedAddress.hidden = ui->_dismissNotice.hidden = YES;
        NSStackView *statusStack = [NSStackView stackViewWithViews:@[ui->_statusSpinner, ui->_statusIcon, ui->_statusLabel,
            ui->_reviewPopup, ui->_editFailedAddress, ui->_dismissNotice]];
        statusStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        statusStack.alignment = NSLayoutAttributeCenterY;
        statusStack.spacing = 6;
        statusStack.edgeInsets = NSEdgeInsetsMake(7, 12, 7, 14);
        statusStack.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_statusBanner addSubview:statusStack];
        [content addSubview:ui->_statusBanner];
        ui->_findBar = [[CrabPanelView alloc] initWithFrame:NSMakeRect(0, 0, 360, 36)];
        ui->_findBar.layer.cornerRadius = 18;
        ui->_findBar.layer.masksToBounds = YES;
        ui->_findBar.translatesAutoresizingMaskIntoConstraints = NO;
        ui->_findBar.hidden = YES;
        ui->_findField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
        ui->_findField.placeholderString = @"Find in page";
        ui->_findField.delegate = (id<NSSearchFieldDelegate>)ui;
        ui->_findField.accessibilityLabel = @"Find in page";
        ui->_findField.focusRingType = NSFocusRingTypeExterior;
        ui->_findField.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_findField.widthAnchor constraintEqualToConstant:200].active = YES;
        ui->_findStatus = [NSTextField labelWithString:@""];
        ui->_findStatus.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        ui->_findStatus.textColor = NSColor.secondaryLabelColor;
        ui->_findStatus.alignment = NSTextAlignmentCenter;
        ui->_findStatus.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_findStatus.widthAnchor constraintEqualToConstant:94].active = YES;
        NSButton *findPrev = ToolbarIconButton(@"chevron.up", @"Previous Match", ui, @selector(findPrevious:));
        NSButton *findNext = ToolbarIconButton(@"chevron.down", @"Next Match", ui, @selector(findNext:));
        NSButton *findClose = ToolbarIconButton(@"xmark", @"Close Find", ui, @selector(closeFind:));
        NSStackView *findStack = [NSStackView stackViewWithViews:@[ui->_findField, ui->_findStatus, findPrev, findNext, findClose]];
        findStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        findStack.alignment = NSLayoutAttributeCenterY;
        findStack.spacing = 4;
        findStack.edgeInsets = NSEdgeInsetsMake(4, 10, 4, 8);
        findStack.translatesAutoresizingMaskIntoConstraints = NO;
        [ui->_findBar addSubview:findStack];
        [content addSubview:ui->_findBar];
        [root addSubview:sidebar];
        [root addSubview:content];
        [root addSubview:ui->_chatPane];
        [root addSubview:ui->_chatDivider];
        [root addSubview:sidebarDivider];
        [NSLayoutConstraint activateConstraints:@[
            ui->_sidebarInset = [sidebar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
            [sidebar.topAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [sidebar.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            ui->_sidebarWidthConstraint,
            [sidebarDivider.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
            [sidebarDivider.topAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [sidebarDivider.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            [sidebarDivider.widthAnchor constraintEqualToConstant:1],
            ui->_chatWidthConstraint,
            ui->_agentInset = [ui->_chatPane.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
            [ui->_chatPane.topAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [ui->_chatPane.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            [ui->_chatDivider.trailingAnchor constraintEqualToAnchor:ui->_chatPane.leadingAnchor],
            [ui->_chatDivider.topAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [ui->_chatDivider.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            [ui->_chatDivider.widthAnchor constraintEqualToConstant:1],
            [content.leadingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
            [content.trailingAnchor constraintEqualToAnchor:ui->_chatPane.leadingAnchor],
            [content.topAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [content.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            [ui->_profilePopup.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:10],
            [ui->_profilePopup.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-10],
            [ui->_profilePopup.topAnchor constraintEqualToAnchor:sidebar.topAnchor constant:14],
            [ui->_profilePopup.heightAnchor constraintEqualToConstant:28],
            [scroll.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor],
            [scroll.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
            [scroll.topAnchor constraintEqualToAnchor:ui->_profilePopup.bottomAnchor constant:8],
            [scroll.bottomAnchor constraintEqualToAnchor:ui->_workAttention.topAnchor constant:-8],
            ui->_workAttentionHeight,
            [ui->_workAttention.bottomAnchor constraintEqualToAnchor:ui->_requestsButton.topAnchor constant:-2],
            ui->_requestsHeight,
            [ui->_requestsButton.bottomAnchor constraintEqualToAnchor:ui->_agentButton.topAnchor constant:-2],
            [ui->_requestsButton.leadingAnchor constraintEqualToAnchor:ui->_agentButton.leadingAnchor],
            [ui->_requestsButton.trailingAnchor constraintEqualToAnchor:ui->_agentButton.trailingAnchor],
            [ui->_workAttention.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:16],
            [ui->_workAttention.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-12],
            [ui->_agentButton.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:10],
            [ui->_agentButton.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-10],
            [ui->_agentButton.heightAnchor constraintEqualToConstant:34],
            [ui->_agentButton.bottomAnchor constraintEqualToAnchor:newBtn.topAnchor constant:-8],
            [newBtn.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:10],
            [newBtn.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-10],
            [closeBtn.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-10],
            [closeBtn.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-10],
            [bar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
            [bar.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
            [bar.topAnchor constraintEqualToAnchor:root.topAnchor],
            [bar.heightAnchor constraintEqualToConstant:44],
            [stack.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:bar.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [ui->_paneHost.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [ui->_paneHost.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
            [ui->_paneHost.topAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [ui->_paneHost.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
            [statusStack.leadingAnchor constraintEqualToAnchor:ui->_statusBanner.leadingAnchor],
            [statusStack.trailingAnchor constraintEqualToAnchor:ui->_statusBanner.trailingAnchor],
            [statusStack.topAnchor constraintEqualToAnchor:ui->_statusBanner.topAnchor],
            [statusStack.bottomAnchor constraintEqualToAnchor:ui->_statusBanner.bottomAnchor],
            [ui->_statusBanner.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
            [ui->_statusBanner.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:10],
            [ui->_statusBanner.leadingAnchor constraintGreaterThanOrEqualToAnchor:content.leadingAnchor constant:12],
            [ui->_statusBanner.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-12],
            [findStack.leadingAnchor constraintEqualToAnchor:ui->_findBar.leadingAnchor],
            [findStack.trailingAnchor constraintEqualToAnchor:ui->_findBar.trailingAnchor],
            [findStack.topAnchor constraintEqualToAnchor:ui->_findBar.topAnchor],
            [findStack.bottomAnchor constraintEqualToAnchor:ui->_findBar.bottomAnchor],
            [ui->_findBar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
            [ui->_findBar.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:10],
        ]];
        window.contentView = root;
        window.contentMinSize = NSMakeSize(900, 520);
        [window center];
        NSDictionary *placement = gWindowPlacements[ui->_windowId];
        if ([placement[@"frame"] length] > 0 && [placement[@"frame"] length] <= 256) {
            [window setFrameFromString:placement[@"frame"]];
            if (!window.screen) [window center];
        } else if (gWindows.count > 1) {
            NSRect previous = gWindows[gWindows.count - 2]->_window.frame;
            [window cascadeTopLeftFromPoint:NSMakePoint(NSMinX(previous) + 24, NSMaxY(previous) - 24)];
        }
        ui->_sidebarCollapsed = [placement[@"sidebarCollapsed"] boolValue];
        ui->_agentHidden = [placement[@"agentHidden"] boolValue];
        ui->_agentFirst = [placement[@"agentFirst"] boolValue];
        if (gRestoringWindows) [window orderBack:nil];
        else ShowWithoutActivation(window);
        BindWindowCommands(ui);
        BuildAndSelectForSpace(ui);
        UpdateControlAvailability(ui);
        UpdateBookmarkState(ui);
        UpdateChatVisibility(ui);
        RefreshChatPane(ui);
        UpdateChatSaveButton(ui);
        RefreshAgentMode(ui);
        return YES;
    }
}

uint64_t crab_ui_open_workspace(const void *stateBytes, size_t stateLen, MetadataPolicy remember) {
    @autoreleasepool {
        if (!NSThread.isMainThread || !remember) return 0;
        gRememberMetadata = remember;
        NSData *data = [NSData dataWithBytes:stateBytes length:stateLen];
        NSDictionary *state = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
        if (![state isKindOfClass:NSDictionary.class]) return 0;
        StartQuietApplication();
        gWindows = [NSMutableArray array];
        gReopenWindows = [NSMutableArray array];
        gDiscardedTabs = [NSMutableDictionary dictionary];
        gWindowPlacements = [NSMutableDictionary dictionary];
        gPageHook = state[@"pageHook"] ?: @"";
        gGoogleConfigured = [state[@"googleConfigured"] boolValue];
        gSeparateStorage = 0;
        gLegacyProfiles = state[@"legacyProfiles"] ?: @[];
        gFrameHook = state[@"frameHook"] ?: @"";
        gSharePoint = state[@"sharePoint"];
        gFindCount = state[@"findCount"];
        gClosedWindows = [NSMutableOrderedSet orderedSet];
        InstallBrowserDelegate();
        if (NSApp.active) [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        gViews = [NSMutableDictionary dictionary];
        gWebObservers = [NSMutableDictionary dictionary];
        gProfiles = [NSMutableArray array];
        gPatchPath = state[@"patch"] ?: @"";
        gSupportPath = state[@"support"] ?: @"";
        gSetupGuide = state[@"setup"];
        gSetupStarted = NSDate.date.timeIntervalSince1970;
        gAcceptedReplies = [NSMutableSet set];
        RefreshCooperation();
        gChatDrafts = [NSMutableDictionary dictionary];
        gDraftQuestions = [NSMutableDictionary dictionary];
        gClipDrafts = [NSMutableDictionary dictionary];
        gSentSnips = [NSMutableDictionary dictionary];
        gChatDraftEdited = [NSMutableSet set];
        gSeenTurnIds = [NSMutableSet set];
        gSavedConversations = [NSMutableArray array];
        gConversationsArchiveError = nil;
        LoadSavedConversationsFromDisk();
        gOps = [NSMutableArray array];
        gLibraryLaunch = NSUUID.UUID.UUIDString;
        gLibrarySequence = 0;
        gLibraryPending = NO;
        gLibraryRetries = [NSMutableDictionary dictionary];
        gHistory = [state[@"history"] isKindOfClass:NSArray.class] ? [state[@"history"] mutableCopy] : nil;
        gBookmarks = [NSMutableArray arrayWithArray:state[@"bookmarks"] ?: @[]];
        gDownloads = [NSMutableArray array];
        for (NSDictionary *row in state[@"downloads"] ?: @[]) [gDownloads addObject:[row mutableCopy]];
        gPrivateWork = [NSMutableDictionary dictionary];
        gWorkItems = [NSMutableArray array];
        for (NSDictionary *row in state[@"workItems"] ?: @[]) [gWorkItems addObject:[row mutableCopy]];
        gAgentPermissionScope = state[@"agentPermissionScope"];
        gSettings = [state[@"settings"] isKindOfClass:NSDictionary.class] ? state[@"settings"] : @{};
        gCatalogueNames = [NSSet setWithArray:state[@"toolNames"] ?: @[]];
        NSDictionary *scene = state[@"scene"];
        gBaseBatchID = scene[@"baseBatchID"] ?: @"";
        gPatchWriter = dispatch_queue_create("com.crabscape.workspace", DISPATCH_QUEUE_SERIAL);
        gCheckpointDue = 0;
        gCheckpointWriting = NO;
        gAgentProfileName = scene[@"agentProfileName"];
        // Mutable containers are the live representation of Blood's typed scene.
        for (NSMutableDictionary *profile in scene[@"profiles"]) {
            profile[@"isIncognito"] = @NO;
            [gProfiles addObject:profile];
        }
        for (NSDictionary *entry in gSettings[@"windowPlacements"]) {
            if ([entry[@"id"] length]) gWindowPlacements[entry[@"id"]] = entry;
        }
        BOOL restore = !gSettings[@"restoreSessionOnLaunch"] || [gSettings[@"restoreSessionOnLaunch"] boolValue];
        NSString *preferred = scene[@"focusedWindow"];
        gRestoringWindows = YES;
        for (NSDictionary *row in scene[@"windows"]) {
            if (!restore && ![row[@"id"] isEqual:preferred]) {
                // Leave unopened windows on disk. Reopen Window can still
                // restore them, including their profile and split layouts.
                NSMutableArray *spaces = [NSMutableArray array];
                for (NSDictionary *profile in gProfiles) {
                    for (NSDictionary *space in [profile[@"spaces"] copy]) {
                        if (![space[@"windowId"] isEqual:row[@"id"]]) continue;
                        [spaces addObject:space];
                        [profile[@"spaces"] removeObjectIdenticalTo:space];
                    }
                }
                [gReopenWindows addObject:@{@"id":row[@"id"], @"activeSpace":row[@"activeSpace"], @"spaces":spaces}];
                continue;
            }
            CrabWindowController *ui = [CrabWindowController new];
            ui->_windowId = row[@"id"];
            if (!OpenBrowserWindow(ui, row[@"activeSpace"])) { gRestoringWindows = NO; return 0; }
        }
        gRestoringWindows = NO;
        if (!gWindows.count) return 0;
        CrabWindowController *front = WindowWithID(preferred) ?: gWindows.firstObject;
        if (NSApp.active) ShowWithoutActivation(front->_window);
        BindWindowCommands(front);
        WorkspaceChanged();
        if ([state[@"shellControl"] boolValue] && gSupportPath.length) StartShellControlServer(gSupportPath);
        if (gSupportPath.length) StartAgentProxyServer(gSupportPath);
        RegisterAgentWindow(YES);
        return 1;
    }
}

uint64_t crab_ui_read_request(void *out, size_t capacity) {
    if (!gUiRequest || gUiRequest.length != capacity) return 0;
    // A sheet may finish inside nextEventMatchingMask: before AppKit
    // dispatches one more event. Check live page grants at the handoff.
    if (gUiMaySend && !gUiMaySend()) return 0;
    [gUiRequest getBytes:out length:capacity];
    return capacity;
}

void crab_ui_complete(const void *bytes, size_t length) {
    @autoreleasepool {
        void (^reply)(NSDictionary *) = gUiReply;
        if (!reply) return;
        gUiMaySend = nil;
        gUiReply = nil;
        gUiRequest = nil;
        id result = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:length] options:0 error:nil];
        reply([result isKindOfClass:NSDictionary.class] ? result : nil);
    }
}

uint64_t crab_ui_run(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        static NSTimeInterval lastDownloadPoll;
        while (!gClosed) {
            // At this point no command has been handed to Blood. Do not
            // replay an edit or a review queued just before the lock.
            if (gLocked && gUiRequest) {
                gUiMaySend = nil;
                gUiRequest = nil;
                gUiReply = nil;
                gWorkStamp = nil;
            }
            // A cancellation from Lock invalidates Blood's verifier before
            // the unlock panel waits. Never displace another UI transaction.
            if (!gUiRequest && gAccountEvent) {
                __weak CrabAccount *account = gAccount;
                QueueUIRequest(gAccountEvent, ^(NSDictionary *reply) { [account receive:reply]; });
                gAccountEvent = nil;
                return gUiRequest.length;
            }
            if (gLocked) { @autoreleasepool { PresentBrowserLock(); } continue; }
            if (!gUiRequest && FrontWindow()) RankChoices(FrontWindow());
            if (gUiRequest) return gUiRequest.length;
            @autoreleasepool {
                NSTimeInterval wait = (gShellListenFd >= 0 || gAgentProxyListenFd >= 0) ? 0.05 : 0.2;
                NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:wait]
                                                         inMode:NSDefaultRunLoopMode dequeue:YES];
                if (event) [NSApp sendEvent:event];
                if (gClosed) break;
                if (gLocked || gUiRequest) continue;
                if (gShellListenFd >= 0) ProcessShellControl(FrontWindow());
                if (gClosed || gLocked) continue;
                if (gAgentProxyListenFd >= 0) ProcessAgentProxy();
                NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
                if (now - lastDownloadPoll >= 0.35) {
                    lastDownloadPoll = now;
                    FlushRevocations();
                    RefreshCooperation();
                    for (CrabWindowController *ui in gWindows.copy) {
                        for (NSDictionary *tab in ui->_tabs) ReadPlayback(tab[@"id"],nil);
                        RefreshSiteRequests(ui);
                        UpdateSiteButton(ui);
                        RefreshChatPane(ui);
                        RefreshAgentMode(ui);
                    }
                    RefreshDownloadProgress();
                    CheckpointWindows(NSProcessInfo.processInfo.systemUptime);
                    SyncLibrary(now);
                    SyncWorkInbox(FrontWindow(), NO);
                }
            }
        }
        if (gAccessFD >= 0) {
            DropBrowserAccess();
            SetAgentControl(NO, YES);
        }
        RegisterAgentWindow(NO);
        ShutdownShellControl();
        ShutdownAgentProxy();
        return 0;
    }
}

void crab_ui_stop(void) {
    @autoreleasepool {
        gUiMaySend = nil;
        gUiReply = nil;
        gUiRequest = nil;
        CloseSiteDataFor(nil);
        [gSecurity done:nil];
        gAccountEvent = nil;
        ShutdownShellControl();
        ShutdownAgentProxy();
        gClosed = YES;
        for (CrabWindowController *ui in gWindows.copy) {
            EndHandoff(ui);
            ui->_retired = YES;
            [ui->_window close];
            for (NSDictionary *space in ui->_spaceChoices) {
                for (NSDictionary *tab in space[@"tabs"]) ReleaseBrowserTab(ui, tab[@"id"]);
            }
        }
        [gWindows removeAllObjects];
        gRevokedShares = nil;
        gChangedShares = nil;
    }
}

void crab_ui_storage_notice(const void *folder, size_t folderLen, const void *title, size_t titleLen, const void *message, size_t messageLen) {
    @autoreleasepool {
        StartQuietApplication();
        NSAlert *alert = [NSAlert new];
        alert.messageText = Text(title, titleLen);
        alert.informativeText = Text(message, messageLen);
        [alert addButtonWithTitle:@"OK"];
        NSString *path = Text(folder, folderLen).stringByStandardizingPath;
        if (path.length) [alert addButtonWithTitle:@"Show in Finder"];
        if (QuietChoice(alert) == NSAlertSecondButtonReturn)
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path isDirectory:YES]]];
    }
}

uint64_t crab_ui_confirm(const void *title, size_t titleLen, const void *message, size_t messageLen) {
    @autoreleasepool {
        StartQuietApplication();
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = Text(title, titleLen) ?: @"";
        alert.informativeText = Text(message, messageLen) ?: @"";
        [alert addButtonWithTitle:@"Deny"];
        [alert addButtonWithTitle:@"Allow Once"];
        NSModalResponse response = QuietChoice(alert);
        if (response == NSAlertSecondButtonReturn) return 1;
        return 0;
    }
}
