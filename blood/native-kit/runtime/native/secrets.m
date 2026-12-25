#import "host.h"
#import <Security/Security.h>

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

Object SecretCall(NSString *name, Object args) {
    if (![args isKindOfClass:NSDictionary.class]) return Failure(@"Expected arguments");
    NSString *service = SecretString(args, @"service");
    if (!service.length) return Failure(@"service is required");
    if ([name isEqualToString:@"preview_secret_list"]) {
        NSMutableDictionary *query = SecretQuery(service, @"");
        query[(__bridge id)kSecReturnAttributes] = @YES;
        query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
        CFTypeRef result = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (status == errSecItemNotFound) return @{@"accounts": @[]};
        if (status != errSecSuccess) return Failure([NSString stringWithFormat:@"Keychain list failed (%ld)", (long)status]);
        NSMutableArray *accounts = [NSMutableArray array];
        if ([(__bridge id)result isKindOfClass:NSArray.class]) {
            for (NSDictionary *item in (__bridge NSArray *)result) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *account = item[(__bridge id)kSecAttrAccount];
                if ([account isKindOfClass:NSString.class] && account.length) [accounts addObject:account];
            }
        }
        if (result) CFRelease(result);
        return @{@"accounts": accounts};
    }
    NSString *account = SecretString(args, @"account");
    if (!account.length) return Failure(@"account is required");
    if ([name isEqualToString:@"preview_secret_set"]) {
        NSString *value = SecretString(args, @"value");
        if (!value.length) return Failure(@"value is required");
        NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
        NSMutableDictionary *query = SecretQuery(service, account);
        NSDictionary *update = @{(__bridge id)kSecValueData: data};
        OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)update);
        if (status == errSecSuccess) return @{@"stored": @YES};
        if (status != errSecItemNotFound) return Failure([NSString stringWithFormat:@"Keychain update failed (%ld)", (long)status]);
        NSMutableDictionary *add = SecretQuery(service, account);
        add[(__bridge id)kSecValueData] = data;
        BOOL userPresence = [args[@"userPresence"] boolValue];
        if (userPresence) {
            CFErrorRef error = NULL;
            SecAccessControlRef control = SecAccessControlCreateWithFlags(NULL, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecAccessControlUserPresence, &error);
            if (!control) {
                NSString *reason = error ? CFBridgingRelease(CFErrorCopyDescription(error)) : @"Could not create keychain access control";
                return Failure(reason ?: @"Could not create keychain access control");
            }
            add[(__bridge id)kSecAttrAccessControl] = (__bridge_transfer id)control;
        } else {
            add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
        }
        status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
        if (status != errSecSuccess) return Failure([NSString stringWithFormat:@"Keychain add failed (%ld)", (long)status]);
        return @{@"stored": @YES};
    }
    if ([name isEqualToString:@"preview_secret_get"]) {
        NSMutableDictionary *query = SecretQuery(service, account);
        query[(__bridge id)kSecReturnData] = @YES;
        query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
        CFTypeRef result = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (status == errSecItemNotFound) return Problem(@"not_found", @"No saved secret matches.");
        if (status != errSecSuccess) return Failure([NSString stringWithFormat:@"Keychain read failed (%ld)", (long)status]);
        NSData *data = CFBridgingRelease(result);
        NSString *value = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        if (!value.length) return Problem(@"not_found", @"Saved secret is unreadable.");
        return @{@"value": value};
    }
    if ([name isEqualToString:@"preview_secret_delete"]) {
        NSMutableDictionary *query = SecretQuery(service, account);
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        if (status == errSecSuccess) return @{@"deleted": @YES};
        if (status == errSecItemNotFound) return @{@"deleted": @NO};
        return Failure([NSString stringWithFormat:@"Keychain delete failed (%ld)", (long)status]);
    }
    return Problem(@"unknown_tool", @"Unknown secret operation");
}
