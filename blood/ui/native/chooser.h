// AppKit presents one local chooser for menu commands, open tabs and address
// suggestions. Blood ranks display strings; only this window can resolve an
// index back into an action or a tab. No keystrokes go to a search provider.
typedef NS_ENUM(NSInteger, CrabChoiceMode) { ChoiceAddress, ChoiceCommands, ChoiceTabs };
static NSMutableDictionary *gCommandUsage;
static NSString *gCommandUsageNotice;
static NSSet<NSString *> *gCommandSelectors;

static NSString *CommandUsagePath(void) {
    return [gSupportPath stringByAppendingPathComponent:@"command-usage.json"];
}

@interface CrabBrowserApplication : NSApplication
@end
@implementation CrabBrowserApplication
- (void)sendEvent:(NSEvent *)event {
    // Include input in Library and Page Thread panels as well as browser windows.
    if (event.type == NSEventTypeKeyDown || event.type == NSEventTypeScrollWheel ||
        event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeRightMouseDown ||
        event.type == NSEventTypeOtherMouseDown) ++gInputRevision;
    [super sendEvent:event];
}
- (BOOL)sendAction:(SEL)action to:(id)target from:(id)sender {
    CrabWindowController *ui = [target isKindOfClass:CrabWindowController.class] ? target : nil;
    if (gLocked && ui) return NO;
    NSString *key = ui && action && !ui->_retired && !ActiveProfileIncognito(ui) ? NSStringFromSelector(action) : nil;
    BOOL record = gCommandUsage && key && [gCommandSelectors containsObject:key];
    BOOL handled = [super sendAction:action to:target from:sender];
    if (handled && record) {
        NSDictionary *previous = gCommandUsage[key];
        NSUInteger n = MIN([previous[@"uses"] unsignedIntegerValue],999999);
        gCommandUsage[key] = @{@"uses":@(n+1),@"last":@(NSDate.date.timeIntervalSince1970)};
        if (!WritePrivateJSON(CommandUsagePath(), gCommandUsage)) {
            gCommandUsage = nil;
            gCommandUsageNotice = @"Couldn’t save command rankings. Check support folder permissions and free space.";
        }
    }
    return handled;
}
@end

static void LoadCommandUsage(void) {
    NSMutableSet *keys = [NSMutableSet set];
    for (NSMenuItem *group in NSApp.mainMenu.itemArray) {
        for (NSMenuItem *item in group.submenu.itemArray) {
            if ([item.target isKindOfClass:CrabWindowController.class] && item.action && item.action != @selector(showCommands:))
                [keys addObject:NSStringFromSelector(item.action)];
        }
    }
    if (gCommandSelectors) { gCommandSelectors = keys; return; }
    gCommandSelectors = keys;
    NSData *data;
    if (!BNKReadStore(CommandUsagePath(), 1024 * 1024, &data)) {
        gCommandUsageNotice = @"Couldn’t read command-usage.json. Command rankings won’t be saved this session.";
        return;
    }
    id saved = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : @{};
    if (![saved isKindOfClass:NSDictionary.class]) {
        if (!BNKPreserveStore(CommandUsagePath(), data)) {
            gCommandUsageNotice = @"Couldn’t back up command-usage.json. Command rankings won’t be saved this session.";
            return;
        }
        gCommandUsageNotice = @"CrabScape saved a recovery copy of command-usage.json. Command rankings will start fresh.";
        saved = @{};
    }
    gCommandUsage = [NSMutableDictionary dictionary];
    for (NSString *key in keys) {
        id entry = saved[key];
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSNumber *n = ConversationNumber(entry,@"uses"), *last = ConversationNumber(entry,@"last");
        if (n.doubleValue > 0 && n.doubleValue<=1000000 && last.doubleValue>0)
            gCommandUsage[key] = @{@"uses":@(n.unsignedIntegerValue),@"last":last};
    }
}

static NSString *Shortcut(NSMenuItem *item) {
    NSString *key = item.keyEquivalent;
    if (!key.length) return @"";
    if ([key isEqual:@"\t"] || [key isEqual:@"\x19"]) key = @"⇥";
    NSEventModifierFlags f = item.keyEquivalentModifierMask;
    return [NSString stringWithFormat:@"%@%@%@%@%@",
        (f & NSEventModifierFlagControl) ? @"⌃" : @"", (f & NSEventModifierFlagOption) ? @"⌥" : @"",
        (f & NSEventModifierFlagShift) || ![key isEqual:key.lowercaseString] ? @"⇧" : @"",
        (f & NSEventModifierFlagCommand) ? @"⌘" : @"", key.uppercaseString];
}

static NSString *SearchText(NSString *value) {
    return [[value stringByFoldingWithOptions:NSDiacriticInsensitiveSearch|NSWidthInsensitiveSearch
        locale:NSLocale.currentLocale] lowercaseString];
}

static NSString *CommandSymbol(NSString *key, NSMenuItem *item) {
    static NSDictionary<NSString *,NSString *> *symbols;
    if (!symbols) symbols = @{
        @"showSettings:":@"gearshape", @"newTab:":@"plus.square", @"newWindow:":@"macwindow.badge.plus",
        @"closeTab:":@"xmark.square", @"closeWindow:":@"xmark.rectangle",
        @"reopenTab:":@"arrow.uturn.backward.square", @"reopenWindow:":@"arrow.uturn.backward",
        @"splitRight:":@"rectangle.split.2x1", @"splitDown:":@"rectangle.split.1x2",
        @"printPage:":@"printer", @"exportPDF:":@"doc.richtext", @"showFind:":@"magnifyingglass",
        @"findNext:":@"chevron.down", @"findPrevious:":@"chevron.up", @"focusLocation:":@"globe",
        @"showTabs:":@"macwindow.on.rectangle", @"toggleSidebar:":@"sidebar.leading",
        @"previousTab:":@"chevron.up", @"nextTab:":@"chevron.down",
        @"back:":@"arrow.left", @"forward:":@"arrow.right", @"reload:":@"arrow.clockwise",
        @"reloadFromOrigin:":@"arrow.clockwise.circle", @"stop:":@"xmark",
        @"actualSize:":@"1.magnifyingglass", @"zoomIn:":@"plus.magnifyingglass", @"zoomOut:":@"minus.magnifyingglass",
        @"renameTab:":@"pencil", @"togglePinTab:":@"pin", @"toggleMute:":@"speaker.slash",
        @"toggleBookmark:":@"star", @"showPermissions:":@"lock", @"showCookies:":@"internaldrive",
        @"showSiteData:":@"externaldrive",
        @"handoff:":@"hand.raised", @"shareSelection:":@"text.quote", @"snip:":@"crop",
        @"reviewClips:":@"paperclip", @"showSetup:":@"person.crop.circle.badge.plus", @"reviewAgent:":@"checkmark.shield",
        @"showWork:":@"tray", @"keepAgentTab:":@"rectangle.badge.plus", @"pauseAgents:":@"pause.circle", @"endAgents:":@"stop.circle",
        @"showHistory:":@"clock", @"showBookmarks:":@"star", @"showDownloads:":@"arrow.down.circle", @"showSaved:":@"bookmark"
    };
    return symbols[key] ?: ([item.menu.title isEqual:@"Agent"] ? @"person.2" : @"command");
}

static NSArray *ChoiceRows(CrabWindowController *ui, CrabChoiceMode mode) {
    NSMutableArray *rows = [NSMutableArray array];
    BOOL private = ActiveProfileIncognito(ui);
    NSMutableSet *seen = [NSMutableSet set];
    if (mode == ChoiceCommands) {
        for (NSMenuItem *group in NSApp.mainMenu.itemArray) {
            for (NSMenuItem *item in group.submenu.itemArray) {
                if (!item.action || item.hidden || item.target != ui) continue;
                NSString *key = NSStringFromSelector(item.action);
                if (![gCommandSelectors containsObject:key] || [seen containsObject:key]) continue;
                [seen addObject:key];
                BOOL enabled = [ui validateMenuItem:item] && (item.menu.autoenablesItems || item.enabled);
                [rows addObject:@{@"title":item.title,@"detail":item.menu.title,@"hint":Shortcut(item),
                    @"symbol":CommandSymbol(key,item),@"item":item,@"enabled":@(enabled),
                    @"usage":private ? @{} : gCommandUsage[key] ?: @{}}];
            }
        }
        return rows;
    }
    for (NSDictionary *tab in ui->_tabs) {
        NSString *tid = tab[@"id"];
        WKWebView *web = gViews[tid];
        NSString *url = CommittedAddress(web) ?: tab[@"url"] ?: @"";
        NSString *title = [tab[@"renamed"] boolValue] ? tab[@"title"] : WebTitle(web, tab[@"title"]);
        if ([tid isEqual:ui->_activeTab] && mode == ChoiceAddress) continue;
        if (TransientAddress(url)) { url = @""; title = @"Sign in"; }
        [seen addObject:url];
        [rows addObject:@{@"title":title.length ? title : @"New Tab", @"detail":url, @"tab":tid,@"tier":@2,
            @"symbol":@"macwindow", @"hint":[tid isEqual:ui->_activeTab] ? @"Current" : @"Switch to Tab"}];
    }
    if (mode == ChoiceTabs || private) return rows;
    // A failed history recovery leaves recording disabled for this session.
    for (NSArray *source in @[gBookmarks, gHistory ?: @[]]) {
        BOOL saved = source==gBookmarks;
        for (NSDictionary *row in source) {
            if (![RowProfileId(row) isEqual:ui->_space[@"profileId"]]) continue;
            NSString *url = ConversationString(row,@"url");
            if (!CanSaveWebURL(url) || [seen containsObject:url]) continue;
            [seen addObject:url];
            NSString *title = ConversationString(row,@"title");
            [rows addObject:@{@"title":title.length ? title : HostLabel(url),@"detail":url,@"url":url,
                @"symbol":saved ? @"star" : @"clock",@"hint":saved ? @"Bookmark" : @"History",
                @"tier":saved ? @1 : @0}];
        }
    }
    return rows;
}

@interface CrabChooser : NSView <NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate>
@property(nonatomic,weak) CrabWindowController *owner;
@property(nonatomic) CrabChoiceMode mode;
@property(nonatomic,strong) NSTextField *input, *empty;
@property(nonatomic,strong) NSTableView *table;
@property(nonatomic,strong) NSScrollView *scroll;
@property(nonatomic,copy) NSArray *candidates, *results, *batch, *rankRows;
@property(nonatomic,copy) NSString *space;
@property(nonatomic) BOOL pending;
- (void)filter;
- (void)accept:(id)sender;
- (void)showOrder:(NSArray *)order;
- (BOOL)handle:(SEL)command;
@end

static void DismissChooser(CrabWindowController *ui, BOOL restore) {
    if (!ui || !ui->_chooser) return;
    CrabChooser *chooser = ui->_chooser;
    ui->_chooser = nil;
    [chooser removeFromSuperview];
    if (restore) {
        if (chooser.mode == ChoiceAddress) DiscardAddressEdit(ui);
        [ui->_window makeFirstResponder:ui->_activeTab.length ? gViews[ui->_activeTab] : nil];
    }
}

static BOOL ChooserContainsClick(CrabWindowController *ui, NSEvent *event) {
    CrabChooser *chooser = ui->_chooser;
    if (!chooser) return NO;
    NSPoint p = event.locationInWindow;
    if ((!chooser.hidden && NSPointInRect([chooser convertPoint:p fromView:nil],chooser.bounds)) ||
        NSPointInRect([chooser.input convertPoint:p fromView:nil],chooser.input.bounds)) return YES;
    // A click outside address suggestions belongs to the clicked control.
    // Escape is the explicit request to discard the address edit.
    DismissChooser(ui,chooser.mode != ChoiceAddress);
    return NO;
}
@implementation CrabChooser
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,.5,.5) xRadius:14 yRadius:14];
    [NSColor.windowBackgroundColor setFill]; [path fill];
    [NSColor.separatorColor setStroke]; [path stroke];
}
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; self.needsDisplay=YES; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { (void)tableView; return (NSInteger)_results.count; }
- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    (void)tableView;
    NSDictionary *item = _results[(NSUInteger)row];
    BOOL enabled = !item[@"enabled"] || [item[@"enabled"] boolValue];
    BOOL compact = _mode == ChoiceCommands;
    CGFloat width = column.width, height = _table.rowHeight;
    NSTableCellView *cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0,0,width,height)];
    NSImageView *icon = [NSImageView imageViewWithImage:SymbolImage(item[@"symbol"],@"",14,NSFontWeightMedium,
        enabled ? NSColor.secondaryLabelColor : NSColor.disabledControlTextColor)];
    icon.frame = NSMakeRect(10, floor((height-20)/2),20,20);
    [cell addSubview:icon];
    NSTextField *key = [NSTextField labelWithString:compact && ![item[@"hint"] length] ? item[@"detail"] : item[@"hint"]];
    key.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    key.textColor = NSColor.secondaryLabelColor;
    key.alignment = NSTextAlignmentRight;
    key.frame = NSMakeRect(width-109,floor((height-17)/2),98,17);
    [cell addSubview:key];
    NSTextField *title = [NSTextField labelWithString:SingleLineLabel(item[@"title"],220)];
    title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    title.frame = NSMakeRect(39,compact ? floor((height-19)/2) : 20,width-150,19);
    title.textColor = enabled ? NSColor.labelColor : NSColor.disabledControlTextColor;
    cell.textField = title;
    [cell addSubview:title];
    if (!compact) {
        NSTextField *detail = [NSTextField labelWithString:SingleLineLabel(item[@"detail"],240)];
        detail.frame = NSMakeRect(39,3,width-150,17);
        detail.lineBreakMode = NSLineBreakByTruncatingMiddle;
        detail.font = [NSFont systemFontOfSize:11];
        detail.textColor = NSColor.secondaryLabelColor;
        [cell addSubview:detail];
    }
    cell.accessibilityLabel = [NSString stringWithFormat:@"%@, %@%@",title.stringValue,item[@"hint"],enabled ? @"" : @", unavailable"];
    cell.toolTip = item[@"detail"];
    return cell;
}
- (void)present {
    CrabWindowController *ui = self.owner;
    NSView *root = ui->_window.contentView;
    BOOL address = _mode == ChoiceAddress;
    _space = ui->_space[@"id"];
    _candidates = ChoiceRows(ui,_mode);
    self.wantsLayer = YES;
    self.layer.shadowOpacity = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency ? 0 : .25;
    self.layer.shadowRadius = 15;
    self.layer.shadowOffset = CGSizeMake(0,-4);
    if (address) _input = ui->_address;
    else {
        _input = [[NSSearchField alloc] initWithFrame:NSMakeRect(13,12,530,32)];
        _input.placeholderString = _mode==ChoiceCommands ? @"Search commands" : @"Switch to a tab";
        _input.accessibilityLabel = _input.placeholderString;
        _input.font = [NSFont systemFontOfSize:16];
        _input.delegate = self;
        _input.focusRingType = NSFocusRingTypeExterior;
        [(NSSearchField *)_input setSendsWholeSearchString:YES];
        [self addSubview:_input];
    }
    _table = [[NSTableView alloc] initWithFrame:NSZeroRect];
    _table.headerView = nil;
    _table.rowHeight = _mode==ChoiceCommands ? 32 : 43;
    _table.intercellSpacing = NSMakeSize(0,2);
    _table.backgroundColor = NSColor.clearColor;
    _table.style = NSTableViewStylePlain;
    _table.target = self; _table.action = @selector(accept:);
    _table.dataSource = self; _table.delegate = self;
    _table.accessibilityLabel = _mode==ChoiceCommands ? @"Browser commands" : address ? @"Address suggestions" : @"Open tabs";
    [_table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"choices"]];
    _scroll = [NSScrollView new];
    _scroll.drawsBackground = NO;
    _scroll.hasVerticalScroller = YES;
    _scroll.autohidesScrollers = YES;
    _scroll.documentView = _table;
    [self addSubview:_scroll];
    _empty = [NSTextField labelWithString:_mode==ChoiceCommands ? @"No matching commands" : @"No matching tabs"];
    _empty.textColor = NSColor.secondaryLabelColor;
    _empty.alignment = NSTextAlignmentCenter;
    [self addSubview:_empty];
    self.frame = NSMakeRect(0,0,MIN(NSWidth(root.bounds)-36,556),80);
    [root addSubview:self];
    [self filter];
    if (!address) {
        [ui->_window makeFirstResponder:_input];
    }
}
- (void)filter {
    _pending = YES;
    _results = @[];
    [_table reloadData];
}
- (void)showOrder:(NSArray *)order {
    CrabWindowController *ui = self.owner;
    if (!ui || ui->_chooser != self || _pending) return;
    NSMutableArray *results = [NSMutableArray array];
    for (NSNumber *index in order) {
        if (index.unsignedIntegerValue < _batch.count) [results addObject:_batch[index.unsignedIntegerValue]];
    }
    _results = results;
    BOOL address = _mode==ChoiceAddress;
    self.hidden = address && !_results.count;
    _empty.hidden = _results.count > 0;
    _scroll.hidden = !_empty.hidden;
    NSView *root = ui->_window.contentView;
    NSRect anchor = [ui->_address convertRect:ui->_address.bounds toView:root];
    CGFloat width = MIN(NSWidth(root.bounds)-36, address ? MAX(430,NSWidth(anchor)) : 556);
    CGFloat top = address ? 7 : 55;
    CGFloat y = address ? NSMinY(anchor)-7 : NSHeight(root.bounds)-64;
    CGFloat height = MIN(y-14,top+9+MAX(48, MIN(_results.count, address ? 8 : 11) * (_table.rowHeight+2)));
    CGFloat x = address ? MAX(12,MIN(NSMinX(anchor),NSWidth(root.bounds)-width-12)) : (NSWidth(root.bounds)-width)/2;
    self.frame = NSIntegralRect(NSMakeRect(x,y-height,width,height));
    if (!address) _input.frame = NSMakeRect(13,12,width-26,32);
    _scroll.frame = NSMakeRect(7,top,width-14,height-top-8);
    _empty.frame = NSMakeRect(9,top+12,width-18,21);
    _table.tableColumns.firstObject.width = NSWidth(_scroll.contentView.bounds);
    [_table reloadData];
    [_table deselectAll:nil];
    if (_results.count && !address) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    if (_results.count) [_table scrollRowToVisible:0];
    self.needsDisplay=YES;
}
- (void)controlTextDidChange:(NSNotification *)note { (void)note; [self filter]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    (void)control; (void)view;
    return [self handle:command];
}
- (BOOL)handle:(SEL)command {
    if (command==@selector(cancelOperation:)) { DismissChooser(self.owner,YES); return YES; }
    if (command==@selector(insertNewline:)) {
        if (_mode == ChoiceAddress && _table.selectedRow < 0) return NO;
        [self accept:_input];
        return YES;
    }
    BOOL down = command==@selector(moveDown:);
    if (!down && command!=@selector(moveUp:)) return NO;
    NSInteger count = (NSInteger)_results.count;
    if (count==0) return YES;
    NSInteger row = _table.selectedRow + (down ? 1 : -1);
    if (row < 0) row=count-1;
    if (row >= count) row=0;
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
    [_table scrollRowToVisible:row];
    NSAccessibilityPostNotification(_table,NSAccessibilitySelectedRowsChangedNotification);
    return YES;
}
- (void)accept:(id)sender {
    CrabWindowController *ui = self.owner;
    if (!ui || ui->_retired || ui->_chooser != self || ![_space isEqual:ui->_space[@"id"]] ||
        !ChosenWindow(ui->_window) || [(NSTextView *)_input.currentEditor hasMarkedText]) return;
    NSInteger i = sender==_table ? _table.clickedRow : _table.selectedRow;
    if (_pending || i<0 || (NSUInteger)i>=_results.count) return;
    NSDictionary *row = _results[(NSUInteger)i];
    NSMenuItem *item = row[@"item"];
    if (item && (item.target != ui || ![ui validateMenuItem:item] || (!item.menu.autoenablesItems && !item.enabled))) {
        PanelNotice(ui->_window, @"This command is no longer available."); return;
    }
    DismissChooser(ui,YES);
    if (item) [NSApp sendAction:item.action to:ui from:item];
    else if (row[@"tab"]) ChooseTabAt(ui,TabIndex(ui,row[@"tab"]));
    else if (row[@"url"] && CanSaveWebURL(row[@"url"])) {
        ui->_address.stringValue = row[@"url"];
        [ui navigate:nil];
    }
}
@end

static void OpenChooser(CrabWindowController *ui, CrabChoiceMode mode) {
    if (!ui || ui->_retired || ui->_window.attachedSheet || ui->_pageConsent || ui->_markup) return;
    if (mode != ChoiceAddress && !ChosenWindow(ui->_window)) return;
    DismissChooser(ui,NO);
    CrabChooser *chooser = [CrabChooser new];
    chooser.owner=ui;
    chooser.mode=mode;
    ui->_chooser=chooser;
    [chooser present];
    if (mode == ChoiceCommands && gCommandUsageNotice) {
        PanelNotice(ui->_window, gCommandUsageNotice);
        gCommandUsageNotice = nil;
    }
}

static void RankChoices(CrabWindowController *ui) {
    CrabChooser *chooser = ui->_chooser;
    if (!chooser.pending || gUiRequest) return;
    if (![chooser.space isEqual:ui->_space[@"id"]]) { DismissChooser(ui,NO); return; }
    if (!chooser.rankRows) {
        NSMutableArray *rows = [NSMutableArray arrayWithCapacity:chooser.candidates.count];
        for (NSDictionary *item in chooser.candidates) {
            NSMutableDictionary *entry = [item[@"usage"] mutableCopy] ?: [NSMutableDictionary dictionary];
            entry[@"title"] = SearchText(SingleLineLabel(item[@"title"],256));
            entry[@"detail"] = SearchText(SingleLineLabel(item[@"detail"],512));
            entry[@"tier"] = item[@"tier"] ?: @0;
            [rows addObject:entry];
        }
        chooser.rankRows = rows;
    }
    NSString *query = [SearchText(chooser.input.stringValue) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // Avoid re-encoding a large history on every key. All supported matches
    // contain the first token in at least one of the two search fields.
    NSString *token = [query componentsSeparatedByString:@" "].firstObject;
    NSArray *rows = chooser.rankRows;
    chooser.batch = chooser.candidates;
    if (rows.count>100 && token.length) {
        NSIndexSet *indexes = [rows indexesOfObjectsPassingTest:^BOOL(NSDictionary *entry,NSUInteger index,BOOL *stop) {
            (void)index; (void)stop;
            return [entry[@"title"] containsString:token] || [entry[@"detail"] containsString:token];
        }];
        rows = [rows objectsAtIndexes:indexes];
        chooser.batch = [chooser.candidates objectsAtIndexes:indexes];
    }
    NSDictionary *request = @{@"kind":@"suggestions",@"query":query,@"rows":rows,
                              @"limit":@(chooser.mode==ChoiceAddress ? 8 : 0)};
    NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    if (QueueUIRequest(data, ^(NSDictionary *result) {
        if (ui->_retired || ui->_chooser != chooser || !ChosenWindow(ui->_window)) return;
        if ([result[@"order"] isKindOfClass:NSArray.class]) [chooser showOrder:result[@"order"]];
        else DismissChooser(ui, NO);
    })) chooser.pending = NO;
    else DismissChooser(ui, NO);
}
