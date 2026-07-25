#import <Foundation/Foundation.h>
#import <ServiceManagement/ServiceManagement.h>

NS_ASSUME_NONNULL_BEGIN

@protocol JVOLoginItemServicing <NSObject>
@property(nonatomic, readonly) SMAppServiceStatus status;
- (BOOL)registerAndReturnError:(NSError * _Nullable * _Nullable)error;
- (BOOL)unregisterAndReturnError:(NSError * _Nullable * _Nullable)error;
@end

@interface JVOLoginItem : NSObject
@property(nonatomic, readonly, getter=isEnabled) BOOL enabled;
@property(nonatomic, readonly) BOOL requiresApproval;
- (instancetype)init;
- (instancetype)initWithService:(id<JVOLoginItemServicing>)service NS_DESIGNATED_INITIALIZER;
- (BOOL)setEnabled:(BOOL)enabled error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
