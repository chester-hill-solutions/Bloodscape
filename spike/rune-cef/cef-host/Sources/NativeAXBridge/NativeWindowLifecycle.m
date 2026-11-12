#import "NativeAXBridge.h"
#import <objc/runtime.h>

typedef BOOL (*WindowShouldCloseIMP)(id delegate, SEL selector, NSWindow *window);

@interface CrabWindowCloseAttachment : NSObject
@property(nonatomic, weak) NSWindow *window;
@property(nonatomic, weak) id delegate;
@property(nonatomic) Class originalClass;
@property(nonatomic) Class bridgeClass;
@property(nonatomic) WindowShouldCloseIMP originalShouldClose;
@property(nonatomic) CrabWindowCloseHandler handler;
@end

@implementation CrabWindowCloseAttachment
@end

static char delegateAttachmentKey;
static char windowAttachmentKey;
static BOOL crabWindowShouldClose(id delegate, SEL selector, NSWindow *window);

static CrabWindowCloseAttachment *attachmentForDelegate(id delegate) {
    return objc_getAssociatedObject(delegate, &delegateAttachmentKey);
}

static BOOL isSubclassOfClass(Class candidate, Class expected) {
    for (Class current = candidate; current; current = class_getSuperclass(current)) {
        if (current == expected) return YES;
    }
    return NO;
}

static void detachAttachment(CrabWindowCloseAttachment *state) {
    id delegate = state.delegate;
    state.handler = NULL;
    if (!delegate) return;

    Class currentClass = object_getClass(delegate);
    if (currentClass == state.bridgeClass) {
        object_setClass(delegate, state.originalClass);
        objc_setAssociatedObject(delegate, &delegateAttachmentKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (!isSubclassOfClass(currentClass, state.bridgeClass)) {
        // Another owner replaced the delegate's class entirely. Our trampoline
        // is no longer in its dispatch chain, so release the association.
        objc_setAssociatedObject(delegate, &delegateAttachmentKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // If a later runtime subclass sits above our bridge, leave the inert state
    // attached so the inherited trampoline can still forward to the original IMP.
}

static BOOL crabWindowShouldClose(id delegate, SEL selector, NSWindow *window) {
    CrabWindowCloseAttachment *state = attachmentForDelegate(delegate);
    if (!state) return YES;
    CrabWindowCloseHandler handler = state.handler;
    if (handler && !handler(window)) return NO;

    WindowShouldCloseIMP original = state.originalShouldClose;
    return original ? original(delegate, selector, window) : YES;
}

BOOL CrabWindowInstallCloseHandler(NSWindow *window, CrabWindowCloseHandler handler) {
    NSCAssert(NSThread.isMainThread, @"Window close hook must run on the main thread");
    if (!NSThread.isMainThread || !window || !handler) return NO;
    id delegate = window.delegate;
    if (!delegate) return NO;

    CrabWindowCloseAttachment *windowState = objc_getAssociatedObject(window, &windowAttachmentKey);
    if (windowState) {
        if (windowState.delegate == delegate && object_getClass(delegate) == windowState.bridgeClass) {
            windowState.handler = handler;
            return YES;
        }
        detachAttachment(windowState);
        objc_setAssociatedObject(window, &windowAttachmentKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    Class originalClass = object_getClass(delegate);
    CrabWindowCloseAttachment *delegateState = attachmentForDelegate(delegate);
    if (delegateState) {
        if (delegateState.window == window && delegateState.bridgeClass == originalClass) {
            delegateState.handler = handler;
            objc_setAssociatedObject(window, &windowAttachmentKey, delegateState, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return YES;
        }
        // Do not stack a second handler on the same delegate object.
        return NO;
    }

    Method originalMethod = class_getInstanceMethod(originalClass, @selector(windowShouldClose:));
    if (!originalMethod) return NO;
    IMP originalIMP = method_getImplementation(originalMethod);
    if (!originalIMP) return NO;

    NSString *className = [NSString stringWithFormat:@"CrabWindowClose_%s", class_getName(originalClass)];
    Class bridgeClass = NSClassFromString(className);
    if (!bridgeClass) {
        bridgeClass = objc_allocateClassPair(originalClass, className.UTF8String, 0);
        if (!bridgeClass) return NO;
        if (!class_addMethod(bridgeClass, @selector(windowShouldClose:),
                             (IMP)crabWindowShouldClose, method_getTypeEncoding(originalMethod))) {
            objc_disposeClassPair(bridgeClass);
            return NO;
        }
        objc_registerClassPair(bridgeClass);
    } else {
        Method bridgeMethod = class_getInstanceMethod(bridgeClass, @selector(windowShouldClose:));
        if (!bridgeMethod || method_getImplementation(bridgeMethod) != (IMP)crabWindowShouldClose) return NO;
    }

    CrabWindowCloseAttachment *state = [CrabWindowCloseAttachment new];
    state.window = window;
    state.delegate = delegate;
    state.originalClass = originalClass;
    state.bridgeClass = bridgeClass;
    state.originalShouldClose = (WindowShouldCloseIMP)originalIMP;
    state.handler = handler;
    objc_setAssociatedObject(delegate, &delegateAttachmentKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(window, &windowAttachmentKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    object_setClass(delegate, bridgeClass);
    return YES;
}

void CrabWindowRemoveCloseHandler(NSWindow *window) {
    NSCAssert(NSThread.isMainThread, @"Window close hook must run on the main thread");
    if (!NSThread.isMainThread || !window) return;
    CrabWindowCloseAttachment *state = objc_getAssociatedObject(window, &windowAttachmentKey);
    if (!state) return;
    detachAttachment(state);
    objc_setAssociatedObject(window, &windowAttachmentKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
