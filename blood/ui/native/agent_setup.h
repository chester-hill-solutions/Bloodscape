// Person-opened setup. These controls only display configuration produced by
// Blood. Connections can update the status but never choose a recipient.
@interface CrabAgentSetup : NSPanel <NSTextFieldDelegate>
@property(nonatomic,weak) CrabWindowController *owner;
@property(nonatomic,weak) CrabClipDraft *stagedClip;
@property(nonatomic,strong) NSTextField *stepTitle;
@property(nonatomic,strong) NSPopUpButton *client, *recipient;
@property(nonatomic,strong) NSTextField *destination, *restart, *feedback, *question, *hint;
@property(nonatomic,strong) NSButton *configButton, *linkButton, *review;
@property(nonatomic,strong) NSArray<NSTextField *> *steps;
@property(nonatomic,strong) NSArray *rows;
@property(nonatomic,copy) NSString *chosen, *sourceTab;
@property(nonatomic) NSUInteger reading;
- (void)parkQuestionForTab:(NSString *)tab;
- (void)refresh;
@end

// The panel edits one tab at a time. Other first questions live only
// on their WebKit views, including through moves between windows.
static NSString *SetupQuestion(CrabWindowController *ui, NSString *tab) {
    if (!tab.length) return nil;
    NSString *text = [ui->_setupPanel.sourceTab isEqual:tab] ? ui->_setupPanel.question.stringValue :
        ((CrabWebView *)gViews[tab]).setupQuestion;
    return text.length ? text : nil;
}

static NSDictionary *gSetupGuide;
static NSMutableSet<NSString *> *gAcceptedReplies;
static NSTimeInterval gSetupStarted;

static void ObserveSetupReply(NSDictionary *turn) {
    if (![turn[@"state"] isEqual:@"answered"] || !ConversationString(turn, @"answer").length) return;
    NSString *sid = ConversationString(turn, @"recipientSessionID");
    if (!sid.length || [gAcceptedReplies containsObject:sid] ||
        ConversationNumber(turn, @"answeredAt").doubleValue < gSetupStarted) return;
    for (NSDictionary *row in gAgentRows) {
        if ([row[@"id"] isEqual:sid] &&
            ConversationNumber(turn, @"createdAt").doubleValue >= ConversationNumber(row, @"connectedAt").doubleValue) {
            [gAcceptedReplies addObject:sid];
            return;
        }
    }
}

static BOOL ExistingConversation(CrabWindowController *ui) {
    return gClipDrafts[ui->_activeTab ?: @""] || ui->_chatPendingPrompt.length || ui->_chatInput.stringValue.length ||
        [PageSessionRecordForTab(ui->_activeTab)[@"turns"] count] || ui->_pageThreadPanel.attachedSheet || ui->_pageConsent;
}

static NSTextField *SetupLabel(NSString *text, BOOL headline) {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.font = [NSFont systemFontOfSize:headline ? 15 : 13 weight:headline ? NSFontWeightSemibold : NSFontWeightRegular];
    label.textColor = headline ? NSColor.labelColor : NSColor.secondaryLabelColor;
    return label;
}

static NSStackView *SetupRow(NSArray *views) {
    NSStackView *row = [NSStackView stackViewWithViews:views];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 10;
    return row;
}

@implementation CrabAgentSetup
- (instancetype)initForWindow:(CrabWindowController *)controller {
    self = [super initWithContentRect:NSMakeRect(0,0,560,508) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    if (!self) return nil;
    _owner = controller;
    self.title = @"Connect an Agent";
    self.releasedWhenClosed = NO;
    self.backgroundColor = NSColor.windowBackgroundColor;
    _client = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _client.accessibilityLabel = @"Configuration format";
    for (NSDictionary *item in gSetupGuide[@"clients"]) {
        [_client addItemWithTitle:item[@"name"]];
        _client.lastItem.representedObject = item;
    }
    _client.target = self;
    _client.action = @selector(changeClient:);
    _destination = SetupLabel(@"", NO);
    _destination.selectable = YES;
    _destination.textColor = NSColor.labelColor;
    _destination.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    _restart = SetupLabel(@"", NO);
    _feedback = SetupLabel(@"", NO);
    _configButton = [NSButton buttonWithTitle:@"Copy Configuration" target:self action:@selector(copySetup:)];
    _linkButton = [NSButton buttonWithTitle:@"Copy Cursor Link" target:self action:@selector(copySetup:)];
    NSButton *guide = [NSButton buttonWithTitle:@"Open Guide ↗" target:self action:@selector(openGuide:)];
    _recipient = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _recipient.accessibilityLabel = @"Connection for page questions";
    _recipient.target = self;
    _recipient.action = @selector(changeRecipient:);
    _recipient.cell.lineBreakMode = NSLineBreakByTruncatingTail;
    [_recipient setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    _steps = @[SetupLabel(@"", NO), SetupLabel(@"", NO), SetupLabel(@"", NO)];
    _hint = SetupLabel(@"", NO);
    _question = [NSTextField textFieldWithString:@""];
    _question.delegate = self;
    _review = [NSButton buttonWithTitle:@"Review Excerpt…" target:self action:@selector(prepareQuestion:)];
    _review.keyEquivalent = @"\r";
    NSBox *divider = [NSBox new];
    divider.boxType = NSBoxSeparator;
    NSButton *close = [NSButton buttonWithTitle:@"Close" target:self action:@selector(performClose:)];
    close.keyEquivalent = @"\e";
    NSStackView *controls = SetupRow(@[_client, _configButton, _linkButton, guide]);
    NSButton *preview = [NSButton buttonWithTitle:@"Preview…" target:self action:@selector(previewConfiguration:)];
    NSStackView *confirmation = SetupRow(@[_feedback, [NSView new], preview]);
    NSStackView *buttons = SetupRow(@[close, [NSView new], _review]);
    NSStackView *steps = SetupRow(_steps);
    NSTextField *scope = SetupLabel(@"This configuration lets a client use Agent tabs and answer questions. Personal tabs require separate consent.", NO);
    _stepTitle = SetupLabel(@"3    Ask about this page", YES);
    NSStackView *stack = [NSStackView stackViewWithViews:@[SetupLabel(@"1    Add CrabScape to your client", YES),
        controls, _destination, _restart, scope, confirmation, divider, SetupLabel(@"2    Choose a live connection", YES),
        _recipient, steps, _hint, _stepTitle, _question, buttons]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:stack];
    for (NSView *v in @[_destination, _restart, scope, confirmation, divider, _recipient, _hint, _question, buttons]) {
        [v.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
    }
    [stack setCustomSpacing:14 afterView:confirmation];
    [stack setCustomSpacing:17 afterView:divider];
    [stack setCustomSpacing:17 afterView:_hint];
    [_hint.heightAnchor constraintGreaterThanOrEqualToConstant:34].active = YES;
    [_restart.heightAnchor constraintGreaterThanOrEqualToConstant:34].active = YES;
    [NSLayoutConstraint activateConstraints:@[
        [stack.widthAnchor constraintEqualToConstant:514],
        [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:23],
        [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:22],
        [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-20]
    ]];
    [self changeClient:nil];
    [self center];
    return self;
}
- (void)cancelRead {
    CrabWindowController *ui = _owner;
    if (!ui) return;
    if (_reading && _reading == ui->_captureIntent) ++ui->_captureIntent;
    _reading = 0;
}
- (void)parkQuestionForTab:(NSString *)tab {
    if (!tab.length || ![_sourceTab isEqual:tab]) return;
    [self cancelRead];
    CrabWebView *page = (id)gViews[tab];
    page.setupQuestion = _question.stringValue.length ? _question.stringValue : nil;
    page.setupRecipient = _chosen;
    if (_question.currentEditor) page.setupSelection = _question.currentEditor.selectedRange;
    _sourceTab = nil;
    _chosen = nil;
    _question.stringValue = @"";
}
- (void)close {
    CrabWindowController *ui = _owner;
    if (ui && !ui->_retired && ComposingText(self)) return;
    [self parkQuestionForTab:_sourceTab];
    [super close];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if (note.object == _question) [self cancelRead];
}
- (void)changeClient:(id)sender {
    (void)sender;
    [self cancelRead];
    NSDictionary *info = _client.selectedItem.representedObject;
    _destination.stringValue = ConversationString(info, @"destination");
    _restart.stringValue = ConversationString(info, @"restart");
    _linkButton.hidden = !ConversationString(info, @"link").length;
    _feedback.stringValue = @"Copying leaves your client settings unchanged.";
    [self refresh];
}
- (BOOL)bridgeReady {
    NSString *command = ConversationString(gSetupGuide, @"command");
    struct stat info;
    return command.isAbsolutePath && !lstat(command.fileSystemRepresentation, &info) && S_ISREG(info.st_mode)
        && [NSFileManager.defaultManager isExecutableFileAtPath:command];
}
- (void)previewConfiguration:(id)sender {
    (void)sender;
    if (![self bridgeReady]) { [self refresh]; return; }
    NSAlert *sheet = [NSAlert new];
    sheet.messageText = [NSString stringWithFormat:@"%@ configuration", _client.titleOfSelectedItem];
    sheet.informativeText = _destination.stringValue;
    NSScrollView *scroll = [NSTextView scrollableTextView];
    scroll.frame = NSMakeRect(0, 0, 460, 240);
    NSTextView *text = scroll.documentView;
    text.editable = NO;
    text.textContainerInset = NSMakeSize(8, 8);
    text.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    text.string = ConversationString(_client.selectedItem.representedObject, @"config");
    sheet.accessoryView = scroll;
    [sheet addButtonWithTitle:@"Done"];
    [sheet beginSheetModalForWindow:self completionHandler:nil];
}
- (void)copySetup:(NSButton *)sender {
    if (![self bridgeReady]) { [self refresh]; return; }
    NSString *value = ConversationString(_client.selectedItem.representedObject, sender == _linkButton ? @"link" : @"config");
    if (!value.length) { _feedback.stringValue = @"Configuration unavailable. Reopen CrabScape."; return; }
    NSPasteboard *paste = NSPasteboard.generalPasteboard;
    [paste clearContents];
    if (![paste setString:value forType:NSPasteboardTypeString]) { _feedback.stringValue = @"Couldn’t copy. Try again."; return; }
    _feedback.stringValue = sender == _linkButton ? @"Link copied. Cursor asks before installing." :
        [NSString stringWithFormat:@"%@ configuration copied.", _client.titleOfSelectedItem];
    NSAccessibilityPostNotification(_feedback, NSAccessibilityValueChangedNotification);
}
- (void)openGuide:(id)sender {
    CrabWindowController *ui = _owner;
    if (!ui) return;
    (void)sender;
    NSString *guide = ConversationString(_client.selectedItem.representedObject, @"guide");
    if (![guide hasPrefix:@"https://"]) return;
    [self cancelRead];
    [self orderOut:nil];
    NewBrowserTab(ui,guide,NO);
    ShowWithoutActivation(ui->_window);
}
- (void)changeRecipient:(id)sender {
    (void)sender;
    [self cancelRead];
    _chosen = _recipient.selectedItem.representedObject;
    [self refresh];
}
- (void)refresh {
    CrabWindowController *ui = _owner;
    if (!ui) return;
    if (_sourceTab != ui->_activeTab && ![_sourceTab isEqual:ui->_activeTab]) {
        if (ComposingText(self)) {
            [self cancelRead];
            _hint.stringValue = @"Finish typing before reviewing a question on another tab.";
            _review.enabled = NO;
            return;
        }
        [self parkQuestionForTab:_sourceTab];
        _sourceTab = ui->_activeTab;
        CrabWebView *page = ActiveBrowserPage(ui);
        _chosen = page.setupRecipient;
        _question.stringValue = page.setupQuestion ?: @"";
        if (page.setupQuestion && _question.currentEditor && NSMaxRange(page.setupSelection) <= page.setupQuestion.length)
            _question.currentEditor.selectedRange = page.setupSelection;
        page.setupQuestion = nil;
        page.setupRecipient = nil;
    }
    BOOL bridge = [self bridgeReady];
    _configButton.enabled = bridge && ConversationString(_client.selectedItem.representedObject, @"config").length;
    _linkButton.enabled = bridge;
    if (!bridge) _feedback.stringValue = @"Restore the missing CrabScape executable and reopen.";
    BOOL paused = [gCooperation[@"agentsPaused"] boolValue];
    NSArray *rows = gAgentRows ?: @[];
    NSDictionary *match = nil;
    for (NSDictionary *row in rows) if ([row[@"id"] isEqual:_chosen]) { match = row; break; }
    if (![_rows isEqual:rows] || ![_recipient.selectedItem.representedObject ?: @"" isEqual:_chosen ?: @""]) {
        _rows = rows;
        [_recipient removeAllItems];
        [_recipient addItemWithTitle:@"Choose a connection…"];
        if (_chosen && !match) {
            [_recipient addItemWithTitle:@"Disconnected — choose a new connection"];
            _recipient.lastItem.representedObject = _chosen;
            [_recipient selectItem:_recipient.lastItem];
        }
        for (NSDictionary *row in rows) {
            NSString *sid = row[@"id"];
            NSString *line = [NSString stringWithFormat:@"%@ · %@ · %@", AgentName(row), ConversationString(row, @"transport").uppercaseString, sid];
            [_recipient addItemWithTitle:line];
            _recipient.lastItem.representedObject = sid;
            _recipient.lastItem.toolTip = line;
            if ([sid isEqual:_chosen]) [_recipient selectItem:_recipient.lastItem];
        }
    }
    _recipient.enabled = !paused && rows.count;
    BOOL connected = match && !paused;
    BOOL eligible = connected && CanAnswerQuestions(match);
    BOOL delivery = eligible && [match[@"eventChannel"] boolValue];
    BOOL answered = eligible && [gAcceptedReplies containsObject:_chosen];
    NSArray *values = @[@(connected), @(delivery), @(answered)];
    NSArray *labels = @[@"Connected", @"Request delivery", @"Reply accepted"];
    for (NSUInteger i = 0; i < _steps.count; ++i) {
        BOOL complete = [values[i] boolValue];
        _steps[i].stringValue = [NSString stringWithFormat:@"%@  %@", complete ? @"✓" : @"○", labels[i]];
        _steps[i].textColor = complete ? NSColor.labelColor : NSColor.secondaryLabelColor;
        _steps[i].accessibilityLabel = [NSString stringWithFormat:@"%@, %@", labels[i], complete ? @"complete" : @"pending"];
    }
    BOOL resume = ExistingConversation(ui);
    WKWebView *web = ui->_activeTab ? gViews[ui->_activeTab] : nil;
    BOOL page = web && !web.loading && web.URL && ![web.URL.absoluteString isEqual:@"about:blank"];
    if (_reading && (_reading != ui->_captureIntent || !delivery || resume)) [self cancelRead];
    _review.enabled = !_reading && !ui->_window.attachedSheet && (resume || (page && delivery));
    CrabClipDraft *clip = gClipDrafts[ui->_activeTab ?: @""];
    _stagedClip = clip;
    _stepTitle.stringValue = clip ? @"3    Continue your draft" : @"3    Ask about this page";
    _review.title = clip ? [NSString stringWithFormat:@"Return to %@…", AttachmentName(clip)] :
        resume ? @"Continue Conversation…" : _reading ? @"Reading Page…" : @"Review Excerpt…";
    _question.placeholderString = clip ? @"Your attachment is waiting in Chat." : @"Summarize this excerpt in three points. Cite a short passage.";
    _question.accessibilityLabel = clip ? @"Attachment draft in Chat" : @"First question, or leave blank for a summary";
    _question.enabled = web && (!resume || _question.stringValue.length || _question.currentEditor);
    _hint.stringValue = paused ? @"Resume agents in Agent Sessions to receive questions." :
        _chosen && !match ? @"That connection ended. Select the new session, even if its name is the same." :
        !rows.count ? @"Waiting for a client. Check its server settings, restart it and allow local MCP access." :
        !match ? @"Select the session that should receive your question. Check the session ID with your client." :
        !eligible ? @"This session can’t answer. Use the configuration above and reconnect with questions enabled." :
        !delivery ? @"Open the client’s GET /mcp event stream to receive requests." :
        clip ? @"Your attachment is still a draft. Choose its recipient in the attachment review." :
        resume ? @"Continue the current conversation. Your draft and earlier recipients are preserved." :
        !page ? @"Open a page with text and wait for it to load. Return here to review its excerpt." :
        answered ? @"This session has answered a reviewed request. You can ask a question on this page too." :
        @"Delivery is available. Review the exact excerpt and recipient before choosing Send Request.";
}
- (void)prepareQuestion:(id)sender {
    CrabWindowController *ui = _owner;
    if (!ui || ui->_retired || ui->_setupPanel != self || !ChosenWindow(self) ||
        ui->_window.miniaturized || [(NSTextView *)_question.currentEditor hasMarkedText]) return;
    (void)sender;
    CrabClipDraft *clip = _stagedClip;
    BOOL same = [_sourceTab isEqual:ui->_activeTab] && clip == gClipDrafts[ui->_activeTab ?: @""];
    [self refresh];
    if (!same || !_review.enabled) return;
    if (ExistingConversation(ui)) {
        [self orderOut:nil];
        ShowWithoutActivation(ui->_window);
        if (clip) {
            if (!BrowserWindowReady(ui) || ComposingText(ui->_window)) return;
            if (ui->_chatPane.hidden || ui->_chatInput.hidden) ReviewClips(ui);
            else [ui->_window makeFirstResponder:ui->_chatInput];
        } else if (ui->_chatInput.stringValue.length || ui->_chatPendingPrompt.length) {
            if (!ui->_chatPane.hidden) [ui->_window makeFirstResponder:ui->_chatInput];
            else OpenPageThreadPanel(ui);
        } else OpenPageThreadPanel(ui);
        return;
    }
    if (!PersonRecipient(_chosen)) return;
    NSString *q = [_question.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!q.length) q = _question.placeholderString;
    PreparePageRequest(ui, q, _chosen);
}
@end
