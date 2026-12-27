// WKFrameInfo is a transient WebKit routing token. A random document id in
// the isolated client world binds each call to the document we inspected.
static Object MissingFrame(void) {
    return Problem(@"no_such_frame", @"That frame document is no longer available. Call list_frames again.");
}

static void ForgetFrame(BNKTab *tab, NSString *key) {
    if ([tab.mainDocument isEqual:key] || [tab.markerTicket hasPrefix:key] || [tab.agentMarker.identifier hasPrefix:key])
        ClearAgentMarker(tab);
    if ([tab.mainDocument isEqual:key]) {
        [tab.documents removeAllObjects];
        tab.editedDocuments = nil;
        tab.mainDocument = nil;
    } else {
        [tab.documents removeObjectForKey:key];
        [tab.editedDocuments removeObjectForKey:key];
    }
}

static void RegisterFrame(BNKTab *tab, WKScriptMessage *message) {
    if (message.webView != tab.web || ![message.body isKindOfClass:NSDictionary.class]) return;
    NSString *key = message.body[@"id"];
    if (![key isKindOfClass:NSString.class] || key.length != 35 || ![key hasPrefix:@"fr_"]) return;
    if ([message.body[@"gone"] boolValue]) {
        ForgetFrame(tab,key);
        return;
    }
    if (message.body[@"moved"]) {
        // A late scroll from an old document must not erase a newer point.
        if (tab.documents[key] && ([tab.markerTicket isEqual:message.body[@"moved"]] ||
            [tab.agentMarker.identifier isEqual:message.body[@"moved"]])) ClearAgentMarker(tab);
        return;
    }
    if (message.body[@"edited"]) {
        // A replaced frame cannot re-register itself with a late edit.
        if (!tab.documents[key]) return;
        if (![message.body[@"edited"] boolValue]) {
            [tab.editedDocuments removeObjectForKey:key];
            return;
        }
        if (!tab.editedDocuments) tab.editedDocuments = [NSMutableDictionary dictionary];
        tab.editedDocuments[key] = [NSObject new];
        return;
    }
    if (message.frameInfo.isMainFrame) {
        if (tab.mainDocument && ![tab.mainDocument isEqual:key]) ForgetFrame(tab,tab.mainDocument);
        tab.mainDocument = key;
        tab.framesDropped = NO;
    } else if (tab.documents.count >= 256) {
        tab.framesDropped = YES;
        return;
    }
    tab.documents[key] = message.frameInfo;
}

// A serialized opaque origin ("null") never grants access to a peer. Use
// the effective security origin, including an inherited about:srcdoc origin.
static NSString *FrameOrigin(WKFrameInfo *frame, NSString *reported) {
    if (!reported.length || [reported isEqual:@"null"]) return @"";
    WKSecurityOrigin *origin = frame.securityOrigin;
    NSString *scheme = origin.protocol.lowercaseString, *host = origin.host.lowercaseString;
    if (!host.length || (![scheme isEqual:@"http"] && ![scheme isEqual:@"https"])) return @"";
    if ([host containsString:@":"] && ![host hasPrefix:@"["]) host = [NSString stringWithFormat:@"[%@]", host];
    NSString *tuple = [NSString stringWithFormat:@"%@://%@",scheme,host];
    if (origin.port && origin.port != ([scheme isEqual:@"https"] ? 443 : 80))
        tuple = [tuple stringByAppendingFormat:@":%ld",(long)origin.port];
    return [tuple isEqual:reported] ? tuple : @"";
}

static NSComparisonResult ComparePaths(NSArray<NSNumber *> *a, NSArray<NSNumber *> *b) {
    for (NSUInteger i=0; i<MIN(a.count,b.count); i++) {
        NSComparisonResult order = [a[i] compare:b[i]];
        if (order != NSOrderedSame) return order;
    }
    return [@(a.count) compare:@(b.count)];
}

// Recompute ancestry from live WindowProxy identities. Same-named siblings,
// redirects and dynamically reordered frames need no guessing by URL.
static void ReadFrameTree(BNKTab *tab, Object args, Reply done) {
    NSString *root = tab.mainDocument;
    if (!root || !tab.documents[root]) return done(MissingFrame());
    NSDictionary<NSString *, WKFrameInfo *> *pending = tab.documents.copy;
    NSMutableDictionary<NSArray *, NSDictionary *> *byPath = [NSMutableDictionary dictionary];
    NSString *shared = args[@"sharedOrigin"];
    NSUInteger limit = MIN(128,MAX(1,[args[@"maxFrames"] ?: @32 unsignedIntegerValue]));
    __block NSUInteger remaining = pending.count;
    __block BOOL partial = tab.framesDropped;
    for (NSString *key in pending) {
        WKFrameInfo *frame = pending[key];
        [tab.web callAsyncJavaScript:@"return globalThis.__bnkFrame?.describe(key) ?? null"
                           arguments:@{@"key":key} inFrame:frame inContentWorld:WKContentWorld.defaultClientWorld
                   completionHandler:^(id value, NSError *error) {
            if (![root isEqual:tab.mainDocument]) {
                if (!--remaining) done(MissingFrame());
                return;
            }
            NSDictionary *info = [value isKindOfClass:NSDictionary.class] ? value : nil;
            NSArray *path = info[@"path"];
            if (!error && path && ((path.count == 0) == frame.isMainFrame) && tab.documents[key] == frame) {
                if (byPath[path]) partial = YES;
                else byPath[path] = @{@"id":key, @"info":info, @"origin":FrameOrigin(frame,info[@"origin"])};
            } else if (tab.documents[key] == frame) {
                if (error.code == WKErrorJavaScriptInvalidFrameTarget || (!error && !info)) ForgetFrame(tab,key);
                partial = YES;
            }
            if (--remaining) return;
            NSDictionary *main = byPath[@[]];
            if (!main || ![main[@"id"] isEqual:root]) return done(MissingFrame());
            NSString *top = main[@"origin"];
            if (shared && (!top.length || ![shared isEqual:top])) return done(Problem(@"origin_changed",@"The shared origin changed."));
            NSArray *ordered = [byPath.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
                return ComparePaths(a,b);
            }];
            NSUInteger expected = 1, size = 0;
            NSMutableArray *frames = [NSMutableArray array];
            NSMutableDictionary *routes = [NSMutableDictionary dictionary];
            for (NSArray *indices in ordered) {
                NSDictionary *doc = byPath[indices], *meta = doc[@"info"];
                NSString *identifier = doc[@"id"], *origin = doc[@"origin"];
                BOOL primary = !indices.count;
                NSArray *parentPath = primary ? nil : [indices subarrayWithRange:NSMakeRange(0,indices.count-1)];
                NSString *parent = primary ? nil : byPath[parentPath][@"id"];
                if (!primary && (!parent || !routes[parent])) { partial = YES; continue; }
                BOOL same = top.length && [origin isEqual:top];
                BOOL readable = (origin.length && (!shared || same)) || (primary && !shared);
                NSString *relation = !origin.length ? @"opaque" : (same ? @"same-origin" : @"cross-origin");
                // A personal grant is scoped to just one origin. Even the
                // third-party URL, name and title can contain personal data.
                BOOL reveal = !shared || readable;
                NSDictionary *row = @{@"frame_id":identifier, @"parent_frame_id":parent ?: NSNull.null,
                    @"name":reveal ? meta[@"name"] : @"", @"url":reveal ? meta[@"url"] : @"",
                    @"origin":reveal ? origin : @"", @"is_main":@(primary), @"relation":relation,
                    @"is_same_origin_as_top":@(same), @"accessible":@(readable)};
                routes[identifier] = @{@"row":row, @"path":indices};
                expected += [meta[@"children"] unsignedIntegerValue];
                size += Encoded(row).length + 1;
                if (frames.count < limit && size < 960000) [frames addObject:row];
            }
            NSString *wanted = args[@"frameId"];
            if (wanted) {
                NSDictionary *route = routes[wanted];
                if (!route) return done(MissingFrame());
                if (![route[@"row"][@"accessible"] boolValue])
                    return done(Problem(@"origin_changed", @"The frame is outside the allowed web origin."));
                tab.frameRoutes = routes;
                return done(@{@"frame":route[@"row"]});
            }
            done(@{@"tab_id":tab.key, @"frames":frames, @"truncated":(partial || expected > frames.count) ? @YES : @NO});
        }];
    }
}
