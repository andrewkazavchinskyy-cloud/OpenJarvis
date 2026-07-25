#import "JVOModelRouter.h"
#import "JVOCommandClassifier.h"

NSString *const JVOQuestionProviderDefaultsKey = @"JVOQuestionProvider";
NSString *const JVOOpenRouterModelDefaultsKey = @"JVOOpenRouterModel";
NSString *const JVOOpenRouterAutomaticModel = @"openrouter/auto";

@interface JVOModelRoute ()
- (instancetype)initWithProvider:(NSString *)provider
                           model:(NSString *)model
                 reasoningEffort:(NSString *)reasoningEffort;
@end

@implementation JVOModelRoute

- (instancetype)initWithProvider:(NSString *)provider
                           model:(NSString *)model
                 reasoningEffort:(NSString *)reasoningEffort {
    self = [super init];
    if (self) {
        _provider = [provider copy];
        _model = [model copy];
        _reasoningEffort = [reasoningEffort copy];
    }
    return self;
}

@end

static NSRegularExpression *JVORoutingWordExpression(void) {
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:@"[\\p{L}\\p{N}]+"
                                                               options:0
                                                                 error:NULL];
    });
    return expression;
}

static NSLocale *JVORoutingLocale(void) {
    static NSLocale *locale;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    });
    return locale;
}

static NSArray<NSString *> *JVORoutingWords(NSString *command) {
    NSString *normalized = [[command precomposedStringWithCanonicalMapping]
        lowercaseStringWithLocale:JVORoutingLocale()];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    [JVORoutingWordExpression() enumerateMatchesInString:normalized
                                                options:0
                                                  range:NSMakeRange(0, normalized.length)
                                             usingBlock:^(NSTextCheckingResult *result, NSMatchingFlags flags, BOOL *stop) {
        (void)flags;
        (void)stop;
        [words addObject:[normalized substringWithRange:result.range]];
    }];
    return words;
}

static BOOL JVOContainsAnyWord(NSArray<NSString *> *words, NSSet<NSString *> *candidates) {
    for (NSString *word in words) {
        if ([candidates containsObject:word]) {
            return YES;
        }
    }
    return NO;
}

static BOOL JVOContainsSequence(NSArray<NSString *> *words, NSArray<NSString *> *sequence) {
    if (sequence.count == 0 || sequence.count > words.count) {
        return NO;
    }
    for (NSUInteger start = 0; start + sequence.count <= words.count; start++) {
        BOOL matches = YES;
        for (NSUInteger offset = 0; offset < sequence.count; offset++) {
            if (![words[start + offset] isEqualToString:sequence[offset]]) {
                matches = NO;
                break;
            }
        }
        if (matches) {
            return YES;
        }
    }
    return NO;
}

static BOOL JVOHasExplicitPlanningOrResearch(NSArray<NSString *> *words) {
    static NSSet<NSString *> *keywords;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keywords = [NSSet setWithArray:@[
            @"plan", @"planning", @"roadmap", @"research", @"investigate", @"investigation",
            @"sources", @"survey", @"план", @"спланируй", @"планирование", @"исследуй",
            @"исследование", @"изучи", @"источники", @"проанализируй"
        ]];
    });
    return JVOContainsAnyWord(words, keywords);
}

static BOOL JVOHasExplicitMultipleParts(NSString *command, NSArray<NSString *> *words) {
    static NSSet<NSString *> *sequenceWords;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sequenceWords = [NSSet setWithArray:@[
            @"then", @"afterwards", @"затем", @"потом", @"сначала"
        ]];
    });
    if (JVOContainsAnyWord(words, sequenceWords) ||
        JVOContainsSequence(words, @[@"after", @"that"]) ||
        JVOContainsSequence(words, @[@"после", @"этого"]) ||
        JVOContainsSequence(words, @[@"step", @"by", @"step"]) ||
        JVOContainsSequence(words, @[@"по", @"пунктам"])) {
        return YES;
    }

    __block NSUInteger structuredLineCount = 0;
    [command enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
        (void)stop;
        NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (trimmed.length == 0) {
            return;
        }
        unichar first = [trimmed characterAtIndex:0];
        BOOL bullet = first == '-' || first == '*' || first == 0x2022;
        BOOL numbered = [[NSCharacterSet decimalDigitCharacterSet] characterIsMember:first] &&
            [trimmed rangeOfString:@"."].location != NSNotFound;
        if (bullet || numbered) {
            structuredLineCount++;
        }
    }];
    return structuredLineCount >= 2;
}

static BOOL JVOIsShortUIOrMediaTask(NSArray<NSString *> *words) {
    static const NSUInteger maximumLowLatencyWordCount = 16;
    if (words.count == 0 || words.count > maximumLowLatencyWordCount) {
        return NO;
    }

    static NSSet<NSString *> *UIActions;
    static NSSet<NSString *> *mediaActions;
    static NSSet<NSString *> *targets;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIActions = [NSSet setWithArray:@[
            @"open", @"launch", @"close", @"click", @"select", @"switch", @"show", @"hide",
            @"открой", @"запусти", @"закрой", @"нажми", @"выбери", @"переключи", @"покажи", @"скрой"
        ]];
        mediaActions = [NSSet setWithArray:@[
            @"play", @"pause", @"resume", @"mute", @"unmute", @"volume", @"next", @"previous",
            @"включи", @"поставь", @"приостанови", @"продолжи", @"выключи", @"звук", @"громче", @"тише",
            @"следующий", @"предыдущий"
        ]];
        targets = [NSSet setWithArray:@[
            @"app", @"application", @"window", @"tab", @"button", @"browser", @"safari", @"chrome",
            @"spotify", @"music", @"song", @"album", @"video", @"game", @"geforce", @"now",
            @"приложение", @"окно", @"вкладку", @"кнопку", @"браузер", @"музыку", @"песню", @"альбом", @"видео", @"игру"
        ]];
    });

    if (JVOContainsAnyWord(words, mediaActions)) {
        return YES;
    }
    return JVOContainsAnyWord(words, UIActions) && JVOContainsAnyWord(words, targets);
}

static JVOModelRoute *JVORoute(NSString *provider, NSString *model, NSString *effort) {
    return [[JVOModelRoute alloc] initWithProvider:provider
                                            model:model
                                  reasoningEffort:effort];
}

static JVOModelRoute *JVOQuestionRoute(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *provider = [defaults stringForKey:JVOQuestionProviderDefaultsKey];
    if ([provider isEqualToString:JVOProviderAutomatic]) {
        return JVORoute(JVOProviderAutomatic, @"grok-4.5", @"low");
    }
    if ([provider isEqualToString:JVOProviderXAI]) {
        return JVORoute(JVOProviderXAI, @"grok-4.5", @"low");
    }
    if ([provider isEqualToString:JVOProviderGemini]) {
        return JVORoute(JVOProviderGemini, @"gemini-3.6-flash", @"low");
    }
    if ([provider isEqualToString:JVOProviderOpenRouter]) {
        NSString *model = [[defaults stringForKey:JVOOpenRouterModelDefaultsKey]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        return JVORoute(JVOProviderOpenRouter,
                        model.length > 0 ? model : JVOOpenRouterAutomaticModel, @"low");
    }
    return JVORoute(JVOProviderCodex, @"gpt-5.6-luna", @"low");
}

@implementation JVOModelRouter

+ (JVOModelRoute *)routeForCommand:(NSString *)command {
    NSArray<NSString *> *words = JVORoutingWords(command);
    if (JVOHasExplicitPlanningOrResearch(words) || JVOHasExplicitMultipleParts(command, words)) {
        return JVORoute(JVOProviderCodex, @"gpt-5.6-sol", @"max");
    }
    if ([JVOCommandClassifier classificationForCommand:command].kind ==
        JVOCommandKindQuestion) {
        return JVOQuestionRoute();
    }
    if (JVOIsShortUIOrMediaTask(words)) {
        return JVORoute(JVOProviderCodex, @"gpt-5.6-luna", @"low");
    }
    return JVORoute(JVOProviderCodex, @"gpt-5.6-sol", @"high");
}

@end
