#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const JVOLocalWhisperErrorDomain;

typedef NS_ERROR_ENUM(JVOLocalWhisperErrorDomain, JVOLocalWhisperError) {
    JVOLocalWhisperErrorUnavailable = 1,
    JVOLocalWhisperErrorNoAudio = 2,
    JVOLocalWhisperErrorAudioWriteFailed = 3,
    JVOLocalWhisperErrorLaunchFailed = 4,
    JVOLocalWhisperErrorTranscriptionFailed = 5,
    JVOLocalWhisperErrorTimedOut = 6,
    JVOLocalWhisperErrorCancelled = 7,
};

@interface JVOLocalWhisperTranscriber : NSObject <JVOCommandAudioTranscribing>

- (instancetype)init;
- (instancetype)initWithExecutablePath:(NSString *)executablePath
                             modelPath:(NSString *)modelPath
                        preRollSeconds:(NSTimeInterval)preRollSeconds;

@end

NS_ASSUME_NONNULL_END
