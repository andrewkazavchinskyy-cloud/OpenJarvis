#import "JVOWakePhraseDetector.h"

#import "JVOAppleSpeechEngine.h"

@interface JVOWakePhraseDetector ()
@property(nonatomic, strong) id<JVOSpeechTranscribing> speechEngine;
@property(nonatomic, copy, nullable) JVOWakeHandler wakeHandler;
@property(nonatomic, copy, nullable) JVOErrorHandler errorHandler;
@property(nonatomic, copy, nullable) NSString *candidatePhrase;
@property(nonatomic) NSUInteger consecutiveCandidateCount;
@property(nonatomic) BOOL deliveredWake;
@property(nonatomic) BOOL running;
@end

@implementation JVOWakePhraseDetector

- (instancetype)init {
    return [self initWithSpeechEngine:[[JVOAppleSpeechEngine alloc] init]];
}

- (instancetype)initWithSpeechEngine:(id<JVOSpeechTranscribing>)speechEngine {
    NSParameterAssert(speechEngine != nil);
    self = [super init];
    if (self) {
        _speechEngine = speechEngine;
    }
    return self;
}

- (void)startWithWakeHandler:(JVOWakeHandler)wakeHandler errorHandler:(JVOErrorHandler)errorHandler {
    NSParameterAssert(wakeHandler != nil);
    NSParameterAssert(errorHandler != nil);
    @synchronized (self) {
        self.wakeHandler = wakeHandler;
        self.errorHandler = errorHandler;
        self.candidatePhrase = nil;
        self.consecutiveCandidateCount = 0;
        self.deliveredWake = NO;
        self.running = YES;
    }

    __weak typeof(self) weakSelf = self;
    [self.speechEngine startWithTranscriptHandler:^(NSString *text, __unused BOOL isFinal) {
        [weakSelf observeTranscript:text];
    } errorHandler:^(NSError *error) {
        [weakSelf forwardError:error];
    }];
}

- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer {
    @synchronized (self) {
        if (!self.running) {
            return;
        }
    }
    [self.speechEngine appendAudioBuffer:buffer];
}

- (void)stop {
    @synchronized (self) {
        self.running = NO;
        self.wakeHandler = nil;
        self.errorHandler = nil;
        self.candidatePhrase = nil;
        self.consecutiveCandidateCount = 0;
        self.deliveredWake = NO;
    }
    [self.speechEngine cancel];
}

- (void)observeTranscript:(NSString *)transcript {
    NSString *normalized = [JVOWakePhraseDetector normalizedTranscript:transcript];
    NSString *phrase = [self wakePhraseAtSuffixOfNormalizedTranscript:normalized];
    __block JVOWakeHandler handler = nil;
    @synchronized (self) {
        if (!self.running || self.deliveredWake) {
            return;
        }
        if (phrase == nil) {
            self.candidatePhrase = nil;
            self.consecutiveCandidateCount = 0;
            return;
        }
        if ([phrase isEqualToString:self.candidatePhrase]) {
            self.consecutiveCandidateCount += 1;
        } else {
            self.candidatePhrase = phrase;
            self.consecutiveCandidateCount = 1;
        }
        if (self.consecutiveCandidateCount >= 2) {
            self.deliveredWake = YES;
            handler = self.wakeHandler;
        }
    }
    if (handler != nil) {
        handler();
    }
}

- (void)forwardError:(NSError *)error {
    JVOErrorHandler handler = nil;
    @synchronized (self) {
        if (!self.running) {
            return;
        }
        self.running = NO;
        handler = self.errorHandler;
        self.wakeHandler = nil;
        self.errorHandler = nil;
    }
    if (handler != nil) {
        handler(error);
    }
}

+ (NSString *)normalizedTranscript:(NSString *)transcript {
    NSString *lowercase = [transcript lowercaseStringWithLocale:[[NSLocale alloc] initWithLocaleIdentifier:@"ru-RU"]];
    NSCharacterSet *alphanumeric = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *normalized = [[NSMutableString alloc] initWithCapacity:lowercase.length];
    __block BOOL needsSpace = NO;
    [lowercase enumerateSubstringsInRange:NSMakeRange(0, lowercase.length)
                                  options:NSStringEnumerationByComposedCharacterSequences
                               usingBlock:^(NSString *substring, __unused NSRange substringRange,
                                            __unused NSRange enclosingRange, __unused BOOL *stop) {
        if ([substring rangeOfCharacterFromSet:alphanumeric].location != NSNotFound) {
            if (needsSpace && normalized.length > 0) {
                [normalized appendString:@" "];
            }
            [normalized appendString:substring];
            needsSpace = NO;
        } else {
            needsSpace = YES;
        }
    }];
    return normalized;
}

+ (BOOL)transcriptHasWakePhraseSuffix:(NSString *)transcript {
    NSString *normalized = [self normalizedTranscript:transcript];
    return [normalized isEqualToString:@"hi jarvis"] ||
           [normalized hasSuffix:@" hi jarvis"] ||
           [normalized isEqualToString:@"хай джарвис"] ||
           [normalized hasSuffix:@" хай джарвис"];
}

- (nullable NSString *)wakePhraseAtSuffixOfNormalizedTranscript:(NSString *)normalized {
    if ([normalized isEqualToString:@"hi jarvis"] || [normalized hasSuffix:@" hi jarvis"]) {
        return @"hi jarvis";
    }
    if ([normalized isEqualToString:@"хай джарвис"] || [normalized hasSuffix:@" хай джарвис"]) {
        return @"хай джарвис";
    }
    return nil;
}

@end
