#import "tab.h"
#import "marker.h"

static Object Key(BNKTab *tab, Object args) {
    NSDictionary *keys = @{@"Enter":@[@36,@"\r"], @"Tab":@[@48,@"\t"], @"Escape":@[@53,@"\033"],
        @"Backspace":@[@51,@"\177"], @"Home":@[@115,@"\uf729"], @"End":@[@119,@"\uf72b"],
        @"PageUp":@[@116,@"\uf72c"], @"PageDown":@[@121,@"\uf72d"],
        @"ArrowLeft":@[@123,@"\uf702"], @"ArrowRight":@[@124,@"\uf703"],
        @"ArrowUp":@[@126,@"\uf700"], @"ArrowDown":@[@125,@"\uf701"], @"Space":@[@49,@" "]};
    NSString *name = args[@"key"];
    NSArray *key = keys[name];
    BOOL printable = !key;
    if (!key && name.length && NSEqualRanges([name rangeOfComposedCharacterSequenceAtIndex:0],NSMakeRange(0,name.length)) &&
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound) {
        // macOS virtual key codes follow physical positions. Use an
        // unmapped code for text without a corresponding ANSI position.
        NSString *positions = @"asdfhgzxcv§bqweryt123465=97-80]ou[ip\rlj'k;\\,/nm.\t `";
        NSRange index = [positions rangeOfString:name.lowercaseString];
        key = @[@(index.location==NSNotFound ? 0xff : index.location),name];
    }
    if (!key) return Failure(@"Unknown key");
    NSDictionary *masks = @{@"Shift":@(NSEventModifierFlagShift), @"Control":@(NSEventModifierFlagControl),
        @"Option":@(NSEventModifierFlagOption), @"Command":@(NSEventModifierFlagCommand)};
    NSEventModifierFlags flags = 0;
    for (NSString *name in [args[@"modifiers"] componentsSeparatedByString:@"+"]) {
        if (!masks[name]) return Failure(@"Unknown modifier");
        flags |= [masks[name] unsignedLongLongValue];
    }
    NSString *characters = key[1];
    if (printable && (flags & NSEventModifierFlagShift)) {
        NSString *plain = @"`1234567890-=[]\\;',./";
        NSString *shifted = @"~!@#$%^&*()_+{}|:\"<>?";
        NSRange index = [plain rangeOfString:name];
        if (index.location != NSNotFound) characters = [shifted substringWithRange:index];
        else if (name.uppercaseString.length==name.length) characters = name.uppercaseString;
    }
    if (![tab.window makeFirstResponder:tab.web]) return Problem(@"not_actionable",@"The page did not accept keyboard focus.");
    for (NSUInteger i=0; i<2; i++) {
        NSEvent *event = [NSEvent keyEventWithType:i ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint
            modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:tab.window.windowNumber
            context:nil characters:characters charactersIgnoringModifiers:characters isARepeat:NO keyCode:[key[0] unsignedShortValue]];
        if (i) [tab.web keyUp:event];
        else [tab.web keyDown:event];
    }
    return @{@"value":@YES,@"dispatch":@"responder"};
}

static Object Pointer(BNKTab *tab, Object args, Object point) {
    NSString *action = args[@"action"];
    NSPoint p = NSMakePoint([point[@"x"] doubleValue]*tab.web.pageZoom,[point[@"y"] doubleValue]*tab.web.pageZoom);
    if (!tab.web.isFlipped) p.y = NSHeight(tab.web.bounds)-p.y;
    if (!NSPointInRect(p,tab.web.bounds)) return Failure(@"Target outside viewport");
    NSPoint location = [tab.web convertPoint:p toView:nil];
    if ([action isEqual:@"scroll"]) {
        CGEventRef wheel = CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitPixel,2,
            -[args[@"deltaY"] intValue],-[args[@"deltaX"] intValue]);
        if (!wheel) return Failure(@"Cannot create wheel event");
        NSPoint screen = [tab.window convertPointToScreen:location];
        CGEventSetLocation(wheel,CGPointMake(screen.x,NSMaxY(NSScreen.screens.firstObject.frame)-screen.y));
        CGEventSetIntegerValueField(wheel,kCGMouseEventWindowUnderMousePointer,tab.window.windowNumber);
        CGEventSetIntegerValueField(wheel,kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent,tab.window.windowNumber);
        CGEventSetIntegerValueField(wheel,kCGScrollWheelEventIsContinuous,1);
        CGEventSetIntegerValueField(wheel,kCGScrollWheelEventPointDeltaAxis1,-[args[@"deltaY"] intValue]);
        CGEventSetIntegerValueField(wheel,kCGScrollWheelEventPointDeltaAxis2,-[args[@"deltaX"] intValue]);
        CGEventSetTimestamp(wheel,(CGEventTimestamp)(NSProcessInfo.processInfo.systemUptime * NSEC_PER_SEC));
        [tab.web scrollWheel:[NSEvent eventWithCGEvent:wheel]];
        CFRelease(wheel);
    } else {
        BOOL hover = [action isEqual:@"hover"];
        NSInteger count = [action isEqual:@"double_click"] ? 2 : 1;
        for (NSInteger i=1; i<=count; i++) {
            for (int up=0; up<2; up++) {
                NSEventType type = hover ? NSEventTypeMouseMoved : up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown;
                NSEvent *event = [NSEvent mouseEventWithType:type location:location modifierFlags:0
                    timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:tab.window.windowNumber
                    context:nil eventNumber:0 clickCount:i pressure:up ? 0 : 1];
                if (hover) { [tab.web mouseMoved:event]; break; }
                if (up) [tab.web mouseUp:event];
                else [tab.web mouseDown:event];
            }
        }
    }
    return @{@"value":@YES,@"dispatch":@"responder"};
}

// Translate CSS coordinates one embedding at a time. The parent world can
// identify even a remote child by WindowProxy identity without reading it.
// Reject a disappearing or covered embedding instead of clicking the page
// underneath. The leaf must still be at its measured path before delivery.
static void FramePoint(BNKTab *tab, NSDictionary *routes, NSString *key, Object options, Object point, Reply done) {
    if (!key || [key isEqual:tab.mainDocument]) {
        NSString *leaf = options[@"frameId"];
        if (!leaf || [leaf isEqual:tab.mainDocument]) return done(point);
        NSArray *path = routes[leaf][@"path"];
        if (!path.count) return done(Problem(@"no_such_frame",@"The frame is no longer attached."));
        NSMutableDictionary *verify = options.mutableCopy;
        verify[@"path"] = path;
        PageScript(tab,@"return globalThis.__bnkFrame.matches(options.frameId,options.path,options.locator,options)",
            verify,YES,^(Object result) {
                if (result[@"error"]) return done(result);
                if (![result[@"value"] isEqual:@YES]) return done(Problem(@"no_such_frame",@"The frame or target moved during input."));
                done(point);
            });
        return;
    }
    NSDictionary *route = routes[key];
    id parent = route[@"row"][@"parent_frame_id"];
    NSNumber *index = [route[@"path"] lastObject];
    if (![parent isKindOfClass:NSString.class] || !index || !tab.documents[parent] || !tab.documents[key])
        return done(Problem(@"no_such_frame",@"The frame path changed. Read the frame tree again."));
    NSMutableDictionary *step = [@{@"frameId":parent, @"point":point, @"index":index} mutableCopy];
    if (options[@"sharedOrigin"]) step[@"sharedOrigin"] = options[@"sharedOrigin"];
    if (options[@"markerTicket"]) step[@"markerTicket"] = options[@"markerTicket"];
    if (options[@"stationary"]) step[@"stationary"] = @YES;
    PageScript(tab,@"return globalThis.__bnkFrame.translate(options.frameId,options.index,options.point,options.markerTicket,options.stationary)",step,YES,^(Object result) {
        if (result[@"error"]) return done(result);
        if (![result[@"value"] isKindOfClass:NSDictionary.class])
            return done(Problem(@"not_actionable",@"The frame is covered, transformed or outside the viewport."));
        FramePoint(tab,routes,parent,options,result[@"value"],done);
    });
}

// A new document can retire the isolated world before it acknowledges the
// event. Check only events that followed this delivery, leaving the queue for
// the browser's usual notices. A pending load gets its own bounded interval.
static void InputReceipt(BNKTab *tab, Object prior, Object point, NSString *effect, double deadline, Reply done) {
    if (![effect isEqual:@"target_missed"]) {
        for (Object event in tab.events.reverseObjectEnumerator) {
            if (event == prior) break;
            NSString *type = event[@"type"];
            if ([type isEqual:@"download.started"]) { effect = @"download_started"; break; }
            if ([type isEqual:@"dialog.opened"] || [type isEqual:@"surface.opened"] || [type isEqual:@"popup.opened"]) {
                effect = @"surface_opened";
                break;
            }
            if ([type isEqual:@"navigation.finished"]) { effect = @"navigation_finished"; break; }
            if ([type isEqual:@"navigation.failed"]) {
                effect = [event[@"data"][@"blocked"] boolValue] ? @"navigation_blocked" : @"navigation_failed";
                break;
            }
            if ([type isEqual:@"process.terminated"]) { effect = @"interrupted"; break; }
            if ([type isEqual:@"navigation.started"]) {
                if (NSProcessInfo.processInfo.systemUptime < deadline) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                        InputReceipt(tab,prior,point,effect,deadline,done);
                    });
                    return;
                }
                effect = @"navigation_started";
                break;
            }
        }
    }
    NSMutableDictionary *value = point.mutableCopy;
    value[@"effect"] = effect;
    done(@{@"status":tab.status, @"value":value});
}

// Offscreen responders queue real events. Never retry delivery if a dialog,
// process exit or navigation suspends the original acknowledgement.
static void ObserveInput(BNKTab *tab, Object options, Object point, Object leaf, double expiry, Reply done) {
    Object prior = tab.events.lastObject;
    Object result = [options[@"action"] isEqual:@"press_key"] ? Key(tab,options) : Pointer(tab,options,point);
    if (result[@"error"]) return done(result);
    Object location = @{@"x":point[@"x"],@"y":point[@"y"],@"role":leaf[@"role"] ?: @"",@"coordinates":@"tab_viewport"};
    double deadline = MIN(expiry-0.05, NSProcessInfo.processInfo.systemUptime+2);
    // A wheel can wait on a blocking handler and then on the scrolling
    // thread. Keep the native deadline outside the document's sampling
    // window. The responder has already run and must never be invoked again.
    BOOL wheel = [options[@"action"] isEqual:@"scroll"];
    // WebKit can align a background frame's timers to whole seconds.
    BOOL child = options[@"frameId"] && ![options[@"frameId"] isEqual:tab.mainDocument];
    Reply finish = Deadline(wheel || child ? 2.0 : 0.85, ^(Object ack) {
        NSString *effect = [ack[@"value"] isKindOfClass:NSString.class] ? ack[@"value"] : @"unobserved";
        InputReceipt(tab,prior,location,effect,deadline,^(Object receipt) {
            done(@{@"dispatch":@"responder",@"status":receipt[@"status"],@"value":receipt[@"value"]});
        });
    });
    PageScript(tab,@"const input=globalThis.bnkInput; if(input?.id!==options.inputId)return null;"
         "delete globalThis.bnkInput;return await input.completed;",options,YES,finish);
}

// Only native code chooses the label. A missing marker never converts a
// delivered action into a failure or asks the caller to send input twice.
static Reply MarkInput(BNKTab *tab, NSMutableDictionary *options, double expiry, Reply done) {
    NSString *action = options[@"action"];
    // WebKit can withhold scroll events in a hidden view. Retire the
    // previous target before reporting observed movement, but never clear
    // a newer marker on a late reply.
    BOOL reveal = [action isEqual:@"scroll_into_view"];
    if (tab.markerTicket && (reveal || [action isEqual:@"scroll"] || [action isEqual:@"press_key"])) {
        NSString *prior = tab.markerTicket;
        return ^(Object result) {
            BOOL moved = reveal ? [result[@"changed"] boolValue] :
                [result[@"value"] isKindOfClass:NSDictionary.class] && [result[@"value"][@"effect"] isEqual:@"scrolled"];
            if (moved && [prior isEqual:tab.markerTicket]) ClearAgentMarker(tab);
            done(result);
        };
    }
    BOOL point = [action isEqual:@"point"];
    BOOL click = [action isEqual:@"click"] || [action isEqual:@"double_click"];
    NSDictionary *labels = @{@"point":@"Agent pointed", @"click":@"Agent clicked", @"double_click":@"Agent clicked",
        @"type":@"Agent typed", @"select_option":@"Agent selected", @"check":@"Agent changed", @"set_field":@"Agent filled"};
    NSString *label = labels[action];
    if (!label || options[@"passwordURL"]) return done;
    NSString *frame = options[@"frameId"] ?: tab.mainDocument;
    NSString *ticket = [frame stringByAppendingString:NSUUID.UUID.UUIDString];
    if (!ticket) return done;
    tab.markerTicket = ticket;
    options[@"markerTicket"] = ticket;
    NSURL *address = tab.web.URL;
    return ^(Object result) {
        Object value = result[@"value"];
        if (result[@"error"] || ![value isKindOfClass:NSDictionary.class] || value[@"error"]) {
            if ([ticket isEqual:tab.markerTicket]) tab.markerTicket = tab.agentMarker.identifier;
            return done(result);
        }
        Object target = click || point ? value : value[@"marker"];
        if (![target isKindOfClass:NSDictionary.class] || ![ticket isEqual:tab.markerTicket] ||
            ![address isEqual:tab.web.URL] || [value[@"effect"] isEqual:@"target_missed"] || [value[@"effect"] isEqual:@"scrolled"] ||
            [value[@"effect"] isEqual:@"interrupted"] || [value[@"effect"] isEqual:@"unobserved"]) {
            if ([ticket isEqual:tab.markerTicket]) ClearAgentMarker(tab);
            return done(point ? Problem(@"not_actionable",@"The marker target changed.") : result);
        }
        Reply draw = ^(Object translated) {
            if (NSProcessInfo.processInfo.systemUptime >= expiry) return done(point ? Problem(@"timeout",@"The marker timed out.") : result);
            Object mark = translated[@"error"] ? translated : PlaceMarker(tab,ticket,label,translated);
            if (mark[@"error"] && [tab.markerTicket isEqual:ticket]) ClearAgentMarker(tab);
            done(point ? mark : result);
        };
        if ([target[@"coordinates"] isEqual:@"tab_viewport"] || [frame isEqual:tab.mainDocument]) return draw(target);
        // A shared click or field write reports a frame-local position.
        // Translating a marker may never move the parent page.
        options[@"stationary"] = @YES;
        // If the child just opened a dialog its parent may no longer be
        // answering. Bound the presentation work independently of delivery.
        FramePoint(tab,tab.frameRoutes,frame,options,target,Deadline(point ? 1.5 : 0.25,draw));
    };
}

void Input(BNKTab *tab, Object args, NSString *script, Reply done) {
    NSString *action = args[@"action"];
    BOOL upload = [action isEqual:@"upload_file"];
    BOOL key = [action isEqual:@"press_key"];
    BOOL scrollTo = [action isEqual:@"scroll_into_view"];
    BOOL native = key || upload || [args[@"native"] boolValue] || (tab.offscreen && !args[@"native"]);
    if (scrollTo || [@[@"right_click",@"select_option",@"type",@"point",@"set_field",@"check"] containsObject:action]) native = NO;
    if ([action isEqual:@"hover"] && !args[@"native"]) native = NO;
    // A shared tab can be detached while another tab is on screen. Never
    // reparent it to an input window or make it first responder.
    if (native && args[@"sharedOrigin"])
        return done(Problem(@"not_actionable",@"Native keyboard and pointer events are unavailable on a shared page."));
    if (native && !tab.window) {
        if (tab.web.superview) return done(Failure(@"Use host input for an embedded view"));
        Present(tab,YES);
    }
    NSMutableDictionary *options = args.mutableCopy;
    options[@"native"] = @(native);
    if (native) options[@"inputId"] = NSUUID.UUID.UUIDString;
    double expiry = NSProcessInfo.processInfo.systemUptime + [args[@"timeoutMs"] ?: @15000 doubleValue]/1000;
    done = MarkInput(tab,options,expiry,done);
    Object prior = tab.events.lastObject;
    PageScript(tab,script,options,YES,^(Object result) {
        if (!native && !result[@"error"] && [@[@"click",@"double_click",@"scroll"] containsObject:action]) {
            Object point = result[@"value"];
            return InputReceipt(tab,prior,point,point[@"effect"],0,done);
        }
        if (result[@"error"] || (!native && !scrollTo)) return done(result);
        if (NSProcessInfo.processInfo.systemUptime >= expiry) return done(Problem(@"timeout",@"Input timed out"));
        Object value = result[@"value"];
        if (key) return ObserveInput(tab,options,value,value,expiry,done);
        FramePoint(tab,tab.frameRoutes,args[@"frameId"],options,value,^(Object point) {
            if (point[@"error"]) return done(point);
            if (NSProcessInfo.processInfo.systemUptime >= expiry) return done(Problem(@"timeout",@"Input timed out"));
            if (scrollTo) {
                double zoom = tab.web.pageZoom;
                NSPoint center = NSMakePoint([point[@"x"] doubleValue]*zoom,[point[@"y"] doubleValue]*zoom);
                return done(@{@"box":value[@"box"],@"scroll_x":value[@"scrollX"],@"scroll_y":value[@"scrollY"],
                    @"changed":point[@"scrolled"] ?: @NO,
                    @"in_viewport":NSPointInRect(center,tab.web.bounds) ? @YES : @NO});
            }
            if (upload) {
                Object issue = [tab prepareUpload:args[@"path"]];
                if (issue) return done(issue);
                double remaining = expiry - NSProcessInfo.processInfo.systemUptime;
                if (remaining <= 0) {
                    tab.upload = nil;
                    return done(Problem(@"timeout",@"Upload timed out"));
                }
                tab.uploadReply = Deadline(MIN(remaining,2), ^(Object status) {
                    tab.uploadReply = nil;
                    tab.upload = nil;
                    done(status);
                });
                Object status = Pointer(tab,args,point);
                if (status[@"error"]) tab.uploadReply(status);
                return;
            }
            if ([action isEqual:@"hover"]) return done(Pointer(tab,args,point));
            ObserveInput(tab,options,point,value,expiry,done);
        });
    });
}
