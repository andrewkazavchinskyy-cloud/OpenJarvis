#import "JVOCloudCredentialStore.h"

#import <Security/Security.h>

NSErrorDomain const JVOCloudCredentialStoreErrorDomain =
    @"com.andrej.jarvisvoice.CloudCredentialStore";
NSString *const JVOCredentialAccountXAI = @"XAI_API_KEY";
NSString *const JVOCredentialAccountGemini = @"GEMINI_API_KEY";
NSString *const JVOCredentialAccountOpenRouter = @"OPENROUTER_API_KEY";

static NSString *const JVOCredentialService = @"Jarvis Voice Keys";
static NSString *const JVOLegacyCredentialService = @"OpenJarvis Cloud Keys";
static const NSUInteger JVOMaximumCredentialCharacters = 8192;

static NSError *JVOCredentialError(OSStatus status, NSString *operation) {
    NSString *description = [NSString stringWithFormat:
        @"Could not %@ the API key (Keychain status %d).", operation, (int)status];
    return [NSError errorWithDomain:JVOCloudCredentialStoreErrorDomain
                               code:status
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

static NSDictionary *JVOCredentialQuery(NSString *service, NSString *account) {
    return @{
        (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService : service,
        (__bridge id)kSecAttrAccount : account,
    };
}

static NSString *JVOReadKeychainCredential(NSString *service, NSString *account) {
    NSMutableDictionary *query = [JVOCredentialQuery(service, account) mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess || result == NULL) {
        if (result != NULL) {
            CFRelease(result);
        }
        return nil;
    }
    NSData *data = CFBridgingRelease(result);
    NSString *credential = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return credential.length > 0 ? credential : nil;
}

@implementation JVOCloudCredentialStore

+ (nullable NSString *)credentialForAccount:(NSString *)account {
    if (account.length == 0) {
        return nil;
    }
    NSString *environmentCredential = NSProcessInfo.processInfo.environment[account];
    if (environmentCredential.length > 0) {
        return environmentCredential;
    }
    NSString *credential = JVOReadKeychainCredential(JVOCredentialService, account);
    if (credential.length > 0) {
        return credential;
    }
    return JVOReadKeychainCredential(JVOLegacyCredentialService, account);
}

+ (BOOL)hasCredentialForAccount:(NSString *)account {
    return [self credentialForAccount:account].length > 0;
}

+ (JVOCloudCredentialSource)sourceForAccount:(NSString *)account {
    if (account.length == 0) {
        return JVOCloudCredentialSourceNone;
    }
    if (NSProcessInfo.processInfo.environment[account].length > 0) {
        return JVOCloudCredentialSourceEnvironment;
    }
    if (JVOReadKeychainCredential(JVOCredentialService, account).length > 0) {
        return JVOCloudCredentialSourceKeychain;
    }
    if (JVOReadKeychainCredential(JVOLegacyCredentialService, account).length > 0) {
        return JVOCloudCredentialSourceLegacyKeychain;
    }
    return JVOCloudCredentialSourceNone;
}

+ (BOOL)setCredential:(NSString *)credential
           forAccount:(NSString *)account
                error:(NSError **)error {
    NSString *normalized = [credential stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (account.length == 0 || normalized.length == 0 ||
        normalized.length > JVOMaximumCredentialCharacters) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:JVOCloudCredentialStoreErrorDomain
                                         code:errSecParam
                                     userInfo:@{
                NSLocalizedDescriptionKey : @"Enter a valid API key."
            }];
        }
        return NO;
    }
    NSData *data = [normalized dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *query = JVOCredentialQuery(JVOCredentialService, account);
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
        (__bridge CFDictionaryRef)@{(__bridge id)kSecValueData : data});
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        item[(__bridge id)kSecValueData] = data;
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (status != errSecSuccess) {
        if (error != NULL) {
            *error = JVOCredentialError(status, @"save");
        }
        return NO;
    }
    return YES;
}

+ (BOOL)removeCredentialForAccount:(NSString *)account error:(NSError **)error {
    if (account.length == 0) {
        if (error != NULL) {
            *error = JVOCredentialError(errSecParam, @"remove");
        }
        return NO;
    }
    OSStatus failureStatus = errSecSuccess;
    for (NSString *service in @[JVOCredentialService, JVOLegacyCredentialService]) {
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)
            JVOCredentialQuery(service, account));
        if (status != errSecSuccess && status != errSecItemNotFound &&
            failureStatus == errSecSuccess) {
            failureStatus = status;
        }
    }
    if (failureStatus != errSecSuccess) {
        if (error != NULL) {
            *error = JVOCredentialError(failureStatus, @"remove");
        }
        return NO;
    }
    return YES;
}

@end
