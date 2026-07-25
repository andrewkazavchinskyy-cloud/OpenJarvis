#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const JVOGeminiClientErrorDomain;

@interface JVOGeminiClient : NSObject <JVOCodexRunning>
+ (BOOL)hasCredential;
@property(nonatomic, readonly, getter=isAvailable) BOOL available;
@end

NS_ASSUME_NONNULL_END
