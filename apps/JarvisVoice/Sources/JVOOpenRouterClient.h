#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const JVOOpenRouterClientErrorDomain;

typedef void (^JVOOpenRouterModelsCompletion)(
    NSArray<NSString *> * _Nullable modelIdentifiers,
    NSError * _Nullable error);

@interface JVOOpenRouterClient : NSObject <JVOCodexRunning>
+ (BOOL)hasCredential;
+ (void)fetchModelIdentifiersWithCompletion:(JVOOpenRouterModelsCompletion)completion;
@property(nonatomic, readonly, getter=isAvailable) BOOL available;
@end

NS_ASSUME_NONNULL_END
