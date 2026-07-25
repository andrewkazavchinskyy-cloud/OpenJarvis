#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

#import "JVOAudioDeviceMonitor.h"
#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

typedef BOOL (^JVOPresenceBooleanProbe)(void);
typedef NSTimeInterval (^JVOPresenceTimeProbe)(void);

@interface JVOPresenceMonitor : NSObject <JVOPresenceMonitoring>
@property(nonatomic, strong, readonly, nullable) JVOPresenceSnapshot *currentSnapshot;
- (instancetype)init;
- (instancetype)initWithAudioDeviceMonitor:(id<JVOAudioDeviceMonitoring>)audioDeviceMonitor;
- (instancetype)initWithAudioDeviceMonitor:(id<JVOAudioDeviceMonitoring>)audioDeviceMonitor
                workspaceNotificationCenter:(NSNotificationCenter *)notificationCenter
                          displayAwakeProbe:(JVOPresenceBooleanProbe)displayAwakeProbe
                          sessionActiveProbe:(JVOPresenceBooleanProbe)sessionActiveProbe
                                HIDIdleProbe:(JVOPresenceTimeProbe)HIDIdleProbe
                              monotonicProbe:(JVOPresenceTimeProbe)monotonicProbe NS_DESIGNATED_INITIALIZER;
- (void)startWithHandler:(JVOPresenceHandler)handler;
- (void)stop;
- (void)refreshPhysicalInputWitness;
@end

NS_ASSUME_NONNULL_END
