#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const JVOPreferredMicrophoneName;
FOUNDATION_EXPORT NSString *const JVOSelectedMicrophoneUIDDefaultsKey;

@interface JVOAudioInputDevice : NSObject
@property(nonatomic, readonly) AudioDeviceID deviceID;
@property(nonatomic, copy, readonly) NSString *UID;
@property(nonatomic, copy, readonly) NSString *name;
@property(nonatomic, readonly) UInt32 transportType;
- (instancetype)initWithDeviceID:(AudioDeviceID)deviceID
                             UID:(NSString *)UID
                            name:(NSString *)name
                   transportType:(UInt32)transportType NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@protocol JVOAudioDeviceSystem <NSObject>
- (nullable NSArray<JVOAudioInputDevice *> *)inputDevicesWithError:(NSError **)error;
- (BOOL)startObservingDeviceListWithHandler:(dispatch_block_t)handler error:(NSError **)error;
- (void)stopObservingDeviceList;
@end

typedef void (^JVOAudioDeviceChangeHandler)(void);

@protocol JVOAudioDeviceMonitoring <NSObject>
@property(nonatomic, copy, readonly, nullable) NSString *selectedDeviceUID;
@property(nonatomic, copy, readonly) NSArray<JVOAudioInputDevice *> *availableInputDevices;
@property(nonatomic, readonly) BOOL selectedDeviceConnected;
- (void)startWithChangeHandler:(JVOAudioDeviceChangeHandler)handler;
- (void)stop;
@end

@interface JVOAudioDeviceMonitor : NSObject <JVOAudioDeviceMonitoring>
@property(nonatomic, copy, readonly, nullable) NSString *selectedDeviceUID;
@property(nonatomic, copy, readonly) NSArray<JVOAudioInputDevice *> *availableInputDevices;
@property(nonatomic, readonly) BOOL selectedDeviceConnected;
@property(nonatomic, readonly, getter=isMonitoring) BOOL monitoring;
- (instancetype)init;
- (instancetype)initWithUserDefaults:(NSUserDefaults *)userDefaults
                        deviceSystem:(id<JVOAudioDeviceSystem>)deviceSystem NS_DESIGNATED_INITIALIZER;
- (void)startWithChangeHandler:(JVOAudioDeviceChangeHandler)handler;
- (void)stop;
- (void)selectDeviceUID:(nullable NSString *)deviceUID;
- (void)refresh;
+ (BOOL)isPhysicalInputDevice:(JVOAudioInputDevice *)device;
@end

NS_ASSUME_NONNULL_END
