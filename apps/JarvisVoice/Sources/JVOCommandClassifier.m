#import "JVOCommandClassifier.h"

@implementation JVOCommandClassification

- (instancetype)initWithKind:(JVOCommandKind)kind risk:(JVOCommandRisk)risk {
    self = [super init];
    if (self) {
        _kind = kind;
        _risk = risk;
    }
    return self;
}

@end

static NSArray<NSString *> *JVOClassifierWords(NSString *command) {
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:@"[\\p{L}\\p{N}]+"
                                                               options:0
                                                                 error:NULL];
    });
    NSString *normalized = [[command precomposedStringWithCanonicalMapping]
        lowercaseStringWithLocale:[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"]];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    [expression enumerateMatchesInString:normalized
                                 options:0
                                   range:NSMakeRange(0, normalized.length)
                              usingBlock:^(NSTextCheckingResult *result,
                                           NSMatchingFlags flags, BOOL *stop) {
        (void)flags;
        (void)stop;
        [words addObject:[normalized substringWithRange:result.range]];
    }];
    return words;
}

static BOOL JVOContainsAnyClassifierWord(NSArray<NSString *> *words,
                                         NSSet<NSString *> *candidates) {
    for (NSString *word in words) {
        if ([candidates containsObject:word]) {
            return YES;
        }
    }
    return NO;
}

static BOOL JVOContainsAnyClassifierPrefix(NSArray<NSString *> *words,
                                           NSArray<NSString *> *prefixes) {
    for (NSString *word in words) {
        for (NSString *prefix in prefixes) {
            if ([word hasPrefix:prefix]) {
                return YES;
            }
        }
    }
    return NO;
}

@implementation JVOCommandClassifier

+ (JVOCommandClassification *)classificationForCommand:(NSString *)command {
    NSArray<NSString *> *words = JVOClassifierWords(command);
    static NSSet<NSString *> *questionOpeners;
    static NSSet<NSString *> *sensitiveWords;
    static NSArray<NSString *> *sensitivePrefixes;
    static NSSet<NSString *> *systemTargets;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        questionOpeners = [NSSet setWithArray:@[
            @"what", @"who", @"where", @"when", @"why", @"how", @"which",
            @"is", @"are", @"can", @"could", @"would", @"tell", @"explain",
            @"что", @"кто", @"где", @"когда", @"почему", @"зачем", @"как",
            @"какой", @"какая", @"какие", @"сколько", @"можешь", @"расскажи",
            @"объясни", @"ответь", @"узнай"
        ]];
        sensitiveWords = [NSSet setWithArray:@[
            @"buy", @"purchase", @"pay", @"payment", @"transfer", @"wire",
            @"send", @"email", @"message", @"publish", @"post", @"upload",
            @"password", @"credential", @"credentials", @"token", @"keychain",
            @"delete", @"erase", @"wipe", @"format", @"install", @"uninstall", @"shutdown",
            @"restart", @"sudo", @"permission", @"permissions", @"bank",
            @"платёж", @"пароль", @"токен", @"ключи", @"разрешение", @"банк"
        ]];
        sensitivePrefixes = @[
            @"куп", @"оплат", @"перевод", @"перевед", @"перевест", @"отправ",
            @"напиш", @"публик", @"загруз", @"парол", @"токен", @"удал", @"стер",
            @"сотр", @"очист", @"формат", @"установ", @"перезагруз"
        ];
        systemTargets = [NSSet setWithArray:@[
            @"mac", @"mini", @"computer", @"system", @"компьютер", @"мак", @"система"
        ]];
    });

    NSString *trimmed = [command stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *firstWord = words.firstObject;
    BOOL question = [trimmed hasSuffix:@"?"] ||
        (firstWord != nil && [questionOpeners containsObject:firstWord]);
    BOOL sensitive = JVOContainsAnyClassifierWord(words, sensitiveWords) ||
        JVOContainsAnyClassifierPrefix(words, sensitivePrefixes);
    BOOL systemPowerAction = JVOContainsAnyClassifierPrefix(words, @[@"выключ"]) &&
        JVOContainsAnyClassifierWord(words, systemTargets);
    sensitive = sensitive || systemPowerAction;
    return [[JVOCommandClassification alloc]
        initWithKind:question ? JVOCommandKindQuestion : JVOCommandKindAction
                 risk:sensitive ? JVOCommandRiskConfirmationRequired : JVOCommandRiskRoutine];
}

@end
