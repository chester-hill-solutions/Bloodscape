#import "tab.h"

void PageScript(BNKTab *tab, NSString *body, Object args, BOOL isolated, Reply done) {
    NSString *wanted = args[@"frameId"];
    WKFrameInfo *frame = wanted ? tab.documents[wanted] : nil;
    if (wanted && (!frame || frame.webView != tab.web))
        return done(Problem(@"no_such_frame",@"The frame no longer exists. Call list_frames again."));
    WKContentWorld *world = (isolated || wanted) ? WKContentWorld.defaultClientWorld : WKContentWorld.pageWorld;
    // Verify inside the same script invocation as the operation, including
    // on every wait retry. Never fall back to the main document on failure.
    if (wanted) body = [@"if (!globalThis.__bnkFrame?.current(options.frameId)) throw Error('BNK_FRAME_GONE');\n" stringByAppendingString:body];
    if (args[@"sharedDocument"]) body = [@"if (!top.__bnkFrame?.current(options.sharedDocument) || top.location.href !== new URL(options.sharedAddress).href) throw Error('BNK_PAGE_CHANGED');\n"
        "if (options.sharedWrite && (top.__bnkFrame.editing() || globalThis.__bnkFrame.editing())) throw Error('BNK_PERSON_BUSY');\n" stringByAppendingString:body];
    if (args[@"sharedOrigin"] && (isolated || wanted)) body = [@"if (globalThis.origin === 'null' || globalThis.origin !== options.sharedOrigin) throw Error('BNK_ORIGIN_CHANGED');\n" stringByAppendingString:body];
    [tab.web callAsyncJavaScript:body arguments:@{@"options":args} inFrame:frame inContentWorld:world
        completionHandler:^(id value, NSError *error) {
            NSString *message = error.userInfo[@"WKJavaScriptExceptionMessage"];
            if ([message containsString:@"BNK_PAGE_CHANGED"]) return done(Problem(@"fresh_read_required",@"The shared page changed. Read it again."));
            if ([message containsString:@"BNK_PERSON_BUSY"]) return done(Problem(@"person_busy",@"The person is editing or has selected text in this page."));
            if (wanted && (error.code == WKErrorJavaScriptInvalidFrameTarget || [message containsString:@"BNK_FRAME_GONE"]))
                return done(Problem(@"no_such_frame",@"The frame document changed. Call list_frames again."));
            if ([message containsString:@"BNK_FRAME_TARGET"]) return done(Problem(@"not_actionable",@"Choose the target inside the frame with list_frames and get_element_handles."));
            if ([message containsString:@"BNK_TARGET_CHANGED"]) return done(Problem(@"target_changed",@"The point no longer hits the expected element. Read it again before acting."));
            if ([message containsString:@"BNK_COVERED"]) return done(Problem(@"not_actionable",@"The target is covered, hidden or outside the viewport."));
            if ([message containsString:@"BNK_DISABLED"]) return done(Problem(@"not_actionable",@"The target is disabled or inert."));
            if ([message containsString:@"BNK_NO_FOCUS"]) return done(Problem(@"not_actionable",@"The target did not retain keyboard focus."));
            if ([message containsString:@"BNK_MISSING_HANDLE"]) return done(Problem(@"no_such_handle",@"That element no longer exists. Read the document again."));
            if ([message containsString:@"BNK_NOT_A_TABLE"]) return done(Problem(@"not_a_table",@"The selector matched a non-table element."));
            if ([message containsString:@"BNK_INVALID_SELECTOR"]) return done(Problem(@"invalid_selector",@"The CSS selector is invalid."));
            if ([message containsString:@"BNK_ORIGIN_CHANGED"]) return done(Problem(@"origin_changed",@"The frame origin changed."));
            if (error) return done(Problem(@"javascript",error.userInfo[@"WKJavaScriptExceptionMessage"] ?: error.localizedDescription));
            Object result = @{@"value":value ?: NSNull.null};
            if (![NSJSONSerialization isValidJSONObject:result] || Encoded(result).length > 1048576)
                return done(Failure(@"Expected a JSON result up to 1 MiB"));
            done(result);
        }];
}

static void WaitFor(BNKTab *tab, Object args, NSString *script, double expiry, Reply done) {
    if (NSProcessInfo.processInfo.systemUptime >= expiry) return done(Problem(@"timeout",@"Condition timed out"));
    PageScript(tab,script,args,NO,^(Object result) {
        if (result[@"error"] || [result[@"value"] boolValue]) return done(result);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,40*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            WaitFor(tab,args,script,expiry,done);
        });
    });
}

// Draw in view coordinates on the returned image. The live document never changes.
static void Mark(NSImage *image, NSArray *nodes) {
    [image lockFocus];
    NSDictionary *style = @{NSFontAttributeName:[NSFont boldSystemFontOfSize:12],NSForegroundColorAttributeName:NSColor.whiteColor};
    for (Object node in nodes) {
        Object box = node[@"box"];
        CGFloat x = [box[@"x"] doubleValue], y = image.size.height-[box[@"y"] doubleValue];
        NSRect rect = NSMakeRect(x,y-[box[@"height"] doubleValue],[box[@"width"] doubleValue],[box[@"height"] doubleValue]);
        if (!NSIntersectsRect(rect,NSMakeRect(0,0,image.size.width,image.size.height))) continue;
        [NSColor.systemRedColor set];
        [NSBezierPath strokeRect:rect];
        NSString *label = [node[@"mark"] stringValue];
        CGFloat width = [label sizeWithAttributes:style].width+8;
        x = MAX(0,MIN(image.size.width-width,x));
        y = MAX(0,MIN(image.size.height-18,y-18));
        NSRectFill(NSMakeRect(x,y,width,18));
        [label drawAtPoint:NSMakePoint(x+4,y+1) withAttributes:style];
    }
    [image unlockFocus];
}

static CGImageRef ScaleCapture(CGImageRef image, double maxSize) {
    if (!(maxSize >= 1.0)) return CGImageRetain(image);
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    size_t longest = MAX(width,height);
    if ((double)longest <= maxSize) return CGImageRetain(image);
    double scale = maxSize / (double)longest;
    size_t targetW = MAX((size_t)1,(size_t)llround((double)width * scale));
    size_t targetH = MAX((size_t)1,(size_t)llround((double)height * scale));
    CGColorSpaceRef space = CGImageGetColorSpace(image);
    BOOL releaseSpace = NO;
    if (!space) { space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); releaseSpace = YES; }
    CGContextRef context = CGBitmapContextCreate(NULL,targetW,targetH,8,targetW*4,space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (releaseSpace) CGColorSpaceRelease(space);
    if (!context) return CGImageRetain(image);
    CGContextSetInterpolationQuality(context,kCGInterpolationHigh);
    CGContextDrawImage(context,CGRectMake(0,0,(CGFloat)targetW,(CGFloat)targetH),image);
    CGImageRef scaled = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return scaled ? scaled : CGImageRetain(image);
}

static void Capture(BNKTab *tab, NSString *output, NSArray *nodes, double maxSize, Reply done) {
    WKSnapshotConfiguration *config = [WKSnapshotConfiguration new];
    config.afterScreenUpdates = tab.web.window != nil && !tab.offscreen;
    [tab.web takeSnapshotWithConfiguration:config completionHandler:^(NSImage *shot, NSError *error){
        if (!shot) return done(Failure(error.localizedDescription));
        if (nodes.count) Mark(shot,nodes);
        CGImageRef source = [shot CGImageForProposedRect:NULL context:nil hints:nil];
        if (!source) return done(Failure(@"Missing pixels"));
        CGImageRef image = ScaleCapture(source,maxSize);
        NSString *caption = tab.web.title ?: @"Viewport";
        if (!Streaming()) {
            Object result = Snapshot(image,output,caption);
            CGImageRelease(image);
            return done(result);
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{ @autoreleasepool {
            Object result = Snapshot(image,output,caption);
            CGImageRelease(image);
            dispatch_async(dispatch_get_main_queue(),^{ done(result); });
        }});
    }];
}

void Perceive(BNKTab *tab, NSString *name, Object args, NSString *script, Reply done) {
    if ([name isEqual:@"preview_capture"]) return Capture(tab,args[@"output"],nil,[args[@"maxSize"] doubleValue],done);
    if ([name isEqual:@"preview_wait_for"]) {
        double expiry = NSProcessInfo.processInfo.systemUptime + [args[@"timeoutMs"] ?: @15000 doubleValue]/1000;
        return WaitFor(tab,args,script,expiry,done);
    }
    if ([name isEqual:@"preview_text"]) {
        PageScript(tab,script,args,YES,^(Object js) {
            if (js[@"error"]) return done(js);
            NSMutableDictionary *result = [tab.status mutableCopy];
            [result addEntriesFromDictionary:js[@"value"]];
            done(result);
        });
        return;
    }
    if (![name isEqual:@"preview_trace"] && ![name isEqual:@"preview_snapshot"]) return done(Failure(@"Unsupported operation"));
    PageScript(tab,script,args,YES,^(Object js) {
        if (js[@"error"]) return done(js);
        if ([name isEqual:@"preview_trace"]) {
            NSArray *events = args[@"sharedOrigin"] ? @[] : [tab.network arrayByAddingObjectsFromArray:js[@"value"]];
            Object trace = @{@"consoleEntries":tab.console.copy, @"networkEntries":events};
            if (!args[@"sharedOrigin"] && [args[@"clear"] boolValue]) { [tab.console removeAllObjects]; [tab.network removeAllObjects]; }
            return done(trace);
        }
        if ([args[@"compact"] boolValue]) return done(js[@"value"]);
        NSMutableDictionary *snapshot = [tab.status mutableCopy];
        [snapshot addEntriesFromDictionary:js[@"value"]];
        if (!args[@"sharedOrigin"]) {
            snapshot[@"consoleEntries"] = tab.console.copy;
            snapshot[@"networkEntries"] = tab.network.copy;
        }
        NSString *output = args[@"output"];
        if (!output && [args[@"save"] boolValue]) output = [NSTemporaryDirectory() stringByAppendingPathComponent:
            [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"png"]];
        BOOL marks = [args[@"marks"] boolValue];
        if (!output && ![args[@"includeImage"] boolValue] && !marks) return done(snapshot);
        Capture(tab,output,marks ? snapshot[@"interactiveElements"] : nil,0,^(Object image) {
            [snapshot addEntriesFromDictionary:image];
            done(snapshot);
        });
    });
}
