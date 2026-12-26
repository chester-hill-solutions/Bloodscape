#import "tab.h"

static Object Key(BNKTab *tab, Object args) {
    NSDictionary *keys = @{@"Enter":@[@36,@"\r"], @"Tab":@[@48,@"\t"], @"Escape":@[@53,@"\033"],
        @"ArrowLeft":@[@123,@"\uf702"], @"ArrowRight":@[@124,@"\uf703"],
        @"ArrowUp":@[@126,@"\uf700"], @"ArrowDown":@[@125,@"\uf701"], @"Space":@[@49,@" "]};
    NSArray *key = keys[args[@"key"]];
    if (!key) return Failure(@"Unknown key");
    NSDictionary *masks = @{@"Shift":@(NSEventModifierFlagShift), @"Control":@(NSEventModifierFlagControl),
        @"Option":@(NSEventModifierFlagOption), @"Command":@(NSEventModifierFlagCommand)};
    NSEventModifierFlags flags = 0;
    for (NSString *name in [args[@"modifiers"] componentsSeparatedByString:@"+"]) {
        if (!masks[name]) return Failure(@"Unknown modifier");
        flags |= [masks[name] unsignedLongLongValue];
    }
    [tab.window makeFirstResponder:tab.web];
    for (NSUInteger i=0; i<2; i++) {
        NSEvent *event = [NSEvent keyEventWithType:i ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint
            modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:tab.window.windowNumber
            context:nil characters:key[1] charactersIgnoringModifiers:key[1] isARepeat:NO keyCode:[key[0] unsignedShortValue]];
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
        PageScript(tab,@"return globalThis.__bnkFrame.matches(options.frameId,options.path,options.locator)",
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
    PageScript(tab,@"return globalThis.__bnkFrame.translate(options.frameId,options.index,options.point)",step,YES,^(Object result) {
        if (result[@"error"]) return done(result);
        if (![result[@"value"] isKindOfClass:NSDictionary.class])
            return done(Problem(@"not_actionable",@"The frame is covered, transformed or outside the viewport."));
        FramePoint(tab,routes,parent,options,result[@"value"],done);
    });
}

void Input(BNKTab *tab, Object args, NSString *script, Reply done) {
    NSString *action = args[@"action"];
    BOOL upload = [action isEqual:@"upload_file"];
    BOOL key = [action isEqual:@"press_key"];
    BOOL scrollTo = [action isEqual:@"scroll_into_view"];
    BOOL native = key || upload || [args[@"native"] boolValue] || (tab.offscreen && !args[@"native"]);
    if (scrollTo || [@[@"right_click",@"select_option",@"type"] containsObject:action]) native = NO;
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
    double expiry = NSProcessInfo.processInfo.systemUptime + [args[@"timeoutMs"] ?: @15000 doubleValue]/1000;
    PageScript(tab,script,options,YES,^(Object result) {
        if (result[@"error"] || (!native && !scrollTo)) return done(result);
        if (NSProcessInfo.processInfo.systemUptime >= expiry) return done(Problem(@"timeout",@"Input timed out"));
        if (key) return done(Key(tab,args));
        Object value = result[@"value"];
        FramePoint(tab,tab.frameRoutes,args[@"frameId"],options,value,^(Object point) {
            if (point[@"error"]) return done(point);
            if (NSProcessInfo.processInfo.systemUptime >= expiry) return done(Problem(@"timeout",@"Input timed out"));
            if (scrollTo) {
                double zoom = tab.web.pageZoom;
                NSPoint center = NSMakePoint([point[@"x"] doubleValue]*zoom,[point[@"y"] doubleValue]*zoom);
                return done(@{@"box":value[@"box"],@"scroll_x":value[@"scrollX"],@"scroll_y":value[@"scrollY"],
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
            Object status = Pointer(tab,args,point);
            if (status[@"error"] || ![value[@"waitForMouseUp"] boolValue]) return done(status);
            Object delivered = @{@"dispatch":@"responder",@"value":@{@"x":point[@"x"],@"y":point[@"y"],
                @"role":value[@"role"] ?: @"", @"coordinates":@"tab_viewport"}};
            // WebKit can queue mouseUp behind a renderer round trip. Navigation
            // after the click may already have replaced that isolated world.
            PageScript(tab,@"return await globalThis.bnkMouseUp",options,YES,^(Object acknowledgement) {
                (void)acknowledgement;
                done(delivered);
            });
        });
    });
}
