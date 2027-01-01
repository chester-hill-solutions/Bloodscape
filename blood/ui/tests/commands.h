// Standalone regression checks for requests sent from AppKit to Blood.
static NSDictionary *PendingCommand(NSString *kind) {
    CHECK(gUiRequest && gUiReply);
    NSMutableData *bytes = [NSMutableData dataWithLength:gUiRequest.length];
    CHECK(crab_ui_read_request(bytes.mutableBytes, bytes.length) == bytes.length);
    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
    CHECK([request[@"kind"] isEqual:kind]);
    return request;
}

static void DeliverCommand(NSDictionary *reply) {
    CHECK(gUiRequest && gUiReply);
    NSData *bytes = Encoded(reply);
    crab_ui_complete(bytes.bytes, bytes.length);
}

static void CompleteCommand(NSDictionary *reply) {
    DeliverCommand(reply);
    CHECK(!gUiRequest && !gUiReply);
}

// The picker and the serialized request are real. Only Blood's response
// is supplied here. A synthetic blank destination cannot contact a site.
static void AgentPicker(CrabWindowController *ui, NSString *tid) {
    Choose(ui->_window, ^{
        [ui keepAgentTab:nil];
        PendingCommand(@"agent_tabs");
        CompleteCommand(@{@"agentTabs":@[@{@"id":tid, @"url":@"about:blank"}], @"epoch":@42});
        CHECK(confirmation && answer && [confirmation.buttons[1].title isEqual:@"Take Over and Open"]);
    });
}

static void AnswerPicker(NSWindow *window, NSModalResponse choice) {
    CHECK(confirmation && answer);
    Choose(window, ^{ answer(choice); });
    confirmation = nil;
    answer = nil;
}

// AppKit can invoke the completion before the alert detaches. Run one
// main-queue turn with the panel gone and the chosen window restored.
static void FinishPicker(NSWindow *parent, NSWindow *next) {
    finishingParent = parent;
    finishingSheet = confirmation.window;
    AnswerPicker(finishingSheet, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest);
    finishingParent = finishingSheet = nil;
    Choose(next, ^{
        __block BOOL drained = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ drained = YES; });
        Until(^BOOL{ return drained; });
    });
}

// The fixtures use commands with a short status response.
static NSDictionary *RunCLI(NSString *executable, NSArray *args) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:executable];
    task.arguments = [@[@"--support",gSupportPath] arrayByAddingObjectsFromArray:args];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    CHECK([task launchAndReturnError:nil]);
    Until(^BOOL{ return !task.running; });
    CHECK(!task.terminationStatus);
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    return data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}

static NSView *AgentMarker(WKWebView *web) {
    NSView *marker = nil;
    for (NSView *view in web.subviews) {
        if (![view isKindOfClass:NSClassFromString(@"BNKAgentMarker")]) continue;
        CHECK(!marker && view.clipsToBounds && !view.acceptsFirstResponder && view.isAccessibilityElement);
        marker = view;
    }
    return marker;
}

// The actual stdio client, UI socket and WebKit document participate. All
// pages are inline fixtures, with no contact to a web server.
static void TestSharedPage(CrabWindowController *ui, NSDictionary *writer,
                           void (^send)(NSNumber *, NSString *, NSDictionary *), NSDictionary *(^receive)(NSNumber *)) {
    NSWindow *window = ui->_window;
    NSString *prior = ui->_activeTab;
    NewBrowserTab(ui,nil,NO);
    NSString *tid = ui->_activeTab;
    CrabWebView *web = (id)gViews[tid];
    CHECK(web == BNKView(tid) && web.window == window && [window makeFirstResponder:web]);
    NSURL *url = [NSURL URLWithString:@"https://review.example.test/report"];
    void (^load)(NSString *) = ^(NSString *title) {
        NSString *html = [NSString stringWithFormat:@"<title>%@</title><p>Local report</p><input id='note' value='draft'>"
            "<button id='check' onclick='this.textContent=\"Done\"'>Ready</button><div style='height:3000px'></div>"
            "<script>console.log(document.title+' message')</script>", title];
        [web loadHTMLString:html baseURL:url];
        Until(^BOOL{ return !web.loading && [web.title isEqual:title] && [web.URL isEqual:url]; });
    };
    load(@"First");
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)root;
        [shares addObject:@{@"tabID":tid, @"profileID":ui->_space[@"profileId"], @"sessionID":writer[@"id"],
            @"origin":WebOrigin(url), @"sharedAt":@456.125, @"generation":@1, @"takenOver":@NO}];
        return YES;
    }));
    __block NSUInteger next = 20;
    NSDictionary *(^call)(NSString *, NSDictionary *) = ^NSDictionary *(NSString *tool, NSDictionary *args) {
        NSMutableDictionary *input = args.mutableCopy;
        if (![tool isEqual:@"get_cooperation"] && ![tool isEqual:@"run"]) input[@"tab_id"] = tid;
        NSNumber *rid = @(next++);
        send(rid, @"tools/call", @{@"name":tool, @"arguments":input});
        NSDictionary *reply = receive(rid);
        NSMutableDictionary *result = [reply[@"structuredContent"] mutableCopy];
        CHECK(result);
        if (result[@"data"]) result[@"data"] = [NSJSONSerialization JSONObjectWithData:
            [result[@"data"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        return result;
    };
    NSDictionary *field = @{@"selector":@"#note"}, *edit = @{@"selector":@"#note", @"value":@"written"};
    NSDictionary *point = @{@"x":@2.5, @"y":@2.0};
    CHECK([call(@"agent_cursor",point)[@"code"] isEqual:@"fresh_read_required"] && !AgentMarker(web));
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"fresh_read_required"]);
    CHECK([call(@"get_field",field).description containsString:@"draft"]);
    NSDictionary *checked = call(@"set_field",@{@"selector":@"#note",@"value":@"written",
        @"expect":@{@"field_value":@{@"selector":@"#note",@"value":@"written"}}});
    CHECK([checked[@"outcome"][@"expectation"][@"met"] isEqual:@YES]);
    CHECK([AgentMarker(web).accessibilityLabel isEqual:@"Agent filled"]);
    // An unmet postcondition must retain the delivery receipt, discard
    // the previous read and leave the person in control of the window.
    NSResponder *beforeCheck = window.firstResponder;
    NSDictionary *failed = call(@"set_field",@{@"selector":@"#note",@"value":@"still written",
        @"expect":@{@"text_contains":@"never-copy-this-query",@"timeout_ms":@160}});
    CHECK([failed[@"code"] isEqual:@"expectation_unmet"] && [failed[@"outcome"][@"delivered"] isEqual:@YES] &&
        [failed[@"outcome"][@"expectation"][@"met"] isEqual:@NO] && ![failed.description containsString:@"never-copy-this-query"]);
    CHECK(window.firstResponder == beforeCheck && [call(@"set_field",edit)[@"code"] isEqual:@"fresh_read_required"]);
    CHECK([call(@"get_field",field).description containsString:@"written"]);
    // A quiet wait yields to the browser and then resumes through the
    // shared proxy. Only the explicit read above authorized this edit.
    NSArray *steps = @[
        @{@"tool":@"wait_for_content_quiet", @"arguments":@{@"tab_id":tid, @"quiet_ms":@50, @"timeout_ms":@3000}},
        @{@"tool":@"set_field", @"arguments":@{@"tab_id":tid, @"selector":@"#note", @"value":@"written",
            @"expect":@{@"field_value":@{@"selector":@"#note", @"value":@"written"}}}}
    ];
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:steps options:0 error:nil];
    NSString *wire = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    NSDictionary *batch = call(@"run",@{@"steps":wire, @"summary_only":@YES})[@"data"];
    CHECK([batch[@"status"] isEqual:@"ok"] && [batch[@"completed"] isEqual:@2]);
    CHECK([batch[@"steps"][1][@"outcome"][@"expectation"][@"met"] isEqual:@YES] && window.firstResponder == beforeCheck);
    CHECK([PageString(web,@"note.value") isEqual:@"written"] && ![batch.description containsString:@"written"]);
    CHECK([call(@"get_console",@{}).description containsString:@"First message"]);
    load(@"Replacement");
    CHECK(!AgentMarker(web));
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"fresh_read_required"]);
    CHECK([call(@"wait_for_selector",field)[@"tool"] isEqual:@"wait_for_selector"]);
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"fresh_read_required"]);
    NSString *log = call(@"get_console",@{}).description;
    CHECK([log containsString:@"Replacement message"] && ![log containsString:@"First message"]);
    CHECK([call(@"get_field",field).description containsString:@"draft"]);
    Choose(window,^{
        CHECK([call(@"set_field",edit)[@"code"] isEqual:@"person_busy"]);
        CHECK([call(@"agent_cursor",point)[@"code"] isEqual:@"person_busy"] && !AgentMarker(web));
    });
    CHECK([window makeFirstResponder:ui->_address]);
    NSTextView *editor = (id)ui->_address.currentEditor;
    editor.string = @"working address";
    [editor setMarkedText:@"かな" selectedRange:NSMakeRange(1,0) replacementRange:NSMakeRange(2,4)];
    NSRange marked = editor.markedRange, selection = editor.selectedRange;
    NSString *text = editor.string.copy;
    CHECK([call(@"get_page_text",@{}).description containsString:@"Local report"]);
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"person_busy"]);
    CHECK([call(@"agent_cursor",point)[@"code"] isEqual:@"person_busy"] && !AgentMarker(web));
    CHECK([window.firstResponder isEqual:editor] && [editor.string isEqual:text] && editor.hasMarkedText &&
          NSEqualRanges(editor.markedRange,marked) && NSEqualRanges(editor.selectedRange,selection));
    [editor unmarkText];
    CHECK([window makeFirstResponder:web]);
    CHECK([web.addressDraft isEqual:text] && [ui->_address.stringValue isEqual:url.absoluteString]);
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"person_busy"]);
    SelectTab(ui,prior);
    CHECK(!web.window && ui->_resumeAddress.hidden);
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"person_busy"]);
    // Withdrawing access must be possible without loading or selecting the
    // shared page. Starting a new grant requires reviewing the visible page.
    Choose(window,^{
        InspectTabMenu(ui,TabIndex(ui,tid));
        NSMenuItem *stop = TabMenuItem(ui,@selector(stopSharingTab:));
        CHECK(!stop.hidden && stop.enabled && TabMenuItem(ui,@selector(handbackTabWithNote:)).hidden);
        [ui shareTabWithAgent:TabMenuItem(ui,@selector(shareTabWithAgent:))];
        CHECK(!confirmation && !gUiRequest);
        [ui stopSharingTab:stop];
        NSDictionary *control = PendingCommand(@"tab_control");
        CHECK([control[@"action"] isEqual:@"stop"] && [control[@"previous"] isEqual:ShareInRoot(LoadCooperationRoot(),tid)]);
        CompleteCommand(@{@"saved":@NO});
        CHECK(!web.window && [ui->_activeTab isEqual:prior] && !ActiveBrowserPage(ui).pageError);
    });
    SelectTab(ui,tid);
    Choose(window,^{
        [ui focusLocation:nil];
        CHECK([ui->_address.currentEditor.string isEqual:text]);
        [ui->_address.currentEditor doCommandBySelector:@selector(cancelOperation:)];
    });
    CHECK(!web.addressDraft && ui->_resumeAddress.hidden);
    CHECK([call(@"get_field",field).description containsString:@"draft"]);
    ui->_chatInput.stringValue = @"Unsent question";
    NSNotification *changed = [NSNotification notificationWithName:NSControlTextDidChangeNotification object:ui->_chatInput];
    [ui controlTextDidChange:changed];
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"person_busy"]);
    SelectTab(ui,prior);
    CHECK(!web.window && [call(@"set_field",edit)[@"code"] isEqual:@"person_busy"]);
    CHECK([call(@"get_field",field).description containsString:@"draft"]);
    SelectTab(ui,tid);
    CHECK([ui->_chatInput.stringValue isEqual:@"Unsent question"]);
    ui->_chatInput.stringValue = @"";
    [ui controlTextDidChange:changed];
    DraftForPage(PageSource(ui,web)).note = @"Check the labels";
    SelectTab(ui,prior);
    CHECK(!web.window && [call(@"set_field",edit)[@"code"] isEqual:@"person_busy"]);
    DiscardClips(tid);
    SelectTab(ui,tid);
    CHECK([PageString(web,@"history.pushState({},'', '/report?page=2'); location.search") isEqual:@"?page=2"]);
    Until(^BOOL{ return [web.URL.query isEqual:@"page=2"] && !web.sharedRead; });
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"fresh_read_required"]);
    CHECK([call(@"get_field",field).description containsString:@"draft"]);
    CHECK([PageString(web,@"note.focus();note.setSelectionRange(1,4);document.activeElement.id") isEqual:@"note"]);
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"person_busy"]);
    CHECK([call(@"agent_cursor",point)[@"code"] isEqual:@"person_busy"] && !AgentMarker(web));
    CHECK([PageString(web,@"[note.value,note.selectionStart,note.selectionEnd].join(',')") isEqual:@"draft,1,4"]);
    CHECK([PageString(web,@"note.blur();getSelection().selectAllChildren(document.querySelector('p'));getSelection().toString()")
        isEqual:@"Local report"]);
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"person_busy"]);
    CHECK([PageString(web,@"getSelection().removeAllRanges();getSelection().toString()") isEqual:@""]);
    CHECK([call(@"set_field",edit)[@"tool"] isEqual:@"set_field"]);
    // Leave a real WebKit reply outstanding while another process holds
    // the cooperation lock. It must not renew access to the old revision.
    NSDictionary *grant = ShareInRoot(LoadCooperationRoot(),tid);
    NSDictionary *read = @{@"tabId":tid,@"sessionID":writer[@"id"],@"sharedAt":@"456.125",
        @"origin":grant[@"origin"],@"profileID":grant[@"profileID"],
        @"generation":@"1",@"pageRevision":grant[@"pageRevision"],@"access":@"read"};
    CHECK(BNKWithStoreLock(CooperationFilePath(), ^BOOL{
        __block NSDictionary *late;
        SharedPageCall(read,@"preview_text",@{@"tabId":tid},@"return {text:'previous content'};",^(Object result) {
            CHECK(!late);
            late = result;
        });
        CHECK(!late && web.sharedRead);
        InvalidateSharedRead(web);
        Until(^BOOL{ return late != nil; });
        CHECK([late[@"code"] isEqual:@"fresh_read_required"] && !late[@"result"] && !web.sharedRead);
        CHECK([grant isEqual:ShareInRoot(LoadCooperationRoot(),tid)]);
        return YES;
    }));
    FlushRevocations();
    CHECK(!gChangedShares.count && ![grant isEqual:ShareInRoot(LoadCooperationRoot(),tid)]);
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"fresh_read_required"]);
    NSRect bounds = web.bounds;
    NSDictionary *capture = call(@"screenshot",@{@"full_page":@YES, @"max_pixel_size":@96});
    CHECK([capture[@"data"][@"is_truncated"] boolValue] && [capture[@"data"][@"bytes"] integerValue] &&
          NSEqualRects(web.bounds,bounds) && [PageString(web,@"String(scrollY)") isEqual:@"0"]);
    NSDictionary *buttons = call(@"get_element_handles",@{@"selector":@"#check"});
    NSString *button = [buttons[@"data"][@"elements"] firstObject][@"handle"];
    CHECK(button.length);
    NSResponder *focus = window.firstResponder;
    NSString *markup = PageString(web,@"document.documentElement.outerHTML");
    NSDictionary *pointed = call(@"agent_cursor",point);
    CHECK([pointed[@"data"][@"attached"] isEqual:@YES] && [pointed[@"outcome"][@"evidence"] isEqual:@"marker_set"]);
    NSView *marker = AgentMarker(web);
    CHECK([marker.accessibilityLabel isEqual:@"Agent pointed"] && NSEqualRects(marker.frame,web.bounds));
    CHECK(NSEqualPoints([[marker valueForKey:@"target"] pointValue],NSMakePoint(2.5*web.pageZoom,2*web.pageZoom)));
    CHECK([marker hitTest:NSMakePoint(3,3)] == nil && !marker.layer.animationKeys.count);
    CHECK([PageString(web,@"document.documentElement.outerHTML") isEqual:markup] && window.firstResponder == focus);
    CHECK([call(@"agent_cursor",point)[@"outcome"][@"changed"] isEqual:@NO] && AgentMarker(web)==marker);
    CHECK([call(@"agent_cursor",@{@"handle":button})[@"outcome"][@"changed"] isEqual:@YES]);
    CHECK([PageString(web,@"check.textContent") isEqual:@"Ready"] && window.firstResponder == focus);
    NSEvent *person = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
        location:[web convertPoint:NSMakePoint(50,50) toView:nil] modifierFlags:0 timestamp:0
        windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
    RememberLinkInput((id)window,person);
    CHECK(!AgentMarker(web) && window.firstResponder == focus);
    NSDictionary *clicked = call(@"click",@{@"handle":button,@"expect":@{@"text_contains":@"Done"}});
    CHECK([clicked[@"outcome"][@"expectation"][@"met"] isEqual:@YES]);
    CHECK([clicked[@"data"][@"delivered"] boolValue] && [clicked[@"outcome"][@"changed"] boolValue] &&
          [clicked[@"outcome"][@"evidence"] isEqual:@"dom_changed"]);
    CHECK([PageString(web,@"[document.activeElement.tagName,check.textContent].join()") isEqual:@"BODY,Done"]);
    CHECK([AgentMarker(web).accessibilityLabel isEqual:@"Agent clicked"] && window.firstResponder == focus);
    // A handler can do work with no visible change. Preserve delivery and
    // require a fresh shared read before the next write, even inside stdio.
    CHECK([PageString(web,@"window.hits=0;check.onclick=()=>window.hits++;'set'") isEqual:@"set"]);
    NSDictionary *unchanged = call(@"click",@{@"handle":button,@"diff":@"none"});
    CHECK([unchanged[@"code"] isEqual:@"no_observable_effect"] &&
          [unchanged[@"outcome"][@"delivered"] boolValue] && ![unchanged[@"retryable"] boolValue]);
    CHECK([call(@"click",@{@"handle":button})[@"code"] isEqual:@"fresh_read_required"]);
    CHECK([PageString(web,@"String(window.hits)") isEqual:@"1"]);
    CHECK([AgentMarker(web).accessibilityLabel isEqual:@"Agent clicked"]);
    CHECK([call(@"get_field",field)[@"tool"] isEqual:@"get_field"]);
    // A page cannot retire the agent's marker with a synthetic event.
    CHECK([PageString(web,@"dispatchEvent(new Event('scroll'));String(scrollY)") isEqual:@"0"] && AgentMarker(web));
    CHECK([call(@"scroll",@{@"delta_y":@120})[@"outcome"][@"evidence"] isEqual:@"scrolled"]);
    // Once movement is reported, the old target must already be gone
    // even when WebKit delays the scroll event in a background view.
    CHECK(!AgentMarker(web) && [PageString(web,@"String(scrollY)") isEqual:@"120"]);
    CHECK([call(@"agent_cursor",point)[@"tool"] isEqual:@"agent_cursor"] && AgentMarker(web));
    NSDictionary *backToField = call(@"scroll_into_view",@{@"handle":button});
    CHECK([backToField[@"outcome"][@"changed"] boolValue] && !AgentMarker(web));
    CHECK([PageString(web,@"String(scrollY)") isEqual:@"0"]);
    CHECK([call(@"agent_cursor",point)[@"tool"] isEqual:@"agent_cursor"] && AgentMarker(web));
    CHECK([call(@"scroll_into_view",@{@"handle":button})[@"outcome"][@"changed"] isEqual:@NO] && AgentMarker(web));
    CHECK([call(@"scroll",@{@"delta_y":@120})[@"outcome"][@"evidence"] isEqual:@"scrolled"] && !AgentMarker(web));
    CHECK([call(@"scroll",@{@"delta_y":@-120})[@"outcome"][@"evidence"] isEqual:@"scrolled"]);
    NSDictionary *nodes = call(@"get_element_handles",field);
    NSString *handle = [nodes[@"data"][@"elements"] firstObject][@"handle"];
    CHECK(handle.length);
    SelectTab(ui,prior);
    CHECK(!web.window && [window makeFirstResponder:ui->_address]);
    NSResponder *responder = window.firstResponder;
    NSDictionary *key = @{@"handle":handle, @"key":@"Enter"};
    CHECK([call(@"press_key",key)[@"code"] isEqual:@"not_actionable"]);
    NSDictionary *append = @{@"handle":handle,@"text":@"!"};
    CHECK([call(@"agent_cursor",point)[@"data"][@"attached"] isEqual:@NO] && !web.window && AgentMarker(web));
    CHECK([call(@"type_text",append).description containsString:@"written!"]);
    CHECK([AgentMarker(web).accessibilityLabel isEqual:@"Agent typed"]);
    CHECK([PageString(web,@"document.activeElement.tagName") isEqual:@"BODY"]);
    CHECK(!web.window && window.firstResponder == responder && [ui->_activeTab isEqual:prior]);
    CHECK([window makeFirstResponder:nil]);
    SelectTab(ui,tid);
    CHECK([AgentMarker(web).accessibilityLabel isEqual:@"Agent typed"] && AgentMarker(web).window == window);
    CHECK([window makeFirstResponder:web]);
    // The agent commits a real WebKit navigation; supply the response
    // inline so this standalone test never resolves a network address.
    NSString *nextURL = @"https://review.example.test/next";
    SEL sel = @selector(loadRequest:);
    Method method = class_getInstanceMethod(CrabWebView.class,sel);
    IMP original = method_getImplementation(method);
    IMP fixture = imp_implementationWithBlock(^WKNavigation *(WKWebView *view, NSURLRequest *request) {
        CHECK(view == web && [request.URL.absoluteString isEqual:nextURL]);
        return [view loadHTMLString:@"<title>Next</title><p>Next report</p><input id='note'>" baseURL:request.URL];
    });
    CHECK(class_addMethod(CrabWebView.class,sel,fixture,method_getTypeEncoding(method)));
    NSDictionary *navigate = @{@"url":nextURL,@"wait_for":@"content_quiet",@"quiet_ms":@50,
        @"expect":@{@"title_contains":@"Next"}};
    CHECK([PageString(web,@"note.focus();note.value") isEqual:@"written!"]);
    CHECK([call(@"navigate",navigate)[@"code"] isEqual:@"person_busy"]);
    CHECK([PageString(web,@"note.blur();location.search") isEqual:@"?page=2"]);
    NSDictionary *receipt = call(@"navigate",navigate);
    class_replaceMethod(CrabWebView.class,sel,original,method_getTypeEncoding(method));
    imp_removeBlock(fixture);
    CHECK([receipt[@"tool"] isEqual:@"navigate"] && [receipt[@"data"][@"settled"] boolValue]);
    CHECK([receipt[@"outcome"][@"expectation"][@"met"] isEqual:@YES]);
    CHECK([web.URL.absoluteString isEqual:nextURL] && !web.sharedRead && !AgentMarker(web));
    CHECK([call(@"set_field",edit)[@"code"] isEqual:@"fresh_read_required"]);
    CHECK([call(@"get_page_text",@{}).description containsString:@"Next report"]);
    CHECK([call(@"type_text",append)[@"code"] isEqual:@"no_such_frame"]);
    CHECK([call(@"set_field",edit)[@"tool"] isEqual:@"set_field"]);
    CHECK([call(@"agent_cursor",point)[@"data"][@"attached"] isEqual:@YES] && AgentMarker(web));
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)shares;
        root[@"paused"] = @YES;
        return YES;
    }));
    CHECK(!AgentMarker(web) && [call(@"agent_cursor",point)[@"code"] isEqual:@"paused"]);
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)shares;
        root[@"paused"] = @NO;
        return YES;
    }));
    CHECK([call(@"get_page_text",@{})[@"tool"] isEqual:@"get_page_text"]);
    CHECK([call(@"agent_cursor",point)[@"data"][@"attached"] isEqual:@YES] && AgentMarker(web));
    [ui closeTab:nil];
    CHECK(!ShareInRoot(LoadCooperationRoot(),tid) && !AgentMarker(web));
    SelectTab(ui,prior);
    puts("Shared page: real writer, native markers, navigation, same-URL replacement, fresh reads, protected input and detached tabs passed.");
}

// Both the agent bridge and the account panel exchange newline-delimited
// JSON with Blood. A pipe read may contain a fragment or several replies.
static void SendLine(NSPipe *input, NSDictionary *request) {
    NSMutableData *line = [Encoded(request) mutableCopy];
    [line appendBytes:"\n" length:1];
    CHECK([input.fileHandleForWriting writeData:line error:nil]);
}

static NSDictionary *ReceiveLine(NSPipe *output, NSMutableData *buffer, void (*pump)(void)) {
    Until(^BOOL{
        if (buffer.length && memchr(buffer.bytes, '\n', buffer.length)) return YES;
        if (pump) pump();
        struct pollfd fd = {.fd = output.fileHandleForReading.fileDescriptor, .events = POLLIN};
        if (poll(&fd, 1, 0) <= 0) return NO;
        NSData *data = output.fileHandleForReading.availableData;
        CHECK(data.length && buffer.length + data.length < 65536);
        [buffer appendData:data];
        return memchr(buffer.bytes, '\n', buffer.length) != NULL;
    });
    const char *start = buffer.bytes, *end = memchr(start, '\n', buffer.length);
    NSRange line = NSMakeRange(0, end-start);
    NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:[buffer subdataWithRange:line] options:0 error:nil];
    [buffer replaceBytesInRange:NSMakeRange(0, line.length+1) withBytes:NULL length:0];
    CHECK([reply isKindOfClass:NSDictionary.class] && !reply[@"error"]);
    return reply;
}

static NSDictionary *PromptData(NSDictionary *reply) {
    NSString *data = reply[@"structuredContent"][@"data"];
    CHECK([data isKindOfClass:NSString.class]);
    return [NSJSONSerialization JSONObjectWithData:[data dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
}

static void CheckOpenChatPrompt(CrabWindowController *ui, NSString *text, NSString *sid) {
    NSString *chat = ui->_chatText.string;
    CHECK([chat componentsSeparatedByString:text].count == 2);
    CHECK([chat containsString:sid] && [chat containsString:@"⌥⌘Y"]);
}

static void TestQuestionBridge(CrabWindowController *ui, NSString *sid, NSPipe *input,
                               void (^send)(NSNumber *, NSString *, NSDictionary *), NSDictionary *(^receive)(NSNumber *)) {
    NSString *tab = ui->_activeTab;
    NSResponder *focus = ui->_window.firstResponder;
    NSString *(^ask)(NSNumber *, NSString *) = ^NSString *(NSNumber *rid, NSString *question) {
        send(rid, @"tools/call", @{@"name":@"ask_user", @"arguments":@{@"question":question}});
        Until(^BOOL{
            ProcessAgentProxy();
            RefreshChatPane(ui);
            return ui->_chatPendingPrompt.length && [ui->_chatText.string containsString:question];
        });
        CheckOpenChatPrompt(ui, question, sid);
        CHECK(!confirmation && !ui->_window.attachedSheet && focus == ui->_window.firstResponder);
        return ui->_chatPendingPrompt;
    };
    void (^cancel)(NSNumber *) = ^(NSNumber *rid) {
        SendLine(input, @{@"jsonrpc":@"2.0", @"method":@"notifications/cancelled",
            @"params":@{@"requestId":rid, @"reason":@"Discard this reason"}});
        NSDictionary *reply = receive(rid);
        CHECK([reply.description containsString:@"withdrawn"] && ![reply.description containsString:@"Discard this reason"]);
    };
    void (^draft)(NSString *) = ^(NSString *text) {
        ui->_chatInput.stringValue = text;
        RecordChatEdit(ui,ui->_chatPendingPrompt);
    };
    NSString *old = ask(@201,@"First regular question?");
    NSString *slot = PromptReplyPath(old);
    CHECK(WaitingForReply(old,NO));
    draft(@"Retain my reply");
    cancel(@201);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:slot]);
    // Even a stale cached pane cannot re-create the answer after withdrawal.
    CHECK(!BNKFillPrivateReply(slot, Encoded(@{})));
    Choose(ui->_window,^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK([gDraftQuestions[tab] isEqual:old] && [ui->_chatInput.stringValue isEqual:@"Retain my reply"]);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:slot]);
    RefreshChatPane(ui);
    CHECK(!ui->_chatPendingPrompt);
    NSString *next = ask(@202,@"Next regular question?");
    CHECK(![next isEqual:old]);
    Choose(ui->_window,^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK(WaitingForReply(next,NO) && [gChatDrafts[tab] isEqual:@"Retain my reply"]);
    draft(@"");
    draft(@"My second answer");
    CHECK([ui->_chatPrimary.title isEqual:@"Reply"] && ui->_chatPrimary.enabled);
    CHECK([ui->_window makeFirstResponder:ui->_chatInput]);
    NSTextView *replyField = (id)ui->_chatInput.currentEditor;
    Choose(ui->_window,^{
        CHECK([ui control:ui->_chatInput textView:replyField doCommandBySelector:@selector(insertNewline:)]);
    });
    [ui->_window makeFirstResponder:focus];
    CHECK([receive(@202).description containsString:@"My second answer"]);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:PromptReplyPath(next)] && !ui->_chatInput.stringValue.length);
    NSString *log = [NSString stringWithContentsOfFile:ChatLogPath() encoding:NSUTF8StringEncoding error:nil];
    CHECK([log containsString:@"My second answer"] && ![log containsString:@"Retain my reply"]);

    NSString *addressed = ask(@214,@"Answer without the image?");
    draft(@"Just this answer");
    CrabClipDraft *clip = DraftForPage(PageSource(ui,gViews[tab]));
    clip.snip = [CrabSnip new];
    clip.snip.preview = [[NSImage alloc] initWithSize:NSMakeSize(24,24)];
    clip.snip.receipt = @{@"width":@24, @"height":@24};
    clip.note = @"Keep this note";
    ClipsChanged(tab);
    Choose(ui->_window, ^{ [ui reviewQuestion:nil]; });
    CHECK([gDraftQuestions[tab] isEqual:addressed] && [((NSTextField *)confirmation.window.initialFirstResponder).stringValue isEqual:@"Just this answer"]);
    AnswerPicker(ui->_window, NSAlertFirstButtonReturn);
    CHECK([PromptData(receive(@214))[@"answer"] isEqual:@"Just this answer"]);
    CHECK(!gDraftQuestions[tab] && !gChatDrafts[tab].length && !ui->_chatInput.stringValue.length);
    CHECK(gClipDrafts[tab] == clip && clip.snip && [clip.note isEqual:@"Keep this note"] && !gSentSnips.count);
    DiscardClips(tab);

    // Review owns a separate reply field. Its ordinary answer buttons must
    // never turn the literal word Cancel into a dismissal or overwrite chat.
    NSString *literalID = ask(@206, @"Reply with a word?");
    draft(@"Keep this composer draft");
    NSMenuItem *reviewItem = gQuestionMenu;
    CHECK(reviewItem.action == @selector(reviewQuestion:) && [reviewItem.title isEqual:@"Review Question…"] && reviewItem.keyEquivalent.length);
    CHECK(!NSApp.active);
    [ui reviewQuestion:nil];
    CHECK(!confirmation && !ui->_window.attachedSheet);
    CHECK([ui->_window makeFirstResponder:ui->_chatInput]);
    NSTextView *composer = (id)ui->_chatInput.currentEditor;
    CHECK(composer && composer == ui->_window.firstResponder);
    composer.selectedRange = NSMakeRange(2,5);
    Choose(ui->_window, ^{
        [ui toggleAgent:nil];
        CHECK(ui->_chatPane.hidden && !ui->_chatInput.currentEditor);
        [ui toggleAgent:nil];
        CHECK(!ui->_chatPane.hidden && !ui->_chatInput.currentEditor);
    });
    CHECK([ui->_window makeFirstResponder:ui->_chatInput]);
    composer = (id)ui->_chatInput.currentEditor;
    CHECK(NSEqualRanges(composer.selectedRange,NSMakeRange(2,5)));
    ui->_agentFirst = NO;
    [composer setMarkedText:@"かな" selectedRange:NSMakeRange(1, 0) replacementRange:NSMakeRange(0, 0)];
    NSRange composerMark = composer.markedRange;
    NSString *markedComposer = composer.string.copy;
    NSRect wideFrame = ui->_window.frame;
    [ui->_window setContentSize:NSMakeSize(900,520)];
    UpdateChatVisibility(ui);
    Choose(ui->_window, ^{
        [ui toggleAgent:nil];
        [ui toggleSidebar:nil];
        ui->_workSwitcher.selectedSegment = 1;
        [ui switchAgentView:nil];
        CHECK(!ui->_chatPane.hidden && ui->_sidebarView.hidden && ui->_sideWork.hidden);
        [ui reviewQuestion:nil];
        CHECK(!confirmation && composer.hasMarkedText && NSEqualRanges(composer.markedRange, composerMark) &&
            [composer.string isEqual:markedComposer]);
    });
    [ui->_window setFrame:wideFrame display:NO];
    UpdateChatVisibility(ui);
    [composer unmarkText];
    [ui->_window makeFirstResponder:focus];
    draft(@"Keep this composer draft");
    NSRect originalFrame = ui->_window.frame;
    NSRect narrowFrame = originalFrame;
    narrowFrame.size.width = 1100;
    [ui->_window setFrame:narrowFrame display:NO];
    UpdateChatVisibility(ui);
    CHECK(ui->_chatPane.hidden);
    RefreshAgentMode(ui);
    CHECK(ui->_sessionsButton.action == @selector(reviewQuestion:));
    Choose(ui->_window, ^{ [ui->_sessionsButton performClick:nil]; });
    CHECK(confirmation && confirmation.buttons.count == 3 &&
        [confirmation.buttons[0].title isEqual:@"Send Answer"] &&
        [confirmation.buttons[1].title isEqual:@"Dismiss Question"] &&
        [confirmation.buttons[2].title isEqual:@"Later"] && [confirmation.buttons[2].keyEquivalent isEqual:@"\e"]);
    CHECK([confirmation.informativeText containsString:sid]);
    NSTextField *reviewReply = (NSTextField *)confirmation.window.initialFirstResponder;
    CHECK([reviewReply isKindOfClass:NSTextField.class] && [reviewReply.stringValue isEqual:@"Keep this composer draft"]);
    reviewReply.stringValue = @"Cancel";
    AnswerPicker(ui->_window, NSAlertThirdButtonReturn);
    CHECK(WaitingForReply(literalID, NO) && [gDraftQuestions[tab] isEqual:literalID] &&
        [ui->_chatInput.stringValue isEqual:@"Keep this composer draft"]);
    NSRect normalFrame = originalFrame;
    normalFrame.size.width = 1300;
    [ui->_window setFrame:normalFrame display:NO];
    UpdateChatVisibility(ui);
    CHECK(!ui->_chatPane.hidden);
    Choose(ui->_window, ^{ [ui reviewQuestion:nil]; });
    CHECK(confirmation && [confirmation.buttons[0].title isEqual:@"Send Answer"]);
    reviewReply = (NSTextField *)confirmation.window.initialFirstResponder;
    CHECK([reviewReply.stringValue isEqual:@"Cancel"]);
    AnswerPicker(ui->_window, NSAlertFirstButtonReturn);
    NSDictionary *literalReply = PromptData(receive(@206));
    CHECK([literalReply[@"answer"] isEqual:@"Cancel"] && [literalReply[@"decision"] isEqual:@"answered"]);
    CHECK([ui->_chatInput.stringValue isEqual:@"Keep this composer draft"] &&
        [gDraftQuestions[tab] isEqual:literalID]);
    [ui->_window setFrame:originalFrame display:NO];
    UpdateChatVisibility(ui);
    [ui->_window makeFirstResponder:focus];

    draft(@"");
    [ui->_window setFrame:narrowFrame display:NO];
    UpdateChatVisibility(ui);
    CHECK(ui->_chatPane.hidden);
    NSString *dismissID = ask(@207, @"Dismiss explicitly?");
    draft(@"Keep on dismissal");
    Choose(ui->_window, ^{ [ui reviewQuestion:nil]; });
    CHECK(confirmation && [confirmation.buttons[1].title isEqual:@"Dismiss Question"]);
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    NSDictionary *dismissReply = PromptData(receive(@207));
    CHECK([dismissReply[@"reason"] isEqual:@"person_cancelled"] && dismissReply[@"answer"] == NSNull.null);
    CHECK(!WaitingForReply(dismissID, NO) && [ui->_chatInput.stringValue isEqual:@"Keep on dismissal"] &&
        [gDraftQuestions[tab] isEqual:dismissID]);

    [ui->_window makeFirstResponder:focus];
    NSString *staleID = ask(@208, @"Withdraw while reviewed?");
    Choose(ui->_window, ^{ [ui reviewQuestion:nil]; });
    CHECK(confirmation && answer);
    cancel(@208);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:PromptReplyPath(staleID)]);
    send(@209, @"tools/call", @{@"name":@"ask_user", @"arguments":@{@"question":@"Replacement question?"}});
    Until(^BOOL{
        RefreshChatPane(ui);
        return ui->_chatPendingPrompt.length && ![ui->_chatPendingPrompt isEqual:staleID];
    });
    NSString *replacementID = ui->_chatPendingPrompt;
    CHECK(!confirmation.buttons[0].enabled && !confirmation.buttons[1].enabled);
    AnswerPicker(ui->_window, NSAlertFirstButtonReturn);
    CHECK(WaitingForReply(replacementID, NO));
    Choose(ui->_window, ^{ [ui reviewQuestion:nil]; });
    CHECK(confirmation && WaitingForReply(replacementID, NO));
    NSTextField *replacementReply = (NSTextField *)confirmation.window.initialFirstResponder;
    replacementReply.stringValue = @"Current answer";
    AnswerPicker(ui->_window, NSAlertFirstButtonReturn);
    CHECK([receive(@209).description containsString:@"Current answer"]);

    draft(@"");
    [ui->_window setFrame:originalFrame display:NO];
    UpdateChatVisibility(ui);
    log = [NSString stringWithContentsOfFile:ChatLogPath() encoding:NSUTF8StringEncoding error:nil];
    NSString *boundedPath = PromptReplyPath(@"q_262144");
    CHECK(BNKWritePrivateData(boundedPath, NSData.data));
    NSData *oversize = [[@"x" stringByPaddingToLength:262145 withString:@"x" startingAtIndex:0]
        dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(!BNKFillPrivateReply(boundedPath, oversize));
    NSData *stillEmpty = nil;
    CHECK(BNKReadStore(boundedPath, 0, &stillEmpty) && stillEmpty.length == 0);
    NSData *atLimit = [[@"x" stringByPaddingToLength:262144 withString:@"x" startingAtIndex:0]
        dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(BNKFillPrivateReply(boundedPath, atLimit));
    CHECK(!BNKFillPrivateReply(boundedPath, atLimit));
    unlink(boundedPath.fileSystemRepresentation);

    // Only a live, addressed turn grants access to this in-memory thread.
    NSMutableDictionary *profile = ProfileForId(ui->_space[@"profileId"]);
    profile[@"isIncognito"] = @YES;
    NSString *page = [@"ps_" stringByAppendingString:tab];
    NSDictionary *turn = @{@"id":@"pt_private_chat", @"recipientSessionID":sid, @"question":@"Private context",
        @"createdAt":@(NSDate.date.timeIntervalSince1970), @"state":@"pending"};
    NSDictionary *older = @{@"id":@"pt_private_old", @"recipientSessionID":@"gone", @"recipientName":@"Earlier",
        @"question":@"Previous request", @"state":@"disconnected"};
    gPrivatePageSessions = [@{page:@{@"id":page, @"tabId":tab, @"profileId":profile[@"id"], @"isPrivate":@YES, @"turns":@[older,turn]}} mutableCopy];
    RefreshWindowRequests(ui);
    CHECK([ui->_chatText.string containsString:@"Disconnected · Earlier"] && [ui->_chatStatus.stringValue hasPrefix:@"Waiting for reply"]);
    send(@203, @"tools/call", @{@"name":@"select_page_session", @"arguments":@{@"turn_id":turn[@"id"]}});
    CHECK([receive(@203).description containsString:@"selected"]);
    NSString *privateID = ask(@204,@"First private question?");
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:PromptReplyPath(privateID)]);
    NSString *sessionLabel = [NSString stringWithFormat:@"Agent question · Session %@", sid];
    CHECK([ui->_chatText.string containsString:sessionLabel]);
    CHECK(!PrivateRequestCommand(@{@"operation":@"withdraw", @"sessionID":@"other", @"key":privateID}));
    CHECK(gPrivateQuestions[privateID]);
    draft(@"A private draft");
    cancel(@204);
    CHECK(!gPrivateQuestions.count && !ui->_chatPendingPrompt && ![ui->_chatText.string containsString:@"First private question?"]);
    CHECK([ui->_chatInput.stringValue isEqual:@"A private draft"] && [gDraftQuestions[tab] isEqual:privateID]);
    draft(@"");
    ask(@205,@"Next private question?");
    draft(@"A private answer");
    NSString *tooLong = [@"é" stringByPaddingToLength:131073 withString:@"é" startingAtIndex:0];
    CHECK([tooLong lengthOfBytesUsingEncoding:NSUTF8StringEncoding] == 262146);
    draft(tooLong);
    CHECK([ui->_window makeFirstResponder:ui->_chatInput]);
    NSTextView *replyEditor = (id)ui->_chatInput.currentEditor;
    CHECK(replyEditor && replyEditor == ui->_window.firstResponder);
    replyEditor.selectedRange = NSMakeRange(5, 3);
    Choose(ui->_window,^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK([ui->_chatInput.stringValue isEqual:tooLong] && !gPrivateQuestions[ui->_chatPendingPrompt][@"reply"]);
    CHECK(replyEditor == ui->_window.firstResponder && NSEqualRanges(replyEditor.selectedRange, NSMakeRange(5, 3)));
    [replyEditor setMarkedText:@"かな" selectedRange:NSMakeRange(1, 0) replacementRange:replyEditor.selectedRange];
    NSRange replyMark = replyEditor.markedRange;
    NSString *composingDraft = replyEditor.string.copy;
    Choose(ui->_window,^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK(replyEditor == ui->_window.firstResponder && replyEditor.hasMarkedText &&
        NSEqualRanges(replyEditor.markedRange, replyMark) && [replyEditor.string isEqual:composingDraft]);
    [replyEditor unmarkText];
    draft(@"A private answer");
    Choose(ui->_window,^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK([receive(@205).description containsString:@"A private answer"] && !gPrivateQuestions.count);
    [ui->_window makeFirstResponder:focus];
    NSString *privateDismissID = ask(@210, @"Dismiss this private question?");
    draft(@"Keep private draft");
    Choose(ui->_window, ^{ [ui reviewQuestion:nil]; });
    CHECK(confirmation && [confirmation.buttons[1].title isEqual:@"Dismiss Question"]);
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    NSDictionary *privateDismissReply = PromptData(receive(@210));
    CHECK([privateDismissReply[@"reason"] isEqual:@"person_cancelled"] && privateDismissReply[@"answer"] == NSNull.null);
    CHECK(!gPrivateQuestions[privateDismissID] && ![NSFileManager.defaultManager fileExistsAtPath:PromptReplyPath(privateDismissID)] &&
        [ui->_chatInput.stringValue isEqual:@"Keep private draft"] && [gDraftQuestions[tab] isEqual:privateDismissID]);
    CHECK([log isEqual:[NSString stringWithContentsOfFile:ChatLogPath() encoding:NSUTF8StringEncoding error:nil]]);
    draft(@"");
    send(@211, @"tools/call", @{@"name":@"ask_user", @"arguments":@{@"question":@"Expires during review", @"timeout_ms":@1500}});
    Until(^BOOL{ ProcessAgentProxy(); return ui->_chatPendingPrompt.length && gPrivateQuestions.count; });
    Choose(ui->_window, ^{ [ui reviewQuestion:nil]; });
    CHECK(confirmation && confirmation.buttons[0].enabled);
    CHECK([PromptData(receive(@211))[@"reason"] isEqual:@"timed_out"]);
    CHECK(!gPrivateQuestions.count && !ui->_chatPendingPrompt && !confirmation.buttons[0].enabled);
    AnswerPicker(ui->_window, NSAlertThirdButtonReturn);
    NSString *pausedID = ask(@212, @"Paused request");
    draft(@"Keep while paused");
    CHECK(SetAgentControl(YES, NO));
    Choose(ui->_window,^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK([ui->_chatInput.stringValue isEqual:@"Keep while paused"] && !gPrivateQuestions[pausedID][@"reply"]);
    CHECK([PromptData(receive(@212))[@"reason"] isEqual:@"paused"]);
    CHECK(!gPrivateQuestions.count && !ui->_chatPendingPrompt);
    CHECK(SetAgentControl(NO, NO));
    draft(@"");
    RefreshChatPane(ui);
    NSString *revokedID = @"q_revoked_fixture";
    gPrivateQuestions[revokedID] = @{ @"id":revokedID, @"sessionID":sid, @"page_session_id":page,
        @"role":@"question", @"text":@"Revoked request", @"expiresAt":@(NSDate.date.timeIntervalSince1970 + 60),
        @"controlRevision":@(ConversationNumber(gCooperation, @"controlRevision").unsignedLongLongValue + 1),
        @"agentEpoch":gCooperation[@"agentEpoch"] ?: @0 };
    ui->_chatRaw = nil;
    RefreshChatPane(ui);
    CHECK([ui->_chatPendingPrompt isEqual:revokedID]);
    draft(@"Keep after revocation");
    Choose(ui->_window,^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK([ui->_chatInput.stringValue isEqual:@"Keep after revocation"] && !gPrivateQuestions[revokedID][@"reply"]);
    ExpirePrivatePrompts([NSSet set]);
    CHECK(!gPrivateQuestions[revokedID] && [ui->_chatInput.stringValue isEqual:@"Keep after revocation"]);
    draft(@"");
    RefreshChatPane(ui);
    [ui->_window makeFirstResponder:focus];
    NSString *abandoned = ask(@213, @"Disconnect during review");
    [input.fileHandleForWriting closeFile];
    Until(^BOOL{ ProcessAgentProxy(); return !gPrivateQuestions[abandoned]; });
    CHECK(!ui->_chatPendingPrompt && ![NSFileManager.defaultManager fileExistsAtPath:PromptReplyPath(abandoned)]);
    CHECK([log isEqual:[NSString stringWithContentsOfFile:ChatLogPath() encoding:NSUTF8StringEncoding error:nil]]);
    CHECK(focus == ui->_window.firstResponder && [ui->_activeTab isEqual:tab] && !ui->_chatInput.stringValue.length);
    [gPrivatePageSessions removeObjectForKey:page];
    profile[@"isIncognito"] = @NO;
    PageRequestsChanged();
    puts("Agent questions: 1100/1300 pt reviews, explicit dismissal, literal Cancel, permissions, private expiry, pause, disconnect, IME and draft ownership passed.");
}

// Cross the real process boundary: Blood parks a call, AppKit reads and
// decides it, and the same stdio client receives the original RPC id.
static void TestApprovalBridge(NSString *executable) {
    CrabWindowController *ui = gWindows.firstObject;
    NSTask *agent = [NSTask new];
    agent.executableURL = [NSURL fileURLWithPath:executable];
    agent.arguments = @[@"--support", gSupportPath, @"mcp", @"--questions"];
    NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
    agent.standardInput = input;
    agent.standardOutput = output;
    CHECK([agent launchAndReturnError:nil]);
    void (^send)(NSNumber *, NSString *, NSDictionary *) = ^(NSNumber *rid, NSString *method, NSDictionary *params) {
        SendLine(input, @{@"jsonrpc":@"2.0", @"id":rid, @"method":method, @"params":params});
    };
    NSMutableData *buffer = [NSMutableData data];
    NSDictionary *(^receive)(NSNumber *) = ^NSDictionary *(NSNumber *rid) {
        for (;;) {
            NSDictionary *reply = ReceiveLine(output, buffer, ProcessAgentProxy);
            if (!reply[@"id"]) continue; // browser event
            CHECK([rid isEqual:reply[@"id"]] && reply[@"result"]);
            return reply[@"result"];
        }
    };
    send(@1, @"initialize", @{@"protocolVersion":@"2025-11-25"});
    CHECK(receive(@1)[@"serverInfo"]);
    // The browser labels the session and capability separately from the reason.
    NSDictionary *permissionWriter = TabWriters().firstObject;
    CHECK(permissionWriter && ![permissionWriter[@"grants"] containsObject:@"upload:file"]);
    NSArray *decisions = @[
        @{@"rid":@7, @"button":@(NSAlertSecondButtonReturn), @"result":@"declined", @"reason":@"Decline this upload"},
        @{@"rid":@8, @"button":@(NSAlertThirdButtonReturn), @"result":@"cancelled", @"reason":@"Cancel this upload"},
        @{@"rid":@9, @"button":@(NSAlertFirstButtonReturn), @"result":@"approved", @"reason":@"Approve this upload"}
    ];
    for (NSDictionary *decision in decisions) {
        NSNumber *rid = decision[@"rid"];
        NSString *reason = decision[@"reason"];
        send(rid, @"tools/call", @{@"name":@"request_permission", @"arguments":@{
            @"capability":@"upload:file", @"reason":reason}});
        Until(^BOOL{
            RefreshChatPane(ui);
            return ui->_chatPermission && ui->_chatPendingPrompt.length && [ui->_chatText.string containsString:reason];
        });
        CheckOpenChatPrompt(ui, reason, permissionWriter[@"id"]);
        CHECK(!confirmation && ui->_chatPermission);
        Choose(ui->_window, ^{ [ui reviewQuestion:nil]; });
        CHECK(confirmation && confirmation.buttons.count == 3 &&
            [confirmation.buttons[0].title isEqual:@"Approve"] &&
            [confirmation.buttons[1].title isEqual:@"Decline"] &&
            [confirmation.buttons[2].title isEqual:@"Cancel"]);
        NSString *trustedDetails = [NSString stringWithFormat:@"%@ %@", confirmation.messageText, confirmation.informativeText];
        CHECK([trustedDetails containsString:permissionWriter[@"id"]] && [trustedDetails containsString:@"upload:file"]);
        NSScrollView *scroll = (id)confirmation.accessoryView.subviews.firstObject;
        CHECK(![trustedDetails containsString:reason] && [[scroll.documentView string] containsString:reason]);
        AnswerPicker(ui->_window, (NSModalResponse)[decision[@"button"] integerValue]);
        NSDictionary *permissionReply = PromptData(receive(rid));
        CHECK([permissionReply[@"decision"] isEqual:decision[@"result"]]);
        if ([decision[@"result"] isEqual:@"cancelled"]) CHECK([permissionReply[@"reason"] isEqual:@"person_cancelled"]);
        BOOL granted = [decision[@"result"] isEqual:@"approved"];
        CHECK([permissionReply[@"granted"] boolValue] == granted);
        CHECK([TabWriters().firstObject[@"grants"] containsObject:@"upload:file"] == granted);
    }
    // Start with the narrower conversation grant. Only an explicit reply
    // can permit file navigation, which still requires its own review.
    send(@10, @"tools/call", @{@"name":@"request_permission", @"arguments":@{@"capability":@"navigate:file", @"reason":@"Read a local fixture"}});
    Until(^BOOL{
        RefreshChatPane(ui);
        return ui->_chatPermission && ui->_chatPendingPrompt.length;
    });
    CHECK(!confirmation && [ui->_chatText.string containsString:@"navigate:file"]);
    NSString *pending = ui->_chatPendingPrompt;
    ui->_chatInput.stringValue = @"Do not approve";
    RecordChatEdit(ui,pending);
    Choose(ui->_window,^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK(WaitingForReply(pending,NO) && [ui->_chatInput.stringValue isEqual:@"Do not approve"]);
    CHECK(confirmation && [ui->_chatPrimary.title isEqual:@"Review Permission…"]);
    AnswerPicker(ui->_window, NSModalResponseAbort);
    ui->_chatInput.stringValue = @"Approve";
    RecordChatEdit(ui,pending);
    Choose(ui->_window,^{ [ui chatSend:ui->_chatPrimary]; });
    CHECK(confirmation && WaitingForReply(pending,NO));
    AnswerPicker(ui->_window, NSAlertFirstButtonReturn);
    ClearSentDraft(ui,ui->_activeTab);
    CHECK([receive(@10).description containsString:@"approved"] && !WaitingForReply(pending,NO));
    CHECK([TabWriters().firstObject[@"grants"] containsObject:@"navigate:file"]);
    NSURL *url = [NSURL fileURLWithPath:@"only-in-arguments.html"];
    CHECK([@"<title>Local approval</title>Sample" writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    NSDictionary *open = @{@"name":@"open_tab", @"arguments":@{@"url":url.absoluteString}};
    for (NSNumber *rid in @[@2, @3, @4, @5]) {
        send(rid, @"tools/call", open);
        if (rid.intValue < 5) {
            Until(^BOOL{
                RefreshAgentMode(ui);
                return ui->_approvalRows.count == 1;
            });
            CHECK(!confirmation && ![ui->_approvalRows.description containsString:url.lastPathComponent]);
            Choose(ui->_window, ^{ [ui reviewAgent:nil]; });
            CHECK(confirmation.buttons.count == 3 && [confirmation.informativeText containsString:@"file://"]);
            AnswerPicker(ui->_window, rid.intValue == 2 ? NSAlertThirdButtonReturn :
                         rid.intValue == 3 ? NSAlertFirstButtonReturn : NSAlertSecondButtonReturn);
        }
        NSDictionary *reply = receive(rid);
        if (rid.intValue == 2) CHECK([reply[@"isError"] boolValue] && [reply[@"structuredContent"][@"code"] isEqual:@"denied"]);
        else CHECK([reply[@"structuredContent"][@"tool"] isEqual:@"open_tab"] && [reply.description containsString:url.lastPathComponent]);
        CHECK(![ReadJSONFile(AgentApprovalPath())[@"requests"] count]);
    }
    // The CLI and the live stdio writer must agree on the same grant.
    // This edits the saved workspace only; no external URL is loaded.
    NSDictionary *writer = TabWriters().firstObject;
    CHECK(writer && [writer[@"pid"] intValue] == agent.processIdentifier);
    NSDictionary *(^cli)(NSArray *) = ^NSDictionary *(NSArray *args) {
        return RunCLI(executable, args);
    };
    cli(@[@"navigate", @"https://review.example.test/only-in-workspace?article=3"]);
    NSDictionary *share = cli(@[@"cooperate", @"share", @"si_personal", writer[@"id"]]);
    CHECK([share[@"origin"] isEqual:@"https://review.example.test"] && [share[@"sessionID"] isEqual:writer[@"id"]]);
    CHECK(![share.description containsString:@"only-in-workspace"]);
    CHECK([cli((@[@"cooperate",@"takeover",@"si_personal"]))[@"taken_over"] boolValue]);
    cli(@[@"cooperate",@"handback",@"si_personal",@"--note",@"  Read the changes  "]);
    cli(@[@"cooperate",@"pause"]);
    cli(@[@"cooperate",@"pause"]);
    cli(@[@"cooperate",@"resume"]);
    NSDictionary *live = ShareInRoot(LoadCooperationRoot(), @"si_personal");
    CHECK(CooperationGeneration(live) == 4 && [live[@"handbackNote"] isEqual:@"Read the changes"]);
    send(@6, @"tools/call", @{@"name":@"get_cooperation", @"arguments":@{}});
    NSDictionary *summary = receive(@6);
    CHECK(![summary[@"isError"] boolValue] && [summary.description containsString:@"Read the changes"]);
    TestSharedPage(ui,writer,send,receive);
    // A public turn stores only the receipt. The child must fetch the reviewed
    // pixel from AppKit through the same proxy that receive() pumps.
    NSString *tab = ui->_activeTab, *tid = @"pt_bridge_snip", *sid = writer[@"id"];
    NSString *page = [@"ps_" stringByAppendingString:tab];
    NSString *png = @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC";
    NSDictionary *receipt = @{@"width":@1, @"height":@1, @"bytes":@69};
    NSDictionary *context = @{@"tabId":tab, @"url":@"https://snip.example.test", @"title":@"Snip",
                              @"scope":@"snip", @"text":@"", @"snip":receipt};
    NSNumber *now = @(NSDate.date.timeIntervalSince1970);
    NSDictionary *turn = @{@"id":tid, @"recipientSessionID":sid, @"recipientName":@"Pixel reader", @"context":context, @"question":@"Which colour?",
                           @"state":@"pending", @"createdAt":now, @"updatedAt":now};
    id savedPages = LoadPageSessionsRoot()[@"base"];
    NSData *savedChat = [NSData dataWithContentsOfFile:ChatLogPath()];
    CHECK(savedPages && !gSentSnips[tid] && EnqueueTurn(ui, turn, NO, nil));
    gSentSnips[tid] = @{@"recipient":sid, @"page":page, @"expires":@(now.doubleValue + 300), @"png":png, @"receipt":receipt};
    RefreshWindowRequests(ui);
    CHECK([ui->_chatStatus.stringValue isEqual:@"Waiting for reply · Pixel reader"]);
    send(@11, @"tools/call", @{@"name":@"select_page_session", @"arguments":@{@"turn_id":tid}});
    CHECK([PromptData(receive(@11))[@"page_session_id"] isEqual:page]);
    send(@12, @"tools/call", @{@"name":@"get_person_turns", @"arguments":@{}});
    NSDictionary *pull = receive(@12), *batch = PromptData(pull);
    NSArray *content = pull[@"content"];
    CHECK([batch[@"image_turn_id"] isEqual:tid] && [batch[@"turns"] count] == 1 && gSentSnips[tid] &&
          [batch[@"turns"][0][@"id"] isEqual:tid] && [batch[@"turns"][0][@"state"] isEqual:@"received"] &&
          [batch[@"turns"][0][@"question"] isEqual:turn[@"question"]]);
    CHECK(content.count == 2 && [content[0][@"type"] isEqual:@"text"] && ![content[0][@"text"] containsString:png] &&
          ![pull[@"structuredContent"][@"data"] containsString:png] && [content[1][@"type"] isEqual:@"image"] &&
          [content[1][@"mimeType"] isEqual:@"image/png"] && [content[1][@"data"] isEqual:png]);
    NSString *answerText = @"One red pixel.";
    send(@13, @"tools/call", @{@"name":@"answer_turn", @"arguments":@{@"turn_id":tid, @"answer":answerText}});
    CHECK([PromptData(receive(@13))[@"answer"] isEqual:answerText]);
    RefreshAgentMode(ui);
    RefreshChatPane(ui);
    CHECK([ui->_chatText.string containsString:@"Answer · Pixel reader"] && [ui->_chatText.string containsString:answerText]);
    CHECK(![ui->_chatStatus.stringValue containsString:@"Waiting for reply"]);
    NSDictionary *answered = [PageSessionRecordForTab(tab)[@"turns"] lastObject];
    CHECK([answered[@"id"] isEqual:tid] && [answered[@"state"] isEqual:@"answered"] &&
          [answered[@"answer"] isEqual:answerText] && !gSentSnips[tid]);
    CHECK(savedPages == NSNull.null ? unlink(PageSessionsPath().fileSystemRepresentation) == 0 :
          BNKWritePrivateData(PageSessionsPath(), savedPages));
    CHECK(savedChat ? BNKWritePrivateData(ChatLogPath(), savedChat) : unlink(ChatLogPath().fileSystemRepresentation) == 0);
    [gSeenTurnIds removeObject:tid];
    ui->_chatRaw = nil;
    RefreshAgentMode(ui);
    puts("Snip delivery: addressed child received exactly one reviewed PNG, answered once and released the image.");
    TestQuestionBridge(ui,writer[@"id"],input,send,receive);
    Until(^BOOL{ return !agent.running; });
    CHECK(agent.terminationStatus == 0 && !LiveAgentSessions(YES).count && !NSApp.active);
    CHECK(!ShareInRoot(LoadCooperationRoot(), @"si_personal"));
    puts("Blood ↔ AppKit: stdio denial, one-time and session approvals, CLI share, handback and disconnect passed.");
}

static void TestAgentApproval(void) {
    CrabWindowController *one = WindowWithID(@"one"), *two = WindowWithID(@"two");
    NSString *tab = two->_activeTab;
    NSString *sessions = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    NSDictionary *original = ReadJSONFile(sessions);
    NSDictionary *connected = @{@"sessions":@[@{@"id":@"agent", @"pid":@(getpid())},
        @{@"id":@"second", @"pid":@(getpid())}]};
    CHECK(WritePrivateJSON(sessions, connected));
    NSNumber *expiry = @(NSDate.date.timeIntervalSince1970+120);
    NSDictionary *(^card)(NSString *, NSString *) = ^NSDictionary *(NSString *sid, NSString *call) {
        return @{@"sessionID":sid, @"decision":@"", @"request":@{@"id":@3, @"tool":@"fill_secret",
            @"capability":@"use:secret", @"origin":@"https://example.test", @"callId":call,
            @"reason":@"Review the destination.", @"tabId":@"two", @"expiresAt":expiry, @"canAllowSession":@NO}};
    };
    NSDictionary *first = card(@"agent", @"reviewed"), *second = card(@"second", @"next");
    NSDictionary *queue = @{@"requests":@[first,second]};
    NSMutableDictionary *expired = [first mutableCopy], *old = [first[@"request"] mutableCopy];
    old[@"expiresAt"] = @1;
    expired[@"request"] = old;
    CHECK(WritePrivateJSON(AgentApprovalPath(), (@{@"requests":@[expired]})));
    RefreshAgentMode(two);
    CHECK(!two->_approvalRows.count && !two->_approvalSheet);
    CHECK(WritePrivateJSON(AgentApprovalPath(), queue));
    CHECK([ReadJSONFile(AgentApprovalPath()) isEqual:queue]);
    void (^review)(void) = ^{
        RefreshAgentMode(two);
        CHECK(two->_approvalRows.count && two->_agentButton.window == two->_window);
        Choose(two->_window, ^{ [two showAgents:two->_agentButton]; });
        CHECK(confirmation && two->_approvalSheet == confirmation && !one->_approvalSheet);
        CHECK(!ShellMayEdit());
        CHECK([confirmation.informativeText containsString:@"Origin: https://example.test"]);
        CHECK([confirmation.informativeText containsString:@"Requested action: fill_secret"]);
        CHECK([confirmation.informativeText containsString:@"Exact target and site outcome unavailable."]);
        CHECK([confirmation.informativeText containsString:@"Allow Once permits a single attempt."]);
        CHECK(confirmation.buttons.count == 2 && [confirmation.buttons[0].title isEqual:@"Allow Once"]);
        [confirmation layout];
        CHECK(confirmation.window.defaultButtonCell != confirmation.buttons[0].cell);
        CHECK(!confirmation.buttons[0].keyEquivalent.length && [confirmation.buttons[1].title isEqual:@"Deny"]);
    };
    Choose(one->_window, ^{ [two reviewAgent:nil]; });
    CHECK(!confirmation);
    minimized = two->_window;
    Choose(two->_window, ^{ [two reviewAgent:nil]; });
    CHECK(!confirmation);
    minimized = nil;
    review();
    AnswerPicker(one->_window, NSAlertFirstButtonReturn);
    CHECK(!two->_approvalSheet && [ReadJSONFile(AgentApprovalPath()) isEqual:queue]);
    review();
    NSDictionary *changed = @{@"requests":@[card(@"agent", @"replacement"),second]};
    CHECK(WritePrivateJSON(AgentApprovalPath(), changed));
    AnswerPicker(two->_window, NSAlertFirstButtonReturn);
    CHECK([ReadJSONFile(AgentApprovalPath()) isEqual:changed] && !two->_approvalSheet);
    CHECK(WritePrivateJSON(AgentApprovalPath(), queue));
    review();
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[]}));
    AnswerPicker(two->_window, NSAlertFirstButtonReturn);
    CHECK([ReadJSONFile(AgentApprovalPath()) isEqual:queue] && !two->_approvalRows.count);
    CHECK(WritePrivateJSON(sessions, connected));
    review();
    AnswerPicker(two->_window, NSAlertFirstButtonReturn);
    NSArray *rows = ReadJSONFile(AgentApprovalPath())[@"requests"];
    CHECK([rows.firstObject[@"decision"] isEqual:@"allow_once"] && [rows.lastObject isEqual:second]);
    CHECK(!confirmation && !two->_approvalSheet && two->_approvalRows.count == 1);
    review();
    AnswerPicker(two->_window, NSAlertSecondButtonReturn);
    CHECK([ReadJSONFile(AgentApprovalPath())[@"requests"][1][@"decision"] isEqual:@"deny"]);
    // The Agent Sessions panel owns its own sheet. An eligible file
    // request offers a session decision without raising a browser window.
    TestWorkPanel *panel = [TestWorkPanel new];
    two->_agentPanel = panel;
    NSDictionary *file = @{@"sessionID":@"agent", @"request":@{@"id":@4, @"tool":@"navigate",
        @"capability":@"navigate:file", @"origin":@"file://", @"tabId":@"two", @"expiresAt":expiry,
        @"callId":@"file", @"canAllowSession":@YES}};
    CHECK(WritePrivateJSON(AgentApprovalPath(), @{@"requests":@[file]}));
    Choose(panel, ^{ [two reviewAgent:nil]; });
    CHECK(confirmation.buttons.count == 3 && [confirmation.buttons[1].title isEqual:@"Allow for This Session"]);
    FinishPicker(panel, panel);
    CHECK([ReadJSONFile(AgentApprovalPath())[@"requests"][0][@"decision"] isEqual:@"allow_session"]);
    CHECK(!panel.dismissed && !two->_approvalSheet);
    two->_agentPanel = nil;
    CHECK(WritePrivateJSON(AgentApprovalPath(), queue));
    review();
    NSButton *pause = confirmation.accessoryView.subviews.lastObject;
    NSWindow *sheet = confirmation.window;
    CHECK(pause.window == sheet && pause.action == @selector(pauseAgents:));
    Choose(one->_window, ^{ [two pauseAgents:pause]; });
    CHECK(![gCooperation[@"agentsPaused"] boolValue]);
    // The sheet stays offscreen, including when its Pause button is used.
    Method visible = class_getInstanceMethod(sheet.class, @selector(isVisible));
    BOOL (*wasVisible)(id, SEL) = (void *)method_getImplementation(visible);
    IMP shown = imp_implementationWithBlock(^BOOL(NSWindow *window) {
        return window == sheet ? window == chosenWindow : wasVisible(window, @selector(isVisible));
    });
    method_setImplementation(visible, shown);
    Choose(sheet, ^{
        [two pauseAgents:pause];
        CHECK([gCooperation[@"agentsPaused"] boolValue] && !two->_approvalRows.count);
        [two pauseAgents:pause];
        CHECK([gCooperation[@"agentsPaused"] boolValue]);
    });
    method_setImplementation(visible, (IMP)wasVisible);
    imp_removeBlock(shown);
    AnswerPicker(two->_window, NSModalResponseAbort);
    CHECK([ReadJSONFile(AgentApprovalPath()) isEqual:queue]);
    CHECK(WritePrivateJSON(AgentApprovalPath(), @{@"requests":@[]}));
    Choose(two->_window, ^{ [two pauseAgents:nil]; });
    CHECK(![gCooperation[@"agentsPaused"] boolValue]);
    CHECK([two->_activeTab isEqual:tab] && [one->_chatInput.stringValue isEqual:@"Unsent reply"]);
    CHECK(WritePrivateJSON(sessions, original));
    RefreshAgentMode(two);
    CHECK(!two->_approvalRows.count && !confirmation);
    puts("Agent approvals: window ownership, replaced request, disconnect, credential consent and session scope passed.");
}

static void TestAgentActivity(void) {
    CrabWindowController *ui = WindowWithID(@"two");
    NSString *sessions = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    NSString *log = [gSupportPath stringByAppendingPathComponent:@"audit.jsonl"];
    NSDictionary *original = ReadJSONFile(sessions);
    NSDate *start = [NSDate dateWithTimeIntervalSinceNow:1];
    NSDictionary *agent = @{@"id":@"reading", @"pid":@(getpid()), @"connectedAt":@(start.timeIntervalSince1970)};
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[agent]}));
    NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
    iso.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    void (^append)(NSInteger, NSString *) = ^(NSInteger second, NSString *tool) {
        CHECK(AppendPrivateLine(log, (@{@"timestamp":[iso stringFromDate:[start dateByAddingTimeInterval:second]],
            @"initiator":@"agent", @"outcome":@"allowed", @"tool":tool, @"targetSelector":@"private-fixture"})));
    };
    for (NSInteger i = 0; i < 20; i++) append(i, i == 14 ? @"navigate" : @"open_tab");
    // Position the 128 KiB read boundary in the second byte of é. A
    // clipped earlier line must not hide a tail full of complete entries.
    NSData *records = [NSData dataWithContentsOfFile:log];
    CHECK(records.length < 131068);
    NSString *padding = [@"" stringByPaddingToLength:131068-records.length withString:@" " startingAtIndex:0];
    NSMutableData *tail = [[@"{\"note\":\"é" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [tail appendData:[padding dataUsingEncoding:NSUTF8StringEncoding]];
    [tail appendData:[@"\"}\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [tail appendData:records];
    CHECK(((const unsigned char *)tail.bytes)[tail.length-131072] == 0xA9);
    CHECK(BNKWritePrivateData(log, tail));
    // Mount the actual Agent Sessions content in an offscreen host at
    // its minimum size. The only synthetic signals are key and visible.
    NSPanel *panel = AgentPanel(ui);
    TestWorkPanel *host = [TestWorkPanel new];
    ui->_agentPanel = host;
    [host setContentSize:panel.minSize];
    NSView *content = panel.contentView;
    panel.contentView = nil;
    host.contentView = content;
    [content layoutSubtreeIfNeeded];
    NSTextView *feed = ui->_agentFeed;
    RefreshAgentMode(ui);
    CHECK(NSWidth(feed.frame) == NSWidth(feed.enclosingScrollView.documentVisibleRect));
    [feed.layoutManager ensureLayoutForTextContainer:feed.textContainer];
    NSString *before = feed.string.copy;
    CHECK([before componentsSeparatedByString:@"\n"].count == 21 && ![before containsString:@"private-fixture"]);
    NSRange reading = [before rangeOfString:@"navigate"];
    CHECK(reading.location != NSNotFound);
    feed.selectedRange = reading;
    [feed scrollPoint:NSMakePoint(0, 90)];
    NSPoint position = feed.visibleRect.origin;
    CHECK(position.y > 0);
    append(20, @"private-fixture");
    RefreshAgentMode(ui);
    CHECK(NSEqualRanges(feed.selectedRange, reading) && ui->_latestActivity.hidden);
    NSDictionary *peer = @{@"id":@"second", @"pid":@(getpid()), @"connectedAt":@(start.timeIntervalSince1970+10)};
    CHECK(WritePrivateJSON(sessions, (@{@"sessions":@[peer,agent]})));
    RefreshAgentMode(ui);
    CHECK([ui->_agentPicker.selectedItem.representedObject[@"id"] isEqual:@"reading"]);
    CHECK([feed.string isEqual:before] && NSEqualPoints(feed.visibleRect.origin, position));
    Choose(ui->_window, ^{ [ui pauseAgents:ui->_agentPause]; [ui endAgents:ui->_agentEnd]; });
    CHECK(![gCooperation[@"agentsPaused"] boolValue] && !confirmation);
    append(20, @"fill_secret");
    RefreshAgentMode(ui);
    CHECK(NSEqualRanges(feed.selectedRange, reading) && [feed.string isEqual:before]);
    CHECK(NSEqualPoints(feed.visibleRect.origin, position));
    CHECK(!ui->_latestActivity.hidden && !ui->_latestActivity.hasAmbiguousLayout);
    Choose(ui->_window, ^{ [ui showLatestActivity:nil]; });
    CHECK([feed.string isEqual:before] && !ui->_latestActivity.hidden);
    Choose(host, ^{ [ui showLatestActivity:ui->_latestActivity]; });
    CHECK(ui->_latestActivity.hidden && !feed.selectedRange.length && !NSMinY(feed.visibleRect));
    CHECK([[feed.string componentsSeparatedByString:@"\n"].firstObject containsString:@"fill_secret"]);
    [feed scrollPoint:position];
    append(21, @"navigate");
    RefreshAgentMode(ui);
    CHECK(!ui->_latestActivity.hidden && NSEqualPoints(feed.visibleRect.origin, position));
    [feed scrollPoint:NSZeroPoint];
    RefreshAgentMode(ui);
    CHECK(ui->_latestActivity.hidden && [[feed.string componentsSeparatedByString:@"\n"].firstObject containsString:@"navigate"]);
    feed.selectedRange = [feed.string rangeOfString:@"navigate"];
    append(22, @"open_tab");
    RefreshAgentMode(ui);
    CHECK(!ui->_latestActivity.hidden && feed.selectedRange.length);
    Choose(WindowWithID(@"one")->_window, ^{ [ui pauseAgents:nil]; [ui endAgents:nil]; });
    CHECK(!confirmation && ![gCooperation[@"agentsPaused"] boolValue]);
    Choose(host, ^{ [ui pauseAgents:ui->_agentPause]; });
    CHECK(ui->_latestActivity.hidden && !feed.selectedRange.length && [feed.string isEqual:@"Activity is paused."]);
    Choose(host, ^{ [ui pauseAgents:ui->_agentPause]; });
    CHECK([feed.string containsString:@"open_tab"]);
    feed.selectedRange = [feed.string rangeOfString:@"open_tab"];
    Choose(host, ^{ [ui endAgents:ui->_agentEnd]; });
    CHECK(confirmation && confirmation.buttons[1].hasDestructiveAction);
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    CHECK(LiveAgentSessions(YES).count == 2 && feed.selectedRange.length);
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[peer]}));
    RefreshAgentMode(ui);
    CHECK([feed.string componentsSeparatedByString:@"\n"].count == 14 && !feed.selectedRange.length);
    CHECK([ui->_agentPicker.selectedItem.representedObject[@"id"] isEqual:@"second"]);
    feed.selectedRange = [feed.string rangeOfString:@"open_tab"];
    CHECK(WritePrivateJSON(sessions, @{@"sessions":@[]}));
    RefreshAgentMode(ui);
    CHECK(!feed.selectedRange.length && ![feed.string containsString:@"navigate"]);
    CHECK([feed.string containsString:@"when an agent connects"] && ui->_latestActivity.hidden);
    CHECK(WritePrivateJSON(sessions, original));
    host.contentView = nil;
    panel.contentView = content;
    ui->_agentPanel = panel;
    RefreshAgentMode(ui);
    puts("Agent Sessions: incoming activity preserves selected text and reading position.");
}

static void TestEndSessions(void) {
    CrabWindowController *ui = WindowWithID(@"one");
    NSUInteger epoch = [gCooperation[@"agentEpoch"] unsignedIntegerValue];
    NSString *sessions = [gSupportPath stringByAppendingPathComponent:@"agent-sessions.json"];
    CHECK(WritePrivateJSON(sessions, (@{@"sessions":@[@{@"id":@"end", @"pid":@(getpid()), @"epoch":@(epoch)}]})));
    Choose(ui->_window, ^{ [ui endAgents:nil]; });
    AnswerPicker(ui->_window, NSAlertFirstButtonReturn);
    CHECK(LiveAgentSessions(YES).count == 1);
    Choose(ui->_window, ^{ [ui endAgents:nil]; });
    CHECK(SetAgentControl(NO, YES));
    epoch++;
    CHECK(WritePrivateJSON(sessions, (@{@"sessions":@[@{@"id":@"reconnected", @"pid":@(getpid()), @"epoch":@(epoch)}]})));
    FinishPicker(ui->_window, ui->_window);
    CHECK(LiveAgentSessions(YES).count == 1);
    Choose(ui->_window, ^{ [ui endAgents:nil]; });
    FinishPicker(ui->_window, ui->_window);
    CHECK(!LiveAgentSessions(YES).count && [gCooperation[@"agentEpoch"] unsignedIntegerValue] == epoch+1);
}

static void TestDelayedCommands(void) {
    CrabWindowController *one = WindowWithID(@"one"), *two = WindowWithID(@"two");
    NSWindow *window = one->_window;
    NSString *otherTab = two->_activeTab;
    NSUInteger initialOrders = orders;
    [one keepAgentTab:nil];
    Choose(two->_window, ^{ [one keepAgentTab:nil]; });
    CHECK(!gUiRequest && !confirmation && initialOrders == orders);
    void (^request)(void) = ^{ [one keepAgentTab:nil]; PendingCommand(@"agent_tabs"); };
    NSDictionary *empty = @{@"agentTabs":@[]};
    Choose(window, request);
    RefuseEdits(@"one");
    CompleteCommand(empty);
    Choose(window, request);
    Choose(two->_window, ^{ CompleteCommand(@{@"agentTabs":@[], @"problem":@"A late problem"}); });
    Choose(window, request);
    minimized = window;
    Choose(window, ^{ CompleteCommand(empty); });
    minimized = nil;
    Choose(window, request);
    [one windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:window]];
    Choose(window, ^{ CompleteCommand(empty); });
    CHECK(!confirmation && !answer && !one->_window.attachedSheet);

    AgentPicker(one, @"wrong-window");
    AnswerPicker(two->_window, NSAlertSecondButtonReturn);
    CHECK(!gUiRequest);
    AgentPicker(one, @"cancelled");
    AnswerPicker(window, NSAlertThirdButtonReturn);
    CHECK(!gUiRequest);
    AgentPicker(one, @"detached");
    FinishPicker(window, two->_window);
    CHECK(!gUiRequest);

    AgentPicker(one, @"saved");
    AnswerPicker(window, NSAlertSecondButtonReturn);
    NSDictionary *keep = PendingCommand(@"keep_agent_tab");
    CHECK([keep[@"id"] isEqual:@"saved"] && [keep[@"space"] isEqual:@"one"] && [keep[@"profile"] isEqual:@"sample"]);
    CHECK([keep[@"open"] boolValue] && [keep[@"epoch"] isEqual:@42]);
    NSInteger selected = one->_table.selectedRow;
    CompleteCommand(@{@"agentTabs":@[], @"kept":keep});
    CHECK(TabForId(one, @"saved") && !TabForId(two, @"saved") && !gViews[@"saved"]);
    CHECK([one->_activeTab isEqual:@"one"] && one->_table.selectedRow == selected && one->_table.numberOfRows == 2);

    // Changing tabs and coming back is still a new interaction.
    AgentPicker(one, @"late");
    AnswerPicker(window, NSAlertSecondButtonReturn);
    keep = PendingCommand(@"keep_agent_tab");
    SelectTab(one, @"saved");
    SelectTab(one, @"one");
    Choose(window, ^{ CompleteCommand(@{@"agentTabs":@[], @"kept":keep}); });
    CHECK(TabForId(one, @"late") && !gViews[@"late"] && [one->_activeTab isEqual:@"one"]);

    NSMutableDictionary *original = one->_space;
    NSMutableDictionary *other = [one makeEmptySpaceForProfile:ProfileForId(@"sample") title:@"Reading"];
    RebuildSpaceChoices(one);
    AgentPicker(one, @"previous-space");
    AnswerPicker(window, NSAlertSecondButtonReturn);
    keep = PendingCommand(@"keep_agent_tab");
    SwitchToSpace(one, other);
    Choose(window, ^{ CompleteCommand(@{@"agentTabs":@[], @"kept":keep}); });
    CHECK(one->_space == other && !TabForId(one, @"previous-space") && !gViews[@"previous-space"]);
    SwitchToSpace(one, original);
    CHECK(TabForId(one, @"previous-space") && [one->_activeTab isEqual:@"one"] && !gViews[@"previous-space"]);

    AgentPicker(one, @"typing");
    AnswerPicker(window, NSAlertSecondButtonReturn);
    keep = PendingCommand(@"keep_agent_tab");
    CHECK([window makeFirstResponder:one->_address]);
    NSTextView *editor = (NSTextView *)one->_address.currentEditor;
    editor.string = @"unfinished address";
    [editor setMarkedText:@"かな" selectedRange:NSMakeRange(1, 0) replacementRange:NSMakeRange(3, 3)];
    NSString *draft = [editor.string copy];
    NSRange selection = editor.selectedRange, mark = editor.markedRange;
    Choose(window, ^{ CompleteCommand(@{@"agentTabs":@[], @"kept":keep}); });
    CHECK(TabForId(one, @"typing") && !gViews[@"typing"] && [one->_activeTab isEqual:@"one"]);
    CHECK([one->_chatInput.stringValue isEqual:@"Unsent reply"] && editor == window.firstResponder);
    CHECK([editor.string isEqual:draft] && NSEqualRanges(editor.selectedRange, selection));
    CHECK(editor.hasMarkedText && NSEqualRanges(editor.markedRange, mark));
    CHECK(![one control:one->_address textView:editor doCommandBySelector:@selector(insertNewline:)]);
    CHECK(!gUiRequest && editor.hasMarkedText);
    [editor unmarkText];

    // A resolved address belongs to the text and window that submitted it.
    Choose(window, ^{ [one navigate:nil]; });
    PendingCommand(@"address");
    NSDictionary *address = @{@"address":@"about:blank", @"tab":@"one"};
    editor.string = @"new text";
    Choose(window, ^{ CompleteCommand(address); });
    CHECK(editor == window.firstResponder && [editor.string isEqual:@"new text"]);
    Choose(window, ^{ [one navigate:nil]; });
    Choose(two->_window, ^{ CompleteCommand(address); });
    CHECK(editor == window.firstResponder && [editor.string isEqual:@"new text"]);
    Choose(window, ^{ [one navigate:nil]; });
    editor.selectedRange = NSMakeRange(2, 2);
    Choose(window, ^{ CompleteCommand(address); });
    CHECK(editor == window.firstResponder && NSEqualRanges(editor.selectedRange, NSMakeRange(2, 2)));
    Choose(window, ^{
        OpenChooser(one, ChoiceAddress);
        RankChoices(one);
        PendingCommand(@"suggestions");
        OpenChooser(one, ChoiceAddress);
        CompleteCommand(@{@"order":@[@0]});
        CHECK(one->_chooser.pending && !one->_chooser.results.count);
        RankChoices(one);
        CompleteCommand(@{@"order":@[@0]});
        CHECK(!one->_chooser.pending && one->_chooser.results.count == 1 && editor == window.firstResponder);
    });
    Choose(window, ^{
        [editor doCommandBySelector:@selector(insertNewline:)];
        CHECK([PendingCommand(@"address")[@"input"] isEqual:@"new text"]);
        CompleteCommand(address);
    });
    CHECK(!one->_address.stringValue.length && !one->_address.currentEditor);
    Choose(window, ^{
        CHECK([window makeFirstResponder:one->_address]);
        NSTextView *field = (id)one->_address.currentEditor;
        [field insertText:@"field action" replacementRange:field.selectedRange];
        [field insertNewline:nil];
        CHECK([PendingCommand(@"address")[@"input"] isEqual:@"field action"]);
        CompleteCommand(address);
        CHECK(!one->_address.stringValue.length && !one->_address.currentEditor && !ActiveBrowserPage(one).addressDraft);
    });

    AgentPicker(one, @"open");
    FinishPicker(window, window);
    NSDictionary *open = PendingCommand(@"keep_agent_tab");
    Choose(window, ^{ CompleteCommand(@{@"agentTabs":@[], @"kept":open}); });
    CHECK([one->_activeTab isEqual:@"open"] && gViews[@"open"] && !confirmation && orders == initialOrders);
    SelectTab(one, @"one");
    CHECK([one->_chatInput.stringValue isEqual:@"Unsent reply"] && [two->_activeTab isEqual:otherTab]);

    CrabWebView *web = (CrabWebView *)gViews[@"one"];
    Until(^BOOL{ return !web.loading && [web.URL.absoluteString isEqual:@"about:blank"]; });
    NSUInteger media = web.mediaRequest;
    Choose(two->_window, ^{ [one toggleMute:nil]; });
    CHECK(web.mediaRequest == media && !web.muted);
    Choose(window, ^{ [one toggleMute:nil]; });
    CHECK([window makeFirstResponder:one->_address]);
    NSTextView *entry = (id)one->_address.currentEditor;
    entry.string = @"A new edit";
    entry.selectedRange = NSMakeRange(2,3);
    Until(^BOOL{ return !web.changingPlayback; });
    CHECK(web.muted && entry == window.firstResponder && NSEqualRanges(entry.selectedRange, NSMakeRange(2,3)));
    Choose(window, ^{ [one toggleMute:nil]; });
    Until(^BOOL{ return !web.changingPlayback; });
    CHECK(!web.muted && [entry.string isEqual:@"A new edit"] && [window makeFirstResponder:web]);
    gCommandUsageNotice = @"Command rankings unavailable";
    Choose(two->_window, ^{ [one showCommands:nil]; });
    CHECK(!one->_chooser && gCommandUsageNotice);
    Choose(window, ^{ [one showCommands:nil]; });
    CHECK(one->_chooser && !gCommandUsageNotice && [window.subtitle containsString:@"Command rankings"]);
    DismissChooser(one,YES);
    NSURL *destination = [NSURL URLWithString:@"https://example.invalid/ignored"];
    NSUInteger count = one->_tabs.count;
    Choose(window, ^{ RequestLink(web, destination, @"link", @"GET", nil); });
    PendingCommand(@"link");
    CHECK([window makeFirstResponder:one->_address]);
    NSTextView *typing = (id)one->_address.currentEditor;
    typing.string = @"still typing";
    Choose(window, ^{ CompleteCommand(@{@"link":@"background"}); });
    CHECK(one->_tabs.count == count && [web.blockedLink[@"destination"] isEqual:destination.absoluteString]);
    CHECK(typing == window.firstResponder && [typing.string isEqual:@"still typing"]);
    Choose(window, ^{ [one dismissNotice:nil]; });
    CHECK([window makeFirstResponder:web]);
    Choose(window, ^{
        RequestLink(web, destination, @"link", @"GET", nil);
        CompleteCommand(@{@"link":@"background"});
    });
    CHECK(one->_tabs.count == count + 1 && [one->_activeTab isEqual:@"one"]);
    CHECK(!gViews[one->_tabs.lastObject[@"id"]] && [one->_tabs.lastObject[@"url"] isEqual:destination.absoluteString]);
    puts("Delayed commands: sheets, inactive windows, playback, IME, passive errors, suggestions and explicit open passed.");
}

static void TestPersonWorkTransitions(void);
static id ReviewControl(NSView *view, SEL action);
static BOOL TabKey(NSWindow *window, NSString *key, NSEventModifierFlags flags);

static void CheckWorkAdvice(NSTextView *view) {
    [view.window.contentView layoutSubtreeIfNeeded];
    NSLayoutManager *layout = view.layoutManager;
    [layout ensureLayoutForTextContainer:view.textContainer];
    NSRange advice = [view.string rangeOfString:WorkAdvice];
    CHECK(advice.location != NSNotFound);
    NSRange glyphs = [layout glyphRangeForCharacterRange:advice actualCharacterRange:NULL];
    NSRect rect = [layout boundingRectForGlyphRange:glyphs inTextContainer:view.textContainer];
    NSRect visible = view.enclosingScrollView.documentVisibleRect;
    printf("Work advice: %.0f × %.0f pt viewport, advice ends at %.0f pt.\n",
        NSWidth(visible), NSHeight(visible), NSMaxY(rect) + view.textContainerOrigin.y);
    CHECK(NSMinY(visible) == 0);
    CHECK(NSMaxY(rect) + view.textContainerOrigin.y <= NSHeight(visible));
    CHECK(NSMaxX(rect) + view.textContainerOrigin.x <= NSWidth(visible));
    CHECK(view.enclosingScrollView.hasVerticalScroller);
}

static void TestWorkReplies(void) {
    TestPersonWorkTransitions();
    CrabWindowController *ui = WindowWithID(@"one"), *other = WindowWithID(@"two");
    TestWorkPanel *host = [TestWorkPanel new];
    ui->_pageThreadPanel = host;
    ui->_pageThreadText = [[NSTextView alloc] initWithFrame:NSMakeRect(0,0,600,240)];
    ui->_pageThreadText.editable = NO;
    host.contentView = ui->_pageThreadText;
    ui->_pageThreadTabId = ui->_activeTab;
    NSDictionary *turn = @{@"id":@"pt_test", @"state":@"answered", @"question":@"First?", @"answer":@"A first reply",
        @"recipientSessionID":@"agent", @"answeredAt":@1, @"createdAt":@1};
    NSDictionary *session = @{@"id":@"ps_one", @"tabId":@"one", @"turns":@[turn]};
    CHECK(WritePrivateJSON(PageSessionsPath(), @{@"sessions":@[session]}));
    RefreshPageThreadPanel(ui);
    CHECK([ui->_latestAnswer isEqual:turn] && UnreadCountForTab(@"one") == 1);
    Choose(host, ^{ RefreshPageThreadPanel(ui); });
    CHECK(!UnreadCountForTab(@"one"));
    [ui keepReply:nil];
    CHECK(!confirmation);
    void (^keep)(void) = ^{
        Choose(host, ^{ [ui keepReply:nil]; });
        AnswerPicker(host, NSAlertFirstButtonReturn);
        CHECK([PendingCommand(@"keep_reply")[@"tab"] isEqual:@"one"]);
    };
    NSDictionary *item = @{@"id":@"work_kept_pt_test", @"title":@"First?", @"summary":@"A first reply",
        @"revision":@1, @"state":@"readyForReview", @"authorSessionID":@"agent"};
    keep();
    Choose(other->_window, ^{ CompleteCommand(@{@"error":@"Wrong window"}); });
    CHECK(!host.dismissed && !ui->_workSwitcher.selectedSegment);
    CHECK([host makeFirstResponder:ui->_pageThreadText]);
    keep();
    ui->_pageThreadText.selectedRange = [ui->_pageThreadText.string rangeOfString:@"first reply"];
    Choose(host, ^{ DeliverCommand(@{@"item":item}); });
    CHECK(!host.dismissed && !ui->_workSwitcher.selectedSegment && ui->_pageThreadText.selectedRange.length);
    PendingCommand(@"work_sync");
    CompleteCommand(@{@"attention":@1});
    keep();
    DeliverCommand(@{@"item":item});
    CHECK(!host.dismissed && !ui->_workSwitcher.selectedSegment && !ui->_selectedWorkId);
    CHECK(![PendingCommand(@"work_sync")[@"acknowledge"] boolValue]);
    CompleteCommand(@{@"items":@[item], @"attention":@1});
    CHECK(!ui->_workAttention.hidden && !other->_workAttention.hidden && !ui->_workSwitcher.selectedSegment);
    keep();
    Choose(host, ^{ DeliverCommand(@{@"item":item}); });
    CHECK(host.dismissed && !ui->_workSwitcher.selectedSegment && ui->_sideWork.hidden);
    ui->_workSwitcher.selectedSegment = 1;
    Choose(ui->_window, ^{ [ui switchAgentView:nil]; });
    CHECK(!ui->_sideWork.hidden && ui->_chatInput.hidden && ui->_sharePageButton.hidden && ui->_chatMenuButton.hidden);
    CHECK(NSHeight(ui->_sideWork.bounds) > NSHeight(ui->_chatScroll.bounds));
    CHECK(![PendingCommand(@"work_sync")[@"acknowledge"] boolValue]);
    CompleteCommand(@{@"items":@[item], @"attention":@1});
    CHECK([ui->_sideWorkPicker.selectedItem.representedObject isEqual:item]);
    CHECK([ui->_sideWorkText.string containsString:@"Your decision\nApprove, request changes or discard this claim."]);
    CHECK([ui->_sideWorkText.string containsString:@"Agent report · Claim 1 · Unverified"]);
    NSRange selection = [ui->_sideWorkText.string rangeOfString:@"A first reply"];
    CHECK(selection.location != NSNotFound);
    ui->_sideWorkText.selectedRange = selection;
    // An inbox update while inactive leaves the current claim and selection intact.
    gWorkStamp = nil;
    SyncWorkInbox(ui, NO);
    CHECK(![PendingCommand(@"work_sync")[@"acknowledge"] boolValue]);
    CompleteCommand(@{@"items":@[item, @{@"id":@"more", @"title":@"Another item", @"revision":@1}], @"attention":@2});
    CHECK([ui->_sideWorkPicker.selectedItem.representedObject isEqual:item]);
    CHECK(NSEqualRanges(ui->_sideWorkText.selectedRange, selection));
    NSMenu *menu = [ui sideWorkMenu];
    CHECK([menu.itemArray.firstObject.title isEqual:@"Check Result…"]);
    CHECK([ui->_sideWorkText.string hasPrefix:@"Site outcome unverified · No referenced pages"]);
    CheckWorkAdvice(ui->_sideWorkText);
    NSMenuItem *staleDecision = [menu itemWithTitle:@"Approve"];
    NSMenuItem *staleOpen = [menu itemWithTitle:@"Open in Library…"];
    CHECK(staleDecision && staleOpen);
    [ui->_sideWorkPicker selectItemAtIndex:0];
    CHECK(![ui->_sideWorkPicker.selectedItem.representedObject isEqual:item]);
    Choose(ui->_window, ^{ [ui sideVerdict:staleDecision]; });
    CHECK([ui->_reviewSheet.informativeText containsString:item[@"title"]]);
    CHECK(!ui->_reviewSheet.buttons.firstObject.keyEquivalent.length && [ui->_reviewSheet.informativeText containsString:WorkAdvice]);
    AnswerPicker(ui->_window, NSAlertSecondButtonReturn);
    Method order = class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:));
    IMP capture = imp_implementationWithBlock(^(NSWindow *panel, id sender) {
        CHECK(!sender && (panel == ui->_libraryPanel || panel == ui->_observationPanel));
    });
    IMP original = method_setImplementation(order,capture);
    NSString *libraryKind = ui->_libraryKind, *query = ui->_libraryQuery;
    CrabWindowController *front = FrontWindow();
    BindWindowCommands(ui);
    Choose(ui->_window, ^{
        CHECK(TabKey(ui->_window,@"w",NSEventModifierFlagCommand | NSEventModifierFlagOption));
    });
    CHECK([ui->_libraryKind isEqual:@"work"] && PendingCommand(@"work_sync"));
    CompleteCommand(@{@"items":@[item], @"attention":@2});
    BindWindowCommands(front);
    Choose(ui->_window, ^{ [ui openSideClaim:staleOpen]; });
    CHECK([DisplayedWork(ui) isEqual:item]);
    CHECK(PendingCommand(@"work_sync"));
    CompleteCommand(@{@"items":@[item], @"attention":@2});
    CHECK([ui->_workDetailText.accessibilityLabel isEqual:@"Work summary and decision"]);
    CHECK([ui->_workDetailText.string containsString:@"Your decision"]);
    CHECK([ui->_workDetailText.string containsString:@"Approval records your review"]);
    // No foreground window: the harness intercepts orderBack:.
    NSURL *beforeURL = gViews[ui->_activeTab].URL;
    NSString *selectedTab = ui->_activeTab;
    NSDictionary *control = LoadCooperationRoot();
    NSResponder *focus = ui->_window.firstResponder;
    CHECK([ui->_workDetailText.string hasPrefix:@"Site outcome unverified"] && [ui->_workDetailText.string containsString:WorkAdvice]);
    CheckWorkAdvice(ui->_workDetailText);
    CHECK([ui->_workCheckButton.accessibilityHelp containsString:@"separate action"]);
    NSEvent *inspectKey = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagOption timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:ui->_libraryPanel.windowNumber context:nil characters:@"i" charactersIgnoringModifiers:@"i"
        isARepeat:NO keyCode:34];
    CHECK([ui->_workCheckButton performKeyEquivalent:inspectKey]);
    CHECK(!gUiRequest && !gWorkObservationTokens[item[@"id"]] && [control isEqual:LoadCooperationRoot()]);
    CHECK(ui->_window.firstResponder == focus && [selectedTab isEqual:ui->_activeTab] && [beforeURL isEqual:gViews[selectedTab].URL]);
    CHECK([ui->_observationText.string containsString:@"no referenced pages"]);
    CHECK([ui->_observationText.accessibilityLabel isEqual:@"Check Result · Local page text"]);
    CHECK([ui->_observationPhrase.accessibilityLabel isEqual:@"Find text on the page"]);
    CHECK([ui->_observationPhrase.accessibilityHelp containsString:@"only means"]);
    CHECK([ui->_observationClaim.stringValue containsString:@"Awaiting your review"]);
    CHECK([ui->_observationStatus.stringValue containsString:@"current control"]);
    NSView *panel = ui->_observationPanel.contentView;
    NSButton *check = ReviewControl(panel, @selector(runWorkCheck:));
    CHECK(!check.enabled && check.target == ui && [check.title isEqual:@"Check Result"]);
    CHECK([check.accessibilityHelp containsString:@"cannot confirm"] && !ui->_observationPhrase.enabled);
    CHECK([check.keyEquivalent isEqual:@"\r"] || ui->_observationPanel.defaultButtonCell == check.cell);
    NSButton *closeCheck = ReviewControl(panel, @selector(closeObservation:));
    CHECK(closeCheck.enabled && closeCheck.target == ui && [closeCheck.keyEquivalent isEqual:@"\e"] &&
          [closeCheck.title isEqual:@"Close"]);
    CHECK(!WorkObservationForWork(item));
    CHECK(ui->_observationPanel.initialFirstResponder == ui->_observationText);
    CHECK(ui->_observationPhrase.nextKeyView == check && check.nextKeyView == closeCheck);
    NSRect start = ui->_observationPanel.frame;
    for (NSValue *size in @[[NSValue valueWithSize:start.size], [NSValue valueWithSize:ui->_observationPanel.minSize]]) {
        [ui->_observationPanel setFrame:(NSRect){start.origin,size.sizeValue} display:NO];
        [panel layoutSubtreeIfNeeded];
        CHECK(NSContainsRect(panel.bounds,check.frame) && NSContainsRect(panel.bounds,closeCheck.frame));
        CHECK(!NSIntersectsRect(check.frame,ui->_observationPhrase.frame));
        CHECK(NSHeight(ui->_observationText.enclosingScrollView.frame) > 75);
        CHECK(NSHeight(ui->_observationClaim.frame) >= ui->_observationClaim.fittingSize.height-1);
        NSSize needed = [ui->_observationClaim.cell cellSizeForBounds:NSMakeRect(0,0,NSWidth(ui->_observationClaim.bounds),1000)];
        CHECK(needed.height <= NSHeight(ui->_observationClaim.bounds)+1);
        CHECK(NSWidth(ui->_observationStatus.bounds) >= ui->_observationStatus.fittingSize.width-1);
        CHECK(NSWidth(check.bounds) >= check.fittingSize.width-1 && NSWidth(closeCheck.bounds) >= closeCheck.fittingSize.width-1);
        printf("Check Result: %.0f × %.0f pt content, %.0f pt scroll area.\n",
            NSWidth(panel.bounds), NSHeight(panel.bounds), NSHeight(ui->_observationText.enclosingScrollView.frame));
        CHECK([ui->_observationClaim.stringValue containsString:WorkAdvice]);
    }
    [ui->_observationPanel setFrame:start display:NO];
    [check performClick:nil];
    CHECK([ui->_observationText.string containsString:@"Page text unavailable"]);
    CHECK([ui->_observationText.string containsString:@"no referenced pages"]);
    CHECK(!WorkObservationForWork(item) && !gUiRequest);
    [closeCheck performClick:nil];
    CHECK(!ui->_observationPanel.visible);
    // Even with a referenced tab and sharing paused, opening a review must
    // leave the original hold, document, draft and page-read token alone.
    NSMutableDictionary *held = item.mutableCopy;
    held[@"tabIDs"] = @[selectedTab];
    held[@"state"] = @"drafted";
    held[@"stalledAt"] = @1;
    held[@"authorSessionID"] = @"private-writer-id";
    CHECK(UpdateCooperation(^BOOL(NSMutableDictionary *root, NSMutableArray *shares) {
        (void)shares;
        root[@"paused"] = @YES;
        return YES;
    }));
    NSDictionary *paused = LoadCooperationRoot();
    NSNumber *document = gTabDocumentVersions[selectedTab];
    NSString *draft = ui->_chatInput.stringValue;
    PresentWorkInbox(ui,@{@"items":@[held], @"attention":@1});
    CHECK([ui->_sideWorkText.string containsString:@"Agent disconnected"]);
    NSMenuItem *inspect = [ui sideWorkMenu].itemArray.firstObject;
    CHECK(inspect.action == @selector(workCheckResult:) && [inspect.accessibilityHelp containsString:@"separate action"]);
    Choose(ui->_window, ^{ [ui workCheckResult:inspect]; });
    CHECK(check.enabled && [ui->_observationText.string containsString:@"already open in this window"]);
    CHECK(![ui->_observationClaim.stringValue containsString:@"private-writer-id"]);
    CHECK(!gUiRequest && !gWorkObservationTokens[item[@"id"]] && [paused isEqual:LoadCooperationRoot()]);
    CHECK([beforeURL isEqual:gViews[selectedTab].URL] && gTabDocumentVersions[selectedTab] == document);
    CHECK([draft isEqual:ui->_chatInput.stringValue] && ui->_window.firstResponder == focus);
    CHECK(WritePrivateJSON(CooperationFilePath(),control));
    RefreshCooperation();
    gWorkStamp = nil;
    SyncWorkInbox(ui, NO);
    NSDictionary *changed = @{ @"id":item[@"id"], @"title":item[@"title"], @"summary":item[@"summary"],
        @"revision":@2, @"claimRevision":@2, @"state":@"approved", @"authorSessionID":@"agent" };
    CompleteCommand(@{@"items":@[changed, @{@"id":@"more", @"title":@"Another item", @"revision":@1}], @"attention":@2});
    RefreshObservationPanel(ui);
    CHECK(!check.enabled && [ui->_observationClaim.stringValue containsString:@"Review expired"]);
    Choose(ui->_window, ^{ [ui workCheckResult:inspect]; });
    CHECK(!check.enabled && !gUiRequest);
    CHECK(!WorkObservationForWork(changed) && ![WorkDetail(ui, changed, NO).string containsString:@"Your decision"]);
    ui->_libraryKind = libraryKind;
    ui->_libraryQuery = query;
    RefreshLibraryTable(ui);
    Choose(ui->_window, ^{
        [ui sideVerdict:staleDecision];
        [ui openSideClaim:staleOpen];
    });
    CHECK(!ui->_reviewSheet && ui->_libraryKind == libraryKind && !gUiRequest);
    method_setImplementation(order, original);
    imp_removeBlock(capture);
    gWorkStamp = nil;
    SyncWorkInbox(ui, NO);
    CompleteCommand(@{@"items":@[item], @"attention":@2});
    Choose(ui->_window, ^{ [ui dismissWork:nil]; });
    CHECK([PendingCommand(@"work_sync")[@"acknowledge"] boolValue]);
    CompleteCommand(@{@"attention":@0});
    CHECK(ui->_workAttention.hidden && other->_workAttention.hidden);
    // A review cannot follow focus into a different window.
    Choose(ui->_window, ^{ [ui reviewItem:item decision:@"approved" label:@"Approve" window:ui->_window]; });
    CHECK(ui->_reviewSheet && !ShellMayEdit());
    AnswerPicker(other->_window, NSAlertFirstButtonReturn);
    CHECK(!gUiRequest && !ui->_reviewSheet);
    ui->_workSwitcher.selectedSegment = 0;
    [ui switchAgentView:nil];

    // Private results stay with their original page, including while a
    // different tab is selected. Closing it cannot resurrect an inbox.
    NSMutableDictionary *profile = ProfileForId(@"sample");
    profile[@"isIncognito"] = @YES;
    host.dismissed = NO;
    NSMutableDictionary *local = [turn mutableCopy];
    local[@"id"] = @"pt_private_test";
    gPrivatePageSessions = [@{@"ps_one":@{@"id":@"ps_one", @"tabId":@"one", @"isPrivate":@YES, @"turns":@[local]}} mutableCopy];
    RefreshPageThreadPanel(ui);
    NSMutableDictionary *privateItem = [item mutableCopy];
    privateItem[@"id"] = @"work_private_kept_pt_private_test";
    privateItem[@"isPrivate"] = @YES;
    CHECK([WorkDetail(ui, privateItem, YES).string containsString:@"Page checks are unavailable."]);
    RefreshObservationPanel(ui);
    CHECK(!check.enabled && ![ui->_observationText.string containsString:@"A first reply"]);
    [ui workCheckResult:nil];
    CHECK(!ui->_observationPanel.visible && !gUiRequest);
    keep();
    CHECK([PendingCommand(@"keep_reply")[@"is_private"] boolValue]);
    SelectTab(ui, @"saved");
    CompleteCommand(@{@"item":privateItem});
    CHECK(!ScopedWork(ui).count && [gPrivateWork[@"ps_one"] containsObject:privateItem]);
    CHECK(!host.dismissed && !ui->_workSwitcher.selectedSegment);
    SelectTab(ui, @"one");
    Choose(ui->_window, ^{ [ui reviewItem:privateItem decision:@"approved" label:@"Approve" window:ui->_window]; });
    AnswerPicker(ui->_window, NSAlertFirstButtonReturn);
    CHECK(gUiRequest && gUiReply);
    NSMutableDictionary *updated = [privateItem mutableCopy];
    updated[@"state"] = @"approved";
    updated[@"revision"] = @2;
    [gPrivatePageSessions removeObjectForKey:@"ps_one"];
    [gPrivateWork removeObjectForKey:@"ps_one"];
    CompleteCommand(@{@"item":updated});
    CHECK(!gPrivateWork[@"ps_one"] && ![gWorkItems containsObject:updated]);
    profile[@"isIncognito"] = @NO;
    ui->_pageThreadText = nil;
    ui->_pageThreadPanel = nil;
    ui->_pageThreadTabId = nil;
    CHECK([ui->_chatInput.stringValue isEqual:@"Unsent reply"]);
    puts("Work: only the chosen thread switches panes; inactive updates preserve unread counts, drafts and selection.");
}

static void TestPersonWorkTransitions(void) {
    // A verdict changes the record revision. Only another claim invalidates
    // the person's local check when the author, scope and tabs are unchanged.
    NSMutableDictionary *claim = [@{@"id":@"checked", @"authorSessionID":@"agent",
        @"revision":@1, @"claimRevision":@1, @"submittedRevision":@1} mutableCopy];
    NSMutableDictionary *check = [@{@"generation":WorkGeneration(claim)} mutableCopy];
    StoreWorkObservation(claim[@"id"], check);
    claim[@"revision"] = @2;
    claim[@"state"] = @"changesRequested";
    CHECK(WorkObservationForWork(claim) == check);
    claim[@"revision"] = @3;
    claim[@"claimRevision"] = @2;
    CHECK(!WorkObservationForWork(claim));
    [gWorkObservations removeObjectForKey:claim[@"id"]];

    NSDictionary *item = @{@"id":@"transition", @"state":@"drafted"};
    CHECK(WorkCanPersonTransition(item, @"discarded"));
    CHECK(!WorkCanPersonTransition(item, @"approved") && !WorkCanPersonTransition(item, @"done"));
    item = @{@"id":@"transition", @"state":@"running"};
    CHECK(WorkCanPersonTransition(item, @"discarded"));
    CHECK(!WorkCanPersonTransition(item, @"approved") && !WorkCanPersonTransition(item, @"done"));
    item = @{@"id":@"transition", @"state":@"readyForReview"};
    CHECK(WorkCanPersonTransition(item, @"approved") && WorkCanPersonTransition(item, @"changesRequested") &&
        WorkCanPersonTransition(item, @"discarded"));
    CHECK(!WorkCanPersonTransition(item, @"done"));
    item = @{@"id":@"transition", @"state":@"changesRequested"};
    CHECK(WorkCanPersonTransition(item, @"discarded") && WorkCanPersonTransition(item, @"done"));
    CHECK(!WorkCanPersonTransition(item, @"approved") && !WorkCanPersonTransition(item, @"changesRequested"));
    item = @{@"id":@"transition", @"state":@"approved"};
    CHECK(WorkCanPersonTransition(item, @"done"));
    CHECK(!WorkCanPersonTransition(item, @"discarded") && !WorkCanPersonTransition(item, @"approved"));
    item = @{@"id":@"transition", @"state":@"discarded"};
    CHECK(WorkCanPersonTransition(item, @"done"));
    CHECK(!WorkCanPersonTransition(item, @"approved") && !WorkCanPersonTransition(item, @"discarded"));
    item = @{@"id":@"transition", @"state":@"done"};
    CHECK(!WorkCanPersonTransition(item, @"done") && !WorkCanPersonTransition(item, @"approved"));
}
