#import "JVOWakePhraseDetector.h"

#import "JVOAppleSpeechEngine.h"
#import <os/log.h>

static os_log_t JVOWakeLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.andrej.jarvisvoice", "wake");
    });
    return log;
}

static NSRegularExpression *JVOWakePhraseExpression(void) {
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *pattern =
            @"(?<![\\p{L}\\p{N}])(?:hi|hey|хай|хэй|хей)[\\s\\p{P}]+"
             "(?:jarvis|джарвис|джервис)(?![\\p{L}\\p{N}])";
        expression = [NSRegularExpression regularExpressionWithPattern:pattern
                                                               options:NSRegularExpressionCaseInsensitive
                                                                 error:NULL];
    });
    return expression;
}

static BOOL JVOTranscriptLoggingEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"JVOLogTranscripts"];
}

@interface JVOWakePhraseDetector ()
@property(nonatomic, strong) id<JVOSpeechTranscribing> speechEngine;
@property(nonatomic, copy, nullable) JVOWakeHandler wakeHandler;
@property(nonatomic, copy, nullable) JVOErrorHandler errorHandler;
@property(nonatomic) NSUInteger consecutiveWakeCandidates;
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
        self.consecutiveWakeCandidates = 0;
        self.deliveredWake = NO;
        self.running = YES;
    }

    __weak typeof(self) weakSelf = self;
    [self.speechEngine startWithTranscriptHandler:^(NSString *text, BOOL isFinal) {
        [weakSelf observeTranscript:text isFinal:isFinal];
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
        self.consecutiveWakeCandidates = 0;
        self.deliveredWake = NO;
    }
    [self.speechEngine cancel];
}


- (void)observeTranscript:(NSString *)transcript isFinal:(BOOL)isFinal {
    if (JVOTranscriptLoggingEnabled()) {
        os_log_info(JVOWakeLog(), "transcript final=%{public}d text=%{public}@",
                    isFinal, transcript);
    }
    NSString *initialCommandText =
        [JVOWakePhraseDetector commandTextAfterWakePhraseInTranscript:transcript];
    if (initialCommandText == nil) {
        @synchronized (self) {
            self.consecutiveWakeCandidates = 0;
        }
        return;
    }

    JVOWakeHandler handler = nil;
    @synchronized (self) {
        if (!self.running || self.deliveredWake) {
            return;
        }
        self.consecutiveWakeCandidates += 1;
        if (!isFinal && self.consecutiveWakeCandidates < 2) {
            return;
        }
        self.deliveredWake = YES;
        handler = self.wakeHandler;
    }
    os_log_info(JVOWakeLog(),
                "detected final=%{public}d trailing_characters=%{public}lu",
                isFinal, (unsigned long)initialCommandText.length);
    if (handler != nil) {
        handler(initialCommandText, isFinal);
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
    NSString *commandText = [self commandTextAfterWakePhraseInTranscript:transcript];
    return commandText != nil && commandText.length == 0;
}

+ (nullable NSString *)commandTextAfterWakePhraseInTranscript:(NSString *)transcript {
    if (transcript.length == 0) {
        return nil;
    }
    NSRange fullRange = NSMakeRange(0, transcript.length);
    NSArray<NSTextCheckingResult *> *matches =
        [JVOWakePhraseExpression() matchesInString:transcript options:0 range:fullRange];
    NSTextCheckingResult *match = matches.lastObject;
    if (match == nil) {
        return nil;
    }
    NSUInteger commandStart = NSMaxRange(match.range);
    if (commandStart >= transcript.length) {
        return @"";
    }
    NSMutableCharacterSet *separators =
        [NSCharacterSet.whitespaceAndNewlineCharacterSet mutableCopy];
    [separators formUnionWithCharacterSet:NSCharacterSet.punctuationCharacterSet];
    NSRange remainingRange = NSMakeRange(commandStart, transcript.length - commandStart);
    NSRange firstCommandCharacter =
        [transcript rangeOfCharacterFromSet:separators.invertedSet
                                   options:0
                                     range:remainingRange];
    return firstCommandCharacter.location == NSNotFound
        ? @""
        : [transcript substringFromIndex:firstCommandCharacter.location];
}

@end
