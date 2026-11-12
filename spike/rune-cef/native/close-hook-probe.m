#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <unistd.h>

#import "NativeAXBridge.h"

@interface CloseHookProbeDelegate : NSObject <NSWindowDelegate>
@property(nonatomic) NSUInteger shouldCloseCalls;
@property(nonatomic) NSUInteger willCloseCalls;
@property(nonatomic) BOOL shouldCloseResult;
@end

@implementation CloseHookProbeDelegate
- (BOOL)windowShouldClose:(NSWindow *)window {
    (void)window;
    self.shouldCloseCalls++;
    return self.shouldCloseResult;
}
- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    self.willCloseCalls++;
}
@end

static NSWindow *expectedWindow;
static NSUInteger handlerCalls;
static NSUInteger wrongWindowCalls;
static BOOL handlerResult;

static BOOL closeHandler(NSWindow *window) {
    handlerCalls++;
    if (window != expectedWindow) wrongWindowCalls++;
    return handlerResult;
}

static NSWindow *makeWindow(void) {
    return [[NSWindow alloc] initWithContentRect:NSMakeRect(20, 20, 240, 120)
        styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
        backing:NSBackingStoreBuffered defer:NO];
}

int main(void) {
    @autoreleasepool {
        (void)[NSApplication sharedApplication]; // No activation, windows are never ordered front.
        NSWindow *firstWindow = makeWindow();
        NSWindow *secondWindow = makeWindow();
        NSWindow *appKitWindow = makeWindow();
        CloseHookProbeDelegate *first = [CloseHookProbeDelegate new];
        CloseHookProbeDelegate *second = [CloseHookProbeDelegate new];
        CloseHookProbeDelegate *appKitDelegate = [CloseHookProbeDelegate new];
        first.shouldCloseResult = YES;
        second.shouldCloseResult = YES;
        appKitDelegate.shouldCloseResult = YES;
        firstWindow.delegate = first;
        secondWindow.delegate = second;
        appKitWindow.delegate = appKitDelegate;

        expectedWindow = appKitWindow;
        handlerResult = NO;
        BOOL appKitInstalled = CrabWindowInstallCloseHandler(appKitWindow, closeHandler);
        NSUInteger handlersBeforePerformClose = handlerCalls;
        [appKitWindow performClose:nil];
        NSUInteger appKitHandlerDelta = handlerCalls - handlersBeforePerformClose;
        BOOL appKitPerformCloseVetoed = appKitInstalled
            && appKitHandlerDelta == 1
            && appKitDelegate.shouldCloseCalls == 0 && appKitDelegate.willCloseCalls == 0;
        CrabWindowRemoveCloseHandler(appKitWindow);
        handlerCalls = 0;
        wrongWindowCalls = 0;

        Class firstBaseClass = object_getClass(first);
        expectedWindow = firstWindow;
        handlerResult = NO;
        BOOL installed = CrabWindowInstallCloseHandler(firstWindow, closeHandler);
        Class firstBridgeClass = object_getClass(first);
        BOOL repeated = CrabWindowInstallCloseHandler(firstWindow, closeHandler);
        BOOL repeatDidNotStack = repeated && object_getClass(first) == firstBridgeClass
            && class_getSuperclass(firstBridgeClass) == firstBaseClass;

        BOOL vetoAllowed = [first windowShouldClose:firstWindow];
        BOOL vetoSkipsOriginal = installed && !vetoAllowed && first.shouldCloseCalls == 0
            && handlerCalls == 1;

        handlerResult = YES;
        BOOL allowAllowed = [first windowShouldClose:firstWindow];
        BOOL yesForwardsOriginal = allowAllowed && first.shouldCloseCalls == 1 && handlerCalls == 2;

        first.shouldCloseResult = NO;
        BOOL originalVeto = [first windowShouldClose:firstWindow];
        BOOL originalResultPreserved = !originalVeto && first.shouldCloseCalls == 2 && handlerCalls == 3;

        first.shouldCloseResult = YES;
        CrabWindowRemoveCloseHandler(firstWindow);
        BOOL removeRestoredClass = object_getClass(first) == firstBaseClass;
        NSUInteger callsBeforeUnhookedClose = handlerCalls;
        BOOL unhookedAllowed = [first windowShouldClose:firstWindow];
        BOOL noHandlerAfterRemove = unhookedAllowed && first.shouldCloseCalls == 3
            && handlerCalls == callsBeforeUnhookedClose;

        expectedWindow = secondWindow;
        handlerResult = YES;
        BOOL secondInstalled = CrabWindowInstallCloseHandler(secondWindow, closeHandler);
        NSUInteger firstCallsBeforeSecond = first.shouldCloseCalls;
        NSUInteger handlersBeforeSecond = handlerCalls;
        BOOL secondAllowed = [second windowShouldClose:secondWindow];
        BOOL independentWindows = secondInstalled && secondAllowed
            && second.shouldCloseCalls == 1 && first.shouldCloseCalls == firstCallsBeforeSecond
            && handlerCalls == handlersBeforeSecond + 1 && wrongWindowCalls == 0;
        CrabWindowRemoveCloseHandler(secondWindow);

        expectedWindow = firstWindow;
        handlerResult = YES;
        BOOL reinstalled = CrabWindowInstallCloseHandler(firstWindow, closeHandler);
        Class bridgeForLaterSubclass = object_getClass(first);
        char laterName[80];
        snprintf(laterName, sizeof(laterName), "CrabLaterCloseProbe_%d", getpid());
        Class laterSubclass = objc_allocateClassPair(bridgeForLaterSubclass, laterName, 0);
        BOOL laterSubclassInstalled = laterSubclass != Nil;
        if (laterSubclass) {
            objc_registerClassPair(laterSubclass);
            object_setClass(first, laterSubclass);
        }
        NSUInteger callsBeforeInertForwarder = handlerCalls;
        CrabWindowRemoveCloseHandler(firstWindow);
        BOOL preservedLaterClass = laterSubclassInstalled && object_getClass(first) == laterSubclass;
        BOOL inertForwarderAllowed = [first windowShouldClose:firstWindow];
        BOOL inertForwardsOriginal = inertForwarderAllowed && first.shouldCloseCalls == 4
            && handlerCalls == callsBeforeInertForwarder;

        BOOL passed = appKitPerformCloseVetoed && vetoSkipsOriginal && yesForwardsOriginal && originalResultPreserved
            && repeatDidNotStack && removeRestoredClass && noHandlerAfterRemove
            && independentWindows && reinstalled && preservedLaterClass && inertForwardsOriginal;
        printf("{\"scope\":\"native-window-close-hook-protocol\","
               "\"appkit_perform_close_vetoed\":%s,"
               "\"appkit_handler_delta\":%lu,\"appkit_should_close_calls\":%lu,"
               "\"appkit_will_close_calls\":%lu,\"appkit_window_visible\":%s,"
               "\"installed\":%s,\"repeat_did_not_stack\":%s,"
               "\"callback_no_vetoed_before_original\":%s,"
               "\"callback_yes_forwarded_original\":%s,"
               "\"original_no_result_preserved\":%s,"
               "\"remove_restored_class\":%s,\"removed_handler_inactive\":%s,"
               "\"independent_windows\":%s,\"later_subclass_preserved\":%s,"
               "\"inert_forwarder_calls_original\":%s,\"passed\":%s}\n",
               appKitPerformCloseVetoed ? "true" : "false",
               (unsigned long)appKitHandlerDelta,
               (unsigned long)appKitDelegate.shouldCloseCalls,
               (unsigned long)appKitDelegate.willCloseCalls,
               appKitWindow.isVisible ? "true" : "false",
               installed ? "true" : "false",
               repeatDidNotStack ? "true" : "false",
               vetoSkipsOriginal ? "true" : "false", yesForwardsOriginal ? "true" : "false",
               originalResultPreserved ? "true" : "false", removeRestoredClass ? "true" : "false",
               noHandlerAfterRemove ? "true" : "false", independentWindows ? "true" : "false",
               preservedLaterClass ? "true" : "false", inertForwardsOriginal ? "true" : "false",
               passed ? "true" : "false");
        return passed ? 0 : 1;
    }
}
