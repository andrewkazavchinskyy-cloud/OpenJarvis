#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const JVOAppleSpeechEngineErrorDomain;

typedef NS_ERROR_ENUM(JVOAppleSpeechEngineErrorDomain, JVOAppleSpeechEngineErrorCode) {
    JVOAppleSpeechEngineErrorAuthorizationDenied = 1,
    JVOAppleSpeechEngineErrorRecognizerUnavailable,
    JVOAppleSpeechEngineErrorOnDeviceRecognitionUnavailable,
    JVOAppleSpeechEngineErrorRecognitionFailed,
};

@interface JVOAppleSpeechEngine : NSObject <JVOSpeechTranscribing>

@property(nonatomic, copy, readonly) NSLocale *locale;

- (instancetype)init;

@end

NS_ASSUME_NONNULL_END
