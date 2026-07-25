#import <Foundation/Foundation.h>

#import "JVOAppleSpeechEngine.h"
#import "JVOAudioCapture.h"
#import "JVOWakePhraseDetector.h"

@interface JVOAppleSpeechEngine (Testing)
+ (NSTimeInterval)rotationIntervalForTesting;
+ (NSTimeInterval)rotationOverlapForTesting;
+ (NSString *)mergedTranscriptForTestingWithBase:(NSString *)baseText newText:(NSString *)newText;
@end

@interface JVOFakeSpeechEngine : NSObject <JVOSpeechTranscribing>
@property(nonatomic, copy, nullable) JVOTranscriptHandler transcriptHandler;
@property(nonatomic, copy, nullable) JVOErrorHandler errorHandler;
@property(nonatomic) NSUInteger cancelCount;
@end

@implementation JVOFakeSpeechEngine
- (void)startWithTranscriptHandler:(JVOTranscriptHandler)transcriptHandler
                      errorHandler:(JVOErrorHandler)errorHandler {
    self.transcriptHandler = transcriptHandler;
    self.errorHandler = errorHandler;
}
- (void)appendAudioBuffer:(__unused AVAudioPCMBuffer *)buffer {}
- (void)finish {}
- (void)cancel {
    self.cancelCount += 1;
    self.transcriptHandler = nil;
    self.errorHandler = nil;
}
- (void)emitTranscript:(NSString *)text final:(BOOL)isFinal {
    self.transcriptHandler(text, isFinal);
}
- (void)emitError:(NSError *)error {
    self.errorHandler(error);
}
@end

static NSUInteger JVOFailureCount = 0;

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        JVOFailureCount += 1;
        NSLog(@"FAIL: %@", message);
    }
}

static void TestWakePhraseNormalization(void) {
    JVOAssert([[JVOWakePhraseDetector normalizedTranscript:@"  ХАЙ,  ДЖАРВИС!!! "]
                  isEqualToString:@"хай джарвис"],
              @"normalization lowercases Russian and collapses punctuation");
    JVOAssert([JVOWakePhraseDetector transcriptHasWakePhraseSuffix:@"please, HI JARVIS!"],
              @"English wake phrase is an exact normalized suffix");
    JVOAssert([JVOWakePhraseDetector transcriptHasWakePhraseSuffix:@"ну же — хай, Джарвис"],
              @"Russian wake phrase is an exact normalized suffix");
    JVOAssert(![JVOWakePhraseDetector transcriptHasWakePhraseSuffix:@"please hijarvis"],
              @"joined English words do not match");
    JVOAssert(![JVOWakePhraseDetector transcriptHasWakePhraseSuffix:@"high jarvis"],
              @"nearby English words do not match");
    JVOAssert(![JVOWakePhraseDetector transcriptHasWakePhraseSuffix:@"хай джарвису"],
              @"Russian inflection does not match the exact phrase");
}

static void TestStablePartialDeduplication(void) {
    JVOFakeSpeechEngine *engine = [[JVOFakeSpeechEngine alloc] init];
    JVOWakePhraseDetector *detector = [[JVOWakePhraseDetector alloc] initWithSpeechEngine:engine];
    __block NSUInteger wakeCount = 0;
    __block NSUInteger errorCount = 0;
    __block NSString *initialCommand = nil;
    __block BOOL wakeWasFinal = NO;
    [detector startWithWakeHandler:^(NSString *text, BOOL isFinal) {
        wakeCount += 1;
        initialCommand = text;
        wakeWasFinal = isFinal;
    } errorHandler:^(__unused NSError *error) {
        errorCount += 1;
    }];

    [engine emitTranscript:@"hi jarvis" final:NO];
    JVOAssert(wakeCount == 0, @"one unstable partial does not wake");
    [engine emitTranscript:@"hi jarvis открой Spotify" final:NO];
    JVOAssert(wakeCount == 1, @"two consecutive wake partials wake once");
    JVOAssert([initialCommand isEqualToString:@"открой Spotify"],
              @"words after the wake phrase are preserved for command capture");
    JVOAssert(!wakeWasFinal, @"stable partial wake preserves its non-final state");
    [engine emitTranscript:@"hi jarvis открой Spotify конец" final:YES];
    JVOAssert(wakeCount == 1, @"later duplicate partials and final result are suppressed");
    JVOAssert(errorCount == 0, @"normal wake detection does not report an error");

    [detector stop];
    JVOAssert(engine.cancelCount == 1, @"stopping wake detection cancels recognition");
    [detector startWithWakeHandler:^(NSString *text, BOOL isFinal) {
        wakeCount += 1;
        initialCommand = text;
        wakeWasFinal = isFinal;
    } errorHandler:^(__unused NSError *error) {
        errorCount += 1;
    }];
    [engine emitTranscript:@"Хэй Джервис, проверь почту, конец" final:YES];
    JVOAssert(wakeCount == 2, @"a final Russian recognition variant wakes immediately");
    JVOAssert([initialCommand isEqualToString:@"проверь почту, конец"] && wakeWasFinal,
              @"a final continuous wake command is handed off completely");
}

static void TestWakeErrorForwarding(void) {
    JVOFakeSpeechEngine *engine = [[JVOFakeSpeechEngine alloc] init];
    JVOWakePhraseDetector *detector = [[JVOWakePhraseDetector alloc] initWithSpeechEngine:engine];
    __block NSError *receivedError = nil;
    [detector startWithWakeHandler:^(__unused NSString *text, __unused BOOL isFinal) {
    } errorHandler:^(NSError *error) {
        receivedError = error;
    }];
    NSError *expected = [NSError errorWithDomain:@"test" code:42 userInfo:nil];
    [engine emitError:expected];
    JVOAssert(receivedError == expected, @"recognizer failures are forwarded unchanged");
}

static void TestCapturePinsUIDAndFailsClosed(void) {
    NSString *missingUID = @"com.openjarvis.tests.missing-device";
    JVOAudioCapture *capture = [[JVOAudioCapture alloc] initWithDeviceUID:missingUID];
    JVOAssert([capture.selectedDeviceUID isEqualToString:missingUID], @"capture retains the selected UID");
    NSError *error = nil;
    BOOL started = [capture startWithBufferHandler:^(__unused AVAudioPCMBuffer *buffer,
                                                     __unused AVAudioTime *time) {}
                                           error:&error];
    JVOAssert(!started, @"capture does not fall back to another microphone");
    JVOAssert([error.domain isEqualToString:JVOAudioCaptureErrorDomain] &&
                  error.code == JVOAudioCaptureErrorDeviceNotFound,
              @"missing pinned device returns a typed failure");
}

static void TestRussianSpeechLocale(void) {
    JVOAppleSpeechEngine *engine = [[JVOAppleSpeechEngine alloc] init];
    NSString *identifier = engine.locale.localeIdentifier;
    JVOAssert([identifier isEqualToString:@"ru-RU"] || [identifier isEqualToString:@"ru_RU"],
              @"Apple speech recognition is fixed to Russian");
    [engine cancel];
}

static void TestRecognitionRotationContract(void) {
    NSTimeInterval rotation = [JVOAppleSpeechEngine rotationIntervalForTesting];
    NSTimeInterval overlap = [JVOAppleSpeechEngine rotationOverlapForTesting];
    JVOAssert(rotation > 0.0 && overlap > 0.0 && rotation + (2.0 * overlap) < 50.0,
              @"every overlapped task is retired before Speech's 50-second boundary");
    JVOAssert([[[JVOAppleSpeechEngine class]
                   mergedTranscriptForTestingWithBase:@"джарвис включи свет"
                                              newText:@"свет пожалуйста"]
                  isEqualToString:@"джарвис включи свет пожалуйста"],
              @"replayed overlap is removed when rotated transcripts are joined");
    JVOAssert([[[JVOAppleSpeechEngine class] mergedTranscriptForTestingWithBase:@""
                                                                        newText:@"новый текст"]
                  isEqualToString:@"новый текст"],
              @"an empty base preserves the new transcript");
    JVOAssert([[[JVOAppleSpeechEngine class] mergedTranscriptForTestingWithBase:@"старый текст"
                                                                        newText:@""]
                  isEqualToString:@"старый текст"],
              @"an empty rotated transcript preserves the base");
    JVOAssert([[[JVOAppleSpeechEngine class] mergedTranscriptForTestingWithBase:@"включи свет"
                                                                        newText:@"включи свет"]
                  isEqualToString:@"включи свет"],
              @"a fully replayed transcript is not duplicated");
}

int main(void) {
    @autoreleasepool {
        TestWakePhraseNormalization();
        TestStablePartialDeduplication();
        TestWakeErrorForwarding();
        TestCapturePinsUIDAndFailsClosed();
        TestRussianSpeechLocale();
        TestRecognitionRotationContract();
    }
    if (JVOFailureCount != 0) {
        NSLog(@"%lu speech test(s) failed", (unsigned long)JVOFailureCount);
        return 1;
    }
    NSLog(@"Speech tests passed");
    return 0;
}
