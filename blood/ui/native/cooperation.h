// The menu names an action, a tab and the grant being shown. Blood makes
// the change under the store lock. Never infer Resume from a later read.
static NSDictionary *TabControlRequest(NSString *action, NSDictionary *share) {
    NSMutableDictionary *request = [@{@"kind":@"tab_control", @"action":action,
        @"controlRevision":ConversationNumber(gCooperation, @"controlRevision")} mutableCopy];
    if ([action isEqual:@"resume"]) request[@"shares"] = gCooperation[@"shares"] ?: @[];
    if (share) request[@"previous"] = share;
    return request;
}

static void SubmitTabChange(CrabWindowController *ui, NSDictionary *request, InteractionCheck valid) {
    if (!valid()) return;
    CrabWebView *web = (id)gViews[ui->_activeTab];
    NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
    if (QueueUIRequest(data, ^(NSDictionary *result) {
        RefreshCooperation();
        if (valid() && ![result[@"saved"] boolValue])
            PageError(ui,web,@"Sharing wasn’t changed. Review the current session and try again.");
    })) {
        gUiMaySend = valid;
    } else {
        PageError(ui,web,@"Couldn’t update sharing. Try again.");
    }
}

static void ApplyTabControl(CrabWindowController *ui, NSMenuItem *item, NSString *action) {
    if (!BrowserWindowReady(ui) || !ui->_activeTab.length) return;
    NSDictionary *request = item.representedObject;
    if (![request isKindOfClass:NSDictionary.class] || ![request[@"kind"] isEqual:@"tab_control"]) return;
    if (action) {
        if (![request[@"action"] isEqual:action] || ![request[@"previous"][@"tabID"] isEqual:ui->_activeTab]) return;
    } else if (![request[@"action"] isEqual:@"pause"] && ![request[@"action"] isEqual:@"resume"]) return;
    InteractionCheck same = TrackTab(ui);
    SubmitTabChange(ui, request, ^BOOL{ return same() && BrowserWindowReady(ui); });
}

// The same owner, regular profile and loaded document must be present
// through the sheet and until Blood takes the command on this main thread.
static CrabWebView *LoadedWebPage(CrabWindowController *ui) {
    if (!BrowserWindowReady(ui) || !ui->_activeTab.length || ui->_handoffActive) return nil;
    CrabWebView *web = (id)gViews[ui->_activeTab];
    if (web.window != ui->_window || web.loading || !WebOrigin(web.URL).length ||
        web.URL.user || web.URL.password || TransientAddress(web.URL.absoluteString)) return nil;
    return web;
}

static CrabWebView *ShareablePage(CrabWindowController *ui) {
    CrabWebView *web = LoadedWebPage(ui);
    if (!web) return nil;
    NSDictionary *owner = FindTabOwner(ui->_activeTab);
    if (![owner[@"profileId"] isEqual:ui->_space[@"profileId"]] || ![owner[@"spaceId"] isEqual:ui->_space[@"id"]] ||
        [owner[@"isIncognito"] boolValue]) return nil;
    return web;
}

static NSArray *TabWriters(void) {
    if ([gCooperation[@"agentsPaused"] boolValue]) return @[];
    NSMutableArray *sessions = [NSMutableArray array];
    NSArray *rows = ConnectedAgentSessions();
    NSCountedSet *ids = [NSCountedSet setWithArray:[rows valueForKey:@"id"]];
    for (NSDictionary *writer in rows) {
        if ([ids countForObject:writer[@"id"]] == 1 && [writer[@"grants"] containsObject:@"read:page"])
            [sessions addObject:writer];
    }
    return sessions;
}

static NSString *WriterLabel(NSDictionary *writer) {
    return [NSString stringWithFormat:@"%@ — %@", AgentName(writer), writer[@"id"]];
}

static NSDictionary *TabConsentPacket(NSString *tab, NSString *profile, NSString *origin, NSDictionary *writer,
                                      NSNumber *revision, BOOL paused, BOOL handback, NSDictionary *prior, NSString *note) {
    NSMutableDictionary *request = [@{@"kind":@"tab_consent", @"tab":tab, @"profile":profile, @"origin":origin,
        @"writer":writer, @"controlRevision":revision, @"paused":@(paused), @"handback":@(handback)} mutableCopy];
    if (prior) request[@"previous"] = prior;
    if (note.length) request[@"note"] = note;
    return request;
}

// Exercise Foundation's number and boolean encoding in the Blood test.
uint64_t crab_ui_check_tab_consent(const void *input, size_t length, void *out, size_t capacity) {
    @autoreleasepool {
        NSDictionary *row = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:input length:length] options:0 error:nil];
        if (![row isKindOfClass:NSDictionary.class] || !row[@"writer"] || !row[@"previous"]) return 0;
        NSDictionary *request = TabConsentPacket(@"two", @"sample", @"https://review.example.test", row[@"writer"],
            @7, NO, YES, row[@"previous"], @"Check the revised text");
        NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
        if (!data.length || data.length > capacity) return 0;
        [data getBytes:out length:data.length];
        return data.length;
    }
}

static void ReviewTabConsent(CrabWindowController *ui, BOOL handback) {
    CrabWebView *web = ShareablePage(ui);
    if (!web || gUiRequest) return;
    RefreshCooperation();
    NSString *tab = ui->_activeTab, *profile = ui->_space[@"profileId"], *origin = WebOrigin(web.URL);
    NSDictionary *prior = ShareInRoot(gCooperation,tab);
    NSNumber *revision = ConversationNumber(gCooperation,@"controlRevision");
    BOOL paused = [gCooperation[@"paused"] boolValue];
    NSArray *writers = TabWriters();
    NSDictionary *recipient = nil;
    if (handback) {
        if (![prior[@"profileID"] isEqual:profile] || ![prior[@"origin"] isEqual:origin]) return;
        for (NSDictionary *row in writers) if ([row[@"id"] isEqual:prior[@"sessionID"]]) recipient = row;
    }
    if (!writers.count || (handback && !recipient)) {
        PageError(ui,web,@"No eligible agent is connected. Check Agent Sessions.");
        return;
    }

    NSDictionary *source = PageSource(ui, web);
    NSUInteger intent = ++ui->_captureIntent;
    InteractionCheck sameTab = TrackTab(ui);
    InteractionCheck valid = ^BOOL{
        return sameTab() && web == ShareablePage(ui) && CaptureCurrent(ui,source,web,intent);
    };
    NSAlert *sheet = [NSAlert new];
    NSPopUpButton *picker = nil;
    NSTextField *note = nil;
    if (handback) {
        sheet.messageText = @"Hand this tab back?";
        sheet.informativeText = [NSString stringWithFormat:@"%@ must read this tab at %@ again before acting. Only this session receives your note.", WriterLabel(recipient), origin];
        note = [[NSTextField alloc] initWithFrame:NSMakeRect(0,0,360,24)];
        note.placeholderString = note.accessibilityLabel = @"Note (optional)";
        sheet.accessoryView = note;
        sheet.window.initialFirstResponder = note;
    } else {
        sheet.messageText = prior ? @"Replace sharing for this tab?" : @"Share this tab?";
        sheet.informativeText = [NSString stringWithFormat:@"The selected session can read and act on this tab at %@ within its permissions. Changing sites ends access. You can take over or stop sharing at any time.", origin];
        picker = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,380,26) pullsDown:NO];
        picker.accessibilityLabel = @"Agent session";
        for (NSDictionary *row in writers) {
            [picker addItemWithTitle:WriterLabel(row)];
            picker.lastItem.representedObject = row;
            picker.lastItem.toolTip = picker.lastItem.title;
        }
        sheet.accessoryView = picker;
    }
    if (paused) sheet.informativeText = [sheet.informativeText stringByAppendingString:@" Access stays paused until you resume sharing."];
    [sheet addButtonWithTitle:@"Cancel"];
    [sheet addButtonWithTitle:handback ? @"Hand Back" : @"Share"].keyEquivalent = @"";
    [sheet beginSheetModalForWindow:ui->_window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertSecondButtonReturn || [(NSTextView *)note.currentEditor hasMarkedText]) return;
        NSDictionary *chosen = recipient ?: picker.selectedItem.representedObject;
        NSString *text = [note.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        AfterSheet(ui, ui->_window, sheet.window, ^{
            if (!valid()) return;
            RefreshCooperation();
            NSDictionary *current = ShareInRoot(gCooperation,tab);
            if (!chosen || ![writers containsObject:chosen] || ![TabWriters() containsObject:chosen] ||
                (prior != current && ![prior isEqual:current]) || paused != [gCooperation[@"paused"] boolValue] ||
                ![revision isEqual:ConversationNumber(gCooperation,@"controlRevision")]) {
                PageError(ui,web,@"The session or sharing changed. Review this tab again.");
                return;
            }
            if ([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 8000) {
                PageError(ui,web,@"Note not sent. Use up to 8,000 bytes.");
                return;
            }
            SubmitTabChange(ui, TabConsentPacket(tab,profile,origin,chosen,revision,paused,handback,prior,text), valid);
        });
    }];
}
