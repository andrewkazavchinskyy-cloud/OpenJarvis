#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

@interface JVOWakePhraseDetector : NSObject <JVOWakeWordDetecting>

- (instancetype)init;
- (instancetype)initWithSpeechEngine:(id<JVOSpeechTranscribing>)speechEngine NS_DESIGNATED_INITIALIZER;

+ (NSString *)normalizedTranscript:(NSString *)transcript;
+ (BOOL)transcriptHasWakePhraseSuffix:(NSString *)transcript;
+ (nullable NSString *)commandTextAfterWakePhraseInTranscript:(NSString *)transcript;

@end

NS_ASSUME_NONNULL_END
