// Review grants against a real page and registry. The native target can
// inspect the exact command but cannot grant access on Blood's behalf.
static void TestTabConsent(CrabWindowController *ui, CrabWebView *web) {
    NSWindow *window = ui->_window, *other = WindowWithID(@"one")->_window;
    NSString *tid = ui->_activeTab, *origin = WebOrigin(web.URL);
    NSString *path = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    NSDictionary *registry = ReadJSONFile(path), *initial = LoadCooperationRoot();
    NSDictionary *writer = [registry[@"sessions"] firstObject];
    CHECK([writer[@"id"] isEqual:@"reader"] && !ShareInRoot(initial, tid));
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
    NSMenuItem *(^item)(SEL) = ^NSMenuItem *(SEL action) {
        for (NSMenuItem *row in ui->_tabMenu.itemArray) if (row.action == action) return row;
        CHECK(!"missing tab action");
        return nil;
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
    NSMenuItem *take = item(@selector(takeOverTab:)), *stop = item(@selector(stopSharingTab:));
    NSMenuItem *pause = item(@selector(togglePauseAgentShares:));
    Choose(other, ^{ [ui takeOverTab:take]; [ui stopSharingTab:stop]; [ui togglePauseAgentShares:pause]; });
    CHECK(!gUiRequest && [ShareInRoot(LoadCooperationRoot(),tid) isEqual:share] && ![gCooperation[@"paused"] boolValue]);
    Choose(window, ^{ [ui takeOverTab:take]; });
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
    NSString *note = @"Check the revised text";
    void (^handoff)(void) = ^{
        Choose(window, ^{ [ui handbackTabWithNote:nil]; });
        CHECK([confirmation.informativeText containsString:@"reader"] && [confirmation.informativeText containsString:origin]);
        CHECK([confirmation.buttons.lastObject.title isEqual:@"Hand Back"] && !confirmation.buttons.lastObject.keyEquivalent.length);
        ((NSTextField *)confirmation.accessoryView).stringValue = note;
    };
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
    CHECK(WritePrivateJSON(CooperationFilePath(),initial));
    RefreshCooperation();
    puts("Tab consent: only the reviewed writer, generation, page and window can receive control or a handback note.");
}
