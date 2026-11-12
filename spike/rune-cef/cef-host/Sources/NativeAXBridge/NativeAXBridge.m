#import "NativeAXBridge.h"
#import <objc/runtime.h>

typedef id (*AXGetter)(id, SEL);
typedef id (*AXHitTest)(id, SEL, NSPoint);

@interface CrabAXHostEntry : NSObject
@property(nonatomic, weak) NSView *nativeHost;
@end
@implementation CrabAXHostEntry
@end

@interface CrabAXAttachment : NSObject
@property(nonatomic, strong) NSMutableArray<CrabAXHostEntry *> *hosts;
@property(nonatomic) Class originalClass;
@property(nonatomic) Class bridgeClass;
@property(nonatomic) AXGetter children;
@property(nonatomic) AXGetter focus;
@property(nonatomic) AXHitTest hitTest;
@property(nonatomic) BOOL resolvingFocus;
@property(nonatomic) BOOL resolvingHit;
@end
@implementation CrabAXAttachment
@end

static char attachmentKey;
static NSView *nativeViewAtPoint(NSView *root, NSView *host, NSPoint screenPoint);
static BOOL hasAncestor(id node, id expected);

static CrabAXAttachment *attachment(NSView *root) {
    return objc_getAssociatedObject(root, &attachmentKey);
}

static NSArray<NSView *> *liveHosts(NSView *root, CrabAXAttachment *state) {
    NSMutableArray<NSView *> *hosts = [NSMutableArray array];
    NSIndexSet *expired = [state.hosts indexesOfObjectsPassingTest:^BOOL(CrabAXHostEntry *entry, NSUInteger idx, BOOL *stop) {
        return entry.nativeHost == nil;
    }];
    [state.hosts removeObjectsAtIndexes:expired];
    for (CrabAXHostEntry *entry in state.hosts) {
        NSView *host = entry.nativeHost;
        if (host && host.superview == root && root.window && host.window == root.window
            && !host.hiddenOrHasHiddenAncestor && host.alphaValue > 0) [hosts addObject:host];
    }
    return hosts;
}

static NSView *hostForResponder(NSView *root, CrabAXAttachment *state, NSResponder *responder) {
    if (![responder isKindOfClass:NSView.class]) return nil;
    for (NSView *host in liveHosts(root, state)) {
        if ([(NSView *)responder isDescendantOf:host]) return host;
    }
    return nil;
}

static NSView *hostAtScreenPoint(NSView *root, CrabAXAttachment *state, NSPoint screenPoint) {
    NSArray<NSView *> *hosts = liveHosts(root, state);
    for (NSView *subview in root.subviews.reverseObjectEnumerator) {
        if (![hosts containsObject:subview]) continue;
        NSRect screenRect = [root.window convertRectToScreen:[subview convertRect:subview.bounds toView:nil]];
        if (NSPointInRect(screenPoint, screenRect)) return subview;
    }
    return nil;
}

static id combinedChildren(NSView *root, SEL selector) {
    CrabAXAttachment *state = attachment(root);
    NSArray *original = state.children ? state.children(root, selector) : @[];
    NSMutableArray *combined = [NSMutableArray arrayWithArray:original ?: @[]];
    BOOL changed = NO;
    for (NSView *host in liveHosts(root, state)) {
        NSMutableIndexSet *matches = [NSMutableIndexSet indexSet];
        [combined enumerateObjectsUsingBlock:^(id child, NSUInteger index, BOOL *stop) {
            if (child == host) [matches addIndex:index];
        }];
        if (matches.count == 0) {
            [combined addObject:host];
            changed = YES;
        } else if (matches.count > 1) {
            [matches removeIndex:matches.firstIndex];
            [combined removeObjectsAtIndexes:matches];
            changed = YES;
        }
    }
    return changed ? combined : original;
}

static id combinedFocus(NSView *root, SEL selector) {
    CrabAXAttachment *state = attachment(root);
    if (state.resolvingFocus) return nil;
    NSResponder *responder = root.window.firstResponder;
    if (hostForResponder(root, state, responder)) {
        // Chromium's actual responder supplies its own focused DOM AX element.
        state.resolvingFocus = YES;
        id focused = [(id)responder accessibilityFocusedUIElement];
        state.resolvingFocus = NO;
        if (focused && focused != root) return focused;
        return NSAccessibilityUnignoredDescendant(responder);
    }
    return state.focus ? state.focus(root, selector) : nil;
}

static id combinedHitTest(NSView *root, SEL selector, NSPoint screenPoint) {
    CrabAXAttachment *state = attachment(root);
    if (state.resolvingHit) return nil;
    NSView *host = hostAtScreenPoint(root, state, screenPoint);
    if (host) {
        NSRect screenRect = [root.window convertRectToScreen:[host convertRect:host.bounds toView:nil]];
        if (NSPointInRect(screenPoint, screenRect)) {
            state.resolvingHit = YES;
            // Enter through the actual native view, not an AX DOM node. Chromium's
            // RenderWidgetHostViewCocoa converts screen points to document points;
            // its BrowserAccessibilityCocoa nodes expect those converted points.
            NSView *view = nativeViewAtPoint(root, host, screenPoint);
            id hit = [(view ?: host) accessibilityHitTest:screenPoint];
            state.resolvingHit = NO;
            if (hit && hit != root) return hit;
        }
    }
    return state.hitTest ? state.hitTest(root, selector, screenPoint) : nil;
}

BOOL CrabAXInstall(NSView *root, NSView *nativeHost) {
    NSCAssert(NSThread.isMainThread, @"AX bridge must run on the UI thread");
    if (!root.window || nativeHost.superview != root) return NO;
    CrabAXAttachment *existing = attachment(root);
    if (existing) {
        for (CrabAXHostEntry *entry in existing.hosts) {
            if (entry.nativeHost == nativeHost) return YES;
        }
        CrabAXHostEntry *entry = [CrabAXHostEntry new];
        entry.nativeHost = nativeHost;
        [existing.hosts addObject:entry];
        NSAccessibilityPostNotification(root, NSAccessibilityLayoutChangedNotification);
        return YES;
    }

    Class base = object_getClass(root);
    Method children = class_getInstanceMethod(base, @selector(accessibilityChildren));
    Method focus = class_getInstanceMethod(base, @selector(accessibilityFocusedUIElement));
    Method hit = class_getInstanceMethod(base, @selector(accessibilityHitTest:));
    if (!children || !focus || !hit) return NO;
    NSString *name = [NSString stringWithFormat:@"CrabNativeAX_%s", class_getName(base)];
    Class bridgeClass = NSClassFromString(name);
    if (!bridgeClass) {
        bridgeClass = objc_allocateClassPair(base, name.UTF8String, 0);
        if (!bridgeClass) return NO;
        class_addMethod(bridgeClass, @selector(accessibilityChildren), (IMP)combinedChildren, method_getTypeEncoding(children));
        class_addMethod(bridgeClass, @selector(accessibilityFocusedUIElement), (IMP)combinedFocus, method_getTypeEncoding(focus));
        class_addMethod(bridgeClass, @selector(accessibilityHitTest:), (IMP)combinedHitTest, method_getTypeEncoding(hit));
        objc_registerClassPair(bridgeClass);
    }
    CrabAXAttachment *state = [CrabAXAttachment new];
    state.hosts = [NSMutableArray array];
    CrabAXHostEntry *entry = [CrabAXHostEntry new];
    entry.nativeHost = nativeHost;
    [state.hosts addObject:entry];
    state.originalClass = base;
    state.bridgeClass = bridgeClass;
    state.children = (AXGetter)method_getImplementation(children);
    state.focus = (AXGetter)method_getImplementation(focus);
    state.hitTest = (AXHitTest)method_getImplementation(hit);
    // No Rune root reference is stored. The view owns its attachment; the native
    // host is weak. The original contentView and its winit ancestry never change.
    objc_setAssociatedObject(root, &attachmentKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    object_setClass(root, bridgeClass);
    NSAccessibilityPostNotification(root, NSAccessibilityLayoutChangedNotification);
    return YES;
}

BOOL CrabAXRemove(NSView *nativeHost) {
    NSCAssert(NSThread.isMainThread, @"AX bridge must run on the UI thread");
    NSView *root = nativeHost.superview;
    CrabAXAttachment *state = attachment(root);
    if (!state) return NO;
    NSUInteger index = [state.hosts indexOfObjectPassingTest:^BOOL(CrabAXHostEntry *entry, NSUInteger idx, BOOL *stop) {
        return entry.nativeHost == nativeHost;
    }];
    if (index == NSNotFound) return NO;
    [state.hosts removeObjectAtIndex:index];
    if (state.hosts.count == 0 && object_getClass(root) == state.bridgeClass) {
        object_setClass(root, state.originalClass);
        objc_setAssociatedObject(root, &attachmentKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // If another runtime subclass was added above ours, retain the empty weak
    // registry so its inherited forwarding methods remain safe and future installs
    // can add a host without replacing that runtime subclass.
    NSAccessibilityPostNotification(root, NSAccessibilityLayoutChangedNotification);
    NSArray *remaining = [root accessibilityChildren];
    return ![remaining containsObject:nativeHost];
}

// Bounded audit of this disposable fixture, not a general web-content logger.
static NSArray *descendants(id root) {
    NSMutableArray *result = [NSMutableArray array];
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    NSHashTable *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    while (queue.count && result.count < 256) {
        id node = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([seen containsObject:node]) continue;
        [seen addObject:node];
        [result addObject:node];
        if ([node respondsToSelector:@selector(accessibilityChildren)]) {
            NSArray *children = [node accessibilityChildren];
            if (children) [queue addObjectsFromArray:children];
        }
    }
    return result;
}

static BOOL named(id node, NSString *expected) {
    if ([node respondsToSelector:@selector(accessibilityIdentifier)]
        && [[node accessibilityIdentifier] isEqual:expected]) return YES;
    if ([node respondsToSelector:@selector(accessibilityLabel)]
        && [[node accessibilityLabel] isEqual:expected]) return YES;
    return [node respondsToSelector:@selector(accessibilityTitle)]
        && [[node accessibilityTitle] isEqual:expected];
}

static id findNamed(NSArray *nodes, NSString *name) {
    for (id node in nodes) if (named(node, name)) return node;
    return nil;
}

static NSArray *findAllNamed(NSArray *nodes, NSString *name) {
    NSMutableArray *matches = [NSMutableArray array];
    for (id node in nodes) if (named(node, name)) [matches addObject:node];
    return matches;
}

static BOOL hitHasName(NSView *root, id target, NSString *name) {
    if (!target || ![target respondsToSelector:@selector(accessibilityFrame)]) return NO;
    NSRect rect = [target accessibilityFrame];
    id hit = [root accessibilityHitTest:NSMakePoint(NSMidX(rect), NSMidY(rect))];
    for (NSUInteger i = 0; hit && i < 16; i++) {
        if (named(hit, name)) return YES;
        hit = [hit respondsToSelector:@selector(accessibilityParent)] ? [hit accessibilityParent] : nil;
    }
    return NO;
}

static BOOL hitHasNameInHost(NSView *root, id target, NSString *name, NSView *host) {
    if (!target || ![target respondsToSelector:@selector(accessibilityFrame)]) return NO;
    NSRect rect = [target accessibilityFrame];
    id hit = [root accessibilityHitTest:NSMakePoint(NSMidX(rect), NSMidY(rect))];
    for (NSUInteger i = 0; hit && i < 16; i++) {
        if (named(hit, name) && hasAncestor(hit, host)) return YES;
        hit = [hit respondsToSelector:@selector(accessibilityParent)] ? [hit accessibilityParent] : nil;
    }
    return NO;
}

static NSView *nativeViewAtPoint(NSView *root, NSView *host, NSPoint screenPoint) {
    NSPoint windowPoint = [root.window convertPointFromScreen:screenPoint];
    NSPoint parentPoint = [root convertPoint:windowPoint fromView:nil];
    return [host hitTest:parentPoint];
}

static BOOL hasAncestor(id node, id expected) {
    for (NSUInteger i = 0; node && i < 32; i++) {
        if ([node isEqual:expected]) return YES;
        node = [node respondsToSelector:@selector(accessibilityParent)] ? [node accessibilityParent] : nil;
    }
    return NO;
}

NSDictionary<NSString *, id> *CrabAXAudit(NSView *nativeHost) {
    NSView *root = nativeHost.superview;
    if (!root) return @{@"attached": @NO};
    CrabAXAttachment *state = attachment(root);
    NSArray<NSView *> *hosts = state ? liveHosts(root, state) : @[];
    NSArray *native = descendants(nativeHost);
    NSArray *combined = descendants(root);
    id runeButton = findNamed(combined, @"test-button");
    id pageButton = findNamed(native, @"Test page click");
    // Chromium AX nodes in separate browsers can compare equal by node ID. A
    // containsObject check can therefore mistake the peer's button for this
    // hidden page's button. Scope membership to the actual native host ancestry.
    BOOL combinedHasThisPage = NO;
    for (id node in findAllNamed(combined, @"Test page click")) {
        if (hasAncestor(node, nativeHost)) { combinedHasThisPage = YES; break; }
    }
    NSUInteger hostPageButtonCount = 0;
    NSUInteger allNativePageButtonCount = 0;
    NSUInteger hostsWithPageButton = 0;
    for (NSView *host in hosts) {
        NSUInteger count = findAllNamed(descendants(host), @"Test page click").count;
        allNativePageButtonCount += count;
        if (count > 0) hostsWithPageButton++;
        if (host == nativeHost) hostPageButtonCount = count;
    }
    NSUInteger combinedPageButtonCount = findAllNamed(combined, @"Test page click").count;
    NSArray *rootChildren = [root accessibilityChildren] ?: @[];
    NSUInteger thisHostOccurrences = [[rootChildren filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(id child, NSDictionary *bindings) {
            return child == nativeHost;
        }]] count];
    NSUInteger directNativeHostOccurrences = 0;
    for (NSView *host in hosts) {
        directNativeHostOccurrences += [[rootChildren filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:^BOOL(id child, NSDictionary *bindings) {
                return child == host;
            }]] count];
    }
    return @{
        @"attached": @YES,
        @"native_slot_count": @(hosts.count),
        @"registered_host_count": @(state.hosts.count),
        @"live_host_count": @(hosts.count),
        @"native_hosts_with_page_button": @(hostsWithPageButton),
        @"native_page_button_count": @(allNativePageButtonCount),
        @"native_host_page_button_count": @(hostPageButtonCount),
        @"combined_page_button_count": @(combinedPageButtonCount),
        @"this_host_occurrences": @(thisHostOccurrences),
        @"direct_native_host_occurrences": @(directNativeHostOccurrences),
        @"combined_contains_this_host_page_button": @(combinedHasThisPage),
        @"native_has_page_button": @(findNamed(native, @"Test page click") != nil),
        @"combined_has_page_button": @(combinedPageButtonCount > 0),
        @"combined_has_rune_button": @(runeButton != nil),
        @"page_hit_test": @(hitHasNameInHost(root, pageButton, @"Test page click", nativeHost)),
        @"rune_hit_test": @(hitHasName(root, runeButton, @"test-button")),
        @"content_view_preserved": @(root.window.contentView == root),
        @"page_parent_chain": @(pageButton && combinedHasThisPage && hasAncestor(pageButton, nativeHost)),
        @"rune_parent_chain": @(hasAncestor(runeButton, root.window))
    };
}
