#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const JVOAudioCaptureErrorDomain;

typedef NS_ERROR_ENUM(JVOAudioCaptureErrorDomain, JVOAudioCaptureErrorCode) {
    JVOAudioCaptureErrorDeviceNotFound = 1,
    JVOAudioCaptureErrorDeviceUnavailable,
    JVOAudioCaptureErrorInvalidFormat,
    JVOAudioCaptureErrorEngineStartFailed,
    JVOAudioCaptureErrorDefaultDeviceRequired,
};

@interface JVOAudioCapture : NSObject <JVOAudioCapturing>

@property(nonatomic, copy, readonly) NSString *selectedDeviceUID;
@property(nonatomic, readonly) AudioDeviceID selectedDeviceID;
@property(nonatomic, copy, nullable) JVOErrorHandler errorHandler;

- (instancetype)initWithDeviceUID:(NSString *)deviceUID NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
