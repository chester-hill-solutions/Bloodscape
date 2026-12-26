#import "host.h"
#include <libproc.h>
#include <sys/socket.h>
#include <sys/un.h>

// One opaque, process-shared buffer per workspace. The lifetime lock has
// no contents. Blood holds its workspace lock while joining, reading,
// publishing. A crashed last owner leaves no restorable lease.
#include <fcntl.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdatomic.h>

enum { TransientLimit = 4 * 1024 * 1024 };
typedef struct {
    _Atomic(uint64_t) header;
    unsigned char slots[2][TransientLimit];
} TransientBuffer;
static TransientBuffer *Transient;
static int Lifetime = -1;
static char BufferName[32];

void bnk_host_transient_close(void) {
    if (Lifetime == -1) return;
    munmap(Transient, sizeof(*Transient));
    if (flock(Lifetime, LOCK_EX | LOCK_NB) == 0) shm_unlink(BufferName);
    close(Lifetime);
    Lifetime = -1;
    Transient = NULL;
}

uint64_t bnk_host_transient_open(const void *bytes, size_t len) {
    @autoreleasepool {
        NSString *path = Text(bytes, len);
        if (!path.length) return 0;
        struct stat st;
        int lease = open(path.fileSystemRepresentation, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
        if (lease < 0) return 0;
        if (fstat(lease, &st) || !S_ISREG(st.st_mode) || st.st_uid != geteuid() ||
            (st.st_mode & 0077) || st.st_nlink != 1 || st.st_size) { close(lease); return 0; }
        char name[32];
        snprintf(name, sizeof(name), "/bnk%08x%016llx", (unsigned)st.st_dev, (unsigned long long)st.st_ino);
        if (Lifetime >= 0) { close(lease); return strcmp(name, BufferName) == 0; }
        BOOL first = flock(lease, LOCK_EX | LOCK_NB) == 0;
        if (!first && (errno != EWOULDBLOCK || flock(lease, LOCK_SH | LOCK_NB))) { close(lease); return 0; }
        if (first && shm_unlink(name) && errno != ENOENT) { close(lease); return 0; }
        int fd = shm_open(name, first ? O_RDWR | O_CREAT | O_EXCL : O_RDWR, 0600);
        if (fd < 0) { close(lease); return 0; }
        BOOL valid = (!first || !ftruncate(fd, sizeof(TransientBuffer))) && !fstat(fd, &st) &&
            st.st_uid == geteuid() && !(st.st_mode & 0077) && st.st_size >= (off_t)sizeof(TransientBuffer);
        void *mapping = valid ? mmap(NULL, sizeof(TransientBuffer), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) : MAP_FAILED;
        close(fd);
        if (mapping == MAP_FAILED || (first && flock(lease, LOCK_SH | LOCK_NB))) {
            if (mapping != MAP_FAILED) munmap(mapping, sizeof(TransientBuffer));
            if (first) shm_unlink(name);
            close(lease);
            return 0;
        }
        Lifetime = lease;
        Transient = mapping;
        strlcpy(BufferName, name, sizeof(BufferName));
        return first ? 2 : 1;
    }
}

// Publish the slot number and byte count together. An interrupted write
// cannot overwrite the previously committed snapshot.
uint64_t bnk_host_transient_write(const void *bytes, size_t len) {
    if (!Transient || len > TransientLimit) return 0;
    unsigned slot = (atomic_load(&Transient->header) & 1) ^ 1;
    memcpy(Transient->slots[slot], bytes, len);
    atomic_store(&Transient->header, ((uint64_t)len << 1) | slot);
    return 1;
}

uint64_t bnk_host_transient_read(void) {
    @autoreleasepool {
        if (!Transient) return 0;
        uint64_t h = atomic_load(&Transient->header), len = h >> 1;
        if (len > TransientLimit) return 0;
        if (!len) return 1;
        uint64_t n = Store([NSData dataWithBytes:Transient->slots[h & 1] length:len]);
        return n == len ? len + 1 : 0;
    }
}

// LOCAL_PEERPID is available on connected Unix sockets only. Never infer a
// remote process from a client-supplied name or the port of a TCP connection.
uint64_t bnk_host_unix_peer(int32_t fd) {
    pid_t pid = 0;
    socklen_t length = sizeof(pid);
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) || length != sizeof(pid) || pid <= 0) return 0;
    return (uint64_t)pid;
}
uint64_t bnk_host_process_start(uint64_t pid) {
    if (!pid || pid > INT32_MAX) return 0;
    struct proc_bsdinfo info = {0};
    if (proc_pidinfo((int)pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)) return 0;
    return info.pbi_start_tvsec * 1000000ULL + info.pbi_start_tvusec;
}
uint64_t bnk_host_process_name(uint64_t pid) {
    @autoreleasepool {
        char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
        if (!pid || pid > INT32_MAX || proc_pidpath((int)pid, path, sizeof(path)) <= 0) return 0;
        NSString *name = [NSString stringWithUTF8String:path].lastPathComponent;
        if (!name.length || [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return 0;
        return Store([name dataUsingEncoding:NSUTF8StringEncoding]);
    }
}

// Pump events even when the stdio peer has no work. A GUI embedder supplies its own
// outer loop. Native callbacks never call back into the Blood runtime.
void Pump(void) {
    @autoreleasepool {
        for (int n = 0; NSApp && n < 32; n++) {
            NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:NSDate.distantPast
                                                   inMode:NSDefaultRunLoopMode dequeue:YES];
            if (!event) break;
            [NSApp sendEvent:event];
        }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, true);
    }
}

// Synchronous metadata reads complete before bnk_host_perform enters Pump.
// The Blood socket loop also services deferred WebKit callbacks while idle.
void bnk_host_pump(void) {
    if (NSApp && NSThread.isMainThread) Pump();
}

static BOOL EncodePNG(CGImageRef image, NSMutableData *data, NSDictionary *options) {
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
        (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    if (!dest) return NO;
    CGImageDestinationAddImage(dest, image, (__bridge CFDictionaryRef)options);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok;
}

static const NSUInteger inlineLimit = 24 * 1024 * 1024;

static Object DeliverPNG(CGImageRef image, NSData *data, NSString *path, NSString *caption) {
    NSNumber *width = @(CGImageGetWidth(image)), *height = @(CGImageGetHeight(image));
    if (path) {
        NSError *error = nil;
        if (!path.isAbsolutePath || ![data writeToFile:path options:NSDataWritingWithoutOverwriting error:&error])
            return Failure(error.localizedDescription ?: @"Expected an absolute output path");
        return @{@"text":caption, @"screenshotPath":path, @"width":width, @"height":height};
    }
    if (data.length > inlineLimit) return Failure(@"PNG exceeds inline limit, supply output");
    return @{@"text":caption, @"screenshot":@{@"data":[data base64EncodedStringWithOptions:0],
        @"mimeType":@"image/png", @"width":width, @"height":height}};
}

Object PNG(CGImageRef image, NSString *path, NSString *caption) {
    if (!image) return Failure(@"Missing image");
    NSMutableData *data = [NSMutableData data];
    // Skip the per-row PNG filter search. Deflate still compresses the original pixels.
    NSDictionary *options = @{
        (__bridge NSString *)kCGImagePropertyPNGDictionary: @{
            (__bridge NSString *)kCGImagePropertyPNGCompressionFilter: @(IMAGEIO_PNG_FILTER_NONE)
        }
    };
    if (!EncodePNG(image,data,options) || (!path && data.length > inlineLimit)) {
        // Adaptive filtering can fit photographic content under the inline limit.
        data.length = 0;
        if (!EncodePNG(image,data,nil)) return Failure(@"PNG encoding failed");
    }
    return DeliverPNG(image,data,path,caption);
}

Object Snapshot(CGImageRef image, NSString *path, NSString *caption) {
    NSData *data = BNKSnapshotPNG(image);
    if (!data) return PNG(image,path,caption);
    return DeliverPNG(image,data,path,caption);
}

// Exactly one pending buffer per calling thread. A short read never repeats a command.
static NSString *const Slot = @"org.blood-native-kit.response.v1";
uint64_t Store(NSData *data) {
    NSThread.currentThread.threadDictionary[Slot] = data;
    return data.length;
}
uint64_t bnk_host_save(const void *bytes, size_t length) {
    @autoreleasepool { return Store([NSData dataWithBytes:bytes length:length]); }
}
uint64_t bnk_host_read(void *out, size_t capacity) {
    @autoreleasepool {
        NSMutableDictionary *state = NSThread.currentThread.threadDictionary;
        NSData *data = state[Slot];
        if (capacity >= data.length) {
            [data getBytes:out length:data.length];
            [state removeObjectForKey:Slot];
        }
        return data.length;
    }
}
uint64_t bnk_host_view(const void *tab, size_t length) {
    @autoreleasepool {
        if (!NSThread.isMainThread) return 0;
        return (uintptr_t)(__bridge void *)BNKView(Text(tab, length));
    }
}

NSData *Encoded(Object result) {
    if (!result || ![NSJSONSerialization isValidJSONObject:result]) result = Failure(@"Non-JSON result");
    return [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingWithoutEscapingSlashes error:nil];
}

void Invoke(NSString *domain, NSString *name, Object args, NSString *script, Reply done) {
    @try {
        if ([domain isEqual:@"web"]) return WebCall(name,args,script,done);
        if (![domain isEqual:@"media"]) return done(Failure(@"Unknown capability"));
        if (!Streaming()) return done(MediaCall(name,args));
        static dispatch_queue_t worker;
        if (!worker) worker = dispatch_queue_create("bnk.media", DISPATCH_QUEUE_SERIAL);
        dispatch_async(worker, ^{ @autoreleasepool {
            Object result;
            @try { result = MediaCall(name,args); }
            @catch (NSException *e) { result = Failure(e.reason); }
            dispatch_async(dispatch_get_main_queue(), ^{ done(result); });
        }});
    } @catch (NSException *e) { done(Failure(e.reason)); }
}

uint64_t bnk_host_perform(const void *cap, size_t capLen, const void *cmd, size_t n,
                          const void *json, size_t length, const void *script, size_t len) {
    @autoreleasepool {
        static BOOL busy;
        if (!NSThread.isMainThread || busy) return Store(Encoded(Failure(@"Call on an idle main thread")));
        NSString *domain = Text(cap,capLen), *name = Text(cmd,n), *body = Text(script,len);
        NSData *data = [NSData dataWithBytes:json length:length];
        Object args = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![args isKindOfClass:NSDictionary.class]) return Store(Encoded(Failure(@"Expected arguments object")));
        if (Streaming()) {
            BNKEnqueue(domain,name,args,body);
            return 0;
        }
        // Only direct calls need a synchronous bridge. Browser tasks own their deadlines.
        busy = YES;
        __block Object result;
        Invoke(domain,name,args,body,^(Object value) { result = value; });
        while (!result) Pump();
        busy = NO;
        return Store(Encoded(result));
    }
}
