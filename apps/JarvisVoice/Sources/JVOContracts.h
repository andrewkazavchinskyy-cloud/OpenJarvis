#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, JVOVoiceState) {
    JVOVoiceStateDisabled,
    JVOVoiceStateArmed,
    JVOVoiceStateListening,
    JVOVoiceStateFinalizing,
    JVOVoiceStateRunning,
    JVOVoiceStateFailed,
};

typedef NS_ENUM(NSInteger, JVOJobState) {
    JVOJobStateStarting,
    JVOJobStateRunning,
    JVOJobStateCompleted,
    JVOJobStateFailed,
    JVOJobStateCancelled,
};

FOUNDATION_EXPORT NSString *const JVOProviderAutomatic;
FOUNDATION_EXPORT NSString *const JVOProviderCodex;
FOUNDATION_EXPORT NSString *const JVOProviderXAI;
FOUNDATION_EXPORT NSString *const JVOProviderGemini;
FOUNDATION_EXPORT NSString *const JVOProviderOpenRouter;

@interface JVOPresenceSnapshot : NSObject
@property(nonatomic, readonly) BOOL displayAwake;
@property(nonatomic, readonly) BOOL sessionActive;
@property(nonatomic, readonly) BOOL physicalInputObserved;
@property(nonatomic, readonly) BOOL selectedMicrophoneConnected;
@property(nonatomic, readonly, getter=isArmed) BOOL armed;
@property(nonatomic, copy, readonly) NSString *reason;
- (instancetype)initWithDisplayAwake:(BOOL)displayAwake
                       sessionActive:(BOOL)sessionActive
               physicalInputObserved:(BOOL)physicalInputObserved
         selectedMicrophoneConnected:(BOOL)selectedMicrophoneConnected
                              reason:(NSString *)reason NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface JVOCommandRequest : NSObject
@property(nonatomic, copy, readonly) NSString *command;
@property(nonatomic, copy, readonly) NSString *workingDirectory;
@property(nonatomic, copy, readonly) NSString *provider;
@property(nonatomic, copy, readonly) NSString *model;
@property(nonatomic, copy, readonly) NSString *reasoningEffort;
- (instancetype)initWithCommand:(NSString *)command
               workingDirectory:(NSString *)workingDirectory
                       provider:(NSString *)provider
                          model:(NSString *)model
                reasoningEffort:(NSString *)reasoningEffort NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface JVOJobEvent : NSObject
@property(nonatomic, readonly) JVOJobState state;
@property(nonatomic, copy, readonly, nullable) NSString *threadID;
@property(nonatomic, copy, readonly, nullable) NSString *message;
@property(nonatomic, copy, readonly, nullable) NSString *provider;
@property(nonatomic, copy, readonly, nullable) NSString *model;
@property(nonatomic, strong, readonly) NSDate *timestamp;
- (instancetype)initWithState:(JVOJobState)state
                     threadID:(nullable NSString *)threadID
                      message:(nullable NSString *)message
                    timestamp:(NSDate *)timestamp;
- (instancetype)initWithState:(JVOJobState)state
                     threadID:(nullable NSString *)threadID
                      message:(nullable NSString *)message
                     provider:(nullable NSString *)provider
                        model:(nullable NSString *)model
                    timestamp:(NSDate *)timestamp NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

typedef void (^JVOPresenceHandler)(JVOPresenceSnapshot *snapshot);
typedef void (^JVOAudioBufferHandler)(AVAudioPCMBuffer *buffer, AVAudioTime * _Nullable time);
typedef void (^JVOWakeHandler)(NSString *initialCommandText, BOOL transcriptIsFinal);
typedef void (^JVOTranscriptHandler)(NSString *text, BOOL isFinal);
typedef void (^JVOErrorHandler)(NSError *error);
typedef void (^JVOCommandAudioTranscriptionHandler)(NSString * _Nullable transcript,
                                                     NSError * _Nullable error);
typedef void (^JVOJobEventHandler)(NSUUID *jobID, JVOJobEvent *event);

@protocol JVOPresenceMonitoring <NSObject>
@property(nonatomic, strong, readonly, nullable) JVOPresenceSnapshot *currentSnapshot;
- (void)startWithHandler:(JVOPresenceHandler)handler;
- (void)stop;
@end

@protocol JVOAudioCapturing <NSObject>
@property(nonatomic, copy, readonly, nullable) NSString *selectedDeviceUID;
- (BOOL)startWithBufferHandler:(JVOAudioBufferHandler)handler error:(NSError **)error;
- (void)stop;
@end

@protocol JVOWakeWordDetecting <NSObject>
- (void)startWithWakeHandler:(JVOWakeHandler)wakeHandler errorHandler:(JVOErrorHandler)errorHandler;
- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer;
- (void)stop;
@end

@protocol JVOSpeechTranscribing <NSObject>
- (void)startWithTranscriptHandler:(JVOTranscriptHandler)transcriptHandler errorHandler:(JVOErrorHandler)errorHandler;
- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer;
- (void)finish;
- (void)cancel;
@end

@protocol JVOCommandAudioTranscribing <NSObject>
@property(nonatomic, readonly, getter=isAvailable) BOOL available;
- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer;
- (void)beginCommand;
- (void)finishCommandWithCompletion:(JVOCommandAudioTranscriptionHandler)completion;
- (void)cancelCommand;
- (void)stop;
@end

@protocol JVOCodexRunning <NSObject>
- (NSUUID *)startRequest:(JVOCommandRequest *)request
            eventHandler:(JVOJobEventHandler)eventHandler
                   error:(NSError **)error;
- (void)cancelJob:(NSUUID *)jobID;
@end

NS_ASSUME_NONNULL_END
