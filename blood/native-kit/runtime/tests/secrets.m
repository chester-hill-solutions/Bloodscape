// Test the Security adapter without opening a person's Keychain. Include the
// implementation only in this standalone test executable, outside the browser target.
#import "../native/host.h"
#import <Security/Security.h>
#import <Security/SecTask.h>
#include <assert.h>

static BOOL entitled, locked, denyRead, duplicate;
static NSMutableDictionary *loginItems, *protectedItems;
static unsigned reads, updates, adds;
static CFTypeRef TestEntitlement(SecTaskRef task, CFStringRef key, CFErrorRef *error) {
    assert(task && !error);
    return entitled && CFEqual(key, CFSTR("com.apple.application-identifier")) ? CFRetain(CFSTR("TEST.app")) : NULL;
}
static NSMutableDictionary *items(NSDictionary *query) {
    assert([query[(__bridge id)kSecAttrService] isEqual:@"sample"]);
    return [query[(__bridge id)kSecUseDataProtectionKeychain] boolValue] ? protectedItems : loginItems;
}
static OSStatus TestLookup(CFDictionaryRef ref, CFTypeRef *out) {
    NSDictionary *query = (__bridge NSDictionary *)ref;
    NSDictionary *store = items(query);
    NSString *account = query[(__bridge id)kSecAttrAccount];
    if (locked) return errSecInteractionNotAllowed;
    if ([query[(__bridge id)kSecReturnData] boolValue]) {
        reads++;
        if (denyRead) return errSecUserCanceled;
        if (!store[account]) return errSecItemNotFound;
        *out = CFBridgingRetain(store[account]);
    } else {
        assert([query[(__bridge id)kSecReturnAttributes] boolValue]);
        NSMutableArray *rows = [NSMutableArray array];
        for (NSString *key in store)
            if (!account || [key isEqual:account]) [rows addObject:@{(__bridge id)kSecAttrAccount:key}];
        if (!rows.count) return errSecItemNotFound;
        if (duplicate) [rows addObject:rows.firstObject];
        *out = CFBridgingRetain(rows);
    }
    return errSecSuccess;
}
static OSStatus TestAdd(CFDictionaryRef ref, CFTypeRef *out) {
    adds++;
    NSDictionary *query = (__bridge NSDictionary *)ref;
    NSMutableDictionary *store = items(query);
    NSString *account = query[(__bridge id)kSecAttrAccount];
    assert(!out && account);
    if (store[account]) return errSecDuplicateItem;
    if ([account isEqual:@"protected"]) {
        assert(store == protectedItems && query[(__bridge id)kSecAttrAccessControl]);
        assert(!query[(__bridge id)kSecAttrAccessible]);
    } else if (store == protectedItems) {
        assert([query[(__bridge id)kSecAttrAccessible] isEqual:(__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly]);
    }
    store[account] = query[(__bridge id)kSecValueData];
    return errSecSuccess;
}
static OSStatus TestUpdate(CFDictionaryRef ref, CFDictionaryRef changes) {
    updates++;
    NSDictionary *query = (__bridge NSDictionary *)ref;
    NSMutableDictionary *store = items(query);
    NSString *account = query[(__bridge id)kSecAttrAccount];
    if (!store[account]) return errSecItemNotFound;
    store[account] = ((__bridge NSDictionary *)changes)[(__bridge id)kSecValueData];
    return errSecSuccess;
}
static OSStatus TestRemoveItem(CFDictionaryRef ref) {
    NSDictionary *query = (__bridge NSDictionary *)ref;
    NSMutableDictionary *store = items(query);
    NSString *account = query[(__bridge id)kSecAttrAccount];
    if (!store[account]) return errSecItemNotFound;
    [store removeObjectForKey:account];
    return errSecSuccess;
}
#define SecTaskCopyValueForEntitlement TestEntitlement
#define SecItemCopyMatching TestLookup
#define SecItemAdd TestAdd
#define SecItemUpdate TestUpdate
#define SecItemDelete TestRemoveItem
#import "../native/secrets.m"

int main(void) {
    @autoreleasepool {
        loginItems = [NSMutableDictionary dictionary];
        protectedItems = [NSMutableDictionary dictionary];
        NSString *set = @"preview_secret_set", *get = @"preview_secret_get", *list = @"preview_secret_list";
        NSDictionary *presence = @{@"service":@"sample",@"account":@"protected",@"value":@"fixture",@"userPresence":@YES};
        NSDictionary *link = @{@"service":@"sample",@"account":@"profile",@"value":@"first",@"createOnly":@YES};
        assert([SecretCall(set,presence)[@"code"] isEqual:@"unavailable"] && !adds && !updates && !reads);
        assert([SecretCall(set,link)[@"stored"] boolValue] && loginItems.count == 1);
        assert(SecretCall(set,link)[@"error"] && !updates);
        duplicate = YES;
        assert([SecretCall(@"preview_secret_delete",link)[@"code"] isEqual:@"ambiguous"] && loginItems.count == 1);
        assert([SecretCall(get,link)[@"code"] isEqual:@"ambiguous"] && !reads);
        duplicate = NO;
        entitled = YES;
        NSMutableDictionary *upgrade = [link mutableCopy];
        upgrade[@"userPresence"] = @YES;
        assert([SecretCall(set,upgrade)[@"code"] isEqual:@"already_exists"] && !updates && !protectedItems.count);
        assert([SecretCall(set,presence)[@"stored"] boolValue] && protectedItems.count == 1);
        assert([SecretCall(set,presence)[@"code"] isEqual:@"already_exists"] && !updates);
        assert([SecretCall(list,link)[@"accounts"] isEqual:@[@"profile"]]);
        assert([SecretCall(list,@{@"service":@"sample"})[@"accounts"] count] == 2 && !reads);
        assert([SecretCall(get,link)[@"value"] isEqual:@"first"]);
        assert([SecretCall(get,presence)[@"value"] isEqual:@"fixture"]);
        denyRead = YES;
        assert(SecretCall(get,presence)[@"error"] && reads == 3);
        denyRead = NO;
        locked = YES;
        assert(SecretCall(list,link)[@"error"] && SecretCall(set,link)[@"error"]);
        locked = NO;
        loginItems[@"protected"] = protectedItems[@"protected"];
        assert([SecretCall(get,presence)[@"code"] isEqual:@"ambiguous"] && reads == 3);
        [loginItems removeObjectForKey:@"protected"];
        assert([SecretCall(@"preview_secret_delete",link)[@"deleted"] boolValue] && !loginItems.count);
        assert(![SecretCall(@"preview_secret_delete",link)[@"deleted"] boolValue]);
        assert([SecretCall(get,link)[@"code"] isEqual:@"not_found"]);
        assert([SecretCall(set,link)[@"stored"] boolValue] && protectedItems.count == 2);
        duplicate = YES;
        assert([SecretCall(set,link)[@"code"] isEqual:@"ambiguous"]);
        duplicate = NO;
        protectedItems[@"profile"] = [NSData data];
        assert([SecretCall(get,link)[@"code"] isEqual:@"unreadable"]);
    }
    return 0;
}
