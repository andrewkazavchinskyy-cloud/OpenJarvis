#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const JVOQuestionProviderDefaultsKey;
FOUNDATION_EXPORT NSString *const JVOOpenRouterModelDefaultsKey;
FOUNDATION_EXPORT NSString *const JVOOpenRouterAutomaticModel;

@interface JVOModelRoute : NSObject

@property(nonatomic, copy, readonly) NSString *provider;
@property(nonatomic, copy, readonly) NSString *model;
@property(nonatomic, copy, readonly) NSString *reasoningEffort;

- (instancetype)init NS_UNAVAILABLE;

@end

@interface JVOModelRouter : NSObject

+ (JVOModelRoute *)routeForCommand:(NSString *)command;

@end

NS_ASSUME_NONNULL_END
