// Exercise the real WebKit check without presenting a window or selecting
// a tab. The page fixture is also used for consent below.
static void TestLocalResultCheck(CrabWindowController *ui, void (^deliver)(void)) {
    NSResponder *focus = ui->_window.firstResponder;
    NSString *tid = ui->_activeTab;
    NSMutableArray *previous = gWorkItems;
    NSDictionary *claim = @{@"id":@"local_check", @"title":@"Report", @"summary":@"Agent says saved",
        @"authorSessionID":@"hidden-session", @"revision":@4, @"claimRevision":@2, @"state":@"readyForReview", @"tabIDs":@[tid]};
    gWorkItems = [@[claim] mutableCopy];
    CrabWindowController *reader = ui;
    reader->_observationPanel = [TestWorkPanel new];
    reader->_observationWorkId = claim[@"id"];
    reader->_observationProfile = ui->_space[@"profileId"];
    reader->_observationGeneration = WorkGeneration(claim);
    reader->_observationCheck = [NSButton new];
    reader->_observationClaim = [NSTextField labelWithString:@""];
    reader->_observationPhrase = [NSTextField textFieldWithString:@"short passage"];
    reader->_observationText = [NSTextView new];
    void (^check)(void) = ^{ Choose(reader->_observationPanel, ^{
        CHECK(PanelReady(reader,reader->_observationPanel));
        CHECK(!ComposingText(reader->_observationPanel));
        [reader runWorkCheck:nil];
    }); };
    RefreshObservationPanel(reader);
    CHECK(reader->_observationCheck.enabled && ![reader->_observationClaim.stringValue containsString:@"hidden-session"]);
    CHECK([WorkDetail(ui,claim,YES).string containsString:@"No local check yet"] && !gUiRequest);
    [reader runWorkCheck:nil]; // No chosen panel.
    CHECK(!gWorkObservationTokens[claim[@"id"]]);
    MetadataPolicy policy = gRememberMetadata;
    gRememberMetadata = NULL; // Ineligible sign-in page, as in TestExport.
    check();
    CHECK([reader->_observationText.string containsString:@"Page text unavailable"]);
    CHECK(![reader->_observationText.string containsString:@"review.example.test"] && !gUiRequest);
    CHECK(![LocalCheck(ui,claim)[@"pages"][0] objectForKey:@"text"]);
    gRememberMetadata = policy;
    [gWorkObservations removeObjectForKey:claim[@"id"]];
    check();
    CHECK(gWorkObservationTokens[claim[@"id"]]);
    deliver();
    Until(^BOOL{ return WorkObservationForWork(claim) != nil; });
    NSString *date = ObservationTime(WorkObservationForWork(claim)[@"checkedAt"]);
    CHECK(date.length && [reader->_observationText.string hasPrefix:[@"Check Result · " stringByAppendingString:date]]);
    CHECK([reader->_observationClaim.stringValue hasPrefix:@"Site outcome unverified · Claim 2"]);
    CHECK([reader->_observationText.string containsString:@"Page text captured. This check cannot confirm a server-side change."]);
    CHECK([reader->_observationText.string containsString:@"Phrase matches: 1 found"]);
    CHECK([reader->_observationText.string containsString:@"Agent report · Unverified\nReport\nAgent says saved"]);
    CHECK([reader->_observationText.string containsString:@"https://review.example.test"] && ![reader->_observationText.string containsString:@"/article"]);
    CHECK([WorkDetail(ui,claim,NO).string containsString:date] && ![WorkDetail(ui,claim,NO).string containsString:@"hidden-session"]);
    CHECK(!LocalCheck(WindowWithID(@"one"),claim));
    NSMutableDictionary *stored = WorkObservationForWork(claim);
    NSMutableDictionary *excerpt = [stored[@"pages"][0] mutableCopy];
    excerpt[@"truncated"] = @YES;
    stored[@"pages"] = @[excerpt];
    RefreshObservationPanel(reader);
    CHECK([reader->_observationText.string containsString:@"Partial page text"]);
    CHECK([reader->_observationText.string containsString:@"excerpt truncated"]);
    MarkObservationsForTabChanged(tid, @"Navigation");
    RefreshObservationPanel(reader);
    CHECK([reader->_observationText.string containsString:@"historical capture"]);
    CHECK([WorkDetail(ui,claim,YES).string containsString:@"historical capture"]);
    // A closed second reference and a missing phrase cannot look like success.
    NSMutableDictionary *next = [claim mutableCopy];
    next[@"tabIDs"] = @[tid, @"closed", WindowWithID(@"one")->_activeTab];
    next[@"claimRevision"] = @3;
    gWorkItems[0] = next;
    check();
    CHECK(!reader->_observationCheck.enabled && [reader->_observationClaim.stringValue containsString:@"Review expired"]);
    CHECK(!WorkObservationForWork(next) && !reader->_observationPhrase.stringValue.length);
    reader->_observationGeneration = WorkGeneration(next);
    RefreshObservationPanel(reader);
    reader->_observationPhrase.stringValue = @"Absent confirmation";
    check();
    deliver();
    Until(^BOOL{ return WorkObservationForWork(next) != nil; });
    CHECK([reader->_observationText.string containsString:@"Partial page text"]);
    CHECK([reader->_observationText.string containsString:@"0 found · 1 missing"]);
    CHECK([reader->_observationText.string containsString:@"not available in this window"]);
    CHECK([LocalCheck(ui,next)[@"pages"][2][@"status"] isEqual:@"unavailable"]);
    // Replace the claim before WebKit replies, then fence the pending read.
    [gWorkObservations removeObjectForKey:claim[@"id"]];
    check();
    gWorkItems[0] = claim;
    deliver();
    CHECK(!gWorkObservations[claim[@"id"]]);
    CHECK(ui->_window.firstResponder == focus && [ui->_activeTab isEqual:tid]);
    [gWorkObservations removeObjectForKey:claim[@"id"]];
    [gWorkObservationTokens removeObjectForKey:claim[@"id"]];
    reader->_observationPanel = nil;
    reader->_observationClaim = reader->_observationPhrase = nil;
    reader->_observationCheck = nil;
    reader->_observationText = nil;
    reader->_observationWorkId = reader->_observationProfile = reader->_observationGeneration = nil;
    gWorkItems = previous;
    puts("Check Result: dated page text, separate claim revision, historical capture and unchanged focus passed.");
}

// Review grants against a real page and registry. The native target can
// inspect the exact command but cannot grant access on Blood's behalf.
static void TestTabConsent(CrabWindowController *ui, CrabWebView *web, void (^deliver)(void)) {
    NSWindow *window = ui->_window, *other = WindowWithID(@"one")->_window;
    NSString *tid = ui->_activeTab, *origin = WebOrigin(web.URL);
    NSString *path = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    NSDictionary *registry = ReadJSONFile(path), *initial = LoadCooperationRoot();
    NSDictionary *writer = [registry[@"sessions"] firstObject];
    CHECK([writer[@"id"] isEqual:@"reader"] && !ShareInRoot(initial, tid));
    TestLocalResultCheck(ui,deliver);
    Choose(other, ^{ [ui shareTabWithAgent:nil]; });
    minimized = window;
    Choose(window, ^{ [ui shareTabWithAgent:nil]; });
    minimized = nil;
    NSMutableDictionary *profile = ProfileForId(ui->_space[@"profileId"]);
    id private = profile[@"isIncognito"];
    profile[@"isIncognito"] = @YES;
    Choose(window, ^{ [ui shareTabWithAgent:nil]; });
    profile[@"isIncognito"] = private;
    CHECK(!confirmation && !gUiRequest);
    NSDictionary *(^command)(NSString *) = ^NSDictionary *(NSString *kind) {
        __block NSDictionary *packet = nil;
        Choose(window, ^{ packet = PendingCommand(kind); });
        return packet;
    };
    void (^review)(void) = ^{
        Choose(window, ^{ [ui shareTabWithAgent:nil]; });
        CHECK(confirmation && [confirmation.informativeText containsString:origin]);
        CHECK(![confirmation.informativeText containsString:@"/article"]);
        NSPopUpButton *menu = (id)confirmation.accessoryView;
        CHECK([menu isKindOfClass:NSPopUpButton.class] && [menu.selectedItem.title containsString:@"reader"]);
        CHECK([confirmation.buttons.lastObject.title isEqual:@"Share"] && !confirmation.buttons.lastObject.keyEquivalent.length);
    };
    review();
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK(!gUiRequest);
    review();
    AnswerPicker(other, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest);
    review();
    NSString *storage = profile[@"storageID"];
    profile[@"storageID"] = @"changed";
    AnswerPicker(window, NSAlertSecondButtonReturn);
    profile[@"storageID"] = storage;
    CHECK(!gUiRequest);
    review();
    NSNumber *version = gTabDocumentVersions[tid];
    gTabDocumentVersions[tid] = @(version.unsignedLongLongValue+1);
    AnswerPicker(window, NSAlertSecondButtonReturn);
    gTabDocumentVersions[tid] = version;
    CHECK(!gUiRequest);
    review();
    NSMutableDictionary *changed = [writer mutableCopy];
    changed[@"name"] = @"Another client";
    CHECK(WritePrivateJSON(path, (@{@"sessions":@[changed]})));
    AnswerPicker(window, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest && !ShareInRoot(LoadCooperationRoot(),tid));
    changed[@"id"] = @"other";
    CHECK(WritePrivateJSON(path, (@{@"sessions":@[writer,changed]})));
    review();
    NSPopUpButton *picker = (id)confirmation.accessoryView;
    [picker selectItemAtIndex:1];
    changed[@"lastRequest"] = @123.75;
    CHECK(WritePrivateJSON(path, (@{@"sessions":@[writer,changed]})));
    AnswerPicker(window, NSAlertSecondButtonReturn);
    NSDictionary *chosen = command(@"tab_consent")[@"writer"];
    CHECK([chosen[@"id"] isEqual:@"other"] && !chosen[@"lastRequest"]);
    Choose(other, ^{ CompleteCommand(@{@"saved":@NO}); });
    CHECK(WritePrivateJSON(path, registry));
    review();
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)shares;
        root[@"paused"] = @YES;
        return YES;
    }));
    AnswerPicker(window, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest && !ShareInRoot(LoadCooperationRoot(),tid));
    CHECK(WritePrivateJSON(CooperationFilePath(),initial));
    review();
    AnswerPicker(window, NSAlertSecondButtonReturn);
    CHECK(gUiRequest && gUiMaySend);
    Choose(other, ^{
        NSMutableData *bytes = [NSMutableData dataWithLength:gUiRequest.length];
        CHECK(!crab_ui_read_request(bytes.mutableBytes,bytes.length));
        CompleteCommand(@{});
    });
    CHECK(!gUiMaySend && !ShareInRoot(LoadCooperationRoot(),tid));
    review();
    FinishPicker(window, window);
    NSDictionary *request = command(@"tab_consent");
    CHECK([request[@"tab"] isEqual:tid] && [request[@"profile"] isEqual:ui->_space[@"profileId"]]);
    CHECK([request[@"origin"] isEqual:origin] && [request[@"writer"] isEqual:writer]);
    CHECK(!request[@"previous"] && ![request[@"handback"] boolValue] && !request[@"url"]);
    CHECK(!ShareInRoot(LoadCooperationRoot(),tid));
    NSDictionary *share = @{@"tabID":tid, @"profileID":request[@"profile"], @"sessionID":writer[@"id"],
        @"origin":origin, @"takenOver":@NO, @"generation":@1, @"sharedAt":@123.125};
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)root;
        [shares addObject:share];
        return YES;
    }));
    Choose(other, ^{ CompleteCommand(@{@"saved":@YES}); });
    Choose(window, ^{ [ui menuNeedsUpdate:ui->_tabMenu]; });
    NSMenuItem *take = TabMenuItem(ui,@selector(takeOverTab:)), *stop = TabMenuItem(ui,@selector(stopSharingTab:));
    NSMenuItem *pause = TabMenuItem(ui,@selector(togglePauseAgentShares:));
    NSString *warning = @"Actions already sent to a website may continue. Check the site’s history. Don’t submit again.";
    CHECK([[ui->_tabMenu itemWithTag:900].title hasSuffix:@"Website actions may continue"]);
    CHECK([take.accessibilityHelp isEqual:[@"Block agent access to this tab. " stringByAppendingString:warning]]);
    CHECK([stop.accessibilityHelp isEqual:[@"End this tab’s share. Access requires a new share. " stringByAppendingString:warning]]);
    CHECK([take.toolTip isEqual:take.accessibilityHelp] && [stop.toolTip isEqual:stop.accessibilityHelp]);
    NSString *draft = ui->_chatInput.stringValue;
    ui->_chatInput.stringValue = @"Unsent while sharing";
    Choose(other, ^{ [ui takeOverTab:take]; [ui stopSharingTab:stop]; [ui togglePauseAgentShares:pause]; });
    CHECK(!gUiRequest && [ShareInRoot(LoadCooperationRoot(),tid) isEqual:share] && ![gCooperation[@"paused"] boolValue]);
    CrabWindowController *front = FrontWindow();
    BindWindowCommands(ui);
    NSEventModifierFlags keys = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    Choose(window, ^{
        CHECK(gPauseMenu.menu.delegate == ui && gTakeTab.target == ui);
        CHECK(BrowserWindowReady(ui) && !ComposingText(window) && !gUiRequest && !ActiveProfileIncognito(ui));
        CHECK(gTakeTab.enabled);
        CHECK(gPauseSharing.enabled);
        CHECK([gTakeTab.accessibilityHelp containsString:warning]);
        CHECK([gPauseSharing.accessibilityHelp containsString:@"across shared tabs"]);
        CHECK(TabKey(window,@"p",keys));
    });
    CHECK([command(@"tab_control")[@"action"] isEqual:@"pause"]);
    Choose(window, ^{ CompleteCommand(@{@"saved":@YES}); });
    Choose(window, ^{
        CHECK(TabKey(window,@"t",keys));
    });
    request = command(@"tab_control");
    CHECK([request[@"action"] isEqual:@"takeover"] && [request[@"previous"] isEqual:share]);
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)root;
        NSMutableDictionary *held = [share mutableCopy];
        held[@"generation"] = @2;
        held[@"takenOver"] = @YES;
        shares[0] = held;
        return YES;
    }));
    Choose(window, ^{ CompleteCommand(@{@"saved":@YES}); });
    NSDictionary *taken = ShareInRoot(LoadCooperationRoot(),tid);
    CHECK([taken[@"takenOver"] boolValue] && CooperationGeneration(taken) == 2);
    Choose(window, ^{
        CHECK(!gTakeTab.enabled && !gTakeTab.representedObject);
    });
    CHECK(!gUiRequest && [ui->_chatInput.stringValue isEqual:@"Unsent while sharing"]);
    BindWindowCommands(front);
    CHECK([CooperationDetailForTab(tid) containsString:@"You control this tab."]);
    CHECK([CooperationDetailForTab(tid) containsString:warning]);
    CHECK([CooperationDetailForTab(tid) containsString:origin]);
    NSString *note = @"Check the revised text";
    NSResponder *focusBeforeHandback = window.firstResponder;
    void (^handoff)(void) = ^{
        Choose(window, ^{ [ui handbackTabWithNote:nil]; });
        CHECK([confirmation.informativeText containsString:@"reader"] && [confirmation.informativeText containsString:origin]);
        CHECK([confirmation.informativeText containsString:@"again before acting"]);
        CHECK([confirmation.informativeText containsString:warning]);
        CHECK([confirmation.accessoryView isKindOfClass:NSTextField.class]);
        CHECK([confirmation.accessoryView.accessibilityLabel isEqual:@"Note (optional)"]);
        CHECK([confirmation.buttons.lastObject.title isEqual:@"Hand Back"] && !confirmation.buttons.lastObject.keyEquivalent.length);
        CHECK(confirmation.window.initialFirstResponder == confirmation.accessoryView);
        ((NSTextField *)confirmation.accessoryView).stringValue = note;
    };
    handoff();
    CHECK(window.firstResponder == focusBeforeHandback);
    gTabDocumentVersions[tid] = @(version.unsignedLongLongValue+1);
    AnswerPicker(window, NSAlertSecondButtonReturn);
    gTabDocumentVersions[tid] = version;
    CHECK(!gUiRequest && [ShareInRoot(LoadCooperationRoot(),tid) isEqual:taken] &&
          window.firstResponder == focusBeforeHandback);
    handoff();
    AnswerPicker(other, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest && [ShareInRoot(LoadCooperationRoot(),tid) isEqual:taken]);
    handoff();
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)root;
        NSMutableDictionary *replacement = [taken mutableCopy];
        replacement[@"sessionID"] = @"other";
        shares[0] = replacement;
        return YES;
    }));
    AnswerPicker(window, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest && !ShareInRoot(LoadCooperationRoot(),tid)[@"handbackNote"]);
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)root;
        shares[0] = taken;
        return YES;
    }));
    handoff();
    AnswerPicker(window, NSAlertSecondButtonReturn);
    request = command(@"tab_consent");
    CHECK([request[@"handback"] boolValue] && [request[@"previous"] isEqual:taken]);
    CHECK([request[@"writer"] isEqual:writer] && [request[@"note"] isEqual:note]);
    CHECK([ui->_chatInput.stringValue isEqual:@"Unsent while sharing"]);
    ui->_chatInput.stringValue = draft;
    Choose(other, ^{ CompleteCommand(@{@"saved":@NO}); });
    CHECK([ShareInRoot(LoadCooperationRoot(),tid) isEqual:taken]);
    Choose(window, ^{ [ui menuNeedsUpdate:ui->_tabMenu]; [ui stopSharingTab:stop]; });
    request = command(@"tab_control");
    CHECK([request[@"action"] isEqual:@"stop"] && [request[@"previous"] isEqual:taken]);
    Choose(window, ^{ CompleteCommand(@{@"saved":@NO}); });
    CHECK(web.pageError && !ui->_statusBanner.hidden);
    Choose(window, ^{ [ui dismissNotice:nil]; });

    // A simultaneous pause must never turn the visible Pause command into Resume.
    CHECK([pause.title isEqual:@"Pause Agent Sharing"]);
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)shares;
        root[@"paused"] = @YES;
        return YES;
    }));
    Choose(window, ^{
        CHECK(!gPauseSharing.enabled && !gPauseSharing.representedObject);
        [ui togglePauseAgentShares:gPauseSharing];
        CHECK(!gUiRequest && [LoadCooperationRoot()[@"paused"] boolValue]);
    });
    Choose(window, ^{ [ui togglePauseAgentShares:pause]; });
    CHECK([command(@"tab_control")[@"action"] isEqual:@"pause"]);
    Choose(window, ^{
        CompleteCommand(@{@"saved":@YES});
        [ui menuNeedsUpdate:ui->_tabMenu];
        CHECK([pause.title isEqual:@"Resume Agent Sharing"]);
        [ui togglePauseAgentShares:pause];
    });
    request = command(@"tab_control");
    CHECK([request[@"action"] isEqual:@"resume"] && [request[@"shares"] isEqual:@[taken]]);
    Choose(other, ^{ CompleteCommand(@{@"saved":@NO}); });

    handoff();
    CHECK([confirmation.informativeText containsString:@"Access stays paused"]);
    CHECK([CooperationDetailForTab(tid) containsString:@"Agent access is paused."]);
    AnswerPicker(window, NSAlertFirstButtonReturn);
    CHECK(!gUiRequest && [ShareInRoot(LoadCooperationRoot(),tid) isEqual:taken] &&
          window.firstResponder == focusBeforeHandback);
    handoff();
    AnswerPicker(window, NSAlertSecondButtonReturn);
    request = command(@"tab_consent");
    CHECK([request[@"handback"] boolValue] && [request[@"paused"] boolValue]);
    CHECK([request[@"previous"] isEqual:taken] && [request[@"writer"] isEqual:writer]);
    Choose(other, ^{ CompleteCommand(@{@"saved":@NO}); });
    CHECK([LoadCooperationRoot()[@"paused"] boolValue] && !gUiRequest);

    // Navigation must stop access even when a concurrent save prevents
    // immediate publication. A later retry cannot revoke a newer share.
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        root[@"paused"] = @NO;
        shares[0] = share;
        return YES;
    }));
    NSDictionary *scope = @{@"tabId":tid, @"sessionID":writer[@"id"], @"generation":@"1", @"sharedAt":@"123.125",
        @"origin":origin, @"profileID":share[@"profileID"], @"access":@"read"};
    CHECK(ProxyGrant(scope,tid,nil));
    NSMutableDictionary *changedScope = scope.mutableCopy;
    changedScope[@"origin"] = @"https://different.example.test";
    CHECK(!ProxyGrant(changedScope,tid,nil));
    changedScope[@"origin"] = origin;
    changedScope[@"profileID"] = @"another";
    CHECK(!ProxyGrant(changedScope,tid,nil));
    CHECK(!ProxyGrant(scope,tid,[NSURL URLWithString:@"https://name@review.example.test/path"]));
    CHECK(!ProxyGrant(scope,tid,[NSURL URLWithString:@"https://review.example.test/oauth?code=example"]));
    CHECK(!ProxyGrant(scope,tid,[NSURL URLWithString:@"https://other.example.test"]));
    CHECK(WritePrivateJSON(path, (@{@"sessions":@[writer,writer]})));
    CHECK(!ProxyGrant(scope,tid,nil));
    CHECK(WritePrivateJSON(path, registry));
    CHECK(BNKWithStoreLock(CooperationFilePath(), ^BOOL{
        RevokeShare(share);
        CHECK(ShareInRoot(LoadCooperationRoot(),tid) && !ProxyGrant(scope,tid,nil));
        return YES;
    }));
    FlushRevocations();
    CHECK(!ShareInRoot(LoadCooperationRoot(),tid) && !gRevokedShares.count);
    Choose(window, ^{
        BindWindowCommands(ui);
        CHECK(!gTakeTab.enabled && !gTakeTab.representedObject);
        [ui takeOverTab:gTakeTab];
        CHECK(!gUiRequest && !confirmation);
        BindWindowCommands(front);
    });
    NSMutableDictionary *agentTab = share.mutableCopy;
    agentTab[@"profileID"] = @"pf_agent";
    agentTab[@"sharedAt"] = @456.25;
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)root;
        [shares addObject:agentTab];
        return YES;
    }));
    RevokeShare(share);
    CHECK([ShareInRoot(LoadCooperationRoot(),tid) isEqual:agentTab] && !gRevokedShares.count);
    RevokeShare(agentTab);
    CHECK(!ShareInRoot(LoadCooperationRoot(),tid) && [gCooperation[@"personTabs"] containsObject:tid]);
    // A menu item captured before a share ends cannot reopen a handback path.
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)root;
        [shares addObject:share];
        return YES;
    }));
    Choose(window, ^{ [ui menuNeedsUpdate:ui->_tabMenu]; });
    NSMenuItem *staleHandback = TabMenuItem(ui,@selector(handbackTabWithNote:));
    CHECK(!staleHandback.hidden && staleHandback.enabled);
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)root;
        [shares removeAllObjects];
        return YES;
    }));
    Choose(window, ^{
        [ui menuNeedsUpdate:ui->_tabMenu];
        CHECK(staleHandback.hidden && !staleHandback.enabled);
        [ui handbackTabWithNote:staleHandback];
    });
    CHECK(!confirmation && !gUiRequest && !ShareInRoot(LoadCooperationRoot(),tid));
    CHECK(WritePrivateJSON(CooperationFilePath(),initial));
    RefreshCooperation();
    puts("Tab consent: only the reviewed writer, generation, page and window can receive control or a handback note.");
}
