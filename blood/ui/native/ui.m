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

@class CrabUiDelegate;
static CrabUiDelegate *gDelegate = nil;
static NSWindow *gWindow = nil;
static NSView *gPaneHost = nil;
static NSTableView *gTable = nil;
static NSTextField *gAddress = nil;
static NSMutableArray<NSMutableDictionary *> *gTabs = nil;
static NSMutableDictionary<NSString *, WKWebView *> *gViews = nil;
static NSMutableDictionary<NSString *, NSString *> *gPaneItems = nil;
static NSMutableDictionary<NSString *, NSView *> *gPaneViews = nil;
static NSDictionary *gLayout = nil;
static NSString *gActiveTab = nil;
static NSString *gActivePane = nil;
static NSString *gProfileUUID = nil;
static NSString *gPatchPath = nil;
static NSMutableArray<NSString *> *gNewIds = nil;
static NSMutableArray<NSString *> *gClosedIds = nil;
static NSButton *gHandoffButton = nil;
static NSButton *gCloseButton = nil;
static NSButton *gBackButton = nil;
static NSButton *gForwardButton = nil;
static NSButton *gReloadButton = nil;
static NSButton *gStopButton = nil;
static NSButton *gZoomOutButton = nil;
static NSButton *gZoomInButton = nil;
static NSButton *gCookiesButton = nil;
static NSButton *gLibraryButton = nil;
static BOOL gHandoffActive = NO;
static BOOL gClosed = NO;
static BOOL gUpdating = NO;
static BOOL gLaunched = NO;
static BOOL gSwitching = NO;
static BOOL gDraggingTab = NO;
static NSMutableArray<NSMutableDictionary *> *gProfiles = nil;
static NSMutableDictionary *gSpace = nil;
static NSMutableArray<NSMutableDictionary *> *gSpaceChoices = nil;
static NSPopUpButton *gProfilePopup = nil;
static NSMutableArray *gHistory = nil;
static NSMutableArray *gBookmarks = nil;
static NSMutableArray *gDownloads = nil;
static NSMutableArray *gWorkItems = nil;
static NSDictionary *gSettings = nil;
static NSString *gDownloadsDirectory = nil;
static NSMutableSet<NSString *> *gSuppressedDownloadIds = nil;
static NSString *gSupportPath = nil;
static NSMutableArray<NSDictionary *> *gOps = nil;
static NSButton *gBookmarkButton = nil;
static NSString *gNewTabPendingURL = nil;
static NSInteger gLocalCounter = 0;
static NSInteger gEntityCounter = 0;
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
static BOOL UIIdInUse(NSString *uid) {
    if (!uid.length || !gProfiles) return NO;
    for (NSDictionary *p in gProfiles) {
        if ([p[@"id"] isEqual:uid]) return YES;
        for (NSDictionary *s in p[@"spaces"]) {
            if ([s[@"id"] isEqual:uid]) return YES;
            for (NSDictionary *t in s[@"tabs"]) if ([t[@"id"] isEqual:uid]) return YES;
            for (NSString *pn in (NSDictionary *)s[@"panes"]) if ([pn isEqual:uid]) return YES;
        }
    }
    return NO;
}
static NSString *UniqueUIId(NSString *prefix) {
    NSString *out = @"";
    do {
        gEntityCounter++;
        out = [NSString stringWithFormat:@"%@_ui_%d_%ld", prefix, (int)getpid(), (long)gEntityCounter];
    } while (UIIdInUse(out));
    return out;
}
static NSString *UniqueStorageId(void) {
    NSInteger n = 1;
    while (YES) {
        NSString *candidate = [NSString stringWithFormat:@"profile_%ld", (long)n];
        BOOL used = NO;
        for (NSDictionary *p in gProfiles) if ([p[@"storageID"] isEqual:candidate]) { used = YES; break; }
        if (!used) return candidate;
        n++;
    }
}
static NSPanel *gLibraryPanel = nil;
static NSTableView *gLibraryTable = nil;
static NSSearchField *gLibrarySearch = nil;
static NSSegmentedControl *gLibraryTabs = nil;
static NSButton *gLibraryOpenButton = nil;
static NSButton *gLibraryRemoveButton = nil;
static NSButton *gLibraryClearButton = nil;
static NSButton *gLibraryCancelButton = nil;
static NSButton *gWorkApproveButton = nil;
static NSButton *gWorkChangesButton = nil;
static NSButton *gWorkDiscardButton = nil;
static NSButton *gWorkDoneButton = nil;
static NSButton *gWorkCheckButton = nil;
static NSMutableDictionary<NSString *, NSMutableArray *> *gPrivateWork;
static NSData *gUiRequest;
static NSDictionary *gWorkStamp, *gPendingReview;
static NSButton *gKeepReply, *gSideReview;
static NSSegmentedControl *gWorkSwitcher;
static NSView *gSideWork;
static NSScrollView *gChatScroll;
static NSTextView *gSideWorkText;
static NSPopUpButton *gSideWorkPicker;
static NSString *gSelectedWorkId;
static NSAlert *gReviewSheet;
static NSButton *gShowCompleted;
static NSTextField *gWorkAttention;
static NSMenuItem *gDismissWork;
static NSLayoutConstraint *gWorkDetailHeight, *gWorkAttentionHeight, *gWorkListBottom;
static NSScrollView *gWorkDetails;
static NSTextView *gWorkDetailText;
static NSString *gWorkLoadError;
static NSTimeInterval gWorkNextUpdate;
static NSPanel *gObservationPanel = nil;
static NSTextField *gObservationClaim = nil;
static NSTextField *gObservationPhrase = nil;
static NSTextField *gObservationStatus = nil;
static NSTextView *gObservationText = nil;
static NSString *gObservationWorkId = nil;
static NSMutableDictionary<NSString *, NSMutableDictionary *> *gWorkObservations = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gWorkObservationTokens = nil;
static NSString *gLibraryKind = nil;
static NSArray *gLibraryRows = nil;
static NSString *gLibraryQuery = @"";
static NSPanel *gPermissionPanel;
static NSButton *gSiteButton;
static NSDictionary *gRecentPermission;
static NSArray *gPermissionRows;
static NSString *gAgentPermissionScope;
static NSPopUpButton *gPermissionProfile, *gPermissionSite;
static NSButton *gPermissionForget, *gPermissionClear;
static NSTextField *gPermissionStatus;
static NSPanel *gSettingsPanel = nil;
static NSTextField *gSettingsSearchField = nil;
static NSTextField *gSettingsZoomField = nil;
static NSTextField *gSettingsDownloadField = nil;
static NSButton *gSettingsRestoreCheckbox = nil;
static NSVisualEffectView *gFindBar = nil;
static NSSearchField *gFindField = nil;
static NSTextField *gFindStatus = nil;
static NSView *gChatPane = nil;
static NSView *gChatDivider = nil;
static NSLayoutConstraint *gChatWidthConstraint = nil;
static NSTextView *gChatText = nil;
static NSTextField *gChatInput = nil;
static NSTextField *gChatStatus = nil;
static NSString *gChatRaw = nil;
static NSString *gChatPendingPrompt = nil;
static NSString *gChatPromptPage;
static NSMutableDictionary *gPrivateQuestions;
static BOOL WakePrivateRecipients(void);
static BOOL WaitingTurn(NSDictionary *turn);
static NSUInteger gCaptureIntent;
static NSDictionary *PageSessionRecordForTab(NSString *tabId);
static NSString *ConversationString(NSDictionary *dict, NSString *key);
static NSTimeInterval gChatPromptExpiry;
static BOOL gChatPermission;
static NSStackView *gChatContextStack = nil;
static NSButton *gSharePageButton = nil;
static NSArray *gChatContextRows = nil;
static NSString *gChatContextSignature = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gTabDocumentVersions = nil;
static NSMutableDictionary<NSString *, NSMutableArray *> *gPrivateSharedContexts = nil;
static NSMutableArray<NSMutableDictionary *> *gSavedConversations = nil;
static NSMutableDictionary<NSString *, NSString *> *gChatDrafts = nil;
static NSMutableSet<NSString *> *gChatDraftEdited = nil;
static BOOL gChatRawInitialized = NO;
static NSButton *gChatSaveButton = nil;
static NSButton *gPageThreadButton = nil;
static NSPanel *gPageThreadPanel = nil;
static NSTextField *gPageThreadHeader = nil;
static NSTextField *gPageThreadStatus = nil;
static NSTextView *gPageThreadText = nil;
static NSButton *gPageThreadCancelButton = nil;
static NSButton *gFollowUpButton, *gReviseButton;
static NSRange gLatestAnswerRange;
static NSString *gLatestAnswerId;
static NSString *gPageThreadTabId = nil;
static NSMutableSet<NSString *> *gSeenTurnIds = nil;
static NSString *gConversationsArchiveError = nil;
static NSInteger gSavedSyncSequence = 0;
static int gShellListenFd = -1;
static NSString *gShellSocketPath = nil;
static NSMutableDictionary<NSNumber *, NSMutableData *> *gShellClients = nil;
static NSView *gSidebarView = nil;
static NSView *gSidebarDividerView = nil;
static NSLayoutConstraint *gSidebarWidthConstraint = nil;
static BOOL gSidebarCollapsed = NO;
static int gAgentProxyListenFd = -1;
static NSString *gAgentProxySocketPath = nil;
static NSString *gAgentProxyTokenPath = nil;
static NSString *gAgentProxyToken = nil;
static NSMutableDictionary<NSNumber *, NSMutableData *> *gAgentProxyClients = nil;
static NSMutableDictionary<NSString *, NSString *> *gPendingURLs = nil;
static NSMutableDictionary<NSString *, NSString *> *gTabErrors = nil;
static NSMutableDictionary<NSString *, id> *gWebObservers = nil;
static NSVisualEffectView *gStatusBanner = nil;
static NSMenu *gTabMenu = nil;
static NSProgressIndicator *gStatusSpinner = nil;
static NSImageView *gStatusIcon = nil;
static NSTextField *gStatusLabel = nil;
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
    NSColor *base = SidebarFillColor();
    NSGradient *gradient = [[NSGradient alloc] initWithStartingColor:base endingColor:[base colorWithAlphaComponent:0.0]];
    [gradient drawInRect:self.bounds angle:90];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}
@end

@interface CrabSidebarView : NSView
@end
@implementation CrabSidebarView
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = SidebarFillColor().CGColor;
    }
    return self;
}
- (BOOL)isOpaque { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    self.layer.backgroundColor = SidebarFillColor().CGColor;
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.layer.backgroundColor = SidebarFillColor().CGColor;
}
@end

static NSDictionary *TabForId(NSString *tabId) {
    for (NSDictionary *tab in gTabs) if ([tab[@"id"] isEqual:tabId]) return tab;
    return nil;
}

static NSString *PromptForNote(NSString *title, NSString *message) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = message ?: @"";
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    field.placeholderString = @"Note (optional)";
    alert.accessoryView = field;
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert.window setInitialFirstResponder:field];
    if ([alert runModal] != NSAlertFirstButtonReturn) return nil;
    return [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSString *PromptForText(NSString *title, NSString *message, NSString *initial, NSString *action) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = message ?: @"";
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    field.stringValue = initial ?: @"";
    alert.accessoryView = field;
    [alert addButtonWithTitle:action];
    [alert addButtonWithTitle:@"Cancel"];
    [alert.window setInitialFirstResponder:field];
    if ([alert runModal] != NSAlertFirstButtonReturn) return nil;
    NSString *name = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return name.length ? name : nil;
}

static NSString *PromptForName(NSString *title, NSString *message, NSString *initial) {
    return PromptForText(title, message, initial, @"Save");
}

static void ShowError(NSString *message) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"CrabScape";
    alert.informativeText = message ?: @"Operation failed";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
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

static BOOL ActiveProfileIncognito(void) {
    NSString *pid = gSpace[@"profileId"];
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

static void RefreshObservationPanel(void);
static void InvalidateWorkObservation(NSString *wid) {
    if (!wid.length) return;
    if (!gWorkObservationTokens) gWorkObservationTokens = [NSMutableDictionary dictionary];
    NSInteger next = [gWorkObservationTokens[wid] integerValue] + 1;
    gWorkObservationTokens[wid] = @(next);
    if (gWorkObservations) [gWorkObservations removeObjectForKey:wid];
    if (gObservationPanel.visible && [gObservationWorkId isEqual:wid]) RefreshObservationPanel();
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
    if (changed && gObservationPanel.visible) RefreshObservationPanel();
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

static void RefreshObservationPanel(void) {
    if (!gObservationPanel) return;
    NSDictionary *item = FindWorkItem(gObservationWorkId ?: @"");
    if (!item) {
        gObservationClaim.stringValue = @"Work item is no longer available.";
        gObservationStatus.stringValue = @"Session-only check · nothing is saved to the workspace, agent or audit log";
        gObservationText.string = @"Select a work item to inspect its claim.";
        return;
    }
    NSString *title = [item[@"title"] isKindOfClass:NSString.class] ? item[@"title"] : @"Work";
    NSString *summary = [item[@"summary"] isKindOfClass:NSString.class] ? item[@"summary"] : @"";
    if (summary.length > 400) summary = [[summary substringToIndex:400] stringByAppendingString:@"…"];
    NSString *author = [item[@"authorSessionID"] isKindOfClass:NSString.class] && ((NSString *)item[@"authorSessionID"]).length ? item[@"authorSessionID"] : @"unknown";
    NSString *state = [item[@"state"] isKindOfClass:NSString.class] && ((NSString *)item[@"state"]).length ? item[@"state"] : @"readyForReview";
    gObservationClaim.stringValue = [NSString stringWithFormat:@"Agent claim (not verified): %@\n%@\n%@ · revision %@ · author %@ · state %@",
        title, summary, item[@"id"] ?: @"", item[@"revision"] ?: @0, author, state];
    gObservationStatus.stringValue = @"Session-only check · never saved to the workspace, agent or audit log";
    NSMutableDictionary *obs = WorkObservationForWork(item);
    NSMutableString *out = [NSMutableString string];
    if (!obs) {
        [out appendString:@"No check has been run for this work generation in this browser session.\n\n"];
        [out appendString:@"Choose Check Result to read the referenced pages that are already open in this window. Nothing is fetched, created or shared.\n\n"];
        [out appendString:@"Only rendered page text is read. A check cannot verify form values, payments, server-side saves or submissions."];
        gObservationText.string = out;
        return;
    }
    NSArray *pages = [obs[@"pages"] isKindOfClass:NSArray.class] ? obs[@"pages"] : @[];
    NSInteger referenced = [obs[@"referencedCount"] integerValue];
    NSUInteger captured = 0, found = 0, missing = 0, unavailable = 0, changed = 0;
    BOOL historical = NO;
    for (NSDictionary *page in pages) {
        NSString *status = page[@"status"] ?: @"";
        if ([status isEqual:@"captured"]) {
            captured += 1;
            if ([page[@"matched"] isKindOfClass:NSNumber.class]) {
                if ([page[@"matched"] boolValue]) found += 1; else missing += 1;
            }
            if ([page[@"historical"] boolValue]) historical = YES;
        } else if ([status isEqual:@"changed"]) {
            changed += 1;
            historical = YES;
        } else {
            unavailable += 1;
        }
    }
    NSString *phrase = [obs[@"checkedPhrase"] isKindOfClass:NSString.class] ? obs[@"checkedPhrase"] : @"";
    NSString *stateText = @"Unavailable";
    if (captured > 0) {
        if (captured < (NSUInteger)MAX(referenced, 1) || changed > 0 || unavailable > 0) stateText = @"Partial";
        else stateText = @"Complete";
    }
    if (historical && captured > 0) stateText = [stateText stringByAppendingString:@" · historical capture (page changed after the check)"];
    [out appendFormat:@"Result: %@\n", stateText];
    [out appendFormat:@"Checked: %@\n", ObservationTime(obs[@"checkedAt"])];
    if (phrase.length) [out appendFormat:@"Checked phrase: “%@”\n", phrase];
    else [out appendString:@"Checked phrase: none entered\n"];
    if (captured > 0) {
        if (phrase.length) {
            [out appendFormat:@"Phrase matches: %lu found · %lu missing across %lu captured page(s)\n", (unsigned long)found, (unsigned long)missing, (unsigned long)captured];
        } else {
            [out appendFormat:@"Captured pages: %lu of %ld referenced\n", (unsigned long)captured, (long)referenced];
        }
        if (historical) [out appendString:@"The capture is historical and may not match the live page.\n"];
    }
    NSString *note = [obs[@"note"] isKindOfClass:NSString.class] ? obs[@"note"] : @"";
    if (note.length) [out appendFormat:@"Note: %@\n", note];
    [out appendString:@"\n"];
    NSUInteger idx = 0;
    for (NSDictionary *page in pages) {
        idx += 1;
        NSString *tabId = page[@"tabId"] ?: @"";
        NSString *status = page[@"status"] ?: @"unavailable";
        if ([status isEqual:@"captured"]) {
            NSString *pageUrl = page[@"url"] ?: @"";
            NSString *pageTitle = page[@"title"] ?: @"";
            [out appendFormat:@"Page %lu · %@ · Captured\n", (unsigned long)idx, tabId];
            [out appendFormat:@"Address: %@\n", pageUrl.length ? pageUrl : @"(no address)"];
            [out appendFormat:@"Title: %@\n", pageTitle.length ? pageTitle : @"(untitled)"];
            [out appendFormat:@"Captured: %@\n", ObservationTime(page[@"capturedAt"])];
            if (phrase.length) {
                BOOL matched = [page[@"matched"] isKindOfClass:NSNumber.class] && [page[@"matched"] boolValue];
                [out appendFormat:@"Confirmation phrase: %@\n", matched ? @"found in capture" : @"missing from capture"];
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
            [out appendFormat:@"Page %lu · %@ · Changed page\n", (unsigned long)idx, tabId];
            [out appendFormat:@"Reason: %@\n", page[@"reason"] ?: @"The page changed while it was being read."];
            [out appendFormat:@"Checked: %@\n\n", ObservationTime(page[@"capturedAt"])];
        } else {
            [out appendFormat:@"Page %lu · %@ · Unavailable\n", (unsigned long)idx, tabId];
            [out appendFormat:@"Reason: %@\n", page[@"reason"] ?: @"The page could not be read."];
            [out appendFormat:@"Checked: %@\n\n", ObservationTime(page[@"capturedAt"])];
        }
    }
    [out appendString:@"Scope: This reads rendered page text from existing tabs only. It does not verify form fields, payments, server-side saves or submissions. Matching a phrase means only that the capture contained that literal text at check time."];
    gObservationText.string = out;
}

static NSString *ChatLogPath(void) {
    if (!gSupportPath.length) return @"";
    return [gSupportPath stringByAppendingPathComponent:@"chat.jsonl"];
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

static void AppendChatLine(NSDictionary *event) {
    if (AppendPrivateLine(ChatLogPath(), event)) gChatRaw = nil;
}

static void ClearPagePresentation(void) {
    gChatRaw = nil;
    gChatPendingPrompt = nil;
    gChatPromptPage = nil;
    gChatInput.stringValue = @"";
    gChatText.string = @"";
    gCaptureIntent++;
    if (gPageThreadPanel && [gPageThreadTabId isEqual:gActiveTab]) {
        [gPageThreadPanel orderOut:nil];
        gPageThreadTabId = nil;
        gPageThreadText.string = @"";
        gPageThreadHeader.stringValue = @"";
        gPageThreadStatus.stringValue = @"";
    }
}

static void ScheduleSavedConversationSync(NSString *tabId);
static void RefreshPageThreadPanel(void);

static void AppendChatBlock(NSMutableAttributedString *out, NSString *label, NSString *text, NSColor *roleColor) {
    NSDictionary *roleAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: roleColor ?: NSColor.secondaryLabelColor
    };
    NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
    para.paragraphSpacing = 4;
    para.lineBreakMode = NSLineBreakByWordWrapping;
    NSDictionary *textAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightRegular],
        NSForegroundColorAttributeName: NSColor.labelColor,
        NSParagraphStyleAttributeName: para
    };
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:[label stringByAppendingString:@"\n"] attributes:roleAttrs]];
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:[text stringByAppendingString:@"\n\n"] attributes:textAttrs]];
}

static void RefreshChatPane(void) {
    if (!gChatText) return;
    BOOL private = ActiveProfileIncognito();
    NSString *currentPage = [@"ps_" stringByAppendingString:gActiveTab ?: @""];
    NSString *path = ChatLogPath();
    NSString *raw = !private && path.length ? ([NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"") : @"";
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (gChatRaw && [gChatRaw isEqualToString:raw] && (!gChatPendingPrompt || gChatPromptExpiry > now)) return;
    gChatRaw = raw;
    NSArray *lines = [raw componentsSeparatedByString:@"\n"];
    NSMutableArray *events = [NSMutableArray array];
    for (NSString *line in lines) {
        NSString *trim = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!trim.length) continue;
        NSData *data = [trim dataUsingEncoding:NSUTF8StringEncoding];
        id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSString *page = ConversationString(obj, @"page_session_id");
        if (page.length && ![page isEqual:currentPage]) continue;
        if ([obj isKindOfClass:NSDictionary.class]) [events addObject:obj];
    }
    if (private) {
        for (NSDictionary *turn in PageSessionRecordForTab(gActiveTab)[@"turns"]) {
            [events addObject:@{@"role":@"person", @"text":turn[@"question"] ?: @""}];
            if ([turn[@"state"] isEqual:@"answered"]) [events addObject:@{@"role":@"agent", @"text":turn[@"answer"] ?: @""}];
        }
        for (NSDictionary *event in gPrivateQuestions.allValues) {
            if ([event[@"page_session_id"] isEqual:currentPage] && !event[@"reply"]) [events addObject:event];
        }
    }
    NSMutableSet *replied = [NSMutableSet set];
    for (NSDictionary *ev in events) {
        if (([ev[@"role"] isEqual:@"person"] || [ev[@"role"] isEqual:@"cancelled"]) && [ev[@"reply_to"] isKindOfClass:NSString.class]) [replied addObject:ev[@"reply_to"]];
    }
    NSString *pending = nil;
    NSString *question = nil;
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    for (NSDictionary *ev in events) {
        NSString *role = [ev[@"role"] isKindOfClass:NSString.class] ? ev[@"role"] : @"";
        NSString *text = [ev[@"text"] isKindOfClass:NSString.class] ? ev[@"text"] : @"";
        NSString *label = @"Agent";
        NSColor *roleColor = NSColor.secondaryLabelColor;
        if ([role isEqual:@"person"]) { label = @"You"; roleColor = NSColor.systemBlueColor; }
        else if ([role isEqual:@"question"]) {
            label = @"Agent asks";
            roleColor = NSColor.systemOrangeColor;
            NSString *qid = [ev[@"id"] isKindOfClass:NSString.class] ? ev[@"id"] : @"";
            NSTimeInterval expires = [ev[@"expiresAt"] isKindOfClass:NSNumber.class] ? [ev[@"expiresAt"] doubleValue] : 0;
            if (!pending && qid.length && ![replied containsObject:qid] && expires > now) {
                pending = qid;
                question = text;
                gChatPromptPage = ConversationString(ev, @"page_session_id");
                gChatPermission = [ev[@"kind"] isEqual:@"permission"];
                gChatPromptExpiry = expires;
            }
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
        } else if ([role isEqual:@"cancelled"]) { label = @"Cancelled"; }
        else if ([role isEqual:@"activity"]) { label = @"Activity"; }
        else if ([role isEqual:@"feedback"]) { label = @"Feedback"; roleColor = NSColor.systemOrangeColor; }
        else if ([role isEqual:@"work"]) { label = @"Work"; roleColor = NSColor.systemGreenColor; }
        AppendChatBlock(out, label, text, roleColor);
    }
    if (!events.count) {
        AppendChatBlock(out, @"AGENT",
            @"No agent messages yet.\nQuestions and activity appear here. Open Library → Work to review results.",
            NSColor.tertiaryLabelColor);
    }
    if (pending.length) {
        AppendChatBlock(out, @"Replying to", TruncateText(question, 180), NSColor.systemOrangeColor);
    }
    gChatPendingPrompt = pending;
    if (gChatInput) gChatInput.placeholderString = pending.length ? (gChatPermission ? @"Approve, Decline or Cancel" : @"Answer the agent…") : @"Message the agent…";
    if (gChatStatus) gChatStatus.stringValue = pending.length ? @"Waiting for your reply" : (events.count ? @"Agent channel" : @"Idle");
    [gChatText.textStorage setAttributedString:out];
    if (out.length) [gChatText scrollRangeToVisible:NSMakeRange(out.length, 0)];
    if (gChatRawInitialized && gActiveTab.length) ScheduleSavedConversationSync(gActiveTab);
    gChatRawInitialized = YES;
    if (gPageThreadPanel.visible) RefreshPageThreadPanel();
    else if (gTable) [gTable reloadData];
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

static NSString *NewLocalId(NSString *prefix);

static void ClearSentDraft(NSString *tabId) {
    if (!tabId.length) return;
    gChatDrafts[tabId] = @"";
    [gChatDraftEdited addObject:tabId];
    if ([gActiveTab isEqual:tabId]) gChatInput.stringValue = @"";
    ScheduleSavedConversationSync(tabId);
}

static void PreparePageRequest(NSString *question, NSString *recipient, NSDictionary *revision);

static void SendChatMessage(NSString *raw) {
    NSString *text = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length) return;
    NSString *pending = gChatPendingPrompt;
    if (!pending.length) {
        PreparePageRequest(text, nil, nil);
        return;
    }
    if (!gSupportPath.length || gChatPromptExpiry <= NSDate.date.timeIntervalSince1970 ||
        ![pending hasPrefix:@"q_"] || [pending rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"q_0123456789"].invertedSet].location != NSNotFound) {
        ShowError(@"This question has expired. Your draft is still here.");
        return;
    }
    if (gChatPermission && ![@[@"approve", @"decline", @"cancel"] containsObject:text.lowercaseString]) {
        ShowError(@"Reply with Approve, Decline or Cancel to decide this permission.");
        return;
    }
    if (ActiveProfileIncognito()) {
        NSDictionary *event = gPrivateQuestions[pending];
        if (!event || event[@"reply"] || ![event[@"page_session_id"] isEqual:[@"ps_" stringByAppendingString:gActiveTab ?: @""]]) {
            ShowError(@"This question is no longer waiting. Your draft is still here.");
            return;
        }
        NSMutableDictionary *answered = [event mutableCopy];
        answered[@"reply"] = text;
        gPrivateQuestions[pending] = answered;
        if (!WakePrivateRecipients()) {
            gPrivateQuestions[pending] = event;
            ShowError(@"The agent could not be reached. Your draft is still here.");
            return;
        }
        ClearSentDraft(gActiveTab);
        gChatRaw = nil;
        RefreshChatPane();
        return;
    }
    NSString *apath = [gSupportPath stringByAppendingPathComponent:[NSString stringWithFormat:@"prompt-%@.answer", pending]];
    if (!BNKWritePrivateData(apath, [text dataUsingEncoding:NSUTF8StringEncoding])) {
        ShowError(@"Could not send the reply. Your draft is still here.");
        return;
    }
    AppendChatLine(@{@"role":@"person", @"text":text, @"reply_to":pending, @"page_session_id":gChatPromptPage ?: @""});
    ClearSentDraft(gActiveTab);
    gChatPendingPrompt = nil;
    gChatRaw = nil;
    RefreshChatPane();
}

static void UpdateChatVisibility(void) {
    if (!gChatPane || !gWindow) return;
    BOOL show = (gWindow.frame.size.width >= 1180.0);
    gChatPane.hidden = !show;
    gChatDivider.hidden = !show;
    if (gChatWidthConstraint) gChatWidthConstraint.constant = show ? 300.0 : 0.0;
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
    [gOps addObject:op];
}

static BOOL IsWebURL(NSString *url) {
    if (!url.length) return NO;
    return [url hasPrefix:@"http://"] || [url hasPrefix:@"https://"];
}

static NSString *NewLocalId(NSString *prefix) {
    gLocalCounter++;
    return [NSString stringWithFormat:@"%@_ui_%d_%ld", prefix, (int)getpid(), (long)gLocalCounter];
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

static NSMutableDictionary *LoadPageSessionsRoot(void) {
    NSString *path = PageSessionsPath();
    NSDictionary *file = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    NSDictionary *stamp = file ? @{@"i":file[NSFileSystemFileNumber], @"size":file[NSFileSize], @"time":file[NSFileModificationDate]} : @{};
    if ([stamp isEqual:gPageStamp] && gPageSnapshot) return [gPageSnapshot mutableCopy];
    NSData *data = file ? [NSData dataWithContentsOfFile:path] : nil;
    id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (file && (![obj isKindOfClass:NSDictionary.class] || ![obj[@"sessions"] isKindOfClass:NSArray.class])) return nil;
    NSArray *sessions = obj[@"sessions"] ?: @[];
    for (id session in sessions) {
        if (![session isKindOfClass:NSDictionary.class] || [session[@"isPrivate"] boolValue] ||
            ![session[@"turns"] isKindOfClass:NSArray.class]) return nil;
        for (id turn in session[@"turns"]) if (![turn isKindOfClass:NSDictionary.class]) return nil;
    }
    gPageStamp = stamp;
    gPageSnapshot = @{@"sessions":sessions, @"base":data ?: NSNull.null};
    return [gPageSnapshot mutableCopy];
}

static BOOL SavePageSessionsRoot(NSDictionary *root) {
    NSString *path = PageSessionsPath();
    if (!path.length || !root[@"base"]) return NO;
    BOOL saved = BNKWithStoreLock(path, ^BOOL{
        NSData *now = [NSData dataWithContentsOfFile:path];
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

static void RefreshChatContextStrip(void);

static void MarkSharedContextsStaleForTab(NSString *tabId, NSString *reason) {
    if (!tabId.length) return;
    NSNumber *gen = gTabDocumentVersions[tabId];
    NSString *currentURL = @"";
    WKWebView *web = gViews[tabId];
    if (web) currentURL = web.URL.absoluteString ?: @"";
    if (!currentURL.length) currentURL = TabForId(tabId)[@"url"] ?: @"";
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
                        MarkSharedContextsStaleForTab(tabId, @"retry");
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
        RefreshChatContextStrip();
        if (gPageThreadPanel.visible) RefreshPageThreadPanel();
    }
}

static void RefreshChatContextStrip(void) {
    if (!gChatContextStack) return;
    BOOL isPrivate = ActiveProfileIncognito();
    NSString *tabId = gActiveTab ?: @"";
    NSString *psid = tabId.length ? [@"ps_" stringByAppendingString:tabId] : @"";
    NSArray *contexts = tabId.length ? SharedContextsForSession(psid, isPrivate) : @[];
    WKWebView *web = tabId.length ? gViews[tabId] : nil;
    NSDictionary *tab = tabId.length ? TabForId(tabId) : nil;
    NSString *ownUrl = web.URL.absoluteString ?: (tab[@"url"] ?: @"");
    NSString *ownTitle = web.title.length ? web.title : (tab[@"title"] ?: ownUrl);
    NSData *ctxData = [NSJSONSerialization dataWithJSONObject:contexts options:0 error:nil];
    NSString *ctxJson = ctxData ? [[NSString alloc] initWithData:ctxData encoding:NSUTF8StringEncoding] : @"";
    NSString *signature = [NSString stringWithFormat:@"%@|%@|%@|%d|%@", tabId, ownTitle, ownUrl, isPrivate ? 1 : 0, ctxJson];
    if (gChatContextSignature && [gChatContextSignature isEqualToString:signature]) return;
    gChatContextSignature = signature;
    gChatContextRows = [contexts copy];
    for (NSView *v in gChatContextStack.arrangedSubviews.copy) {
        [gChatContextStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    gSharePageButton.enabled = (tabId.length > 0);
    gChatContextStack.hidden = (tabId.length == 0);
    if (!tabId.length) return;
    NSMutableArray<NSView *> *rows = [NSMutableArray array];
    NSView *ownRow = [[NSView alloc] initWithFrame:NSZeroRect];
    ownRow.translatesAutoresizingMaskIntoConstraints = NO;
    NSTextField *ownLabel = [NSTextField labelWithString:[NSString stringWithFormat:@"This page · %@", ownTitle.length ? ownTitle : @"Untitled"]];
    ownLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
    ownLabel.textColor = NSColor.secondaryLabelColor;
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
        label.textColor = stale ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.maximumNumberOfLines = 1;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        if ([ctx[@"url"] isKindOfClass:NSString.class]) label.toolTip = stale ? [NSString stringWithFormat:@"%@ — Excluded from new requests. Remove this excerpt and share the page again to update it.", ctx[@"url"]] : ctx[@"url"];
        [row addSubview:label];
        NSButton *remove = [NSButton buttonWithTitle:@"×" target:gDelegate action:NSSelectorFromString(@"removeSharedContext:")];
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
        [gChatContextStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:gChatContextStack.widthAnchor].active = YES;
    }
}

static void ShareTabWithPageChat(NSString *sourceTabId, NSString *targetTabId) {
    if (!sourceTabId.length || !targetTabId.length) return;
    NSDictionary *sourceOwner = FindTabOwner(sourceTabId);
    NSDictionary *targetOwner = FindTabOwner(targetTabId);
    if (!sourceOwner || !targetOwner) {
        ShowError(@"That page is not open in this window.");
        return;
    }
    NSString *profileId = targetOwner[@"profileId"] ?: @"";
    if (![sourceOwner[@"profileId"] ?: @"" isEqual:profileId]) {
        ShowError(@"Shared page context must come from the same profile.");
        return;
    }
    BOOL isPrivate = [targetOwner[@"isIncognito"] boolValue];
    if ([sourceOwner[@"isIncognito"] boolValue] != isPrivate) {
        ShowError(@"Shared page context cannot cross private and persistent profiles.");
        return;
    }
    WKWebView *web = gViews[sourceTabId];
    if (!web) {
        ShowError(@"That page is not loaded in this window.");
        return;
    }
    NSString *expectedURL = web.URL.absoluteString ?: @"";
    NSString *sourceProfile = sourceOwner[@"profileId"] ?: @"";
    NSString *sourceSpace = sourceOwner[@"spaceId"] ?: @"";
    NSNumber *docVersion = gTabDocumentVersions[sourceTabId] ?: @0;
    NSString *psid = [@"ps_" stringByAppendingString:targetTabId];
    NSString *script = @"(function(){var t=document.body?(document.body.innerText||''):'';var cap=t.slice(0,8000);return JSON.stringify({url:location.href||'',title:document.title||'',text:cap,ready:document.readyState||''});})()";
    [web evaluateJavaScript:script inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error || ![result isKindOfClass:NSString.class]) {
                ShowError(@"The page could not be read for sharing.");
                return;
            }
            NSData *data = [(NSString *)result dataUsingEncoding:NSUTF8StringEncoding];
            id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (![parsed isKindOfClass:NSDictionary.class]) {
                ShowError(@"The page could not be read for sharing.");
                return;
            }
            NSDictionary *nowOwner = FindTabOwner(sourceTabId);
            WKWebView *nowWeb = gViews[sourceTabId];
            NSString *nowProfile = nowOwner ? (nowOwner[@"profileId"] ?: @"") : @"";
            NSString *nowSpace = nowOwner ? (nowOwner[@"spaceId"] ?: @"") : @"";
            if (nowWeb != web || !nowOwner || ![nowProfile isEqualToString:sourceProfile] || ![nowSpace isEqualToString:sourceSpace]) {
                ShowError(@"The page changed before it could be shared.");
                return;
            }
            NSString *url = [parsed[@"url"] isKindOfClass:NSString.class] ? parsed[@"url"] : @"";
            NSString *title = [parsed[@"title"] isKindOfClass:NSString.class] ? parsed[@"title"] : @"";
            NSString *text = [parsed[@"text"] isKindOfClass:NSString.class] ? parsed[@"text"] : @"";
            if (nowWeb.loading || ![docVersion isEqual:gTabDocumentVersions[sourceTabId] ?: @0] || [parsed[@"ready"] isEqual:@"loading"] || (expectedURL.length && url.length && ![expectedURL isEqualToString:url])) {
                ShowError(@"The page was still loading or changed before it could be shared.");
                return;
            }
            NSDictionary *nowTarget = FindTabOwner(targetTabId);
            if (!nowTarget || ![nowTarget[@"profileId"] ?: @"" isEqual:profileId]) return;
            if ([nowTarget[@"isIncognito"] boolValue] != isPrivate) return;
            text = Excerpt(text, 8000);
            NSString *cid = NewLocalId(@"sc");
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
            NSDictionary *targetTab = TabForId(targetTabId);
            WKWebView *targetWeb = gViews[targetTabId];
            NSString *targetTitle = targetWeb.title.length ? targetWeb.title : (targetTab[@"title"] ?: @"");
            NSString *targetURL = targetWeb.URL.absoluteString ?: (targetTab[@"url"] ?: @"");
            if (!SaveSharedContextsForSession(psid, updated, isPrivate, targetTab, profileId, targetTitle, targetURL)) {
                ShowError(@"Could not save the shared page context.");
                return;
            }
            if (!isPrivate) RecordPersonAudit(@"share_page_context", @[psid, sourceTabId], @[
                @[@"context_id", cid],
                @[@"page_session_id", psid],
                @[@"tab_id", sourceTabId]
            ]);
            RefreshChatContextStrip();
        });
    }];
}


static void SelectTab(NSString *tabId);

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

static void PreserveBrokenConversationsFile(NSString *path, NSData *data) {
    static NSData *lastPreserved = nil;
    if (!path.length || !data.length) return;
    if (lastPreserved && [lastPreserved isEqualToData:data]) return;
    lastPreserved = data;
    NSString *dir = path.stringByDeletingLastPathComponent;
    NSString *name = path.lastPathComponent;
    NSString *stem = name.stringByDeletingPathExtension;
    NSString *ext = name.pathExtension.length ? name.pathExtension : @"json";
    NSUInteger n = 1;
    while (n < 1000) {
        NSString *leaf = [NSString stringWithFormat:@"%@.recovery-%lu.%@", stem, (unsigned long)n, ext];
        NSString *candidate = [dir stringByAppendingPathComponent:leaf];
        if (![[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
            if ([data writeToFile:candidate atomically:YES]) {
                [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:candidate error:nil];
            }
            return;
        }
        n++;
    }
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
        if (![tm[@"draft"] isKindOfClass:NSString.class]) tm[@"draft"] = @"";
        if (![tm[@"context"] isKindOfClass:NSDictionary.class]) tm[@"context"] = @{};
        [out addObject:tm];
    }
    return out;
}

static NSString *ReadConversationsRoot(NSMutableDictionary **outRoot) {
    if (outRoot) *outRoot = nil;
    NSString *path = ConversationsPath();
    if (!path.length) return @"No support directory is available for saved conversations.";
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (outRoot) *outRoot = [NSMutableDictionary dictionaryWithDictionary:@{@"schemaVersion": @1, @"threads": [NSMutableArray array]}];
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return @"The saved conversation archive could not be read and was left untouched.";
    if (data.length > kSavedMaxBytes) {
        PreserveBrokenConversationsFile(path, data);
        return @"The saved conversation archive exceeds 16 MiB and was left untouched.";
    }
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:NSDictionary.class]) {
        PreserveBrokenConversationsFile(path, data);
        return @"The saved conversation archive is corrupt and was left untouched.";
    }
    NSDictionary *dict = obj;
    id ver = dict[@"schemaVersion"];
    if (![ver isKindOfClass:NSNumber.class]) {
        PreserveBrokenConversationsFile(path, data);
        return @"The saved conversation archive is corrupt and was left untouched.";
    }
    NSInteger version = [ver integerValue];
    if (version > 1) {
        PreserveBrokenConversationsFile(path, data);
        return @"The saved conversation archive uses a newer format and was left untouched.";
    }
    if (version != 1 || ![dict[@"threads"] isKindOfClass:NSArray.class]) {
        PreserveBrokenConversationsFile(path, data);
        return @"The saved conversation archive is corrupt and was left untouched.";
    }
    NSMutableDictionary *root = [dict mutableCopy];
    root[@"threads"] = [NSMutableArray arrayWithArray:dict[@"threads"]];
    if (outRoot) *outRoot = root;
    return nil;
}

static void LoadSavedConversationsFromDisk(void) {
    NSMutableDictionary *root = nil;
    NSString *err = ReadConversationsRoot(&root);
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
    NSDictionary *session = PageSessionForTab(psid);
    NSArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? session[@"turns"] : @[];
    NSMutableArray *requests = [NSMutableArray array];
    NSDictionary *lastContext = nil;
    for (id item in turns) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        [requests addObject:SavedRequestFromTurn(item, tabId)];
        if ([item[@"context"] isKindOfClass:NSDictionary.class]) lastContext = item[@"context"];
    }
    WKWebView *web = gViews[tabId];
    NSDictionary *tab = TabForId(tabId);
    NSString *liveTitle = web.title.length ? web.title : (tab[@"title"] ?: @"");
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
    NSInteger revision = existing ? [existing[@"revision"] integerValue] + 1 : 1;
    if (revision < 1) revision = 1;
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
        @"updatedAt": now,
        @"revision": @(revision),
        @"isPrivate": @NO
    } mutableCopy];
    return thread;
}

static NSString *ValidateConversationsRoot(NSDictionary *root) {
    if (![root isKindOfClass:NSDictionary.class]) return @"The saved conversation archive is malformed.";
    NSArray *threads = [root[@"threads"] isKindOfClass:NSArray.class] ? root[@"threads"] : nil;
    if (!threads) return @"The saved conversation archive is malformed.";
    if (threads.count > kSavedMaxThreads) return @"Saved conversations are limited to 100 threads.";
    NSUInteger requestCount = 0;
    for (id item in threads) {
        if (![item isKindOfClass:NSDictionary.class]) return @"The saved conversation archive is malformed.";
        NSDictionary *thread = item;
        if ([thread[@"isPrivate"] boolValue]) return @"Private conversations are not saved.";
        id reqs = thread[@"requests"];
        if (reqs && ![reqs isKindOfClass:NSArray.class]) return @"The saved conversation archive is malformed.";
        for (id ri in reqs ?: @[]) {
            if (![ri isKindOfClass:NSDictionary.class]) return @"The saved conversation archive is malformed.";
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
    NSError *writeError = nil;
    if (![encoded writeToFile:path options:NSDataWritingAtomic error:&writeError]) {
        return @"Could not write conversations.json.";
    }
    [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:path error:nil];
    gConversationsArchiveError = nil;
    NSArray *raw = [root[@"threads"] isKindOfClass:NSArray.class] ? root[@"threads"] : @[];
    gSavedConversations = NormalizeSavedThreads(raw);
    return nil;
}

static NSString *UpsertSavedConversation(NSDictionary *thread) {
    if (!thread) return @"The conversation could not be prepared for saving.";
    NSMutableDictionary *root = nil;
    NSString *error = ReadConversationsRoot(&root);
    if (error.length) {
        gConversationsArchiveError = error;
        return error;
    }
    NSMutableArray *threads = [NSMutableArray arrayWithArray:root[@"threads"]];
    NSString *tid = ConversationString(thread, @"id");
    NSUInteger found = NSNotFound;
    for (NSUInteger i = 0; i < threads.count; i++) {
        if ([threads[i] isKindOfClass:NSDictionary.class] && [ConversationString(threads[i], @"id") isEqualToString:tid]) {
            found = i;
            break;
        }
    }
    if (found != NSNotFound) threads[found] = thread; else [threads addObject:thread];
    root[@"threads"] = threads;
    return WriteConversationsRoot(root);
}

static NSString *RemoveSavedConversationById(NSString *psid) {
    if (!psid.length) return nil;
    NSMutableDictionary *root = nil;
    NSString *error = ReadConversationsRoot(&root);
    if (error.length) {
        gConversationsArchiveError = error;
        return error;
    }
    NSMutableArray *kept = [NSMutableArray array];
    for (id item in root[@"threads"] ?: @[]) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        if ([ConversationString(item, @"id") isEqualToString:psid]) continue;
        [kept addObject:item];
    }
    root[@"threads"] = kept;
    return WriteConversationsRoot(root);
}

static void SyncSavedConversationForTabIfSaved(NSString *tabId);

static void ScheduleSavedConversationSync(NSString *tabId) {
    if (!tabId.length || !gSupportPath.length) return;
    gSavedSyncSequence += 1;
    NSInteger token = gSavedSyncSequence;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != gSavedSyncSequence) return;
        SyncSavedConversationForTabIfSaved(tabId);
    });
}

static void SyncSavedConversationForTabIfSaved(NSString *tabId) {
    if (!tabId.length || !gSupportPath.length) return;
    NSDictionary *owner = FindTabOwner(tabId);
    if (!owner || [owner[@"isIncognito"] boolValue]) return;
    NSString *profileId = owner[@"profileId"] ?: @"";
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    if (!FindSavedThreadInArchive(gSavedConversations, psid, profileId)) return;
    NSDictionary *existing = FindSavedThreadInArchive(gSavedConversations, psid, profileId);
    NSMutableDictionary *thread = BuildSavedConversationForTab(tabId, existing);
    if (!thread) return;
    (void)UpsertSavedConversation(thread);
}

static void UpdateChatSaveButton(void) {
    if (!gChatSaveButton) return;
    NSString *tabId = gActiveTab ?: @"";
    NSDictionary *owner = tabId.length ? FindTabOwner(tabId) : nil;
    BOOL unavailable = (!tabId.length || !owner || [owner[@"isIncognito"] boolValue]);
    if (gPageThreadButton) gPageThreadButton.enabled = tabId.length > 0;
    if (unavailable) {
        gChatSaveButton.title = @"Save";
        gChatSaveButton.enabled = NO;
        gChatSaveButton.toolTip = tabId.length ? @"Private conversations are not saved" : @"Open a page to save its conversation";
        [gChatSaveButton setAccessibilityLabel:gChatSaveButton.toolTip];
        return;
    }
    NSString *profileId = owner[@"profileId"] ?: @"";
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    BOOL saved = FindSavedThreadInArchive(gSavedConversations, psid, profileId) != nil;
    gChatSaveButton.enabled = YES;
    gChatSaveButton.title = saved ? @"Stop Saving" : @"Save";
    gChatSaveButton.toolTip = saved ? @"Saved on this Mac — click to stop saving" : @"Save this conversation on this Mac";
    [gChatSaveButton setAccessibilityLabel:saved ? @"Stop saving conversation" : @"Save conversation"];
}

static NSDictionary *ConversationTurnFromSavedRequest(NSDictionary *req) {
    NSString *state = ConversationString(req, @"state");
    if (!state.length || [state isEqualToString:@"pending"] || [state isEqualToString:@"received"]) state = @"disconnected";
    NSDictionary *context = SourceFromConversationContext(req[@"context"], ConversationString(req, @"tabId"));
    NSString *answerMode = ConversationString(req, @"answerMode");
    if (!answerMode.length) answerMode = @"full_answer";
    NSMutableDictionary *turn = [@{
        @"id": ConversationString(req, @"id"),
        @"question": ConversationString(req, @"question"),
        @"context": @{
            @"url": ConversationString(context, @"url"),
            @"title": ConversationString(context, @"title"),
            @"text": ConversationString(context, @"text"),
            @"selectedText": ConversationString(context, @"selectedText"),
            @"documentVersion": ConversationNumber(context, @"documentVersion")
        },
        @"answerMode": answerMode,
        @"state": state,
        @"answer": ConversationString(req, @"answer"),
        @"startUTF16": ConversationNumber(req, @"startUTF16"),
        @"lengthUTF16": ConversationNumber(req, @"lengthUTF16"),
        @"sourceQuotes": [req[@"sourceQuotes"] isKindOfClass:NSArray.class] ? req[@"sourceQuotes"] : @[],
        @"createdAt": ConversationNumber(req, @"createdAt"),
        @"updatedAt": ConversationNumber(req, @"updatedAt"),
        @"answeredAt": ConversationNumber(req, @"answeredAt")
    } mutableCopy];
    NSString *revisionOf = ConversationString(req, @"revisionOf");
    if (revisionOf.length) turn[@"revisionOf"] = revisionOf;
    NSString *targetQuote = ConversationString(req, @"targetQuote");
    if (targetQuote.length) turn[@"targetQuote"] = targetQuote;
    return turn;
}

static void AppendRestoredChatEvents(NSArray *requests, NSString *psid) {
    if (!requests.count) return;
    NSMutableSet *seen = [NSMutableSet set];
    NSString *chatPath = ChatLogPath();
    if (chatPath.length) {
        NSString *raw = [NSString stringWithContentsOfFile:chatPath encoding:NSUTF8StringEncoding error:nil] ?: @"";
        for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
            NSString *trim = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (!trim.length) continue;
            id obj = [NSJSONSerialization JSONObjectWithData:[trim dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            if (![obj isKindOfClass:NSDictionary.class]) continue;
            NSString *turnId = ConversationString(obj, @"turn_id");
            NSString *role = ConversationString(obj, @"role");
            if (turnId.length && role.length) [seen addObject:[NSString stringWithFormat:@"%@|%@", role, turnId]];
        }
    }
    for (NSDictionary *req in requests) {
        NSString *rid = ConversationString(req, @"id");
        if (!rid.length) continue;
        NSString *question = ConversationString(req, @"question");
        NSString *personKey = [NSString stringWithFormat:@"person|%@", rid];
        if (![seen containsObject:personKey]) {
            AppendChatLine(@{@"role": @"person", @"text": question, @"turn_id": rid, @"restored": @YES});
            [seen addObject:personKey];
        }
        NSString *answer = ConversationString(req, @"answer");
        NSString *agentKey = [NSString stringWithFormat:@"agent|%@", rid];
        if (answer.length && ![seen containsObject:agentKey]) {
            AppendChatLine(@{@"role": @"agent", @"text": answer, @"turn_id": rid, @"page_session_id": psid ?: @"", @"restored": @YES});
            [seen addObject:agentKey];
        }
    }
}

static void ShowSavedConversationTranscript(NSDictionary *thread) {
    if (!thread) return;
    NSMutableString *out = [NSMutableString string];
    NSString *title = ConversationString(thread, @"title");
    NSString *url = ConversationString(thread, @"url");
    [out appendFormat:@"%@\n%@\nSaved %@ · %lu archived request(s)\n", title.length ? title : @"Saved conversation", url.length ? url : @"(no address)", FormatWhen(thread[@"updatedAt"] ?: thread[@"savedAt"]), (unsigned long)([thread[@"requests"] isKindOfClass:NSArray.class] ? [(NSArray *)thread[@"requests"] count] : 0)];
    NSString *draft = ConversationString(thread, @"draft");
    if (draft.length) [out appendFormat:@"\nDraft:\n%@\n", draft];
    NSArray *requests = [thread[@"requests"] isKindOfClass:NSArray.class] ? thread[@"requests"] : @[];
    for (NSDictionary *req in requests) {
        if (![req isKindOfClass:NSDictionary.class]) continue;
        NSString *question = ConversationString(req, @"question");
        NSString *answer = ConversationString(req, @"answer");
        if (question.length) [out appendFormat:@"\nQuestion:\n%@\n", question];
        if (answer.length) [out appendFormat:@"\nReply:\n%@\n", answer];
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Saved Conversation";
    alert.informativeText = TruncateText(out, 8000);
    [alert addButtonWithTitle:@"Close"];
    [alert runModal];
}

static void RestoreSavedConversationThread(NSDictionary *thread) {
    if (!thread) return;
    NSString *tabId = ConversationString(thread, @"tabId");
    NSString *profileId = ConversationString(thread, @"profileId");
    NSString *currentProfile = gSpace[@"profileId"] ?: @"";
    if (profileId.length && ![profileId isEqualToString:currentProfile]) {
        ShowError(@"That saved conversation belongs to another profile. Switch to that profile first.");
        return;
    }
    if (!tabId.length || !TabForId(tabId)) {
        ShowSavedConversationTranscript(thread);
        return;
    }
    SelectTab(tabId);
    if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
    if (!gChatDraftEdited) gChatDraftEdited = [NSMutableSet set];
    NSString *draft = ConversationString(thread, @"draft");
    gChatDrafts[tabId] = draft;
    [gChatDraftEdited removeObject:tabId];
    if (gChatInput) gChatInput.stringValue = draft;
    NSString *psid = ConversationString(thread, @"id");
    if (!psid.length) psid = [@"ps_" stringByAppendingString:tabId];
    NSMutableDictionary *root = LoadPageSessionsRoot();
    NSMutableArray *sessions = [root[@"sessions"] isKindOfClass:NSArray.class] ? [root[@"sessions"] mutableCopy] : [NSMutableArray array];
    NSMutableDictionary *session = nil;
    NSUInteger found = NSNotFound;
    for (NSUInteger i = 0; i < sessions.count; i++) {
        if ([sessions[i] isKindOfClass:NSDictionary.class] && [ConversationString(sessions[i], @"id") isEqualToString:psid]) {
            session = [sessions[i] mutableCopy];
            found = i;
            break;
        }
    }
    if (!session) {
        session = [NSMutableDictionary dictionaryWithDictionary:@{
            @"id": psid,
            @"tabId": tabId,
            @"profileId": currentProfile,
            @"title": ConversationString(thread, @"title"),
            @"url": ConversationString(thread, @"url"),
            @"isPrivate": @NO,
            @"turns": [NSMutableArray array],
            @"sharedContexts": [NSMutableArray array],
            @"lastActiveAt": @0
        }];
    }
    NSMutableArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? [session[@"turns"] mutableCopy] : [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *turnIndexes = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < turns.count; i++) {
        NSDictionary *turn = turns[i];
        if (![turn isKindOfClass:NSDictionary.class]) continue;
        NSString *tid = ConversationString(turn, @"id");
        if (tid.length) turnIndexes[tid] = @(i);
    }
    NSMutableArray *added = [NSMutableArray array];
    NSArray *requests = [thread[@"requests"] isKindOfClass:NSArray.class] ? thread[@"requests"] : @[];
    for (NSDictionary *req in requests) {
        if (![req isKindOfClass:NSDictionary.class]) continue;
        NSString *rid = ConversationString(req, @"id");
        if (!rid.length) continue;
        NSDictionary *restoredTurn = ConversationTurnFromSavedRequest(req);
        NSNumber *idxNumber = turnIndexes[rid];
        if (idxNumber) {
            NSUInteger idx = idxNumber.unsignedIntegerValue;
            NSDictionary *liveTurn = [turns[idx] isKindOfClass:NSDictionary.class] ? turns[idx] : @{};
            NSString *liveState = ConversationString(liveTurn, @"state");
            NSString *archivedState = ConversationString(restoredTurn, @"state");
            BOOL liveTerminal = [liveState isEqualToString:@"answered"] || [liveState isEqualToString:@"cancelled"] || [liveState isEqualToString:@"expired"];
            BOOL archivedTerminal = [archivedState isEqualToString:@"answered"] || [archivedState isEqualToString:@"cancelled"] || [archivedState isEqualToString:@"expired"];
            double liveUpdated = ConversationNumber(liveTurn, @"updatedAt").doubleValue;
            double archivedUpdated = ConversationNumber(restoredTurn, @"updatedAt").doubleValue;
            if (liveTerminal && (!archivedTerminal || liveUpdated >= archivedUpdated)) continue;
            turns[idx] = restoredTurn;
            [added addObject:req];
        } else {
            [turns addObject:restoredTurn];
            turnIndexes[rid] = @(turns.count - 1);
            [added addObject:req];
        }
    }
    session[@"turns"] = turns;
    session[@"lastActiveAt"] = @([[NSDate date] timeIntervalSince1970]);
    if (found != NSNotFound) sessions[found] = session; else [sessions addObject:session];
    if (sessions.count > 100) [sessions removeObjectsInRange:NSMakeRange(0, sessions.count - 100)];
    root[@"sessions"] = sessions;
    if (!SavePageSessionsRoot(root)) { ShowError(@"The thread changed while opening the saved conversation. Try again."); return; }
    AppendRestoredChatEvents(added, psid);
    UpdateChatSaveButton();
    RefreshChatContextStrip();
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

static NSDictionary *ReadJSONFile(NSString *path) {
    NSData *data = path.length ? [NSData dataWithContentsOfFile:path] : nil;
    id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [obj isKindOfClass:NSDictionary.class] ? obj : nil;
}

static NSDictionary *LoadCooperationRoot(void) {
    NSString *path = CooperationFilePath();
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return @{@"schemaVersion":@1, @"paused":@NO, @"shares":@[]};
    NSDictionary *root = ReadJSONFile(path);
    if (![ConversationNumber(root, @"schemaVersion") isEqual:@1] || ![root[@"shares"] isKindOfClass:NSArray.class] ||
        ![root[@"paused"] isKindOfClass:NSNumber.class]) return nil;
    for (id s in root[@"shares"]) {
        if (!ConversationString(s, @"tabID").length || !ConversationString(s, @"sessionID").length) return nil;
    }
    return root;
}

static NSDictionary *gCooperation = nil;

static void RefreshCooperation(void) {
    NSDictionary *latest = LoadCooperationRoot() ?: @{};
    if ([latest isEqual:gCooperation]) return;
    gCooperation = latest;
    [gTable reloadData];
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

static NSString *CooperationDetailForTab(NSString *tid) {
    NSDictionary *share = ShareInRoot(gCooperation, tid);
    if (!share) return @"";
    NSString *note = ConversationString(share, @"handbackNote");
    NSMutableArray *lines = [NSMutableArray arrayWithObjects:CooperationBadgeForTab(tid),
        [NSString stringWithFormat:@"Session: %@", ConversationString(share, @"sessionID")],
        ConversationString(share, @"origin"), nil];
    if ([share[@"takenOver"] boolValue]) [lines addObject:@"You have control. Hand the tab back to allow access."];
    if ([gCooperation[@"paused"] boolValue] || [gCooperation[@"agentsPaused"] boolValue]) [lines addObject:@"Agent sharing is paused."];
    if (note.length) [lines addObject:[NSString stringWithFormat:@"Handback note: %@", note]];
    return [lines componentsJoinedByString:@"\n"];
}

static NSArray *LiveAgentSessions(BOOL includeObservers) {
    if (!gSupportPath.length) return @[];
    NSString *path = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![obj isKindOfClass:NSDictionary.class]) return @[];
    NSArray *raw = [obj[@"sessions"] isKindOfClass:NSArray.class] ? obj[@"sessions"] : @[];
    NSMutableArray *out = [NSMutableArray array];
    for (id item in raw) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        pid_t pid = ConversationNumber(item, @"pid").intValue;
        if (pid < 1 || (kill(pid, 0) < 0 && errno == ESRCH)) continue;
        uint64_t start = ConversationNumber(item, @"hostStart").unsignedLongLongValue;
        if (start && start != bnk_host_process_start(pid)) continue;
        uint64_t peerStart = ConversationNumber(item, @"peerStart").unsignedLongLongValue;
        if (peerStart && peerStart != bnk_host_process_start(ConversationNumber(item, @"peerPid").unsignedLongLongValue)) continue;
        if (![ConversationNumber(item, @"epoch") isEqual:ConversationNumber(gCooperation, @"agentEpoch")]) continue;
        if (!includeObservers && [item[@"readOnly"] boolValue]) continue;
        NSString *sid = ConversationString(item, @"id");
        if (!sid.length || (!includeObservers && [sid hasPrefix:@"mcp_read_"])) continue;
        // Request timestamps change often; availability and grants drive this picker.
        NSMutableDictionary *session = [item mutableCopy];
        [session removeObjectForKey:@"lastRequest"];
        [out addObject:session];
    }
    return out;
}

static NSArray *ConnectedAgentSessions(void) { return LiveAgentSessions(NO); }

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

static NSString *ShareActiveTabWithSession(NSString *sessionId) {
    NSString *tid = gActiveTab;
    NSDictionary *owner = FindTabOwner(tid);
    if (!owner || [owner[@"isIncognito"] boolValue]) return @"Only a nonprivate web tab can be shared.";
    NSString *origin = WebOrigin(gViews[tid].URL);
    if (!origin.length) return @"Open an HTTP or HTTPS page before sharing.";
    if (![[ConnectedAgentSessions() valueForKey:@"id"] containsObject:sessionId]) return @"That agent is no longer connected.";
    BOOL ok = UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        NSDictionary *old = ShareInRoot(root, tid);
        if (old) [shares removeObject:old];
        [shares addObject:@{@"tabID":tid, @"profileID":owner[@"profileId"], @"sessionID":sessionId,
            @"origin":origin, @"sharedAt":@(NSDate.date.timeIntervalSince1970), @"takenOver":@NO,
            @"generation":@(old ? CooperationGeneration(old) + 1 : 1)}];
        return YES;
    });
    return ok ? nil : @"Could not save sharing changes. Try again.";
}

static BOOL StopSharingTab(NSString *tid) {
    return UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        NSDictionary *share = ShareInRoot(root, tid);
        if (!share) return NO;
        [shares removeObject:share];
        return YES;
    });
}

static BOOL ChangeSharedControl(NSString *tid, BOOL takeOver, NSString *note) {
    return UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        NSDictionary *old = ShareInRoot(root, tid);
        if (!old || (!takeOver && ![WebOrigin(gViews[tid].URL) isEqual:old[@"origin"]])) return NO;
        NSMutableDictionary *share = [old mutableCopy];
        share[@"generation"] = @(CooperationGeneration(old) + 1);
        share[@"takenOver"] = @(takeOver);
        share[@"sharedAt"] = @(NSDate.date.timeIntervalSince1970);
        if (note.length && !takeOver) share[@"handbackNote"] = note;
        else [share removeObjectForKey:@"handbackNote"];
        shares[[shares indexOfObject:old]] = share;
        return YES;
    });
}

static BOOL ToggleSharedPause(void) {
    return UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        BOOL paused = ![root[@"paused"] boolValue];
        root[@"paused"] = @(paused);
        if (paused) {
            for (NSUInteger i = 0; i < shares.count; i++) {
                NSMutableDictionary *share = [shares[i] mutableCopy];
                share[@"generation"] = @(CooperationGeneration(share) + 1);
                shares[i] = share;
            }
        }
        return YES;
    });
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

static NSString *CancelPersonTurn(NSString *turnId) {
    if (!turnId.length) return @"No request was selected.";
    BOOL private = [turnId hasPrefix:@"pt_private_"];
    NSMutableDictionary *root = private ? [@{@"sessions":gPrivatePageSessions.allValues ?: @[]} mutableCopy] : LoadPageSessionsRoot();
    NSMutableArray *sessions = [root[@"sessions"] isKindOfClass:NSArray.class] ? [root[@"sessions"] mutableCopy] : [NSMutableArray array];
    NSString *foundSessionId = @"";
    NSString *foundTabId = @"";
    NSString *foundQuestion = @"";
    BOOL cancelled = NO;
    for (NSUInteger si = 0; si < sessions.count && !cancelled; si++) {
        if (![sessions[si] isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *session = sessions[si];
        NSMutableArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? [session[@"turns"] mutableCopy] : [NSMutableArray array];
        for (NSUInteger ti = 0; ti < turns.count; ti++) {
            if (![turns[ti] isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *turn = turns[ti];
            if (![ConversationString(turn, @"id") isEqualToString:turnId]) continue;
            NSString *state = ConversationString(turn, @"state");
            if (![state isEqualToString:@"pending"] && ![state isEqualToString:@"received"]) {
                return @"That request is no longer waiting.";
            }
            NSMutableDictionary *tm = [turn mutableCopy];
            tm[@"state"] = @"cancelled";
            tm[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
            turns[ti] = tm;
            NSMutableDictionary *sm = [session mutableCopy];
            sm[@"turns"] = turns;
            sm[@"lastActiveAt"] = tm[@"updatedAt"];
            sessions[si] = sm;
            foundSessionId = ConversationString(session, @"id");
            foundTabId = ConversationString(session, @"tabId");
            foundQuestion = ConversationString(turn, @"question");
            cancelled = YES;
            break;
        }
    }
    if (!cancelled) return @"No waiting request matching that id was found.";
    if (private) {
        for (NSDictionary *session in sessions) if ([session[@"id"] isEqual:foundSessionId]) gPrivatePageSessions[foundSessionId] = session;
        gChatRaw = nil;
        return nil;
    }
    root[@"sessions"] = sessions;
    if (!SavePageSessionsRoot(root)) return @"The thread changed before it could be cancelled. Review it again.";
    NSString *snippet = TruncateText(foundQuestion, 80);
    NSString *chatText = snippet.length ? [NSString stringWithFormat:@"Request cancelled: %@", snippet] : @"Request cancelled";
    AppendChatLine(@{@"role": @"activity", @"text": chatText, @"turn_id": turnId, @"page_session_id": foundSessionId ?: @""});
    RecordPersonAudit(@"person_turn", @[foundSessionId ?: @"", foundTabId ?: @""], @[
        @[@"action", @"cancel"],
        @[@"page_session_id", foundSessionId ?: @""],
        @[@"tab_id", foundTabId ?: @""],
        @[@"turn_id", turnId]
    ]);
    if (foundTabId.length) ScheduleSavedConversationSync(foundTabId);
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

static void RefreshPageThreadPanel(void) {
    if (!gPageThreadPanel) return;
    NSString *tabId = gPageThreadTabId ?: @"";
    NSDictionary *tab = TabForId(tabId);
    NSDictionary *session = PageSessionRecordForTab(tabId);
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    WKWebView *web = gViews[tabId];
    NSString *title = web.title.length ? web.title : (ConversationString(tab, @"title").length ? ConversationString(tab, @"title") : @"New Tab");
    NSString *url = web.URL.absoluteString ?: ConversationString(tab, @"url");
    NSString *sessionTitle = ConversationString(session, @"title");
    NSString *sessionUrl = ConversationString(session, @"url");
    if (sessionTitle.length) title = sessionTitle;
    if (sessionUrl.length) url = sessionUrl;
    gPageThreadHeader.stringValue = [NSString stringWithFormat:@"%@\n%@", title, url.length ? url : @"(no address)"];
    NSArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? session[@"turns"] : @[];
    NSArray *contexts = SharedContextsForSession(psid, [FindTabOwner(tabId)[@"isIncognito"] boolValue]);
    NSUInteger waiting = 0;
    for (NSDictionary *turn in turns) {
        if (![turn isKindOfClass:NSDictionary.class]) continue;
        NSString *state = ConversationString(turn, @"state");
        if ([state isEqualToString:@"pending"] || [state isEqualToString:@"received"]) waiting += 1;
    }
    BOOL private = [FindTabOwner(tabId)[@"isIncognito"] boolValue];
    gPageThreadStatus.stringValue = [NSString stringWithFormat:@"%@%lu request%@ · %lu waiting · %lu attached",
        private ? @"Private · In memory only · " : @"", (unsigned long)turns.count, turns.count == 1 ? @"" : @"s", (unsigned long)waiting, (unsigned long)contexts.count];
    gPageThreadCancelButton.enabled = (waiting > 0);
    NSDictionary *latest = LatestAnswer(turns);
    gLatestAnswerId = latest[@"id"];
    gKeepReply.enabled = gLatestAnswerId.length && [tabId isEqual:gActiveTab] && ConversationString(latest, @"recipientSessionID").length;
    gLatestAnswerRange = NSMakeRange(NSNotFound, 0);
    gFollowUpButton.enabled = gReviseButton.enabled = [tabId isEqual:gActiveTab] && ConversationString(latest, @"recipientSessionID").length;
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
            if ([turn[@"id"] isEqual:gLatestAnswerId]) gLatestAnswerRange = NSMakeRange(out.length, answer.length);
            [out appendFormat:@"%@\nAnswered: %@\n", answer, FormatWhen(turn[@"answeredAt"])];
            NSArray *quotes = [turn[@"sourceQuotes"] isKindOfClass:NSArray.class] ? turn[@"sourceQuotes"] : @[];
            for (NSString *quote in quotes) {
                if (![quote isKindOfClass:NSString.class]) continue;
                [out appendFormat:@"Source quote: “%@”\n", TruncateText(quote, 200)];
            }
        }
        [out appendString:@"\n"];
    }
    if (![gPageThreadText.string isEqual:out]) gPageThreadText.string = out;
    BOOL changed = MarkAnsweredTurnsSeenForTab(tabId);
    if (changed && gTable) [gTable reloadData];
}

static void OpenPageThreadPanel(void) {
    if (!gActiveTab.length) return;
    gPageThreadTabId = gActiveTab;
    if (!gPageThreadPanel) {
        gPageThreadPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 660, 500)
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
            backing:NSBackingStoreBuffered defer:NO];
        gPageThreadPanel.title = @"Page Thread";
        gPageThreadPanel.releasedWhenClosed = NO;
        gPageThreadPanel.minSize = NSMakeSize(614, 340);
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 560, 500)];
        gPageThreadPanel.contentView = root;
        gPageThreadHeader = [NSTextField labelWithString:@""];
        gPageThreadHeader.translatesAutoresizingMaskIntoConstraints = NO;
        gPageThreadHeader.lineBreakMode = NSLineBreakByWordWrapping;
        gPageThreadHeader.maximumNumberOfLines = 3;
        gPageThreadHeader.cell.wraps = YES;
        gPageThreadHeader.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        gPageThreadHeader.textColor = NSColor.labelColor;
        [gPageThreadHeader setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [root addSubview:gPageThreadHeader];
        gPageThreadStatus = [NSTextField labelWithString:@""];
        gPageThreadStatus.translatesAutoresizingMaskIntoConstraints = NO;
        gPageThreadStatus.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        gPageThreadStatus.textColor = NSColor.secondaryLabelColor;
        gPageThreadStatus.lineBreakMode = NSLineBreakByTruncatingTail;
        [root addSubview:gPageThreadStatus];
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.borderType = NSBezelBorder;
        gPageThreadText = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 528, 340)];
        gPageThreadText.editable = NO;
        gPageThreadText.selectable = YES;
        gPageThreadText.richText = NO;
        gPageThreadText.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
        gPageThreadText.textColor = NSColor.labelColor;
        gPageThreadText.backgroundColor = NSColor.textBackgroundColor;
        gPageThreadText.textContainerInset = NSMakeSize(8, 8);
        gPageThreadText.autoresizingMask = NSViewWidthSizable;
        gPageThreadText.verticallyResizable = YES;
        gPageThreadText.horizontallyResizable = NO;
        gPageThreadText.textContainer.widthTracksTextView = YES;
        [gPageThreadText setAccessibilityLabel:@"Page thread conversation"];
        scroll.documentView = gPageThreadText;
        [root addSubview:scroll];
        gPageThreadCancelButton = [NSButton buttonWithTitle:@"Cancel Request…" target:gDelegate action:@selector(showCancelTurnMenu:)];
        gPageThreadCancelButton.bezelStyle = NSBezelStyleTexturedRounded;
        gPageThreadCancelButton.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:gPageThreadCancelButton];
        gFollowUpButton = [NSButton buttonWithTitle:@"Follow Up…" target:gDelegate action:@selector(followUp:)];
        gReviseButton = [NSButton buttonWithTitle:@"Revise Selection…" target:gDelegate action:@selector(followUp:)];
        gFollowUpButton.toolTip = @"Ask the same agent about the latest answer using the original excerpt";
        gReviseButton.toolTip = @"Select a passage in the latest answer, then request a replacement";
        gKeepReply = [NSButton buttonWithTitle:@"Keep Reply…" target:gDelegate action:@selector(keepReply:)];
        for (NSButton *button in @[gFollowUpButton, gReviseButton, gKeepReply]) {
            button.bezelStyle = NSBezelStyleTexturedRounded;
            button.translatesAutoresizingMaskIntoConstraints = NO;
            [root addSubview:button];
            [button.centerYAnchor constraintEqualToAnchor:gPageThreadCancelButton.centerYAnchor].active = YES;
        }
        [gFollowUpButton.leadingAnchor constraintEqualToAnchor:gPageThreadCancelButton.trailingAnchor constant:8].active = YES;
        [gReviseButton.leadingAnchor constraintEqualToAnchor:gFollowUpButton.trailingAnchor constant:8].active = YES;
        [gKeepReply.leadingAnchor constraintEqualToAnchor:gReviseButton.trailingAnchor constant:8].active = YES;
        NSButton *closeButton = [NSButton buttonWithTitle:@"Close" target:gDelegate action:@selector(closePageThread:)];
        closeButton.bezelStyle = NSBezelStyleTexturedRounded;
        closeButton.translatesAutoresizingMaskIntoConstraints = NO;
        closeButton.keyEquivalent = @"\e";
        [root addSubview:closeButton];
        [NSLayoutConstraint activateConstraints:@[
            [gPageThreadHeader.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [gPageThreadHeader.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [gPageThreadHeader.topAnchor constraintEqualToAnchor:root.topAnchor constant:14],
            [gPageThreadStatus.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [gPageThreadStatus.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [gPageThreadStatus.topAnchor constraintEqualToAnchor:gPageThreadHeader.bottomAnchor constant:6],
            [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [scroll.topAnchor constraintEqualToAnchor:gPageThreadStatus.bottomAnchor constant:8],
            [scroll.bottomAnchor constraintEqualToAnchor:gPageThreadCancelButton.topAnchor constant:-10],
            [gPageThreadCancelButton.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [gPageThreadCancelButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [closeButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [closeButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [closeButton.widthAnchor constraintEqualToConstant:80],
        ]];
    }
    if (!gSeenTurnIds) gSeenTurnIds = [NSMutableSet set];
    MarkAnsweredTurnsSeenForTab(gPageThreadTabId);
    if (gTable) [gTable reloadData];
    RefreshPageThreadPanel();
    [gPageThreadPanel center];
    [gPageThreadPanel makeKeyAndOrderFront:nil];
}

static void RecordHistoryVisit(NSString *url, NSString *title) {
    if (!IsWebURL(url) || !gHistory) return;
    if (ActiveProfileIncognito()) return;
    NSString *pid = gSpace[@"profileId"] ?: @"";
    for (NSInteger i = (NSInteger)gHistory.count - 1; i >= 0; i--) {
        NSDictionary *row = gHistory[(NSUInteger)i];
        if ([row[@"url"] isEqual:url] && [RowProfileId(row) isEqual:pid]) [gHistory removeObjectAtIndex:(NSUInteger)i];
    }
    NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
    NSDictionary *row = @{@"id": NewLocalId(@"h"), @"url": url, @"title": title ?: @"", @"visitedAt": now, @"visitCount": @1, @"profileID": @{@"rawValue": pid}};
    [gHistory insertObject:row atIndex:0];
    AppendOp(@{@"kind": @"history_add", @"url": url, @"title": title ?: @"", @"profile_id": pid, @"at": now});
}

static BOOL ProfileHasBookmark(NSString *url, NSString *pid) {
    for (NSDictionary *row in gBookmarks) {
        if ([row[@"url"] isEqual:url] && [RowProfileId(row) isEqual:pid]) return YES;
    }
    return NO;
}

static void UpdateBookmarkState(void) {
    if (!gBookmarkButton) return;
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    NSString *url = web.URL.absoluteString;
    if (!url.length) url = gAddress ? gAddress.stringValue : @"";
    NSString *pid = gSpace[@"profileId"] ?: @"";
    BOOL marked = ProfileHasBookmark(url, pid);
    gBookmarkButton.image = SymbolImage(marked ? @"star.fill" : @"star",
        marked ? @"Remove Bookmark" : @"Bookmark", 13, NSFontWeightMedium,
        marked ? NSColor.systemYellowColor : NSColor.controlTextColor);
    gBookmarkButton.toolTip = marked ? @"Remove Bookmark" : @"Bookmark";
    [gBookmarkButton setAccessibilityLabel:gBookmarkButton.toolTip];
    gBookmarkButton.enabled = (gActiveTab.length > 0 && IsWebURL(url));
}

static NSArray *ScopedWork(void);
static NSArray *LibraryRowsForKind(NSString *kind) {
    NSMutableArray *out = [NSMutableArray array];
    NSString *pid = gSpace[@"profileId"] ?: @"";
    NSString *q = [gLibraryQuery lowercaseString];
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
        for (NSDictionary *row in ScopedWork()) {
            if ([row[@"state"] isEqual:@"done"] && gShowCompleted.state != NSControlStateValueOn) continue;
            if (q.length) {
                NSString *hay = [NSString stringWithFormat:@"%@ %@ %@", row[@"title"] ?: @"", row[@"summary"] ?: @"", row[@"state"] ?: @""];
                if ([hay rangeOfString:q options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
            }
            [out addObject:row];
        }
        return out;
    }
    NSArray *source = [kind isEqual:@"history"] ? gHistory : ([kind isEqual:@"bookmarks"] ? gBookmarks : gDownloads);
    for (NSDictionary *row in source) {
        if (![RowProfileId(row) isEqual:pid]) continue;
        if (q.length) {
            NSString *hay = @"";
            if ([kind isEqual:@"history"]) hay = [NSString stringWithFormat:@"%@ %@", row[@"title"] ?: @"", row[@"url"] ?: @""];
            else if ([kind isEqual:@"bookmarks"]) hay = [NSString stringWithFormat:@"%@ %@", row[@"title"] ?: @"", row[@"url"] ?: @""];
            else hay = [NSString stringWithFormat:@"%@ %@", row[@"fileName"] ?: @"", row[@"sourceURL"] ?: @""];
            if ([hay rangeOfString:q options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        }
        [out addObject:row];
    }
    return out;
}

static NSDictionary *DisplayedWork(void) {
    NSInteger row = gLibraryTable.selectedRow;
    return [gLibraryKind isEqual:@"work"] && row >= 0 && (NSUInteger)row < gLibraryRows.count ? gLibraryRows[(NSUInteger)row] : nil;
}

static NSString *WorkStatus(NSDictionary *item) {
    if ([item[@"state"] isEqual:@"drafted"] && [item[@"stalledAt"] isKindOfClass:NSNumber.class]) return @"Draft · Agent disconnected";
    return @{@"drafted":@"Draft", @"running":@"Running", @"readyForReview":@"Ready for review",
             @"changesRequested":@"Changes requested", @"approved":@"Approved", @"done":@"Done",
             @"discarded":@"Discarded"}[ConversationString(item, @"state")] ?: @"Unknown";
}

static NSString *AgentName(NSDictionary *session);
static NSArray *gAgentRows, *gApprovalRows;

static NSAttributedString *WorkDetail(NSDictionary *item, BOOL side) {
    NSMutableAttributedString *body = [NSMutableAttributedString new];
    if (gWorkLoadError.length) {
        AppendChatBlock(body, @"Work unavailable", gWorkLoadError, NSColor.systemOrangeColor);
    } else if (!item) {
        NSString *help = (!side && gLibraryRows.count) ? @"Select an item to read the agent’s claim and review it." :
            !side && gLibraryQuery.length ? @"Try a different search or show completed work." :
            @"Work appears here when an agent submits a draft or a result.";
        AppendChatBlock(body, (!side && gLibraryRows.count) ? @"Work inbox" : @"No work to show", help, NSColor.secondaryLabelColor);
    } else {
        if (side) AppendChatBlock(body, WorkStatus(item), ConversationString(item, @"title"), NSColor.labelColor);
        BOOL private = [item[@"isPrivate"] boolValue];
        NSString *headline = [NSString stringWithFormat:@"%@Agent’s claim · Revision %@ · Unverified",
            private ? @"Private · " : @"", item[@"claimRevision"] ?: item[@"revision"]];
        AppendChatBlock(body, headline, ConversationString(item, @"summary"), NSColor.secondaryLabelColor);
        if (private) AppendChatBlock(body, @"Only in this tab", @"Closing this private tab discards the work and your review. Page checks are unavailable.", NSColor.systemPurpleColor);
        if (ConversationString(item, @"reviewComment").length) AppendChatBlock(body, @"Your note", item[@"reviewComment"], NSColor.systemBlueColor);
        NSString *sid = ConversationString(item, @"authorSessionID");
        NSString *author = nil;
        for (NSDictionary *session in gAgentRows) {
            if ([session[@"id"] isEqual:sid]) { author = AgentName(session); break; }
        }
        AppendChatBlock(body, author ? @"Submitted by" : @"Previous session",
            author ? [NSString stringWithFormat:@"%@\n%@", author, sid] : sid, NSColor.secondaryLabelColor);
    }
    return body;
}

static NSArray *ScopedWork(void) {
    NSString *key = [@"ps_" stringByAppendingString:gActiveTab ?: @""];
    return ActiveProfileIncognito() ? gPrivateWork[key] ?: @[] : gWorkItems;
}

static void UpdateSideWork(void) {
    if (!gSideWorkPicker) return;
    NSString *selected = gSelectedWorkId ?: [gSideWorkPicker.selectedItem.representedObject objectForKey:@"id"];
    [gSideWorkPicker removeAllItems];
    gSideWorkText.string = @"";
    if (gWorkSwitcher.selectedSegment != 1) return;
    for (NSDictionary *item in ScopedWork().reverseObjectEnumerator) {
        if ([item[@"state"] isEqual:@"done"]) continue;
        NSMenuItem *entry = [[NSMenuItem alloc] initWithTitle:ConversationString(item, @"title") action:nil keyEquivalent:@""];
        entry.representedObject = item;
        [gSideWorkPicker.menu addItem:entry];
        if ([selected isEqual:item[@"id"]]) { [gSideWorkPicker selectItem:entry]; gSelectedWorkId = nil; }
    }
    NSDictionary *item = gSideWorkPicker.selectedItem.representedObject;
    gSideWorkPicker.enabled = item != nil;
    gSideReview.enabled = item != nil && !gWorkLoadError;
    if (!item) [gSideWorkPicker addItemWithTitle:@"No open work"];
    [gSideWorkText.textStorage setAttributedString:WorkDetail(item, YES)];
    [gSideWorkText scrollRangeToVisible:NSMakeRange(0, 0)];
}

static void UpdateWorkDetail(void) {
    BOOL shown = [gLibraryKind isEqual:@"work"];
    gWorkDetails.hidden = gShowCompleted.hidden = !shown;
    gWorkDetailHeight.constant = shown ? 136 : 0;
    gLibraryPanel.title = shown ? @"Library — Work" : @"Library";
    if (!shown) { gWorkDetailText.string = @""; return; }
    NSDictionary *item = DisplayedWork();
    NSAttributedString *body = WorkDetail(item, NO);
    if (![body.string isEqual:gWorkDetailText.string]) {
        [gWorkDetailText.textStorage setAttributedString:body];
        [gWorkDetailText scrollRangeToVisible:NSMakeRange(0, 0)];
    }
}

static void UpdateLibraryButtons(void) {
    NSInteger selected = gLibraryTable ? gLibraryTable.selectedRow : -1;
    BOOL has = selected >= 0 && (NSUInteger)selected < gLibraryRows.count;
    BOOL downloadsKind = [gLibraryKind isEqual:@"downloads"];
    BOOL workKind = [gLibraryKind isEqual:@"work"];
    BOOL savedKind = [gLibraryKind isEqual:@"saved"];
    if (gLibraryOpenButton) {
        gLibraryOpenButton.hidden = workKind;
        gLibraryOpenButton.enabled = has;
        [gLibraryOpenButton setTitle:downloadsKind ? @"Reveal" : (savedKind ? @"Restore" : @"Open")];
        if (downloadsKind && has) {
            NSDictionary *item = gLibraryRows[(NSUInteger)selected];
            NSString *destination = item[@"destination"] ?: @"";
            BOOL terminal = [item[@"state"] isEqual:@"completed"] || [item[@"state"] isEqual:@"failed"] || [item[@"state"] isEqual:@"canceled"];
            gLibraryOpenButton.enabled = terminal && destination.length && [NSFileManager.defaultManager fileExistsAtPath:destination];
        }
    }
    if (gLibraryRemoveButton) {
        gLibraryRemoveButton.enabled = has;
        gLibraryRemoveButton.hidden = workKind;
    }
    if (gLibraryCancelButton) {
        gLibraryCancelButton.hidden = !downloadsKind;
        BOOL active = downloadsKind && has && [gLibraryRows[(NSUInteger)selected][@"state"] isEqual:@"receiving"];
        gLibraryCancelButton.enabled = active;
    }
    UpdateWorkDetail();
    gWorkListBottom.constant = workKind ? -27 : -1;
    if (workKind && gWorkLoadError.length) has = NO;
    if (gWorkCheckButton) {
        gWorkCheckButton.hidden = !workKind;
        gWorkCheckButton.enabled = workKind && has && ![DisplayedWork()[@"isPrivate"] boolValue];
    }
    if (gLibraryClearButton) gLibraryClearButton.hidden = ![gLibraryKind isEqual:@"history"];
    NSString *state = @"";
    if (workKind && has) state = gLibraryRows[(NSUInteger)selected][@"state"] ?: @"";
    if (gWorkApproveButton) { gWorkApproveButton.hidden = !workKind; gWorkApproveButton.enabled = workKind && has && [state isEqual:@"readyForReview"]; }
    if (gWorkChangesButton) { gWorkChangesButton.hidden = !workKind; gWorkChangesButton.enabled = workKind && has && [state isEqual:@"readyForReview"]; }
    if (gWorkDiscardButton) { gWorkDiscardButton.hidden = !workKind; gWorkDiscardButton.enabled = workKind && has && ([state isEqual:@"readyForReview"] || [state isEqual:@"changesRequested"] || [state isEqual:@"drafted"] || [state isEqual:@"running"]); }
    if (gWorkDoneButton) { gWorkDoneButton.hidden = !workKind; gWorkDoneButton.enabled = workKind && has && ([state isEqual:@"approved"] || [state isEqual:@"changesRequested"] || [state isEqual:@"discarded"]); }
    if (gLibrarySearch) gLibrarySearch.stringValue = gLibraryQuery ?: @"";
    if (gLibraryTabs) {
        NSInteger idx = [gLibraryKind isEqual:@"bookmarks"] ? 1 : ([gLibraryKind isEqual:@"downloads"] ? 2 : ([gLibraryKind isEqual:@"work"] ? 3 : ([gLibraryKind isEqual:@"saved"] ? 4 : 0)));
        gLibraryTabs.selectedSegment = idx;
    }
}

static void RefreshLibraryTable(void) {
    NSString *selectedId = nil;
    NSInteger prevRow = gLibraryTable ? gLibraryTable.selectedRow : -1;
    if (prevRow >= 0 && (NSUInteger)prevRow < gLibraryRows.count) {
        selectedId = [gLibraryRows[(NSUInteger)prevRow][@"id"] copy];
    }
    gLibraryRows = LibraryRowsForKind(gLibraryKind ?: @"history");
    if (gLibraryTable) {
        gUpdating = YES;
        [gLibraryTable reloadData];
        if (selectedId.length) {
            for (NSUInteger i = 0; i < gLibraryRows.count; i++) {
                if ([gLibraryRows[i][@"id"] isEqual:selectedId]) {
                    [gLibraryTable selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
                    break;
                }
            }
        }
        gUpdating = NO;
    }
    UpdateLibraryButtons();
}

// AppKit yields to the Blood owner of the review state machine. Watch atomic
// replacements, including ones made by another local bridge or the CLI.
static void SyncWorkInbox(BOOL acknowledge) {
    if (gUiRequest || !gSupportPath.length) return;
    NSString *path = [gSupportPath stringByAppendingPathComponent:@"workspace.json"];
    NSDictionary *file = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    NSDictionary *stamp = file ? @{@"i":file[NSFileSystemFileNumber], @"size":file[NSFileSize], @"time":file[NSFileModificationDate]} : @{};
    BOOL refresh = ![stamp isEqual:gWorkStamp] || (acknowledge && gWorkLoadError.length);
    BOOL due = gWorkNextUpdate > 0 && NSDate.date.timeIntervalSince1970 >= gWorkNextUpdate;
    if (!refresh && !acknowledge && !due) return;
    gWorkStamp = stamp;
    BOOL reading = ((gLibraryPanel.visible && [gLibraryKind isEqual:@"work"]) || (gWorkSwitcher.selectedSegment == 1 && !gChatPane.hidden)) && !ActiveProfileIncognito();
    BOOL seen = acknowledge || reading;
    gUiRequest = [NSJSONSerialization dataWithJSONObject:@{@"kind":@"work_sync", @"refresh":@(refresh), @"acknowledge":@(seen)} options:0 error:nil];
}

static void RefreshWorkScope(void) {
    UpdateSideWork();
    if ([gLibraryKind isEqual:@"work"]) RefreshLibraryTable();
}

static void PresentWorkResponse(NSDictionary *reply) {
    if (reply[@"attention"]) {
        NSUInteger count = [reply[@"attention"] unsignedIntegerValue];
        gWorkAttention.stringValue = count ? [NSString stringWithFormat:@"●  %lu ready for review", (unsigned long)count] : @"";
        gWorkAttention.hidden = count == 0;
        gWorkAttentionHeight.constant = count ? 22 : 0;
        gDismissWork.enabled = count != 0;
        NSTimeInterval next = [reply[@"next"] doubleValue];
        gWorkNextUpdate = next > NSDate.date.timeIntervalSince1970 ? next : 0;
        BOOL recovered = gWorkLoadError.length && [reply[@"items"] isKindOfClass:NSArray.class];
        if (recovered) gWorkLoadError = nil;
        if ([reply[@"items"] isKindOfClass:NSArray.class] && (recovered || ![reply[@"items"] isEqual:gWorkItems])) {
            gWorkItems = [reply[@"items"] mutableCopy];
            for (NSString *wid in gWorkObservations.allKeys) {
                if (![WorkGeneration(FindWorkItem(wid)) isEqual:gWorkObservations[wid][@"generation"]]) InvalidateWorkObservation(wid);
            }
            if (gObservationPanel.visible) RefreshObservationPanel();
            RefreshWorkScope();
        } else if (gLibraryPanel.visible) UpdateLibraryButtons();
        return;
    }
    NSString *error = ConversationString(reply, @"error");
    NSDictionary *item = reply[@"item"];
    if (error.length || ![item isKindOfClass:NSDictionary.class]) {
        if (!gPendingReview) {
            gWorkLoadError = error.length ? error : @"Could not read the work inbox.";
            gWorkNextUpdate = 0;
            RefreshWorkScope();
            return;
        }
        gWorkStamp = nil;
        ShowError(error.length ? error : @"Couldn’t save your review. Read the latest work and try again.");
    } else if (gPendingReview[@"keep"]) {
        if ([item[@"isPrivate"] boolValue]) {
            NSString *page = gPendingReview[@"page"];
            NSMutableArray *items = [gPrivateWork[page] mutableCopy] ?: [NSMutableArray array];
            BOOL duplicate = [[items valueForKey:@"id"] containsObject:item[@"id"]];
            if (!duplicate) [items addObject:item];
            if (items.count > 100 || [NSJSONSerialization dataWithJSONObject:items options:0 error:nil].length > 4 * 1024 * 1024) {
                gPendingReview = nil;
                ShowError(@"The private work inbox is full.");
                return;
            }
            if (gPrivatePageSessions[page]) gPrivateWork[page] = items;
        } else { gWorkStamp = nil; }
        gSelectedWorkId = item[@"id"];
        [gPageThreadPanel orderOut:nil];
        gWorkSwitcher.selectedSegment = 1;
        gChatScroll.hidden = YES;
        gSideWork.hidden = NO;
        RefreshWorkScope();
    } else if ([item[@"isPrivate"] boolValue]) {
        NSMutableArray *items = gPrivateWork[gPendingReview[@"page"]];
        NSUInteger idx = [items indexOfObject:gPendingReview[@"item"]];
        if (items && idx != NSNotFound) { items[idx] = item; RefreshWorkScope(); }
    } else {
        gWorkStamp = nil;
    }
    gPendingReview = nil;
    SyncWorkInbox(NO);
}

static void UpdateNavigationBanner(void);
static void UpdateControlAvailability(void);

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

static NSString *DownloadsDirectory(void) {
    if (gDownloadsDirectory.length) return gDownloadsDirectory;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *configured = SettingsString(@"downloadDir", @"");
    NSURL *dir = nil;
    if (configured.length && configured.isAbsolutePath) {
        dir = [NSURL fileURLWithPath:configured isDirectory:YES];
    } else {
        NSArray<NSURL *> *urls = [fm URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask];
        dir = urls.firstObject;
    }
    if (!dir) {
        NSString *base = gSupportPath.length ? gSupportPath : NSTemporaryDirectory();
        dir = [NSURL fileURLWithPath:[base stringByAppendingPathComponent:@"Downloads"] isDirectory:YES];
    }
    [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    gDownloadsDirectory = dir.path;
    return gDownloadsDirectory;
}

static void AttachPermissionArgs(NSMutableDictionary *args) {
    if (!args) return;
    if (gSupportPath.length) args[@"permissionStore"] = [gSupportPath stringByAppendingPathComponent:@"web-permissions.json"];
    args[@"permissionScope"] = gProfileUUID.length ? gProfileUUID : @"private";
}

static void SetupDownloadCapture(NSString *tid) {
    if (!tid.length) return;
    NSString *dir = DownloadsDirectory();
    if (!dir.length) return;
    WebCall(@"preview_set_downloads", @{@"tabId": tid, @"downloadDirectory": dir}, @"", ^(Object result) {
        (void)result;
    });
}

static NSMutableDictionary *FindDownloadRow(NSString *rowId, NSString *path) {
    for (NSMutableDictionary *row in gDownloads) {
        if (rowId.length && [row[@"id"] isEqual:rowId]) return row;
        if (path.length && [row[@"destination"] isEqual:path]) return row;
    }
    return nil;
}

static void CancelDownloadRow(NSDictionary *row) {
    if (!row) return;
    NSString *tid = row[@"_tabId"] ?: @"";
    if (!tid.length) return;
    WebCall(@"preview_cancel_download", @{
        @"tabId": tid,
        @"id": row[@"id"] ?: @"",
        @"path": row[@"destination"] ?: @""
    }, @"", ^(Object result) { (void)result; });
}

static void HandleDownloadEvent(NSString *tid, NSString *type, NSDictionary *data) {
    if (![data isKindOfClass:NSDictionary.class]) return;
    NSString *rid = [data[@"id"] isKindOfClass:NSString.class] ? data[@"id"] : @"";
    NSString *path = [data[@"path"] isKindOfClass:NSString.class] ? data[@"path"] : @"";
    NSString *pid = gSpace[@"profileId"] ?: @"";
    NSMutableDictionary *row = FindDownloadRow(rid, path);
    NSString *state = @"receiving";
    if ([type isEqual:@"download.finished"]) state = @"completed";
    else if ([type isEqual:@"download.failed"]) state = @"failed";
    else if ([type isEqual:@"download.canceled"]) state = @"canceled";
    NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
    if (!row && rid.length && [gSuppressedDownloadIds containsObject:rid]) {
        if (![state isEqual:@"receiving"]) [gSuppressedDownloadIds removeObject:rid];
        return;
    }
    if (!row) {
        row = [NSMutableDictionary dictionary];
        row[@"id"] = rid.length ? rid : NewLocalId(@"d");
        row[@"fileName"] = [data[@"fileName"] isKindOfClass:NSString.class] ? data[@"fileName"] : ([data[@"suggestedName"] isKindOfClass:NSString.class] ? data[@"suggestedName"] : (path.lastPathComponent ?: @"Download"));
        row[@"sourceURL"] = [data[@"sourceURL"] isKindOfClass:NSString.class] ? data[@"sourceURL"] : @"";
        row[@"destination"] = path;
        row[@"receivedBytes"] = @0;
        row[@"totalBytes"] = @0;
        row[@"state"] = @"receiving";
        row[@"startedAt"] = [data[@"startedAt"] isKindOfClass:NSNumber.class] ? data[@"startedAt"] : now;
        row[@"profileID"] = @{@"rawValue": pid};
        [gDownloads insertObject:row atIndex:0];
    }
    if (path.length) row[@"destination"] = path;
    if ([data[@"fileName"] isKindOfClass:NSString.class] && ((NSString *)data[@"fileName"]).length) row[@"fileName"] = data[@"fileName"];
    if ([data[@"sourceURL"] isKindOfClass:NSString.class] && ((NSString *)data[@"sourceURL"]).length) row[@"sourceURL"] = data[@"sourceURL"];
    if ([data[@"receivedBytes"] isKindOfClass:NSNumber.class]) row[@"receivedBytes"] = data[@"receivedBytes"];
    if ([data[@"totalBytes"] isKindOfClass:NSNumber.class]) row[@"totalBytes"] = data[@"totalBytes"];
    if ([data[@"error"] isKindOfClass:NSString.class]) row[@"_error"] = data[@"error"];
    row[@"state"] = state;
    if (tid.length) {
        NSString *pending = gPendingURLs[tid];
        NSString *source = row[@"sourceURL"] ?: @"";
        if (pending.length && ([type isEqual:@"download.started"] || (source.length && [source isEqual:pending]))) {
            [gPendingURLs removeObjectForKey:tid];
            [gTabErrors removeObjectForKey:tid];
            if ([gActiveTab isEqual:tid]) {
                UpdateNavigationBanner();
                UpdateControlAvailability();
            }
        }
    }
    if ([state isEqual:@"receiving"]) {
        if (tid.length) row[@"_tabId"] = tid;
    } else {
        row[@"finishedAt"] = [data[@"finishedAt"] isKindOfClass:NSNumber.class] ? data[@"finishedAt"] : now;
        [row removeObjectForKey:@"_tabId"];
        AppendOp(@{
            @"kind": @"download_record",
            @"id": row[@"id"] ?: @"",
            @"file_name": row[@"fileName"] ?: @"Download",
            @"source_url": row[@"sourceURL"] ?: @"",
            @"destination": row[@"destination"] ?: @"",
            @"received_bytes": row[@"receivedBytes"] ?: @0,
            @"total_bytes": row[@"totalBytes"] ?: @0,
            @"state": state,
            @"started_at": row[@"startedAt"] ?: @0,
            @"profile_id": pid
        });
    }
    if (gLibraryTable && [gLibraryKind isEqual:@"downloads"]) RefreshLibraryTable();
}

static void ProcessTabDownloads(void) {
    if (!gTabs.count || !gViews.count) return;
    NSArray *ids = gTabs.copy;
    for (NSDictionary *tab in ids) {
        NSString *tid = tab[@"id"];
        if (!tid.length || !gViews[tid]) continue;
        __block NSArray *events = nil;
        WebCall(@"preview_events", @{@"tabId": tid}, @"", ^(Object result) {
            if ([result[@"events"] isKindOfClass:NSArray.class]) events = result[@"events"];
        });
        for (NSDictionary *ev in events ?: @[]) {
            if (![ev isKindOfClass:NSDictionary.class]) continue;
            NSString *type = ev[@"type"];
            if (![type isKindOfClass:NSString.class] || ![type hasPrefix:@"download."]) continue;
            id data = ev[@"data"];
            if ([data isKindOfClass:NSDictionary.class]) HandleDownloadEvent(tid, type, data);
        }
    }
    NSMutableSet<NSString *> *activeTabs = [NSMutableSet set];
    for (NSDictionary *row in gDownloads) {
        if ([row[@"state"] isEqual:@"receiving"] && [row[@"_tabId"] isKindOfClass:NSString.class]) [activeTabs addObject:row[@"_tabId"]];
    }
    BOOL changed = NO;
    for (NSString *tid in activeTabs) {
        if (!gViews[tid]) continue;
        __block NSArray *list = nil;
        WebCall(@"preview_download_status", @{@"tabId": tid}, @"", ^(Object result) {
            if ([result[@"downloads"] isKindOfClass:NSArray.class]) list = result[@"downloads"];
        });
        for (NSDictionary *info in list ?: @[]) {
            if (![info isKindOfClass:NSDictionary.class]) continue;
            NSMutableDictionary *row = FindDownloadRow([info[@"id"] isKindOfClass:NSString.class] ? info[@"id"] : @"", [info[@"path"] isKindOfClass:NSString.class] ? info[@"path"] : @"");
            if (!row || ![row[@"state"] isEqual:@"receiving"]) continue;
            NSNumber *received = [info[@"receivedBytes"] isKindOfClass:NSNumber.class] ? info[@"receivedBytes"] : @0;
            NSNumber *total = [info[@"totalBytes"] isKindOfClass:NSNumber.class] ? info[@"totalBytes"] : @0;
            if (![row[@"receivedBytes"] isEqual:received] || ![row[@"totalBytes"] isEqual:total]) {
                row[@"receivedBytes"] = received;
                row[@"totalBytes"] = total;
                changed = YES;
            }
        }
    }
    if (changed && gLibraryTable && [gLibraryKind isEqual:@"downloads"] && gLibraryPanel.visible) RefreshLibraryTable();
}

static void LibraryRemoveRow(NSDictionary *row, NSString *kind) {
    if (!row) return;
    NSString *pid = gSpace[@"profileId"] ?: @"";
    if ([kind isEqual:@"history"]) {
        NSString *rid = row[@"id"] ?: @"";
        for (NSInteger i = (NSInteger)gHistory.count - 1; i >= 0; i--) {
            if ([gHistory[(NSUInteger)i][@"id"] isEqual:rid]) [gHistory removeObjectAtIndex:(NSUInteger)i];
        }
        AppendOp(@{@"kind": @"history_remove", @"id": rid, @"profile_id": pid});
    } else if ([kind isEqual:@"bookmarks"]) {
        NSString *rid = row[@"id"] ?: @"";
        NSString *url = row[@"url"] ?: @"";
        for (NSInteger i = (NSInteger)gBookmarks.count - 1; i >= 0; i--) {
            if ([gBookmarks[(NSUInteger)i][@"id"] isEqual:rid] || [gBookmarks[(NSUInteger)i][@"url"] isEqual:url]) {
                [gBookmarks removeObjectAtIndex:(NSUInteger)i];
            }
        }
        AppendOp(@{@"kind": @"bookmark_remove", @"id": rid, @"url": url, @"profile_id": pid});
        UpdateBookmarkState();
    } else {
        NSString *rid = row[@"id"] ?: @"";
        if ([row[@"state"] isEqual:@"receiving"]) {
            CancelDownloadRow(row);
            if (rid.length) {
                if (!gSuppressedDownloadIds) gSuppressedDownloadIds = [NSMutableSet set];
                [gSuppressedDownloadIds addObject:rid];
            }
        }
        for (NSInteger i = (NSInteger)gDownloads.count - 1; i >= 0; i--) {
            if ([gDownloads[(NSUInteger)i][@"id"] isEqual:rid]) [gDownloads removeObjectAtIndex:(NSUInteger)i];
        }
        AppendOp(@{@"kind": @"downloads_remove", @"id": rid, @"profile_id": pid});
    }
}

static void LibraryClearHistory(void) {
    NSString *pid = gSpace[@"profileId"] ?: @"";
    for (NSInteger i = (NSInteger)gHistory.count - 1; i >= 0; i--) {
        if ([RowProfileId(gHistory[(NSUInteger)i]) isEqual:pid]) [gHistory removeObjectAtIndex:(NSUInteger)i];
    }
    AppendOp(@{@"kind": @"history_clear", @"profile_id": pid});
}

static void SelectTab(NSString *tabId);
static void AssignTabToPane(NSString *paneId, NSString *tabId);
static void SplitActive(BOOL rowSplit);
static void SwitchToSpace(NSMutableDictionary *space);

static void SaveActiveSpaceState(void) {
    if (!gSpace) return;
    gSpace[@"tabs"] = gTabs;
    gSpace[@"panes"] = gPaneItems;
    gSpace[@"layout"] = gLayout;
    gSpace[@"active"] = gActiveTab ?: @"";
    gSpace[@"activePane"] = gActivePane ?: @"";
    gSpace[@"newIds"] = gNewIds;
    gSpace[@"closedIds"] = gClosedIds;
    for (NSMutableDictionary *tab in gTabs) {
        NSString *tid = tab[@"id"];
        WKWebView *web = gViews[tid];
        if (web.URL.absoluteString.length) tab[@"url"] = web.URL.absoluteString;
        if (web.title.length && ![tab[@"renamed"] boolValue]) tab[@"title"] = web.title;
    }
}

static void SavePatch(void) {
    if (!gPatchPath.length) return;
    SaveActiveSpaceState();
    NSMutableDictionary *spacesPatch = [NSMutableDictionary dictionary];
    for (NSDictionary *profile in gProfiles) {
        if ([profile[@"isIncognito"] boolValue]) continue;
        for (NSDictionary *space in profile[@"spaces"]) {
            NSArray *tabs = space[@"tabs"] ?: @[];
            NSDictionary *panes = space[@"panes"] ?: @{};
            NSMutableDictionary *urls = [NSMutableDictionary dictionary];
            NSMutableArray *newTabs = [NSMutableArray array];
            NSMutableArray *order = [NSMutableArray array];
            for (NSDictionary *tab in tabs) {
                NSString *tid = tab[@"id"] ?: @"";
                if (!tid.length) continue;
                [order addObject:tid];
                NSString *url = tab[@"url"] ?: @"";
                if (url.length) urls[tid] = url;
                if (![tab[@"existing"] boolValue]) {
                    NSString *pane = @"";
                    for (NSString *pid in panes) if ([panes[pid] isEqual:tid]) { pane = pid; break; }
                    if (!pane.length) pane = [@"pn_" stringByAppendingString:tid];
                    [newTabs addObject:@{@"id": tid, @"url": url, @"title": tab[@"title"] ?: @"", @"pane": pane}];
                }
            }
            NSDictionary *sp = @{
                @"active": space[@"active"] ?: @"",
                @"active_pane": space[@"activePane"] ?: @"",
                @"urls": urls,
                @"new_tabs": newTabs,
                @"closed": space[@"closedIds"] ?: @[],
                @"order": order,
                @"panes": panes,
                @"layout": space[@"layout"] ?: @{@"kind": @"pane", @"paneID": @"pn_none"},
            };
            if (space[@"id"]) spacesPatch[space[@"id"]] = sp;
        }
    }
    NSDictionary *patch = @{
        @"active_profile": ActiveProfileIncognito() ? @"" : gSpace[@"profileId"] ?: @"",
        @"active_space": ActiveProfileIncognito() ? @"" : gSpace[@"id"] ?: @"",
        @"spaces": spacesPatch,
        @"ops": gOps ? [gOps copy] : @[],
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:patch options:0 error:nil];
    if (data && !BNKWritePrivateData(gPatchPath, data)) NSLog(@"Could not save browser changes.");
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
    self.superview.layer.borderWidth = 0.0;
    NSString *tid = [sender.draggingPasteboard stringForType:CrabTabType];
    if (!tid.length || !self.paneId.length) return NO;
    AssignTabToPane(self.paneId, tid);
    return YES;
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
    self.layer.borderWidth = 0.0;
    NSString *tid = [sender.draggingPasteboard stringForType:CrabTabType];
    if (!tid.length || !self.paneId.length) return NO;
    AssignTabToPane(self.paneId, tid);
    return YES;
}
@end

@class CrabPaneView;
static void LayoutNode(NSDictionary *node, NSRect rect) {
    if (![node isKindOfClass:NSDictionary.class]) return;
    NSString *kind = node[@"kind"];
    if ([kind isEqual:@"pane"]) {
        NSString *pid = node[@"paneID"];
        NSView *view = gPaneViews[pid];
        if (view) view.frame = rect;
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
        LayoutNode(first, a);
        LayoutNode(second, b);
    } else {
        double span = MAX(0.0, rect.size.height - gap);
        double lead = span * fraction;
        NSRect a = NSMakeRect(rect.origin.x, rect.origin.y + span - lead + gap, rect.size.width, lead);
        NSRect b = NSMakeRect(rect.origin.x, rect.origin.y, rect.size.width, span - lead);
        LayoutNode(first, b);
        LayoutNode(second, a);
    }
}

static void LayoutPanes(void) {
    if (!gPaneHost) return;
    LayoutNode(gLayout, gPaneHost.bounds);
}

static void AttachPaneItems(void) {
    if (!gPaneViews) return;
    for (NSString *pid in gPaneViews) {
        NSView *container = gPaneViews[pid];
        for (NSView *child in container.subviews.copy) [child removeFromSuperview];
        NSString *item = gPaneItems[pid] ?: @"";
        WKWebView *web = item.length ? gViews[item] : nil;
        if (web) {
            [web removeFromSuperview];
            web.frame = container.bounds;
            web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            [container addSubview:web];
        } else {
            BOOL noTabs = (gTabs.count == 0);
            NSImageView *icon = [[NSImageView alloc] initWithFrame:NSZeroRect];
            icon.image = SymbolImage(noTabs ? @"globe" : @"macwindow", @"Empty pane",
                noTabs ? 28 : 22, NSFontWeightRegular, NSColor.secondaryLabelColor);
            icon.translatesAutoresizingMaskIntoConstraints = NO;
            [icon.widthAnchor constraintEqualToConstant:34].active = YES;
            [icon.heightAnchor constraintEqualToConstant:34].active = YES;
            NSTextField *title = [NSTextField labelWithString:noTabs ? @"No tabs open" : @"Empty pane"];
            title.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
            title.textColor = NSColor.labelColor;
            NSTextField *hint = [NSTextField labelWithString:noTabs ? @"Choose New Tab below to start browsing." : @"Drop a tab here to show it in this pane."];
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
            BOOL multi = (gPaneViews.count > 1);
            BOOL active = multi && [pid isEqualToString:gActivePane];
            pv.dropOverlay.layer.borderWidth = multi ? (active ? 2.0 : 1.0) : 0.0;
            NSColor *border = active ? NSColor.controlAccentColor : [NSColor.separatorColor colorWithAlphaComponent:0.55];
            pv.dropOverlay.layer.borderColor = border.CGColor;
            [container addSubview:pv.dropOverlay];
        }
    }
    LayoutPanes();
}

static void UpdateAddress(void) {
    if (!gAddress) return;
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    NSString *url = web.URL.absoluteString;
    if (!url.length) {
        NSDictionary *tab = TabForId(gActiveTab);
        if (tab) url = tab[@"url"];
    }
    gAddress.stringValue = url ?: @"";
}

static void UpdateWindowTitle(void) {
    if (!gWindow) return;
    if (!gActiveTab.length) { gWindow.title = @"CrabScape"; return; }
    NSDictionary *tab = TabForId(gActiveTab);
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    NSString *title = web.title.length ? web.title : (tab[@"title"] ?: @"CrabScape");
    if (!title.length || [title isEqualToString:@"CrabScape"]) { gWindow.title = @"CrabScape"; return; }
    gWindow.title = [NSString stringWithFormat:@"CrabScape — %@", title];
}

static NSString *HostLabel(NSString *raw) {
    if (!raw.length) return @"page";
    NSURL *url = [NSURL URLWithString:raw];
    NSString *host = url.host;
    if (!host.length) return raw;
    if (url.port) return [NSString stringWithFormat:@"%@:%@", host, url.port];
    return host;
}

static BOOL SamePageURL(NSString *a, NSString *b) {
    if (!a.length || !b.length) return NO;
    if ([a isEqualToString:b]) return YES;
    NSURL *ua = [NSURL URLWithString:a];
    NSURL *ub = [NSURL URLWithString:b];
    if (!ua || !ub) return NO;
    NSString *sa = ua.scheme.lowercaseString ?: @"";
    NSString *sb = ub.scheme.lowercaseString ?: @"";
    if (![sa isEqualToString:sb]) return NO;
    if (![ua.host.lowercaseString isEqualToString:ub.host.lowercaseString]) return NO;
    NSNumber *pa = ua.port ?: ([sa isEqual:@"https"] ? @443 : @80);
    NSNumber *pb = ub.port ?: ([sb isEqual:@"https"] ? @443 : @80);
    if (![pa isEqual:pb]) return NO;
    NSString *pathA = ua.path.length ? ua.path : @"/";
    NSString *pathB = ub.path.length ? ub.path : @"/";
    if (![pathA isEqualToString:pathB]) return NO;
    return [(ua.query ?: @"") isEqualToString:(ub.query ?: @"")];
}

static void UpdateNavigationBanner(void);
static void UpdateControlAvailability(void);
static void CheckPendingNavigation(NSString *tabId);

@interface CrabWebWatcher : NSObject
@property (nonatomic, weak) WKWebView *web;
@property (nonatomic, copy) NSString *tabId;
@end
@implementation CrabWebWatcher
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != &CrabWebKVO) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    NSString *tab = self.tabId;
    NSString *key = keyPath ?: @"";
    BOOL nowLoading = NO;
    id newValue = change[NSKeyValueChangeNewKey];
    if ([newValue isKindOfClass:NSNumber.class]) nowLoading = [newValue boolValue];
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([key isEqualToString:@"loading"] && nowLoading) {
            if (!gTabDocumentVersions) gTabDocumentVersions = [NSMutableDictionary dictionary];
            NSInteger version = [gTabDocumentVersions[tab] integerValue] + 1;
            gTabDocumentVersions[tab] = @(version);
            MarkObservationsForTabChanged(tab, @"Page started loading after the check.");
            MarkSharedContextsStaleForTab(tab, @"navigation");
        } else if ([key isEqualToString:@"URL"]) {
            MarkObservationsForTabChanged(tab, @"Page address changed after the check.");
            MarkSharedContextsStaleForTab(tab, @"address_changed");
            NSDictionary *share = ShareInRoot(LoadCooperationRoot(), tab);
            if (share && ![WebOrigin(gViews[tab].URL) isEqual:share[@"origin"]]) StopSharingTab(tab);
        }
        CheckPendingNavigation(tab);
    });
}
@end

static void TrackWebView(NSString *tid, WKWebView *web) {
    if (!tid.length || !web) return;
    if (!gWebObservers) gWebObservers = [NSMutableDictionary dictionary];
    if (gWebObservers[tid]) return;
    if (!gTabDocumentVersions) gTabDocumentVersions = [NSMutableDictionary dictionary];
    gTabDocumentVersions[tid] = @((uint64_t)(NSDate.date.timeIntervalSince1970 * 1000000));
    MarkSharedContextsStaleForTab(tid, @"new_document");
    CrabWebWatcher *watcher = [CrabWebWatcher new];
    watcher.web = web;
    watcher.tabId = tid;
    gWebObservers[tid] = watcher;
    [web addObserver:watcher forKeyPath:@"loading" options:NSKeyValueObservingOptionNew context:&CrabWebKVO];
    [web addObserver:watcher forKeyPath:@"URL" options:NSKeyValueObservingOptionNew context:&CrabWebKVO];
    [web addObserver:watcher forKeyPath:@"title" options:NSKeyValueObservingOptionNew context:&CrabWebKVO];
}

static void CheckPendingNavigation(NSString *tabId) {
    if (!tabId.length || !gViews) return;
    WKWebView *web = gViews[tabId];
    if (!web) return;
    NSMutableDictionary *row = FindTabOwner(tabId)[@"tab"];
    NSString *previous = row[@"url"];
    NSString *address = web.URL.absoluteString;
    if (address.length && ![address isEqual:previous]) row[@"url"] = address;
    if (![row[@"renamed"] boolValue] && web.title.length && ![web.title isEqual:row[@"title"]]) {
        row[@"title"] = web.title;
        if (TabForId(tabId)) [gTable reloadData];
    }
    if ([gActiveTab isEqual:tabId]) {
        if (!gAddress.currentEditor || [gAddress.stringValue isEqual:previous]) UpdateAddress();
        UpdateWindowTitle();
    }
    NSString *pending = gPendingURLs[tabId];
    if (pending.length && !web.loading) {
        NSString *current = web.URL.absoluteString ?: @"";
        if (SamePageURL(current, pending)) {
            RecordHistoryVisit(current, web.title ?: @"");
            [gPendingURLs removeObjectForKey:tabId];
            [gTabErrors removeObjectForKey:tabId];
        } else {
            gTabErrors[tabId] = pending;
            [gPendingURLs removeObjectForKey:tabId];
        }
    }
    if ([gActiveTab isEqual:tabId]) {
        UpdateNavigationBanner();
        UpdateControlAvailability();
    }
    RefreshChatContextStrip();
}

static void UpdateNavigationBanner(void) {
    if (!gStatusBanner || !gStatusLabel) return;
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    NSString *errorURL = gActiveTab.length ? gTabErrors[gActiveTab] : nil;
    NSString *pending = gActiveTab.length ? gPendingURLs[gActiveTab] : nil;
    if (errorURL.length) {
        gStatusSpinner.hidden = YES;
        [gStatusSpinner stopAnimation:nil];
        gStatusIcon.hidden = NO;
        gStatusLabel.stringValue = [NSString stringWithFormat:@"Can't reach %@ — check the address and try again.", HostLabel(errorURL)];
    } else if (web.loading || pending.length) {
        gStatusIcon.hidden = YES;
        gStatusSpinner.hidden = NO;
        [gStatusSpinner startAnimation:nil];
        NSString *target = pending.length ? pending : (web.URL.absoluteString.length ? web.URL.absoluteString : @"page");
        gStatusLabel.stringValue = [NSString stringWithFormat:@"Loading %@…", HostLabel(target)];
    } else {
        gStatusSpinner.hidden = YES;
        [gStatusSpinner stopAnimation:nil];
        gStatusIcon.hidden = YES;
        gStatusBanner.hidden = YES;
        return;
    }
    gStatusBanner.hidden = NO;
    gStatusBanner.accessibilityLabel = gStatusLabel.stringValue;
}

static void UpdateSiteButton(void) {
    NSDictionary *notice = BNKRecentPermission(gActiveTab);
    if (notice == gRecentPermission) return;
    gRecentPermission = notice;
    BOOL allowed = [notice[@"decision"] isEqual:@"allowed"];
    NSString *kind = notice[@"permission_kind"];
    NSString *icon = [kind isEqual:@"geolocation"] ? @"location" : [kind isEqual:@"microphone"] ? @"mic" : @"camera";
    NSString *label = notice ? [NSString stringWithFormat:@"Site Permissions: %@ · %@", notice[@"detail"],
        [notice[@"remembered"] boolValue] ? @"Saved decision" : @"Once"] : @"Site Permissions";
    gSiteButton.image = SymbolImage(notice ? [icon stringByAppendingString:allowed ? @".fill" : @".slash"] : @"slider.horizontal.3",
        label, 13, NSFontWeightMedium, !notice ? NSColor.controlTextColor : allowed ? NSColor.systemGreenColor : NSColor.systemOrangeColor);
    gSiteButton.accessibilityLabel = gSiteButton.toolTip = label;
}

static void UpdateControlAvailability(void) {
    UpdateSiteButton();
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    BOOL hasTab = (gActiveTab.length > 0 && web != nil);
    if (gCloseButton) gCloseButton.enabled = hasTab;
    if (gBackButton) gBackButton.enabled = hasTab && web.canGoBack;
    if (gForwardButton) gForwardButton.enabled = hasTab && web.canGoForward;
    if (gReloadButton) gReloadButton.enabled = hasTab;
    if (gStopButton) gStopButton.enabled = hasTab && web.loading;
    if (gZoomOutButton) gZoomOutButton.enabled = hasTab && web.pageZoom > 0.26;
    if (gZoomInButton) gZoomInButton.enabled = hasTab && web.pageZoom < 3.99;
    if (gHandoffButton) gHandoffButton.enabled = hasTab && gProfileUUID.length > 0;
    if (gCookiesButton) gCookiesButton.enabled = hasTab;
    if (gLibraryButton) gLibraryButton.enabled = YES;
    UpdateBookmarkState();
}

static void UpdateProfilePopup(void) {
    if (!gProfilePopup || !gSpace) return;
    NSString *sid = gSpace[@"id"];
    for (NSUInteger i = 0; i < gSpaceChoices.count; i++) {
        if ([gSpaceChoices[i][@"id"] isEqual:sid]) {
            gSwitching = YES;
            [gProfilePopup selectItemAtIndex:(NSInteger)i];
            gSwitching = NO;
            break;
        }
    }
}

static void RebuildSpaceChoices(void) {
    if (!gSpaceChoices || !gProfiles) return;
    [gSpaceChoices removeAllObjects];
    for (NSDictionary *profile in gProfiles) {
        NSString *pname = ProfileDisplayName(profile);
        for (NSMutableDictionary *sm in (NSArray *)profile[@"spaces"]) {
            sm[@"profileName"] = pname;
            NSString *stitle = sm[@"title"] ?: @"";
            NSString *label = pname;
            if (stitle.length) label = pname.length ? [NSString stringWithFormat:@"%@ — %@", pname, stitle] : stitle;
            if (!label.length) label = @"Profile";
            sm[@"choiceLabel"] = label;
            [gSpaceChoices addObject:sm];
        }
    }
}

static void RebuildProfilePopup(void) {
    if (!gProfilePopup) return;
    gSwitching = YES;
    [gProfilePopup removeAllItems];
    for (NSDictionary *choice in gSpaceChoices) {
        [gProfilePopup addItemWithTitle:choice[@"choiceLabel"] ?: choice[@"title"] ?: @"Profile"];
    }
    [gProfilePopup.menu addItem:[NSMenuItem separatorItem]];
    NSArray *mgmt = @[@"New Space…", @"New Profile…", @"New Private Space…", @"Rename Space…", @"Rename Profile…", @"Delete Profile…"];
    for (NSInteger mi = 0; mi < (NSInteger)mgmt.count; mi++) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:mgmt[(NSUInteger)mi] action:nil keyEquivalent:@""];
        item.tag = 1001 + mi;
        [gProfilePopup.menu addItem:item];
    }
    gProfilePopup.menu.delegate = (id)gDelegate;
    gSwitching = NO;
    UpdateProfilePopup();
}

static NSMutableDictionary *ProfileForId(NSString *pid) {
    for (NSMutableDictionary *p in gProfiles) if ([p[@"id"] isEqual:pid]) return p;
    return nil;
}

static void CreatePaneView(NSString *pid) {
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
    gPaneViews[pid] = container;
    [gPaneHost addSubview:container];
}

static void BuildPaneHost(void) {
    if (!gPaneHost) return;
    for (NSView *view in gPaneHost.subviews.copy) [view removeFromSuperview];
    [gPaneViews removeAllObjects];
    NSMutableArray *pending = [NSMutableArray arrayWithObject:gLayout ?: @{}];
    while (pending.count) {
        NSDictionary *node = pending.lastObject;
        [pending removeLastObject];
        if (![node isKindOfClass:NSDictionary.class]) continue;
        if ([node[@"kind"] isEqual:@"pane"]) {
            NSString *pid = node[@"paneID"];
            if (pid.length) CreatePaneView(pid);
        } else if ([node[@"kind"] isEqual:@"split"]) {
            if (node[@"first"]) [pending addObject:node[@"first"]];
            if (node[@"second"]) [pending addObject:node[@"second"]];
        }
    }
    if (!gPaneItems.count && gActiveTab.length) {
        NSString *pid = gActivePane.length ? gActivePane : @"pn_main";
        gPaneItems[pid] = gActiveTab;
        if (!gPaneViews[pid]) {
            gLayout = @{@"kind": @"pane", @"paneID": pid};
            BuildPaneHost();
            return;
        }
        gActivePane = pid;
    }
    AttachPaneItems();
}

static NSDictionary *InsertSplit(NSDictionary *node, NSString *targetPane, NSString *newPane, BOOL rowSplit, NSInteger *counter) {
    if (![node isKindOfClass:NSDictionary.class]) return node;
    if ([node[@"kind"] isEqual:@"pane"]) {
        if ([node[@"paneID"] isEqual:targetPane]) {
            (*counter)++;
            NSString *splitId = [NSString stringWithFormat:@"sp_ui_%ld", (long)*counter];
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
    out[@"first"] = InsertSplit(node[@"first"], targetPane, newPane, rowSplit, counter);
    out[@"second"] = InsertSplit(node[@"second"], targetPane, newPane, rowSplit, counter);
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
    if (![sender.draggingPasteboard stringForType:CrabTabType].length) return NSDragOperationNone;
    NSPoint p = [self convertPoint:sender.draggingLocation fromView:nil];
    for (NSString *pid in gPaneViews) {
        NSView *view = gPaneViews[pid];
        BOOL inside = NSPointInRect(p, view.frame);
        view.layer.borderWidth = inside ? 2.0 : 0.0;
        view.layer.borderColor = NSColor.controlAccentColor.CGColor;
    }
    return NSDragOperationMove;
}
- (void)draggingExited:(nullable id<NSDraggingInfo>)sender {
    for (NSString *pid in gPaneViews) gPaneViews[pid].layer.borderWidth = 0.0;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    for (NSString *pid in gPaneViews) gPaneViews[pid].layer.borderWidth = 0.0;
    NSString *tid = [sender.draggingPasteboard stringForType:CrabTabType];
    if (!tid.length) return NO;
    NSPoint p = [self convertPoint:sender.draggingLocation fromView:nil];
    for (NSString *pid in gPaneViews) {
        NSView *view = gPaneViews[pid];
        if (NSPointInRect(p, view.frame)) {
            AssignTabToPane(pid, tid);
            return YES;
        }
    }
    return NO;
}
@end

@interface CrabTabRowView : NSTableRowView
@end
@implementation CrabTabRowView
- (BOOL)isEmphasized { return YES; }
- (void)drawSelectionInRect:(NSRect)dirtyRect {
    NSRect pill = NSInsetRect(self.bounds, 8.0, 2.0);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:6.0 yRadius:6.0];
    NSColor *fill = [NSColor.controlAccentColor blendedColorWithFraction:0.18 ofColor:NSColor.blackColor] ?: NSColor.controlAccentColor;
    [fill setFill];
    [path fill];
}
@end

@interface CrabTabCellView : NSTableCellView
@property (nonatomic, strong) NSTextField *coopBadge;
@end
@implementation CrabTabCellView
- (void)setBackgroundStyle:(NSBackgroundStyle)style {
    [super setBackgroundStyle:style];
    self.textField.textColor = (style == NSBackgroundStyleEmphasized) ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor;
    if (self.coopBadge && !self.coopBadge.hidden) {
        self.coopBadge.textColor = (style == NSBackgroundStyleEmphasized) ? NSColor.alternateSelectedControlTextColor : (self.coopBadge.tag == 1 ? NSColor.systemOrangeColor : NSColor.systemBlueColor);
    }
}
@end

@interface CrabUiDelegate : NSObject <NSWindowDelegate, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate>
- (void)back:(id)sender;
- (void)forward:(id)sender;
- (void)reload:(id)sender;
- (void)stop:(id)sender;
- (void)zoomOut:(id)sender;
- (void)zoomIn:(id)sender;
- (void)navigate:(id)sender;
- (void)newTab:(id)sender;
- (void)closeTab:(id)sender;
- (void)renameTab:(id)sender;
- (void)togglePinTab:(id)sender;
- (void)toggleBookmark:(id)sender;
- (void)openLibraryKind:(NSString *)kind;
- (void)libraryOpenSelected:(id)sender;
- (void)libraryRemoveSelected:(id)sender;
- (void)libraryCancelSelected:(id)sender;
- (void)libraryClearHistory:(id)sender;
- (void)libraryKindChanged:(id)sender;
- (void)librarySearchChanged:(id)sender;
- (void)showFind:(id)sender;
- (void)chatSend:(id)sender;
- (void)changeRecipient:(id)sender;
- (void)toggleSaveConversation:(id)sender;
- (void)showPageThread:(id)sender;
- (void)closePageThread:(id)sender;
- (void)followUp:(id)sender;
- (void)shareTabWithAgent:(id)sender;
- (void)takeOverTab:(id)sender;
- (void)stopSharingTab:(id)sender;
- (void)handbackTabWithNote:(id)sender;
- (void)togglePauseAgentShares:(id)sender;
- (void)showCancelTurnMenu:(id)sender;
- (void)cancelTurnFromMenu:(id)sender;
- (void)sharePagePicker:(id)sender;
- (void)shareTabToActiveChat:(id)sender;
- (void)shareActivePageWithChat:(id)sender;
- (void)removeSharedContext:(id)sender;
- (void)findNext:(id)sender;
- (void)findPrevious:(id)sender;
- (void)closeFind:(id)sender;
- (void)handoff:(id)sender;
- (void)showCookies:(id)sender;
- (void)showLibrary:(id)sender;
- (void)showWork:(id)sender;
- (void)workApprove:(id)sender;
- (void)workChanges:(id)sender;
- (void)workDiscard:(id)sender;
- (void)workDone:(id)sender;
- (void)workCheckResult:(id)sender;
- (void)runWorkCheck:(id)sender;
- (void)closeObservation:(id)sender;
- (void)showAgents:(id)sender;
- (void)showSetup:(id)sender;
- (void)changeAgent:(id)sender;
- (void)reviewAgent:(id)sender;
- (void)pauseAgents:(id)sender;
- (void)endAgents:(id)sender;
- (void)showSettings:(id)sender;
- (void)settingsSave:(id)sender;
- (void)settingsCancel:(id)sender;
- (void)settingsChooseDownload:(id)sender;
- (void)showHistory:(id)sender;
- (void)showBookmarks:(id)sender;
- (void)showDownloads:(id)sender;
- (void)showSaved:(id)sender;
- (void)openSavedConversation:(NSDictionary *)thread;
- (void)splitRight:(id)sender;
- (void)splitDown:(id)sender;
- (void)profileChanged:(id)sender;
- (void)handleProfileMenuTag:(NSInteger)tag;
- (void)closeWindow:(id)sender;
@end

// Agent Mode shares only display-safe decisions across the process boundary.
// The caller, RPC id, arguments and action stay in the process that parked them.
static NSPanel *gAgentPanel;
static NSButton *gAgentButton, *gAgentPause, *gAgentEnd, *gReviewButton;
static NSPopUpButton *gAgentPicker;
static NSTextField *gAgentSummary, *gAgentGrant, *gReviewSummary;
static NSTextView *gAgentFeed;
static NSAlert *gApprovalSheet;
static NSTextField *gApprovalTimer;
static NSSet *gCatalogueNames;
static NSString *gVisibleRequest, *gActivitySignature;
static NSMenuItem *gPauseMenu, *gEndMenu, *gReviewMenu;

static NSString *AgentApprovalPath(void) {
    return [gSupportPath stringByAppendingPathComponent:@"agent-approvals.json"];
}

static NSString *RequestKey(NSDictionary *row) {
    return [NSString stringWithFormat:@"%@/%@", ConversationString(row, @"sessionID"), ConversationNumber(row[@"request"], @"id")];
}

static NSArray *LiveApprovalRows(NSArray *sessions) {
    NSDictionary *queue = ReadJSONFile(AgentApprovalPath());
    if (![queue[@"requests"] isKindOfClass:NSArray.class]) return @[];
    NSSet *live = [NSSet setWithArray:[sessions valueForKey:@"id"]];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSMutableArray *rows = [NSMutableArray array];
    for (id row in queue[@"requests"]) {
        if (![live containsObject:ConversationString(row, @"sessionID")] || ConversationString(row, @"decision").length) continue;
        NSDictionary *request = row[@"request"];
        if (ConversationNumber(request, @"expiresAt").doubleValue <= now) continue;
        if (![gCatalogueNames containsObject:ConversationString(request, @"tool")]) continue;
        [rows addObject:row];
        if (rows.count == 32) break;
    }
    return rows;
}

static BOOL DecideApproval(NSString *key, NSString *decision) {
    NSString *path = AgentApprovalPath();
    return BNKWithStoreLock(path, ^BOOL{
        NSDictionary *queue = ReadJSONFile(path);
        if (![queue[@"requests"] isKindOfClass:NSArray.class]) return NO;
        NSMutableArray *rows = [queue[@"requests"] mutableCopy];
        for (NSUInteger i = 0; i < rows.count; i++) {
            if (![rows[i] isKindOfClass:NSDictionary.class] || ![RequestKey(rows[i]) isEqual:key]) continue;
            NSMutableDictionary *row = [rows[i] mutableCopy];
            if (ConversationString(row, @"decision").length || ConversationNumber(row[@"request"], @"expiresAt").doubleValue <= NSDate.date.timeIntervalSince1970) return NO;
            row[@"decision"] = decision;
            rows[i] = row;
            return WritePrivateJSON(path, @{@"requests":rows});
        }
        return NO;
    });
}

static void RegisterAgentWindow(BOOL active) {
    if (!gSupportPath.length) return;
    BOOL ok = UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        if (!active && ConversationNumber(root, @"uiPID").intValue != getpid()) return NO;
        if (ConversationNumber(root, @"uiPID").intValue != (active ? getpid() : 0)) {
            root[@"controlRevision"] = @(ConversationNumber(root, @"controlRevision").unsignedLongLongValue + 1);
        }
        root[@"uiPID"] = @(active ? getpid() : 0);
        if (!active) [shares removeAllObjects];
        return YES;
    });
    if (active && !ok) ShowError(@"Agent controls are unavailable. Check the browser’s support folder and reopen the browser.");
}

static BOOL SetAgentControl(BOOL pause, BOOL end) {
    return UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        if (!end && [root[@"agentsPaused"] boolValue] == pause) return YES;
        root[@"agentsPaused"] = (pause && !end) ? @YES : @NO;
        root[@"controlRevision"] = @(ConversationNumber(root, @"controlRevision").unsignedLongLongValue + 1);
        root[@"activitySince"] = @(NSDate.date.timeIntervalSince1970);
        if (end) {
            root[@"agentEpoch"] = @(ConversationNumber(root, @"agentEpoch").unsignedLongLongValue + 1);
            [shares removeAllObjects];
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

static NSAlert *gPageConsent;
static NSPopUpButton *gRecipientMenu;
static NSButton *gConsentSend;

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

static void PageRequestsChanged(void) {
    gChatRaw = nil;
    RefreshChatPane();
    RefreshChatContextStrip();
    if (gPageThreadPanel.visible) {
        MarkAnsweredTurnsSeenForTab(gPageThreadTabId);
        RefreshPageThreadPanel();
    }
    [gTable reloadData];
}

#import "agent_setup.h"

// The same recipient, editor, tab and document have to survive both the
// asynchronous WebKit read and the person's review of the exact snapshot.
static BOOL CaptureCurrent(NSDictionary *context, WKWebView *web, NSUInteger intent) {
    NSString *tid = context[@"tabId"];
    return gCaptureIntent == intent && [tid isEqual:gActiveTab] && web == gViews[tid] && !web.loading &&
        [context[@"documentVersion"] isEqual:gTabDocumentVersions[tid] ?: @0] &&
        [context[@"url"] isEqual:web.URL.absoluteString ?: @""];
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
    for (NSString *qid in gPrivateQuestions.allKeys) {
        NSDictionary *event = gPrivateQuestions[qid];
        if (![live containsObject:event[@"sessionID"]] || [gCooperation[@"agentsPaused"] boolValue] ||
            [event[@"expiresAt"] doubleValue] <= NSDate.date.timeIntervalSince1970) {
            [gPrivateQuestions removeObjectForKey:qid];
            gChatRaw = nil;
        }
    }
}

static BOOL EnqueueTurn(NSDictionary *turn, BOOL private) {
    NSDictionary *ctx = turn[@"context"];
    NSString *tab = ctx[@"tabId"];
    NSString *page = [@"ps_" stringByAppendingString:tab];
    NSMutableDictionary *root = private ? nil : LoadPageSessionsRoot();
    if (!private && !root) return NO;
    NSMutableArray *sessions = [root[@"sessions"] mutableCopy];
    NSUInteger index = NSNotFound;
    for (NSUInteger i = 0; i < sessions.count; i++) if ([sessions[i][@"id"] isEqual:page]) { index = i; break; }
    NSDictionary *existing = private ? gPrivatePageSessions[page] : index == NSNotFound ? nil : sessions[index];
    NSMutableDictionary *session = [existing mutableCopy] ?: [@{@"id":page, @"tabId":tab,
        @"profileId":gSpace[@"profileId"] ?: @"", @"isPrivate":private ? @YES : @NO,
        @"sharedContexts":SharedContextsForSession(page, private)} mutableCopy];
    if (![session[@"profileId"] isEqual:gSpace[@"profileId"]]) return NO;
    NSMutableArray *turns = [session[@"turns"] mutableCopy] ?: [NSMutableArray array];
    if (turn[@"revisionOf"]) {
        NSDictionary *latest = LatestAnswer(turns);
        if (![latest[@"id"] isEqual:turn[@"revisionOf"]] || ![latest[@"recipientSessionID"] isEqual:turn[@"recipientSessionID"]]) return NO;
    }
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
        AppendChatLine(@{@"role":@"person", @"text":turn[@"question"], @"turn_id":turn[@"id"], @"page_session_id":page});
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

static void ReviewPageRequest(NSString *question, NSString *recipient, NSDictionary *revision, NSDictionary *ctx, WKWebView *web, NSUInteger intent) {
    if (!CaptureCurrent(ctx, web, intent) || gWindow.attachedSheet || gPageConsent) return;
    BOOL private = ActiveProfileIncognito();
    NSString *tab = ctx[@"tabId"];
    NSString *page = [@"ps_" stringByAppendingString:tab];
    NSArray *attachments = SendableContexts(page, private);
    NSArray *recipients = PersonRecipients();
    if (!recipients.count || (recipient.length && !PersonRecipient(recipient))) {
        ShowError(@"Connect an agent with questions enabled in Agent → Connect an Agent. Your draft is still here.");
        return;
    }
    NSAlert *sheet = [NSAlert new];
    sheet.messageText = private ? @"Send a private excerpt?" : @"Send this page excerpt?";
    sheet.informativeText = private ?
        @"Only the chosen agent receives this question and excerpt. This browser keeps the thread in memory, but the agent may save it." :
        @"Review the question and the page content below. The chosen agent can reply for five minutes. It won’t gain control of this tab.";
    gConsentSend = [sheet addButtonWithTitle:@"Send Request"];
    gConsentSend.enabled = NO;
    gConsentSend.keyEquivalent = @"\r";
    gConsentSend.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sheet addButtonWithTitle:@"Cancel"].keyEquivalent = @"\e";
    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 440, 247)];
    gRecipientMenu = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 217, 440, 28) pullsDown:NO];
    gRecipientMenu.accessibilityLabel = @"Recipient for this page request";
    [gRecipientMenu addItemWithTitle:@"Choose a connected agent…"];
    for (NSDictionary *row in recipients) {
        NSString *sid = row[@"id"];
        NSString *line = [NSString stringWithFormat:@"%@ · %@", AgentName(row), sid];
        [gRecipientMenu addItemWithTitle:line];
        gRecipientMenu.lastItem.representedObject = sid;
        gRecipientMenu.lastItem.toolTip = line;
        if ([sid isEqual:recipient]) {
            [gRecipientMenu selectItem:gRecipientMenu.lastItem];
            gConsentSend.enabled = YES;
        }
    }
    gRecipientMenu.enabled = !recipient.length;
    gRecipientMenu.target = gDelegate;
    gRecipientMenu.action = @selector(changeRecipient:);
    [accessory addSubview:gRecipientMenu];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 440, 207)];
    scroll.borderType = NSBezelBorder;
    scroll.hasVerticalScroller = YES;
    NSTextView *text = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 422, 205)];
    text.editable = NO;
    text.verticallyResizable = YES;
    text.textContainer.widthTracksTextView = YES;
    text.autoresizingMask = NSViewWidthSizable;
    text.textContainerInset = NSMakeSize(7, 8);
    text.accessibilityLabel = @"Question and exact excerpts to send";
    NSMutableAttributedString *content = [NSMutableAttributedString new];
    AppendChatBlock(content, @"Your question", question, NSColor.controlAccentColor);
    if (revision[@"targetQuote"]) AppendChatBlock(content, @"Replace this passage", revision[@"targetQuote"], NSColor.secondaryLabelColor);
    NSString *label = revision ? @"Original excerpt" : ConversationString(ctx, @"selectedText").length ? @"Your selection" : @"This page";
    AppendChatBlock(content, label, [NSString stringWithFormat:@"%@\n%@\n\n%@", ctx[@"title"], ctx[@"url"], ctx[@"text"]], NSColor.secondaryLabelColor);
    for (NSDictionary *source in attachments) {
        AppendChatBlock(content, @"Attached page", [NSString stringWithFormat:@"%@\n%@\n\n%@", source[@"title"], source[@"url"], source[@"text"]], NSColor.secondaryLabelColor);
    }
    [text.textStorage setAttributedString:content];
    text.selectedRange = NSMakeRange(0, 0);
    scroll.documentView = text;
    [scroll.contentView scrollToPoint:NSZeroPoint];
    [accessory addSubview:scroll];
    sheet.accessoryView = accessory;
    gPageConsent = sheet;
    sheet.window.initialFirstResponder = recipient.length ? gConsentSend : gRecipientMenu;
    [sheet beginSheetModalForWindow:gWindow completionHandler:^(NSModalResponse response) {
        NSString *sid = gRecipientMenu.selectedItem.representedObject;
        gPageConsent = nil;
        gConsentSend = nil;
        gRecipientMenu = nil;
        if (response != NSAlertFirstButtonReturn) return;
        if (!CaptureCurrent(ctx, web, intent) || !PersonRecipient(sid) || ![SendableContexts(page, private) isEqual:attachments]) {
            ShowError(@"The page, recipient or attachments changed. Review the request again. Nothing was sent.");
            return;
        }
        NSNumber *now = @(NSDate.date.timeIntervalSince1970);
        NSString *tid = [(private ? @"pt_private_" : @"pt_") stringByAppendingString:NSUUID.UUID.UUIDString];
        NSMutableDictionary *turn = [@{@"id":tid, @"context":ctx, @"question":question, @"recipientSessionID":sid,
            @"recipientName":AgentName(PersonRecipient(sid)), @"sharedContexts":attachments, @"state":@"pending",
            @"answerMode":@"full_answer", @"createdAt":now, @"updatedAt":now, @"answer":@"", @"sourceQuotes":@[]} mutableCopy];
        if (revision) [turn addEntriesFromDictionary:revision];
        if (!EnqueueTurn(turn, private)) {
            ShowError(@"The request couldn’t be saved. Review the thread before trying again. Your draft is still here.");
            return;
        }
        if (!revision && !recipient.length) ClearSentDraft(tab);
        if (!revision && recipient.length) gSetupPanel.question.stringValue = @"";
        PageRequestsChanged();
    }];
}

static void PreparePageRequest(NSString *question, NSString *recipient, NSDictionary *revision) {
    if (gPageConsent || gWindow.attachedSheet) return;
    if ([question lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 8000) { ShowError(@"Shorten the question to 8,000 bytes or less."); return; }
    if (!PersonRecipients().count) {
        ShowError(@"Connect an agent with questions enabled in Agent → Connect an Agent. Your draft is still here.");
        return;
    }
    NSString *tab = gActiveTab;
    WKWebView *web = gViews[tab];
    if (!web || web.loading) { ShowError(@"Wait for the page to finish loading, then send the question again."); return; }
    NSUInteger intent = ++gCaptureIntent;
    BOOL setup = recipient.length && !revision;
    if (setup) { gSetupPanel.reading = intent; [gSetupPanel refresh]; }
    NSDictionary *context = @{@"tabId":tab, @"documentVersion":gTabDocumentVersions[tab] ?: @0,
        @"url":web.URL.absoluteString ?: @"", @"title":web.title ?: @"", @"selectedText":@""};
    NSString *capture = @"(() => { const selected = document.activeElement?.matches('input,textarea') ? '' : (window.getSelection()?.toString() || '');"
        "return {selected: !!selected, text: (selected || document.body?.innerText || '').slice(0,16001)}; })()";
    [web evaluateJavaScript:capture inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id value, NSError *error) {
        if (setup) {
            if (gSetupPanel.reading != intent || !gSetupPanel.visible) return;
            gSetupPanel.reading = 0;
            if (!CaptureCurrent(context, web, intent) || ExistingConversation() || !PersonRecipient(recipient)) return;
            [gSetupPanel orderOut:nil];
            [gWindow makeKeyAndOrderFront:nil];
        }
        if (!CaptureCurrent(context, web, intent)) return;
        if (error || ![value isKindOfClass:NSDictionary.class] || ![value[@"text"] isKindOfClass:NSString.class]) { ShowError(@"Couldn’t read this page. Your question was not sent."); return; }
        NSMutableDictionary *ctx = [context mutableCopy];
        ctx[@"text"] = Excerpt(value[@"text"], 16000);
        if (setup && ![ctx[@"text"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
            ShowError(@"This page has no readable text. Open a page with text and review the excerpt again.");
            return;
        }
        if ([value[@"selected"] boolValue]) ctx[@"selectedText"] = ctx[@"text"];
        ReviewPageRequest(question, recipient, revision, ctx, web, intent);
    }];
}

static NSString *GrantLine(NSDictionary *session) {
    if (![session[@"grants"] isKindOfClass:NSArray.class]) return @"";
    NSMutableArray *safe = [NSMutableArray array];
    for (id grant in session[@"grants"]) if ([grant isKindOfClass:NSString.class]) [safe addObject:grant];
    return [safe componentsJoinedByString:@", "];
}

static void UpdateAgentGrant(void) {
    NSDictionary *row = gAgentPicker.selectedItem.representedObject;
    NSString *grant = GrantLine(row);
    gAgentGrant.stringValue = grant.length ? grant : @"Connect an MCP client to see its permissions.";
    gAgentGrant.toolTip = grant;
    gAgentGrant.accessibilityLabel = gAgentGrant.stringValue;
}

// Read a bounded tail only while the panel is open. Construct the three
// columns from a timestamp and two allowlists. Never render the raw line.
static void RefreshAgentFeed(BOOL paused) {
    if (!gAgentPanel.visible) return;
    NSString *path = [gSupportPath stringByAppendingPathComponent:@"audit.jsonl"];
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    NSTimeInterval since = ConversationNumber(gCooperation, @"activitySince").doubleValue;
    NSTimeInterval earliest = DBL_MAX;
    for (NSDictionary *session in gAgentRows) earliest = MIN(earliest, ConversationNumber(session, @"connectedAt").doubleValue);
    since = MAX(since, earliest);
    NSString *sig = [NSString stringWithFormat:@"%llu/%@/%.6f/%d", attrs.fileSize, attrs.fileModificationDate, since, paused];
    if ([sig isEqual:gActivitySignature]) return;
    gActivitySignature = sig;
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    if (gAgentRows.count && !paused && attrs.fileSize) {
        NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:[NSURL fileURLWithPath:path] error:nil];
        unsigned long long offset = attrs.fileSize > 131072 ? attrs.fileSize - 131072 : 0;
        NSData *data = [file seekToOffset:offset error:nil] ? [file readDataUpToLength:131072 error:nil] : nil;
        [file closeAndReturnError:nil];
        NSString *raw = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        NSArray *lines = [raw componentsSeparatedByString:@"\n"];
        NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
        iso.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
        NSDateFormatter *time = [NSDateFormatter new];
        time.dateFormat = @"HH:mm:ss";
        NSDictionary *colors = @{@"allowed":NSColor.systemGreenColor, @"denied":NSColor.systemOrangeColor,
                                 @"failed":NSColor.systemRedColor, @"requested":NSColor.systemBlueColor};
        NSUInteger shown = 0;
        for (NSString *line in lines.reverseObjectEnumerator) {
            if (!line.length || line.length > 8192) continue;
            NSDictionary *row = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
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
    if (!text.length) {
        NSString *empty = paused ? @"Activity is paused." : gAgentRows.count ? @"Connected. No calls yet." : @"Activity will appear when an agent connects.";
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:empty attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13], NSForegroundColorAttributeName:NSColor.secondaryLabelColor}]];
    }
    [gAgentFeed.textStorage setAttributedString:text];
    gAgentFeed.accessibilityLabel = @"Recent activity, newest first";
    [gAgentFeed scrollRangeToVisible:NSMakeRange(0, 0)];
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
    for (NSUInteger i = 0; i < sessions.count; i++) {
        NSDictionary *s = sessions[i];
        NSMutableArray *turns = [s[@"turns"] mutableCopy];
        BOOL dirty = NO;
        for (NSUInteger j = 0; j < turns.count; j++) {
            ObserveSetupReply(turns[j]);
            if (!WaitingTurn(turns[j])) continue;
            NSTimeInterval deadline = ConversationNumber(turns[j], @"createdAt").doubleValue + 300;
            BOOL connected = [live containsObject:ConversationString(turns[j], @"recipientSessionID")];
            if (connected && deadline > now) { next = MIN(next, deadline); continue; }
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
    gNextPageExpiry = [NSDate dateWithTimeIntervalSince1970:next];
    if (persist) {
        root[@"sessions"] = [sessions subarrayWithRange:NSMakeRange(0, diskCount)];
        if (!SavePageSessionsRoot(root)) { gNextPageExpiry = nil; return; }
    }
    if (changed) {
        for (NSUInteger i = 0; i < diskCount; i++) {
            NSString *tab = ConversationString(sessions[i], @"tabId");
            if (tab.length) ScheduleSavedConversationSync(tab);
        }
        PageRequestsChanged();
    }
}

static void RefreshAgentMode(void) {
    if (!gAgentButton) return;
    NSArray *sessions = LiveAgentSessions(YES);
    BOOL paused = [gCooperation[@"agentsPaused"] boolValue];
    BOOL changed = ![gAgentRows isEqual:sessions];
    gAgentRows = sessions;
    if (changed && gWorkSwitcher.selectedSegment == 1) UpdateSideWork();
    if (gPrivateQuestions.count) ExpirePrivatePrompts([NSSet setWithArray:[sessions valueForKey:@"id"]]);
    RefreshPageRequests(changed);
    if (gSetupPanel.visible) [gSetupPanel refresh];
    if (gPageConsent && gRecipientMenu.selectedItem.representedObject) gConsentSend.enabled = PersonRecipient(gRecipientMenu.selectedItem.representedObject) != nil;
    gApprovalRows = paused ? @[] : LiveApprovalRows(sessions);
    NSUInteger n = sessions.count, pending = gApprovalRows.count;
    NSUInteger httpPort = LoopbackHTTPPort();
    NSString *count = [NSString stringWithFormat:@"%lu connected", (unsigned long)n];
    NSString *identity = n ? AgentName(sessions.firstObject) : @"Agent";
    NSString *status = paused ? @"Agents paused" : n ? [NSString stringWithFormat:@"%@ · %@", TruncateText(identity, 17), count] : @"No agent connected";
    if (httpPort) status = [NSString stringWithFormat:@"HTTP :%lu · %@", (unsigned long)httpPort, count];
    NSString *title = pending ? [NSString stringWithFormat:@"Review %lu request%@", (unsigned long)pending, pending == 1 ? @"" : @"s"] : status;
    if (![gAgentButton.title isEqual:title] || changed) {
        gAgentButton.title = title;
        gAgentButton.image = SymbolImage(pending ? @"hand.raised.fill" : paused ? @"pause.circle.fill" : n ? @"person.2.fill" : @"person.2", @"Agent sessions", 14, NSFontWeightMedium, pending ? NSColor.systemOrangeColor : paused ? NSColor.systemYellowColor : n ? NSColor.systemGreenColor : NSColor.secondaryLabelColor);
        gAgentButton.accessibilityLabel = [@"Agent sessions: " stringByAppendingString:title];
        gAgentButton.toolTip = httpPort ? [NSString stringWithFormat:@"Local MCP on 127.0.0.1:%lu\n%@. Open Agent Sessions to pause or end access.", (unsigned long)httpPort, count] :
            n ? [NSString stringWithFormat:@"%@\n%@", status, GrantLine(sessions.firstObject)] : @"Agent sessions and recent activity";
    }
    if (!gChatPendingPrompt.length) gChatStatus.stringValue = status;
    NSString *badge = pending ? @(pending).stringValue : nil;
    if (![NSApp.dockTile.badgeLabel isEqual:badge] && (badge || NSApp.dockTile.badgeLabel)) NSApp.dockTile.badgeLabel = badge;
    gPauseMenu.title = paused ? @"Resume Agents" : @"Pause Agents";
    BOOL launched = [NSFileManager.defaultManager fileExistsAtPath:[gSupportPath stringByAppendingPathComponent:@"blood-agent.json"]] ||
        [NSFileManager.defaultManager fileExistsAtPath:[gSupportPath stringByAppendingPathComponent:@"tcp.json"]];
    gPauseMenu.enabled = paused || n > 0 || launched || httpPort > 0;
    gEndMenu.enabled = gPauseMenu.enabled;
    gReviewMenu.enabled = pending > 0;
    if (gAgentPanel) {
        gAgentSummary.stringValue = paused ? @"Agent access is paused" : n ? [NSString stringWithFormat:@"%@ · this Mac", count] : @"No agent connected";
        if (httpPort) gAgentSummary.stringValue = [NSString stringWithFormat:@"Local HTTP :%lu · %@", (unsigned long)httpPort, count];
        gAgentPause.title = gPauseMenu.title;
        gAgentPause.enabled = gPauseMenu.enabled;
        gAgentEnd.enabled = gEndMenu.enabled;
        if (changed || gAgentPicker.numberOfItems != (NSInteger)MAX(1, n)) {
            NSString *selected = ConversationString(gAgentPicker.selectedItem.representedObject, @"id");
            [gAgentPicker removeAllItems];
            if (!n) [gAgentPicker addItemWithTitle:@"No active sessions"];
            for (NSDictionary *row in gAgentRows) {
                NSString *sid = ConversationString(row, @"id");
                NSString *mode = [row[@"readOnly"] boolValue] ? @"Read only" : @"Own tabs";
                NSString *line = [NSString stringWithFormat:@"%@ · %@ · %@   %@", AgentName(row), mode, ConversationString(row, @"transport").uppercaseString, sid];
                [gAgentPicker addItemWithTitle:line];
                gAgentPicker.lastItem.representedObject = row;
                gAgentPicker.lastItem.toolTip = line;
                if ([sid isEqual:selected]) [gAgentPicker selectItem:gAgentPicker.lastItem];
            }
            gAgentPicker.enabled = n > 0;
            UpdateAgentGrant();
        }
        gReviewButton.enabled = pending > 0;
        gReviewSummary.stringValue = pending ? [NSString stringWithFormat:@"%lu waiting for your decision", (unsigned long)pending] : @"No requests waiting";
        gReviewSummary.textColor = pending ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
        RefreshAgentFeed(paused);
    }
    if (gApprovalSheet) {
        NSDictionary *match = nil;
        for (NSDictionary *row in gApprovalRows) if ([RequestKey(row) isEqual:gVisibleRequest]) { match = row; break; }
        NSTimeInterval left = ConversationNumber(match[@"request"], @"expiresAt").doubleValue - NSDate.date.timeIntervalSince1970;
        if (!match || left <= 0) {
            [gApprovalSheet.window.sheetParent endSheet:gApprovalSheet.window returnCode:NSModalResponseAbort];
        } else {
            gApprovalTimer.stringValue = [NSString stringWithFormat:@"Expires in %ld seconds", (long)ceil(left)];
        }
    }
}

static void ShowNextApproval(void) {
    RefreshAgentMode();
    if (!gApprovalRows.count || gApprovalSheet || gWindow.attachedSheet) return;
    NSDictionary *row = gApprovalRows.firstObject;
    NSDictionary *req = row[@"request"];
    NSString *tool = ConversationString(req, @"tool");
    NSString *origin = ConversationString(req, @"origin");
    NSString *title = SingleLineLabel(ConversationString(req, @"title"), 150);
    NSString *reason = ConversationString(req, @"reason");
    NSString *sid = ConversationString(row, @"sessionID");
    NSString *name = @"Agent";
    for (NSDictionary *s in gAgentRows) if ([s[@"id"] isEqual:sid]) name = AgentName(s);
    BOOL sensitive = [ConversationString(req, @"capability") isEqual:@"act:page"];
    BOOL remember = origin.length && !sensitive;
    NSString *key = RequestKey(row);
    NSDictionary *verbs = @{@"click":@"Click on the page", @"click_at":@"Click on the page", @"fill":@"Fill a field", @"set_field":@"Change a field", @"type_text":@"Type into the page", @"navigate":@"Open a page", @"open_tab":@"Open a new tab", @"open_split":@"Open a split view"};
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = [NSString stringWithFormat:@"Allow %@ to %@?", TruncateText(name, 40), [(verbs[tool] ?: [tool stringByReplacingOccurrencesOfString:@"_" withString:@" "]) lowercaseString]];
    NSString *why = sensitive ? @"This site is sensitive. Every action here needs your approval." : [origin isEqual:@"file://"] ? @"The agent wants to open a local file. A session approval covers local files until this agent disconnects." : reason;
    NSString *place = origin.length ? origin : @"No verified origin";
    alert.informativeText = [NSString stringWithFormat:@"%@\n%@\n\n%@\n\nTool: %@\nSession: %@", place, title.length ? title : @"Untitled page", why, tool, sid];
    NSButton *once = [alert addButtonWithTitle:@"Allow Once"];
    once.keyEquivalent = @"\r";
    if (remember) [alert addButtonWithTitle:@"Allow for This Session"];
    NSButton *deny = [alert addButtonWithTitle:@"Deny"];
    deny.keyEquivalent = @"\e";
    gApprovalTimer = [NSTextField labelWithString:@"Waiting for a decision"];
    gApprovalTimer.frame = NSMakeRect(0, 5, 192, 20);
    gApprovalTimer.textColor = NSColor.secondaryLabelColor;
    gApprovalTimer.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 316, 30)];
    [accessory addSubview:gApprovalTimer];
    NSButton *pause = [NSButton buttonWithTitle:@"Pause Agents" target:gDelegate action:@selector(pauseAgents:)];
    pause.frame = NSMakeRect(193, 0, 123, 30);
    [accessory addSubview:pause];
    alert.accessoryView = accessory;
    gVisibleRequest = key;
    gApprovalSheet = alert;
    [gAgentPanel orderOut:nil];
    [gWindow makeKeyAndOrderFront:nil];
    [alert beginSheetModalForWindow:gWindow completionHandler:^(NSModalResponse response) {
        gApprovalSheet = nil;
        gVisibleRequest = nil;
        gApprovalTimer = nil;
        if (response == NSModalResponseAbort) return;
        NSString *answer = response == NSAlertFirstButtonReturn ? @"allow_once" : (remember && response == NSAlertSecondButtonReturn) ? @"allow_session" : @"deny";
        if (!DecideApproval(key, answer)) {
            ShowError(@"This request expired, changed, or could not be saved. No approval was sent.");
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ ShowNextApproval(); });
    }];
    RefreshAgentMode();
}

static NSTextField *PanelLabel(NSView *parent, NSString *text, CGFloat size, NSFontWeight weight) {
    NSTextField *label = [NSTextField labelWithString:text];
    label.font = [NSFont systemFontOfSize:size weight:weight];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    [parent addSubview:label];
    return label;
}

static void OpenAgentPanel(void) {
    if (!gAgentPanel) {
        gAgentPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 520, 540) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
        gAgentPanel.title = @"Agent Sessions";
        gAgentPanel.minSize = NSMakeSize(480, 400);
        gAgentPanel.releasedWhenClosed = NO;
        NSView *view = gAgentPanel.contentView;
        gAgentSummary = PanelLabel(view, @"", 17, NSFontWeightSemibold);
        NSButton *setup = [NSButton buttonWithTitle:@"Connect an Agent…" target:gDelegate action:@selector(showSetup:)];
        setup.translatesAutoresizingMaskIntoConstraints = NO;
        [view addSubview:setup];
        gAgentGrant = PanelLabel(view, @"", 12, NSFontWeightRegular);
        gAgentGrant.textColor = NSColor.secondaryLabelColor;
        gReviewSummary = PanelLabel(view, @"", 13, NSFontWeightMedium);
        NSTextField *activity = PanelLabel(view, @"Recent activity", 14, NSFontWeightSemibold);
        gAgentPicker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        gAgentPicker.target = gDelegate;
        gAgentPicker.action = @selector(changeAgent:);
        gAgentPicker.accessibilityLabel = @"Connected agent and session identifier";
        gReviewButton = [NSButton buttonWithTitle:@"Review…" target:gDelegate action:@selector(reviewAgent:)];
        gAgentPause = [NSButton buttonWithTitle:@"Pause Agents" target:gDelegate action:@selector(pauseAgents:)];
        gAgentEnd = [NSButton buttonWithTitle:@"End Sessions…" target:gDelegate action:@selector(endAgents:)];
        gAgentEnd.hasDestructiveAction = YES;
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.borderType = NSBezelBorder;
        gAgentFeed = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 470, 280)];
        gAgentFeed.textContainerInset = NSMakeSize(8, 8);
        gAgentFeed.editable = NO;
        gAgentFeed.selectable = YES;
        gAgentFeed.verticallyResizable = YES;
        gAgentFeed.autoresizingMask = NSViewWidthSizable;
        gAgentFeed.textContainer.widthTracksTextView = YES;
        scroll.documentView = gAgentFeed;
        for (NSView *v in @[gAgentPicker, gReviewButton, gAgentPause, gAgentEnd, scroll]) {
            v.translatesAutoresizingMaskIntoConstraints = NO;
            [view addSubview:v];
        }
        for (NSView *v in @[gAgentPicker, gAgentGrant, scroll]) {
            [v.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:20].active = YES;
            [v.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-20].active = YES;
        }
        [NSLayoutConstraint activateConstraints:@[
            [gAgentSummary.topAnchor constraintEqualToAnchor:view.topAnchor constant:18],
            [gAgentSummary.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:20],
            [setup.centerYAnchor constraintEqualToAnchor:gAgentSummary.centerYAnchor],
            [setup.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-20],
            [gAgentSummary.trailingAnchor constraintLessThanOrEqualToAnchor:setup.leadingAnchor constant:-8],
            [gAgentPicker.topAnchor constraintEqualToAnchor:gAgentSummary.bottomAnchor constant:12],
            [gAgentGrant.topAnchor constraintEqualToAnchor:gAgentPicker.bottomAnchor constant:5],
            [gReviewButton.topAnchor constraintEqualToAnchor:gAgentGrant.bottomAnchor constant:14],
            [gReviewButton.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [gReviewSummary.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [gReviewSummary.centerYAnchor constraintEqualToAnchor:gReviewButton.centerYAnchor],
            [activity.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [activity.topAnchor constraintEqualToAnchor:gReviewButton.bottomAnchor constant:18],
            [scroll.topAnchor constraintEqualToAnchor:activity.bottomAnchor constant:10],
            [scroll.bottomAnchor constraintEqualToAnchor:gAgentPause.topAnchor constant:-18],
            [gAgentPause.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [gAgentPause.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:-18],
            [gAgentEnd.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [gAgentEnd.centerYAnchor constraintEqualToAnchor:gAgentPause.centerYAnchor]
        ]];
        [gAgentPanel center];
    }
    [gAgentPanel makeKeyAndOrderFront:nil];
    RefreshAgentMode();
}

@implementation CrabUiDelegate
- (void)showSetup:(id)sender {
    [gAgentPanel orderOut:nil];
    if (!gSetupPanel) gSetupPanel = [CrabAgentSetup new];
    [gSetupPanel refresh];
    [gSetupPanel makeKeyAndOrderFront:nil];
}
- (void)changeRecipient:(id)sender {
    gConsentSend.enabled = PersonRecipient(gRecipientMenu.selectedItem.representedObject) != nil;
}
- (void)showAgents:(id)sender {
    if (sender == gAgentButton && gApprovalRows.count) { ShowNextApproval(); return; }
    OpenAgentPanel();
}
- (void)changeAgent:(id)sender { UpdateAgentGrant(); }
- (void)reviewAgent:(id)sender { ShowNextApproval(); }
- (void)pauseAgents:(id)sender {
    BOOL pause = ![gCooperation[@"agentsPaused"] boolValue];
    if (!SetAgentControl(pause, NO)) ShowError(@"Agent access could not be changed. Try again.");
    RefreshAgentMode();
}
- (void)endAgents:(id)sender {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"End all agent sessions?";
    alert.informativeText = @"This cancels pending approvals and stops access to shared tabs. Your pages stay open. Agents will need to launch a new connection.";
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"End Sessions"].hasDestructiveAction = YES;
    if ([alert runModal] != NSAlertSecondButtonReturn) return;
    if (!SetAgentControl(NO, YES)) ShowError(@"Could not end the sessions. Try again.");
    RefreshAgentMode();
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    if (tableView == gLibraryTable) return (NSInteger)gLibraryRows.count;
    return (NSInteger)gTabs.count;
}
- (NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row {
    if (tableView == gLibraryTable) return [[NSTableRowView alloc] initWithFrame:NSZeroRect];
    return [[CrabTabRowView alloc] initWithFrame:NSZeroRect];
}
- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    if (tableView == gLibraryTable) {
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
        if (row >= 0 && (NSUInteger)row < gLibraryRows.count) {
            NSDictionary *item = gLibraryRows[(NSUInteger)row];
            NSString *label = @"";
            if ([gLibraryKind isEqual:@"history"]) {
                label = [NSString stringWithFormat:@"%@ — %@", item[@"title"] ?: item[@"url"] ?: @"", FormatWhen(item[@"visitedAt"])];
            } else if ([gLibraryKind isEqual:@"bookmarks"]) {
                label = [NSString stringWithFormat:@"%@ — %@", item[@"title"] ?: item[@"url"] ?: @"", item[@"url"] ?: @""];
            } else if ([gLibraryKind isEqual:@"saved"]) {
                NSString *title = ConversationString(item, @"title");
                if (!title.length) title = ConversationString(item, @"url");
                if (!title.length) title = @"Saved conversation";
                label = [NSString stringWithFormat:@"%@ — Saved %@", title, FormatWhen(item[@"updatedAt"] ?: item[@"savedAt"])];
                NSString *draft = ConversationString(item, @"draft");
                if (draft.length) label = [NSString stringWithFormat:@"%@ · Draft: %@", label, TruncateText(draft, 60)];
            } else if ([gLibraryKind isEqual:@"work"]) {
                label = [NSString stringWithFormat:@"%@%@  ·  %@", [item[@"isPrivate"] boolValue] ? @"Private · " : @"",
                    WorkStatus(item), ConversationString(item, @"title")];
            } else {
                NSString *state = item[@"state"] ?: @"";
                if ([state isEqual:@"receiving"]) state = @"Downloading";
                else if ([state isEqual:@"completed"]) state = @"Completed";
                else if ([state isEqual:@"failed"]) state = @"Failed";
                else if ([state isEqual:@"canceled"]) state = @"Canceled";
                label = [NSString stringWithFormat:@"%@ — %@ (%@ / %@)", item[@"fileName"] ?: @"Download", state, FormatBytes(item[@"receivedBytes"]), FormatBytes(item[@"totalBytes"])];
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
        [field setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [badge setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:16],
            [field.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-10],
            [field.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            [badge.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-10],
            [badge.widthAnchor constraintLessThanOrEqualToConstant:108],
            [badge.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            [badge.leadingAnchor constraintGreaterThanOrEqualToAnchor:field.trailingAnchor constant:8],
        ]];
    }
    if (row >= 0 && (NSUInteger)row < gTabs.count) {
        NSDictionary *tab = gTabs[row];
        NSString *title = tab[@"title"] ?: @"New Tab";
        NSString *liveTitle = gViews[tab[@"id"]].title;
        if (liveTitle.length && ![tab[@"renamed"] boolValue]) title = liveTitle;
        if (!title.length) title = tab[@"url"] ?: @"New Tab";
        if ([tab[@"pinned"] boolValue]) title = [@"★  " stringByAppendingString:title];
        NSUInteger unread = UnreadCountForTab(tab[@"id"]);
        if (unread > 0) title = [title stringByAppendingFormat:@"  • %lu", (unsigned long)unread];
        cell.textField.stringValue = title;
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
        cell.toolTip = @"";
    }
    return cell;
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu == gTabMenu) {
        if (gTable.clickedRow >= 0 && gTable.clickedRow < (NSInteger)gTabs.count) {
            SelectTab(gTabs[(NSUInteger)gTable.clickedRow][@"id"]);
        }
        NSDictionary *tab = TabForId(gActiveTab);
        BOOL pinned = [tab[@"pinned"] boolValue];
        RefreshCooperation();
        NSDictionary *share = ShareInRoot(gCooperation, gActiveTab);
        BOOL paused = [gCooperation[@"paused"] boolValue];
        BOOL taken = [share[@"takenOver"] boolValue];
        BOOL canShare = ![FindTabOwner(gActiveTab)[@"isIncognito"] boolValue] && WebOrigin(gViews[gActiveTab].URL).length;
        for (NSMenuItem *item in menu.itemArray) {
            if (item.action == @selector(togglePinTab:)) {
                item.title = pinned ? @"Unpin Tab" : @"Pin Tab";
            } else if (item.tag == 900) {
                item.hidden = !share;
                item.title = CooperationBadgeForTab(gActiveTab);
                item.toolTip = CooperationDetailForTab(gActiveTab);
                item.enabled = NO;
            } else if (item.action == @selector(shareTabWithAgent:)) {
                item.enabled = canShare && ConnectedAgentSessions().count > 0;
                item.title = share ? @"Share with Another Session…" : @"Share with Agent Session…";
            } else if (item.action == @selector(takeOverTab:)) {
                item.hidden = !share || taken;
            } else if (item.action == @selector(stopSharingTab:)) {
                item.hidden = !share;
            } else if (item.action == @selector(handbackTabWithNote:)) {
                item.hidden = !share;
                item.enabled = canShare && [WebOrigin(gViews[gActiveTab].URL) isEqual:share[@"origin"]];
            } else if (item.action == @selector(togglePauseAgentShares:)) {
                item.title = paused ? @"Resume Agent Sharing" : @"Pause Agent Sharing";
                item.hidden = !paused && ![gCooperation[@"shares"] count];
            }
        }
    }
}
- (void)menuWillOpen:(NSMenu *)menu {
    if (menu == gProfilePopup.menu) {
        gUpdating = YES;
        [gTable deselectAll:nil];
        gUpdating = NO;
    }
}
- (void)menuDidClose:(NSMenu *)menu {
    if (menu == gProfilePopup.menu && gActiveTab.length) {
        gUpdating = YES;
        for (NSUInteger i = 0; i < gTabs.count; i++) {
            if ([gTabs[i][@"id"] isEqual:gActiveTab]) {
                [gTable selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
                break;
            }
        }
        gUpdating = NO;
    }
}
- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    if (notification.object == gLibraryTable) {
        UpdateLibraryButtons();
        return;
    }
    if (gUpdating) return;
    NSInteger row = gTable.selectedRow;
    if (row >= 0 && (NSUInteger)row < gTabs.count) {
        SelectTab(gTabs[row][@"id"]);
    }
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)tableView pasteboardWriterForRow:(NSInteger)row {
    if (row < 0 || (NSUInteger)row >= gTabs.count) return nil;
    NSPasteboardItem *item = [NSPasteboardItem new];
    NSString *tid = gTabs[row][@"id"];
    if (!tid.length) return nil;
    [item setString:tid forType:CrabTabType];
    gDraggingTab = YES;
    return item;
}
- (NSDragOperation)tableView:(NSTableView *)tableView validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)dropOperation {
    if (![info.draggingPasteboard stringForType:CrabTabType].length) return NSDragOperationNone;
    [tableView setDropRow:row dropOperation:NSTableViewDropAbove];
    return NSDragOperationMove;
}
- (BOOL)tableView:(NSTableView *)tableView acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)dropOperation {
    gDraggingTab = NO;
    NSString *tid = [info.draggingPasteboard stringForType:CrabTabType];
    if (!tid.length) return NO;
    NSInteger from = NSNotFound;
    for (NSUInteger i = 0; i < gTabs.count; i++) {
        if ([gTabs[i][@"id"] isEqual:tid]) { from = (NSInteger)i; break; }
    }
    if (from == NSNotFound) return NO;
    NSInteger insert = row;
    if (from < insert) insert--;
    if (insert < 0) insert = 0;
    if (insert >= (NSInteger)gTabs.count) insert = (NSInteger)gTabs.count - 1;
    if (insert == from) return YES;
    NSMutableDictionary *tab = gTabs[(NSUInteger)from];
    [gTabs removeObjectAtIndex:(NSUInteger)from];
    [gTabs insertObject:tab atIndex:(NSUInteger)insert];
    [tableView reloadData];
    SelectTab(tab[@"id"]);
    return YES;
}
- (void)tableView:(NSTableView *)tableView draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    gDraggingTab = NO;
}
- (void)windowWillClose:(NSNotification *)note {
    gClosed = YES;
    SavePatch();
}
- (void)closeWindow:(id)sender {
    if (gWindow) [gWindow performClose:sender];
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    SavePatch();
    return NSTerminateNow;
}
- (void)windowDidResize:(NSNotification *)note {
    LayoutPanes();
    UpdateChatVisibility();
}
- (void)back:(id)sender {
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    if (web.canGoBack) [web goBack];
}
- (void)forward:(id)sender {
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    if (web.canGoForward) [web goForward];
}
- (void)reload:(id)sender {
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    if (web) [web reload];
}
- (void)stop:(id)sender {
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    if (web) [web stopLoading];
}
- (void)zoomOut:(id)sender {
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    if (web) web.pageZoom = MAX(0.25, web.pageZoom / 1.2);
    UpdateControlAvailability();
}
- (void)zoomIn:(id)sender {
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    if (web) web.pageZoom = MIN(4.0, web.pageZoom * 1.2);
    UpdateControlAvailability();
}
- (void)navigate:(id)sender {
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    if (!web || !gAddress) return;
    NSString *raw = [gAddress.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!raw.length) return;
    if (![raw containsString:@"://"] && ![raw hasPrefix:@"about:"]) {
        BOOL hasSpace = [raw rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet].location != NSNotFound;
        BOOL looksLikeHost = !hasSpace && ([raw containsString:@"."] || [raw hasPrefix:@"localhost"] || [raw hasPrefix:@"127."] || [raw hasPrefix:@"["]);
        if (!looksLikeHost) {
            NSString *template = SettingsString(@"searchTemplate", @"https://duckduckgo.com/?q=%s");
            NSString *encoded = [raw stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet] ?: raw;
            if ([template containsString:@"%s"]) raw = [template stringByReplacingOccurrencesOfString:@"%s" withString:encoded];
            else raw = [@"https://" stringByAppendingString:raw];
        } else {
            raw = [@"https://" stringByAppendingString:raw];
        }
    }
    NSURL *url = [NSURL URLWithString:raw];
    if (!url) return;
    NSString *tid = gActiveTab;
    gPendingURLs[tid] = url.absoluteString;
    [gTabErrors removeObjectForKey:tid];
    UpdateNavigationBanner();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CheckPendingNavigation(tid);
    });
    [web loadRequest:[NSURLRequest requestWithURL:url]];
    UpdateControlAvailability();
}
- (void)newTab:(id)sender {
    static NSInteger counter = 0;
    counter++;
    NSString *tid = [NSString stringWithFormat:@"ui_%d_%ld", (int)getpid(), (long)counter];
    NSMutableDictionary *args = [NSMutableDictionary dictionaryWithDictionary:@{@"url": @"about:blank", @"tabId": tid, @"offscreen": @YES, @"width": @1024, @"height": @768, @"downloadDirectory": DownloadsDirectory()}];
    if (gProfileUUID.length) args[@"profile"] = gProfileUUID;
    AttachPermissionArgs(args);
    WebCall(@"preview_open", args, @"", ^(Object result) {
        if (result[@"error"]) { ShowError(result[@"error"]); return; }
        NSView *view = BNKView(tid);
        if (!view) { ShowError(@"Missing native view"); return; }
        [view removeFromSuperview];
        [view.window close];
        WKWebView *web = (WKWebView *)view;
        gViews[tid] = web;
        TrackWebView(tid, web);
        ApplyDefaultZoom(web);
        SetupDownloadCapture(tid);
        NSMutableDictionary *tab = [NSMutableDictionary dictionaryWithDictionary:@{@"id": tid, @"title": @"New Tab", @"url": @"about:blank", @"pinned": @NO, @"existing": @NO}];
        [gTabs addObject:tab];
        [gNewIds addObject:tid];
        [gTable reloadData];
        SelectTab(tid);
        if (gNewTabPendingURL.length) {
            NSString *target = gNewTabPendingURL;
            gNewTabPendingURL = nil;
            gAddress.stringValue = target;
            [self navigate:nil];
        }
    });
}
- (void)closeTab:(id)sender {
    if (!gActiveTab.length) return;
    NSString *tid = gActiveTab;
    NSDictionary *tab = TabForId(tid);
    if (tab && [tab[@"existing"] boolValue]) [gClosedIds addObject:tid];
    MarkObservationsForTabChanged(tid, @"Tab was closed after the check.");
    MarkSharedContextsStaleForTab(tid, @"tab_closed");
    NSString *pageID = [@"ps_" stringByAppendingString:tid];
    ClearPagePresentation();
    if (gPrivatePageSessions[pageID]) {
        for (NSString *qid in gPrivateQuestions.allKeys) {
            if ([gPrivateQuestions[qid][@"page_session_id"] isEqual:pageID]) [gPrivateQuestions removeObjectForKey:qid];
        }
        for (NSDictionary *t in gPrivatePageSessions[pageID][@"turns"]) [gSeenTurnIds removeObject:t[@"id"]];
        WakePrivateRecipients();
    }
    if (gPrivateWork[pageID]) {
        if (gReviewSheet) [gReviewSheet.window.sheetParent endSheet:gReviewSheet.window returnCode:NSAlertSecondButtonReturn];
        [gPrivateWork removeObjectForKey:pageID];
        gLibraryQuery = @"";
        RefreshWorkScope();
    }
    [gPrivatePageSessions removeObjectForKey:pageID];
    [gPrivateSharedContexts removeObjectForKey:pageID];
    [gChatDrafts removeObjectForKey:tid];
    [gChatDraftEdited removeObject:tid];
    [gTabDocumentVersions removeObjectForKey:tid];
    if (ShareInRoot(LoadCooperationRoot(), tid)) StopSharingTab(tid);
    WebCall(@"preview_close", @{@"tabId": tid}, @"", ^(Object result) { (void)result; });
    for (NSMutableDictionary *t in gTabs) {
        if ([t[@"id"] isEqual:tid]) { [gTabs removeObject:t]; break; }
    }
    if (gWebObservers[tid]) {
        WKWebView *web = gViews[tid];
        if (web) {
            @try { [web removeObserver:gWebObservers[tid] forKeyPath:@"loading"]; }
            @catch (NSException *exception) { (void)exception; }
            @try { [web removeObserver:gWebObservers[tid] forKeyPath:@"title"]; }
            @catch (NSException *exception) { (void)exception; }
            @try { [web removeObserver:gWebObservers[tid] forKeyPath:@"URL"]; }
            @catch (NSException *exception) { (void)exception; }
        }
        [gWebObservers removeObjectForKey:tid];
    }
    [gPendingURLs removeObjectForKey:tid];
    [gTabErrors removeObjectForKey:tid];
    [gViews removeObjectForKey:tid];
    for (NSString *pid in gPaneItems) {
        if ([gPaneItems[pid] isEqual:tid]) gPaneItems[pid] = @"";
    }
    gActiveTab = nil;
    if (gTabs.count) SelectTab(gTabs[0][@"id"]);
    else { AttachPaneItems(); UpdateAddress(); UpdateWindowTitle(); UpdateNavigationBanner(); UpdateControlAvailability(); RefreshChatPane(); RefreshChatContextStrip(); UpdateChatSaveButton(); [gTable reloadData]; }
}
- (void)renameTab:(id)sender {
    if (!gActiveTab.length) return;
    NSMutableDictionary *tab = (NSMutableDictionary *)TabForId(gActiveTab);
    if (!tab) return;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Rename Tab";
    alert.informativeText = @"Enter a new title for the active tab.";
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    field.stringValue = tab[@"title"] ?: @"";
    alert.accessoryView = field;
    [alert addButtonWithTitle:@"Rename"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSString *name = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length) return;
    tab[@"title"] = name;
    tab[@"renamed"] = @YES;
    AppendOp(@{@"kind": @"tab_title", @"tab_id": gActiveTab, @"title": name});
    [gTable reloadData];
    SelectTab(gActiveTab);
    UpdateWindowTitle();
}
- (void)togglePinTab:(id)sender {
    if (!gActiveTab.length) return;
    NSMutableDictionary *tab = (NSMutableDictionary *)TabForId(gActiveTab);
    if (!tab) return;
    BOOL pinned = ![tab[@"pinned"] boolValue];
    tab[@"pinned"] = @(pinned);
    AppendOp(@{@"kind": @"tab_pin", @"tab_id": gActiveTab, @"pinned": @(pinned)});
    [gTable reloadData];
    SelectTab(gActiveTab);
}
- (void)toggleBookmark:(id)sender {
    if (!gActiveTab.length) return;
    WKWebView *web = gViews[gActiveTab];
    NSString *url = web.URL.absoluteString;
    if (!url.length) url = gAddress.stringValue;
    if (!IsWebURL(url)) return;
    NSDictionary *tab = TabForId(gActiveTab);
    NSString *title = web.title.length ? web.title : (tab[@"title"] ?: url);
    NSString *pid = gSpace[@"profileId"] ?: @"";
    NSDictionary *existing = nil;
    for (NSDictionary *row in gBookmarks) {
        if ([row[@"url"] isEqual:url] && [RowProfileId(row) isEqual:pid]) { existing = row; break; }
    }
    if (existing) {
        [gBookmarks removeObject:existing];
        AppendOp(@{@"kind": @"bookmark_remove", @"id": existing[@"id"] ?: @"", @"url": url, @"profile_id": pid});
    } else {
        NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
        NSDictionary *row = @{@"id": NewLocalId(@"b"), @"url": url, @"title": title, @"createdAt": now, @"profileID": @{@"rawValue": pid}};
        [gBookmarks insertObject:row atIndex:0];
        AppendOp(@{@"kind": @"bookmark_add", @"url": url, @"title": title, @"profile_id": pid, @"at": now});
    }
    UpdateBookmarkState();
    RefreshLibraryTable();
}
- (void)openLibraryKind:(NSString *)kind {
    gLibraryKind = kind ?: @"history";
    if ([gLibraryKind isEqual:@"work"] && !ActiveProfileIncognito()) SyncWorkInbox(YES);
    if ([gLibraryKind isEqual:@"saved"]) {
        LoadSavedConversationsFromDisk();
        UpdateChatSaveButton();
    }
    if (!gLibraryPanel) {
        gLibraryPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 640, 460)
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
            backing:NSBackingStoreBuffered defer:NO];
        gLibraryPanel.title = @"Library";
        gLibraryPanel.releasedWhenClosed = NO;
        gLibraryPanel.minSize = NSMakeSize(610, 380);
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 640, 460)];
        gLibraryPanel.contentView = root;
        gLibraryTabs = [NSSegmentedControl segmentedControlWithLabels:@[@"History", @"Bookmarks", @"Downloads", @"Work", @"Saved"]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(libraryKindChanged:)];
        gLibraryTabs.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:gLibraryTabs];
        gLibrarySearch = [[NSSearchField alloc] initWithFrame:NSZeroRect];
        gLibrarySearch.placeholderString = @"Search";
        gLibrarySearch.translatesAutoresizingMaskIntoConstraints = NO;
        gLibrarySearch.target = self;
        gLibrarySearch.action = @selector(librarySearchChanged:);
        [root addSubview:gLibrarySearch];
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.borderType = NSBezelBorder;
        gLibraryTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"library"];
        col.width = 580;
        col.resizingMask = NSTableColumnAutoresizingMask;
        [gLibraryTable addTableColumn:col];
        gLibraryTable.headerView = nil;
        gLibraryTable.rowHeight = 30;
        gLibraryTable.dataSource = self;
        gLibraryTable.delegate = self;
        gLibraryTable.target = self;
        gLibraryTable.doubleAction = @selector(libraryOpenSelected:);
        scroll.documentView = gLibraryTable;
        [root addSubview:scroll];
        gWorkDetails = [NSTextView scrollableTextView];
        gWorkDetails.translatesAutoresizingMaskIntoConstraints = NO;
        gWorkDetails.borderType = NSBezelBorder;
        gWorkDetails.hasVerticalScroller = YES;
        gWorkDetailText = gWorkDetails.documentView;
        gWorkDetailText.editable = NO;
        gWorkDetailText.textContainerInset = NSMakeSize(8, 6);
        gWorkDetailText.accessibilityLabel = @"Work summary and decision";
        [root addSubview:gWorkDetails];
        gShowCompleted = [NSButton checkboxWithTitle:@"Show completed" target:self action:@selector(showCompleted:)];
        gShowCompleted.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:gShowCompleted];
        gWorkDetailHeight = [gWorkDetails.heightAnchor constraintEqualToConstant:0];
        gLibraryOpenButton = [NSButton buttonWithTitle:@"Open" target:self action:@selector(libraryOpenSelected:)];
        gLibraryCancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(libraryCancelSelected:)];
        gLibraryRemoveButton = [NSButton buttonWithTitle:@"Remove" target:self action:@selector(libraryRemoveSelected:)];
        gLibraryClearButton = [NSButton buttonWithTitle:@"Clear History…" target:self action:@selector(libraryClearHistory:)];
        gWorkApproveButton = [NSButton buttonWithTitle:@"Approve" target:self action:@selector(workApprove:)];
        gWorkChangesButton = [NSButton buttonWithTitle:@"Request Changes…" target:self action:@selector(workChanges:)];
        gWorkDiscardButton = [NSButton buttonWithTitle:@"Discard" target:self action:@selector(workDiscard:)];
        gWorkDoneButton = [NSButton buttonWithTitle:@"Done" target:self action:@selector(workDone:)];
        gWorkCheckButton = [NSButton buttonWithTitle:@"Check Result…" target:self action:@selector(workCheckResult:)];
        for (NSButton *b in @[gLibraryOpenButton, gLibraryCancelButton, gLibraryRemoveButton, gLibraryClearButton, gWorkApproveButton, gWorkChangesButton, gWorkDiscardButton, gWorkDoneButton, gWorkCheckButton]) {
            b.bezelStyle = NSBezelStyleTexturedRounded;
            b.translatesAutoresizingMaskIntoConstraints = NO;
            [root addSubview:b];
        }
        [NSLayoutConstraint activateConstraints:@[
            gWorkDetailHeight,
            [gWorkDetails.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
            [gWorkDetails.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [gWorkDetails.bottomAnchor constraintEqualToAnchor:gLibraryOpenButton.topAnchor constant:-10],
            [gShowCompleted.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
            [gShowCompleted.bottomAnchor constraintEqualToAnchor:gWorkDetails.topAnchor constant:-5],
        ]];
        [NSLayoutConstraint activateConstraints:@[
            [gLibraryTabs.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14],
            [gLibraryTabs.topAnchor constraintEqualToAnchor:root.topAnchor constant:12],
            [gLibraryTabs.heightAnchor constraintEqualToConstant:26],
            [gLibrarySearch.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14],
            [gLibrarySearch.topAnchor constraintEqualToAnchor:root.topAnchor constant:11],
            [gLibrarySearch.leadingAnchor constraintGreaterThanOrEqualToAnchor:gLibraryTabs.trailingAnchor constant:12],
            [gLibrarySearch.widthAnchor constraintGreaterThanOrEqualToConstant:160],
            [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14],
            [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14],
            [scroll.topAnchor constraintEqualToAnchor:gLibraryTabs.bottomAnchor constant:10],
            (gWorkListBottom = [scroll.bottomAnchor constraintEqualToAnchor:gWorkDetails.topAnchor constant:-1]),
            [gLibraryOpenButton.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14],
            [gLibraryOpenButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [gLibraryCancelButton.leadingAnchor constraintEqualToAnchor:gLibraryOpenButton.trailingAnchor constant:8],
            [gLibraryCancelButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [gLibraryRemoveButton.leadingAnchor constraintEqualToAnchor:gLibraryCancelButton.trailingAnchor constant:8],
            [gLibraryRemoveButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [gLibraryClearButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14],
            [gLibraryClearButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [gWorkApproveButton.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14],
            [gWorkApproveButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [gWorkChangesButton.leadingAnchor constraintEqualToAnchor:gWorkApproveButton.trailingAnchor constant:8],
            [gWorkChangesButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [gWorkDiscardButton.leadingAnchor constraintEqualToAnchor:gWorkChangesButton.trailingAnchor constant:8],
            [gWorkDiscardButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [gWorkDoneButton.leadingAnchor constraintEqualToAnchor:gWorkDiscardButton.trailingAnchor constant:8],
            [gWorkDoneButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [gWorkCheckButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14],
            [gWorkCheckButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
        ]];
    }
    RefreshLibraryTable();
    [gLibraryPanel center];
    [gLibraryPanel makeKeyAndOrderFront:nil];
}
- (void)libraryKindChanged:(id)sender {
    NSInteger idx = gLibraryTabs.selectedSegment;
    if (idx == 3 && !ActiveProfileIncognito()) SyncWorkInbox(YES);
    gLibraryKind = idx == 1 ? @"bookmarks" : (idx == 2 ? @"downloads" : (idx == 3 ? @"work" : (idx == 4 ? @"saved" : @"history")));
    if ([gLibraryKind isEqual:@"saved"]) {
        LoadSavedConversationsFromDisk();
        UpdateChatSaveButton();
    }
    RefreshLibraryTable();
}
- (void)librarySearchChanged:(id)sender {
    gLibraryQuery = [gLibrarySearch.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    RefreshLibraryTable();
}
- (void)libraryOpenSelected:(id)sender {
    NSInteger row = gLibraryTable.selectedRow;
    if (row < 0 || (NSUInteger)row >= gLibraryRows.count) return;
    NSDictionary *item = gLibraryRows[(NSUInteger)row];
    if ([gLibraryKind isEqual:@"saved"]) {
        [self openSavedConversation:item];
        return;
    }
    if ([gLibraryKind isEqual:@"work"]) {
        [self workCheckResult:nil];
        return;
    }
    if ([gLibraryKind isEqual:@"downloads"]) {
        NSString *destination = item[@"destination"] ?: @"";
        if (!destination.length || ![[NSFileManager defaultManager] fileExistsAtPath:destination]) return;
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:destination]]];
        [gLibraryPanel orderOut:nil];
        return;
    }
    NSString *url = item[@"url"] ?: item[@"sourceURL"] ?: @"";
    if (!url.length) return;
    [gLibraryPanel orderOut:nil];
    if (gActiveTab.length && gViews[gActiveTab]) {
        gAddress.stringValue = url;
        [self navigate:nil];
    } else {
        gNewTabPendingURL = url;
        [self newTab:nil];
    }
}
- (void)libraryRemoveSelected:(id)sender {
    NSInteger row = gLibraryTable.selectedRow;
    if (row < 0 || (NSUInteger)row >= gLibraryRows.count) return;
    NSDictionary *item = gLibraryRows[(NSUInteger)row];
    if ([gLibraryKind isEqual:@"saved"]) {
        NSString *error = RemoveSavedConversationById(ConversationString(item, @"id"));
        if (error.length) ShowError(error);
        UpdateChatSaveButton();
        RefreshLibraryTable();
        return;
    }
    LibraryRemoveRow(item, gLibraryKind);
    RefreshLibraryTable();
}
- (void)libraryCancelSelected:(id)sender {
    NSInteger row = gLibraryTable.selectedRow;
    if (row < 0 || (NSUInteger)row >= gLibraryRows.count) return;
    CancelDownloadRow(gLibraryRows[(NSUInteger)row]);
}
- (void)libraryClearHistory:(id)sender {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Clear History?";
    alert.informativeText = @"This removes the history rows for the current profile.";
    [alert addButtonWithTitle:@"Clear"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    LibraryClearHistory();
    RefreshLibraryTable();
}
- (void)performFind:(BOOL)backwards {
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    if (!web || !gFindField) return;
    NSString *query = gFindField.stringValue ?: @"";
    if (!query.length) { gFindStatus.stringValue = @""; return; }
    WKFindConfiguration *config = [WKFindConfiguration new];
    config.backwards = backwards;
    config.caseSensitive = NO;
    config.wraps = YES;
    [web findString:query withConfiguration:config completionHandler:^(WKFindResult *result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            gFindStatus.stringValue = result.matchFound ? @"Match" : @"Not found";
        });
    }];
}
- (void)chatSend:(id)sender { SendChatMessage(gChatInput.stringValue); }
- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object != gChatInput || !gActiveTab.length || !gChatInput) return;
    gCaptureIntent++;
    if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
    if (!gChatDraftEdited) gChatDraftEdited = [NSMutableSet set];
    gChatDrafts[gActiveTab] = gChatInput.stringValue ?: @"";
    [gChatDraftEdited addObject:gActiveTab];
    ScheduleSavedConversationSync(gActiveTab);
}
- (void)toggleSaveConversation:(id)sender {
    NSString *tabId = gActiveTab ?: @"";
    if (!tabId.length) return;
    if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
    if (!gChatDraftEdited) gChatDraftEdited = [NSMutableSet set];
    if (gChatInput) {
        gChatDrafts[tabId] = gChatInput.stringValue ?: @"";
        [gChatDraftEdited addObject:tabId];
    }
    NSDictionary *owner = FindTabOwner(tabId);
    if (!owner || [owner[@"isIncognito"] boolValue]) {
        ShowError(@"Private conversations are not saved.");
        return;
    }
    NSString *profileId = owner[@"profileId"] ?: @"";
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    NSDictionary *existing = FindSavedThreadInArchive(gSavedConversations, psid, profileId);
    if (existing) {
        NSString *error = RemoveSavedConversationById(psid);
        if (error.length) { ShowError(error); return; }
    } else {
        NSMutableDictionary *thread = BuildSavedConversationForTab(tabId, nil);
        if (!thread) { ShowError(@"This conversation cannot be saved."); return; }
        NSString *error = UpsertSavedConversation(thread);
        if (error.length) { ShowError(error); return; }
    }
    UpdateChatSaveButton();
    if (gLibraryPanel.visible && [gLibraryKind isEqual:@"saved"]) RefreshLibraryTable();
}
- (void)sharePagePicker:(id)sender {
    if (!gActiveTab.length) return;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Share Page"];
    for (NSDictionary *tab in gTabs) {
        NSString *tid = tab[@"id"] ?: @"";
        if (!tid.length) continue;
        NSString *title = tab[@"title"] ?: @"";
        if (!title.length) title = tab[@"url"] ?: tid;
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(shareTabToActiveChat:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = tid;
        item.toolTip = tab[@"url"] ?: @"";
        [menu addItem:item];
    }
    if (!menu.itemArray.count) {
        NSMenuItem *none = [[NSMenuItem alloc] initWithTitle:@"No open pages" action:nil keyEquivalent:@""];
        none.enabled = NO;
        [menu addItem:none];
    }
    NSButton *button = (NSButton *)sender;
    if ([button isKindOfClass:NSButton.class]) {
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, button.bounds.size.height) inView:button];
    } else {
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, 0) inView:gChatPane];
    }
}
- (void)shareTabToActiveChat:(id)sender {
    NSString *sourceTabId = [sender isKindOfClass:NSMenuItem.class] ? ((NSMenuItem *)sender).representedObject : nil;
    if ([sourceTabId isKindOfClass:NSString.class] && sourceTabId.length && gActiveTab.length) {
        ShareTabWithPageChat(sourceTabId, gActiveTab);
    }
}
- (void)shareActivePageWithChat:(id)sender {
    if (gActiveTab.length) ShareTabWithPageChat(gActiveTab, gActiveTab);
}
- (void)removeSharedContext:(id)sender {
    NSButton *button = [sender isKindOfClass:NSButton.class] ? (NSButton *)sender : nil;
    NSString *tabId = gActiveTab ?: @"";
    if (!button || !tabId.length || !gChatContextRows) return;
    NSInteger idx = button.tag;
    if (idx < 0 || (NSUInteger)idx >= gChatContextRows.count) return;
    NSDictionary *ctx = gChatContextRows[(NSUInteger)idx];
    NSString *cid = [ctx[@"id"] isKindOfClass:NSString.class] ? ctx[@"id"] : @"";
    if (!cid.length) return;
    BOOL isPrivate = ActiveProfileIncognito();
    NSString *psid = [@"ps_" stringByAppendingString:tabId];
    NSArray *existing = SharedContextsForSession(psid, isPrivate);
    NSMutableArray *updated = [NSMutableArray array];
    for (NSDictionary *c in existing) if (![c[@"id"] isEqual:cid]) [updated addObject:c];
    if (updated.count == existing.count) return;
    NSDictionary *targetTab = TabForId(tabId);
    WKWebView *web = gViews[tabId];
    NSString *title = web.title.length ? web.title : (targetTab[@"title"] ?: @"");
    NSString *url = web.URL.absoluteString ?: (targetTab[@"url"] ?: @"");
    if (!SaveSharedContextsForSession(psid, updated, isPrivate, targetTab, gSpace[@"profileId"] ?: @"", title, url)) {
        ShowError(@"Could not remove the shared page context.");
        return;
    }
    NSString *sourceTabId = [ctx[@"tabId"] isKindOfClass:NSString.class] ? ctx[@"tabId"] : @"";
    if (!isPrivate) RecordPersonAudit(@"remove_page_context", @[psid, sourceTabId], @[
        @[@"context_id", cid],
        @[@"page_session_id", psid],
        @[@"tab_id", sourceTabId]
    ]);
    RefreshChatContextStrip();
}
- (void)showFind:(id)sender {
    if (!gActiveTab.length || !gFindBar) return;
    gFindBar.hidden = NO;
    [gWindow makeFirstResponder:gFindField];
    [gFindField selectText:nil];
}
- (void)findNext:(id)sender { [self performFind:NO]; }
- (void)findPrevious:(id)sender { [self performFind:YES]; }
- (void)closeFind:(id)sender {
    if (gFindBar) gFindBar.hidden = YES;
    if (gFindStatus) gFindStatus.stringValue = @"";
    WKWebView *web = gActiveTab ? gViews[gActiveTab] : nil;
    if (web) [gWindow makeFirstResponder:web];
}
- (void)splitRight:(id)sender { SplitActive(YES); }
- (void)splitDown:(id)sender { SplitActive(NO); }
- (void)profileChanged:(id)sender {
    if (gSwitching) return;
    NSInteger idx = gProfilePopup.indexOfSelectedItem;
    if (idx >= 0) {
        NSMenuItem *item = [gProfilePopup itemAtIndex:idx];
        if (item && item.tag >= 1001) {
            UpdateProfilePopup();
            [self handleProfileMenuTag:item.tag];
            return;
        }
    }
    if (idx < 0 || (NSUInteger)idx >= gSpaceChoices.count) return;
    SwitchToSpace(gSpaceChoices[(NSUInteger)idx]);
}
- (NSMutableDictionary *)makeEmptySpaceForProfile:(NSDictionary *)profile title:(NSString *)title {
    NSString *sid = UniqueUIId(@"sp");
    NSString *paneId = UniqueUIId(@"pn");
    NSMutableDictionary *space = [NSMutableDictionary dictionaryWithDictionary:@{
        @"id": sid,
        @"title": title,
        @"profileId": profile[@"id"] ?: @"",
        @"profileName": profile[@"name"] ?: @"",
        @"profileUUID": profile[@"uuid"] ?: @"",
        @"active": @"",
        @"activePane": paneId,
        @"layout": @{@"kind": @"pane", @"paneID": paneId},
        @"panes": [NSMutableDictionary dictionary],
        @"newIds": [NSMutableArray array],
        @"closedIds": [NSMutableArray array],
        @"tabs": [NSMutableArray array],
    }];
    [(NSMutableArray *)profile[@"spaces"] addObject:space];
    return space;
}
- (void)handleProfileMenuTag:(NSInteger)tag {
    if (tag == 1001) {
        NSString *name = PromptForName(@"New Space", @"Name the new space.", @"");
        if (!name.length) return;
        NSString *pid = gSpace[@"profileId"] ?: @"";
        NSMutableDictionary *profile = ProfileForId(pid);
        if (!profile) return;
        NSMutableDictionary *space = [self makeEmptySpaceForProfile:profile title:name];
        AppendOp(@{@"kind": @"new_space", @"profile_id": pid, @"space_id": space[@"id"], @"title": name});
        RebuildSpaceChoices();
        RebuildProfilePopup();
        SwitchToSpace(space);
    } else if (tag == 1002) {
        NSString *name = PromptForName(@"New Profile", @"Name the new profile.", @"Work");
        if (!name.length) return;
        NSString *pid = UniqueUIId(@"pf");
        NSString *storage = UniqueStorageId();
        NSString *uuid = NativeProfileUUID(storage);
        NSMutableDictionary *profile = [NSMutableDictionary dictionaryWithDictionary:@{
            @"id": pid, @"name": name, @"storageID": storage, @"isIncognito": @NO, @"isAgent": @NO, @"uuid": uuid, @"spaces": [NSMutableArray array]
        }];
        NSMutableDictionary *space = [self makeEmptySpaceForProfile:profile title:name];
        [gProfiles addObject:profile];
        AppendOp(@{@"kind": @"new_profile", @"profile_id": pid, @"storage_id": storage, @"name": name, @"space_id": space[@"id"], @"space_title": name});
        RebuildSpaceChoices();
        RebuildProfilePopup();
        SwitchToSpace(space);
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
            NSString *storage = UniqueStorageId();
            profile = [NSMutableDictionary dictionaryWithDictionary:@{
                @"id": pid, @"name": name, @"storageID": storage, @"isIncognito": @YES, @"isAgent": @NO, @"uuid": @"", @"spaces": [NSMutableArray array]
            }];
            [gProfiles addObject:profile];
            NSMutableDictionary *space = [self makeEmptySpaceForProfile:profile title:name];
            AppendOp(@{@"kind": @"new_profile", @"profile_id": pid, @"storage_id": storage, @"name": name, @"space_id": space[@"id"], @"space_title": name, @"incognito": @YES});
            RebuildSpaceChoices();
            RebuildProfilePopup();
            SwitchToSpace(space);
            return;
        }
        NSArray *spaces = (NSArray *)profile[@"spaces"];
        if (spaces.count) {
            SwitchToSpace(spaces.firstObject);
            return;
        }
        NSString *title = profile[@"name"] ?: @"Private";
        NSMutableDictionary *space = [self makeEmptySpaceForProfile:profile title:title];
        AppendOp(@{@"kind": @"new_space", @"profile_id": profile[@"id"] ?: @"", @"space_id": space[@"id"], @"title": title});
        RebuildSpaceChoices();
        RebuildProfilePopup();
        SwitchToSpace(space);
    } else if (tag == 1004) {
        NSString *name = PromptForName(@"Rename Space", @"Enter a new space name.", gSpace[@"title"] ?: @"");
        if (!name.length) return;
        gSpace[@"title"] = name;
        AppendOp(@{@"kind": @"rename_space", @"space_id": gSpace[@"id"] ?: @"", @"title": name});
        RebuildSpaceChoices();
        RebuildProfilePopup();
    } else if (tag == 1005) {
        NSString *pid = gSpace[@"profileId"] ?: @"";
        NSMutableDictionary *profile = ProfileForId(pid);
        if (!profile) return;
        NSString *old = profile[@"name"] ?: @"";
        NSString *name = PromptForName(@"Rename Profile", @"Enter a new profile name.", old);
        if (!name.length || [name isEqual:old]) return;
        profile[@"name"] = name;
        for (NSMutableDictionary *space in (NSArray *)profile[@"spaces"]) {
            space[@"profileName"] = ProfileDisplayName(profile);
            if ([space[@"title"] isEqual:old]) space[@"title"] = name;
        }
        AppendOp(@{@"kind": @"rename_profile", @"profile_id": pid, @"name": name});
        RebuildSpaceChoices();
        RebuildProfilePopup();
    } else if (tag == 1006) {
        NSString *pid = gSpace[@"profileId"] ?: @"";
        NSMutableDictionary *profile = ProfileForId(pid);
        if (!profile) return;
        NSUInteger count = 0;
        for (NSDictionary *p in gProfiles) if (![p[@"isAgent"] boolValue]) count++;
        if (count <= 1) { ShowError(@"The last profile cannot be deleted."); return; }
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = [NSString stringWithFormat:@"Delete %@?", profile[@"name"] ?: @"Profile"];
        alert.informativeText = @"Its spaces and tabs will be removed from this workspace.";
        [alert addButtonWithTitle:@"Delete"];
        [alert addButtonWithTitle:@"Cancel"];
        if ([alert runModal] != NSAlertFirstButtonReturn) return;
        for (NSDictionary *space in (NSArray *)profile[@"spaces"]) {
            for (NSDictionary *tab in (NSArray *)space[@"tabs"]) {
                NSString *tid = tab[@"id"];
                if (tid.length) {
                    MarkObservationsForTabChanged(tid, @"Tab was closed after the check.");
                    MarkSharedContextsStaleForTab(tid, @"profile_deleted");
                    WebCall(@"preview_close", @{@"tabId": tid}, @"", ^(Object result) { (void)result; });
                }
            }
        }
        NSString *removedSpaceId = gSpace[@"id"];
        if ([profile[@"isIncognito"] boolValue]) BNKEndPrivateSession();
        [gProfiles removeObject:profile];
        if (gPermissionPanel.visible) [self closePermissions:nil];
        AppendOp(@{@"kind": @"delete_profile", @"profile_id": pid});
        RebuildSpaceChoices();
        BOOL stillPresent = NO;
        for (NSDictionary *s in gSpaceChoices) if ([s[@"id"] isEqual:removedSpaceId]) stillPresent = YES;
        if (stillPresent) {
            RebuildProfilePopup();
        } else if (gSpaceChoices.count) {
            RebuildProfilePopup();
            SwitchToSpace(gSpaceChoices.firstObject);
        }
    }
}
- (void)settingsCancel:(id)sender {
    if (gSettingsPanel) [gSettingsPanel orderOut:nil];
}
- (void)settingsChooseDownload:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = NO;
    panel.canCreateDirectories = YES;
    if (!gSettingsPanel) return;
    NSString *current = gSettingsDownloadField.stringValue ?: @"";
    if (current.length && current.isAbsolutePath) panel.directoryURL = [NSURL fileURLWithPath:current isDirectory:YES];
    [panel beginSheetModalForWindow:gSettingsPanel completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && panel.URL.path.length) gSettingsDownloadField.stringValue = panel.URL.path;
    }];
}
- (void)settingsSave:(id)sender {
    NSString *search = [gSettingsSearchField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![search containsString:@"%s"] || !([search hasPrefix:@"http://"] || [search hasPrefix:@"https://"])) {
        ShowError(@"Search template needs an http(s) URL containing %s.");
        return;
    }
    NSString *zoomText = [gSettingsZoomField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSScanner *scanner = [NSScanner scannerWithString:zoomText];
    double zoom = 0;
    if (![scanner scanDouble:&zoom] || !scanner.isAtEnd || !(zoom >= 0.25 && zoom <= 5.0)) {
        ShowError(@"Default zoom must be a number between 0.25 and 5.0.");
        return;
    }
    NSString *dir = [gSettingsDownloadField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (dir.length) {
        if (!dir.isAbsolutePath) { ShowError(@"Download directory must be an absolute path."); return; }
        NSError *error = nil;
        if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&error]) {
            ShowError([NSString stringWithFormat:@"Could not use download directory: %@", error.localizedDescription ?: dir]);
            return;
        }
    }
    BOOL restore = gSettingsRestoreCheckbox.state == NSControlStateValueOn;
    NSMutableDictionary *next = [NSMutableDictionary dictionaryWithDictionary:@{
        @"searchTemplate": search,
        @"defaultZoom": @(zoom),
        @"restoreSessionOnLaunch": @(restore)
    }];
    NSMutableDictionary *op = [NSMutableDictionary dictionaryWithDictionary:@{
        @"kind": @"settings_update",
        @"searchTemplate": search,
        @"defaultZoom": @(zoom),
        @"restoreSessionOnLaunch": @(restore)
    }];
    if (dir.length) { next[@"downloadDir"] = dir; op[@"downloadDir"] = dir; }
    gSettings = next;
    gDownloadsDirectory = nil;
    AppendOp(op);
    if (gSettingsPanel) [gSettingsPanel orderOut:nil];
}
static NSString *SitePermissionPath(void) {
    return [gSupportPath stringByAppendingPathComponent:@"web-permissions.json"];
}

static void RefreshSitePermissions(NSString *result) {
    NSString *scope = gPermissionProfile.selectedItem.representedObject;
    NSDictionary *selected = gPermissionSite.selectedItem.representedObject;
    [gPermissionSite removeAllItems];
    gPermissionRows = BNKSitePermissions(SitePermissionPath(), scope);
    for (NSDictionary *row in gPermissionRows) {
        NSString *title = [NSString stringWithFormat:@"%@  ·  %@  ·  %@", row[@"origin"],
            BNKPermissionLabel(row[@"kind"]), [row[@"decision"] isEqual:@"allowed"] ? @"Allowed" : @"Denied"];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
        item.representedObject = row;
        [gPermissionSite.menu addItem:item];
        if ([selected isEqual:row]) [gPermissionSite selectItem:item];
    }
    if (!gPermissionRows.count) [gPermissionSite addItemWithTitle:gPermissionRows ? @"No saved site decisions" : @"Permissions unavailable"];
    gPermissionSite.enabled = gPermissionForget.enabled = gPermissionClear.enabled = gPermissionRows.count > 0;
    if (!gPermissionRows) result = @"Couldn’t read this profile’s site permissions. No changes were made.";
    else if (!result.length) result = [scope isEqual:@"private"] ?
        @"Only in memory for this private session. Forgetting a decision lets the site ask again." :
        @"Sites can ask again after you forget a decision. Reload an open page to apply changes.";
    gPermissionStatus.stringValue = result;
}

static void LoadPermissionProfiles(void) {
    [gPermissionProfile removeAllItems];
    for (NSDictionary *profile in gProfiles) {
        NSString *scope = [profile[@"isIncognito"] boolValue] ? @"private" : ConversationString(profile, @"uuid");
        if (!scope.length) continue;
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:ProfileDisplayName(profile) action:nil keyEquivalent:@""];
        item.representedObject = scope;
        [gPermissionProfile.menu addItem:item];
        if ([profile[@"id"] isEqual:gSpace[@"profileId"]]) [gPermissionProfile selectItem:item];
    }
    if (gAgentPermissionScope.length) {
        NSMenuItem *agent = [[NSMenuItem alloc] initWithTitle:@"Agent" action:nil keyEquivalent:@""];
        agent.representedObject = gAgentPermissionScope;
        [gPermissionProfile.menu addItem:agent];
    }
    RefreshSitePermissions(nil);
}

- (void)permissionChange:(NSNotification *)notice {
    if (gPermissionPanel.visible && [gPermissionProfile.selectedItem.representedObject isEqual:notice.object])
        RefreshSitePermissions(@"Site permissions changed. Reload an open page to apply changes.");
}
- (void)permissionProfileChanged:(id)sender { RefreshSitePermissions(nil); }
- (void)forgetSitePermission:(id)sender {
    NSString *scope = gPermissionProfile.selectedItem.representedObject;
    NSDictionary *item = gPermissionSite.selectedItem.representedObject;
    if (!scope.length || !item) return;
    BOOL all = sender == gPermissionClear;
    NSArray *rows = all ? gPermissionRows : @[item];
    NSAlert *alert = [NSAlert new];
    alert.messageText = all ? [NSString stringWithFormat:@"Forget all site decisions for %@?", gPermissionProfile.titleOfSelectedItem] :
        [NSString stringWithFormat:@"Forget the %@ decision for %@?", BNKPermissionLabel(item[@"kind"]).lowercaseString, item[@"origin"]];
    alert.informativeText = @"Sites will be able to ask for access again. This leaves other profiles and macOS privacy settings unchanged.";
    [alert addButtonWithTitle:all ? @"Forget All" : @"Forget"].hasDestructiveAction = YES;
    [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:gPermissionPanel completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn || ![scope isEqual:gPermissionProfile.selectedItem.representedObject]) return;
        BOOL changed = BNKForgetSitePermissions(SitePermissionPath(),scope,rows);
        RefreshSitePermissions(changed ? @"Decision removed. Reload the page to let the site ask again." :
            @"The decisions changed or couldn’t be saved. Check the current list and try again.");
    }];
}
- (void)closePermissions:(id)sender {
    [gPermissionPanel orderOut:nil];
    [gPermissionSite removeAllItems];
    gPermissionRows = nil;
}
- (void)showPermissions:(id)sender {
    if (!gPermissionPanel) {
        gPermissionPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 545, 240)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        gPermissionPanel.minSize = NSMakeSize(490, 265);
        gPermissionPanel.title = @"Site Permissions";
        gPermissionPanel.releasedWhenClosed = NO;
        NSView *root = gPermissionPanel.contentView;
        NSTextField *profile = [NSTextField labelWithString:@"Profile"];
        NSTextField *site = [NSTextField labelWithString:@"Saved decisions"];
        gPermissionProfile = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        gPermissionSite = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        gPermissionProfile.accessibilityLabel = @"Permission profile";
        gPermissionSite.accessibilityLabel = @"Saved site permission";
        gPermissionProfile.target = self;
        gPermissionProfile.action = @selector(permissionProfileChanged:);
        gPermissionStatus = [NSTextField wrappingLabelWithString:@""];
        gPermissionStatus.textColor = NSColor.secondaryLabelColor;
        gPermissionStatus.font = [NSFont systemFontOfSize:12];
        gPermissionForget = [NSButton buttonWithTitle:@"Forget Decision…" target:self action:@selector(forgetSitePermission:)];
        gPermissionClear = [NSButton buttonWithTitle:@"Clear All…" target:self action:@selector(forgetSitePermission:)];
        NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(closePermissions:)];
        done.keyEquivalent = @"\033";
        for (NSView *view in @[profile, site, gPermissionProfile, gPermissionSite, gPermissionStatus, gPermissionForget, gPermissionClear, done]) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            [root addSubview:view];
        }
        for (NSView *view in @[profile,site,gPermissionProfile,gPermissionSite,gPermissionStatus]) {
            [view.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20].active = YES;
            [view.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-20].active = YES;
            [view setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        }
        [NSLayoutConstraint activateConstraints:@[
            [profile.topAnchor constraintEqualToAnchor:root.topAnchor constant:16],
            [gPermissionProfile.topAnchor constraintEqualToAnchor:profile.bottomAnchor constant:4],
            [site.topAnchor constraintEqualToAnchor:gPermissionProfile.bottomAnchor constant:14],
            [gPermissionSite.topAnchor constraintEqualToAnchor:site.bottomAnchor constant:4],
            [gPermissionStatus.topAnchor constraintEqualToAnchor:gPermissionSite.bottomAnchor constant:8],
            [gPermissionForget.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:18],
            [gPermissionForget.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-16],
            [gPermissionClear.leadingAnchor constraintEqualToAnchor:gPermissionForget.trailingAnchor constant:6],
            [gPermissionClear.centerYAnchor constraintEqualToAnchor:gPermissionForget.centerYAnchor],
            [done.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-18],
            [done.centerYAnchor constraintEqualToAnchor:gPermissionForget.centerYAnchor],
        ]];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(permissionChange:) name:BNKSitePermissionChanged object:nil];
    }
    LoadPermissionProfiles();
    if (sender == gSiteButton) {
        NSString *origin = gRecentPermission[@"origin"] ?: WebOrigin(gViews[gActiveTab].URL);
        for (NSMenuItem *entry in gPermissionSite.itemArray) {
            NSDictionary *row = entry.representedObject;
            if (![row[@"origin"] isEqual:origin]) continue;
            [gPermissionSite selectItem:entry];
            if ([row[@"kind"] isEqual:gRecentPermission[@"permission_kind"]]) break;
        }
    }
    [gPermissionPanel center];
    [gPermissionPanel makeKeyAndOrderFront:nil];
}

- (void)showSettings:(id)sender {
    if (!gSettingsPanel) {
        gSettingsPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 560, 290)
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
            backing:NSBackingStoreBuffered defer:NO];
        gSettingsPanel.title = @"Settings";
        gSettingsPanel.releasedWhenClosed = NO;
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 560, 290)];
        gSettingsPanel.contentView = root;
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
        gSettingsSearchField = [[NSTextField alloc] initWithFrame:NSZeroRect];
        gSettingsSearchField.placeholderString = @"https://duckduckgo.com/?q=%s";
        gSettingsZoomField = [[NSTextField alloc] initWithFrame:NSZeroRect];
        gSettingsZoomField.placeholderString = @"1.0";
        gSettingsDownloadField = [[NSTextField alloc] initWithFrame:NSZeroRect];
        gSettingsDownloadField.placeholderString = @"Default Downloads folder";
        NSButton *chooseButton = [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(settingsChooseDownload:)];
        chooseButton.bezelStyle = NSBezelStyleTexturedRounded;
        for (NSView *field in @[gSettingsSearchField, gSettingsZoomField, gSettingsDownloadField, chooseButton]) {
            field.translatesAutoresizingMaskIntoConstraints = NO;
            [root addSubview:field];
        }
        gSettingsRestoreCheckbox = [NSButton checkboxWithTitle:@"Restore previous session on launch" target:nil action:nil];
        gSettingsRestoreCheckbox.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:gSettingsRestoreCheckbox];
        NSButton *sites = [NSButton buttonWithTitle:@"Site Permissions…" target:self action:@selector(showPermissions:)];
        sites.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:sites];
        [sites.leadingAnchor constraintEqualToAnchor:gSettingsRestoreCheckbox.leadingAnchor].active = YES;
        [sites.topAnchor constraintEqualToAnchor:gSettingsRestoreCheckbox.bottomAnchor constant:18].active = YES;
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
            [gSettingsSearchField.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:156],
            [gSettingsSearchField.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [gSettingsSearchField.topAnchor constraintEqualToAnchor:root.topAnchor constant:14],
            [gSettingsSearchField.heightAnchor constraintEqualToConstant:24],
            [gSettingsZoomField.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:156],
            [gSettingsZoomField.topAnchor constraintEqualToAnchor:root.topAnchor constant:58],
            [gSettingsZoomField.widthAnchor constraintEqualToConstant:100],
            [gSettingsZoomField.heightAnchor constraintEqualToConstant:24],
            [gSettingsDownloadField.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:156],
            [gSettingsDownloadField.trailingAnchor constraintEqualToAnchor:chooseButton.leadingAnchor constant:-8],
            [gSettingsDownloadField.topAnchor constraintEqualToAnchor:root.topAnchor constant:102],
            [gSettingsDownloadField.heightAnchor constraintEqualToConstant:24],
            [chooseButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [chooseButton.centerYAnchor constraintEqualToAnchor:gSettingsDownloadField.centerYAnchor],
            [chooseButton.widthAnchor constraintEqualToConstant:84],
            [gSettingsRestoreCheckbox.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:156],
            [gSettingsRestoreCheckbox.topAnchor constraintEqualToAnchor:root.topAnchor constant:150],
            [saveButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [saveButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-14],
            [saveButton.widthAnchor constraintEqualToConstant:80],
            [cancelButton.trailingAnchor constraintEqualToAnchor:saveButton.leadingAnchor constant:-8],
            [cancelButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-14],
            [cancelButton.widthAnchor constraintEqualToConstant:80],
        ]];
    }
    gSettingsSearchField.stringValue = SettingsString(@"searchTemplate", @"https://duckduckgo.com/?q=%s");
    gSettingsZoomField.stringValue = [NSString stringWithFormat:@"%.2f", SettingsDefaultZoom()];
    id d = gSettings[@"downloadDir"];
    gSettingsDownloadField.stringValue = [d isKindOfClass:NSString.class] ? d : @"";
    BOOL restore = YES;
    id r = gSettings[@"restoreSessionOnLaunch"];
    if ([r isKindOfClass:NSNumber.class]) restore = [r boolValue];
    gSettingsRestoreCheckbox.state = restore ? NSControlStateValueOn : NSControlStateValueOff;
    [gSettingsPanel center];
    [gSettingsPanel makeKeyAndOrderFront:nil];
    [gSettingsPanel makeFirstResponder:gSettingsSearchField];
}
- (void)showLibrary:(id)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Library"];
    NSMenuItem *h = [[NSMenuItem alloc] initWithTitle:@"History" action:@selector(showHistory:) keyEquivalent:@""];
    h.target = self;
    [menu addItem:h];
    NSMenuItem *b = [[NSMenuItem alloc] initWithTitle:@"Bookmarks" action:@selector(showBookmarks:) keyEquivalent:@""];
    b.target = self;
    [menu addItem:b];
    NSMenuItem *d = [[NSMenuItem alloc] initWithTitle:@"Downloads" action:@selector(showDownloads:) keyEquivalent:@""];
    d.target = self;
    [menu addItem:d];
    NSMenuItem *wk = [[NSMenuItem alloc] initWithTitle:@"Work…" action:@selector(showWork:) keyEquivalent:@""];
    wk.target = self;
    [menu addItem:wk];
    NSMenuItem *sv = [[NSMenuItem alloc] initWithTitle:@"Saved…" action:@selector(showSaved:) keyEquivalent:@""];
    sv.target = self;
    [menu addItem:sv];
    NSButton *button = (NSButton *)sender;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, button.bounds.size.height) inView:button];
}
- (void)showHistory:(id)sender { [self openLibraryKind:@"history"]; }
- (void)showBookmarks:(id)sender { [self openLibraryKind:@"bookmarks"]; }
- (void)showDownloads:(id)sender { [self openLibraryKind:@"downloads"]; }
- (void)showWork:(id)sender { [self openLibraryKind:@"work"]; }
- (void)showSaved:(id)sender { [self openLibraryKind:@"saved"]; }
- (void)openSavedConversation:(NSDictionary *)thread {
    if (!thread) return;
    [gLibraryPanel orderOut:nil];
    RestoreSavedConversationThread(thread);
}
- (void)switchAgentView:(id)sender {
    BOOL work = gWorkSwitcher.selectedSegment == 1;
    gChatScroll.hidden = work;
    gSideWork.hidden = !work;
    if (work && !ActiveProfileIncognito()) SyncWorkInbox(YES);
    UpdateSideWork();
}
- (void)selectSideWork:(id)sender {
    [gSideWorkText.textStorage setAttributedString:WorkDetail(gSideWorkPicker.selectedItem.representedObject, YES)];
    [gSideWorkText scrollRangeToVisible:NSMakeRange(0, 0)];
}
- (void)reviewSideWork:(NSButton *)sender {
    NSDictionary *item = gSideWorkPicker.selectedItem.representedObject;
    NSString *state = ConversationString(item, @"state");
    if (!item) return;
    NSMenu *menu = [NSMenu new];
    for (NSArray *choice in @[@[@"Approve", @"approved", @"readyForReview"],
            @[@"Request Changes…", @"changesRequested", @"readyForReview"],
            @[@"Discard…", @"discarded", @"drafted", @"running", @"readyForReview", @"changesRequested"],
            @[@"Done", @"done", @"approved", @"changesRequested", @"discarded"]]) {
        if (![choice containsObject:state]) continue;
        NSMenuItem *option = [menu addItemWithTitle:choice[0] action:@selector(sideVerdict:) keyEquivalent:@""];
        option.target = self;
        option.representedObject = @{@"claim":item, @"decision":choice[1]};
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Open in Library…" action:@selector(openSideClaim:) keyEquivalent:@""].target = self;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.bounds.size.height) inView:sender];
}
- (void)sideVerdict:(NSMenuItem *)option {
    NSDictionary *selection = option.representedObject;
    [self reviewItem:selection[@"claim"] decision:selection[@"decision"]
        label:[option.title stringByReplacingOccurrencesOfString:@"…" withString:@""] window:gWindow];
}
- (void)openSideClaim:(id)sender {
    NSString *wid = [gSideWorkPicker.selectedItem.representedObject objectForKey:@"id"];
    gLibraryQuery = @"";
    [self showWork:nil];
    for (NSUInteger i = 0; i < gLibraryRows.count; i++) {
        if ([wid isEqual:gLibraryRows[i][@"id"]]) {
            [gLibraryTable selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
            [gLibraryTable scrollRowToVisible:i];
            break;
        }
    }
}
- (void)keepReply:(id)sender {
    if (gUiRequest || gPendingReview || ![gPageThreadTabId isEqual:gActiveTab]) return;
    NSDictionary *turn = LatestAnswer(PageSessionRecordForTab(gActiveTab)[@"turns"]);
    if (!gLatestAnswerId.length || ![turn[@"id"] isEqual:gLatestAnswerId]) { RefreshPageThreadPanel(); return; }
    BOOL private = ActiveProfileIncognito();
    NSString *page = [@"ps_" stringByAppendingString:gActiveTab];
    NSAlert *alert = [NSAlert new];
    alert.messageText = private ? @"Keep this reply in the private tab?" : @"Keep this reply in Work?";
    alert.informativeText = private ? @"Closing the tab discards the reply and any review." :
        @"The work inbox saves your question as a title and the latest reply as an unverified claim on this Mac. The page excerpt is excluded.";
    [alert addButtonWithTitle:@"Keep Reply"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:gPageThreadPanel completionHandler:^(NSModalResponse result) {
        if (result != NSAlertFirstButtonReturn) return;
        if (![page isEqual:[@"ps_" stringByAppendingString:gActiveTab ?: @""]] || gUiRequest || gPendingReview ||
            ![turn isEqual:LatestAnswer(PageSessionRecordForTab(gActiveTab)[@"turns"])]) {
            ShowError(@"The reply or tab changed. Read it again before keeping it."); return;
        }
        NSString *title = TruncateText(ConversationString(turn, @"question"), 200);
        NSDictionary *request = @{@"kind":@"keep_reply", @"turn":turn[@"id"], @"tab":gActiveTab,
            @"author":ConversationString(turn, @"recipientSessionID"), @"title":title,
            @"answer":ConversationString(turn, @"answer"), @"is_private":@(private)};
        gPendingReview = @{@"keep":@YES, @"page":page};
        gUiRequest = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    }];
}
- (void)dismissWork:(id)sender { SyncWorkInbox(YES); }
- (void)showCompleted:(id)sender { RefreshLibraryTable(); }
- (void)submitWorkReview:(NSString *)decision label:(NSString *)label {
    [self reviewItem:DisplayedWork() decision:decision label:label window:gLibraryPanel];
}
- (void)reviewItem:(NSDictionary *)item decision:(NSString *)decision label:(NSString *)label window:(NSWindow *)host {
    if (!item || gUiRequest || gPendingReview || gWorkLoadError || gReviewSheet) return;
    NSString *page = [@"ps_" stringByAppendingString:gActiveTab ?: @""];
    BOOL private = [item[@"isPrivate"] boolValue];
    NSAlert *sheet = [NSAlert new];
    gReviewSheet = sheet;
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
    [sheet addButtonWithTitle:@"Cancel"];
    [sheet beginSheetModalForWindow:host completionHandler:^(NSModalResponse result) {
        gReviewSheet = nil;
        if (result != NSAlertFirstButtonReturn) return;
        if (gUiRequest || gPendingReview || (private && ![gPrivateWork[page] containsObject:item])) {
            ShowError(@"The work changed. Review the current claim and try again.");
            return;
        }
        NSMutableDictionary *request = [@{@"id":item[@"id"], @"author":item[@"authorSessionID"] ?: @"",
            @"decision":decision, @"note":note.stringValue, @"expected_revision":item[@"revision"],
            @"claim_revision":item[@"claimRevision"] ?: item[@"revision"]} mutableCopy];
        if (private) request[@"private_item"] = item;
        gPendingReview = @{@"item":item, @"page":page};
        gUiRequest = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    }];
}
- (void)workCheckResult:(id)sender {
    if ([DisplayedWork()[@"isPrivate"] boolValue]) return;
    NSInteger row = gLibraryTable.selectedRow;
    if (row < 0 || (NSUInteger)row >= gLibraryRows.count) return;
    NSDictionary *item = gLibraryRows[(NSUInteger)row];
    NSString *wid = [item[@"id"] isKindOfClass:NSString.class] ? item[@"id"] : @"";
    if (!wid.length) return;
    gObservationWorkId = wid;
    if (!gObservationPanel) {
        gObservationPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 580, 520)
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
            backing:NSBackingStoreBuffered defer:NO];
        gObservationPanel.title = @"Check Result";
        gObservationPanel.releasedWhenClosed = NO;
        gObservationPanel.minSize = NSMakeSize(460, 360);
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 580, 520)];
        gObservationPanel.contentView = root;
        gObservationClaim = [NSTextField labelWithString:@""];
        gObservationClaim.translatesAutoresizingMaskIntoConstraints = NO;
        gObservationClaim.lineBreakMode = NSLineBreakByWordWrapping;
        gObservationClaim.maximumNumberOfLines = 5;
        gObservationClaim.cell.wraps = YES;
        gObservationClaim.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
        gObservationClaim.textColor = NSColor.labelColor;
        [gObservationClaim setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [root addSubview:gObservationClaim];
        gObservationPhrase = [[NSTextField alloc] initWithFrame:NSZeroRect];
        gObservationPhrase.translatesAutoresizingMaskIntoConstraints = NO;
        gObservationPhrase.placeholderString = @"Exact confirmation phrase (optional)";
        [gObservationPhrase setAccessibilityLabel:@"Exact confirmation phrase"];
        [root addSubview:gObservationPhrase];
        NSButton *checkButton = [NSButton buttonWithTitle:@"Check Result" target:self action:@selector(runWorkCheck:)];
        checkButton.bezelStyle = NSBezelStyleTexturedRounded;
        checkButton.translatesAutoresizingMaskIntoConstraints = NO;
        checkButton.keyEquivalent = @"\r";
        [root addSubview:checkButton];
        gObservationStatus = [NSTextField labelWithString:@""];
        gObservationStatus.translatesAutoresizingMaskIntoConstraints = NO;
        gObservationStatus.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        gObservationStatus.textColor = NSColor.secondaryLabelColor;
        gObservationStatus.lineBreakMode = NSLineBreakByTruncatingTail;
        [root addSubview:gObservationStatus];
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.borderType = NSBezelBorder;
        gObservationText = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 548, 320)];
        gObservationText.editable = NO;
        gObservationText.selectable = YES;
        gObservationText.richText = NO;
        gObservationText.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
        gObservationText.textColor = NSColor.labelColor;
        gObservationText.backgroundColor = NSColor.textBackgroundColor;
        gObservationText.textContainerInset = NSMakeSize(8, 8);
        gObservationText.autoresizingMask = NSViewWidthSizable;
        gObservationText.verticallyResizable = YES;
        gObservationText.horizontallyResizable = NO;
        gObservationText.textContainer.widthTracksTextView = YES;
        [gObservationText setAccessibilityLabel:@"Check result observations"];
        scroll.documentView = gObservationText;
        [root addSubview:scroll];
        NSButton *closeButton = [NSButton buttonWithTitle:@"Close" target:self action:@selector(closeObservation:)];
        closeButton.bezelStyle = NSBezelStyleTexturedRounded;
        closeButton.translatesAutoresizingMaskIntoConstraints = NO;
        closeButton.keyEquivalent = @"\e";
        [root addSubview:closeButton];
        [NSLayoutConstraint activateConstraints:@[
            [gObservationClaim.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [gObservationClaim.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [gObservationClaim.topAnchor constraintEqualToAnchor:root.topAnchor constant:14],
            [gObservationPhrase.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [gObservationPhrase.topAnchor constraintEqualToAnchor:gObservationClaim.bottomAnchor constant:12],
            [gObservationPhrase.heightAnchor constraintEqualToConstant:24],
            [checkButton.leadingAnchor constraintEqualToAnchor:gObservationPhrase.trailingAnchor constant:8],
            [checkButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [checkButton.centerYAnchor constraintEqualToAnchor:gObservationPhrase.centerYAnchor],
            [checkButton.widthAnchor constraintEqualToConstant:120],
            [gObservationStatus.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [gObservationStatus.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [gObservationStatus.topAnchor constraintEqualToAnchor:gObservationPhrase.bottomAnchor constant:10],
            [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
            [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [scroll.topAnchor constraintEqualToAnchor:gObservationStatus.bottomAnchor constant:8],
            [scroll.bottomAnchor constraintEqualToAnchor:closeButton.topAnchor constant:-10],
            [closeButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
            [closeButton.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12],
            [closeButton.widthAnchor constraintEqualToConstant:80],
        ]];
    }
    NSDictionary *work = FindWorkItem(wid);
    NSMutableDictionary *existing = WorkObservationForWork(work);
    NSString *existingPhrase = [existing[@"checkedPhrase"] isKindOfClass:NSString.class] ? existing[@"checkedPhrase"] : @"";
    gObservationPhrase.stringValue = existingPhrase;
    RefreshObservationPanel();
    [gObservationPanel center];
    [gObservationPanel makeKeyAndOrderFront:nil];
}
- (void)runWorkCheck:(id)sender {
    NSString *wid = gObservationWorkId ?: @"";
    if (!wid.length) return;
    NSDictionary *item = FindWorkItem(wid);
    if (!item) { RefreshObservationPanel(); return; }
    NSString *generation = WorkGeneration(item);
    if (!gWorkObservationTokens) gWorkObservationTokens = [NSMutableDictionary dictionary];
    NSNumber *token = @([gWorkObservationTokens[wid] integerValue] + 1);
    gWorkObservationTokens[wid] = token;
    NSString *rawPhrase = gObservationPhrase.stringValue ?: @"";
    NSString *phrase = rawPhrase.length > 500 ? TruncateText(rawPhrase, 500) : rawPhrase;
    NSNumber *now = @([[NSDate date] timeIntervalSince1970]);
    NSMutableDictionary *obs = [@{
        @"workId": wid,
        @"generation": generation,
        @"checkedPhrase": phrase,
        @"checkedAt": now,
        @"referencedCount": @0,
        @"pages": [NSMutableArray array],
        @"note": @""
    } mutableCopy];
    if ([item[@"isPrivate"] boolValue]) {
        obs[@"note"] = @"Private work items are not checked.";
        StoreWorkObservation(wid, obs);
        RefreshObservationPanel();
        return;
    }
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
        RefreshObservationPanel();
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
        if (!latest || ![WorkGeneration(latest) isEqual:generation]) return;
        NSMutableArray *finalPages = [NSMutableArray array];
        for (id page in slots) if ([page isKindOfClass:NSDictionary.class]) [finalPages addObject:page];
        obs[@"pages"] = finalPages;
        StoreWorkObservation(wid, obs);
        if (gObservationPanel.visible && [gObservationWorkId isEqual:wid]) RefreshObservationPanel();
    };
    NSString *script = @"(function(){var t=document.body?(document.body.innerText||''):'';var cap=t.slice(0,8000);return JSON.stringify({url:location.href||'',title:document.title||'',text:cap,truncated:t.length>8000,total:t.length,ready:document.readyState||''});})()";
    for (NSUInteger i = 0; i < limit; i++) {
        NSString *tid = tabIds[i];
        NSNumber *capturedAt = @([[NSDate date] timeIntervalSince1970]);
        NSDictionary *owner = FindTabOwner(tid);
        if (!owner) {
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
        if (!web) {
            slots[i] = @{@"tabId": tid, @"status": @"unavailable", @"reason": @"The page is not loaded in this window.", @"capturedAt": capturedAt};
            pending -= 1;
            continue;
        }
        NSString *expectedProfile = owner[@"profileId"] ?: @"";
        NSString *expectedSpace = owner[@"spaceId"] ?: @"";
        NSString *beforeURL = web.URL.absoluteString ?: @"";
        BOOL wasLoading = web.loading;
        [web evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSNumber *doneAt = @([[NSDate date] timeIntervalSince1970]);
                NSDictionary *page = nil;
                NSDictionary *nowOwner = FindTabOwner(tid);
                WKWebView *nowWeb = gViews[tid];
                BOOL sameOwner = nowOwner && [nowOwner[@"profileId"] ?: @"" isEqual:expectedProfile] &&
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
                        NSString *title = [parsed[@"title"] isKindOfClass:NSString.class] ? parsed[@"title"] : @"";
                        NSString *text = [parsed[@"text"] isKindOfClass:NSString.class] ? parsed[@"text"] : @"";
                        NSString *nowURL = nowWeb.URL.absoluteString ?: @"";
                        BOOL readyLoading = [parsed[@"ready"] isEqual:@"loading"];
                        BOOL urlChanged = (beforeURL.length && url.length && ![beforeURL isEqualToString:url]) ||
                            (beforeURL.length && nowURL.length && ![beforeURL isEqualToString:nowURL]);
                        if (wasLoading || nowWeb.loading || readyLoading || urlChanged) {
                            page = @{@"tabId": tid, @"status": @"changed", @"reason": @"The page was loading or changed address while it was being read.", @"capturedAt": doneAt};
                        } else {
                            if (text.length > 8000) text = TruncateText(text, 8000);
                            BOOL truncated = [parsed[@"truncated"] boolValue] || text.length >= 8000;
                            NSNumber *matched = nil;
                            if (phrase.length) matched = @([text containsString:phrase]);
                            NSMutableDictionary *pm = [@{
                                @"tabId": tid,
                                @"status": @"captured",
                                @"url": url,
                                @"title": title,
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
    if (gObservationPanel) [gObservationPanel orderOut:nil];
}
- (void)showPageThread:(id)sender {
    OpenPageThreadPanel();
}
- (void)shareTabWithAgent:(id)sender {
    if (!gActiveTab.length) return;
    NSArray *sessions = ConnectedAgentSessions();
    if (!sessions.count) {
        ShowError(@"Connect an agent session before sharing a tab.");
        return;
    }
    NSString *chosen = @"";
    NSString *tid = gActiveTab;
    NSString *origin = WebOrigin(gViews[tid].URL);
    {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Share This Tab with Agent Session";
        alert.informativeText = [NSString stringWithFormat:@"One session can read and act on this tab at %@. Take over or stop sharing at any time. Changing sites ends access.", origin];
        NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 320, 26) pullsDown:NO];
        for (NSDictionary *session in sessions) {
            NSString *sid = ConversationString(session, @"id");
            NSString *name = ConversationString(session, @"name");
            [popup addItemWithTitle:[NSString stringWithFormat:@"%@ — %@", name.length ? name : @"Agent", sid]];
            popup.lastItem.representedObject = sid;
        }
        alert.accessoryView = popup;
        [alert addButtonWithTitle:@"Share"];
        [alert addButtonWithTitle:@"Cancel"];
        if ([alert runModal] != NSAlertFirstButtonReturn) return;
        chosen = [popup.selectedItem.representedObject isKindOfClass:NSString.class] ? popup.selectedItem.representedObject : @"";
    }
    if (![gActiveTab isEqual:tid] || ![WebOrigin(gViews[tid].URL) isEqual:origin]) { ShowError(@"The page changed. Share the current page again."); return; }
    NSString *error = ShareActiveTabWithSession(chosen);
    if (error.length) ShowError(error);
}
- (void)takeOverTab:(id)sender {
    if (!ChangeSharedControl(gActiveTab, YES, nil)) ShowError(@"Could not take over the tab. Check sharing and try again.");
}
- (void)stopSharingTab:(id)sender {
    if (!StopSharingTab(gActiveTab)) ShowError(@"Could not stop sharing. Check the tab and try again.");
}
- (void)handbackTabWithNote:(id)sender {
    if (!gActiveTab.length) return;
    NSString *note = PromptForNote(@"Hand Back Tab", @"Add a note for the agent. It must read the page again before acting.");
    if (!note) return;
    if (!ChangeSharedControl(gActiveTab, NO, TruncateText(note, 2000))) ShowError(@"The share or website changed. Share the current page again.");
}
- (void)togglePauseAgentShares:(id)sender {
    if (!ToggleSharedPause()) ShowError(@"Could not change sharing. Try again.");
}
- (void)closePageThread:(id)sender {
    if (gPageThreadPanel) [gPageThreadPanel orderOut:nil];
}
- (void)followUp:(id)sender {
    if (![gPageThreadTabId isEqual:gActiveTab] || !gLatestAnswerId.length) return;
    NSDictionary *turn = LatestAnswer(PageSessionRecordForTab(gActiveTab)[@"turns"]);
    NSDictionary *ctx = turn[@"context"];
    NSString *recipient = ConversationString(turn, @"recipientSessionID");
    WKWebView *web = gViews[gActiveTab];
    NSUInteger intent = ++gCaptureIntent;
    if (![turn[@"id"] isEqual:gLatestAnswerId] || !PersonRecipient(recipient) || !web ||
        !CaptureCurrent(ctx, web, intent)) {
        ShowError(@"The page, reply or agent changed. Send a new question from the current page.");
        return;
    }
    BOOL revise = sender == gReviseButton;
    NSDictionary *revision = @{};
    if (revise) {
        NSRange range = gPageThreadText.selectedRange;
        if (!range.length || gLatestAnswerRange.location == NSNotFound ||
            !NSEqualRanges(NSIntersectionRange(range, gLatestAnswerRange), range) ||
            !NSEqualRanges([gPageThreadText.string rangeOfComposedCharacterSequencesForRange:range], range)) {
            ShowError(@"Select the passage you want to replace within the latest reply.");
            return;
        }
        revision = @{@"answerMode":@"replace_passage", @"revisionOf":turn[@"id"],
            @"targetQuote":[gPageThreadText.string substringWithRange:range],
            @"startUTF16":@(range.location - gLatestAnswerRange.location), @"lengthUTF16":@(range.length)};
    }
    NSString *question = PromptForText(revise ? @"Revise a passage" : @"Follow up on this reply",
        revise ? @"What should change in this passage?" : @"What else would you like to ask about this excerpt?", @"", @"Review…");
    if (!question.length) return;
    if ([question lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 8000) { ShowError(@"Shorten your question to 8,000 bytes."); return; }
    if (!CaptureCurrent(ctx, web, intent) || ![turn[@"id"] isEqual:LatestAnswer(PageSessionRecordForTab(gActiveTab)[@"turns"])[@"id"]]) {
        ShowError(@"The page or answer changed. Review the latest reply before asking again.");
        return;
    }
    [gPageThreadPanel orderOut:nil];
    ReviewPageRequest(question, recipient, revision, ctx, web, intent);
}
- (void)showCancelTurnMenu:(id)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Cancel Request"];
    NSDictionary *session = PageSessionRecordForTab(gPageThreadTabId ?: @"");
    NSArray *turns = [session[@"turns"] isKindOfClass:NSArray.class] ? session[@"turns"] : @[];
    for (NSDictionary *turn in turns) {
        if (![turn isKindOfClass:NSDictionary.class]) continue;
        NSString *state = ConversationString(turn, @"state");
        if (![state isEqualToString:@"pending"] && ![state isEqualToString:@"received"]) continue;
        NSString *tid = ConversationString(turn, @"id");
        if (!tid.length) continue;
        NSString *question = ConversationString(turn, @"question");
        NSString *title = question.length ? [NSString stringWithFormat:@"Cancel: %@", TruncateText(question, 60)] : @"Cancel waiting request";
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(cancelTurnFromMenu:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = tid;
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
    NSString *turnId = [sender isKindOfClass:NSMenuItem.class] ? ((NSMenuItem *)sender).representedObject : nil;
    if (![turnId isKindOfClass:NSString.class] || !turnId.length) return;
    NSString *error = CancelPersonTurn(turnId);
    if (error.length) ShowError(error);
    if (gTable) [gTable reloadData];
    RefreshPageThreadPanel();
}
- (void)workApprove:(id)sender { [self submitWorkReview:@"approved" label:@"Approve"]; }
- (void)workChanges:(id)sender { [self submitWorkReview:@"changesRequested" label:@"Request Changes"]; }
- (void)workDiscard:(id)sender { [self submitWorkReview:@"discarded" label:@"Discard"]; }
- (void)workDone:(id)sender { [self submitWorkReview:@"done" label:@"Done"]; }
- (void)handoff:(id)sender {
    if (!gActiveTab.length) return;
    NSString *tid = gActiveTab;
    NSDictionary *tab = TabForId(tid);
    if (gProfileUUID.length == 0 || !tab) { ShowError(@"Handoff requires a persistent profile tab"); return; }
    BOOL show = !gHandoffActive;
    WebCall(@"preview_handoff", @{@"tabId": tid, @"show": @(show)}, @"", ^(Object result) {
        if (result[@"error"]) { ShowError(result[@"error"]); return; }
        gHandoffActive = show;
        gHandoffButton.title = show ? @"Return from Handoff" : @"Handoff";
        if (!show) {
            NSView *view = BNKView(tid);
            if (view) {
                [view removeFromSuperview];
                gViews[tid] = (WKWebView *)view;
                TrackWebView(tid, (WKWebView *)view);
            }
        }
        AttachPaneItems();
        UpdateWindowTitle();
    });
}
- (void)showCookies:(id)sender {
    if (!gActiveTab.length) return;
    NSString *tid = gActiveTab;
    WebCall(@"preview_cookies", @{@"tabId": tid}, @"", ^(Object result) {
        NSDictionary *cookies = result[@"cookies"] ?: result;
        NSData *data = [NSJSONSerialization dataWithJSONObject:cookies options:NSJSONWritingPrettyPrinted error:nil];
        NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Cookies";
        alert.informativeText = text.length > 4000 ? [text substringToIndex:4000] : text;
        [alert addButtonWithTitle:@"Close"];
        [alert runModal];
    });
}
@end

static void SelectTab(NSString *tabId) {
    if (!tabId.length) return;
    if (gHandoffActive && gActiveTab.length && ![gActiveTab isEqual:tabId]) {
        NSString *old = gActiveTab;
        WebCall(@"preview_handoff", @{@"tabId": old, @"show": @NO}, @"", ^(Object result) {
            (void)result;
            NSView *view = BNKView(old);
            if (view) { [view removeFromSuperview]; gViews[old] = (WKWebView *)view; TrackWebView(old, (WKWebView *)view); }
            gHandoffActive = NO;
            gHandoffButton.title = @"Handoff";
        });
    }
    if (gChatInput) {
        if (gActiveTab.length && ![gActiveTab isEqualToString:tabId]) {
            if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
            gChatDrafts[gActiveTab] = gChatInput.stringValue ?: @"";
        }
        NSString *draft = gChatDrafts ? gChatDrafts[tabId] : nil;
        gChatInput.stringValue = [draft isKindOfClass:NSString.class] ? draft : @"";
    }
    if (![gActiveTab isEqual:tabId]) { gChatRaw = nil; gCaptureIntent++; }
    gActiveTab = tabId;
    RefreshWorkScope();
    RefreshChatPane();
    NSDictionary *tab = TabForId(tabId);
    if (gActivePane.length && tab) gPaneItems[gActivePane] = tabId;
    gUpdating = YES;
    NSUInteger row = NSNotFound;
    for (NSUInteger i = 0; i < gTabs.count; i++) {
        if ([gTabs[i][@"id"] isEqual:tabId]) { row = i; break; }
    }
    if (row != NSNotFound) [gTable selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    gUpdating = NO;
    AttachPaneItems();
    UpdateAddress();
    UpdateWindowTitle();
    UpdateNavigationBanner();
    UpdateControlAvailability();
    RefreshChatContextStrip();
    UpdateChatSaveButton();
}

static void AssignTabToPane(NSString *paneId, NSString *tabId) {
    if (!paneId.length || !tabId.length || !TabForId(tabId)) return;
    if (!gPaneViews[paneId]) return;
    NSString *targetItem = gPaneItems[paneId] ?: @"";
    NSString *sourcePane = nil;
    for (NSString *pid in gPaneItems.allKeys) {
        if ([pid isEqual:paneId]) continue;
        if ([gPaneItems[pid] isEqual:tabId]) { sourcePane = pid; break; }
    }
    if (sourcePane.length) {
        gPaneItems[sourcePane] = targetItem;
    } else {
        for (NSString *pid in gPaneItems.allKeys) {
            if (![pid isEqual:paneId] && [gPaneItems[pid] isEqual:tabId]) gPaneItems[pid] = @"";
        }
    }
    gPaneItems[paneId] = tabId;
    gActivePane = paneId;
    SelectTab(tabId);
}

static void SplitActive(BOOL rowSplit) {
    if (!gActivePane.length || !gPaneViews[gActivePane]) {
        ShowError(@"Select a pane to split");
        return;
    }
    static NSInteger splitCounter = 0;
    splitCounter++;
    NSString *tid = [NSString stringWithFormat:@"ui_%d_split_%ld", (int)getpid(), (long)splitCounter];
    NSString *newPane = [@"pn_" stringByAppendingString:tid];
    WKWebView *current = gActiveTab ? gViews[gActiveTab] : nil;
    NSString *url = current.URL.absoluteString ?: TabForId(gActiveTab)[@"url"] ?: @"about:blank";
    NSMutableDictionary *args = [NSMutableDictionary dictionaryWithDictionary:@{@"url": url, @"tabId": tid, @"offscreen": @YES, @"width": @1024, @"height": @768, @"downloadDirectory": DownloadsDirectory()}];
    if (gProfileUUID.length) args[@"profile"] = gProfileUUID;
    AttachPermissionArgs(args);
    NSString *targetPane = gActivePane;
    WebCall(@"preview_open", args, @"", ^(Object result) {
        if (result[@"error"]) { ShowError(result[@"error"]); return; }
        NSView *view = BNKView(tid);
        if (!view) { ShowError(@"Missing native view"); return; }
        [view removeFromSuperview];
        [view.window close];
        gViews[tid] = (WKWebView *)view;
        TrackWebView(tid, (WKWebView *)view);
        ApplyDefaultZoom((WKWebView *)view);
        SetupDownloadCapture(tid);
        NSMutableDictionary *tab = [NSMutableDictionary dictionaryWithDictionary:@{@"id": tid, @"title": @"New Tab", @"url": url, @"pinned": @NO, @"existing": @NO}];
        [gTabs addObject:tab];
        [gNewIds addObject:tid];
        gPaneItems[newPane] = tid;
        static NSInteger splitIdCounter = 0;
        gLayout = InsertSplit(gLayout ?: @{@"kind": @"pane", @"paneID": targetPane}, targetPane, newPane, rowSplit, &splitIdCounter);
        gSpace[@"layout"] = gLayout;
        CreatePaneView(newPane);
        gActivePane = newPane;
        AttachPaneItems();
        [gTable reloadData];
        SelectTab(tid);
    });
}

static void EnsureSpaceTabs(void (^done)(void)) {
    NSMutableArray<NSDictionary *> *missing = [NSMutableArray array];
    for (NSDictionary *tab in gTabs) {
        NSString *tid = tab[@"id"];
        if (tid.length && !gViews[tid]) [missing addObject:tab];
    }
    if (!missing.count) { done(); return; }
    __block NSInteger pending = (NSInteger)missing.count;
    __block BOOL finished = NO;
    for (NSDictionary *tab in missing) {
        NSString *tid = tab[@"id"];
        NSString *url = tab[@"url"] ?: @"about:blank";
        NSMutableDictionary *args = [NSMutableDictionary dictionaryWithDictionary:@{@"url": url, @"tabId": tid, @"offscreen": @YES, @"width": @1024, @"height": @768, @"downloadDirectory": DownloadsDirectory()}];
        if (gProfileUUID.length) args[@"profile"] = gProfileUUID;
        AttachPermissionArgs(args);
        WebCall(@"preview_open", args, @"", ^(Object result) {
            if (result[@"error"]) { ShowError(result[@"error"]); }
            else {
                NSView *view = BNKView(tid);
                if (view) {
                    [view removeFromSuperview];
                    [view.window close];
                    WKWebView *web = (WKWebView *)view;
                    web.frame = NSMakeRect(0, 0, 100, 100);
                    gViews[tid] = web;
                    TrackWebView(tid, web);
                    ApplyDefaultZoom(web);
                    SetupDownloadCapture(tid);
                }
            }
            pending--;
            if (pending <= 0 && !finished) { finished = YES; done(); }
        });
    }
}

static void BuildAndSelectForSpace(void) {
    BuildPaneHost();
    [gTable reloadData];
    NSString *preferred = gSpace[@"active"] ?: @"";
    if (preferred.length && TabForId(preferred)) SelectTab(preferred);
    else if (gTabs.count) SelectTab(gTabs[0][@"id"]);
    else { gActiveTab = nil; AttachPaneItems(); UpdateAddress(); UpdateWindowTitle(); UpdateControlAvailability(); UpdateChatSaveButton(); }
    RefreshChatContextStrip();
    UpdateProfilePopup();
}

static void SwitchToSpace(NSMutableDictionary *space) {
    if (!space || space == gSpace) return;
    SaveActiveSpaceState();
    if (gActiveTab.length && gChatInput) {
        if (!gChatDrafts) gChatDrafts = [NSMutableDictionary dictionary];
        gChatDrafts[gActiveTab] = gChatInput.stringValue ?: @"";
    }
    ClearPagePresentation();
    if (ActiveProfileIncognito() && [gLibraryKind isEqual:@"work"]) {
        gLibraryQuery = @"";
        if (gReviewSheet) [gReviewSheet.window.sheetParent endSheet:gReviewSheet.window returnCode:NSAlertSecondButtonReturn];
    }
    gSpace = space;
    gTabs = gSpace[@"tabs"];
    gPaneItems = gSpace[@"panes"];
    gLayout = gSpace[@"layout"] ?: @{@"kind": @"pane", @"paneID": @"pn_main"};
    gProfileUUID = gSpace[@"profileUUID"] ?: @"";
    gNewIds = gSpace[@"newIds"];
    gClosedIds = gSpace[@"closedIds"];
    gActiveTab = nil;
    RefreshWorkScope();
    gActivePane = gSpace[@"activePane"] ?: gPaneItems.allKeys.firstObject ?: @"";
    if (!gPaneItems.count) {
        NSString *pid = gActivePane.length ? gActivePane : @"pn_main";
        gPaneItems[pid] = @"";
        gLayout = @{@"kind": @"pane", @"paneID": pid};
        gActivePane = pid;
    }
    gHandoffActive = NO;
    gHandoffButton.title = @"Handoff";
    EnsureSpaceTabs(^{
        BuildAndSelectForSpace();
    });
}

static NSButton *ToolbarIconButton(NSString *symbol, NSString *label, id target, SEL action) {
    NSImage *image = SymbolImage(symbol, label, 13, NSFontWeightMedium, NSColor.controlTextColor);
    NSButton *button = [NSButton buttonWithImage:image target:target action:action];
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.imagePosition = NSImageOnly;
    button.toolTip = label;
    [button setAccessibilityLabel:label];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.widthAnchor constraintEqualToConstant:26].active = YES;
    [button.heightAnchor constraintEqualToConstant:28].active = YES;
    return button;
}

static void ShutdownAgentProxy(void) {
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
    if (!sid.length || [LoadCooperationRoot()[@"agentsPaused"] boolValue]) return nil;
    BOOL connected = NO;
    for (NSDictionary *s in ConnectedAgentSessions()) {
        if ([s[@"id"] isEqual:sid] && CanAnswerQuestions(s)) { connected = YES; break; }
    }
    if (!connected) return nil;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if ([op isEqual:@"reply"]) {
        NSDictionary *event = gPrivateQuestions[key];
        if (![event[@"sessionID"] isEqual:sid] || [event[@"expiresAt"] doubleValue] <= now) return @{@"cancelled":@YES};
        if (!event[@"reply"]) return @{};
        [gPrivateQuestions removeObjectForKey:key];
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
            if ([page[@"tabId"] isEqual:gActiveTab]) RefreshWorkScope();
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
        for (NSDictionary *turn in turns) ObserveSetupReply(turn);
        PageRequestsChanged();
        return @{@"accepted":@YES};
    }
    return [op isEqual:@"notify"] ? @{@"ids":pending} : nil;
}

static BOOL AgentProxyAllowedCall(NSString *name) {
    static NSArray<NSString *> *allowed = nil;
    if (!allowed) {
        allowed = @[@"preview_status", @"preview_text", @"preview_snapshot", @"preview_act",
                    @"preview_wait_for", @"preview_navigate", @"preview_back", @"preview_forward",
                    @"preview_reload", @"preview_stop", @"preview_zoom", @"preview_trace",
                    @"preview_capture", @"preview_evaluate", @"preview_events", @"preview_dialog",
                    @"preview_dialog_resolve", @"preview_surfaces", @"preview_cancel_surface"];
    }
    return [allowed containsObject:name ?: @""];
}

static void AgentProxySendAndClose(int fd, NSDictionary *response) {
    NSData *body = [NSJSONSerialization dataWithJSONObject:response ?: @{} options:0 error:nil];
    NSMutableData *line = [NSMutableData dataWithData:body ?: [NSData data]];
    [line appendBytes:"\n" length:1];
    const uint8_t *bytes = line.bytes;
    NSUInteger remaining = line.length;
    while (remaining > 0) {
        ssize_t sent = send(fd, bytes, remaining, MSG_NOSIGNAL);
        if (sent <= 0) break;
        bytes += sent;
        remaining -= (NSUInteger)sent;
    }
    close(fd);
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
}

static BOOL ProxyMayAccess(NSDictionary *scope, NSString *tid, NSURL *destination) {
    if (!tid.length || ![scope isKindOfClass:NSDictionary.class] || ![tid isEqual:scope[@"tabId"]]) return NO;
    NSDictionary *root = LoadCooperationRoot();
    NSDictionary *share = ShareInRoot(root, tid);
    NSDictionary *owner = FindTabOwner(tid);
    if (!share || !owner || ![[ConnectedAgentSessions() valueForKey:@"id"] containsObject:share[@"sessionID"]] ||
        [owner[@"isIncognito"] boolValue] || [root[@"paused"] boolValue] || [root[@"agentsPaused"] boolValue] ||
        [share[@"takenOver"] boolValue] || ![owner[@"profileId"] isEqual:share[@"profileID"]] ||
        ![share[@"sessionID"] isEqual:scope[@"sessionID"]] ||
        CooperationGeneration(share) != (NSUInteger)ConversationString(scope, @"generation").integerValue ||
        fabs(ConversationNumber(share, @"sharedAt").doubleValue - ConversationString(scope, @"sharedAt").doubleValue) > 0.000001) return NO;
    NSString *origin = ConversationString(share, @"origin");
    return origin.length && [origin isEqual:WebOrigin(gViews[tid].URL)] && (!destination || [origin isEqual:WebOrigin(destination)]);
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
        while (YES) {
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
        NSDictionary *scope = req[@"scope"];
        NSString *tid = ConversationString(args, @"tabId");
        BOOL navigate = [name isEqual:@"preview_navigate"];
        NSURL *destination = navigate ? [NSURL URLWithString:ConversationString(args, @"url")] : nil;
        NSDictionary *stale = @{@"ok":@NO, @"code":@"stale_authority", @"error":@"The shared page or its authority changed."};
        if ((navigate && !destination) || !ProxyMayAccess(scope, tid, destination)) {
            AgentProxySendAndClose(cfd, stale);
            continue;
        }
        WebCall(name, args, script, ^(Object result) {
            void (^finish)(void) = ^{
                AgentProxySendAndClose(cfd, ProxyMayAccess(scope, tid, nil) ? @{@"ok": @YES, @"result": result ?: @{}} : stale);
            };
            if ([NSThread isMainThread]) finish(); else dispatch_async(dispatch_get_main_queue(), finish);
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

static NSDictionary *EqualizeLayoutNode(NSDictionary *node) {
    if (![node isKindOfClass:NSDictionary.class]) return node;
    if (![node[@"kind"] isEqualToString:@"split"]) return node;
    NSMutableDictionary *out = [node mutableCopy];
    out[@"fraction"] = @0.5;
    if ([node[@"first"] isKindOfClass:NSDictionary.class]) out[@"first"] = EqualizeLayoutNode(node[@"first"]);
    if ([node[@"second"] isKindOfClass:NSDictionary.class]) out[@"second"] = EqualizeLayoutNode(node[@"second"]);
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

static void SetSidebarCollapsedState(BOOL collapsed) {
    gSidebarCollapsed = collapsed;
    if (gSidebarWidthConstraint) gSidebarWidthConstraint.constant = collapsed ? 0.0 : 250.0;
    if (gSidebarView) gSidebarView.hidden = collapsed;
    if (gSidebarDividerView) gSidebarDividerView.hidden = collapsed;
    LayoutPanes();
}

static NSString *ShellSnapshotJSON(NSString *op, BOOL ok, NSString *notice) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"ok"] = @(ok);
    out[@"op"] = op ?: @"";
    out[@"window_number"] = @(gWindow.windowNumber);
    out[@"agents"] = @{@"connected":@(gAgentRows.count), @"pending":@(gApprovalRows.count),
        @"paused":@([gCooperation[@"agentsPaused"] boolValue]), @"panel":@(gAgentPanel.visible ? gAgentPanel.windowNumber : 0),
        @"setup":@(gSetupPanel.visible ? gSetupPanel.windowNumber : 0),
        @"review":@(gApprovalSheet.window.visible ? gApprovalSheet.window.windowNumber : 0)};
    if (notice.length) out[@"notice"] = notice;
    out[@"active_tab"] = gActiveTab ?: @"";
    WKWebView *web = gActiveTab.length ? gViews[gActiveTab] : nil;
    NSDictionary *tab = gActiveTab.length ? TabForId(gActiveTab) : nil;
    NSString *url = web.URL.absoluteString ?: (tab[@"url"] ?: @"");
    out[@"url"] = url ?: @"";
    out[@"address"] = gAddress.stringValue ?: @"";
    out[@"title"] = web.title.length ? web.title : (tab[@"title"] ?: @"");
    out[@"space_id"] = gSpace[@"id"] ?: @"";
    out[@"space_title"] = gSpace[@"title"] ?: @"";
    out[@"profile_id"] = gSpace[@"profileId"] ?: @"";
    out[@"sidebar_collapsed"] = @(gSidebarCollapsed);
    out[@"layout"] = gLayout ?: @{};
    NSMutableArray *tabs = [NSMutableArray array];
    for (NSDictionary *row in gTabs) {
        [tabs addObject:@{
            @"id": row[@"id"] ?: @"",
            @"title": row[@"title"] ?: @"",
            @"url": row[@"url"] ?: @"",
            @"pinned": @([row[@"pinned"] boolValue]),
            @"sharing": CooperationBadgeForTab(row[@"id"])
        }];
    }
    out[@"tabs"] = tabs;
    NSMutableArray *panes = [NSMutableArray array];
    for (NSString *pid in [gPaneItems.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [panes addObject:@{
            @"id": pid ?: @"",
            @"tab_id": gPaneItems[pid] ?: @"",
            @"active": @([pid isEqualToString:gActivePane ?: @""])
        }];
    }
    out[@"panes"] = panes;
    NSData *data = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{\"ok\":false,\"notice\":\"snapshot encoding failed\"}";
}

static NSString *HandleShellControlRequest(NSString *line) {
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![obj isKindOfClass:NSDictionary.class]) {
        return @"{\"ok\":false,\"op\":\"\",\"notice\":\"Invalid JSON request\"}";
    }
    NSDictionary *req = obj;
    NSString *op = ShellArgString(req, @[@"op"]);
    if (!op.length) return ShellSnapshotJSON(@"", NO, @"Missing op");
    if ([op isEqualToString:@"state"]) {
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqualToString:@"navigate"]) {
        NSString *url = ShellArgString(req, @[@"url"]);
        if (!url.length) return ShellSnapshotJSON(op, NO, @"navigate needs url");
        if (!gActiveTab.length) return ShellSnapshotJSON(op, NO, @"No active tab");
        gAddress.stringValue = url;
        [gDelegate navigate:nil];
        return ShellSnapshotJSON(op, YES, @"navigation requested");
    }
    if ([op isEqualToString:@"new_tab"]) {
        NSString *url = ShellArgString(req, @[@"url"]);
        if (url.length) gNewTabPendingURL = url;
        [gDelegate newTab:nil];
        return ShellSnapshotJSON(op, YES, @"new tab opening");
    }
    if ([op isEqualToString:@"select_tab"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (!tid.length || !TabForId(tid)) return ShellSnapshotJSON(op, NO, @"Unknown tab");
        SelectTab(tid);
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqualToString:@"close_tab"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (tid.length && !TabForId(tid)) return ShellSnapshotJSON(op, NO, @"Unknown tab");
        if (!tid.length && !gActiveTab.length) return ShellSnapshotJSON(op, NO, @"No active tab");
        if (tid.length && ![tid isEqualToString:gActiveTab]) SelectTab(tid);
        [gDelegate closeTab:nil];
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqualToString:@"split"]) {
        NSString *arr = ShellArgString(req, @[@"arrangement", @"orientation", @"direction", @"axis"]);
        BOOL rowSplit = !([arr isEqualToString:@"column"] || [arr isEqualToString:@"down"]);
        if (rowSplit) [gDelegate splitRight:nil]; else [gDelegate splitDown:nil];
        return ShellSnapshotJSON(op, YES, @"split requested");
    }
    if ([op isEqualToString:@"rotate_panes"]) {
        gLayout = RotateLayoutNode(gLayout ?: @{@"kind": @"pane", @"paneID": gActivePane ?: @"pn_main"});
        LayoutPanes();
        SaveActiveSpaceState();
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqualToString:@"equalize_panes"]) {
        gLayout = EqualizeLayoutNode(gLayout ?: @{@"kind": @"pane", @"paneID": gActivePane ?: @"pn_main"});
        LayoutPanes();
        SaveActiveSpaceState();
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqualToString:@"resize_split"]) {
        double fraction = 0.5;
        if (!ShellArgNumber(req, @[@"fraction", @"ratio"], &fraction)) return ShellSnapshotJSON(op, NO, @"resize_split needs fraction");
        if (fraction < 0.05 || fraction > 0.95) return ShellSnapshotJSON(op, NO, @"fraction must be within 0.05..0.95");
        NSString *pane = ShellArgString(req, @[@"pane_id", @"pane", @"split"]);
        if (!pane.length) pane = gActivePane ?: @"";
        if (!pane.length || !gPaneViews[pane]) return ShellSnapshotJSON(op, NO, @"Unknown pane");
        BOOL changed = NO;
        NSDictionary *next = ResizeLayoutNode(gLayout ?: @{}, pane, fraction, &changed);
        if (!changed) return ShellSnapshotJSON(op, NO, @"No split contains that pane");
        gLayout = next;
        LayoutPanes();
        SaveActiveSpaceState();
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqualToString:@"focus_page"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (tid.length) {
            if (!TabForId(tid)) return ShellSnapshotJSON(op, NO, @"Unknown tab");
            SelectTab(tid);
        }
        if (!gActiveTab.length) return ShellSnapshotJSON(op, NO, @"No active tab");
        WKWebView *web = gViews[gActiveTab];
        if (web && gWindow) [gWindow makeFirstResponder:web];
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqualToString:@"move_tab"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (!tid.length) tid = gActiveTab ?: @"";
        NSInteger from = NSNotFound;
        for (NSUInteger i = 0; i < gTabs.count; i++) {
            if ([gTabs[i][@"id"] isEqualToString:tid]) { from = (NSInteger)i; break; }
        }
        if (from == NSNotFound) return ShellSnapshotJSON(op, NO, @"Unknown tab");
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
        if (insert < 0) insert = 0;
        if (insert >= (NSInteger)gTabs.count) insert = (NSInteger)gTabs.count - 1;
        if (insert != from) {
            NSMutableDictionary *row = gTabs[(NSUInteger)from];
            [gTabs removeObjectAtIndex:(NSUInteger)from];
            [gTabs insertObject:row atIndex:(NSUInteger)insert];
            [gTable reloadData];
        }
        SelectTab(tid);
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqualToString:@"move_tab_beside"]) {
        NSString *tid = ShellArgString(req, @[@"tab_id", @"id", @"tab", @"item"]);
        if (!tid.length) tid = gActiveTab ?: @"";
        if (!TabForId(tid)) return ShellSnapshotJSON(op, NO, @"Unknown tab");
        NSString *pane = ShellArgString(req, @[@"pane_id", @"pane", @"target"]);
        if (!pane.length) pane = gActivePane ?: @"";
        if (!pane.length || !gPaneViews[pane]) return ShellSnapshotJSON(op, NO, @"Unknown pane");
        AssignTabToPane(pane, tid);
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqualToString:@"toggle_sidebar"]) {
        double requested = 0;
        BOOL collapsed = ShellArgNumber(req, @[@"collapsed"], &requested) ? requested != 0.0 : !gSidebarCollapsed;
        SetSidebarCollapsedState(collapsed);
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqual:@"open_agents"]) {
        OpenAgentPanel();
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqual:@"open_setup"]) {
        [gDelegate showSetup:nil];
        return ShellSnapshotJSON(op, YES, @"");
    }
    if ([op isEqual:@"review_request"]) {
        ShowNextApproval();
        return ShellSnapshotJSON(op, gApprovalSheet != nil, gApprovalSheet ? @"" : @"No pending request");
    }
    if ([op isEqualToString:@"open_settings"]) {
        [gDelegate showSettings:nil];
        return ShellSnapshotJSON(op, YES, @"Settings opened");
    }
    if ([op isEqualToString:@"quit"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [gDelegate closeWindow:nil];
        });
        return ShellSnapshotJSON(op, YES, @"quitting");
    }
    return ShellSnapshotJSON(op, NO, @"Unknown op");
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

static void ProcessShellControl(void) {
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
        while (YES) {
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
        BOOL closed = NO;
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
            NSString *response = HandleShellControlRequest(line);
            NSData *out = [[response stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
            const uint8_t *outBytes = out.bytes;
            NSUInteger remaining = out.length;
            while (remaining > 0) {
                ssize_t sent = send(cfd, outBytes, remaining, MSG_NOSIGNAL);
                if (sent <= 0) { closed = YES; break; }
                outBytes += sent;
                remaining -= (NSUInteger)sent;
            }
        }
        if (closed) {
            close(cfd);
            [gShellClients removeObjectForKey:key];
        }
    }
}

uint64_t crab_ui_open_workspace(const void *stateBytes, size_t stateLen) {
    @autoreleasepool {
        if (!NSThread.isMainThread) return 0;
        NSData *data = [NSData dataWithBytes:stateBytes length:stateLen];
        NSDictionary *state = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![state isKindOfClass:NSDictionary.class]) return 0;
        [NSApplication sharedApplication];
        if (!gDelegate) gDelegate = [CrabUiDelegate new];
        [NSApp setDelegate:gDelegate];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        if (!NSApp.mainMenu) {
            NSMenu *main = [NSMenu new];
            NSMenuItem *appItem = [NSMenuItem new];
            [main addItem:appItem];
            NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"CrabScape"];
            NSMenuItem *settingsItem = [[NSMenuItem alloc] initWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","];
            settingsItem.target = gDelegate;
            [appMenu addItem:settingsItem];
            [appMenu addItem:[NSMenuItem separatorItem]];
            [appMenu addItemWithTitle:@"Quit CrabScape" action:@selector(terminate:) keyEquivalent:@"q"];
            appItem.submenu = appMenu;
            NSMenuItem *fileItem = [NSMenuItem new];
            [main addItem:fileItem];
            NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
            NSMenuItem *newItem = [[NSMenuItem alloc] initWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"];
            newItem.target = gDelegate;
            [fileMenu addItem:newItem];
            NSMenuItem *closeTabItem = [[NSMenuItem alloc] initWithTitle:@"Close Tab" action:@selector(closeTab:) keyEquivalent:@"w"];
            closeTabItem.target = gDelegate;
            [fileMenu addItem:closeTabItem];
            NSMenuItem *closeWinItem = [[NSMenuItem alloc] initWithTitle:@"Close Window" action:@selector(closeWindow:) keyEquivalent:@"W"];
            closeWinItem.target = gDelegate;
            [fileMenu addItem:closeWinItem];
            [fileMenu addItem:[NSMenuItem separatorItem]];
            NSMenuItem *splitRightItem = [[NSMenuItem alloc] initWithTitle:@"Split Right" action:@selector(splitRight:) keyEquivalent:@"\\"];
            splitRightItem.target = gDelegate;
            [fileMenu addItem:splitRightItem];
            NSMenuItem *splitDownItem = [[NSMenuItem alloc] initWithTitle:@"Split Down" action:@selector(splitDown:) keyEquivalent:@"\\"];
            splitDownItem.target = gDelegate;
            splitDownItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
            [fileMenu addItem:splitDownItem];
            fileItem.submenu = fileMenu;
            NSMenuItem *editItem = [NSMenuItem new];
            [main addItem:editItem];
            NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
            NSMenuItem *findItem = [[NSMenuItem alloc] initWithTitle:@"Find…" action:@selector(showFind:) keyEquivalent:@"f"];
            findItem.target = gDelegate;
            [editMenu addItem:findItem];
            editItem.submenu = editMenu;
            NSMenuItem *agentItem = [NSMenuItem new];
        [main addItem:agentItem];
        NSMenu *agentMenu = [[NSMenu alloc] initWithTitle:@"Agent"];
        agentMenu.autoenablesItems = NO;
        NSMenuItem *showAgent = [agentMenu addItemWithTitle:@"Agent Sessions…" action:@selector(showAgents:) keyEquivalent:@"J"];
        showAgent.target = gDelegate;
        [agentMenu addItemWithTitle:@"Connect an Agent…" action:@selector(showSetup:) keyEquivalent:@""].target = gDelegate;
        gReviewMenu = [agentMenu addItemWithTitle:@"Review Request…" action:@selector(reviewAgent:) keyEquivalent:@""];
        gReviewMenu.target = gDelegate;
        [agentMenu addItemWithTitle:@"Review Work…" action:@selector(showWork:) keyEquivalent:@""].target = gDelegate;
        gDismissWork = [agentMenu addItemWithTitle:@"Dismiss Agent Alert" action:@selector(dismissWork:) keyEquivalent:@""];
        gDismissWork.target = gDelegate;
        gDismissWork.enabled = NO;
        [agentMenu addItem:NSMenuItem.separatorItem];
        gPauseMenu = [agentMenu addItemWithTitle:@"Pause Agents" action:@selector(pauseAgents:) keyEquivalent:@""];
        gPauseMenu.target = gDelegate;
        gEndMenu = [agentMenu addItemWithTitle:@"End Sessions…" action:@selector(endAgents:) keyEquivalent:@""];
        gEndMenu.target = gDelegate;
        agentItem.submenu = agentMenu;
        NSMenuItem *libraryItem = [NSMenuItem new];
            [main addItem:libraryItem];
            NSMenu *libraryMenu = [[NSMenu alloc] initWithTitle:@"Library"];
            NSMenuItem *historyItem = [[NSMenuItem alloc] initWithTitle:@"History" action:@selector(showHistory:) keyEquivalent:@""];
            historyItem.target = gDelegate;
            [libraryMenu addItem:historyItem];
            NSMenuItem *bookmarksItem = [[NSMenuItem alloc] initWithTitle:@"Bookmarks" action:@selector(showBookmarks:) keyEquivalent:@""];
            bookmarksItem.target = gDelegate;
            [libraryMenu addItem:bookmarksItem];
            NSMenuItem *downloadsItem = [[NSMenuItem alloc] initWithTitle:@"Downloads" action:@selector(showDownloads:) keyEquivalent:@""];
            downloadsItem.target = gDelegate;
            [libraryMenu addItem:downloadsItem];
            NSMenuItem *workItem = [[NSMenuItem alloc] initWithTitle:@"Work…" action:@selector(showWork:) keyEquivalent:@""];
            workItem.target = gDelegate;
            [libraryMenu addItem:workItem];
            NSMenuItem *savedItem = [[NSMenuItem alloc] initWithTitle:@"Saved…" action:@selector(showSaved:) keyEquivalent:@""];
            savedItem.target = gDelegate;
            [libraryMenu addItem:savedItem];
            libraryItem.submenu = libraryMenu;
            [NSApp setMainMenu:main];
        }
        gViews = [NSMutableDictionary dictionary];
        gPaneItems = [NSMutableDictionary dictionary];
        gPaneViews = [NSMutableDictionary dictionary];
        gPendingURLs = [NSMutableDictionary dictionary];
        gTabErrors = [NSMutableDictionary dictionary];
        gWebObservers = [NSMutableDictionary dictionary];
        gHandoffActive = NO;
        gActiveTab = nil;
        gProfiles = [NSMutableArray array];
        gSpaceChoices = [NSMutableArray array];
        gPatchPath = state[@"patch"] ?: @"";
        gSupportPath = state[@"support"] ?: @"";
        gSetupGuide = state[@"setup"];
        gSetupStarted = NSDate.date.timeIntervalSince1970;
        gAcceptedReplies = [NSMutableSet set];
        RefreshCooperation();
        gChatDrafts = [NSMutableDictionary dictionary];
        gChatDraftEdited = [NSMutableSet set];
        gSeenTurnIds = [NSMutableSet set];
        gChatRawInitialized = NO;
        gSavedConversations = [NSMutableArray array];
        gConversationsArchiveError = nil;
        LoadSavedConversationsFromDisk();
        gOps = [NSMutableArray array];
        gHistory = [NSMutableArray arrayWithArray:state[@"history"] ?: @[]];
        gBookmarks = [NSMutableArray arrayWithArray:state[@"bookmarks"] ?: @[]];
        gDownloads = [NSMutableArray array];
        for (NSDictionary *row in state[@"downloads"] ?: @[]) [gDownloads addObject:[row mutableCopy]];
        gPrivateWork = [NSMutableDictionary dictionary];
        gWorkItems = [NSMutableArray array];
        for (NSDictionary *row in state[@"workItems"] ?: @[]) [gWorkItems addObject:[row mutableCopy]];
        gAgentPermissionScope = state[@"agentPermissionScope"];
        gSettings = [state[@"settings"] isKindOfClass:NSDictionary.class] ? state[@"settings"] : @{};
        gDownloadsDirectory = nil;
        if (!gSuppressedDownloadIds) gSuppressedDownloadIds = [NSMutableSet set];
        NSDictionary *initialSpace = nil;
        NSString *activeSpaceId = state[@"activeSpace"] ?: @"";
        for (NSDictionary *profile in state[@"profiles"] ?: @[]) {
            NSMutableDictionary *pm = [profile mutableCopy];
            NSMutableArray *spaces = [NSMutableArray array];
            for (NSDictionary *s in profile[@"spaces"] ?: @[]) {
                NSMutableDictionary *sm = [NSMutableDictionary dictionary];
                sm[@"id"] = s[@"id"] ?: @"";
                sm[@"title"] = s[@"title"] ?: @"CrabScape";
                sm[@"profileId"] = s[@"profileId"] ?: profile[@"id"] ?: @"";
                sm[@"profileName"] = profile[@"name"] ?: @"";
                sm[@"profileUUID"] = s[@"profileUUID"] ?: @"";
                sm[@"active"] = s[@"active"] ?: @"";
                sm[@"activePane"] = s[@"activePane"] ?: @"";
                sm[@"layout"] = s[@"layout"] ?: @{@"kind": @"pane", @"paneID": @"pn_main"};
                sm[@"panes"] = [NSMutableDictionary dictionaryWithDictionary:s[@"panes"] ?: @{}];
                sm[@"newIds"] = [NSMutableArray array];
                sm[@"closedIds"] = [NSMutableArray array];
                NSMutableArray *tabs = [NSMutableArray array];
                for (NSDictionary *t in s[@"tabs"] ?: @[]) {
                    NSMutableDictionary *tm = [t mutableCopy];
                    tm[@"existing"] = @YES;
                    [tabs addObject:tm];
                    NSView *view = BNKView(tm[@"id"]);
                    if (view) {
                        [view removeFromSuperview];
                        [view.window close];
                        gViews[tm[@"id"]] = (WKWebView *)view;
                        TrackWebView(tm[@"id"], (WKWebView *)view);
                        ApplyDefaultZoom((WKWebView *)view);
                        SetupDownloadCapture(tm[@"id"]);
                    }
                }
                sm[@"tabs"] = tabs;
                [spaces addObject:sm];
                if (!initialSpace && [sm[@"id"] isEqual:activeSpaceId]) initialSpace = sm;
            }
            pm[@"isIncognito"] = profile[@"isIncognito"] ?: @NO;
            pm[@"spaces"] = spaces;
            [gProfiles addObject:pm];
        }
        if (!initialSpace) {
            for (NSDictionary *profile in gProfiles) {
                NSArray *spaces = profile[@"spaces"];
                if (spaces.count) { initialSpace = spaces[0]; break; }
            }
        }
        if (!initialSpace) return 0;
        gSpace = [initialSpace mutableCopy];
        // Keep the same mutable dictionary object referenced inside gProfiles.
        for (NSDictionary *profile in gProfiles) {
            NSMutableArray *spaces = profile[@"spaces"];
            for (NSUInteger i = 0; i < spaces.count; i++) {
                if ([spaces[i][@"id"] isEqual:gSpace[@"id"]]) {
                    gSpace = spaces[i];
                    break;
                }
            }
        }
        [gSpaceChoices removeAllObjects];
        for (NSDictionary *profile in gProfiles) {
            NSString *pname = ProfileDisplayName(profile);
            for (NSMutableDictionary *sm in (NSArray *)profile[@"spaces"]) {
                sm[@"profileName"] = pname;
                NSString *stitle = sm[@"title"] ?: @"";
                NSString *label = pname;
                if (stitle.length) {
                    label = pname.length ? [NSString stringWithFormat:@"%@ — %@", pname, stitle] : stitle;
                }
                if (!label.length) label = @"Profile";
                sm[@"choiceLabel"] = label;
                [gSpaceChoices addObject:sm];
            }
        }
        gTabs = gSpace[@"tabs"];
        gPaneItems = gSpace[@"panes"];
        gLayout = gSpace[@"layout"];
        gProfileUUID = gSpace[@"profileUUID"] ?: @"";
        gNewIds = gSpace[@"newIds"];
        gClosedIds = gSpace[@"closedIds"];
        gActivePane = gSpace[@"activePane"] ?: gPaneItems.allKeys.firstObject ?: @"";
        if (!gPaneItems.count) {
            NSString *pid = gActivePane.length ? gActivePane : @"pn_main";
            gPaneItems[pid] = gTabs.count ? gTabs[0][@"id"] : @"";
            gLayout = @{@"kind": @"pane", @"paneID": pid};
            gActivePane = pid;
        }
        NSRect frame = NSMakeRect(0, 0, 1280, 860);
        NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
            styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable)
            backing:NSBackingStoreBuffered defer:NO];
        window.title = state[@"title"] ?: @"CrabScape";
        window.releasedWhenClosed = NO;
        window.delegate = gDelegate;
        gClosed = NO;
        NSView *root = [[NSView alloc] initWithFrame:frame];
        CrabSidebarView *sidebar = [[CrabSidebarView alloc] initWithFrame:NSMakeRect(0, 0, 250, 860)];
        sidebar.translatesAutoresizingMaskIntoConstraints = NO;
        NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(250, 0, 1030, 860)];
        content.translatesAutoresizingMaskIntoConstraints = NO;
        NSView *sidebarDivider = [[NSView alloc] initWithFrame:NSZeroRect];
        sidebarDivider.wantsLayer = YES;
        sidebarDivider.layer.backgroundColor = [NSColor.separatorColor colorWithAlphaComponent:0.55].CGColor;
        sidebarDivider.translatesAutoresizingMaskIntoConstraints = NO;
        gSidebarView = sidebar;
        gSidebarDividerView = sidebarDivider;
        gSidebarWidthConstraint = [sidebar.widthAnchor constraintEqualToConstant:250];
        gSidebarCollapsed = NO;
        gChatPane = [[CrabSidebarView alloc] initWithFrame:NSZeroRect];
        gChatPane.translatesAutoresizingMaskIntoConstraints = NO;
        gChatPane.hidden = YES;
        gChatDivider = [[NSView alloc] initWithFrame:NSZeroRect];
        gChatDivider.wantsLayer = YES;
        gChatDivider.layer.backgroundColor = [NSColor.separatorColor colorWithAlphaComponent:0.55].CGColor;
        gChatDivider.translatesAutoresizingMaskIntoConstraints = NO;
        gChatDivider.hidden = YES;
        NSTextField *chatTitle = [NSTextField labelWithString:@"Agent"];
        chatTitle.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        chatTitle.textColor = NSColor.labelColor;
        chatTitle.translatesAutoresizingMaskIntoConstraints = NO;
        [gChatPane addSubview:chatTitle];
        gSharePageButton = [NSButton buttonWithTitle:@"Share Page…" target:gDelegate action:@selector(sharePagePicker:)];
        gSharePageButton.bezelStyle = NSBezelStyleTexturedRounded;
        gSharePageButton.controlSize = NSControlSizeSmall;
        gSharePageButton.translatesAutoresizingMaskIntoConstraints = NO;
        gSharePageButton.toolTip = @"Attach an open page snapshot to this page's chat";
        [gSharePageButton setAccessibilityLabel:@"Share Page with Chat"];
        [gChatPane addSubview:gSharePageButton];
        gChatSaveButton = [NSButton buttonWithTitle:@"Save" target:gDelegate action:@selector(toggleSaveConversation:)];
        gChatSaveButton.bezelStyle = NSBezelStyleTexturedRounded;
        gChatSaveButton.controlSize = NSControlSizeSmall;
        gChatSaveButton.translatesAutoresizingMaskIntoConstraints = NO;
        gChatSaveButton.enabled = NO;
        gChatSaveButton.toolTip = @"Save this conversation on this Mac";
        [gChatSaveButton setAccessibilityLabel:@"Save conversation"];
        [gChatPane addSubview:gChatSaveButton];
        gChatStatus = [NSTextField labelWithString:@"Idle"];
        gChatStatus.font = [NSFont systemFontOfSize:11 weight:NSFontWeightRegular];
        gChatStatus.textColor = NSColor.secondaryLabelColor;
        gChatStatus.translatesAutoresizingMaskIntoConstraints = NO;
        [gChatPane addSubview:gChatStatus];
        gPageThreadButton = [NSButton buttonWithTitle:@"Thread" target:gDelegate action:@selector(showPageThread:)];
        gPageThreadButton.bezelStyle = NSBezelStyleTexturedRounded;
        gPageThreadButton.controlSize = NSControlSizeSmall;
        gPageThreadButton.translatesAutoresizingMaskIntoConstraints = NO;
        gPageThreadButton.enabled = NO;
        gPageThreadButton.toolTip = @"Open this page's thread and cancel controls";
        [gPageThreadButton setAccessibilityLabel:@"Open page thread"];
        [gChatPane addSubview:gPageThreadButton];
        gChatContextStack = [[NSStackView alloc] initWithFrame:NSZeroRect];
        gChatContextStack.orientation = NSUserInterfaceLayoutOrientationVertical;
        gChatContextStack.alignment = NSLayoutAttributeLeading;
        gChatContextStack.spacing = 2;
        gChatContextStack.translatesAutoresizingMaskIntoConstraints = NO;
        [gChatPane addSubview:gChatContextStack];
        NSScrollView *chatScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        chatScroll.translatesAutoresizingMaskIntoConstraints = NO;
        chatScroll.hasVerticalScroller = YES;
        chatScroll.autohidesScrollers = YES;
        chatScroll.drawsBackground = NO;
        chatScroll.borderType = NSNoBorder;
        gChatText = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 276, 400)];
        gChatText.editable = NO;
        gChatText.selectable = YES;
        gChatText.drawsBackground = NO;
        gChatText.richText = YES;
        gChatText.textContainerInset = NSMakeSize(6, 8);
        gChatText.verticallyResizable = YES;
        gChatText.horizontallyResizable = NO;
        gChatText.autoresizingMask = NSViewWidthSizable;
        gChatText.textContainer.widthTracksTextView = YES;
        gChatText.textContainer.containerSize = NSMakeSize(276, CGFLOAT_MAX);
        chatScroll.documentView = gChatText;
        [gChatPane addSubview:chatScroll];
        gChatScroll = chatScroll;
        gWorkSwitcher = [NSSegmentedControl segmentedControlWithLabels:@[@"Conversation", @"Work"]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:gDelegate action:@selector(switchAgentView:)];
        gWorkSwitcher.selectedSegment = 0;
        gWorkSwitcher.translatesAutoresizingMaskIntoConstraints = NO;
        [gChatPane addSubview:gWorkSwitcher];
        gSideWork = [NSView new];
        gSideWork.hidden = YES;
        gSideWork.translatesAutoresizingMaskIntoConstraints = NO;
        [gChatPane addSubview:gSideWork];
        gSideWorkPicker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        gSideWorkPicker.accessibilityLabel = @"Work item";
        gSideWorkPicker.target = gDelegate;
        gSideWorkPicker.action = @selector(selectSideWork:);
        [gSideWorkPicker setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        gSideReview = [NSButton buttonWithTitle:@"Review…" target:gDelegate action:@selector(reviewSideWork:)];
        NSScrollView *detail = [NSTextView scrollableTextView];
        detail.borderType = NSNoBorder;
        detail.drawsBackground = NO;
        detail.hasVerticalScroller = YES;
        gSideWorkText = detail.documentView;
        gSideWorkText.editable = NO;
        gSideWorkText.drawsBackground = NO;
        gSideWorkText.textContainerInset = NSMakeSize(4, 8);
        gSideWorkText.accessibilityLabel = @"Agent work";
        for (NSView *view in @[gSideWorkPicker, gSideReview, detail]) {
            view.translatesAutoresizingMaskIntoConstraints = NO;
            [gSideWork addSubview:view];
        }
        [NSLayoutConstraint activateConstraints:@[
            [gWorkSwitcher.leadingAnchor constraintEqualToAnchor:gChatPane.leadingAnchor constant:12],
            [gWorkSwitcher.trailingAnchor constraintEqualToAnchor:gChatPane.trailingAnchor constant:-12],
            [gWorkSwitcher.topAnchor constraintEqualToAnchor:gChatContextStack.bottomAnchor constant:6],
            [gSideWork.leadingAnchor constraintEqualToAnchor:gChatPane.leadingAnchor constant:10],
            [gSideWork.trailingAnchor constraintEqualToAnchor:gChatPane.trailingAnchor constant:-10],
            [gSideWork.topAnchor constraintEqualToAnchor:chatScroll.topAnchor],
            [gSideWork.bottomAnchor constraintEqualToAnchor:chatScroll.bottomAnchor],
            [gSideWorkPicker.leadingAnchor constraintEqualToAnchor:gSideWork.leadingAnchor],
            [gSideWorkPicker.trailingAnchor constraintEqualToAnchor:gSideWork.trailingAnchor],
            [gSideWorkPicker.topAnchor constraintEqualToAnchor:gSideWork.topAnchor constant:4],
            [detail.topAnchor constraintEqualToAnchor:gSideWorkPicker.bottomAnchor constant:6],
            [detail.leadingAnchor constraintEqualToAnchor:gSideWork.leadingAnchor],
            [detail.trailingAnchor constraintEqualToAnchor:gSideWork.trailingAnchor],
            [detail.bottomAnchor constraintEqualToAnchor:gSideReview.topAnchor constant:-6],
            [gSideReview.leadingAnchor constraintEqualToAnchor:gSideWork.leadingAnchor],
            [gSideReview.bottomAnchor constraintEqualToAnchor:gSideWork.bottomAnchor constant:-4],
        ]];
        gChatInput = [[NSTextField alloc] initWithFrame:NSZeroRect];
        gChatInput.placeholderString = @"Message the agent…";
        gChatInput.target = gDelegate;
        gChatInput.action = @selector(chatSend:);
        gChatInput.delegate = gDelegate;
        gChatInput.translatesAutoresizingMaskIntoConstraints = NO;
        [gChatPane addSubview:gChatInput];
        NSButton *chatSendButton = [NSButton buttonWithTitle:@"Send" target:gDelegate action:@selector(chatSend:)];
        chatSendButton.bezelStyle = NSBezelStyleTexturedRounded;
        chatSendButton.translatesAutoresizingMaskIntoConstraints = NO;
        [gChatPane addSubview:chatSendButton];
        [NSLayoutConstraint activateConstraints:@[
            [chatTitle.leadingAnchor constraintEqualToAnchor:gChatPane.leadingAnchor constant:14],
            [chatTitle.topAnchor constraintEqualToAnchor:gChatPane.topAnchor constant:12],
            [chatTitle.trailingAnchor constraintLessThanOrEqualToAnchor:gChatSaveButton.leadingAnchor constant:-6],
            [gChatSaveButton.trailingAnchor constraintEqualToAnchor:gSharePageButton.leadingAnchor constant:-6],
            [gChatSaveButton.centerYAnchor constraintEqualToAnchor:chatTitle.centerYAnchor],
            [gChatSaveButton.heightAnchor constraintEqualToConstant:22],
            [gSharePageButton.trailingAnchor constraintEqualToAnchor:gChatPane.trailingAnchor constant:-10],
            [gSharePageButton.centerYAnchor constraintEqualToAnchor:chatTitle.centerYAnchor],
            [gSharePageButton.heightAnchor constraintEqualToConstant:22],
            [gChatStatus.leadingAnchor constraintEqualToAnchor:gChatPane.leadingAnchor constant:14],
            [gChatStatus.topAnchor constraintEqualToAnchor:chatTitle.bottomAnchor constant:2],
            [gChatStatus.trailingAnchor constraintLessThanOrEqualToAnchor:gPageThreadButton.leadingAnchor constant:-6],
            [gPageThreadButton.trailingAnchor constraintEqualToAnchor:gChatPane.trailingAnchor constant:-10],
            [gPageThreadButton.centerYAnchor constraintEqualToAnchor:gChatStatus.centerYAnchor],
            [gPageThreadButton.heightAnchor constraintEqualToConstant:22],
            [gChatContextStack.leadingAnchor constraintEqualToAnchor:gChatPane.leadingAnchor constant:12],
            [gChatContextStack.trailingAnchor constraintEqualToAnchor:gChatPane.trailingAnchor constant:-12],
            [gChatContextStack.topAnchor constraintEqualToAnchor:gChatStatus.bottomAnchor constant:6],
            [chatScroll.leadingAnchor constraintEqualToAnchor:gChatPane.leadingAnchor],
            [chatScroll.trailingAnchor constraintEqualToAnchor:gChatPane.trailingAnchor],
            [chatScroll.topAnchor constraintEqualToAnchor:gWorkSwitcher.bottomAnchor constant:6],
            [chatScroll.bottomAnchor constraintEqualToAnchor:gChatInput.topAnchor constant:-8],
            [gChatInput.leadingAnchor constraintEqualToAnchor:gChatPane.leadingAnchor constant:12],
            [gChatInput.bottomAnchor constraintEqualToAnchor:gChatPane.bottomAnchor constant:-12],
            [gChatInput.heightAnchor constraintEqualToConstant:30],
            [chatSendButton.leadingAnchor constraintEqualToAnchor:gChatInput.trailingAnchor constant:8],
            [chatSendButton.trailingAnchor constraintEqualToAnchor:gChatPane.trailingAnchor constant:-12],
            [chatSendButton.centerYAnchor constraintEqualToAnchor:gChatInput.centerYAnchor],
            [chatSendButton.widthAnchor constraintEqualToConstant:58],
            [chatSendButton.heightAnchor constraintEqualToConstant:30],
        ]];
        gChatWidthConstraint = [gChatPane.widthAnchor constraintEqualToConstant:300];

        gProfilePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 230, 28) pullsDown:NO];
        gProfilePopup.translatesAutoresizingMaskIntoConstraints = NO;
        gProfilePopup.target = gDelegate;
        gProfilePopup.action = @selector(profileChanged:);
        gProfilePopup.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        gProfilePopup.toolTip = @"Switch profile or space";
        [gProfilePopup setAccessibilityLabel:@"Profile and space"];
        RebuildProfilePopup();
        [sidebar addSubview:gProfilePopup];
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 52, 250, 750)];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.scrollerStyle = NSScrollerStyleOverlay;
        scroll.drawsBackground = NO;
        scroll.contentView.drawsBackground = NO;
        gTable = [[NSTableView alloc] initWithFrame:scroll.bounds];
        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"tab"];
        col.width = 250;
        col.resizingMask = NSTableColumnAutoresizingMask;
        [gTable addTableColumn:col];
        gTable.headerView = nil;
        gTable.rowHeight = 36;
        gTable.intercellSpacing = NSMakeSize(0, 0);
        gTable.backgroundColor = NSColor.clearColor;
        gTable.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
        gTable.dataSource = gDelegate;
        gTable.delegate = gDelegate;
        gTable.selectionHighlightStyle = NSTableViewSelectionHighlightStyleSourceList;
        [gTable registerForDraggedTypes:@[CrabTabType]];
        scroll.documentView = gTable;
        scroll.scrollerStyle = NSScrollerStyleOverlay;
        scroll.autohidesScrollers = YES;
        scroll.drawsBackground = NO;
        scroll.contentView.drawsBackground = NO;
        gTable.backgroundColor = NSColor.clearColor;
        gTabMenu = [[NSMenu alloc] initWithTitle:@"Tab"];
        NSMenuItem *ctxCoopStatus = [[NSMenuItem alloc] initWithTitle:@"Shared with agent" action:nil keyEquivalent:@""];
        ctxCoopStatus.tag = 900;
        ctxCoopStatus.hidden = YES;
        gTabMenu.autoenablesItems = NO;
        [gTabMenu addItem:ctxCoopStatus];
        NSMenuItem *ctxThread = [[NSMenuItem alloc] initWithTitle:@"Page Thread…" action:@selector(showPageThread:) keyEquivalent:@""];
        ctxThread.target = gDelegate;
        [gTabMenu addItem:ctxThread];
        NSMenuItem *ctxShareAgent = [[NSMenuItem alloc] initWithTitle:@"Share with Agent Session…" action:@selector(shareTabWithAgent:) keyEquivalent:@""];
        ctxShareAgent.target = gDelegate;
        [gTabMenu addItem:ctxShareAgent];
        NSMenuItem *ctxStopShare = [[NSMenuItem alloc] initWithTitle:@"Stop Sharing" action:@selector(stopSharingTab:) keyEquivalent:@""];
        ctxStopShare.target = gDelegate;
        [gTabMenu addItem:ctxStopShare];
        NSMenuItem *ctxTakeOver = [[NSMenuItem alloc] initWithTitle:@"Take Over Tab" action:@selector(takeOverTab:) keyEquivalent:@""];
        ctxTakeOver.target = gDelegate;
        [gTabMenu addItem:ctxTakeOver];
        NSMenuItem *ctxHandback = [[NSMenuItem alloc] initWithTitle:@"Hand Back Tab with Note…" action:@selector(handbackTabWithNote:) keyEquivalent:@""];
        ctxHandback.target = gDelegate;
        [gTabMenu addItem:ctxHandback];
        NSMenuItem *ctxPause = [[NSMenuItem alloc] initWithTitle:@"Pause / Resume Agent Sharing" action:@selector(togglePauseAgentShares:) keyEquivalent:@""];
        ctxPause.target = gDelegate;
        [gTabMenu addItem:ctxPause];
        NSMenuItem *ctxShare = [[NSMenuItem alloc] initWithTitle:@"Share with This Page's Chat" action:@selector(shareActivePageWithChat:) keyEquivalent:@""];
        ctxShare.target = gDelegate;
        [gTabMenu addItem:ctxShare];
        [gTabMenu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *ctxSplitRight = [[NSMenuItem alloc] initWithTitle:@"Split Right" action:@selector(splitRight:) keyEquivalent:@""];
        ctxSplitRight.target = gDelegate;
        [gTabMenu addItem:ctxSplitRight];
        NSMenuItem *ctxSplitDown = [[NSMenuItem alloc] initWithTitle:@"Split Down" action:@selector(splitDown:) keyEquivalent:@""];
        ctxSplitDown.target = gDelegate;
        [gTabMenu addItem:ctxSplitDown];
        [gTabMenu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *ctxRename = [[NSMenuItem alloc] initWithTitle:@"Rename Tab…" action:@selector(renameTab:) keyEquivalent:@""];
        ctxRename.target = gDelegate;
        ctxRename.tag = 11;
        [gTabMenu addItem:ctxRename];
        NSMenuItem *ctxPin = [[NSMenuItem alloc] initWithTitle:@"Pin Tab" action:@selector(togglePinTab:) keyEquivalent:@""];
        ctxPin.target = gDelegate;
        ctxPin.tag = 12;
        [gTabMenu addItem:ctxPin];
        [gTabMenu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *ctxCloseTab = [[NSMenuItem alloc] initWithTitle:@"Close Tab" action:@selector(closeTab:) keyEquivalent:@""];
        ctxCloseTab.target = gDelegate;
        [gTabMenu addItem:ctxCloseTab];
        gTabMenu.delegate = gDelegate;
        gTable.menu = gTabMenu;
        [sidebar addSubview:scroll];
        NSButton *newBtn = [NSButton buttonWithTitle:@"New Tab" target:gDelegate action:@selector(newTab:)];
        NSButton *closeBtn = [NSButton buttonWithTitle:@"Close" target:gDelegate action:@selector(closeTab:)];
        gCloseButton = closeBtn;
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
        gAgentButton = [NSButton buttonWithTitle:@"" target:gDelegate action:@selector(showAgents:)];
        gAgentButton.translatesAutoresizingMaskIntoConstraints = NO;
        gAgentButton.bezelStyle = NSBezelStyleTexturedRounded;
        gAgentButton.imagePosition = NSImageLeading;
        gAgentButton.alignment = NSTextAlignmentLeft;
        gAgentButton.lineBreakMode = NSLineBreakByTruncatingTail;
        gAgentButton.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        [sidebar addSubview:gAgentButton];
        gWorkAttention = [NSTextField labelWithString:@""];
        gWorkAttention.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        gWorkAttention.textColor = NSColor.secondaryLabelColor;
        gWorkAttention.hidden = YES;
        gWorkAttention.translatesAutoresizingMaskIntoConstraints = NO;
        gWorkAttentionHeight = [gWorkAttention.heightAnchor constraintEqualToConstant:0];
        [sidebar addSubview:gWorkAttention];
        CrabSidebarFadeView *fade = [[CrabSidebarFadeView alloc] initWithFrame:NSZeroRect];
        fade.translatesAutoresizingMaskIntoConstraints = NO;
        [sidebar addSubview:fade];
        [fade.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor].active = YES;
        [fade.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor].active = YES;
        [fade.bottomAnchor constraintEqualToAnchor:gWorkAttention.topAnchor constant:-6].active = YES;
        [fade.heightAnchor constraintEqualToConstant:18].active = YES;

        NSView *bar = [[NSView alloc] initWithFrame:NSMakeRect(0, 816, 1030, 44)];
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        NSButton *back = ToolbarIconButton(@"chevron.left", @"Back", gDelegate, @selector(back:));
        NSButton *forward = ToolbarIconButton(@"chevron.right", @"Forward", gDelegate, @selector(forward:));
        NSButton *reload = ToolbarIconButton(@"arrow.clockwise", @"Reload", gDelegate, @selector(reload:));
        NSButton *stop = ToolbarIconButton(@"stop.fill", @"Stop", gDelegate, @selector(stop:));
        gSiteButton = ToolbarIconButton(@"slider.horizontal.3", @"Site Permissions", gDelegate, @selector(showPermissions:));
        gBookmarkButton = ToolbarIconButton(@"star", @"Bookmark", gDelegate, @selector(toggleBookmark:));
        NSButton *zoomOut = ToolbarIconButton(@"minus.magnifyingglass", @"Zoom Out", gDelegate, @selector(zoomOut:));
        NSButton *zoomIn = ToolbarIconButton(@"plus.magnifyingglass", @"Zoom In", gDelegate, @selector(zoomIn:));
        gAddress = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 500, 26)];
        gAddress.placeholderString = @"Enter a URL";
        gAddress.target = gDelegate;
        gAddress.action = @selector(navigate:);
        [gAddress setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [gAddress setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        gHandoffButton = [NSButton buttonWithTitle:@"Handoff" target:gDelegate action:@selector(handoff:)];
        NSButton *cookies = [NSButton buttonWithTitle:@"Cookies" target:gDelegate action:@selector(showCookies:)];
        NSButton *library = [NSButton buttonWithTitle:@"Library" target:gDelegate action:@selector(showLibrary:)];
        gBackButton = back;
        gForwardButton = forward;
        gReloadButton = reload;
        gStopButton = stop;
        gZoomOutButton = zoomOut;
        gZoomInButton = zoomIn;
        gCookiesButton = cookies;
        gLibraryButton = library;
        for (NSButton *b in @[gHandoffButton, cookies, library]) {
            b.bezelStyle = NSBezelStyleTexturedRounded;
            b.translatesAutoresizingMaskIntoConstraints = NO;
            [b.heightAnchor constraintEqualToConstant:28].active = YES;
        }
        [gAddress.heightAnchor constraintEqualToConstant:28].active = YES;
        NSStackView *stack = [NSStackView stackViewWithViews:@[back, forward, reload, stop, gSiteButton, gAddress, gBookmarkButton, zoomOut, zoomIn, gHandoffButton, cookies, library]];
        stack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        stack.alignment = NSLayoutAttributeCenterY;
        stack.distribution = NSStackViewDistributionFill;
        stack.spacing = 2;
        stack.edgeInsets = NSEdgeInsetsMake(6, 8, 6, 8);
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [bar addSubview:stack];
        gPaneHost = [[CrabDropHostView alloc] initWithFrame:NSMakeRect(0, 0, 1030, 816)];
        gPaneHost.translatesAutoresizingMaskIntoConstraints = NO;
        [gPaneHost registerForDraggedTypes:@[CrabTabType]];
        [content addSubview:bar];
        [content addSubview:gPaneHost];
        gStatusBanner = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, 360, 30)];
        gStatusBanner.material = NSVisualEffectMaterialHUDWindow;
        gStatusBanner.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        gStatusBanner.state = NSVisualEffectStateActive;
        gStatusBanner.wantsLayer = YES;
        gStatusBanner.layer.cornerRadius = 15;
        gStatusBanner.layer.masksToBounds = YES;
        gStatusBanner.translatesAutoresizingMaskIntoConstraints = NO;
        gStatusBanner.hidden = YES;
        gStatusSpinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 14, 14)];
        gStatusSpinner.style = NSProgressIndicatorStyleSpinning;
        gStatusSpinner.controlSize = NSControlSizeSmall;
        gStatusSpinner.displayedWhenStopped = NO;
        gStatusSpinner.translatesAutoresizingMaskIntoConstraints = NO;
        [gStatusSpinner.widthAnchor constraintEqualToConstant:14].active = YES;
        [gStatusSpinner.heightAnchor constraintEqualToConstant:14].active = YES;
        gStatusIcon = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, 16, 16)];
        gStatusIcon.image = [NSImage imageWithSystemSymbolName:@"exclamationmark.triangle.fill" accessibilityDescription:@"Error"];
        gStatusIcon.contentTintColor = NSColor.systemOrangeColor;
        gStatusIcon.hidden = YES;
        gStatusIcon.translatesAutoresizingMaskIntoConstraints = NO;
        [gStatusIcon.widthAnchor constraintEqualToConstant:16].active = YES;
        [gStatusIcon.heightAnchor constraintEqualToConstant:16].active = YES;
        gStatusLabel = [NSTextField labelWithString:@""];
        gStatusLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        gStatusLabel.textColor = NSColor.labelColor;
        gStatusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        gStatusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        NSStackView *statusStack = [NSStackView stackViewWithViews:@[gStatusSpinner, gStatusIcon, gStatusLabel]];
        statusStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        statusStack.alignment = NSLayoutAttributeCenterY;
        statusStack.spacing = 6;
        statusStack.edgeInsets = NSEdgeInsetsMake(7, 12, 7, 14);
        statusStack.translatesAutoresizingMaskIntoConstraints = NO;
        [gStatusBanner addSubview:statusStack];
        [content addSubview:gStatusBanner];
        gFindBar = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, 360, 36)];
        gFindBar.material = NSVisualEffectMaterialHUDWindow;
        gFindBar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        gFindBar.state = NSVisualEffectStateActive;
        gFindBar.wantsLayer = YES;
        gFindBar.layer.cornerRadius = 18;
        gFindBar.layer.masksToBounds = YES;
        gFindBar.translatesAutoresizingMaskIntoConstraints = NO;
        gFindBar.hidden = YES;
        gFindField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
        gFindField.placeholderString = @"Find in page";
        gFindField.target = gDelegate;
        gFindField.action = @selector(findNext:);
        gFindField.translatesAutoresizingMaskIntoConstraints = NO;
        [gFindField.widthAnchor constraintEqualToConstant:200].active = YES;
        gFindStatus = [NSTextField labelWithString:@""];
        gFindStatus.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        gFindStatus.textColor = NSColor.secondaryLabelColor;
        gFindStatus.alignment = NSTextAlignmentCenter;
        gFindStatus.translatesAutoresizingMaskIntoConstraints = NO;
        [gFindStatus.widthAnchor constraintEqualToConstant:68].active = YES;
        NSButton *findPrev = ToolbarIconButton(@"chevron.up", @"Previous Match", gDelegate, @selector(findPrevious:));
        NSButton *findNext = ToolbarIconButton(@"chevron.down", @"Next Match", gDelegate, @selector(findNext:));
        NSButton *findClose = ToolbarIconButton(@"xmark", @"Close Find", gDelegate, @selector(closeFind:));
        NSStackView *findStack = [NSStackView stackViewWithViews:@[gFindField, gFindStatus, findPrev, findNext, findClose]];
        findStack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        findStack.alignment = NSLayoutAttributeCenterY;
        findStack.spacing = 4;
        findStack.edgeInsets = NSEdgeInsetsMake(4, 10, 4, 8);
        findStack.translatesAutoresizingMaskIntoConstraints = NO;
        [gFindBar addSubview:findStack];
        [content addSubview:gFindBar];
        [root addSubview:sidebar];
        [root addSubview:content];
        [root addSubview:gChatPane];
        [root addSubview:gChatDivider];
        [root addSubview:sidebarDivider];
        [NSLayoutConstraint activateConstraints:@[
            [sidebar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
            [sidebar.topAnchor constraintEqualToAnchor:root.topAnchor],
            [sidebar.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            gSidebarWidthConstraint,
            [sidebarDivider.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
            [sidebarDivider.topAnchor constraintEqualToAnchor:root.topAnchor],
            [sidebarDivider.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            [sidebarDivider.widthAnchor constraintEqualToConstant:1],
            gChatWidthConstraint,
            [gChatPane.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
            [gChatPane.topAnchor constraintEqualToAnchor:root.topAnchor],
            [gChatPane.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            [gChatDivider.trailingAnchor constraintEqualToAnchor:gChatPane.leadingAnchor],
            [gChatDivider.topAnchor constraintEqualToAnchor:root.topAnchor],
            [gChatDivider.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            [gChatDivider.widthAnchor constraintEqualToConstant:1],
            [content.leadingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
            [content.trailingAnchor constraintEqualToAnchor:gChatPane.leadingAnchor],
            [content.topAnchor constraintEqualToAnchor:root.topAnchor],
            [content.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
            [gProfilePopup.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:10],
            [gProfilePopup.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-10],
            [gProfilePopup.topAnchor constraintEqualToAnchor:sidebar.topAnchor constant:14],
            [gProfilePopup.heightAnchor constraintEqualToConstant:28],
            [scroll.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor],
            [scroll.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
            [scroll.topAnchor constraintEqualToAnchor:gProfilePopup.bottomAnchor constant:8],
            [scroll.bottomAnchor constraintEqualToAnchor:gWorkAttention.topAnchor constant:-8],
            gWorkAttentionHeight,
            [gWorkAttention.bottomAnchor constraintEqualToAnchor:gAgentButton.topAnchor constant:-2],
            [gWorkAttention.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:16],
            [gWorkAttention.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-12],
            [gAgentButton.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:10],
            [gAgentButton.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-10],
            [gAgentButton.heightAnchor constraintEqualToConstant:34],
            [gAgentButton.bottomAnchor constraintEqualToAnchor:newBtn.topAnchor constant:-8],
            [newBtn.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:10],
            [newBtn.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-10],
            [closeBtn.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-10],
            [closeBtn.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-10],
            [bar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [bar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
            [bar.topAnchor constraintEqualToAnchor:content.topAnchor],
            [bar.heightAnchor constraintEqualToConstant:44],
            [stack.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:bar.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [gPaneHost.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [gPaneHost.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
            [gPaneHost.topAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [gPaneHost.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
            [statusStack.leadingAnchor constraintEqualToAnchor:gStatusBanner.leadingAnchor],
            [statusStack.trailingAnchor constraintEqualToAnchor:gStatusBanner.trailingAnchor],
            [statusStack.topAnchor constraintEqualToAnchor:gStatusBanner.topAnchor],
            [statusStack.bottomAnchor constraintEqualToAnchor:gStatusBanner.bottomAnchor],
            [gStatusBanner.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
            [gStatusBanner.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:10],
            [gStatusBanner.leadingAnchor constraintGreaterThanOrEqualToAnchor:content.leadingAnchor constant:12],
            [gStatusBanner.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-12],
            [findStack.leadingAnchor constraintEqualToAnchor:gFindBar.leadingAnchor],
            [findStack.trailingAnchor constraintEqualToAnchor:gFindBar.trailingAnchor],
            [findStack.topAnchor constraintEqualToAnchor:gFindBar.topAnchor],
            [findStack.bottomAnchor constraintEqualToAnchor:gFindBar.bottomAnchor],
            [gFindBar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
            [gFindBar.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:10],
        ]];
        window.contentView = root;
        [window center];
        [window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        gWindow = window;
        BuildPaneHost();
        [gTable reloadData];
        NSString *preferred = gSpace[@"active"] ?: state[@"active"] ?: @"";
        if (preferred.length && TabForId(preferred)) SelectTab(preferred);
        else if (gTabs.count) SelectTab(gTabs[0][@"id"]);
        UpdateControlAvailability();
        UpdateBookmarkState();
        UpdateProfilePopup();
        UpdateChatVisibility();
        RefreshChatPane();
        RefreshChatContextStrip();
        UpdateChatSaveButton();
        if ([state[@"shellControl"] boolValue] && gSupportPath.length) StartShellControlServer(gSupportPath);
        if (gSupportPath.length) StartAgentProxyServer(gSupportPath);
        gCatalogueNames = [NSSet setWithArray:state[@"toolNames"] ?: @[]];
        RegisterAgentWindow(YES);
        RefreshAgentMode();
        return 1;
    }
}

uint64_t crab_ui_read_request(void *out, size_t capacity) {
    if (!gUiRequest || gUiRequest.length != capacity) return 0;
    [gUiRequest getBytes:out length:capacity];
    return capacity;
}

void crab_ui_complete(const void *bytes, size_t length) {
    @autoreleasepool {
        gUiRequest = nil;
        id result = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:length] options:0 error:nil];
        PresentWorkResponse([result isKindOfClass:NSDictionary.class] ? result : nil);
    }
}

uint64_t crab_ui_run(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        if (!gLaunched) {
            [NSApp finishLaunching];
            gLaunched = YES;
        }
        static NSTimeInterval lastDownloadPoll;
        while (!gClosed) {
            if (gUiRequest) return gUiRequest.length;
            @autoreleasepool {
                NSTimeInterval wait = (gShellListenFd >= 0 || gAgentProxyListenFd >= 0) ? 0.05 : 0.2;
                NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:wait]
                                                         inMode:NSDefaultRunLoopMode dequeue:YES];
                if (event) [NSApp sendEvent:event];
                if (gShellListenFd >= 0) ProcessShellControl();
                if (gAgentProxyListenFd >= 0) ProcessAgentProxy();
                NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
                if (now - lastDownloadPoll >= 0.35) {
                    lastDownloadPoll = now;
                    UpdateSiteButton();
                    RefreshChatPane();
                    RefreshCooperation();
                    RefreshAgentMode();
                    SyncWorkInbox(NO);
                    ProcessTabDownloads();
                }
            }
        }
        RegisterAgentWindow(NO);
        ShutdownShellControl();
        ShutdownAgentProxy();
        return 0;
    }
}

void crab_ui_stop(void) {
    @autoreleasepool {
        ShutdownShellControl();
        ShutdownAgentProxy();
        gClosed = YES;
        if (gWindow) [gWindow close];
    }
}

uint64_t crab_ui_confirm(const void *title, size_t titleLen, const void *message, size_t messageLen) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = Text(title, titleLen) ?: @"";
        alert.informativeText = Text(message, messageLen) ?: @"";
        [alert addButtonWithTitle:@"Deny"];
        [alert addButtonWithTitle:@"Allow Once"];
        [alert addButtonWithTitle:@"Allow Session"];
        NSModalResponse response = [alert runModal];
        if (response == NSAlertSecondButtonReturn) return 1;
        if (response == NSAlertThirdButtonReturn) return 2;
        return 0;
    }
}
