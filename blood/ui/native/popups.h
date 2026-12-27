// One candidate at a time per view. The event entered the owning AppKit
// window; direct responder calls from automation do not go through here.
static void RememberLinkInput(CrabBrowserWindow *window, NSEvent *event) {
    BOOL keyboard = event.type == NSEventTypeKeyDown;
    BOOL middle = event.type == NSEventTypeOtherMouseUp && event.buttonNumber == 2;
    BOOL interaction = event.type == NSEventTypeScrollWheel || event.type == NSEventTypeLeftMouseDown ||
        event.type == NSEventTypeRightMouseDown || event.type == NSEventTypeOtherMouseDown;
    if (!keyboard && !middle && !interaction && event.type != NSEventTypeLeftMouseUp) return;
    CrabWindowController *ui = (id)window.delegate;
    if (!ui || ui->_retired || window.attachedSheet || !ui->_activeTab) return;
    CrabWebView *web = (CrabWebView *)gViews[ui->_activeTab];
    if (!web || web.window != window) return;
    NSView *hit = keyboard ? (id)window.firstResponder :
        [window.contentView hitTest:[window.contentView.superview convertPoint:event.locationInWindow fromView:nil]];
    while ([hit isKindOfClass:NSView.class] && ![hit isKindOfClass:CrabWebView.class]) hit = hit.superview;
    if ((interaction || keyboard) && [hit isKindOfClass:CrabWebView.class]) BNKClearAgentMarker(((CrabWebView *)hit).tabID);
    if (interaction) return;
    [web clearLinkInput];
    if (keyboard && (event.isARepeat || (event.keyCode != 36 && event.keyCode != 76))) return;
    if (hit == web) web.linkEvent = event;
}

static BOOL LinkSourceActive(CrabWindowController *ui, CrabWebView *web) {
    return ui && !gLocked && !ui->_retired && !ui->_handoff && !ui->_window.attachedSheet &&
        web && web.window == ui->_window && web == gViews[web.tabID] && [web.tabID isEqual:ui->_activeTab];
}

static void BlockLink(CrabWebView *web, NSDictionary *review, BOOL announce) {
    CrabWindowController *ui = ControllerForTab(web.tabID);
    if (!LinkSourceActive(ui,web) || (web.blockedLink && !review)) return;
    web.blockedLink = review ?: @{@"at":@(NSProcessInfo.processInfo.systemUptime)};
    UpdateNavigationBanner(ui);
    if (announce && BrowserWindowReady(ui) && !EditingText(ui->_window))
        NSAccessibilityPostNotificationWithUserInfo(ui->_statusBanner, NSAccessibilityAnnouncementRequestedNotification,
            @{NSAccessibilityAnnouncementKey:@"Pop-up blocked", NSAccessibilityPriorityKey:@(NSAccessibilityPriorityLow)});
    if (review) return;
    __weak CrabWebView *weak = web;
    __weak NSDictionary *notice = web.blockedLink;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        CrabWebView *page = weak;
        if (!page || !notice || page.blockedLink != notice) return;
        page.blockedLink = nil;
        CrabWindowController *owner = ControllerForTab(page.tabID);
        if (owner) UpdateNavigationBanner(owner);
    });
}

// C comparisons box as JSON numbers. Name the BOOLs explicitly: both sides
// of the UI command boundary require JSON true/false for every modifier.
static NSData *LinkPacket(NSString *via, NSString *address, NSString *method, NSString *activation,
                          NSEvent *event, BOOL incognito) {
    BOOL command = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
    BOOL shift = (event.modifierFlags & NSEventModifierFlagShift) != 0;
    BOOL middle = event.type == NSEventTypeOtherMouseUp;
    NSMutableDictionary *request = [@{@"kind":@"link", @"via":via, @"url":address, @"method":method ?: @"",
        @"incognito":@(incognito), @"command":@(command), @"shift":@(shift), @"middle":@(middle)} mutableCopy];
    if (event && activation) request[@"activation"] = activation;
    return [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
}

uint64_t crab_ui_check_link(void *out, size_t capacity) {
    @autoreleasepool {
        NSEvent *event = [NSEvent mouseEventWithType:NSEventTypeOtherMouseUp location:NSZeroPoint
            modifierFlags:NSEventModifierFlagShift timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:0];
        NSString *link = @"https://example.org/report#here";
        NSData *data = LinkPacket(@"link",link,@"GET",link,event,NO);
        if (!data || data.length > capacity) return 0;
        [data getBytes:out length:data.length];
        return data.length;
    }
}

// Keep source identity outside the JSON policy response. A reply cannot
// select a different tab, change the destination or manufacture a grant.
static void CompleteLink(CrabWindowController *ui, NSDictionary *source, NSString *where, BOOL current);
static void RequestLink(CrabWebView *web, NSURL *url, NSString *via, NSString *method, NSEvent *event) {
    CrabWindowController *ui = ControllerForTab(web.tabID);
    if (!LinkSourceActive(ui,web)) return;
    NSString *address = url.absoluteString;
    if (gUiRequest || !address.length || address.length > 8192 || !WebOrigin(url).length || url.user || url.password) {
        BlockLink(web,nil,YES);
        return;
    }
    NSData *request = LinkPacket(via,address,method,web.activatedLink,event,ActiveProfileIncognito(ui));
    if (!request) { BlockLink(web,nil,YES); return; }
    NSMutableDictionary *source = [PageSource(ui,web) mutableCopy];
    source[@"destination"] = address;
    RequestForWindow(ui, ui->_window, request, ^(NSDictionary *result, BOOL current) {
        CompleteLink(ui, source, result[@"link"], current);
    });
}

@implementation CrabWebView (Navigation)
- (void)clearLinkInput {
    self.linkEvent = nil;
    self.activatedLink = nil;
}
- (void)bnkStartedNavigation:(WKNavigation *)navigation {
    InvalidateSharedRead(self);
    [self clearLinkInput];
    self.blockedLink = nil;
    self.pageError = nil;
    self.failedAddress = nil;
    self.activeLoad = navigation;
    if (self.restoredLoad != navigation) self.restoredLoad = nil;
}
- (void)bnkFinishedNavigation:(WKNavigation *)navigation atURL:(NSURL *)url result:(BNKNavigationResult)result {
    if (!navigation || self.activeLoad != navigation || gViews[self.tabID] != self) return;
    self.activeLoad = nil;
    self.loadResult = result;
    if (result != BNKNavigationFinished && result != BNKNavigationCancelled && !gLocked)
        self.failedAddress = CanSaveWebURL(url.absoluteString) ? url.absoluteString : @"page";
    if (result == BNKNavigationFinished && self.restoredLoad != navigation)
        RecordHistoryVisit(self.tabID,url.absoluteString,WebTitle(self, nil));
    self.restoredLoad = nil;
    CrabWindowController *ui = ControllerForTab(self.tabID);
    if (ui && [self.tabID isEqual:ui->_activeTab]) UpdateNavigationBanner(ui);
}
- (void)bnkContentProcessEnded {
    if (gViews[self.tabID] != self) return;
    self.activeLoad = self.restoredLoad = nil;
    self.failedAddress = nil;
    self.blockedLink = nil;
    [self clearLinkInput];
    InvalidateSharedRead(self);
    CrabWindowController *ui = ControllerForTab(self.tabID);
    if (!ui) return;
    DocumentChanged(ui,self.tabID);
    self.pageError = @"The page stopped responding. Reload it to continue.";
    if ([ui->_activeTab isEqual:self.tabID]) {
        UpdateNavigationBanner(ui);
        UpdateControlAvailability(ui);
    }
}
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (message.webView != self || !self.linkEvent || self.activatedLink || ![message.name isEqual:@"crabLink"] ||
        ![message.body isKindOfClass:NSString.class] || [message.body length] > 8192) return;
    self.activatedLink = message.body;
}
- (BOOL)bnkHandleNavigation:(WKNavigationAction *)action permitted:(BOOL)permitted {
    BOOL link = action.navigationType == WKNavigationTypeLinkActivated;
    NSEvent *event = self.linkEvent;
    if (!self.window.isKeyWindow || event.window != self.window || NSProcessInfo.processInfo.systemUptime - event.timestamp > 1) event = nil;
    NSEventModifierFlags mask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    BOOL modified = (action.modifierFlags & mask) || event.type == NSEventTypeOtherMouseUp;
    if (action.targetFrame && !link) return NO;
    if (action.targetFrame && permitted && !modified) {
        [self clearLinkInput];
        return NO;
    }
    // Only this exact activated link can use this input. Do not let a
    // handler's extra window.open consume the person's real anchor click.
    if (!permitted || action.shouldPerformDownload || !event || !self.activatedLink ||
        (link && (!action.buttonNumber || ((action.modifierFlags ^ event.modifierFlags) & mask))) ||
        (!link && (self.activatedLink.length || action.navigationType != WKNavigationTypeOther))) {
        BlockLink(self,nil,YES);
        return YES;
    }
    RequestLink(self,action.request.URL,link ? @"link" : @"script",action.request.HTTPMethod,event);
    [self clearLinkInput];
    return YES;
}
@end

static void OpenManagedLink(CrabWindowController *ui, NSString *address, NSString *where) {
    if ([where isEqual:@"window"]) {
        if (!ActiveProfileIncognito(ui)) NewBrowserWindow(ui,nil,address);
    } else {
        NewBrowserTab(ui,address,[where isEqual:@"background"]);
    }
}

static void CompleteLink(CrabWindowController *ui, NSDictionary *source, NSString *where, BOOL current) {
    CrabWebView *web = (CrabWebView *)gViews[source[@"tabId"]];
    if (!LinkSourceActive(ui,web) || ![source[@"documentVersion"] isEqual:gTabDocumentVersions[web.tabID]] ||
        ![source[@"url"] isEqual:web.URL.absoluteString]) return;
    BOOL allowed = where && [@[@"tab",@"background",@"window"] containsObject:where];
    if (allowed && current && BrowserWindowReady(ui) && !EditingText(ui->_window)) OpenManagedLink(ui,source[@"destination"],where);
    else BlockLink(web,allowed || [where isEqual:@"review"] ? source : nil,current);
}

@implementation CrabWindowController (Popups)
- (void)dismissNotice:(id)sender {
    if (!ChosenWindow(self->_window)) return;
    CrabWebView *web = self->_activeTab ? (CrabWebView *)gViews[self->_activeTab] : nil;
    if (web.blockedLink) web.blockedLink = nil;
    else if (web.pageError) web.pageError = nil;
    else web.failedAddress = nil;
    UpdateNavigationBanner(self);
}
- (void)editFailedAddress:(id)sender {
    if (!BrowserWindowReady(self) || gUiRequest || BrowserEditInProgress(self)) return;
    CrabWebView *web = _activeTab ? (id)gViews[_activeTab] : nil;
    NSString *address = web.failedAddress;
    if (!LinkSourceActive(self,web) || web.loading || web.blockedLink || web.pageError ||
        !WebDestination(address) || !CanSaveWebURL(address)) return;
    // Do not replay a form or follow a redirect. Only Return submits.
    if (![_window makeFirstResponder:_address]) return;
    _address.stringValue = address;
    [_address.currentEditor selectAll:nil];
    _addressEdited = YES;
    [self dismissNotice:nil];
}
- (void)reviewPopup:(id)sender {
    CrabWebView *web = self->_activeTab ? (CrabWebView *)gViews[self->_activeTab] : nil;
    NSDictionary *source = web.blockedLink;
    NSString *address = source[@"destination"];
    if (!BrowserWindowReady(self) || !LinkSourceActive(self,web) || !address.length) return;
    [self dismissNotice:nil];
    NSUInteger intent = ++self->_captureIntent;
    NSAlert *sheet = [NSAlert new];
    sheet.messageText = @"Open this pop-up in a new tab?";
    sheet.informativeText = @"Check the address before continuing. This allows only this request.";
    sheet.accessoryView = ReadOnlyPreview(address,@"Pop-up address",NSMakeRect(0,0,380,72));
    [sheet addButtonWithTitle:@"Cancel"];
    [sheet addButtonWithTitle:@"Open in New Tab"];
    [sheet beginSheetModalForWindow:self->_window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertSecondButtonReturn) return;
        AfterSheet(self, self->_window, sheet.window, ^{
            if (!BrowserWindowReady(self) || EditingText(self->_window) || !LinkSourceActive(self,web) ||
                !CaptureCurrent(self,source,web,intent)) return;
            OpenManagedLink(self,address,@"tab");
        });
    }];
}
@end
