// Person-only sharing. The popover reviews a frozen draft, never a live
// page grant. Selection drafts are kept per tab, outside workspace JSON.
@interface CrabSnip : NSObject
@property(nonatomic,copy) NSString *png;
@property(nonatomic,copy) NSDictionary *receipt;
@property(nonatomic,strong) NSImage *preview;
@end
@implementation CrabSnip
- (NSString *)dimensions {
    return [NSString stringWithFormat:@"%@ × %@ px", _receipt[@"width"], _receipt[@"height"]];
}
@end

// Bound to this launch, the exact recipient and the lifetime of the request.
// No PNG data is passed to the page-session writer, including for public tabs.
static NSDictionary *SentSnipForRecipient(NSString *sid, NSString *tid, NSTimeInterval now) {
    NSDictionary *entry = gSentSnips[tid];
    if (![entry[@"recipient"] isEqual:sid] || [entry[@"expires"] doubleValue] <= now) return nil;
    NSString *page = entry[@"page"];
    NSDictionary *session = [tid hasPrefix:@"pt_private_"] ? gPrivatePageSessions[page] : nil;
    if (![tid hasPrefix:@"pt_private_"]) {
        for (NSDictionary *row in LoadPageSessionsRoot()[@"sessions"]) {
            if ([page isEqual:row[@"id"]]) { session = row; break; }
        }
    }
    for (NSDictionary *t in session[@"turns"]) {
        if ([tid isEqual:t[@"id"]] && [sid isEqual:t[@"recipientSessionID"]] && [t[@"state"] isEqual:@"received"] &&
            [t[@"createdAt"] doubleValue] + 300 > now && [entry[@"receipt"] isEqual:t[@"context"][@"snip"]]) {
            return @{@"png":entry[@"png"], @"bytes":entry[@"receipt"][@"bytes"]};
        }
    }
    return nil;
}

@interface CrabClipDraft : NSObject
@property(nonatomic,copy) NSDictionary *source;
// Each item may offer two representations. Only one is sent, and the
// picker is disabled when any attachment lacks that representation.
@property(nonatomic,strong) NSMutableArray<NSDictionary *> *items;
@property(nonatomic) BOOL asElements;
@property(nonatomic,strong) CrabSnip *snip;
@property(nonatomic) BOOL stale;
@property(nonatomic) BOOL noteEdited, recipientLost;
@property(nonatomic,copy) NSString *note;
@property(nonatomic,copy) NSDictionary *recipient;
@property(nonatomic,copy) NSString *composerNote;
@property(nonatomic) NSRect anchor;
@end

@implementation CrabClipDraft
- (instancetype)init {
    if ((self = [super init])) {
        _items = [NSMutableArray array];
        _note = @"";
    }
    return self;
}
- (NSArray *)contentsAsElements:(BOOL)asElements {
    if (!_items.count) return nil;
    NSMutableArray *contents = [NSMutableArray array];
    NSUInteger bytes = 0;
    for (NSDictionary *item in _items) {
        id part = item[asElements ? @"element" : @"text"];
        if (!part) return nil;
        NSString *text = asElements ? part[@"text"] : part;
        bytes += [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + (contents.count ? 2 : 0);
        if (bytes > 16000) return nil;
        [contents addObject:part];
    }
    return contents;
}
@end

static NSString *ElementPreview(NSDictionary *element) {
    NSString *label = element[@"label"];
    NSString *text = element[@"text"];
    NSDictionary *box = element[@"box"];
    return [NSString stringWithFormat:@"%@ · <%@> · %.0f × %.0f at %.0f, %.0f%@%@",
        element[@"role"], element[@"tag"], [box[@"width"] doubleValue], [box[@"height"] doubleValue],
        [box[@"x"] doubleValue], [box[@"y"] doubleValue],
        label.length ? [@"\nLabel: " stringByAppendingString:label] : @"",
        text.length ? [@"\n" stringByAppendingString:text] : @""];
}

static NSString *RequestSummary(NSDictionary *turn) {
    NSString *question = turn[@"question"] ?: @"";
    NSDictionary *context = turn[@"context"];
    BOOL elements = [context[@"scope"] isEqual:@"element"];
    if (![context[@"scope"] length]) return question;
    NSUInteger n = [context[elements ? @"elements" : @"highlights"] count];
    NSString *label = elements ? @"Page element" : @"Highlighted text";
    if (n > 1) label = [NSString stringWithFormat:@"%lu %@", (unsigned long)n, elements ? @"elements" : @"highlights"];
    if (context[@"snip"]) label = n ? [@"Snip and " stringByAppendingString:label.lowercaseString] : @"Snip";
    return question.length ? [NSString stringWithFormat:@"%@\n%@", label, question] : label;
}

static void ClipsChanged(NSString *tab) {
    CrabWindowController *ui = ControllerForTab(tab);
    if (ui && [ui->_activeTab isEqual:tab]) {
        ui->_chatContextSignature = nil;
        ui->_chatRaw = nil;
        RefreshChatPane(ui);
        RefreshChatContextStrip(ui);
    }
}

static void DiscardClips(NSString *tab) {
    if (!tab.length || !gClipDrafts[tab]) return;
    [gClipDrafts removeObjectForKey:tab];
    ClipsChanged(tab);
}

static BOOL EmptyClip(CrabClipDraft *draft) {
    return !draft.items.count && !draft.snip && !draft.note.length;
}

static NSButton *ShareIcon(NSString *symbol, NSString *label, id target, SEL action) {
    NSImage *icon = SymbolImage(symbol, label, 13, NSFontWeightMedium, NSColor.labelColor);
    NSButton *button = [NSButton buttonWithImage:icon target:target action:action];
    button.bordered = NO;
    button.toolTip = label;
    button.accessibilityLabel = label;
    return button;
}

static BOOL StaleSnip(CrabClipDraft *draft) {
    return draft.stale && draft.snip;
}

static NSView *ClipDraftRow(CrabWindowController *ui) {
    CrabClipDraft *draft = ui->_activeTab.length ? gClipDrafts[ui->_activeTab] : nil;
    if (!draft) return nil;
    NSDictionary *item = draft.items.firstObject;
    NSString *text = draft.asElements ? item[@"element"][@"text"] : item[@"text"];
    NSString *title = draft.items.count > 1 ?
        [NSString stringWithFormat:@"%lu %@", (unsigned long)draft.items.count, draft.asElements ? @"elements" : @"highlights"] :
        text.length ? SingleLineLabel(text, 80) : draft.items.count ? @"Page element" : @"Unsent note";
    if (draft.snip) title = draft.stale ? @"Page changed" :
        [NSString stringWithFormat:@"Snip · %@%@", draft.snip.dimensions, draft.items.count ? (draft.asElements ? @" + elements" : @" + text") : @""];
    else if (draft.stale) title = @"Page changed · Review note";
    NSButton *review = [NSButton buttonWithTitle:title target:ui action:@selector(reviewClips:)];
    if (draft.snip) {
        NSImage *thumbnail = draft.snip.preview.copy;
        CGFloat scale = MIN(86 / MAX(1, thumbnail.size.width), 48 / MAX(1, thumbnail.size.height));
        thumbnail.size = NSMakeSize(thumbnail.size.width * scale, thumbnail.size.height * scale);
        review.image = thumbnail;
        review.imageScaling = NSImageScaleProportionallyDown;
        review.bordered = NO;
        [review.heightAnchor constraintEqualToConstant:54].active = YES;
    } else review.image = SymbolImage(draft.asElements ? @"viewfinder" : @"text.quote", @"Review attachment", 12, NSFontWeightMedium, NSColor.controlAccentColor);
    review.imagePosition = NSImageLeading;
    review.imageHugsTitle = YES;
    review.alignment = NSTextAlignmentLeft;
    review.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    review.contentTintColor = NSColor.labelColor;
    review.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName:review.font, NSForegroundColorAttributeName:NSColor.labelColor
    }];
    if (!draft.snip) review.bezelStyle = NSBezelStyleInline;
    review.cell.lineBreakMode = NSLineBreakByTruncatingTail;
    review.enabled = !StaleSnip(draft);
    review.toolTip = StaleSnip(draft) ? @"Page changed. Retake or remove this snip." :
        [@"Review before sending: " stringByAppendingString:title];
    review.accessibilityLabel = review.toolTip;
    [review setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSButton *remove = ShareIcon(@"xmark.circle.fill", draft.items.count || draft.snip ? @"Remove attachments" : @"Remove unsent note", ui, @selector(removeClips:));
    review.cell.representedObject = remove.cell.representedObject = draft;
    NSMutableArray *controls = [NSMutableArray arrayWithObject:review];
    if (draft.snip && !draft.stale) {
        NSButton *retake = ShareIcon(@"camera.rotate", @"Retake snip", ui, @selector(retakeSnip:));
        retake.cell.representedObject = draft;
        retake.image = SymbolImage(@"camera.rotate", retake.toolTip, 16, NSFontWeightMedium, NSColor.labelColor);
        remove.image = SymbolImage(@"xmark.circle.fill", remove.toolTip, 16, NSFontWeightRegular, NSColor.secondaryLabelColor);
        [retake.widthAnchor constraintEqualToConstant:30].active = YES;
        [retake.heightAnchor constraintEqualToConstant:30].active = YES;
        [controls addObject:retake];
    }
    [controls addObject:remove];
    NSStackView *row = SetupRow(controls);
    row.spacing = 3;
    [remove.widthAnchor constraintEqualToConstant:30].active = YES;
    [remove.heightAnchor constraintEqualToConstant:draft.snip ? 30 : 26].active = YES;
    [row.heightAnchor constraintEqualToConstant:draft.snip ? 54 : 26].active = YES;
    return row;
}

static NSDictionary *PageSource(CrabWindowController *ui, WKWebView *web) {
    return @{@"tabId":ui->_activeTab, @"documentVersion":gTabDocumentVersions[ui->_activeTab] ?: @0,
             @"url":web.URL.absoluteString ?: @"", @"title":WebTitle(web, nil), @"selectedText":@""};
}

static CrabClipDraft *DraftForPage(NSDictionary *source) {
    NSString *tid = source[@"tabId"];
    CrabClipDraft *draft = gClipDrafts[tid];
    if (!draft || draft.stale || ![draft.source[@"documentVersion"] isEqual:source[@"documentVersion"]] ||
        ![draft.source[@"url"] isEqual:source[@"url"]]) {
        CrabClipDraft *previous = draft;
        draft = [CrabClipDraft new];
        if (previous.note.length) draft.note = previous.note;
        draft.composerNote = previous.composerNote;
        draft.noteEdited = previous.noteEdited;
        draft.source = source;
        gClipDrafts[tid] = draft;
    }
    return draft;
}

// Use a native popover so WebKit can't read the note or intercept a click on
// Send. The preview's text is the actual payload, including line breaks.
@interface CrabShareEditor : NSViewController <NSPopoverDelegate, NSTextFieldDelegate>
@property(nonatomic,weak) CrabWindowController *owner;
@property(nonatomic,weak) WKWebView *page;
@property(nonatomic,strong) CrabClipDraft *draft;
@property(nonatomic,copy) NSArray *attachments;
@property(nonatomic,copy) NSDictionary *revision, *reviewedAnswer, *fixedRecipient;
@property(nonatomic,copy) InteractionCheck sameTab;
@property(nonatomic,weak) NSWindow *host;
@property(nonatomic) NSUInteger intent;
@property(nonatomic) BOOL clip, clearChat, sending;
@property(nonatomic) BOOL enlarged;
@property(nonatomic) BOOL paused;
@property(nonatomic,copy) NSString *heading, *stateWarning;
@property(nonatomic,strong) NSTextField *scopeHint;
@property(nonatomic,strong) NSPopUpButton *recipientMenu;
@property(nonatomic,strong) NSButton *send, *connect;
@property(nonatomic,strong) NSTextField *note, *status;
@property(nonatomic,strong) NSScrollView *previewScroll;
@property(nonatomic,weak) NSPopover *popover;
- (void)refreshRecipient:(BOOL)changed;
- (void)present;
@end

static NSScrollView *ReadOnlyPreview(NSString *text, NSString *label, NSRect frame) {
    NSScrollView *scroll = [NSTextView scrollableTextView];
    scroll.frame = frame;
    scroll.borderType = NSNoBorder;
    scroll.drawsBackground = NO;
    scroll.autohidesScrollers = YES;
    scroll.hasVerticalScroller = YES;
    scroll.scrollerStyle = NSScrollerStyleOverlay;
    NSTextView *view = scroll.documentView;
    view.editable = NO;
    view.selectable = YES;
    view.richText = NO;
    view.drawsBackground = NO;
    view.font = [NSFont systemFontOfSize:12.5];
    view.textColor = NSColor.labelColor;
    view.textContainerInset = NSMakeSize(3, 4);
    view.accessibilityLabel = label;
    view.string = text;
    view.layoutManager.allowsNonContiguousLayout = YES;
    [view setSelectedRange:NSMakeRange(0, 0)];
    [view scrollRangeToVisible:NSMakeRange(0, 0)];
    return scroll;
}

@interface CrabShareBackground : NSView
@end
@implementation CrabShareBackground
- (void)drawRect:(NSRect)rect {
    [NSColor.windowBackgroundColor setFill];
    NSRectFill(rect);
}
@end

@implementation CrabShareEditor
- (BOOL)chosen {
    CrabWindowController *ui = _owner;
    NSWindow *panel = self.viewIfLoaded.window;
    // AppKit can leave the browser key until a popover field is edited.
    return ui && !ui->_retired && !ui->_window.miniaturized && !ui->_window.attachedSheet &&
        _host && _host == (_reviewedAnswer ? ui->_pageThreadPanel : ui->_window) && !_host.attachedSheet &&
        (!_reviewedAnswer || (_host.visible && [ui->_activeTab isEqual:ui->_pageThreadTabId])) &&
        _popover && ui->_pageConsent == _popover && _popover.contentViewController == self &&
        panel.visible && (ChosenWindow(panel) || ChosenWindow(_host));
}
// Only the originating composer may receive a review edit.
- (NSTextField *)questionSource {
    CrabWindowController *ui = _owner;
    if (!ui || _reviewedAnswer) return nil;
    if (_clip && (gClipDrafts[ui->_activeTab ?: @""] != _draft || gDraftQuestions[ui->_activeTab].length)) return nil;
    if (!_clip && !_clearChat && (![ui->_setupPanel.sourceTab isEqual:ui->_activeTab] ||
        ![ui->_setupPanel.chosen isEqual:_fixedRecipient[@"id"]])) return nil;
    NSTextField *field = (_clearChat || _clip) ? ui->_chatInput : ui->_setupPanel.question;
    return [_draft.composerNote isEqual:field.stringValue] &&
        ![(NSTextView *)field.currentEditor hasMarkedText] ? field : nil;
}
- (BOOL)current {
    CrabWindowController *ui = _owner;
    if (!ui || (_sameTab && !_sameTab()) || !CaptureCurrent(ui, _draft.source, _page, _intent)) return NO;
    if (_reviewedAnswer && ![_reviewedAnswer isEqual:LatestAnswer(PageSessionRecordForTab(ui->_activeTab)[@"turns"])]) return NO;
    if (_clip) return !_draft.stale && gClipDrafts[ui->_activeTab] == _draft;
    return _reviewedAnswer || [self questionSource];
}
- (void)showStatus:(NSString *)message {
    _status.stringValue = message;
    _status.toolTip = message;
    _status.textColor = NSColor.systemOrangeColor;
    if (![self chosen] || EditingText(self.view.window)) return;
    NSAccessibilityPostNotificationWithUserInfo(_status, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey:message, NSAccessibilityPriorityKey:@(NSAccessibilityPriorityMedium)});
}
- (void)refreshRecipient:(BOOL)changed {
    if (!_recipientMenu || _sending) return;
    BOOL paused = [gCooperation[@"agentsPaused"] boolValue];
    if (changed || paused != _paused) {
        _paused = paused;
        NSArray *rows = PersonRecipients();
        NSDictionary *chosen = _fixedRecipient ?: _draft.recipient;
        [_recipientMenu removeAllItems];
        [_recipientMenu addItemWithTitle:paused ? @"Agents paused" : @"Choose agent…"];
        NSInteger selected = 0;
        for (NSDictionary *row in rows) {
            NSString *line = [NSString stringWithFormat:@"%@ · %@", AgentName(row), row[@"id"]];
            [_recipientMenu addItemWithTitle:line];
            _recipientMenu.lastItem.representedObject = row;
            _recipientMenu.lastItem.toolTip = line;
            if ([row isEqual:chosen]) selected = _recipientMenu.numberOfItems - 1;
        }
        [_recipientMenu selectItemAtIndex:selected];
        if (chosen && !selected && !_fixedRecipient) {
            _draft.recipient = nil;
            _draft.recipientLost = YES;
            if (_clearChat && [self current] && [ActiveBrowserPage(_owner).draftRecipient isEqual:chosen])
                ActiveBrowserPage(_owner).draftRecipient = nil;
        }
        _connect.hidden = paused || _fixedRecipient || rows.count > 0;
        _recipientMenu.hidden = !_connect.hidden;
    }
    BOOL valid = [self current];
    BOOL content = _clip ? _draft.items.count > 0 || _draft.snip != nil :
        (_clearChat && _attachments.count) || [_note.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
    BOOL tooLong = [_note.stringValue lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 8000;
    BOOL selected = !paused && [_recipientMenu.selectedItem.representedObject isEqual:_fixedRecipient ?: _draft.recipient];
    _recipientMenu.enabled = valid && !_fixedRecipient && _recipientMenu.numberOfItems > 1;
    _connect.enabled = valid;
    _send.enabled = valid && content && !tooLong && selected;
    NSString *recipient = selected ? _recipientMenu.selectedItem.title : nil;
    _recipientMenu.toolTip = recipient ?: (paused ? @"Choose Resume Agents in the Agent menu." : @"Choose who receives this request.");
    NSString *action = selected ? [NSString stringWithFormat:@"Send %@ to %@", _clip ? @"attachments" : @"request", recipient] :
        paused ? @"Resume agents before sending" : _fixedRecipient ? @"Agent disconnected" : @"Choose an agent before sending";
    _send.accessibilityLabel = action;
    _send.toolTip = _send.enabled ? [action stringByAppendingString:@" (⌘Return)"] : action;
    NSString *warning = nil;
    if (!valid) warning = _reviewedAnswer ? @"Page or reply changed" : _clip ? @"Page changed" : @"Page or question changed";
    else if (paused) warning = @"Agents paused";
    else if (tooLong) warning = @"Note is too long";
    else if (_fixedRecipient && !selected) warning = @"Agent disconnected";
    else if (!_connect.hidden) warning = _draft.recipientLost ? @"Agent disconnected" : @"No agent connected";
    else if (_draft.recipientLost) warning = @"Choose an agent again";
    if (warning) {
        if (![_status.stringValue isEqual:warning]) [self showStatus:warning];
    } else if ([_status.stringValue isEqual:_stateWarning]) {
        _status.stringValue = _heading;
        _status.textColor = NSColor.labelColor;
        _status.toolTip = nil;
    }
    _stateWarning = warning;
    if (_clip) {
        CrabWindowController *ui = _owner;
        BOOL separate = ui && ui->_chatInput.stringValue.length &&
            (gDraftQuestions[_draft.source[@"tabId"]].length || ![_draft.composerNote isEqual:ui->_chatInput.stringValue]);
        _scopeHint.stringValue = !valid ? (_draft.snip ? @"Close and retake the snip. Your note stays here." :
            @"Close and select again. Your note stays here.") :
            paused ? @"Use Agent → Resume Agents, then choose an agent." :
            separate ? @"Your chat draft and attached pages stay separate." :
            @"Sends the preview, note and site address only.";
    }
}
- (void)choose:(id)sender {
    if (sender != _recipientMenu || _fixedRecipient || _sending) return;
    if (![self chosen] || ![self current] || _paused) { [self refreshRecipient:YES]; return; }
    _draft.recipient = _recipientMenu.selectedItem.representedObject;
    _draft.recipientLost = NO;
    if (_clearChat) ActiveBrowserPage(_owner).draftRecipient = _draft.recipient;
    [self refreshRecipient:NO];
}
- (void)connectAgent:(id)sender {
    if (![self chosen] || ![self current] || ComposingText(self.view.window)) return;
    [_popover close];
    [_owner showSetup:nil];
}
- (void)cancelOperation:(id)sender {
    if (![self chosen] || ComposingText(self.view.window)) return;
    [_popover close];
}
- (void)popoverDidClose:(NSNotification *)note {
    CrabWindowController *ui = _owner;
    _sameTab = nil;
    if (ui && ui->_pageConsent == note.object) {
        ui->_pageConsent = nil;
        NSString *tab = _draft.source[@"tabId"];
        if (_clip && gClipDrafts[tab] == _draft && EmptyClip(_draft)) DiscardClips(tab);
    }
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (control != _note || editor != _note.currentEditor || editor.hasMarkedText ||
        (command != @selector(insertNewline:) && command != @selector(insertLineBreak:))) return NO;
    [editor insertNewlineIgnoringFieldEditor:nil];
    return YES;
}
- (void)controlTextDidChange:(NSNotification *)notification {
    CrabWindowController *ui = _owner;
    if (notification.object != _note || !ui || !_popover || ui->_pageConsent != _popover) return;
    if (_clip && !_draft.composerNote && ![_draft.note isEqual:_note.stringValue]) _draft.noteEdited = YES;
    _draft.note = _note.stringValue;
    FitDraftEditor(_note,76,nil);
    // A first question has one composer. Keep committed edits there if
    // the transient review closes, without replacing a newer draft or
    // turning this question into a reply to a newly arrived prompt.
    if (!_sending && _sameTab && _sameTab() && [self chosen] &&
        ![(NSTextView *)_note.currentEditor hasMarkedText]) {
        NSTextField *source = [self questionSource];
        if (source) {
            source.stringValue = _draft.composerNote = _draft.note;
            if (_clearChat || _clip) RecordChatEdit(ui,nil);
        }
    }
    [self refreshRecipient:NO];
}
- (BOOL)canEditPreview:(NSControl *)control {
    return _clip && !_sending && [self chosen] && [self current] && [control isDescendantOf:self.view] &&
        !ComposingText(self.view.window);
}
- (void)changeFormat:(NSSegmentedControl *)control {
    if (![self canEditPreview:control] || ![_draft contentsAsElements:control.selectedSegment==1]) {
        control.selectedSegment = _draft.asElements ? 1 : 0;
        return;
    }
    _draft.asElements = control.selectedSegment==1;
    ClipsChanged(_draft.source[@"tabId"]);
    [self updatePreviews];
}
- (void)remove:(NSButton *)sender {
    if (![self canEditPreview:sender] || sender.tag < 0 || (NSUInteger)sender.tag >= _draft.items.count) return;
    [_draft.items removeObjectAtIndex:(NSUInteger)sender.tag];
    ClipsChanged(_draft.source[@"tabId"]);
    if (EmptyClip(_draft)) { [self cancelOperation:nil]; return; }
    [self updatePreviews];
}
- (void)toggleSnip:(id)sender {
    if (![self canEditPreview:sender]) return;
    _enlarged = !_enlarged;
    [self updatePreviews];
}
- (void)retake:(id)sender {
    if (![self canEditPreview:sender]) return;
    [_popover close];
    [_owner snip:nil];
}
- (void)removeSnip:(id)sender {
    if (![self canEditPreview:sender]) return;
    _draft.snip = nil;
    ClipsChanged(_draft.source[@"tabId"]);
    if (EmptyClip(_draft)) { [self cancelOperation:nil]; return; }
    [self updatePreviews];
}
- (void)submit:(id)sender {
    if (_sending || ![self chosen] || [(NSTextView *)_note.currentEditor hasMarkedText]) return;
    CrabWindowController *ui = _owner;
    NSDictionary *chosen = _recipientMenu.selectedItem.representedObject;
    NSString *sid = chosen[@"id"];
    RefreshCooperation();
    if (![self current]) { [self refreshRecipient:NO]; return; }
    NSDictionary *recipient = PersonRecipient(sid);
    if (![chosen isEqual:recipient] || ![chosen isEqual:_fixedRecipient ?: _draft.recipient]) {
        [self refreshRecipient:YES];
        return;
    }
    NSString *question = [_note.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([question lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 8000) { [self showStatus:@"Note is too long"]; return; }
    BOOL private = ActiveProfileIncognito(ui);
    NSString *tab = ui->_activeTab;
    NSMutableDictionary *ctx = [_draft.source mutableCopy];
    if (_clip) {
        NSArray *contents = [_draft contentsAsElements:_draft.asElements];
        if (!contents.count && !_draft.snip) { [self showStatus:@"Attach a selection"]; return; }
        ctx[@"url"] = WebOrigin(_page.URL);
        if (_draft.snip) {
            if (gSentSnips.count >= 24) { [self showStatus:@"Too many open snips"]; return; }
            ctx[@"snip"] = _draft.snip.receipt;
        }
        if (!contents.count) {
            ctx[@"scope"] = @"snip";
            ctx[@"title"] = @"Snip";
            ctx[@"text"] = @"";
        } else if (_draft.asElements) {
            ctx[@"scope"] = @"element";
            ctx[@"title"] = @"Page element";
            ctx[@"elements"] = contents;
            ctx[@"text"] = [[contents valueForKey:@"text"] componentsJoinedByString:@"\n\n"];
        } else {
            ctx[@"scope"] = @"selection";
            ctx[@"title"] = @"Selected text";
            ctx[@"highlights"] = contents;
            ctx[@"text"] = ctx[@"selectedText"] = [contents componentsJoinedByString:@"\n\n"];
        }
    } else {
        if (!question.length && !(_clearChat && _attachments.count)) return;
        if (![ctx[@"scope"] length] && ![_attachments isEqual:SendableContexts([@"ps_" stringByAppendingString:tab], private)]) {
            [self showStatus:@"Attachments changed"];
            return;
        }
    }
    _sending = YES;
    _send.enabled = NO;
    [self showStatus:@"Sending…"];
    NSNumber *now = @(NSDate.date.timeIntervalSince1970);
    NSString *tid = [(private ? @"pt_private_" : @"pt_") stringByAppendingString:NSUUID.UUID.UUIDString];
    NSMutableDictionary *turn = [@{@"id":tid, @"context":ctx, @"question":question, @"recipientSessionID":sid,
        @"recipientName":AgentName(recipient), @"sharedContexts":_clip ? @[] : (_attachments ?: @[]), @"state":@"pending",
        @"answerMode":@"full_answer", @"createdAt":now, @"updatedAt":now, @"answer":@"", @"sourceQuotes":@[]} mutableCopy];
    if (_revision) [turn addEntriesFromDictionary:_revision];
    if (!EnqueueTurn(ui, turn, private, _reviewedAnswer)) {
        _sending = NO;
        [self refreshRecipient:NO];
        [self showStatus:@"Couldn’t save. Retry."];
        return;
    }
    if (_draft.snip) {
        gSentSnips[tid] = @{@"recipient":sid, @"page":[@"ps_" stringByAppendingString:tab],
                            @"expires":@(now.doubleValue + 300),
                            @"png":_draft.snip.png, @"receipt":_draft.snip.receipt};
    }
    if (_clip) DiscardClips(tab);
    BOOL sentComposer = _clip && [_draft.note isEqual:_note.stringValue] &&
        [[_draft.composerNote stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] isEqual:question];
    if ((_clearChat || sentComposer) && !gDraftQuestions[tab].length && [ui->_activeTab isEqual:tab] &&
        [_draft.composerNote isEqual:ui->_chatInput.stringValue] &&
        ![(NSTextView *)ui->_chatInput.currentEditor hasMarkedText]) ClearSentDraft(ui, tab);
    if (_fixedRecipient) [self questionSource].stringValue = @"";
    [_popover close];
    PageRequestsChanged();
}
// Resize just the previews. Replacing the popover's root would detach
// the note field from its editor and reset the recipient and selection.
- (void)updatePreviews {
    const CGFloat inset = 12, line = NSWidth(self.view.bounds) - 2 * inset;
    NSDictionary *ctx = _draft.source;
    NSMutableArray<NSView *> *previews = [NSMutableArray array];
    if (_clip && _draft.snip) {
        CGFloat height = _enlarged ? 200 : 75;
        NSView *block = [[NSView alloc] initWithFrame:NSMakeRect(0,0,line,height+22)];
        NSButton *image = [NSButton buttonWithImage:_draft.snip.preview target:self action:@selector(toggleSnip:)];
        image.imageScaling = NSImageScaleProportionallyUpOrDown;
        image.bordered = NO;
        image.frame = NSMakeRect(0,22,line,height);
        image.toolTip = _enlarged ? @"Shrink image" : @"Enlarge image";
        image.accessibilityLabel = image.toolTip;
        [block addSubview:image];
        NSTextField *size = [NSTextField labelWithString:[@"Snip · " stringByAppendingString:_draft.snip.dimensions]];
        size.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
        size.frame = NSMakeRect(0,1,190,17);
        [block addSubview:size];
        NSButton *retake = [NSButton buttonWithTitle:@"Retake" target:self action:@selector(retake:)];
        retake.controlSize = NSControlSizeSmall;
        retake.frame = NSMakeRect(line-100,-1,72,24);
        [block addSubview:retake];
        NSButton *remove = ShareIcon(@"xmark.circle.fill", @"Remove snip", self, @selector(removeSnip:));
        remove.frame = NSMakeRect(line-24,-1,24,24);
        [block addSubview:remove];
        [previews addObject:block];
    }
    if (_clip && _draft.items.count) {
        NSSegmentedControl *format = [NSSegmentedControl segmentedControlWithLabels:@[@"Send as Text", @"Send as Element"]
            trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(changeFormat:)];
        format.frame = NSMakeRect(0,0,line,26);
        format.segmentStyle = NSSegmentStyleRounded;
        format.selectedSegment = _draft.asElements ? 1 : 0;
        format.accessibilityLabel = @"Attachment format";
        [format setEnabled:[_draft contentsAsElements:NO] != nil forSegment:0];
        [format setEnabled:[_draft contentsAsElements:YES] != nil forSegment:1];
        [format setToolTip:@"Only the highlighted words" forSegment:0];
        [format setToolTip:@"The item's role, label, visible text and bounds" forSegment:1];
        [previews addObject:format];
        for (NSUInteger i=0; i<_draft.items.count; i++) {
            NSDictionary *item = _draft.items[i];
            BOOL asElement = _draft.asElements;
            NSString *quote = asElement ? ElementPreview(item[@"element"]) : item[@"text"];
            CGFloat h = asElement && [item[@"element"][@"label"] length] ? 62 : 46;
            NSView *block = [[NSView alloc] initWithFrame:NSMakeRect(0,0,line,h)];
            block.wantsLayer = YES;
            block.layer.cornerRadius = 7;
            block.layer.backgroundColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.10].CGColor;
            NSString *kind = asElement ? @"Element" : @"Highlight";
            NSImageView *gutter = [NSImageView imageViewWithImage:SymbolImage(asElement ? @"viewfinder" : @"text.quote", kind, 13, NSFontWeightSemibold, NSColor.controlAccentColor)];
            gutter.frame = NSMakeRect(6,h-23,18,17);
            [block addSubview:gutter];
            NSString *label = [NSString stringWithFormat:@"%@ %lu", kind, (unsigned long)i+1];
            [block addSubview:ReadOnlyPreview(quote, label, NSMakeRect(22,2,line-47,h-4))];
            NSButton *remove = ShareIcon(@"xmark.circle.fill", [@"Remove " stringByAppendingString:label.lowercaseString], self, @selector(remove:));
            remove.frame = NSMakeRect(line-26,h/2-12,24,24);
            remove.tag = i;
            [block addSubview:remove];
            [previews addObject:block];
        }
    } else if (_clip && !_draft.snip) {
        NSTextField *hint = [NSTextField wrappingLabelWithString:@"Add a highlight, element or snip to send this note. Click outside to keep it here."];
        hint.font = [NSFont systemFontOfSize:12];
        hint.textColor = NSColor.secondaryLabelColor;
        hint.frame = NSMakeRect(0,0,line,36);
        [previews addObject:hint];
    } else if (!_clip) {
        NSMutableString *text = [NSMutableString string];
        if (_revision[@"targetQuote"]) [text appendFormat:@"Replace “%@”\n\n", _revision[@"targetQuote"]];
        [text appendFormat:@"%@\n%@\n\n%@", ctx[@"title"], ctx[@"url"], ctx[@"text"]];
        for (NSDictionary *element in ctx[@"elements"]) [text appendFormat:@"\n\n%@", ElementPreview(element)];
        for (NSDictionary *source in _attachments) {
            [text appendFormat:@"\n\nAttached page\n%@\n%@\n\n%@", source[@"title"], source[@"url"], source[@"text"]];
        }
        [previews addObject:ReadOnlyPreview(text, @"Question and exact excerpts to send", NSMakeRect(0,0,line,104))];
    }
    // Scroll only the attachment stack. The note and recipient controls
    // stay mounted, including when a Snip is enlarged alongside four clips.
    CGFloat content = 0;
    for (NSView *preview in previews) content += NSHeight(preview.frame) + 5;
    CGFloat bottom = NSMaxY(_note.frame) + 8;
    if (_scopeHint) {
        [_scopeHint setFrameOrigin:NSMakePoint(inset,bottom+5)];
        bottom += NSHeight(_scopeHint.frame) + 5;
    }
    CGFloat visible = MIN(content,440 - bottom - 33);
    NSResponder *focus = self.view.window.firstResponder;
    BOOL restore = [focus isKindOfClass:NSView.class] && _previewScroll && [(NSView *)focus isDescendantOf:_previewScroll];
    CGFloat fromTop = _previewScroll ? NSHeight(_previewScroll.documentView.bounds) - NSMaxY(_previewScroll.documentVisibleRect) : 0;
    [_previewScroll removeFromSuperview];
    NSSize size = NSMakeSize(line + 2 * inset,bottom + visible + 33);
    [self.view setFrameSize:size];
    self.preferredContentSize = size;
    _popover.contentSize = size;
    _previewScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(inset,bottom,line,visible)];
    _previewScroll.drawsBackground = NO;
    _previewScroll.scrollerStyle = NSScrollerStyleOverlay;
    _previewScroll.hasVerticalScroller = content > visible;
    NSView *stack = [[NSView alloc] initWithFrame:NSMakeRect(0,0,line,content)];
    CGFloat y = content;
    for (NSView *preview in previews) {
        y -= NSHeight(preview.frame);
        [preview setFrameOrigin:NSMakePoint(0,y)];
        [stack addSubview:preview];
        y -= 5;
    }
    _previewScroll.documentView = stack;
    [self.view addSubview:_previewScroll];
    [stack scrollPoint:NSMakePoint(0,MAX(0,content - visible - fromTop))];
    if (restore && [self chosen]) [self.view.window makeFirstResponder:_note];
    [self refreshRecipient:_recipientMenu.numberOfItems == 0];
}
- (void)build {
    const CGFloat width = 336, inset = 12, line = width - 2 * inset, height = 120;
    BOOL private = ActiveProfileIncognito(_owner);
    NSDictionary *ctx = _draft.source;
    NSView *view = [[CrabShareBackground alloc] initWithFrame:NSMakeRect(0, 0, width, height)];
    NSString *site = _clip ? WebOrigin(_page.URL) : HostLabel(ctx[@"url"]);
    NSString *label = _clip ? @"Share with Agent" : _revision ? @"Revise selection" : _reviewedAnswer ? @"Follow up" :
        _attachments.count ? @"Review pages" : @"Page excerpt";
    _heading = private ? @"Private · In memory" : label;
    _status = [NSTextField labelWithString:_heading];
    if (_clip) {
        _scopeHint = [NSTextField labelWithString:@""];
        _scopeHint.font = [NSFont systemFontOfSize:11];
        _scopeHint.textColor = NSColor.secondaryLabelColor;
        _scopeHint.frame = NSMakeRect(0,0,line,17);
        [view addSubview:_scopeHint];
    }
    _status.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    _status.frame = NSMakeRect(inset,height-27,152,18);
    _status.autoresizingMask = NSViewMinYMargin;
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    [view addSubview:_status];
    NSTextField *origin = [NSTextField labelWithString:site.length ? site : @"This page"];
    origin.font = [NSFont systemFontOfSize:11];
    origin.textColor = NSColor.secondaryLabelColor;
    origin.lineBreakMode = NSLineBreakByTruncatingMiddle;
    origin.alignment = NSTextAlignmentRight;
    origin.toolTip = private ? @"The agent may retain what you send." : @"The recipient can reply for five minutes. No live tab access.";
    origin.frame = NSMakeRect(166, height-27, width-166-inset, 18);
    origin.autoresizingMask = NSViewMinYMargin;
    [view addSubview:origin];
    _note = [NSTextField textFieldWithString:_draft.note ?: @""];
    _note.placeholderString = _clip ? @"Add a note (optional)" : _revision ? @"What should change in this passage?" :
        _reviewedAnswer ? @"Ask a follow-up question" : @"Your question";
    _note.accessibilityLabel = _clip ? @"Note for the agent" : _note.placeholderString;
    _note.delegate = self;
    _note.cell.wraps = YES;
    _note.cell.scrollable = NO;
    _note.frame = NSMakeRect(inset,49,line,76);
    [view addSubview:_note];
    _recipientMenu = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(inset-3, 10, 165, 28) pullsDown:NO];
    _recipientMenu.accessibilityLabel = _clip ? @"Send attachments to" : @"Recipient for this page request";
    _recipientMenu.cell.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _recipientMenu.target = self;
    _recipientMenu.action = @selector(choose:);
    [view addSubview:_recipientMenu];
    _connect = [NSButton buttonWithTitle:@"Connect an Agent…" target:self action:@selector(connectAgent:)];
    _connect.frame = _recipientMenu.frame;
    [view addSubview:_connect];
    NSButton *cancel = [NSButton buttonWithTitle:_reviewedAnswer ? @"Cancel" : @"Close" target:self action:@selector(cancelOperation:)];
    cancel.bordered = NO;
    cancel.keyEquivalent = @"\e";
    cancel.frame = NSMakeRect(174,10,57,29);
    cancel.font = [NSFont systemFontOfSize:12];
    [view addSubview:cancel];
    _send = [NSButton buttonWithTitle:_clip ? @"Send" : @"Send Request" target:self action:@selector(submit:)];
    _send.keyEquivalent = @"\r";
    _send.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    _send.controlSize = NSControlSizeRegular;
    _send.toolTip = @"Send to the selected agent (⌘Return)";
    _send.bezelColor = NSColor.controlAccentColor;
    _send.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    if (_clip) {
        _send.image = [NSImage imageWithSystemSymbolName:@"paperplane.fill" accessibilityDescription:nil];
        _send.imagePosition = NSImageLeading;
        _send.accessibilityLabel = @"Send to agent";
    } else {
        [_recipientMenu setFrameSize:NSMakeSize(144,28)];
        [cancel setFrameOrigin:NSMakePoint(152,10)];
    }
    _send.frame = _clip ? NSMakeRect(233,8,96,32) : NSMakeRect(208,8,123,32);
    [view addSubview:_send];
    self.view = view;
    [self updatePreviews];
}
- (void)present {
    CrabWindowController *ui = _owner;
    if (!ui || ui->_retired || ui->_pageConsent || ui->_window.attachedSheet || ui->_window.miniaturized ||
        ui->_markup || ui->_chooser || ![self current]) return;
    _host = _reviewedAnswer ? ui->_pageThreadPanel : ui->_window;
    if (!ChosenWindow(_host)) return;
    NSView *anchor = _reviewedAnswer ? (_revision ? ui->_reviseButton : ui->_followUpButton) : (NSView *)_page;
    if (anchor.window != _host) return;
    _sameTab = TrackTab(ui);
    NSPopover *pop = [NSPopover new];
    _popover = pop;
    pop.behavior = NSPopoverBehaviorTransient;
    pop.animates = NO;
    pop.delegate = self;
    [self build];
    pop.contentViewController = self;
    ui->_pageConsent = pop;
    NSRect region = _reviewedAnswer ? anchor.bounds : _draft.anchor;
    if (NSIsEmptyRect(region)) {
        if (!ui->_chatPane.hidden && !ui->_chatInput.hidden) {
            anchor = ui->_chatInput;
            region = anchor.bounds;
        } else region = NSMakeRect(NSMidX(anchor.bounds), NSMidY(anchor.bounds), 1, 1);
    }
    [pop showRelativeToRect:region ofView:anchor preferredEdge:NSRectEdgeMaxY];
    [self.view.window makeFirstResponder:_clip ? (NSView *)_note : _recipientMenu.enabled ? (NSView *)_recipientMenu : _note];
    FitDraftEditor(_note,76,nil);
}
@end

// A review may still own the field editor when the page changes. Keep its
// note editable, but retire the previous excerpts and recipient immediately.
static void PageClipsChanged(NSString *tab) {
    CrabWindowController *ui = ControllerForTab(tab);
    if (ui && [ui->_activeTab isEqual:tab]) StopMarkup(ui);
    CrabClipDraft *draft = gClipDrafts[tab];
    if (!draft) return;
    draft.stale = YES;
    [draft.items removeAllObjects];
    draft.recipient = nil;
    CrabShareEditor *review = ui ? (id)ui->_pageConsent.contentViewController : nil;
    if (review.draft == draft) [review refreshRecipient:YES];
    else if (EmptyClip(draft)) { DiscardClips(tab); return; }
    ClipsChanged(tab);
}

static BOOL ReviewClips(CrabWindowController *ui) {
    NSString *tab = ui->_activeTab;
    CrabClipDraft *draft = tab.length ? gClipDrafts[tab] : nil;
    if (!draft) return NO;
    if (!BrowserWindowReady(ui) || ComposingText(ui->_window)) return YES;
    WKWebView *page = gViews[tab];
    if (!page || page.loading) { PanelNotice(ui->_window, @"Wait for the page to load before reviewing attachments."); return YES; }
    if (StaleSnip(draft)) { [ui snip:nil]; return YES; }
    if (draft.stale) {
        draft = DraftForPage(PageSource(ui,page));
        ClipsChanged(tab);
    }
    CrabShareEditor *editor = [CrabShareEditor new];
    editor.owner = ui;
    editor.page = gViews[tab];
    editor.draft = draft;
    editor.clip = YES;
    editor.intent = ++ui->_captureIntent;
    if (![editor current]) { PageClipsChanged(tab); return YES; }
    // Every entry point uses the same page draft. A pre-existing answer
    // and an independently edited attachment note belong to other editors.
    NSString *raw = ui->_chatInput.stringValue;
    if (gDraftQuestions[tab].length) draft.composerNote = nil;
    else if (draft.composerNote || (!draft.noteEdited && !draft.note.length && (raw.length || draft.snip)))
        draft.note = draft.composerNote = raw;
    [editor present];
    return YES;
}

static CrabShareEditor *PageRequestEditor(CrabWindowController *ui, NSDictionary *ctx, WKWebView *web, NSUInteger intent) {
    CrabShareEditor *editor = [CrabShareEditor new];
    editor.owner = ui;
    editor.page = web;
    editor.intent = intent;
    editor.draft = [CrabClipDraft new];
    editor.draft.source = ctx;
    editor.attachments = [ctx[@"scope"] length] ? @[] : SendableContexts([@"ps_" stringByAppendingString:ctx[@"tabId"]], ActiveProfileIncognito(ui));
    return editor;
}

// The menu retains this one read. The page can change while its menu is
// being tracked, so never hit-test again when Share with Agent is clicked.
@interface CrabPointRead : NSObject
@property(nonatomic,copy) NSDictionary *source, *result;
@property(nonatomic,copy) NSURL *destination;
@property(nonatomic,copy) void (^ready)(NSDictionary *);
@property(nonatomic) BOOL finished;
@property(nonatomic) NSTimeInterval clicked;
@end
@implementation CrabPointRead
@end

static CrabPointRead *ReadPoint(CrabWindowController *ui, WKWebView *web, NSDictionary *point) {
    CrabPointRead *read = [CrabPointRead new];
    read.source = PageSource(ui, web);
    [web callAsyncJavaScript:gSharePoint arguments:@{@"point":point} inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld
        completionHandler:^(id result, NSError *error) {
            if (!error && [result isKindOfClass:NSDictionary.class]) {
                if ([point[@"menu"] boolValue]) {
                    read.result = result[@"review"];
                    NSURL *url = [NSURL URLWithString:ConversationString(result,@"destination")];
                    if (WebOrigin(url).length && !url.user && !url.password) read.destination = url;
                } else read.result = result;
            }
            read.finished = YES;
            if (read.ready) read.ready(read.result);
            read.ready = nil;
        }];
    return read;
}

@implementation CrabWebView
// WebKit may automatically select a word on right-click. Read first so an
// explicit highlight defaults to Text and a plain right-click to Element.
// willOpenMenu receives a KitDefined event at the menu origin.
- (void)rememberClick:(NSEvent *)event {
    self.contextRead = nil;
    CrabWindowController *ui = ControllerForTab(_tabID);
    if (!ui || self != gViews[_tabID] || ![_tabID isEqual:ui->_activeTab] ||
        self.loading || !gSharePoint.length || NSIsEmptyRect(self.bounds)) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!self.isFlipped) p.y = NSHeight(self.bounds)-p.y;
    self.contextRead = ReadPoint(ui, self, @{@"x":@(p.x/NSWidth(self.bounds)), @"y":@(p.y/NSHeight(self.bounds)), @"menu":@YES});
    self.contextRead.clicked = event.timestamp;
}
- (void)rightMouseDown:(NSEvent *)event {
    [self rememberClick:event];
    [super rightMouseDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    if (event.modifierFlags & NSEventModifierFlagControl) [self rememberClick:event];
    else self.contextRead = nil;
    [super mouseDown:event];
}
- (void)openLink:(NSMenuItem *)item {
    CrabPointRead *read = item.representedObject;
    CrabWindowController *ui = ControllerForTab(_tabID);
    if (!BrowserWindowReady(ui)) return;
    BOOL window = item.tag==1;
    NSUInteger intent = ++ui->_captureIntent;
    InteractionCheck current = TrackInteraction(ui, ui->_window, nil);
    __weak CrabPointRead *weakRead = read;
    void (^open)(NSDictionary *) = ^(NSDictionary *result) {
        (void)result;
        if (!current() || !BrowserWindowReady(ui)) return;
        CrabPointRead *click = weakRead;
        if (!CaptureCurrent(ui,click.source,self,intent)) return;
        if (!click.destination) { PanelNotice(ui->_window, @"This link can’t be opened."); return; }
        RequestLink(self,click.destination,window ? @"menu_window" : @"menu_tab",@"GET",nil);
    };
    if (read.finished) open(read.result);
    else read.ready = open;
}
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event {
    [super willOpenMenu:menu withEvent:event];
    CrabPointRead *read = self.contextRead;
    self.contextRead = nil;
    CrabWindowController *ui = ControllerForTab(_tabID);
    if (!ui || self != gViews[_tabID] || ![_tabID isEqual:ui->_activeTab] || self.loading || !gSharePoint.length) return;
    NSMenuItem *newWindow = nil;
    for (NSMenuItem *item in menu.itemArray) {
        if ([item.identifier isEqual:@"WKMenuItemIdentifierPaste"] || item.action == @selector(paste:)) return;
        if ([item.identifier isEqual:@"WKMenuItemIdentifierOpenLinkInNewWindow"]) newWindow = item;
    }
    if (!read || NSProcessInfo.processInfo.systemUptime-read.clicked > 3) read = ReadPoint(ui, self, @{});
    NSInteger index = 0;
    if (!read.finished || read.result) {
        NSMenuItem *share = [menu insertItemWithTitle:@"Share with Agent" action:@selector(shareSelection:) keyEquivalent:@"" atIndex:index++];
        share.target = ui;
        share.representedObject = read;
        share.image = [NSImage imageWithSystemSymbolName:@"text.quote" accessibilityDescription:nil];
    }
    // WebKit can build its menu before the isolated hit test finishes.
    // In that case wait for the original, tab-bound read on activation.
    BOOL canOpen = read.destination || (newWindow && !read.finished && read.clicked>0);
    if (newWindow) {
        NSInteger position = [menu indexOfItem:newWindow];
        [menu removeItem:newWindow];
        if (canOpen && !ActiveProfileIncognito(ui)) {
            NSMenuItem *window = [menu insertItemWithTitle:newWindow.title action:@selector(openLink:) keyEquivalent:@"" atIndex:position];
            window.tag = 1;
            window.target = self;
            window.representedObject = read;
        }
    }
    if (canOpen) {
        NSMenuItem *link = [menu insertItemWithTitle:@"Open Link in New Tab" action:@selector(openLink:) keyEquivalent:@"" atIndex:index++];
        link.target = self;
        link.representedObject = read;
        link.toolTip = read.destination.absoluteString;
        link.image = [NSImage imageWithSystemSymbolName:@"plus.square" accessibilityDescription:nil];
    }
    if (WebOrigin(self.URL).length) {
        NSMenuItem *snip = [menu insertItemWithTitle:@"Snip" action:@selector(snip:) keyEquivalent:@"" atIndex:index++];
        snip.image = SnipClaw();
        snip.target = ui;
    }
    if (index && menu.numberOfItems > index) [menu insertItem:NSMenuItem.separatorItem atIndex:index];
    if (WebOrigin(self.URL).length && !canOpen && ![read.result[@"text"] length]) {
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItemWithTitle:@"Bookmark This Page" action:@selector(toggleBookmark:) keyEquivalent:@""].target = ui;
        [menu addItemWithTitle:@"Find…" action:@selector(showFind:) keyEquivalent:@""].target = ui;
        [menu addItemWithTitle:@"Print…" action:@selector(printPage:) keyEquivalent:@""].target = ui;
    }
}
@end

static void ShareSelection(CrabWindowController *ui, id sender) {
    if (!BrowserWindowReady(ui)) return;
    WKWebView *web = ui->_activeTab.length ? gViews[ui->_activeTab] : nil;
    if (TransientAddress(web.URL.absoluteString)) { PanelNotice(ui->_window, @"Finish signing in before sharing this page."); return; }
    if (!web || web.loading || !gSharePoint.length) { PanelNotice(ui->_window, @"Wait for the page to load before sharing."); return; }
    CrabPointRead *read = [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : nil;
    if (!read) read = ReadPoint(ui, web, @{});
    NSDictionary *source = read.source;
    NSUInteger intent = ++ui->_captureIntent;
    InteractionCheck current = TrackInteraction(ui, ui->_window, nil);
    void (^review)(NSDictionary *) = ^(NSDictionary *value) {
        if (!current() || !BrowserWindowReady(ui) || !CaptureCurrent(ui, source, web, intent)) return;
        if (StaleSnip(gClipDrafts[ui->_activeTab])) {
            PanelNotice(ui->_window, @"The attached snip is from a previous page. Remove it or retake it before sharing.");
            return;
        }
        NSString *quote = ConversationString(value, @"text");
        NSMutableDictionary *item = [NSMutableDictionary dictionary];
        if (quote.length) item[@"text"] = quote;
        if ([value[@"element"] isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *element = [value[@"element"] mutableCopy];
            element[@"handle"] = [@"clip_" stringByAppendingString:NSUUID.UUID.UUIDString];
            item[@"element"] = element;
        }
        if (!item.count) {
            PanelNotice(ui->_window, @"Highlight text or choose a page element outside a form field to share it.");
            return;
        }
        CrabClipDraft *draft = DraftForPage(source);
        if (!draft.items.count) draft.asElements = !quote.length;
        BOOL duplicate = NO;
        for (NSDictionary *other in draft.items) {
            if (quote.length && !draft.asElements && [other[@"text"] isEqual:quote]) duplicate = YES;
            if (draft.asElements && [other[@"element"][@"box"] isEqual:item[@"element"][@"box"]] &&
                [other[@"element"][@"text"] isEqual:item[@"element"][@"text"]]) duplicate = YES;
        }
        if (!duplicate) {
            [draft.items addObject:item];
            if (draft.items.count > 4 || ![draft contentsAsElements:draft.asElements]) {
                [draft.items removeLastObject];
                if (!draft.items.count && !draft.note.length && !draft.snip) DiscardClips(ui->_activeTab);
                PanelNotice(ui->_window, @"Choose up to four items of the same format and 16,000 bytes. Review or remove existing attachments in Agent → Review Attachments.");
                return;
            }
        }
        CGFloat scale = NSWidth(web.bounds) / MAX(1, [value[@"viewportWidth"] doubleValue]);
        NSDictionary *box = value[@"anchor"];
        NSRect r = NSMakeRect([box[@"x"] doubleValue]*scale, [box[@"y"] doubleValue]*scale,
                              [box[@"width"] doubleValue]*scale, [box[@"height"] doubleValue]*scale);
        if (!web.isFlipped) r.origin.y = NSHeight(web.bounds) - NSMaxY(r);
        draft.anchor = NSIntersectionRect(r, web.bounds);
        ClipsChanged(ui->_activeTab);
        ReviewClips(ui);
    };
    if (read.finished) review(read.result);
    else read.ready = review;
}
