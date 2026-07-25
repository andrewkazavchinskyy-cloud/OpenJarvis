#import <Foundation/Foundation.h>

#import "JVOCloudCredentialStore.h"

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

int main(void) {
    @autoreleasepool {
        NSError *error = nil;
        JVOAssert(![JVOCloudCredentialStore setCredential:@"   "
                                                   forAccount:JVOCredentialAccountXAI
                                                        error:&error] &&
                      [error.domain isEqualToString:JVOCloudCredentialStoreErrorDomain],
                  @"Blank credentials must be rejected before touching Keychain.");
        NSString *oversized = [@"x" stringByPaddingToLength:8193
                                                withString:@"x"
                                           startingAtIndex:0];
        error = nil;
        JVOAssert(![JVOCloudCredentialStore setCredential:oversized
                                                   forAccount:JVOCredentialAccountGemini
                                                        error:&error],
                  @"Oversized credentials must be rejected before touching Keychain.");
        JVOAssert([JVOCloudCredentialStore sourceForAccount:@""] ==
                      JVOCloudCredentialSourceNone,
                  @"An empty account must never resolve a credential source.");
        puts("CredentialStoreTests: PASS");
    }
    return 0;
}
