#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface JVOModelRoute : NSObject

@property(nonatomic, copy, readonly) NSString *model;
@property(nonatomic, copy, readonly) NSString *reasoningEffort;

- (instancetype)init NS_UNAVAILABLE;

@end

@interface JVOModelRouter : NSObject

+ (JVOModelRoute *)routeForCommand:(NSString *)command;

@end

NS_ASSUME_NONNULL_END
