#import "host.h"
#import <Security/Security.h>
#import <Security/SecTask.h>

static NSString *SecretString(Object args, NSString *key) {
    id value = args[key];
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSMutableDictionary *SecretQuery(NSString *service, NSString *account) {
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    query[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
    if (service.length) query[(__bridge id)kSecAttrService] = service;
    if (account.length) query[(__bridge id)kSecAttrAccount] = account;
    return query;
}

// Apple's TN3137: the file-based login Keychain does not implement iOS
// access controls. Never report a user-presence requirement it cannot enforce.
static BOOL CanProtectKeychainItems(void) {
    SecTaskRef task = SecTaskCreateFromSelf(NULL);
    if (!task) return NO;
    id app = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.application-identifier"), NULL));
    id groups = CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("keychain-access-groups"), NULL));
    CFRelease(task);
    return ([app isKindOfClass:NSString.class] && [app length]) || ([groups isKindOfClass:NSArray.class] && [groups count]);
}

static Object SecretIndex(NSDictionary *match) {
    NSMutableDictionary *query = [match mutableCopy];
    query[(__bridge id)kSecReturnAttributes] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) return @{@"accounts": @[]};
    if (status != errSecSuccess) return Failure([NSString stringWithFormat:@"Keychain list failed (%ld)", (long)status]);
    NSArray *items = CFBridgingRelease(result);
    if (![items isKindOfClass:NSArray.class]) return Failure(@"Unreadable Keychain index");
    NSMutableArray *accounts = [NSMutableArray array];
    for (NSDictionary *item in items) {
        if (![item isKindOfClass:NSDictionary.class]) return Failure(@"Unreadable Keychain item");
        NSString *account = item[(__bridge id)kSecAttrAccount];
        if (![account isKindOfClass:NSString.class] || !account.length) return Failure(@"Unreadable Keychain account");
        [accounts addObject:account];
    }
    return @{@"accounts": accounts};
}

Object SecretCall(NSString *name, Object args) {
    if (![args isKindOfClass:NSDictionary.class]) return Failure(@"Expected arguments");
    NSString *service = SecretString(args, @"service");
    if (!service.length) return Failure(@"service is required");
    NSString *account = SecretString(args, @"account");
    BOOL list = [name isEqualToString:@"preview_secret_list"];
    if (!list && !account.length) return Failure(@"account is required");
    BOOL userPresence = [name isEqual:@"preview_secret_set"] && [args[@"userPresence"] boolValue];
    BOOL dataProtection = CanProtectKeychainItems();
    if (userPresence && !dataProtection)
        return Problem(@"unavailable", @"User presence requires a build with Data Protection Keychain access. No credential was saved.");
    NSMutableDictionary *query = SecretQuery(service, account);
    // Upgrading a local build must not strand credentials in the login
    // Keychain. Locate an existing item by metadata, never by trying to
    // read a value from a second store after denial or cancellation.
    Object legacy = SecretIndex(query);
    if (legacy[@"error"]) return legacy;
    NSArray *accounts = legacy[@"accounts"];
    if (dataProtection) {
        query[(__bridge id)kSecUseDataProtectionKeychain] = @YES;
        Object current = SecretIndex(query);
        if (current[@"error"]) return current;
        accounts = [accounts arrayByAddingObjectsFromArray:current[@"accounts"]];
    }
    if (list) return @{@"accounts":accounts};
    if (accounts.count > 1 || (accounts.count && ![accounts.firstObject isEqual:account]))
        return Problem(@"ambiguous", @"No unique exact Keychain match. No credential was changed.");
    if (accounts.count && userPresence)
        return Problem(@"already_exists", @"User presence requires a new entry. The existing credential was left unchanged.");
    if ([legacy[@"accounts"] count]) {
        [query removeObjectForKey:(__bridge id)kSecUseDataProtectionKeychain];
        dataProtection = NO;
    }
    if ([name isEqualToString:@"preview_secret_set"]) {
        NSString *value = SecretString(args, @"value");
        if (!value.length) return Failure(@"value is required");
        NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *update = @{(__bridge id)kSecValueData: data};
        // A confirmed profile link must never overwrite an existing identity,
        // even if the entry changed between review and commit.
        // Updating only the value would silently retain a weaker access
        // policy. Never replace an existing entry when presence is required.
        OSStatus status = userPresence || [args[@"createOnly"] boolValue] ? errSecItemNotFound :
            SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)update);
        if (status == errSecSuccess) return @{@"stored": @YES};
        if (status != errSecItemNotFound) return Failure([NSString stringWithFormat:@"Keychain update failed (%ld)", (long)status]);
        NSMutableDictionary *add = [query mutableCopy];
        add[(__bridge id)kSecValueData] = data;
        if (userPresence) {
            CFErrorRef error = NULL;
            SecAccessControlRef control = SecAccessControlCreateWithFlags(NULL, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecAccessControlUserPresence, &error);
            if (!control) {
                if (error) CFRelease(error);
                return Failure(@"Could not require user presence for this Keychain item.");
            }
            add[(__bridge id)kSecAttrAccessControl] = (__bridge_transfer id)control;
        } else if (dataProtection) {
            add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
        }
        status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
        if (userPresence && status == errSecDuplicateItem)
            return Problem(@"already_exists", @"The existing credential was left unchanged. User presence requires a new entry.");
        if (status != errSecSuccess) return Failure([NSString stringWithFormat:@"Keychain add failed (%ld)", (long)status]);
        return @{@"stored": @YES};
    }
    if ([name isEqualToString:@"preview_secret_get"]) {
        query[(__bridge id)kSecReturnData] = @YES;
        query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
        CFTypeRef result = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (status == errSecItemNotFound) return Problem(@"not_found", @"No saved secret matches.");
        if (status != errSecSuccess) return Failure([NSString stringWithFormat:@"Keychain read failed (%ld)", (long)status]);
        NSData *data = CFBridgingRelease(result);
        NSString *value = [data isKindOfClass:NSData.class] ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        if (!value.length) return Problem(@"unreadable", @"Saved secret is unreadable.");
        return @{@"value": value};
    }
    if ([name isEqualToString:@"preview_secret_delete"]) {
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        if (status == errSecSuccess) return @{@"deleted": @YES};
        if (status == errSecItemNotFound) return @{@"deleted": @NO};
        return Failure([NSString stringWithFormat:@"Keychain delete failed (%ld)", (long)status]);
    }
    return Problem(@"unknown_tool", @"Unknown secret operation");
}
