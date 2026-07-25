#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSString *const JVORussianVoiceDefaultsKey;
FOUNDATION_EXPORT NSString *const JVOEnglishVoiceDefaultsKey;


typedef void (^JVOSpeechOutputCompletion)(BOOL finished);

@protocol JVOTextSpeaking <NSObject>
@property(nonatomic, readonly, getter=isSpeaking) BOOL speaking;
- (void)speakText:(NSString *)text completion:(nullable JVOSpeechOutputCompletion)completion;
- (void)stop;
@end

@interface JVOTextSpeaker : NSObject <JVOTextSpeaking>
@end

NS_ASSUME_NONNULL_END
