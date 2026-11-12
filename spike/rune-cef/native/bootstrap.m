#import "CCefAppKit.h"
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>

// Link the browser's actual vendored application class. Do not copy/reimplement it.
void crab_install_cef_application(void) {
    const char *log = getenv("CRAB_RUNE_LOG");
    if (log) { freopen(log, "a", stdout); freopen(log, "a", stderr); }
    [CEFApplication install];
    fprintf(stderr, "bootstrap: installed %s\n", object_getClassName(NSApp));
}

int crab_cef_application_is_preserved(void) {
    BOOL valid = [NSApp isKindOfClass:CEFApplication.class]
        && [NSApp conformsToProtocol:@protocol(CrAppControlProtocol)];
    fprintf(stderr, "bootstrap: class=%s CEF protocol=%s\n",
            object_getClassName(NSApp), valid ? "yes" : "no");
    return valid ? 1 : 0;
}
