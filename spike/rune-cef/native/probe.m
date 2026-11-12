#import "CCefAppKit.h"
#import <objc/runtime.h>
#include <stdio.h>

extern void crab_install_cef_application(void);
extern int crab_cef_application_is_preserved(void);

// A mechanics test, not a Rune/winit/Chromium integration test. It reproduces
// winit 0.30.13's normal sendEvent: forwarding while instrumenting the AppKit
// destination in this short-lived process. No real input is posted anywhere.
static IMP cefOriginal;
static int wrappedCalls;
static BOOL observedHandling;

static void appkitDestination(id app, SEL selector, NSEvent *event) {
    observedHandling = [(CEFApplication *)app isHandlingSendEvent];
}

static void forwardingWrapper(id app, SEL selector, NSEvent *event) {
    wrappedCalls++;
    ((void (*)(id, SEL, NSEvent *))cefOriginal)(app, selector, event);
}

int main(void) {
    @autoreleasepool {
        crab_install_cef_application();
        NSApplication *same = [NSApplication sharedApplication];
        if (same != NSApp || !crab_cef_application_is_preserved()) return 1;
        Method appkit = class_getInstanceMethod(NSApplication.class, @selector(sendEvent:));
        Method cef = class_getInstanceMethod(CEFApplication.class, @selector(sendEvent:));
        IMP appkitOriginal = method_setImplementation(appkit, (IMP)appkitDestination);
        cefOriginal = method_setImplementation(cef, (IMP)forwardingWrapper);
        NSEvent *event = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
            location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0
            context:nil subtype:0 data1:0 data2:0];
        [NSApp sendEvent:event];
        BOOL restored = ![(CEFApplication *)NSApp isHandlingSendEvent];
        method_setImplementation(cef, cefOriginal);
        method_setImplementation(appkit, appkitOriginal);
        BOOL passed = wrappedCalls == 1 && observedHandling && restored;
        printf("{\"scope\":\"native-bootstrap-mechanics\",\"singleton_preserved\":true,"
               "\"forwarded_once\":%s,\"cef_flag_inside_dispatch\":%s,"
               "\"cef_flag_restored\":%s,\"passed\":%s}\n",
               wrappedCalls == 1 ? "true" : "false", observedHandling ? "true" : "false",
               restored ? "true" : "false", passed ? "true" : "false");
        return passed ? 0 : 1;
    }
}
