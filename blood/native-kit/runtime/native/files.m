#import "tab.h"
#include <fcntl.h>
#include <sys/stat.h>

// Referenced from the lifecycle unit so static consumers pull in the delegate category.
void BNKCancelTransfers(BNKTab *tab) { [tab cancelTransfers]; }

static NSMutableDictionary<NSString *, NSNumber *> *MediaPermissionMemory;

static NSString *PermissionKindName(WKMediaCaptureType type) {
    switch (type) {
        case WKMediaCaptureTypeCamera: return @"camera";
        case WKMediaCaptureTypeMicrophone: return @"microphone";
        case WKMediaCaptureTypeCameraAndMicrophone: return @"cameraAndMicrophone";
        default: return @"media";
    }
}

static NSString *PermissionKindLabel(NSString *kind) {
    if ([kind isEqualToString:@"camera"]) return @"camera";
    if ([kind isEqualToString:@"microphone"]) return @"microphone";
    if ([kind isEqualToString:@"cameraAndMicrophone"]) return @"camera and microphone";
    return @"media capture";
}

static NSString *PermissionOriginString(WKSecurityOrigin *origin) {
    NSString *scheme = origin.protocol ?: @"";
    NSString *host = origin.host ?: @"";
    if (!scheme.length || !host.length) return @"";
    NSString *out = [NSString stringWithFormat:@"%@://%@", scheme, host];
    NSInteger port = origin.port;
    BOOL defaultPort = ([scheme isEqualToString:@"https"] && port == 443) || ([scheme isEqualToString:@"http"] && port == 80);
    if (port > 0 && !defaultPort) out = [out stringByAppendingFormat:@":%ld", (long)port];
    return out;
}

static void PreservePermissionStore(NSString *path, NSData *data) {
    if (!path.length || !data.length) return;
    NSString *dir = path.stringByDeletingLastPathComponent;
    NSString *name = path.lastPathComponent;
    NSString *stem = name.stringByDeletingPathExtension;
    NSString *ext = name.pathExtension.length ? name.pathExtension : @"json";
    NSUInteger n = 1;
    while (n < 1000) {
        NSString *leaf = [NSString stringWithFormat:@"%@.recovery-%lu.%@", stem, (unsigned long)n, ext];
        NSString *candidate = [dir stringByAppendingPathComponent:leaf];
        if (![NSFileManager.defaultManager fileExistsAtPath:candidate]) {
            if ([data writeToFile:candidate atomically:YES]) {
                [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:candidate error:nil];
            }
            return;
        }
        n++;
    }
}

static NSMutableDictionary *ReadPermissionStore(NSString *path) {
    NSMutableDictionary *fresh = [NSMutableDictionary dictionaryWithDictionary:@{@"schemaVersion": @1, @"scopes": [NSMutableDictionary dictionary]}];
    if (!path.length) return fresh;
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return fresh;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return fresh;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:NSDictionary.class] || ![obj[@"scopes"] isKindOfClass:NSDictionary.class] || ![obj[@"schemaVersion"] isKindOfClass:NSNumber.class] || [obj[@"schemaVersion"] integerValue] != 1) {
        PreservePermissionStore(path, data);
        return fresh;
    }
    return [obj mutableCopy];
}

static NSNumber *PermissionLookup(BNKTab *tab, NSString *origin, NSString *kind) {
    NSString *scope = tab.permissionScope.length ? tab.permissionScope : @"private";
    if (!tab.permissionStore.length || [scope isEqualToString:@"private"]) {
        NSString *key = [NSString stringWithFormat:@"%@|%@|%@", scope, origin, kind];
        return MediaPermissionMemory[key];
    }
    NSDictionary *root = ReadPermissionStore(tab.permissionStore);
    NSDictionary *scopes = root[@"scopes"];
    NSDictionary *origins = [scopes[scope] isKindOfClass:NSDictionary.class] ? scopes[scope] : nil;
    NSDictionary *kinds = [origins[origin] isKindOfClass:NSDictionary.class] ? origins[origin] : nil;
    NSString *decision = [kinds[kind] isKindOfClass:NSString.class] ? kinds[kind] : @"";
    if ([decision isEqualToString:@"allowed"]) return @YES;
    if ([decision isEqualToString:@"denied"]) return @NO;
    return nil;
}

static void PermissionRemember(BNKTab *tab, NSString *origin, NSString *kind, BOOL allowed) {
    if (!origin.length || !kind.length) return;
    NSString *scope = tab.permissionScope.length ? tab.permissionScope : @"private";
    if (!tab.permissionStore.length || [scope isEqualToString:@"private"]) {
        if (!MediaPermissionMemory) MediaPermissionMemory = [NSMutableDictionary dictionary];
        NSString *key = [NSString stringWithFormat:@"%@|%@|%@", scope, origin, kind];
        MediaPermissionMemory[key] = @(allowed);
        return;
    }
    NSMutableDictionary *root = ReadPermissionStore(tab.permissionStore);
    NSMutableDictionary *scopes = [root[@"scopes"] isKindOfClass:NSDictionary.class] ? [root[@"scopes"] mutableCopy] : [NSMutableDictionary dictionary];
    NSMutableDictionary *origins = [scopes[scope] isKindOfClass:NSDictionary.class] ? [scopes[scope] mutableCopy] : [NSMutableDictionary dictionary];
    NSMutableDictionary *kinds = [origins[origin] isKindOfClass:NSDictionary.class] ? [origins[origin] mutableCopy] : [NSMutableDictionary dictionary];
    kinds[kind] = allowed ? @"allowed" : @"denied";
    origins[origin] = kinds;
    scopes[scope] = origins;
    root[@"scopes"] = scopes;
    root[@"schemaVersion"] = @1;
    NSData *data = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
    if (!data) return;
    if ([data writeToFile:tab.permissionStore options:NSDataWritingAtomic error:nil]) {
        [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:tab.permissionStore error:nil];
    }
}

@implementation BNKTab (Files)
- (Object)pendingDialog {
    if (!self.dialogId.length) return nil;
    return @{@"id": self.dialogId, @"kind": self.dialogKind ?: @"alert", @"message": self.dialogMessage ?: @"", @"default_text": self.dialogDefaultText ?: @""};
}

- (void)beginDialog:(NSString *)kind message:(NSString *)message defaultText:(NSString *)defaultText handler:(void (^)(BOOL, NSString *))handler {
    if (self.dialogId.length) {
        void (^previous)(BOOL, NSString *) = self.dialogCompletion;
        self.dialogCompletion = nil;
        if (previous) previous(NO, @"");
    }
    self.dialogId = NSUUID.UUID.UUIDString;
    self.dialogKind = kind;
    self.dialogMessage = message ?: @"";
    self.dialogDefaultText = defaultText ?: @"";
    self.dialogCompletion = handler;
    [self event:@"dialog.opened" data:[self pendingDialog]];
    NSWindow *host = self.web.window;
    if (!host || !host.isVisible || host.attachedSheet) return;
    NSAlert *alert = [[NSAlert alloc] init];
    if ([kind isEqualToString:@"beforeunload"]) alert.messageText = @"Leave page?";
    else if ([kind isEqualToString:@"prompt"]) alert.messageText = @"Page prompt";
    else if ([kind isEqualToString:@"confirm"]) alert.messageText = @"Page confirmation";
    else alert.messageText = @"Page alert";
    alert.informativeText = self.dialogMessage;
    NSTextField *field = nil;
    if ([kind isEqualToString:@"prompt"]) {
        field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
        field.stringValue = self.dialogDefaultText ?: @"";
        alert.accessoryView = field;
    }
    if ([kind isEqualToString:@"alert"]) {
        [alert addButtonWithTitle:@"OK"];
    } else if ([kind isEqualToString:@"beforeunload"]) {
        [alert addButtonWithTitle:@"Leave"];
        [alert addButtonWithTitle:@"Stay"];
    } else {
        [alert addButtonWithTitle:@"OK"];
        [alert addButtonWithTitle:@"Cancel"];
    }
    self.dialogAlert = alert;
    NSString *dialogId = self.dialogId;
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        if (![self.dialogId isEqualToString:dialogId]) return;
        BOOL accepted = response == NSAlertFirstButtonReturn;
        NSString *text = field ? field.stringValue : @"";
        [self resolveDialog:dialogId accept:accepted text:text];
    }];
}

- (BOOL)resolveDialog:(NSString *)dialogId accept:(BOOL)accept text:(NSString *)text {
    if (!dialogId.length || ![self.dialogId isEqualToString:dialogId]) return NO;
    void (^handler)(BOOL, NSString *) = self.dialogCompletion;
    NSAlert *alert = self.dialogAlert;
    NSString *kind = self.dialogKind;
    NSString *fallback = self.dialogDefaultText;
    self.dialogId = nil;
    self.dialogKind = nil;
    self.dialogMessage = nil;
    self.dialogDefaultText = nil;
    self.dialogCompletion = nil;
    self.dialogAlert = nil;
    NSString *value = text ?: (fallback ?: @"");
    if (handler) handler(accept, value);
    if (alert && alert.window.sheetParent) [alert.window.sheetParent endSheet:alert.window returnCode:NSModalResponseCancel];
    [self event:@"dialog.closed" data:@{@"id": dialogId, @"kind": kind ?: @"alert", @"accepted": @(accept)}];
    return YES;
}

- (void)webView:(WKWebView *)view runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))completionHandler {
    (void)view; (void)frame;
    [self beginDialog:@"alert" message:message defaultText:@"" handler:^(BOOL accepted, NSString *text) {
        (void)accepted; (void)text;
        completionHandler();
    }];
}

- (void)webView:(WKWebView *)view runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completionHandler {
    (void)view; (void)frame;
    [self beginDialog:@"confirm" message:message defaultText:@"" handler:^(BOOL accepted, NSString *text) {
        (void)text;
        completionHandler(accepted);
    }];
}

- (void)webView:(WKWebView *)view runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)defaultText initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString *))completionHandler {
    (void)view; (void)frame;
    [self beginDialog:@"prompt" message:prompt defaultText:defaultText handler:^(BOOL accepted, NSString *text) {
        completionHandler(accepted ? (text ?: @"") : nil);
    }];
}

- (void)webView:(WKWebView *)view runBeforeUnloadConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completionHandler {
    (void)view; (void)frame;
    [self beginDialog:@"beforeunload" message:message defaultText:@"" handler:^(BOOL accepted, NSString *text) {
        (void)text;
        completionHandler(accepted);
    }];
}

- (void)finishOpenPanel:(NSArray<NSURL *> *)urls {
    void (^completion)(NSArray<NSURL *> *) = self.openPanelCompletion;
    NSString *sid = self.fileSurfaceId;
    NSOpenPanel *panel = self.openPanel;
    self.openPanelCompletion = nil;
    self.fileSurfaceId = nil;
    self.openPanel = nil;
    if (completion) completion(urls);
    if (panel && panel.sheetParent) [panel.sheetParent endSheet:panel returnCode:NSModalResponseCancel];
    if (sid.length) [self event:@"surface.closed" data:@{@"id": sid, @"kind": @"file_chooser"}];
}

- (void)finishAuth:(NSURLSessionAuthChallengeDisposition)disposition credential:(NSURLCredential *)credential {
    void (^completion)(NSURLSessionAuthChallengeDisposition, NSURLCredential *) = self.authCompletion;
    NSString *sid = self.authSurfaceId;
    NSAlert *alert = self.authAlert;
    self.authCompletion = nil;
    self.authSurfaceId = nil;
    self.authChallenge = nil;
    self.authAlert = nil;
    if (completion) completion(disposition, credential);
    if (alert && alert.window.sheetParent) [alert.window.sheetParent endSheet:alert.window returnCode:NSModalResponseCancel];
    if (sid.length) [self event:@"surface.closed" data:@{@"id": sid, @"kind": @"http_auth"}];
}

- (NSArray *)pendingSurfaces {
    NSMutableArray *out = [NSMutableArray array];
    Object dialog = [self pendingDialog];
    if (dialog) [out addObject:@{@"id": dialog[@"id"], @"kind": @"dialog", @"dialog_kind": dialog[@"kind"], @"owner": @"agent", @"blocking": @YES, @"detail": dialog[@"kind"]}];
    if (self.fileSurfaceId.length) [out addObject:@{@"id": self.fileSurfaceId, @"kind": @"file_chooser", @"owner": @"person", @"blocking": @YES, @"detail": @"Choose a file"}];
    if (self.authSurfaceId.length) [out addObject:@{@"id": self.authSurfaceId, @"kind": @"http_auth", @"owner": @"person", @"blocking": @YES, @"detail": self.authChallenge.protectionSpace.realm ?: @"Sign in"}];
    if (self.mediaSurfaceId.length) [out addObject:@{@"id": self.mediaSurfaceId, @"kind": @"permission", @"owner": @"person", @"blocking": @YES, @"detail": [NSString stringWithFormat:@"Allow %@ for %@", PermissionKindLabel(self.mediaKind), self.mediaOrigin ?: @""], @"permission_kind": self.mediaKind ?: @"media", @"origin": self.mediaOrigin ?: @""}];
    return out;
}

- (BOOL)cancelSurface:(NSString *)surfaceId {
    if (!surfaceId.length) return NO;
    if (self.fileSurfaceId.length && [self.fileSurfaceId isEqualToString:surfaceId]) {
        [self finishOpenPanel:nil];
        return YES;
    }
    if (self.authSurfaceId.length && [self.authSurfaceId isEqualToString:surfaceId]) {
        [self finishAuth:NSURLSessionAuthChallengeCancelAuthenticationChallenge credential:nil];
        return YES;
    }
    if (self.mediaSurfaceId.length && [self.mediaSurfaceId isEqualToString:surfaceId]) {
        [self finishMedia:NO remember:NO];
        return YES;
    }
    return NO;
}

- (void)webView:(WKWebView *)view requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
        initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type decisionHandler:(void (^)(WKPermissionDecision))decide {
    (void)view; (void)frame;
    NSString *originString = PermissionOriginString(origin);
    NSString *kind = PermissionKindName(type);
    if (!originString.length || !kind.length) {
        decide(WKPermissionDecisionDeny);
        return;
    }
    NSNumber *known = PermissionLookup(self, originString, kind);
    if (known) {
        decide(known.boolValue ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
        return;
    }
    if (self.mediaSurfaceId.length) [self finishMedia:NO remember:NO];
    self.mediaSurfaceId = [NSString stringWithFormat:@"ns_%@", NSUUID.UUID.UUIDString];
    self.mediaOrigin = originString;
    self.mediaKind = kind;
    self.mediaCompletion = ^(BOOL allowed) {
        decide(allowed ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
    };
    NSString *detail = [NSString stringWithFormat:@"Allow %@ for %@", PermissionKindLabel(kind), originString];
    [self event:@"surface.opened" data:@{@"id": self.mediaSurfaceId, @"kind": @"permission", @"owner": @"person", @"blocking": @YES, @"detail": detail, @"permission_kind": kind, @"origin": originString}];
    [self presentMediaAlert];
}

- (void)presentMediaAlert {
    if (!self.mediaSurfaceId.length || self.mediaAlert) return;
    NSWindow *host = self.web.window;
    if (!host || !host.isVisible || host.attachedSheet) {
        __weak BNKTab *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BNKTab *strongSelf = weakSelf;
            if (strongSelf && strongSelf.mediaSurfaceId.length && !strongSelf.mediaAlert) [strongSelf presentMediaAlert];
        });
        return;
    }
    NSString *kind = self.mediaKind ?: @"media";
    NSString *origin = self.mediaOrigin ?: @"";
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"Allow %@?", PermissionKindLabel(kind)];
    alert.informativeText = [NSString stringWithFormat:@"%@ requests access to the %@. Your choice is remembered for this %@.", origin, PermissionKindLabel(kind), (self.permissionScope.length && ![self.permissionScope isEqualToString:@"private"]) ? @"profile" : @"private session"];
    [alert addButtonWithTitle:@"Deny"];
    [alert addButtonWithTitle:@"Allow"];
    self.mediaAlert = alert;
    NSString *sid = self.mediaSurfaceId;
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        if (![self.mediaSurfaceId isEqualToString:sid]) return;
        [self finishMedia:response == NSAlertSecondButtonReturn remember:YES];
    }];
}

- (void)finishMedia:(BOOL)allowed remember:(BOOL)remember {
    void (^completion)(BOOL) = self.mediaCompletion;
    NSString *sid = self.mediaSurfaceId;
    NSAlert *alert = self.mediaAlert;
    NSString *origin = self.mediaOrigin;
    NSString *kind = self.mediaKind;
    self.mediaCompletion = nil;
    self.mediaSurfaceId = nil;
    self.mediaOrigin = nil;
    self.mediaKind = nil;
    self.mediaAlert = nil;
    if (remember && origin.length && kind.length) PermissionRemember(self, origin, kind, allowed);
    if (alert && alert.window.sheetParent) [alert.window.sheetParent endSheet:alert.window returnCode:NSModalResponseCancel];
    if (completion) completion(allowed);
    if (sid.length) [self event:@"surface.closed" data:@{@"id": sid, @"kind": @"permission", @"allowed": @(allowed)}];
}
- (void)acceptDownload:(WKDownload *)download {
    download.delegate = self;
}
- (NSString *)uniqueDownloadFileName:(NSString *)suggested {
    NSString *name = suggested.lastPathComponent ?: @"";
    NSCharacterSet *bad = NSCharacterSet.controlCharacterSet;
    name = [[name componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@""];
    if (!name.length || [name isEqual:@"."] || [name isEqual:@".."]) name = @"download";
    if (name.length > 180) {
        NSString *ext = name.pathExtension;
        NSString *stem = name.stringByDeletingPathExtension;
        if (ext.length > 0 && ext.length <= 16) {
            NSUInteger maxStem = 180 - ext.length - 1;
            if (maxStem < 1) maxStem = 1;
            name = [[[stem substringToIndex:MIN(stem.length, maxStem)] stringByAppendingString:@"."] stringByAppendingString:ext];
        } else {
            name = [name substringToIndex:180];
        }
    }
    NSString *candidate = name;
    NSString *stem = name.stringByDeletingPathExtension;
    NSString *ext = name.pathExtension;
    NSUInteger n = 1;
    while ([NSFileManager.defaultManager fileExistsAtPath:[self.downloadDirectory stringByAppendingPathComponent:candidate]]) {
        candidate = ext.length ? [NSString stringWithFormat:@"%@ (%lu).%@", stem, (unsigned long)n, ext]
                               : [NSString stringWithFormat:@"%@ (%lu)", stem, (unsigned long)n];
        n++;
    }
    return candidate;
}
- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response
        suggestedFilename:(NSString *)filename completionHandler:(void (^)(NSURL *))complete {
    if (!self.downloadDirectory || !Permitted(response.URL,self.origin,self.local)) return complete(nil);
    if (!self.downloadMeta) self.downloadMeta = [NSMutableDictionary dictionary];
    // Never interpret a server-supplied filename as a destination path.
    NSString *fileName = [self uniqueDownloadFileName:filename];
    NSString *destPath = [self.downloadDirectory stringByAppendingPathComponent:fileName];
    long long expected = response.expectedContentLength;
    if (expected < 0) expected = 0;
    NSMutableDictionary *meta = [NSMutableDictionary dictionaryWithDictionary:@{
        @"id": NSUUID.UUID.UUIDString,
        @"path": destPath,
        @"fileName": fileName,
        @"suggestedName": filename ?: @"",
        @"sourceURL": response.URL.absoluteString ?: @"",
        @"totalBytes": @(expected),
        @"startedAt": @([[NSDate date] timeIntervalSince1970])
    }];
    self.downloads[destPath] = download;
    self.downloadMeta[destPath] = meta;
    [self event:@"download.started" data:meta];
    complete([NSURL fileURLWithPath:destPath]);
}
- (NSArray *)activeDownloads {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *path in self.downloads.allKeys) {
        WKDownload *download = self.downloads[path];
        NSMutableDictionary *meta = [NSMutableDictionary dictionaryWithDictionary:self.downloadMeta[path] ?: @{
            @"id": NSUUID.UUID.UUIDString,
            @"path": path,
            @"fileName": path.lastPathComponent ?: @"Download",
            @"sourceURL": download.originalRequest.URL.absoluteString ?: @"",
            @"totalBytes": @0,
            @"startedAt": @([[NSDate date] timeIntervalSince1970])
        }];
        NSProgress *progress = download.progress;
        long long total = progress.totalUnitCount > 0 ? progress.totalUnitCount : [meta[@"totalBytes"] longLongValue];
        long long received = progress.completedUnitCount;
        NSNumber *onDisk = nil;
        [[NSURL fileURLWithPath:path] getResourceValue:&onDisk forKey:NSURLFileSizeKey error:nil];
        if (onDisk && onDisk.longLongValue > received) received = onDisk.longLongValue;
        if (total < received) total = received;
        if (total <= 0) total = [meta[@"totalBytes"] longLongValue];
        if (received < 0) received = 0;
        if (total < 0) total = 0;
        meta[@"state"] = @"receiving";
        meta[@"receivedBytes"] = @(received);
        meta[@"totalBytes"] = @(total);
        [out addObject:meta];
    }
    return out;
}
- (BOOL)cancelDownload:(NSString *)key {
    for (NSString *path in self.downloads.allKeys) {
        WKDownload *download = self.downloads[path];
        NSDictionary *meta = self.downloadMeta[path];
        if (![path isEqualToString:key] && !(meta && [meta[@"id"] isEqual:key])) continue;
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:meta ?: @{
            @"id": key,
            @"path": path,
            @"fileName": path.lastPathComponent ?: @"Download"
        }];
        [self.downloads removeObjectForKey:path];
        [self.downloadMeta removeObjectForKey:path];
        download.delegate = nil;
        [download cancel:^(NSData *data) { (void)data; [NSFileManager.defaultManager removeItemAtPath:path error:nil]; }];
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        info[@"path"] = path;
        info[@"state"] = @"canceled";
        info[@"finishedAt"] = @([[NSDate date] timeIntervalSince1970]);
        [self event:@"download.canceled" data:info];
        return YES;
    }
    return NO;
}
- (void)downloadDidFinish:(WKDownload *)download {
    NSString *path = [self.downloads allKeysForObject:download].firstObject;
    if (!path) return;
    [self.downloads removeObjectForKey:path];
    NSMutableDictionary *meta = [NSMutableDictionary dictionaryWithDictionary:self.downloadMeta[path] ?: @{
        @"id": NSUUID.UUID.UUIDString,
        @"path": path,
        @"fileName": path.lastPathComponent ?: @"Download",
        @"sourceURL": download.originalRequest.URL.absoluteString ?: @"",
        @"totalBytes": @0,
        @"startedAt": @([[NSDate date] timeIntervalSince1970])
    }];
    [self.downloadMeta removeObjectForKey:path];
    NSNumber *size = nil;
    [[NSURL fileURLWithPath:path] getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    long long bytes = size ? size.longLongValue : [meta[@"receivedBytes"] longLongValue];
    long long total = [meta[@"totalBytes"] longLongValue];
    if (bytes < [meta[@"receivedBytes"] longLongValue]) bytes = [meta[@"receivedBytes"] longLongValue];
    if (total < bytes) total = bytes;
    meta[@"path"] = path;
    meta[@"state"] = @"completed";
    meta[@"receivedBytes"] = @(MAX((long long)0, bytes));
    meta[@"totalBytes"] = @(MAX((long long)0, total));
    meta[@"finishedAt"] = @([[NSDate date] timeIntervalSince1970]);
    [self event:@"download.finished" data:meta];
}
- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)data {
    (void)data;
    NSString *path = [self.downloads allKeysForObject:download].firstObject;
    if (!path) {
        [self event:@"download.failed" data:Failure(error.localizedDescription)];
        return;
    }
    NSMutableDictionary *meta = [NSMutableDictionary dictionaryWithDictionary:self.downloadMeta[path] ?: @{
        @"id": NSUUID.UUID.UUIDString,
        @"path": path,
        @"fileName": path.lastPathComponent ?: @"Download",
        @"sourceURL": download.originalRequest.URL.absoluteString ?: @"",
        @"totalBytes": @0,
        @"startedAt": @([[NSDate date] timeIntervalSince1970])
    }];
    [self.downloads removeObjectForKey:path];
    [self.downloadMeta removeObjectForKey:path];
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    meta[@"path"] = path;
    meta[@"state"] = @"failed";
    meta[@"error"] = error.localizedDescription ?: @"Download failed";
    meta[@"finishedAt"] = @([[NSDate date] timeIntervalSince1970]);
    [self event:@"download.failed" data:meta];
}
- (void)cancelTransfers {
    if (self.dialogCompletion) {
        void (^handler)(BOOL, NSString *) = self.dialogCompletion;
        NSAlert *alert = self.dialogAlert;
        self.dialogCompletion = nil;
        self.dialogId = nil;
        self.dialogKind = nil;
        self.dialogMessage = nil;
        self.dialogDefaultText = nil;
        self.dialogAlert = nil;
        if (handler) handler(NO, @"");
        if (alert && alert.window.sheetParent) [alert.window.sheetParent endSheet:alert.window returnCode:NSModalResponseCancel];
    }
    if (self.openPanelCompletion) {
        void (^handler)(NSArray<NSURL *> *) = self.openPanelCompletion;
        NSOpenPanel *panel = self.openPanel;
        self.openPanelCompletion = nil;
        self.fileSurfaceId = nil;
        self.openPanel = nil;
        if (handler) handler(nil);
        if (panel && panel.sheetParent) [panel.sheetParent endSheet:panel returnCode:NSModalResponseCancel];
    }
    if (self.authCompletion) {
        void (^handler)(NSURLSessionAuthChallengeDisposition, NSURLCredential *) = self.authCompletion;
        NSAlert *alert = self.authAlert;
        self.authCompletion = nil;
        self.authSurfaceId = nil;
        self.authChallenge = nil;
        self.authAlert = nil;
        if (handler) handler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
        if (alert && alert.window.sheetParent) [alert.window.sheetParent endSheet:alert.window returnCode:NSModalResponseCancel];
    }
    if (self.mediaCompletion) [self finishMedia:NO remember:NO];
    for (NSString *path in self.downloads.allKeys) {
        WKDownload *download = self.downloads[path];
        download.delegate = nil;
        [download cancel:^(NSData *data) { (void)data; [NSFileManager.defaultManager removeItemAtPath:path error:nil]; }];
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
    [self.downloads removeAllObjects];
    [self.downloadMeta removeAllObjects];
    for (NSURL *url in self.uploads) [NSFileManager.defaultManager removeItemAtURL:url error:nil];
}
- (Object)prepareUpload:(NSString *)name {
    if (!self.uploadRoot || !name.length || ![name.lastPathComponent isEqual:name] || [name containsString:@"/"] || self.uploads.count >= 32)
        return Problem(@"policy",@"Choose a single file within uploadRoot");
    int root = open(self.uploadRoot.fileSystemRepresentation,O_DIRECTORY | O_NOFOLLOW | O_RDONLY);
    if (root < 0) return Failure(@"Cannot open upload root");
    int fd = openat(root,name.fileSystemRepresentation,O_NOFOLLOW | O_RDONLY | O_NONBLOCK);
    close(root);
    if (fd < 0) return Failure(@"Cannot open upload file");
    NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    struct stat st;
    if (fstat(fd,&st) || !S_ISREG(st.st_mode) || st.st_size > 16777216) return Failure(@"Expected a regular file up to 16 MiB");
    NSData *bytes = [file readDataUpToLength:16777217 error:nil];
    if (!bytes || bytes.length != (NSUInteger)st.st_size) return Failure(@"Cannot read upload file");
    NSURL *dir = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    if (![NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:nil])
        return Failure(@"Cannot stage file");
    [self.uploads addObject:dir];
    NSURL *target = [dir URLByAppendingPathComponent:name];
    if (![bytes writeToURL:target options:NSDataWritingWithoutOverwriting error:nil]) return Failure(@"Cannot stage file");
    self.upload = target;
    return nil;
}
- (void)webView:(WKWebView *)view runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters
        initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> *))complete {
    NSURL *file = self.upload;
    Reply reply = self.uploadReply;
    if (reply || file) {
        if (!reply || !file || !frame.isMainFrame || parameters.allowsDirectories ||
            !Permitted(frame.request.URL,self.origin,self.local)) return complete(nil);
        self.upload = nil;
        complete(@[file]);
        reply(@{@"value":@YES,@"dispatch":@"responder"});
        return;
    }
    if (!frame.isMainFrame || !Permitted(frame.request.URL,self.origin,self.local) || self.fileSurfaceId.length) return complete(nil);
    self.fileSurfaceId = [NSString stringWithFormat:@"ns_%@", NSUUID.UUID.UUIDString];
    self.openPanelCompletion = complete;
    [self event:@"surface.opened" data:@{@"id":self.fileSurfaceId,@"kind":@"file_chooser",@"owner":@"person",@"blocking":@YES}];
    NSWindow *host = self.web.window;
    if (!host || !host.isVisible || host.attachedSheet) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = !parameters.allowsDirectories;
    panel.canChooseDirectories = parameters.allowsDirectories;
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection;
    self.openPanel = panel;
    NSString *sid = self.fileSurfaceId;
    [panel beginSheetModalForWindow:host completionHandler:^(NSModalResponse result) {
        if (![self.fileSurfaceId isEqualToString:sid]) return;
        NSArray<NSURL *> *urls = result == NSModalResponseOK ? panel.URLs : nil;
        [self finishOpenPanel:urls];
    }];
}

- (void)webView:(WKWebView *)webView didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
        completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
    (void)webView;
    if ([challenge.protectionSpace.authenticationMethod isEqual:NSURLAuthenticationMethodServerTrust]) {
        return completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
    }
    if (self.authSurfaceId.length) return completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
    self.authChallenge = challenge;
    self.authCompletion = completionHandler;
    self.authSurfaceId = [NSString stringWithFormat:@"ns_%@", NSUUID.UUID.UUIDString];
    NSString *realm = challenge.protectionSpace.realm ?: @"sign-in";
    [self event:@"surface.opened" data:@{@"id":self.authSurfaceId,@"kind":@"http_auth",@"owner":@"person",@"blocking":@YES,@"detail":realm}];
    NSWindow *host = self.web.window;
    if (!host || !host.isVisible || host.attachedSheet) return;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Sign in";
    alert.informativeText = [NSString stringWithFormat:@"%@ requests credentials (%@).", challenge.protectionSpace.host ?: @"This site", realm];
    NSTextField *user = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 28, 280, 24)];
    user.placeholderString = @"Username";
    NSSecureTextField *pass = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    pass.placeholderString = @"Password";
    NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 280, 56)];
    [box addSubview:user];
    [box addSubview:pass];
    alert.accessoryView = box;
    [alert addButtonWithTitle:@"Sign In"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert.window setInitialFirstResponder:user];
    self.authAlert = alert;
    NSString *sid = self.authSurfaceId;
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        if (![self.authSurfaceId isEqualToString:sid]) return;
        if (response == NSAlertFirstButtonReturn) {
            NSURLCredential *cred = [NSURLCredential credentialWithUser:user.stringValue password:pass.stringValue persistence:NSURLCredentialPersistenceForSession];
            [self finishAuth:NSURLSessionAuthChallengeUseCredential credential:cred];
        } else {
            [self finishAuth:NSURLSessionAuthChallengeCancelAuthenticationChallenge credential:nil];
        }
    }];
}
@end
