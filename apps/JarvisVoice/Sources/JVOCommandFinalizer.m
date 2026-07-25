#import "JVOCommandFinalizer.h"

#import <math.h>

@interface JVOCommandFinalizer ()
@property(nonatomic, readwrite) NSTimeInterval silenceInterval;
@property(nonatomic, readwrite, getter=isFinalized) BOOL finalized;
@property(nonatomic, copy, nullable) NSString *latestTranscript;
@property(nonatomic) NSTimeInterval latestTranscriptTime;
@property(nonatomic) BOOL hasTranscriptTime;
@end

static NSRegularExpression *JVOWordExpression(void) {
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:@"[\\p{L}\\p{N}]+"
                                                               options:0
                                                                 error:NULL];
    });
    return expression;
}

static NSLocale *JVOStableLocale(void) {
    static NSLocale *locale;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    });
    return locale;
}

static void JVOExtractWords(NSString *text,
                            NSMutableArray<NSString *> *words,
                            NSMutableArray<NSValue *> *ranges) {
    NSRange fullRange = NSMakeRange(0, text.length);
    [JVOWordExpression() enumerateMatchesInString:text
                                          options:0
                                            range:fullRange
                                       usingBlock:^(NSTextCheckingResult *result, NSMatchingFlags flags, BOOL *stop) {
        (void)flags;
        (void)stop;
        NSRange range = result.range;
        NSString *word = [[text substringWithRange:range] lowercaseStringWithLocale:JVOStableLocale()];
        [words addObject:word];
        [ranges addObject:[NSValue valueWithRange:range]];
    }];
}

static NSUInteger JVOTerminalMarkerWordCount(NSArray<NSString *> *words) {
    NSUInteger count = words.count;
    if (count >= 2 && [words[count - 2] isEqualToString:@"go"] &&
        [words[count - 1] isEqualToString:@"ahead"]) {
        return 2;
    }
    if (count == 0) {
        return 0;
    }

    static NSSet<NSString *> *singleWordMarkers;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        singleWordMarkers = [NSSet setWithArray:@[
            @"готово", @"конец", @"выполняй", @"запускай", @"done", @"execute"
        ]];
    });
    return [singleWordMarkers containsObject:words.lastObject] ? 1 : 0;
}

static BOOL JVOMarkerIsNegated(NSArray<NSString *> *words, NSUInteger markerWordCount) {
    NSUInteger markerStart = words.count - markerWordCount;
    if (markerStart == 0) {
        return NO;
    }

    NSString *previous = words[markerStart - 1];
    static NSSet<NSString *> *directNegators;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        directNegators = [NSSet setWithArray:@[
            @"не", @"not", @"never", @"no", @"cannot", @"dont"
        ]];
    });
    if ([directNegators containsObject:previous]) {
        return YES;
    }

    if (markerStart >= 2) {
        NSString *beforePrevious = words[markerStart - 2];
        BOOL englishNegation = ([beforePrevious isEqualToString:@"do"] && [previous isEqualToString:@"not"]) ||
            ([beforePrevious isEqualToString:@"don"] && [previous isEqualToString:@"t"]) ||
            ([beforePrevious isEqualToString:@"can"] && [previous isEqualToString:@"t"]);
        BOOL russianNegation = [beforePrevious isEqualToString:@"не"] &&
            ([@[@"надо", @"нужно", @"стоит"] containsObject:previous]);
        if (englishNegation || russianNegation) {
            return YES;
        }
    }
    return NO;
}

static BOOL JVOHasExecutableText(NSString *text) {
    return [JVOWordExpression() firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] != nil;
}

@implementation JVOCommandFinalizer

- (instancetype)initWithSilenceInterval:(NSTimeInterval)silenceInterval {
    self = [super init];
    if (self) {
        _silenceInterval = isfinite(silenceInterval) ? MAX(0.0, silenceInterval) : 0.0;
    }
    return self;
}

- (NSString *)updateTranscript:(NSString *)transcript atTime:(NSTimeInterval)time {
    @synchronized(self) {
        if (self.finalized || !isfinite(time)) {
            return nil;
        }

        NSString *normalized = [[transcript precomposedStringWithCanonicalMapping]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!JVOHasExecutableText(normalized)) {
            return nil;
        }
        if ([normalized isEqualToString:self.latestTranscript]) {
            return nil;
        }

        self.latestTranscript = normalized;
        self.latestTranscriptTime = time;
        self.hasTranscriptTime = YES;

        NSMutableArray<NSString *> *words = [NSMutableArray array];
        NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
        JVOExtractWords(normalized, words, ranges);
        NSUInteger markerWordCount = JVOTerminalMarkerWordCount(words);
        if (markerWordCount == 0 || JVOMarkerIsNegated(words, markerWordCount)) {
            return nil;
        }

        NSUInteger markerStartIndex = words.count - markerWordCount;
        NSUInteger markerLocation = ranges[markerStartIndex].rangeValue.location;
        NSString *command = [[normalized substringToIndex:markerLocation]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!JVOHasExecutableText(command)) {
            self.latestTranscript = nil;
            self.latestTranscriptTime = 0.0;
            self.hasTranscriptTime = NO;
            return nil;
        }
        self.finalized = YES;
        return command;
    }
}

- (NSString *)finalizeIfSilentAtTime:(NSTimeInterval)time {
    @synchronized(self) {
        if (self.finalized || !self.hasTranscriptTime || !isfinite(time)) {
            return nil;
        }
        NSTimeInterval elapsed = time - self.latestTranscriptTime;
        if (elapsed < self.silenceInterval) {
            return nil;
        }

        self.finalized = YES;
        return JVOHasExecutableText(self.latestTranscript) ? self.latestTranscript : nil;
    }
}

- (void)reset {
    @synchronized(self) {
        self.finalized = NO;
        self.latestTranscript = nil;
        self.latestTranscriptTime = 0.0;
        self.hasTranscriptTime = NO;
    }
}

@end
