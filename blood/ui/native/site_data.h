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

@interface CrabSiteData : NSPanel <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property(nonatomic, weak) CrabWindowController *owner;
@property(nonatomic, strong) NSDictionary *profile;
@property(nonatomic, copy) NSString *storageID, *uuid;
@property(nonatomic) BOOL incognito;
@property(nonatomic, strong) NSSearchField *search;
@property(nonatomic, strong) NSTableView *table;
@property(nonatomic, strong) NSTextField *status;
@property(nonatomic, strong) NSButton *removeSite, *removeAll, *refresh;
@property(nonatomic, strong) NSButton *separate;
@property(nonatomic, strong) NSTextField *legacyNote;
@property(nonatomic) BOOL checking, checked;
@property(nonatomic) NSUInteger linkRevision;
@property(nonatomic, strong) NSArray<WKWebsiteDataStore *> *stores;
@property(nonatomic, strong) NSDictionary<NSString *, NSArray *> *records;
@property(nonatomic, strong) NSArray<NSString *> *sites;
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
        panel.stores = nil;
        [panel finish:@"A private tab closed. Refresh to see the remaining website data."];
        if (panel.attachedSheet) [panel endSheet:panel.attachedSheet returnCode:NSModalResponseCancel];
    }
}

@implementation CrabSiteData
- (instancetype)initForWindow:(CrabWindowController *)owner {
    self = [super initWithContentRect:NSMakeRect(0, 0, 564, 470) styleMask:NSWindowStyleMaskTitled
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
    _search = [NSSearchField new];
    _search.placeholderString = @"Search websites";
    _search.accessibilityLabel = @"Search websites";
    _search.delegate = self;
    _table = [NSTableView new];
    _table.delegate = self;
    _table.dataSource = self;
    _table.accessibilityLabel = @"Website data by domain";
    _table.rowHeight = 26;
    _table.style = NSTableViewStyleInset;
    _table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    for (NSString *title in @[@"Website", @"Data stored"]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:title];
        column.title = title;
        column.width = _table.numberOfColumns ? 202 : 265;
        column.minWidth = 120;
        [_table addTableColumn:column];
    }
    NSScrollView *scroll = [NSScrollView new];
    scroll.hasVerticalScroller = YES;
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
    NSString *detail = [_profile[@"isIncognito"] boolValue] ?
        @"Only open tabs in this private profile are included. Closing a private tab discards its data." :
        @"Websites can store cookies, cache files and other data. Removing data can sign you out. Open pages can store data again.";
    NSMutableArray *views = [NSMutableArray arrayWithObjects:SetupLabel(heading, YES), SetupLabel(detail, NO),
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
- (BOOL)current {
    CrabWindowController *owner = _owner;
    return owner && self == owner->_siteData && !gLocked && !gClosed && !owner->_retired &&
        ProfileForId(owner->_space[@"profileId"]) == _profile && [_profile[@"storageID"] isEqual:_storageID] &&
        [_profile[@"uuid"] isEqual:_uuid] && [_profile[@"isIncognito"] boolValue] == _incognito;
}
- (NSString *)selectedSite {
    NSInteger row = _table.selectedRow;
    return row >= 0 && (NSUInteger)row < _sites.count ? _sites[row] : nil;
}
- (void)updateActions {
    _refresh.enabled = !_busy;
    _removeSite.enabled = !_busy && self.selectedSite != nil;
    _removeAll.enabled = !_busy && _records.count && !_search.stringValue.length;
    _separate.enabled = !_busy && !_checking;
    _separate.title = _checked ? @"Separate Storage…" : @"Check Google Links";
}
- (void)filter {
    NSMutableArray *sites = [NSMutableArray array];
    NSString *query = _search.stringValue;
    for (NSString *name in _records)
        if (!query.length || [name localizedCaseInsensitiveContainsString:query]) [sites addObject:name];
    _sites = [sites sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    [_table deselectAll:nil];
    [_table reloadData];
    [self updateActions];
    if (!_busy && _records) {
        _status.stringValue = !_records.count ? @"No website data in this profile." : !_sites.count ?
            @"No websites match your search." : _sites.count == 1 ? @"1 website" :
            [NSString stringWithFormat:@"%lu websites", (unsigned long)_sites.count];
    }
}
- (void)controlTextDidChange:(NSNotification *)notice { (void)notice; [self filter]; }
- (void)tableViewSelectionDidChange:(NSNotification *)notice { (void)notice; [self updateActions]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { (void)table; return (NSInteger)_sites.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSString *name = _sites[row];
    NSString *value = [column.identifier isEqual:@"Website"] ? name : SiteDataKinds(_records[name]);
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
    NSUInteger token = [self start:removed ? @"Checking website data…" : @"Loading website data…"];
    _stores = self.current ? SiteStores(_profile) : nil;
    if (!_stores) { [self finish:@"Couldn’t access this profile. Close Website Data and reopen it."]; return; }
    NSMutableDictionary<NSString *, NSMutableArray *> *rows = [NSMutableDictionary dictionary];
    dispatch_group_t group = dispatch_group_create();
    __block BOOL failed = NO;
    for (WKWebsiteDataStore *store in _stores) {
        dispatch_group_enter(group);
        [store fetchDataRecordsOfTypes:WKWebsiteDataStore.allWebsiteDataTypes completionHandler:^(NSArray *records) {
            if (!records) failed = YES;
            for (WKWebsiteDataRecord *record in records) {
                NSString *name = record.displayName;
                if (!name.length) { failed = YES; continue; }
                if (!rows[name]) rows[name] = [NSMutableArray array];
                [rows[name] addObject:@{@"store":store, @"record":record}];
            }
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        if (token != self.generation) return;
        if (failed || !self.current) { [self finish:@"Couldn’t verify this profile’s website data. Try Refresh."]; return; }
        self.records = rows;
        NSString *message = nil;
        if (removed) {
            BOOL remains = removed.length ? rows[removed].count > 0 : rows.count > 0;
            message = remains ? @"Some data remains or was stored again. Close the site’s tabs and try again." :
                removed.length ? [NSString stringWithFormat:@"Removed data for %@.", removed] : @"All website data removed.";
        }
        [self finish:message];
    });
}
- (void)reload:(id)sender { (void)sender; if (!_busy) [self loadAfterRemoving:nil]; }
- (void)removeConfirmed:(NSString *)site {
    if (!self.current || _busy || !_records.count || !site) return;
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
    if (!self.current || !NSApp.active || !self.keyWindow || self.attachedSheet || _busy || !sender.enabled) return;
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
        if (response == NSAlertSecondButtonReturn && token == self.generation && NSApp.active)
            [self removeConfirmed:site];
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
    if (!NSApp.active || !self.keyWindow || self.attachedSheet || _busy || _checking || !self.current) return;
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
        if (response != NSAlertSecondButtonReturn || !NSApp.active || ![self validateMigration]) return;
        if (RequestQuit()) gSeparateStorage = gAccessFD >= 0 ? 2 : 1;
    }];
}
- (void)cancelOperation:(id)sender { [self done:sender]; }
- (void)done:(id)sender {
    (void)sender;
    _generation++;
    _records = nil;
    _stores = nil;
    if (self.attachedSheet) [self endSheet:self.attachedSheet returnCode:NSModalResponseCancel];
    [self.sheetParent endSheet:self];
    CrabWindowController *owner = _owner;
    if (owner && owner->_siteData == self) owner->_siteData = nil;
}
@end

@implementation CrabWindowController (WebsiteData)
- (void)showSiteData:(id)sender {
    NSWindow *parent = [sender isKindOfClass:NSView.class] && [sender window] == _settingsPanel ? _settingsPanel : _window;
    if (gLocked || _retired || !NSApp.active || !parent.keyWindow || parent.attachedSheet) return;
    if (_siteData) { ShowWithoutActivation(_siteData); return; }
    _siteData = [[CrabSiteData alloc] initForWindow:self];
    [parent beginSheet:_siteData completionHandler:nil];
    [_siteData reload:nil];
}
@end
