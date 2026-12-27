#import "tab.h"
#include <errno.h>
#include <sys/file.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>

// Referenced from the lifecycle unit so static consumers pull in the delegate category.
void BNKCancelTransfers(BNKTab *tab) { [tab cancelTransfers]; }

BOOL BNKWithStoreLock(NSString *path, BOOL (^body)(void)) {
    if (!path.length) return NO;
    NSString *lock = [path stringByAppendingString:@".lock"];
    int fd = open(lock.fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return NO;
    BOOL ok = NO;
    if (flock(fd, LOCK_EX | LOCK_NB) == 0) {
        ok = body();
        flock(fd, LOCK_UN);
    }
    close(fd);
    return ok;
}

// Treat ENOENT separately from a symlink, a special file or a failed read.
// The bytes and length come from the same open file across atomic renames.
static BOOL ReadStore(NSString *path, NSUInteger limit, BOOL privateCopy, NSData **out) {
    *out = nil;
    if (!path.length) return NO;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return errno == ENOENT;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < 0 || (uint64_t)st.st_size > limit ||
        (privateCopy && ((st.st_mode & 0077) || st.st_nlink != 1))) {
        close(fd);
        return NO;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
    NSUInteger offset = 0;
    while (offset < data.length) {
        ssize_t n = read(fd, (uint8_t *)data.mutableBytes + offset, data.length - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        offset += (NSUInteger)n;
    }
    uint8_t extra;
    BOOL ok = offset == data.length && read(fd, &extra, 1) == 0;
    close(fd);
    if (ok) *out = data;
    return ok;
}

BOOL BNKReadStore(NSString *path, NSUInteger limit, NSData **out) {
    return ReadStore(path, limit, NO, out);
}

static BOOL InstallPrivateData(NSString *path, NSData *data, unsigned flags) {
    if (!path.length || !data) return NO;
    NSString *tmp = [path stringByAppendingFormat:@".%@", NSUUID.UUID.UUIDString];
    int fd = open(tmp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return NO;
    const uint8_t *bytes = data.bytes;
    size_t left = data.length;
    while (left) {
        ssize_t n = write(fd, bytes, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        bytes += n;
        left -= n;
    }
    BOOL ok = !left && fsync(fd) == 0;
    if (close(fd)) ok = NO;
    if (ok) ok = renamex_np(tmp.fileSystemRepresentation, path.fileSystemRepresentation, flags) == 0;
    if (!ok || flags == RENAME_SWAP) {
        int error = errno;
        unlink(tmp.fileSystemRepresentation);
        errno = error;
    }
    return ok;
}

BOOL BNKWritePrivateData(NSString *path, NSData *data) {
    return InstallPrivateData(path, data, 0);
}

// The provider creates an empty reply file and unlinks it on completion.
// A swap requires both names to exist at commit time, so even a withdrawal
// during fsync cannot leave a late answer on disk. Only AppKit sends replies.
BOOL BNKFillPrivateReply(NSString *path, NSData *data) {
    NSData *empty;
    return data.length && data.length <= 262144 && ReadStore(path, 0, YES, &empty) && empty &&
        InstallPrivateData(path, data, RENAME_SWAP);
}

// Withdraw only the provider-owned empty slot. The exclusive rename never
// replaces a prior cancellation marker and cannot recreate a withdrawn slot.
BOOL BNKDismissPrivateReply(NSString *path) {
    NSData *empty;
    if (!ReadStore(path, 0, YES, &empty) || !empty) return NO;
    NSString *cancelled = [path stringByAppendingString:@".cancelled"];
    return renamex_np(path.fileSystemRepresentation, cancelled.fileSystemRepresentation, RENAME_EXCL) == 0;
}

BOOL BNKPreserveStore(NSString *path, NSData *data) {
    if (!path.length || !data) return NO;
    NSString *stem = path.stringByDeletingPathExtension;
    for (NSUInteger n = 1; n < 1000; n++) {
        NSString *candidate = [NSString stringWithFormat:@"%@.recovery-%lu.json",stem,(unsigned long)n];
        NSData *prior;
        if (!ReadStore(candidate, data.length, YES, &prior)) continue;
        if ([prior isEqual:data]) return YES;
        if (prior) continue;
        if (InstallPrivateData(candidate, data, RENAME_EXCL)) return YES;
        if (errno != EEXIST) return NO;
    }
    return NO;
}

// Settings and WebKit use one permission store. Hold the same per-file lock
// across read, compare and replace, including when another process is active.
static NSMutableDictionary *PrivateDecisions;

static BOOL KnownPermission(NSString *kind) {
    return [@[@"camera", @"microphone", @"cameraAndMicrophone", @"geolocation"] containsObject:kind];
}

static NSString *PermissionKindName(WKMediaCaptureType type) {
    switch (type) {
        case WKMediaCaptureTypeCamera: return @"camera";
        case WKMediaCaptureTypeMicrophone: return @"microphone";
        case WKMediaCaptureTypeCameraAndMicrophone: return @"cameraAndMicrophone";
        default: return @"";
    }
}

NSString *BNKPermissionLabel(NSString *kind) {
    if ([kind isEqual:@"camera"]) return @"Camera";
    if ([kind isEqual:@"microphone"]) return @"Microphone";
    if ([kind isEqual:@"cameraAndMicrophone"]) return @"Camera and microphone";
    if ([kind isEqual:@"geolocation"]) return @"Location";
    return @"Site permission";
}

static NSString *WebsiteOriginString(NSString *scheme, NSString *host, NSInteger port) {
    scheme = scheme.lowercaseString;
    host = host.lowercaseString;
    if (![@[@"https", @"http"] containsObject:scheme] || !host.length || port < 0 || port > 65535) return @"";
    if ([host containsString:@":"] && ![host hasPrefix:@"["]) host = [NSString stringWithFormat:@"[%@]",host];
    NSString *out = [NSString stringWithFormat:@"%@://%@",scheme,host];
    if (port && port != ([scheme isEqual:@"https"] ? 443 : 80))
        out = [out stringByAppendingFormat:@":%ld",(long)port];
    return out;
}

static NSString *PermissionOriginString(WKSecurityOrigin *origin) {
    return WebsiteOriginString(origin.protocol, origin.host, origin.port);
}

static NSMutableDictionary *PermissionStore(NSString *path, BOOL recovering) {
    NSMutableDictionary *fresh = [@{@"schemaVersion": @1, @"scopes": @{}} mutableCopy];
    NSData *data;
    if (!BNKReadStore(path, 16 * 1024 * 1024, &data)) return nil;
    if (!data) return fresh;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    // A newer application may own this version, including its shape.
    if ([obj isKindOfClass:NSDictionary.class] && [obj[@"schemaVersion"] isKindOfClass:NSNumber.class] &&
        ![obj[@"schemaVersion"] isEqual:@1]) return nil;
    if ([obj isKindOfClass:NSDictionary.class] && [obj[@"scopes"] isKindOfClass:NSDictionary.class] &&
        [obj[@"schemaVersion"] isEqual:@1] && CFGetTypeID((__bridge CFTypeRef)obj[@"schemaVersion"]) != CFBooleanGetTypeID()) {
        BOOL valid = YES;
        for (NSString *scope in obj[@"scopes"]) {
            NSDictionary *origins = obj[@"scopes"][scope];
            if (![origins isKindOfClass:NSDictionary.class]) { valid = NO; break; }
            for (NSString *origin in origins) {
                NSDictionary *kinds = origins[origin];
                if (![kinds isKindOfClass:NSDictionary.class]) { valid = NO; break; }
                for (NSString *kind in kinds) {
                    if (KnownPermission(kind) && ![@[@"allowed", @"denied"] containsObject:kinds[kind]]) { valid = NO; break; }
                }
            }
        }
        if (valid) return [obj mutableCopy];
    }
    if (recovering && BNKPreserveStore(path, data)) return fresh;
    return nil;
}

static NSDictionary *PermissionOrigins(NSString *path, NSString *scope) {
    if ([scope isEqual:@"private"]) return PrivateDecisions ?: @{};
    if (!path.isAbsolutePath || !scope.length) return nil;
    NSDictionary *store = PermissionStore(path, NO);
    return store ? store[@"scopes"][scope] ?: @{} : nil;
}

NSArray *BNKSitePermissions(NSString *path, NSString *scope) {
    NSDictionary *origins = PermissionOrigins(path, scope);
    if (!origins) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *origin in [origins.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSDictionary *kinds = origins[origin];
        for (NSString *kind in [kinds.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            if (!KnownPermission(kind)) continue;
            [rows addObject:@{@"origin":origin, @"kind":kind, @"decision":kinds[kind]}];
        }
    }
    return rows;
}

NSString *const BNKSitePermissionChanged = @"BNKSitePermissionChanged";

static BOOL ChangePermissions(NSString *path, NSString *scope, NSArray *changes, BOOL clearing) {
    BOOL private = [scope isEqual:@"private"];
    if ((!private && (!path.isAbsolutePath || !scope.length)) || !changes.count) return NO;
    BOOL (^apply)(void) = ^BOOL{
        NSMutableDictionary *root = private ? nil : PermissionStore(path, !clearing);
        if (!private && !root) return NO;
        NSMutableDictionary *scopes = [root[@"scopes"] mutableCopy];
        NSMutableDictionary *origins = [(private ? PrivateDecisions : scopes[scope]) mutableCopy] ?: [NSMutableDictionary dictionary];
        for (NSDictionary *row in changes) {
            NSString *origin = row[@"origin"], *kind = row[@"kind"];
            if (!origin.length || !KnownPermission(kind)) return NO;
            NSMutableDictionary *kinds = [origins[origin] mutableCopy] ?: [NSMutableDictionary dictionary];
            if (clearing) {
                if (![kinds[kind] isEqual:row[@"decision"]]) return NO;
                [kinds removeObjectForKey:kind];
            } else {
                if (kinds[kind] && ![kinds[kind] isEqual:row[@"decision"]]) return NO;
                kinds[kind] = row[@"decision"];
            }
            if (kinds.count) origins[origin] = kinds; else [origins removeObjectForKey:origin];
        }
        if (private) { PrivateDecisions = origins; return YES; }
        if (origins.count) scopes[scope] = origins; else [scopes removeObjectForKey:scope];
        root[@"scopes"] = scopes;
        NSData *data = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
        return data.length <= 16 * 1024 * 1024 && BNKWritePrivateData(path, data);
    };
    BOOL ok = private ? apply() : BNKWithStoreLock(path, apply);
    if (ok) [NSNotificationCenter.defaultCenter postNotificationName:BNKSitePermissionChanged object:scope];
    return ok;
}

BOOL BNKForgetSitePermissions(NSString *path, NSString *scope, NSArray *displayed) {
    return ChangePermissions(path, scope, displayed, YES);
}

void BNKEndPrivateSession(void) {
    PrivateDecisions = nil;
    [NSNotificationCenter.defaultCenter postNotificationName:BNKSitePermissionChanged object:@"private"];
}

static NSString *PermissionScope(BNKTab *tab) {
    if (tab.permissionScope.length) return tab.permissionScope;
    return tab.persistent ? @"" : @"private";
}

static NSNumber *PermissionLookup(BNKTab *tab, NSString *origin, NSString *kind) {
    NSString *value = PermissionOrigins(tab.permissionStore, PermissionScope(tab))[origin][kind];
    if ([value isEqual:@"allowed"]) return @YES;
    if ([value isEqual:@"denied"]) return @NO;
    return nil;
}

static BOOL PermissionRemember(BNKTab *tab, NSString *origin, NSString *kind, BOOL allowed) {
    return ChangePermissions(tab.permissionStore, PermissionScope(tab),
        @[@{@"origin":origin, @"kind":kind, @"decision":allowed ? @"allowed" : @"denied"}], NO);
}

static NSString *ProtectionOrigin(NSURLProtectionSpace *space) {
    return space.isProxy ? @"" : WebsiteOriginString(space.protocol, space.host, space.port);
}

// Keep both directory handles until publication or cancellation. Even if a
// volume disappears or a different folder takes its place, cleanup can only
// touch this transfer's private file. Never unlink the public destination.
@interface BNKTransfer : NSObject {
    int _folder, _stage;
    NSString *_name, *_directory;
}
@property(nonatomic,strong) WKDownload *download;
@property(nonatomic,copy) NSDictionary *metadata;
- (instancetype)initWithDownload:(WKDownload *)download metadata:(NSDictionary *)metadata;
- (NSURL *)partialURL;
- (BOOL)readSize:(off_t *)size;
- (BOOL)publish:(NSString *)target;
- (void)discard;
@end

@implementation BNKTransfer
- (instancetype)initWithDownload:(WKDownload *)download metadata:(NSDictionary *)metadata {
    if (!(self = [super init])) return nil;
    _download = download;
    _metadata = metadata;
    _directory = [metadata[@"path"] stringByDeletingLastPathComponent];
    _name = [@".crab-" stringByAppendingString:metadata[@"id"]];
    _stage = -1;
    _folder = open(_directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (_folder < 0 || mkdirat(_folder, _name.fileSystemRepresentation, 0700)) return nil;
    _stage = openat(_folder, _name.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (_stage < 0) {
        unlinkat(_folder, _name.fileSystemRepresentation, AT_REMOVEDIR);
        return nil;
    }
    return self;
}
- (NSURL *)partialURL {
    NSString *dir = [_directory stringByAppendingPathComponent:_name];
    return [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:_metadata[@"fileName"]]];
}
- (BOOL)readSize:(off_t *)size {
    struct stat file;
    if (fstatat(_stage, [_metadata[@"fileName"] fileSystemRepresentation], &file, AT_SYMLINK_NOFOLLOW) ||
        !S_ISREG(file.st_mode) || file.st_nlink != 1) return NO;
    *size = file.st_size;
    return YES;
}
static BOOL SameFolder(int fd, int parent, NSString *name, int flags) {
    struct stat original, current;
    return !fstat(fd, &original) && !fstatat(parent, name.fileSystemRepresentation, &current, flags) &&
        original.st_dev == current.st_dev && original.st_ino == current.st_ino;
}
- (BOOL)publish:(NSString *)target {
    return target.length && SameFolder(_folder, AT_FDCWD, _directory, 0) &&
        !renameatx_np(_stage, [_metadata[@"fileName"] fileSystemRepresentation],
            _folder, target.lastPathComponent.fileSystemRepresentation, RENAME_EXCL);
}
- (void)discard {
    if (_stage < 0) return;
    unlinkat(_stage, [_metadata[@"fileName"] fileSystemRepresentation], 0);
    if (SameFolder(_stage, _folder, _name, AT_SYMLINK_NOFOLLOW))
        unlinkat(_folder, _name.fileSystemRepresentation, AT_REMOVEDIR);
    close(_stage);
    _stage = -1;
}
- (void)dealloc {
    [self discard];
    if (_folder >= 0) close(_folder);
}
@end

// AppKit can invoke the completion with the sheet still key or with
// its parent already key. Never use a reply from a different window.
static BOOL PageReviewChosen(NSWindow *host, NSWindow *sheet) {
    if (!NSApp.active || !host.visible || host.miniaturized ||
        (host.attachedSheet && host.attachedSheet != sheet) ||
        (sheet.sheetParent && sheet.sheetParent != host)) return NO;
    NSWindow *key = NSApp.keyWindow;
    return key == host || (sheet && key == sheet);
}

@implementation BNKTab (Files)
- (Object)pendingDialog {
    if (!self.dialogId.length) return nil;
    return @{@"id": self.dialogId, @"kind": self.dialogKind ?: @"alert", @"message": self.dialogMessage ?: @"", @"default_text": self.dialogDefaultText ?: @""};
}

- (void)beginDialog:(NSString *)kind from:(WKFrameInfo *)frame message:(NSString *)message defaultText:(NSString *)defaultText handler:(void (^)(BOOL, NSString *))handler {
    if (self.pageLocked) return handler(NO, @"");
    if (self.dialogId) [self resolveDialog:self.dialogId accept:NO text:@""];
    self.dialogOrigin = PermissionOriginString(frame.securityOrigin);
    self.dialogId = NSUUID.UUID.UUIDString;
    self.dialogKind = kind;
    self.dialogMessage = message ?: @"";
    self.dialogDefaultText = defaultText ?: @"";
    self.dialogCompletion = handler;
    [self event:@"dialog.opened" data:[self pendingDialog]];
}

- (void)presentDialog:(NSWindow *)host {
    NSString *kind = self.dialogKind;
    NSAlert *alert = [[NSAlert alloc] init];
    BOOL leaving = [kind isEqualToString:@"beforeunload"];
    if (leaving) alert.messageText = @"Leave page?";
    else if ([kind isEqualToString:@"prompt"]) alert.messageText = @"Page prompt";
    else if ([kind isEqualToString:@"confirm"]) alert.messageText = @"Page confirmation";
    else alert.messageText = @"Page alert";
    NSString *site = self.dialogOrigin.length ? self.dialogOrigin : @"Unverified origin";
    alert.informativeText = [NSString stringWithFormat:@"%@\n\n%@", site,
        leaving ? @"Changes you made on this page may be lost." : self.dialogMessage];
    NSTextField *field = nil;
    if ([kind isEqualToString:@"prompt"]) {
        field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
        field.stringValue = self.dialogDefaultText ?: @"";
        alert.accessoryView = field;
    }
    if ([kind isEqualToString:@"alert"]) {
        [alert addButtonWithTitle:@"OK"];
    } else if (leaving) {
        [alert addButtonWithTitle:@"Stay"].keyEquivalent = @"\e";
        NSButton *leave = [alert addButtonWithTitle:@"Leave"];
        leave.hasDestructiveAction = YES;
        leave.keyEquivalent = @"";
    } else {
        [alert addButtonWithTitle:@"OK"];
        [alert addButtonWithTitle:@"Cancel"];
    }
    self.dialogAlert = alert;
    NSString *dialogId = self.dialogId;
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        if (![self.dialogId isEqualToString:dialogId]) return;
        BOOL accepted = response == (leaving ? NSAlertSecondButtonReturn : NSAlertFirstButtonReturn) &&
            PageReviewChosen(host, self.dialogAlert.window);
        NSString *text = accepted && field ? field.stringValue : @"";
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
    self.dialogOrigin = nil;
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
    (void)view;
    [self beginDialog:@"alert" from:frame message:message defaultText:@"" handler:^(BOOL accepted, NSString *text) {
        (void)accepted; (void)text;
        completionHandler();
    }];
}

- (void)webView:(WKWebView *)view runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completionHandler {
    (void)view;
    [self beginDialog:@"confirm" from:frame message:message defaultText:@"" handler:^(BOOL accepted, NSString *text) {
        (void)text;
        completionHandler(accepted);
    }];
}

- (void)webView:(WKWebView *)view runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)defaultText initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString *))completionHandler {
    (void)view;
    [self beginDialog:@"prompt" from:frame message:prompt defaultText:defaultText handler:^(BOOL accepted, NSString *text) {
        completionHandler(accepted ? (text ?: @"") : nil);
    }];
}

- (void)webView:(WKWebView *)view runBeforeUnloadConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completionHandler {
    (void)view;
    [self beginDialog:@"beforeunload" from:frame message:message defaultText:@"" handler:^(BOOL accepted, NSString *text) {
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
    self.fileOrigin = nil;
    self.fileOptions = nil;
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
    // Also clear a cancelled sheet held by AppKit during dismissal.
    for (NSTextField *field in alert.accessoryView.subviews) {
        [field abortEditing];
        field.stringValue = @"";
    }
    if (completion) completion(disposition, credential);
    if (alert && alert.window.sheetParent) [alert.window.sheetParent endSheet:alert.window returnCode:NSModalResponseCancel];
    if (sid.length) [self event:@"surface.closed" data:@{@"id": sid, @"kind": @"http_auth"}];
}

- (NSArray *)pendingSurfaces {
    NSMutableArray *out = [NSMutableArray array];
    Object dialog = [self pendingDialog];
    if (dialog) [out addObject:@{@"id": dialog[@"id"], @"kind": @"dialog", @"dialog_kind": dialog[@"kind"], @"owner": @"agent", @"blocking": @YES, @"detail": dialog[@"kind"]}];
    if (self.fileSurfaceId.length) [out addObject:@{@"id": self.fileSurfaceId, @"kind": @"file_chooser", @"owner": @"person", @"blocking": @YES, @"detail": @"Choose a file"}];
    if (self.authSurfaceId.length) [out addObject:@{@"id": self.authSurfaceId, @"kind": @"http_auth", @"owner": @"person", @"blocking": @YES, @"detail": ProtectionOrigin(self.authChallenge.protectionSpace)}];
    if (self.permissionSurfaceID.length) {
        [out addObject:@{@"id":self.permissionSurfaceID, @"kind":@"permission", @"owner":@"person", @"blocking":@YES,
            @"detail":[NSString stringWithFormat:@"Allow %@ for %@",BNKPermissionLabel(self.permissionKind),self.permissionOrigin],
            @"permission_kind":self.permissionKind, @"origin":self.permissionOrigin}];
    } else if (self.recentPermission) {
        [out addObject:self.permissionNotice];
    }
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
    if (self.permissionSurfaceID.length && [self.permissionSurfaceID isEqualToString:surfaceId]) {
        [self finishPermission:NO remember:NO];
        return YES;
    }
    return NO;
}

- (void)webView:(WKWebView *)view requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
        initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type decisionHandler:(void (^)(WKPermissionDecision))decide {
    [self requestPermission:PermissionKindName(type) origin:origin frame:frame webView:view decide:decide];
}

- (void)webView:(WKWebView *)view requestGeolocationPermissionForOrigin:(WKSecurityOrigin *)origin
        initiatedByFrame:(WKFrameInfo *)frame decisionHandler:(void (^)(WKPermissionDecision))decide API_AVAILABLE(macos(27.0)) {
    [self requestPermission:@"geolocation" origin:origin frame:frame webView:view decide:decide];
}

- (void)permissionNotice:(NSString *)kind origin:(NSString *)origin allowed:(BOOL)allowed remembered:(BOOL)remembered {
    self.permissionNotice = @{@"id":[@"notice_" stringByAppendingString:NSUUID.UUID.UUIDString],
        @"kind":@"permission_notice", @"owner":@"person", @"blocking":@NO, @"permission_kind":kind,
        @"origin":origin, @"decision":allowed ? @"allowed" : @"denied", @"remembered":@(remembered),
        @"detail":[NSString stringWithFormat:@"%@ %@ for %@",BNKPermissionLabel(kind),allowed ? @"allowed" : @"denied",origin]};
    self.permissionNoticeUntil = NSProcessInfo.processInfo.systemUptime + 30;
    [self event:@"permission.changed" data:self.permissionNotice];
}

- (void)requestPermission:(NSString *)kind origin:(WKSecurityOrigin *)origin frame:(WKFrameInfo *)frame
        webView:(WKWebView *)view decide:(void (^)(WKPermissionDecision))decide {
    NSString *site = PermissionOriginString(origin);
    if (self.pageLocked || view != self.web || !site.length || !KnownPermission(kind) ||
        ![PermissionOriginString(frame.securityOrigin) isEqual:site]) {
        decide(WKPermissionDecisionDeny);
        return;
    }
    NSNumber *known = PermissionLookup(self, site, kind);
    if (known) {
        [self permissionNotice:kind origin:site allowed:known.boolValue remembered:YES];
        decide(known.boolValue ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
        return;
    }
    if (self.permissionSurfaceID.length) {
        // Another frame cannot replace a decision already under review.
        decide(WKPermissionDecisionDeny);
        return;
    }
    self.permissionNotice = nil;
    self.permissionSurfaceID = [@"ns_" stringByAppendingString:NSUUID.UUID.UUIDString];
    self.permissionOrigin = site;
    self.permissionKind = kind;
    self.permissionCompletion = ^(BOOL allowed) {
        decide(allowed ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
    };
    [self event:@"surface.opened" data:self.pendingSurfaces.lastObject];
}

- (void)presentPermission:(NSWindow *)host {
    NSString *kind = self.permissionKind;
    BOOL private = [PermissionScope(self) isEqual:@"private"];
    NSAlert *alert = [NSAlert new];
    NSString *subject = [kind isEqual:@"geolocation"] ? @"your location" : [@"your " stringByAppendingString:BNKPermissionLabel(kind).lowercaseString];
    alert.messageText = [NSString stringWithFormat:@"Allow access to %@?",subject];
    alert.informativeText = [NSString stringWithFormat:@"%@ is asking for access. You can change saved decisions in Settings → Site Permissions.",self.permissionOrigin];
    NSButton *remember = [NSButton checkboxWithTitle:private ? @"Remember for this private session" : @"Remember for this profile" target:nil action:nil];
    remember.state = NSControlStateValueOn;
    remember.enabled = private || (self.permissionStore.length && self.permissionScope.length);
    if (!remember.enabled) remember.state = NSControlStateValueOff;
    alert.accessoryView = remember;
    [alert addButtonWithTitle:@"Deny"];
    [alert addButtonWithTitle:@"Allow"];
    [alert addButtonWithTitle:@"Cancel"].keyEquivalent = @"\033";
    self.permissionAlert = alert;
    NSString *sid = self.permissionSurfaceID;
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        if (![self.permissionSurfaceID isEqual:sid]) return;
        BOOL chosen = (response == NSAlertFirstButtonReturn || response == NSAlertSecondButtonReturn) &&
            PageReviewChosen(host, self.permissionAlert.window);
        [self finishPermission:chosen && response == NSAlertSecondButtonReturn remember:chosen && remember.state == NSControlStateValueOn];
    }];
}

- (void)finishPermission:(BOOL)allowed remember:(BOOL)remember {
    void (^completion)(BOOL) = self.permissionCompletion;
    NSString *sid = self.permissionSurfaceID, *origin = self.permissionOrigin, *kind = self.permissionKind;
    NSAlert *alert = self.permissionAlert;
    self.permissionCompletion = nil;
    self.permissionSurfaceID = nil;
    self.permissionOrigin = nil;
    self.permissionKind = nil;
    self.permissionAlert = nil;
    BOOL saved = remember && origin.length && kind.length && PermissionRemember(self,origin,kind,allowed);
    if (alert.window.sheetParent) [alert.window.sheetParent endSheet:alert.window returnCode:NSModalResponseCancel];
    if (sid.length) {
        [self event:@"surface.closed" data:@{@"id":sid, @"kind":@"permission", @"allowed":@(allowed), @"remembered":@(saved)}];
        [self permissionNotice:kind origin:origin allowed:allowed remembered:saved];
    }
    if (completion) completion(allowed);
}

- (void)resetPermissionRequest {
    [self finishPermission:NO remember:NO];
    self.permissionNotice = nil;
}

- (NSDictionary *)recentPermission {
    return NSProcessInfo.processInfo.systemUptime < self.permissionNoticeUntil ? self.permissionNotice : nil;
}

- (void)acceptDownload:(WKDownload *)download {
    download.delegate = self;
}
- (void)sendDownload:(NSString *)type data:(NSDictionary *)data {
    id<BNKDownloadHost> host = (id)self.web;
    if ([host conformsToProtocol:@protocol(BNKDownloadHost)]) [host bnkDownloadEvent:type data:data];
    else [self event:type data:data];
}

// Allow a numeric suffix, respect the filesystem's UTF-8 byte limit and
// avoid splitting surrogate pairs. A site cannot choose a hidden file.
static NSString *DownloadName(NSString *suggested) {
    NSString *name = suggested.lastPathComponent ?: @"";
    name = [[name componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@""];
    name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length || [name isEqual:@"."] || [name isEqual:@".."] || [name containsString:@"/"]) return @"download";
    if ([name hasPrefix:@"."]) name = [@"download" stringByAppendingString:name];
    if ([name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 180) return name;
    NSString *ext = name.pathExtension;
    if ([ext lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 24) ext = @"";
    NSString *stem = ext.length ? name.stringByDeletingPathExtension : name;
    NSUInteger end = 0, bytes = 0;
    while (end < stem.length) {
        NSRange range = [stem rangeOfComposedCharacterSequenceAtIndex:end];
        bytes += [[stem substringWithRange:range] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (bytes > 155) break;
        end = NSMaxRange(range);
    }
    stem = end ? [stem substringToIndex:end] : @"download";
    return ext.length ? [stem stringByAppendingPathExtension:ext] : stem;
}

- (NSString *)availablePath:(NSString *)dir name:(NSString *)name {
    NSString *stem = name.stringByDeletingPathExtension, *ext = name.pathExtension;
    for (NSUInteger n = 0; n < 1000; n++) {
        NSString *candidate = name;
        if (n) {
            candidate = [NSString stringWithFormat:@"%@ (%lu)", stem, (unsigned long)n];
            if (ext.length) candidate = [candidate stringByAppendingPathExtension:ext];
        }
        NSString *path = [dir stringByAppendingPathComponent:candidate];
        struct stat st;
        if (!self.downloads[path] && lstat(path.fileSystemRepresentation, &st)) return errno == ENOENT ? path : nil;
    }
    return nil;
}

- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response
        suggestedFilename:(NSString *)filename completionHandler:(void (^)(NSURL *))complete {
    if (self.pageLocked || !Permitted(response.URL,self.origin,self.local)) return complete(nil);
    id<BNKDownloadHost> host = (id)self.web;
    NSString *dir = [host conformsToProtocol:@protocol(BNKDownloadHost)] ? [host bnkDownloadDirectory] : self.downloadDirectory;
    NSString *path = dir.isAbsolutePath ? [self availablePath:dir name:DownloadName(filename)] : nil;
    if (!path) {
        [self sendDownload:@"download.failed" data:Failure(@"Download folder unavailable")];
        return complete(nil);
    }
    NSDictionary *meta = @{
        @"id": NSUUID.UUID.UUIDString, @"path":path, @"fileName":path.lastPathComponent,
        @"sourceURL":response.URL.absoluteString ?: @"",
        @"totalBytes":@(MAX(0LL, response.expectedContentLength)),
        @"startedAt":@(NSDate.date.timeIntervalSince1970)
    };
    BNKTransfer *transfer = [[BNKTransfer alloc] initWithDownload:download metadata:meta];
    if (!transfer) {
        [self sendDownload:@"download.failed" data:Failure(@"Cannot create a partial download")];
        return complete(nil);
    }
    self.downloads[path] = transfer;
    [self sendDownload:@"download.started" data:meta];
    complete(transfer.partialURL);
}

- (NSDictionary *)progressForPath:(NSString *)path {
    BNKTransfer *transfer = self.downloads[path];
    if (!transfer) return nil;
    NSDictionary *meta = transfer.metadata;
    NSProgress *progress = transfer.download.progress;
    off_t onDisk = 0;
    [transfer readSize:&onDisk];
    long long received = MAX(onDisk, progress.completedUnitCount);
    long long total = progress.totalUnitCount > 0 ? progress.totalUnitCount : [meta[@"totalBytes"] longLongValue];
    NSMutableDictionary *info = meta.mutableCopy;
    info[@"state"] = @"receiving";
    info[@"receivedBytes"] = @(MAX(0LL,received));
    info[@"totalBytes"] = @(total > 0 ? MAX(total, received) : 0);
    return info;
}

- (NSArray *)activeDownloads {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *path in self.downloads.allKeys) {
        NSDictionary *info = [self progressForPath:path];
        if (info) [out addObject:info];
    }
    return out;
}

- (void)finishDownload:(NSString *)path state:(NSString *)state error:(NSString *)error {
    NSMutableDictionary *info = [[self progressForPath:path] mutableCopy];
    if (!info) return;
    BNKTransfer *transfer = self.downloads[path];
    WKDownload *download = transfer.download;
    [self.downloads removeObjectForKey:path];
    download.delegate = nil;
    if ([state isEqual:@"canceled"]) {
        [download cancel:^(NSData *data) { (void)data; }];
    } else if ([state isEqual:@"completed"]) {
        NSString *dir = path.stringByDeletingLastPathComponent;
        NSString *target = [self availablePath:dir name:info[@"fileName"]];
        off_t bytes = 0;
        if (![transfer readSize:&bytes] || ![transfer publish:target]) {
            state = @"failed";
            error = @"Could not save this download";
        } else {
            info[@"path"] = target;
            info[@"fileName"] = target.lastPathComponent;
            info[@"receivedBytes"] = info[@"totalBytes"] = @(bytes);
        }
    }
    [transfer discard];
    info[@"state"] = state;
    if (error.length) info[@"error"] = error;
    info[@"finishedAt"] = @(NSDate.date.timeIntervalSince1970);
    NSString *type = [state isEqual:@"completed"] ? @"download.finished" : [@"download." stringByAppendingString:state];
    [self sendDownload:type data:info];
}

- (BOOL)cancelDownload:(NSString *)key {
    for (NSString *path in self.downloads.allKeys) {
        BNKTransfer *transfer = self.downloads[path];
        if (![transfer.metadata[@"id"] isEqual:key]) continue;
        [self finishDownload:path state:@"canceled" error:nil];
        return YES;
    }
    return NO;
}
- (NSString *)pathForDownload:(WKDownload *)download {
    for (NSString *path in self.downloads) {
        BNKTransfer *transfer = self.downloads[path];
        if (transfer.download == download) return path;
    }
    return nil;
}
- (void)downloadDidFinish:(WKDownload *)download {
    NSString *path = [self pathForDownload:download];
    if (path) [self finishDownload:path state:@"completed" error:nil];
}
- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)data {
    (void)data;
    NSString *path = [self pathForDownload:download];
    if (path) [self finishDownload:path state:@"failed" error:error.localizedDescription ?: @"Download failed"];
}
- (void)cancelTransfers {
    [self resetPageRequests];
    for (NSString *path in self.downloads.allKeys) [self finishDownload:path state:@"canceled" error:nil];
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
    if (self.pageLocked || view != self.web) return complete(nil);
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
    self.fileOrigin = PermissionOriginString(frame.securityOrigin);
    self.fileOptions = parameters;
    self.openPanelCompletion = complete;
    [self event:@"surface.opened" data:@{@"id":self.fileSurfaceId,@"kind":@"file_chooser",@"owner":@"person",@"blocking":@YES}];
}

- (void)presentFilePanel:(NSWindow *)host {
    WKOpenPanelParameters *parameters = self.fileOptions;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.message = [NSString stringWithFormat:@"Share with %@", self.fileOrigin.length ? self.fileOrigin : @"an unverified origin"];
    panel.canChooseFiles = !parameters.allowsDirectories;
    panel.canChooseDirectories = parameters.allowsDirectories;
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection;
    self.openPanel = panel;
    NSString *sid = self.fileSurfaceId;
    [panel beginSheetModalForWindow:host completionHandler:^(NSModalResponse result) {
        if (![self.fileSurfaceId isEqualToString:sid]) return;
        NSArray<NSURL *> *urls = result == NSModalResponseOK && PageReviewChosen(host, panel) ? panel.URLs : nil;
        [self finishOpenPanel:urls];
    }];
}

- (void)webView:(WKWebView *)webView didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
        completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
    NSURLProtectionSpace *space = challenge.protectionSpace;
    NSString *method = space.authenticationMethod;
    if ([method isEqual:NSURLAuthenticationMethodServerTrust]) {
        return completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
    }
    // Never label a proxy, client certificate or OS authentication request
    // as a website password prompt. Only the host can review this challenge.
    BOOL password = [method isEqual:NSURLAuthenticationMethodHTTPBasic] || [method isEqual:NSURLAuthenticationMethodHTTPDigest] ||
        [method isEqual:NSURLAuthenticationMethodDefault];
    if (!password || self.pageLocked || webView != self.web || self.authSurfaceId.length || !ProtectionOrigin(space).length)
        return completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
    self.authChallenge = challenge;
    self.authCompletion = completionHandler;
    self.authSurfaceId = [NSString stringWithFormat:@"ns_%@", NSUUID.UUID.UUIDString];
    [self event:@"surface.opened" data:@{@"id":self.authSurfaceId,@"kind":@"http_auth",@"owner":@"person",@"blocking":@YES,@"detail":ProtectionOrigin(challenge.protectionSpace)}];
}

- (void)presentSignIn:(NSWindow *)host {
    NSURLProtectionSpace *space = self.authChallenge.protectionSpace;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Sign in to this website";
    NSString *retry = self.authChallenge.previousFailureCount ? @"\nThe website rejected the previous sign-in. Try again or cancel." : @"";
    NSString *warning = [space.protocol.lowercaseString isEqual:@"https"] ? @"" : @"\nThis connection may send your password without encryption.";
    alert.informativeText = [NSString stringWithFormat:@"%@%@%@",ProtectionOrigin(space),retry,warning];
    NSTextField *user = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 28, 280, 24)];
    user.placeholderString = @"Username";
    NSSecureTextField *pass = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    pass.placeholderString = @"Password";
    user.accessibilityLabel = @"Website username";
    pass.accessibilityLabel = @"Website password";
    NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 280, 56)];
    [box addSubview:user];
    [box addSubview:pass];
    alert.accessoryView = box;
    [alert addButtonWithTitle:@"Sign In"];
    [alert addButtonWithTitle:@"Cancel"].keyEquivalent = @"\e";
    [alert.window setInitialFirstResponder:user];
    self.authAlert = alert;
    NSString *sid = self.authSurfaceId;
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        if (![self.authSurfaceId isEqualToString:sid]) return;
        if (response == NSAlertFirstButtonReturn && PageReviewChosen(host, self.authAlert.window)) {
            NSURLCredential *cred = [NSURLCredential credentialWithUser:user.stringValue password:pass.stringValue persistence:NSURLCredentialPersistenceNone];
            [self finishAuth:NSURLSessionAuthChallengeUseCredential credential:cred];
        } else {
            [self finishAuth:NSURLSessionAuthChallengeCancelAuthenticationChallenge credential:nil];
        }
    }];
}

// Only the native host can turn a pending callback into a sheet. A request
// never presents itself or retries on focus changes. Keep site text out of
// the attention UI: this list contains only trusted classifications/origins.
- (NSArray *)pageRequests {
    if (!self.dialogId && !self.fileSurfaceId && !self.authSurfaceId && !self.permissionSurfaceID) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    if (self.dialogId) [rows addObject:@{@"id":self.dialogId, @"kind":self.dialogKind, @"origin":self.dialogOrigin}];
    if (self.fileSurfaceId) [rows addObject:@{@"id":self.fileSurfaceId, @"kind":@"file_chooser", @"origin":self.fileOrigin}];
    if (self.authSurfaceId) [rows addObject:@{@"id":self.authSurfaceId, @"kind":@"http_auth", @"origin":ProtectionOrigin(self.authChallenge.protectionSpace)}];
    if (self.permissionSurfaceID) [rows addObject:@{@"id":self.permissionSurfaceID, @"kind":self.permissionKind, @"origin":self.permissionOrigin}];
    return rows;
}

- (BOOL)reviewRequest:(NSString *)request host:(NSWindow *)host {
    if (!request.length || self.pageLocked || !PageReviewChosen(host, nil)) return NO;
    if ([request isEqual:self.dialogId] && !self.dialogAlert) [self presentDialog:host];
    else if ([request isEqual:self.permissionSurfaceID] && !self.permissionAlert) [self presentPermission:host];
    else if ([request isEqual:self.authSurfaceId] && !self.authAlert) [self presentSignIn:host];
    else if ([request isEqual:self.fileSurfaceId] && !self.openPanel) [self presentFilePanel:host];
    else return NO;
    return YES;
}

- (void)resetPageRequests {
    if (self.dialogId) [self resolveDialog:self.dialogId accept:NO text:@""];
    if (self.openPanelCompletion) [self finishOpenPanel:nil];
    if (self.authCompletion) [self finishAuth:NSURLSessionAuthChallengeCancelAuthenticationChallenge credential:nil];
    [self resetPermissionRequest];
}
@end
