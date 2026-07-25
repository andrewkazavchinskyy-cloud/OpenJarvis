#import <Foundation/Foundation.h>

#import "JVOContracts.h"
#import "JVOTextSpeaker.h"

@class JVOAppDelegate;
@class JVOAudioInputDevice;
@protocol JVOAudioDeviceMonitoring;

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSString *const JVOShowNotificationContentDefaultsKey;
FOUNDATION_EXPORT NSString *const JVOSpeakResponseContentDefaultsKey;


typedef id<JVOAudioCapturing> _Nonnull (^JVOAudioCaptureFactory)(NSString *deviceUID);
typedef id<JVOWakeWordDetecting> _Nonnull (^JVOWakeDetectorFactory)(void);
typedef id<JVOSpeechTranscribing> _Nonnull (^JVOSpeechEngineFactory)(void);

@interface JVOVoiceCoordinator : NSObject

- (instancetype)initWithAppDelegate:(JVOAppDelegate *)appDelegate;
- (instancetype)initWithAppDelegate:(JVOAppDelegate *)appDelegate
                 audioDeviceMonitor:(id<JVOAudioDeviceMonitoring>)audioDeviceMonitor
                    presenceMonitor:(id<JVOPresenceMonitoring>)presenceMonitor
                        codexRunner:(id<JVOCodexRunning>)codexRunner
                audioCaptureFactory:(JVOAudioCaptureFactory)audioCaptureFactory
                wakeDetectorFactory:(JVOWakeDetectorFactory)wakeDetectorFactory
                 speechEngineFactory:(JVOSpeechEngineFactory)speechEngineFactory
              commandAudioTranscriber:(id<JVOCommandAudioTranscribing>)commandAudioTranscriber
                           textSpeaker:(id<JVOTextSpeaking>)textSpeaker NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)setListeningEnabled:(BOOL)enabled;
- (void)stopCurrentJob;
- (NSArray<JVOAudioInputDevice *> *)availableMicrophones;
- (nullable NSString *)selectedMicrophoneUID;
- (void)selectMicrophoneUID:(nullable NSString *)deviceUID;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
