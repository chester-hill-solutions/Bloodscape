// The person reviews an address here. Blood rechecks the exact address and
// the public destination before revoking the Agent tab and saving the result.
@interface CrabResultPicker : NSPopUpButton
@property(nonatomic, weak) NSTextView *address;
@end

@implementation CrabResultPicker
- (void)showAddress:(id)sender {
    self.address.string = self.selectedItem.representedObject[@"url"] ?: @"";
    [self.address scrollRangeToVisible:NSMakeRange(0, 0)];
}
@end

static void RequestAgentTabs(CrabWindowController *ui, NSDictionary *request);

static void ShowAgentResults(CrabWindowController *ui, NSMutableDictionary *target, NSDictionary *request,
                             NSDictionary *result, BOOL current) {
    NSDictionary *owner = ProfileForId(target[@"profileId"]);
    if (!owner || [owner[@"isIncognito"] boolValue] || [owner[@"isAgent"] boolValue] ||
        [ui->_spaceChoices indexOfObjectIdenticalTo:target] == NSNotFound) return;
    BOOL present = current && BrowserWindowReady(ui) && !EditingText(ui->_window);
    if (result[@"problem"]) {
        if (present) PanelNotice(ui->_window, result[@"problem"]);
        return;
    }
    NSDictionary *kept = result[@"kept"];
    if (kept) {
        // Blood already saved this address. Update its original space even
        // when the person is now editing or working in another window.
        if (![target[@"id"] isEqual:kept[@"space"]] || ![target[@"profileId"] isEqual:kept[@"profile"]] ||
            ![request[@"id"] isEqual:kept[@"id"]] || ![request[@"url"] isEqual:kept[@"url"]] ||
            FindTabOwner(kept[@"id"])) return;
        NSString *url = kept[@"url"], *tid = kept[@"id"];
        NSMutableDictionary *tab = [@{@"url":url, @"id":tid, @"title":HostLabel(url), @"pinned":@NO,
                                      @"existing":@YES, @"movable":@YES} mutableCopy];
        [target[@"tabs"] addObject:tab];
        WorkspaceChanged();
        if (target != ui->_space) return;
        [ui->_table noteNumberOfRowsChanged];
        if (!present) return;
        if ([request[@"open"] boolValue]) SelectTab(ui, tid);
        else {
            [ui->_table scrollRowToVisible:ui->_tabs.count-1];
            NSAccessibilityPostNotificationWithUserInfo(ui->_table, NSAccessibilityAnnouncementRequestedNotification,
                @{NSAccessibilityAnnouncementKey:@"Tab saved in the sidebar", NSAccessibilityPriorityKey:@(NSAccessibilityPriorityMedium)});
        }
        return;
    }
    if (!present || ![request[@"kind"] isEqual:@"agent_tabs"] || ![result[@"agentTabs"] isKindOfClass:NSArray.class]) return;
    NSArray *tabs = result[@"agentTabs"];
    NSAlert *sheet = [NSAlert new];
    if (!tabs.count) {
        sheet.messageText = @"No Agent tabs to keep";
        sheet.informativeText = @"When an agent opens a web page, you can keep its address here. Files, blank tabs and addresses with sign-in details are excluded.";
        [sheet addButtonWithTitle:@"Done"];
        [sheet beginSheetModalForWindow:ui->_window completionHandler:nil];
        return;
    }
    NSString *space = ui->_space[@"id"], *profile = ui->_space[@"profileId"];
    NSString *destination = ui->_space[@"title"] ?: ProfileDisplayName(ProfileForId(profile));
    sheet.messageText = [NSString stringWithFormat:@"Keep a tab in %@?", destination];
    sheet.informativeText = @"The agent loses access to this tab. Only the address is saved. Opening it uses your profile’s cookies and sign-ins.";
    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 404, 110)];
    CrabResultPicker *picker = [[CrabResultPicker alloc] initWithFrame:NSMakeRect(-2, 79, 408, 28) pullsDown:NO];
    picker.accessibilityLabel = @"Agent tab to keep";
    picker.target = picker;
    picker.action = @selector(showAddress:);
    for (NSDictionary *tab in tabs) {
        NSString *url = tab[@"url"];
        NSMenuItem *choice = [[NSMenuItem alloc] initWithTitle:url action:nil keyEquivalent:@""];
        choice.representedObject = tab;
        [picker.menu addItem:choice];
    }
    [picker selectItemAtIndex:0];
    [accessory addSubview:picker];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 2, 404, 70)];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.borderType = NSBezelBorder;
    NSTextView *address = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 385, 68)];
    address.editable = NO;
    address.selectable = YES;
    address.textContainerInset = NSMakeSize(5, 6);
    address.font = [NSFont systemFontOfSize:13];
    address.accessibilityLabel = @"Full address";
    address.verticallyResizable = YES;
    address.textContainer.widthTracksTextView = YES;
    scroll.documentView = address;
    [accessory addSubview:scroll];
    picker.address = address;
    [picker showAddress:nil];
    sheet.accessoryView = accessory;
    [sheet addButtonWithTitle:@"Keep in Sidebar"];
    [sheet addButtonWithTitle:@"Take Over and Open"];
    [sheet addButtonWithTitle:@"Cancel"];
    NSUInteger intent = ui->_captureIntent;
    [sheet beginSheetModalForWindow:ui->_window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn && response != NSAlertSecondButtonReturn) return;
        NSDictionary *selected = picker.selectedItem.representedObject;
        AfterSheet(ui, ui->_window, sheet.window, ^{
            if (ui->_captureIntent != intent || ui->_space != target || ![target[@"id"] isEqual:space] ||
                ![target[@"profileId"] isEqual:profile] || !BrowserWindowReady(ui) || EditingText(ui->_window)) return;
            RequestAgentTabs(ui, @{@"kind":@"keep_agent_tab", @"space":space, @"profile":profile,
                @"id":selected[@"id"], @"url":selected[@"url"], @"epoch":result[@"epoch"], @"open":(response == NSAlertSecondButtonReturn ? @YES : @NO)});
        });
    }];
}

static void RequestAgentTabs(CrabWindowController *ui, NSDictionary *request) {
    if (gUiRequest) { PanelNotice(ui->_window, @"A browser update is still in progress. Try again in a moment."); return; }
    if (ActiveProfileIncognito(ui)) { PanelNotice(ui->_window, @"Switch to a regular space to keep an Agent tab."); return; }
    NSMutableDictionary *target = ui->_space;
    NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    RequestForWindow(ui, ui->_window, data, ^(NSDictionary *result, BOOL current) {
        ShowAgentResults(ui, target, request, result, current);
    });
}
