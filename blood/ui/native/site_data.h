// A sheet is bound to the profile in which it was opened. Use WebKit's
// grouped records (including HttpOnly cookies), never URL suffix matching,
// cookie values, the default store or an agent-visible browser operation.
static NSArray<WKWebsiteDataStore *> *SiteStores(NSDictionary *profile) {
    if (!profile || [profile[@"isAgent"] boolValue]) return nil;
    if (![profile[@"isIncognito"] boolValue]) {
        NSString *storage = ConversationString(profile, @"storageID");
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:ConversationString(profile, @"uuid")];
        if (!storage.length || ![uuid.UUIDString.lowercaseString isEqual:NativeProfileUUID(storage)]) return nil;
        WKWebsiteDataStore *store = [WKWebsiteDataStore dataStoreForIdentifier:uuid];
        return store ? @[store] : nil;
    }
    // Each private tab has a temporary data store of its own.
    NSMutableOrderedSet *stores = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *space in profile[@"spaces"]) {
        for (NSDictionary *tab in space[@"tabs"]) {
            WKWebsiteDataStore *store = gViews[tab[@"id"]].configuration.websiteDataStore;
            if (store.persistent) return nil;
            if (store) [stores addObject:store];
        }
    }
    return stores.array;
}

static NSString *SiteDataKinds(NSArray *entries) {
    NSMutableSet *types = [NSMutableSet set];
    for (NSDictionary *entry in entries) {
        WKWebsiteDataRecord *record = entry[@"record"];
        [types unionSet:record.dataTypes];
    }
    NSMutableArray *labels = [NSMutableArray array];
    if ([types containsObject:WKWebsiteDataTypeCookies]) {
        [labels addObject:@"Cookies"];
        [types removeObject:WKWebsiteDataTypeCookies];
    }
    NSSet *caches = [NSSet setWithObjects:WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                     WKWebsiteDataTypeFetchCache, nil];
    if ([types intersectsSet:caches]) {
        [types minusSet:caches];
        [labels addObject:@"Cache"];
    }
    if (types.count) [labels addObject:@"Storage"];
    return [labels componentsJoinedByString:@", "];
}

// Only this allowlist reaches the table, tooltips or accessibility tree.
// Cookie paths can also contain sign-in details. Don't retain the cookie.
static NSDictionary *CookieSummary(NSHTTPCookie *cookie) {
    NSString *protection = cookie.secure ? (cookie.HTTPOnly ? @"Secure, HttpOnly" : @"Secure") :
        (cookie.HTTPOnly ? @"HttpOnly" : @"—");
    NSString *expires = cookie.sessionOnly || !cookie.expiresDate ? @"Session" :
        FormatWhen(@(cookie.expiresDate.timeIntervalSince1970));
    return @{@"Website":SingleLineLabel(cookie.domain, 255), @"Name":SingleLineLabel(cookie.name, 256),
             @"Protection":protection, @"Expires":expires};
}

@interface CrabSiteData : NSPanel <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property(nonatomic, weak) CrabWindowController *owner;
@property(nonatomic, strong) NSDictionary *profile;
@property(nonatomic, copy) NSString *storageID, *uuid;
@property(nonatomic) BOOL incognito;
@property(nonatomic, strong) NSSegmentedControl *section;
@property(nonatomic, strong) NSSearchField *search;
@property(nonatomic, strong) NSTableView *table;
@property(nonatomic, strong) NSTextField *detail, *status;
@property(nonatomic, strong) NSButton *removeSite, *removeAll, *refresh;
@property(nonatomic, strong) NSButton *separate;
@property(nonatomic, strong) NSTextField *legacyNote;
@property(nonatomic) BOOL checking, checked;
@property(nonatomic) NSUInteger linkRevision;
@property(nonatomic, strong) NSArray<WKWebsiteDataStore *> *stores;
@property(nonatomic, strong) NSDictionary<NSString *, NSArray *> *records;
@property(nonatomic, strong) NSArray<NSDictionary *> *rows, *matches;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) BOOL busy;
- (void)done:(id)sender;
- (void)finish:(NSString *)message;
@end

static NSArray *gLegacyProfiles;
static uint64_t gSeparateStorage;
uint64_t crab_ui_separate_storage(void) { return gClosed ? gSeparateStorage : 0; }
static void CloseSiteDataFor(CrabWindowController *owner) {
    if (owner) [owner->_siteData done:nil];
    else for (CrabWindowController *ui in gWindows.copy) [ui->_siteData done:nil];
}

// A private tab can close in a different window. Invalidate its outstanding
// review without closing the other window’s sheet or disturbing its search.
static void ForgetPrivateStore(WKWebView *web) {
    for (CrabWindowController *ui in gWindows) {
        CrabSiteData *panel = ui->_siteData;
        if (!panel.incognito || !web || ![panel.stores containsObject:web.configuration.websiteDataStore]) continue;
        panel.records = nil;
        panel.rows = nil;
        panel.stores = nil;
        [panel finish:@"A private tab closed. Refresh to see the remaining website data."];
        if (panel.attachedSheet) [panel endSheet:panel.attachedSheet returnCode:NSModalResponseCancel];
    }
}

@implementation CrabSiteData
- (instancetype)initForWindow:(CrabWindowController *)owner {
    self = [super initWithContentRect:NSMakeRect(0, 0, 660, 470) styleMask:NSWindowStyleMaskTitled
        backing:NSBackingStoreBuffered defer:NO];
    if (!self) return nil;
    _owner = owner;
    _profile = ProfileForId(owner->_space[@"profileId"]);
    _storageID = [_profile[@"storageID"] copy];
    _uuid = [_profile[@"uuid"] copy];
    _incognito = [_profile[@"isIncognito"] boolValue];
    self.releasedWhenClosed = NO;
    self.hidesOnDeactivate = NO;
    self.title = @"Website Data";
    _section = [NSSegmentedControl segmentedControlWithLabels:@[@"Websites", @"Cookies"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(reload:)];
    _section.selectedSegment = 0;
    _section.accessibilityLabel = @"Website data view";
    _detail = SetupLabel(@"", NO);
    [_detail.heightAnchor constraintGreaterThanOrEqualToConstant:34].active = YES;
    _search = [NSSearchField new];
    _search.delegate = self;
    _table = [NSTableView new];
    _table.delegate = self;
    _table.dataSource = self;
    _table.rowHeight = 26;
    _table.style = NSTableViewStyleInset;
    _table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    NSScrollView *scroll = [NSScrollView new];
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.documentView = _table;
    scroll.borderType = NSBezelBorder;
    _status = SetupLabel(@"", NO);
    [_status.heightAnchor constraintGreaterThanOrEqualToConstant:34].active = YES;
    _refresh = [NSButton buttonWithTitle:@"Refresh" target:self action:@selector(reload:)];
    _removeSite = [NSButton buttonWithTitle:@"Remove…" target:self action:@selector(confirmRemoval:)];
    _removeAll = [NSButton buttonWithTitle:@"Remove All…" target:self action:@selector(confirmRemoval:)];
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(done:)];
    done.keyEquivalent = @"\r";
    NSString *heading = [NSString stringWithFormat:@"Website Data · %@", ProfileDisplayName(_profile)];
    NSMutableArray *views = [NSMutableArray arrayWithObjects:SetupRow(@[SetupLabel(heading, YES), [NSView new], _section]), _detail,
        _search, scroll, _status, SetupRow(@[_removeSite, _removeAll, [NSView new], _refresh, done]), nil];
    if (gLegacyProfiles.count && ![_profile[@"isIncognito"] boolValue]) {
        _legacyNote = SetupLabel(@"Older profiles may share storage across workspaces. Check Keychain for Google links before separating them.", NO);
        _separate = [NSButton buttonWithTitle:@"Check Google Links" target:self action:@selector(separate:)];
        [_separate setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [views addObjectsFromArray:@[SecurityDivider(), SetupRow(@[_legacyNote, _separate])]];
    }
    NSStackView *stack = SecurityStack(self.contentView, views, 20);
    [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-20].active = YES;
    self.initialFirstResponder = _search;
    return self;
}
- (BOOL)showingCookies { return _section.selectedSegment == 1; }
- (void)configureTable {
    BOOL cookies = self.showingCookies;
    _removeSite.hidden = _removeAll.hidden = cookies;
    _search.placeholderString = _search.accessibilityLabel = cookies ? @"Search domains or cookie names" : @"Search websites";
    _table.accessibilityLabel = cookies ? @"Cookie details" : @"Website data by domain";
    _detail.stringValue = cookies ?
        (_incognito ? @"Cookies from open private tabs. Values are hidden. Closing a private tab discards its cookies." :
            @"Cookie values are hidden. To remove a site’s cookies and other stored data, choose Websites.") :
        (_incognito ? @"Only open tabs in this private profile are included. Closing a private tab discards its data." :
            @"Removing data can sign you out and clear offline work. Open pages can store data again.");
    for (NSTableColumn *column in _table.tableColumns.copy) [_table removeTableColumn:column];
    NSDictionary *widths = @{@"Website":@133, @"Name":@98, @"Protection":@112, @"Expires":@158};
    for (NSString *key in (cookies ? @[@"Website", @"Name", @"Protection", @"Expires"] : @[@"Website", @"Data stored"])) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:key];
        column.title = cookies && [key isEqual:@"Website"] ? @"Domain" : key;
        column.minWidth = 84;
        column.width = cookies ? [widths[key] doubleValue] : 265;
        [_table addTableColumn:column];
    }
    // A direct View → Cookies command can run before the sheet is laid out.
    [self.contentView layoutSubtreeIfNeeded];
    [_table sizeToFit];
}
- (BOOL)current {
    CrabWindowController *owner = _owner;
    return owner && self == owner->_siteData && !gLocked && !gClosed && !owner->_retired &&
        ProfileForId(owner->_space[@"profileId"]) == _profile && [_profile[@"storageID"] isEqual:_storageID] &&
        [_profile[@"uuid"] isEqual:_uuid] && [_profile[@"isIncognito"] boolValue] == _incognito;
}
- (NSString *)selectedSite {
    NSInteger row = _table.selectedRow;
    return !self.showingCookies && row >= 0 && (NSUInteger)row < _matches.count ? _matches[row][@"Website"] : nil;
}
- (void)updateActions {
    _section.enabled = !_busy;
    _refresh.enabled = !_busy;
    _removeSite.enabled = !_busy && self.selectedSite != nil;
    _removeAll.enabled = !self.showingCookies && !_busy && _records.count && !_search.stringValue.length;
    _separate.enabled = !_busy && !_checking;
    _separate.title = _checked ? @"Separate Storage…" : @"Check Google Links";
}
- (void)filter {
    NSString *query = _search.stringValue;
    NSMutableArray *matches = [NSMutableArray array];
    for (NSDictionary *row in _rows) {
        if (!query.length || [row[@"Website"] localizedCaseInsensitiveContainsString:query] ||
            [row[@"Name"] localizedCaseInsensitiveContainsString:query]) [matches addObject:row];
    }
    _matches = matches;
    [_table deselectAll:nil];
    [_table reloadData];
    [self updateActions];
    if (!_busy && _rows) {
        BOOL cookies = self.showingCookies;
        if (!_rows.count) _status.stringValue = cookies ? @"No cookies in this profile." : @"No website data in this profile.";
        else if (!_matches.count) _status.stringValue = cookies ? @"No cookies match your search." : @"No websites match your search.";
        else if (_matches.count == 1) _status.stringValue = cookies ? @"1 cookie" : @"1 website";
        else _status.stringValue = [NSString stringWithFormat:@"%lu %@", (unsigned long)_matches.count, cookies ? @"cookies" : @"websites"];
    }
}
- (void)controlTextDidChange:(NSNotification *)notice { (void)notice; [self filter]; }
- (void)tableViewSelectionDidChange:(NSNotification *)notice { (void)notice; [self updateActions]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { (void)table; return (NSInteger)_matches.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSString *value = _matches[row][column.identifier];
    NSTextField *label = [table makeViewWithIdentifier:column.identifier owner:self];
    if (!label) {
        label = [NSTextField labelWithString:@""];
        label.identifier = column.identifier;
        label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    }
    label.stringValue = label.toolTip = value;
    return label;
}
- (void)finish:(NSString *)message {
    _generation++;
    _busy = NO;
    [self filter];
    if (message) _status.stringValue = message;
}
- (NSUInteger)start:(NSString *)message {
    NSUInteger token = ++_generation;
    _busy = YES;
    _records = nil;
    _rows = nil;
    [self filter];
    _status.stringValue = message;
    __weak CrabSiteData *panel = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (panel.generation == token) [panel finish:@"WebKit hasn’t responded. Refresh to check what’s stored."];
    });
    return token;
}
// WebKit's removal callback has no error parameter. Read back the store
// before reporting success. An empty removed name means the whole profile.
- (void)loadAfterRemoving:(NSString *)removed {
    BOOL cookies = self.showingCookies;
    NSUInteger token = [self start:cookies ? @"Loading cookies…" : removed ? @"Checking website data…" : @"Loading website data…"];
    _stores = self.current ? SiteStores(_profile) : nil;
    if (!_stores) { [self finish:@"Couldn’t access this profile. Close Website Data and reopen it."]; return; }
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary dictionary];
    NSMutableArray *rows = [NSMutableArray array];
    NSSet *types = cookies ? [NSSet setWithObject:WKWebsiteDataTypeCookies] : WKWebsiteDataStore.allWebsiteDataTypes;
    dispatch_group_t group = dispatch_group_create();
    __block BOOL failed = NO;
    for (WKWebsiteDataStore *store in _stores) {
        dispatch_group_enter(group);
        // Fetching the records starts the store's network process on macOS
        // 15. Asking a cold store for cookies directly can report an empty jar.
        [store fetchDataRecordsOfTypes:types completionHandler:^(NSArray *records) {
            if (!records || token != self.generation || !self.current) failed = YES;
            else if (cookies) {
                [store.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *items) {
                    if (!items || (records.count && !items.count)) failed = YES;
                    if (token == self.generation && self.current)
                        for (NSHTTPCookie *cookie in items) [rows addObject:CookieSummary(cookie)];
                    dispatch_group_leave(group);
                }];
                return;
            } else {
                for (WKWebsiteDataRecord *record in records) {
                    NSString *name = record.displayName;
                    if (!name.length) { failed = YES; continue; }
                    if (!groups[name]) groups[name] = [NSMutableArray array];
                    [groups[name] addObject:@{@"store":store, @"record":record}];
                }
            }
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        if (token != self.generation) return;
        if (failed || !self.current) { [self finish:@"Couldn’t verify this profile’s website data. Try Refresh."]; return; }
        if (!cookies) {
            self.records = groups;
            for (NSString *name in groups)
                [rows addObject:@{@"Website":name, @"Data stored":SiteDataKinds(groups[name])}];
        }
        self.rows = [rows sortedArrayUsingDescriptors:@[
            [NSSortDescriptor sortDescriptorWithKey:@"Website" ascending:YES selector:@selector(localizedStandardCompare:)],
            [NSSortDescriptor sortDescriptorWithKey:@"Name" ascending:YES selector:@selector(localizedStandardCompare:)]
        ]];
        NSString *message = nil;
        if (removed) {
            BOOL remains = removed.length ? groups[removed].count > 0 : groups.count > 0;
            message = remains ? @"Some data remains or was stored again. Close the site’s tabs and try again." :
                removed.length ? [NSString stringWithFormat:@"Removed data for %@.", removed] : @"All website data removed.";
        }
        [self finish:message];
    });
}
- (void)reload:(id)sender {
    if (_busy || !self.current || self.attachedSheet) return;
    // Clear the previous rows first. AppKit requests cells synchronously
    // while adding columns, before the new data has arrived.
    [self loadAfterRemoving:nil];
    if (!_table.numberOfColumns || sender == _section) [self configureTable];
}
- (void)removeConfirmed:(NSString *)site {
    if (!self.current || self.showingCookies || _busy || !_records.count || !site) return;
    NSArray *selected = _records[site];
    if (site.length && !selected.count) return;
    NSUInteger token = [self start:@"Removing website data…"];
    dispatch_group_t group = dispatch_group_create();
    NSSet *types = WKWebsiteDataStore.allWebsiteDataTypes;
    if (site.length) {
        for (NSDictionary *row in selected) {
            dispatch_group_enter(group);
            [row[@"store"] removeDataOfTypes:types forDataRecords:@[row[@"record"]]
                completionHandler:^{ dispatch_group_leave(group); }];
        }
    } else {
        for (WKWebsiteDataStore *store in _stores) {
            dispatch_group_enter(group);
            [store removeDataOfTypes:types modifiedSince:NSDate.distantPast completionHandler:^{ dispatch_group_leave(group); }];
        }
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        if (token == self.generation && self.current) [self loadAfterRemoving:site];
    });
}
- (void)confirmRemoval:(NSButton *)sender {
    if (!self.current || self.showingCookies || !ChosenWindow(self) || _busy || !sender.enabled) return;
    if (sender != _removeSite && sender != _removeAll) return;
    NSString *site = sender == _removeAll ? @"" : self.selectedSite;
    if (!site) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = site.length ? [NSString stringWithFormat:@"Remove data for %@ from %@?", site, ProfileDisplayName(_profile)] :
        [NSString stringWithFormat:@"Remove all website data from %@?", ProfileDisplayName(_profile)];
    NSString *detail = @"This removes cookies, caches and local website storage. You may be signed out and lose offline work. History, saved passwords and site permissions stay intact.";
    if (![_profile[@"isIncognito"] boolValue] && ![_profile[@"storageID"] hasPrefix:@"web_"])
        detail = [detail stringByAppendingString:@" Other workspaces using this legacy store will lose this data too."];
    alert.informativeText = detail;
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:site.length ? @"Remove Data" : @"Remove All"].hasDestructiveAction = YES;
    NSUInteger token = _generation;
    [alert beginSheetModalForWindow:self completionHandler:^(NSModalResponse response) {
        if (response != NSAlertSecondButtonReturn) return;
        AfterSheet(self.owner, self, alert.window, ^{
            if (token == self.generation) [self removeConfirmed:site];
        });
    }];
}
// A check never quits, opens another sheet or reads a credential value.
// A separate click confirms the affected set after all queued Keychain
// writes. A subsequent link/unlink invalidates that check, even on failure.
- (BOOL)validateMigration {
    if (!self.current || !gLegacyProfiles.count || _incognito) return NO;
    if (_checked && _linkRevision != gLinkRevision) {
        _checked = NO;
        _legacyNote.stringValue = @"Account settings changed. Check Google links again.";
        [self updateActions];
        return NO;
    }
    struct stat marker;
    if (!gAccessPath.length || (gAccessFD >= 0 ? !ValidLockFile(gAccessFD) :
        !lstat(gAccessPath.fileSystemRepresentation, &marker) || errno != ENOENT)) {
        _legacyNote.stringValue = @"Browser protection changed. Quit and reopen CrabScape before separating storage.";
        return NO;
    }
    if (gSecurity || gAccount) {
        _legacyNote.stringValue = @"Close Account & Security before separating storage.";
        return NO;
    }
    for (CrabWindowController *ui in gWindows) {
        if (ui->_siteData && ui->_siteData != self) {
            _legacyNote.stringValue = @"Close Website Data in other windows before separating storage.";
            return NO;
        }
    }
    for (NSDictionary *row in gLegacyProfiles) {
        if ([row[@"isAgentProfile"] boolValue]) continue;
        NSDictionary *profile = ProfileForId(row[@"id"][@"rawValue"]);
        if (![profile[@"storageID"] isEqual:row[@"storageID"]] ||
            ![profile[@"uuid"] isEqual:NativeProfileUUID(row[@"storageID"])] ||
            ![profile[@"name"] isEqual:row[@"name"]]) {
            _legacyNote.stringValue = @"Profiles changed. Quit and reopen CrabScape before separating storage.";
            return NO;
        }
    }
    if (LiveAgentSessions(YES).count) {
        _legacyNote.stringValue = @"Disconnect all agents before separating storage.";
        return NO;
    }
    NSDictionary *work = ClosingWork(nil,nil);
    if (work) {
        _legacyNote.stringValue = [work[@"downloads"] count] ? @"Finish or cancel downloads before separating storage." :
            @"Review unfinished work in your browser windows before separating storage.";
        return NO;
    }
    return YES;
}
- (void)checkLinks {
    if (_checking || ![self validateMigration]) return;
    _checking = YES;
    _checked = NO;
    _linkRevision = gLinkRevision;
    [self updateActions];
    _legacyNote.stringValue = @"Checking for Google links in Keychain…";
    dispatch_group_t group = dispatch_group_create();
    __block NSString *problem = nil;
    for (NSDictionary *row in gLegacyProfiles) {
        if ([row[@"isAgentProfile"] boolValue]) continue;
        NSDictionary *profile = ProfileForId(row[@"id"][@"rawValue"]);
        NSString *scope = ProfileAccountScope(profile);
        if (!scope.length) { problem = @"Couldn’t verify this profile."; break; }
        dispatch_group_enter(group);
        ProfileKeychain(scope, @"preview_secret_list", nil, ^(NSDictionary *result) {
            if (result[@"error"] || ![result[@"accounts"] isKindOfClass:NSArray.class]) {
                problem = @"Couldn’t check Google links. Check Keychain access and try again.";
            } else if ([result[@"accounts"] count]) {
                problem = [NSString stringWithFormat:@"Unlink Google in Account & Security for %@ first.", row[@"name"]];
            }
            dispatch_group_leave(group);
        });
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        self.checking = NO;
        if (!self.current) return;
        if (self.linkRevision != gLinkRevision) problem = @"Account settings changed. Check Google links again.";
        self.checked = !problem;
        self.legacyNote.stringValue = problem ?: @"Ready to separate the older profiles. Review what will change before quitting.";
        [self updateActions];
    });
}
- (void)separate:(id)sender {
    (void)sender;
    if (!ChosenWindow(self) || _busy || _checking || !self.current) return;
    if (!_checked) { [self checkLinks]; return; }
    if (![self validateMigration]) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Separate storage and quit CrabScape?";
    NSString *names = [[gLegacyProfiles valueForKey:@"name"] componentsJoinedByString:@", "];
    alert.informativeText = [NSString stringWithFormat:
        @"Profiles: %@. Their tabs, history and bookmarks stay here. They’ll start signed out with fresh site permissions. Add saved passwords again as needed.\n\n"
         "Nothing is copied or deleted from the old website data or Keychain. Save your work first. Quitting closes private tabs and unsaved forms.", names];
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Separate & Quit"].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:self completionHandler:^(NSModalResponse response) {
        if (response != NSAlertSecondButtonReturn) return;
        AfterSheet(self.owner, self, alert.window, ^{
            if ([self validateMigration] && FinishQuit()) gSeparateStorage = gAccessFD >= 0 ? 2 : 1;
        });
    }];
}
- (void)cancelOperation:(id)sender { [self done:sender]; }
- (void)done:(id)sender {
    (void)sender;
    _generation++;
    _records = nil;
    _rows = _matches = nil;
    _stores = nil;
    if (self.attachedSheet) [self endSheet:self.attachedSheet returnCode:NSModalResponseCancel];
    [self.sheetParent endSheet:self];
    CrabWindowController *owner = _owner;
    if (owner && owner->_siteData == self) owner->_siteData = nil;
}
@end

@implementation CrabWindowController (WebsiteData)
- (void)showSiteData:(id)sender { [self openSiteData:sender cookies:NO]; }
- (void)showCookies:(id)sender { [self openSiteData:sender cookies:YES]; }
- (void)openSiteData:(id)sender cookies:(BOOL)cookies {
    NSWindow *parent = [sender isKindOfClass:NSView.class] && [sender window] == _settingsPanel ? _settingsPanel : _window;
    if (_retired || !ChosenWindow(parent)) return;
    if (_siteData) { ShowWithoutActivation(_siteData); return; }
    _siteData = [[CrabSiteData alloc] initForWindow:self];
    _siteData.section.selectedSegment = cookies ? 1 : 0;
    [_siteData reload:nil];
    [parent beginSheet:_siteData completionHandler:nil];
}
@end
