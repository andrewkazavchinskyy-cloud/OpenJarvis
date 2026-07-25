#import "JVOTextSpeaker.h"

#import <AppKit/AppKit.h>

NSString *const JVORussianVoiceDefaultsKey = @"JVORussianVoiceIdentifier";
NSString *const JVOEnglishVoiceDefaultsKey = @"JVOEnglishVoiceIdentifier";
static const NSUInteger JVOMaximumSpokenCharacters = 4000;

@interface JVOSpeechOutputItem : NSObject
@property(nonatomic, copy) NSString *text;
@property(nonatomic, copy, nullable) JVOSpeechOutputCompletion completion;
@end
@implementation JVOSpeechOutputItem
@end

@interface JVOTextSpeaker () <NSSpeechSynthesizerDelegate>
@property(nonatomic, strong) NSMutableArray<JVOSpeechOutputItem *> *pendingItems;
@property(nonatomic, strong, nullable) JVOSpeechOutputItem *activeItem;
@property(nonatomic, strong, nullable) NSSpeechSynthesizer *synthesizer;
@end

@implementation JVOTextSpeaker

- (instancetype)init {
    self = [super init];
    if (self) {
        _pendingItems = [NSMutableArray array];
    }
    return self;
}

- (BOOL)isSpeaking {
    return self.activeItem != nil || self.pendingItems.count > 0;
}

- (void)speakText:(NSString *)text completion:(JVOSpeechOutputCompletion)completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *trimmed = [text stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (trimmed.length == 0) {
            if (completion != nil) {
                completion(NO);
            }
            return;
        }
        if (trimmed.length > JVOMaximumSpokenCharacters) {
            trimmed = [trimmed substringToIndex:JVOMaximumSpokenCharacters];
        }
        JVOSpeechOutputItem *item = [[JVOSpeechOutputItem alloc] init];
        item.text = trimmed;
        item.completion = completion;
        [self.pendingItems addObject:item];
        [self startNextItemIfNeeded];
    });
}

- (void)stop {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSArray<JVOSpeechOutputItem *> *items = [self.pendingItems copy];
        [self.pendingItems removeAllObjects];
        JVOSpeechOutputItem *activeItem = self.activeItem;
        self.activeItem = nil;
        self.synthesizer.delegate = nil;
        [self.synthesizer stopSpeaking];
        self.synthesizer = nil;
        if (activeItem.completion != nil) {
            activeItem.completion(NO);
        }
        for (JVOSpeechOutputItem *item in items) {
            if (item.completion != nil) {
                item.completion(NO);
            }
        }
    });
}

- (void)startNextItemIfNeeded {
    if (self.activeItem != nil || self.pendingItems.count == 0) {
        return;
    }
    JVOSpeechOutputItem *item = self.pendingItems.firstObject;
    [self.pendingItems removeObjectAtIndex:0];
    self.activeItem = item;
    NSSpeechSynthesizer *synthesizer = [[NSSpeechSynthesizer alloc]
        initWithVoice:[self voiceIdentifierForText:item.text]];
    if (synthesizer == nil) {
        synthesizer = [[NSSpeechSynthesizer alloc] init];
    }
    self.synthesizer = synthesizer;
    synthesizer.delegate = self;
    if (![synthesizer startSpeakingString:item.text]) {
        [self completeActiveItem:NO];
    }
}

- (NSString *)voiceIdentifierForText:(NSString *)text {
    NSRange cyrillic = [text rangeOfString:@"[\\p{Cyrillic}]"
                                  options:NSRegularExpressionSearch];
    BOOL russian = cyrillic.location != NSNotFound;
    NSString *defaultsKey = russian ? JVORussianVoiceDefaultsKey : JVOEnglishVoiceDefaultsKey;
    NSString *configured = [NSUserDefaults.standardUserDefaults stringForKey:defaultsKey];
    if (configured.length > 0 && [NSSpeechSynthesizer.availableVoices containsObject:configured]) {
        return configured;
    }
    NSString *languagePrefix = russian ? @"ru" : @"en";
    for (NSString *voice in NSSpeechSynthesizer.availableVoices) {
        NSDictionary<NSVoiceAttributeKey, id> *attributes =
            [NSSpeechSynthesizer attributesForVoice:voice];
        NSString *localeIdentifier = attributes[NSVoiceLocaleIdentifier];
        if ([localeIdentifier.lowercaseString hasPrefix:languagePrefix]) {
            return voice;
        }
    }
    return nil;
}

- (void)speechSynthesizer:(NSSpeechSynthesizer *)sender
        didFinishSpeaking:(BOOL)finishedSpeaking {
    if (sender != self.synthesizer) {
        return;
    }
    [self completeActiveItem:finishedSpeaking];
}

- (void)completeActiveItem:(BOOL)finished {
    JVOSpeechOutputItem *item = self.activeItem;
    self.activeItem = nil;
    self.synthesizer.delegate = nil;
    self.synthesizer = nil;
    if (item.completion != nil) {
        item.completion(finished);
    }
    [self startNextItemIfNeeded];
}

@end
