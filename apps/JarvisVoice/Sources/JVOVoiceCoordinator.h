#import <Foundation/Foundation.h>

#import "JVOContracts.h"

@class JVOAppDelegate;
@protocol JVOAudioDeviceMonitoring;

NS_ASSUME_NONNULL_BEGIN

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
                 speechEngineFactory:(JVOSpeechEngineFactory)speechEngineFactory NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)setListeningEnabled:(BOOL)enabled;
- (void)stopCurrentJob;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
