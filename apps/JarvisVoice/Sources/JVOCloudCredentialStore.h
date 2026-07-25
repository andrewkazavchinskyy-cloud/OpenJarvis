#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const JVOCloudCredentialStoreErrorDomain;
FOUNDATION_EXPORT NSString *const JVOCredentialAccountXAI;
FOUNDATION_EXPORT NSString *const JVOCredentialAccountGemini;
FOUNDATION_EXPORT NSString *const JVOCredentialAccountOpenRouter;

typedef NS_ENUM(NSInteger, JVOCloudCredentialSource) {
    JVOCloudCredentialSourceNone,
    JVOCloudCredentialSourceEnvironment,
    JVOCloudCredentialSourceKeychain,
    JVOCloudCredentialSourceLegacyKeychain,
};

@interface JVOCloudCredentialStore : NSObject
+ (nullable NSString *)credentialForAccount:(NSString *)account;
+ (BOOL)hasCredentialForAccount:(NSString *)account;
+ (JVOCloudCredentialSource)sourceForAccount:(NSString *)account;
+ (BOOL)setCredential:(NSString *)credential
           forAccount:(NSString *)account
                error:(NSError **)error;
+ (BOOL)removeCredentialForAccount:(NSString *)account error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
