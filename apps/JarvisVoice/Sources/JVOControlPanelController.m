#import "JVOControlPanelController.h"

#import "JVOAppDelegate.h"
#import "JVOAudioDeviceMonitor.h"
#import "JVOCloudCredentialStore.h"
#import "JVOConversationStore.h"
#import "JVOModelRouter.h"
#import "JVOOpenRouterClient.h"
#import "JVOTextSpeaker.h"
#import "JVOVoiceCoordinator.h"


@interface JVOControlPanelController () <NSComboBoxDelegate, NSWindowDelegate>
@property(nonatomic, weak) JVOAppDelegate *appDelegate;
@property(nonatomic, weak) JVOVoiceCoordinator *coordinator;
@property(nonatomic, strong) JVOConversationStore *conversationStore;
@property(nonatomic, strong) NSTextView *requestsTextView;
@property(nonatomic, strong) NSTextView *chatsTextView;
@property(nonatomic, strong) NSTextView *diagnosticsTextView;
@property(nonatomic, strong) NSPopUpButton *questionProviderPopup;
@property(nonatomic, strong) NSComboBox *openRouterModelCombo;
@property(nonatomic, strong) NSButton *refreshModelsButton;
@property(nonatomic, strong) NSTextField *modelCatalogStatusLabel;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSSecureTextField *> *credentialFields;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSTextField *> *credentialStatusLabels;
@property(nonatomic, strong) NSButton *historyCheckbox;
@property(nonatomic, strong) NSButton *speakAnswersCheckbox;
@property(nonatomic, strong) NSButton *notificationContentCheckbox;
@property(nonatomic, strong) NSPopUpButton *microphonePopup;
@property(nonatomic, strong) NSPopUpButton *russianVoicePopup;
@property(nonatomic, strong) NSPopUpButton *englishVoicePopup;
@property(nonatomic, strong, nullable) NSTimer *refreshTimer;
@end

@implementation JVOControlPanelController

- (instancetype)initWithAppDelegate:(JVOAppDelegate *)appDelegate
                        coordinator:(JVOVoiceCoordinator *)coordinator
                  conversationStore:(JVOConversationStore *)conversationStore {
    NSParameterAssert(appDelegate != nil);
    NSParameterAssert(coordinator != nil);
    NSParameterAssert(conversationStore != nil);
    NSRect frame = NSMakeRect(0, 0, 860, 600);
    NSWindow *window = [[NSWindow alloc]
        initWithContentRect:frame
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                            NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self = [super initWithWindow:window];
    if (self) {
        _appDelegate = appDelegate;
        _coordinator = coordinator;
        _conversationStore = conversationStore;
        window.title = @"Jarvis Voice";
        window.minSize = NSMakeSize(720, 480);
        window.delegate = self;
        [window center];
        [self buildInterface];
        [NSNotificationCenter.defaultCenter addObserver:self
                                                selector:@selector(historyDidChange:)
                                                    name:JVOConversationStoreDidChangeNotification
                                                  object:conversationStore];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self.refreshTimer invalidate];
}

- (void)showPanel {
    [self refreshAll];
    [self showWindow:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeKeyAndOrderFront:nil];
    [self.refreshTimer invalidate];
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                         target:self
                                                       selector:@selector(refreshTimerFired:)
                                                       userInfo:nil
                                                        repeats:YES];
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
}

- (void)buildInterface {
    NSTabView *tabs = [[NSTabView alloc] initWithFrame:self.window.contentView.bounds];
    tabs.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    tabs.tabViewType = NSTopTabsBezelBorder;
    [self.window.contentView addSubview:tabs];

    self.requestsTextView = [self textView];
    [tabs addTabViewItem:[self tabWithLabel:@"Requests" view:[self scrollViewForTextView:self.requestsTextView]]];
    self.chatsTextView = [self textView];
    [tabs addTabViewItem:[self tabWithLabel:@"Chats" view:[self scrollViewForTextView:self.chatsTextView]]];
    [tabs addTabViewItem:[self tabWithLabel:@"Models" view:[self modelsView]]];
    [tabs addTabViewItem:[self tabWithLabel:@"Settings" view:[self settingsView]]];
    self.diagnosticsTextView = [self textView];
    self.diagnosticsTextView.font = [NSFont monospacedSystemFontOfSize:12
                                                              weight:NSFontWeightRegular];
    [tabs addTabViewItem:[self tabWithLabel:@"Diagnostics"
                                       view:[self scrollViewForTextView:self.diagnosticsTextView]]];
}

- (NSTabViewItem *)tabWithLabel:(NSString *)label view:(NSView *)view {
    NSTabViewItem *item = [[NSTabViewItem alloc] initWithIdentifier:label];
    item.label = label;
    item.view = view;
    return item;
}

- (NSTextView *)textView {
    NSTextView *textView = [[NSTextView alloc] initWithFrame:NSZeroRect];
    textView.editable = NO;
    textView.selectable = YES;
    textView.richText = NO;
    textView.font = [NSFont systemFontOfSize:13];
    textView.textContainerInset = NSMakeSize(14, 14);
    return textView;
}

- (NSScrollView *)scrollViewForTextView:(NSTextView *)textView {
    NSScrollView *scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scrollView.hasVerticalScroller = YES;
    scrollView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    scrollView.documentView = textView;
    return scrollView;
}

- (NSView *)settingsView {
    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 820, 520)];
    CGFloat top = 470;
    NSTextField *heading = [self label:@"Voice assistant" frame:NSMakeRect(30, top, 520, 26)];
    heading.font = [NSFont systemFontOfSize:18 weight:NSFontWeightSemibold];
    [view addSubview:heading];

    self.historyCheckbox = [self checkbox:@"Save bounded local request and answer history"
                                        y:top - 44 action:@selector(settingChanged:)];
    self.speakAnswersCheckbox = [self checkbox:@"Speak complete answers to questions"
                                             y:top - 78 action:@selector(settingChanged:)];
    self.notificationContentCheckbox = [self checkbox:@"Show answer content in notifications"
                                                    y:top - 112 action:@selector(settingChanged:)];
    for (NSButton *checkbox in @[
             self.historyCheckbox, self.speakAnswersCheckbox,
             self.notificationContentCheckbox]) {
        [view addSubview:checkbox];
    }

    [view addSubview:[self label:@"Microphone" frame:NSMakeRect(30, top - 168, 150, 24)]];
    self.microphonePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(190, top - 172, 420, 28)];
    self.microphonePopup.target = self;
    self.microphonePopup.action = @selector(microphoneChanged:);
    [view addSubview:self.microphonePopup];

    [view addSubview:[self label:@"Russian voice" frame:NSMakeRect(30, top - 212, 150, 24)]];
    self.russianVoicePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(190, top - 216, 420, 28)];
    self.russianVoicePopup.target = self;
    self.russianVoicePopup.action = @selector(voiceChanged:);
    [view addSubview:self.russianVoicePopup];

    [view addSubview:[self label:@"English voice" frame:NSMakeRect(30, top - 256, 150, 24)]];
    self.englishVoicePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(190, top - 260, 420, 28)];
    self.englishVoicePopup.target = self;
    self.englishVoicePopup.action = @selector(voiceChanged:);
    [view addSubview:self.englishVoicePopup];

    NSTextField *routing = [self label:
        @"Question provider and cloud API keys are configured in Models. "
         "Actions continue to use contained Codex routing."
                              frame:NSMakeRect(30, top - 316, 720, 42)];
    routing.maximumNumberOfLines = 2;
    routing.textColor = NSColor.secondaryLabelColor;
    [view addSubview:routing];

    NSButton *clearButton = [[NSButton alloc] initWithFrame:NSMakeRect(30, 46, 150, 32)];
    clearButton.title = @"Clear History…";
    clearButton.bezelStyle = NSBezelStyleRounded;
    clearButton.target = self;
    clearButton.action = @selector(clearHistory:);
    [view addSubview:clearButton];
    return view;
}

- (NSView *)modelsView {
    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 820, 520)];
    self.credentialFields = [NSMutableDictionary dictionary];
    self.credentialStatusLabels = [NSMutableDictionary dictionary];

    NSTextField *heading = [self label:@"Question model" frame:NSMakeRect(30, 470, 520, 26)];
    heading.font = [NSFont systemFontOfSize:18 weight:NSFontWeightSemibold];
    [view addSubview:heading];

    [view addSubview:[self label:@"Provider" frame:NSMakeRect(30, 420, 140, 24)]];
    self.questionProviderPopup = [[NSPopUpButton alloc]
        initWithFrame:NSMakeRect(190, 416, 480, 30)];
    for (NSArray<NSString *> *option in @[
             @[@"Codex only (no cloud)", JVOProviderCodex],
             @[@"Grok 4.5", JVOProviderXAI],
             @[@"Gemini 3.6 Flash", JVOProviderGemini],
             @[@"OpenRouter model", JVOProviderOpenRouter],
             @[@"Automatic: Grok → Gemini → Codex", JVOProviderAutomatic],
         ]) {
        [self.questionProviderPopup addItemWithTitle:option[0]];
        self.questionProviderPopup.lastItem.representedObject = option[1];
    }
    self.questionProviderPopup.target = self;
    self.questionProviderPopup.action = @selector(questionProviderChanged:);
    [view addSubview:self.questionProviderPopup];

    [view addSubview:[self label:@"OpenRouter model" frame:NSMakeRect(30, 370, 150, 24)]];
    self.openRouterModelCombo = [[NSComboBox alloc]
        initWithFrame:NSMakeRect(190, 366, 480, 30)];
    self.openRouterModelCombo.editable = YES;
    self.openRouterModelCombo.completes = YES;
    self.openRouterModelCombo.delegate = self;
    self.openRouterModelCombo.target = self;
    self.openRouterModelCombo.action = @selector(openRouterModelChanged:);
    self.openRouterModelCombo.placeholderString =
        @"Model ID, for example anthropic/claude-opus-5";
    [view addSubview:self.openRouterModelCombo];

    self.refreshModelsButton = [[NSButton alloc] initWithFrame:NSMakeRect(680, 365, 105, 32)];
    self.refreshModelsButton.title = @"Refresh List";
    self.refreshModelsButton.bezelStyle = NSBezelStyleRounded;
    self.refreshModelsButton.target = self;
    self.refreshModelsButton.action = @selector(refreshOpenRouterModels:);
    [view addSubview:self.refreshModelsButton];
    self.modelCatalogStatusLabel = [self label:@"Type any model ID or refresh the live catalog."
                                        frame:NSMakeRect(190, 338, 595, 22)];
    self.modelCatalogStatusLabel.textColor = NSColor.secondaryLabelColor;
    [view addSubview:self.modelCatalogStatusLabel];

    NSTextField *behavior = [self label:
        @"Explicit provider choices do not silently fall back, so speed and accuracy tests stay honest. "
         "Automatic mode may fall back; Codex only keeps questions off cloud APIs."
                                  frame:NSMakeRect(30, 292, 755, 42)];
    behavior.maximumNumberOfLines = 2;
    behavior.textColor = NSColor.secondaryLabelColor;
    [view addSubview:behavior];

    NSTextField *keysHeading = [self label:@"API keys · stored in macOS Keychain"
                                    frame:NSMakeRect(30, 250, 520, 26)];
    keysHeading.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    [view addSubview:keysHeading];
    [self addCredentialRowToView:view label:@"Grok / xAI" y:202
                         account:JVOCredentialAccountXAI];
    [self addCredentialRowToView:view label:@"Gemini" y:142
                         account:JVOCredentialAccountGemini];
    [self addCredentialRowToView:view label:@"OpenRouter" y:82
                         account:JVOCredentialAccountOpenRouter];

    NSTextField *privacy = [self label:
        @"Saved keys are never displayed, stored in defaults, conversation history, notifications, or diagnostics."
                                  frame:NSMakeRect(30, 34, 755, 24)];
    privacy.textColor = NSColor.secondaryLabelColor;
    [view addSubview:privacy];
    return view;
}

- (void)addCredentialRowToView:(NSView *)view
                         label:(NSString *)label
                             y:(CGFloat)y
                       account:(NSString *)account {
    [view addSubview:[self label:label frame:NSMakeRect(30, y + 4, 95, 24)]];
    NSSecureTextField *field = [[NSSecureTextField alloc]
        initWithFrame:NSMakeRect(130, y, 310, 30)];
    field.identifier = account;
    field.placeholderString = @"Paste key to save or replace";
    self.credentialFields[account] = field;
    [view addSubview:field];

    NSButton *saveButton = [[NSButton alloc] initWithFrame:NSMakeRect(450, y - 1, 75, 32)];
    saveButton.title = @"Save";
    saveButton.identifier = account;
    saveButton.bezelStyle = NSBezelStyleRounded;
    saveButton.target = self;
    saveButton.action = @selector(saveCredential:);
    [view addSubview:saveButton];

    NSButton *removeButton = [[NSButton alloc] initWithFrame:NSMakeRect(535, y - 1, 85, 32)];
    removeButton.title = @"Remove";
    removeButton.identifier = account;
    removeButton.bezelStyle = NSBezelStyleRounded;
    removeButton.target = self;
    removeButton.action = @selector(removeCredential:);
    [view addSubview:removeButton];

    NSTextField *status = [self label:@"" frame:NSMakeRect(630, y + 4, 155, 24)];
    status.alignment = NSTextAlignmentRight;
    status.textColor = NSColor.secondaryLabelColor;
    self.credentialStatusLabels[account] = status;
    [view addSubview:status];
}

- (NSButton *)checkbox:(NSString *)title y:(CGFloat)y action:(SEL)action {
    NSButton *button = [[NSButton alloc] initWithFrame:NSMakeRect(30, y, 620, 26)];
    button.title = title;
    button.buttonType = NSButtonTypeSwitch;
    button.target = self;
    button.action = action;
    return button;
}

- (NSTextField *)label:(NSString *)text frame:(NSRect)frame {
    NSTextField *label = [[NSTextField alloc] initWithFrame:frame];
    label.stringValue = text;
    label.editable = NO;
    label.selectable = NO;
    label.bezeled = NO;
    label.drawsBackground = NO;
    return label;
}

- (void)refreshTimerFired:(NSTimer *)timer {
    (void)timer;
    [self refreshDiagnostics];
}

- (void)historyDidChange:(NSNotification *)notification {
    (void)notification;
    [self refreshHistoryViews];
    [self refreshDiagnostics];
}

- (void)refreshAll {
    [self refreshHistoryViews];
    [self refreshSettings];
    [self refreshDiagnostics];
}

- (void)refreshHistoryViews {
    NSArray<NSDictionary<NSString *, id> *> *records = self.conversationStore.recentRecords;
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateStyle = NSDateFormatterMediumStyle;
    formatter.timeStyle = NSDateFormatterMediumStyle;
    NSMutableString *requests = [NSMutableString string];
    NSMutableString *chats = [NSMutableString string];
    for (NSDictionary *record in records) {
        NSDate *createdAt = record[@"createdAt"] ?: NSDate.date;
        NSDate *updatedAt = record[@"updatedAt"] ?: createdAt;
        NSTimeInterval duration = MAX(0.0, [updatedAt timeIntervalSinceDate:createdAt]);
        NSString *date = [formatter stringFromDate:createdAt];
        NSString *state = [self titleForState:[record[@"state"] integerValue]];
        NSString *provider = record[@"provider"] ?: JVOProviderCodex;
        NSString *model = record[@"model"] ?: @"—";
        [requests appendFormat:@"%@  ·  %@  ·  %@ / %@  ·  %.2fs\n%@\n",
            date, state, provider, model, duration, record[@"command"] ?: @""];
        NSString *answer = record[@"answer"];
        if (answer.length > 0) {
            [requests appendFormat:@"Result: %@\n", answer];
        }
        [requests appendString:@"\n"];
        if ([record[@"kind"] isEqualToString:@"question"]) {
            [chats appendFormat:@"You · %@\n%@\n\nJarvis · %@ / %@ · %.2fs\n%@\n\n",
                date, record[@"command"] ?: @"", provider, model, duration,
                answer ?: @"Waiting for an answer…"];
        }
    }
    self.requestsTextView.string = requests.length > 0 ? requests : @"No saved requests yet.";
    self.chatsTextView.string = chats.length > 0 ? chats : @"No saved question threads yet.";
}

- (void)refreshSettings {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    self.historyCheckbox.state = [defaults boolForKey:JVOConversationHistoryEnabledDefaultsKey]
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.speakAnswersCheckbox.state = [defaults boolForKey:JVOSpeakResponseContentDefaultsKey]
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.notificationContentCheckbox.state = [defaults boolForKey:JVOShowNotificationContentDefaultsKey]
        ? NSControlStateValueOn : NSControlStateValueOff;
    [self refreshModelSettings];
    [self refreshMicrophonePopup];
    [self populateVoicePopup:self.russianVoicePopup languagePrefix:@"ru"
                 defaultsKey:JVORussianVoiceDefaultsKey];
    [self populateVoicePopup:self.englishVoicePopup languagePrefix:@"en"
                 defaultsKey:JVOEnglishVoiceDefaultsKey];
}

- (void)refreshModelSettings {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *selectedProvider = [defaults stringForKey:JVOQuestionProviderDefaultsKey]
        ?: JVOProviderCodex;
    for (NSMenuItem *item in self.questionProviderPopup.itemArray) {
        if ([item.representedObject isEqual:selectedProvider]) {
            [self.questionProviderPopup selectItem:item];
            break;
        }
    }
    NSString *model = [defaults stringForKey:JVOOpenRouterModelDefaultsKey]
        ?: JVOOpenRouterAutomaticModel;
    if (self.openRouterModelCombo.currentEditor == nil) {
        self.openRouterModelCombo.stringValue = model;
    }
    for (NSString *account in @[
             JVOCredentialAccountXAI,
             JVOCredentialAccountGemini,
             JVOCredentialAccountOpenRouter,
         ]) {
        JVOCloudCredentialSource source =
            [JVOCloudCredentialStore sourceForAccount:account];
        NSString *status = @"Not configured";
        NSString *placeholder = @"Paste key to save or replace";
        switch (source) {
            case JVOCloudCredentialSourceEnvironment:
                status = @"Environment active";
                placeholder = @"Environment variable is active";
                break;
            case JVOCloudCredentialSourceKeychain:
                status = @"Saved";
                placeholder = @"Saved in Keychain · paste to replace";
                break;
            case JVOCloudCredentialSourceLegacyKeychain:
                status = @"Legacy key";
                placeholder = @"Saved in legacy Keychain service";
                break;
            case JVOCloudCredentialSourceNone:
                break;
        }
        self.credentialStatusLabels[account].stringValue = status;
        self.credentialFields[account].placeholderString = placeholder;
    }
}

- (void)refreshMicrophonePopup {
    [self.microphonePopup removeAllItems];
    [self.microphonePopup addItemWithTitle:@"Automatic (all physical inputs)"];
    self.microphonePopup.lastItem.representedObject = NSNull.null;
    for (JVOAudioInputDevice *device in self.coordinator.availableMicrophones) {
        [self.microphonePopup addItemWithTitle:device.name];
        self.microphonePopup.lastItem.representedObject = device.UID;
    }
    NSString *persistedUID = [NSUserDefaults.standardUserDefaults
        stringForKey:JVOSelectedMicrophoneUIDDefaultsKey];
    if (persistedUID.length == 0) {
        [self.microphonePopup selectItemAtIndex:0];
        return;
    }
    for (NSMenuItem *item in self.microphonePopup.itemArray) {
        if ([item.representedObject isEqual:persistedUID]) {
            [self.microphonePopup selectItem:item];
            return;
        }
    }
}

- (void)populateVoicePopup:(NSPopUpButton *)popup
            languagePrefix:(NSString *)languagePrefix
               defaultsKey:(NSString *)defaultsKey {
    [popup removeAllItems];
    for (NSString *voice in NSSpeechSynthesizer.availableVoices) {
        NSDictionary<NSVoiceAttributeKey, id> *attributes =
            [NSSpeechSynthesizer attributesForVoice:voice];
        NSString *locale = attributes[NSVoiceLocaleIdentifier];
        if (![locale.lowercaseString hasPrefix:languagePrefix]) {
            continue;
        }
        NSString *name = attributes[NSVoiceName] ?: voice;
        [popup addItemWithTitle:[NSString stringWithFormat:@"%@ · %@", name, locale]];
        popup.lastItem.representedObject = voice;
    }
    NSString *selected = [NSUserDefaults.standardUserDefaults stringForKey:defaultsKey];
    for (NSMenuItem *item in popup.itemArray) {
        if ([item.representedObject isEqual:selected]) {
            [popup selectItem:item];
            break;
        }
    }
}

- (void)refreshDiagnostics {
    NSArray<NSDictionary<NSString *, id> *> *records = self.conversationStore.recentRecords;
    NSMutableString *text = [NSMutableString stringWithFormat:
        @"Status: %@\nListening: %@\nActive jobs: %lu\nSaved records: %lu\n\nRecent safe events\n",
        self.appDelegate.statusTitle,
        self.appDelegate.isListeningEnabled ? @"On" : @"Off",
        (unsigned long)self.appDelegate.activeJobTitles.count,
        (unsigned long)records.count];
    NSUInteger limit = MIN((NSUInteger)20, records.count);
    for (NSUInteger index = 0; index < limit; index++) {
        NSDictionary *record = records[index];
        NSString *requestID = record[@"requestID"] ?: @"";
        NSString *shortID = requestID.length > 8 ? [requestID substringToIndex:8] : requestID;
        NSDate *createdAt = record[@"createdAt"] ?: NSDate.date;
        NSDate *updatedAt = record[@"updatedAt"] ?: createdAt;
        NSTimeInterval duration = MAX(0.0, [updatedAt timeIntervalSinceDate:createdAt]);
        [text appendFormat:@"%@  state=%@  provider=%@  model=%@  duration=%.2fs\n",
            shortID, [self titleForState:[record[@"state"] integerValue]],
            record[@"provider"] ?: JVOProviderCodex, record[@"model"] ?: @"—", duration];
    }
    [text appendString:@"\nNo audio, transcripts, prompts, reasoning, stderr, environment, or credentials are logged here."];
    self.diagnosticsTextView.string = text;
}

- (NSString *)titleForState:(JVOJobState)state {
    switch (state) {
        case JVOJobStateStarting: return @"Starting";
        case JVOJobStateRunning: return @"Running";
        case JVOJobStateCompleted: return @"Completed";
        case JVOJobStateFailed: return @"Failed";
        case JVOJobStateCancelled: return @"Cancelled";
    }
    return @"Unknown";
}

- (void)questionProviderChanged:(NSPopUpButton *)sender {
    NSString *provider = [sender.selectedItem.representedObject isKindOfClass:NSString.class]
        ? sender.selectedItem.representedObject : JVOProviderCodex;
    [NSUserDefaults.standardUserDefaults setObject:provider
                                            forKey:JVOQuestionProviderDefaultsKey];
}

- (void)openRouterModelChanged:(NSComboBox *)sender {
    NSString *model = [sender.stringValue stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (model.length == 0) {
        model = JVOOpenRouterAutomaticModel;
        sender.stringValue = model;
    }
    [NSUserDefaults.standardUserDefaults setObject:model
                                            forKey:JVOOpenRouterModelDefaultsKey];
}

- (void)comboBoxSelectionDidChange:(NSNotification *)notification {
    if (notification.object == self.openRouterModelCombo) {
        [self openRouterModelChanged:self.openRouterModelCombo];
    }
}

- (void)controlTextDidEndEditing:(NSNotification *)notification {
    if (notification.object == self.openRouterModelCombo) {
        [self openRouterModelChanged:self.openRouterModelCombo];
    }
}

- (void)refreshOpenRouterModels:(id)sender {
    (void)sender;
    self.refreshModelsButton.enabled = NO;
    self.modelCatalogStatusLabel.stringValue = @"Loading OpenRouter models…";
    self.modelCatalogStatusLabel.textColor = NSColor.secondaryLabelColor;
    __weak typeof(self) weakSelf = self;
    [JVOOpenRouterClient fetchModelIdentifiersWithCompletion:
        ^(NSArray<NSString *> *modelIdentifiers, NSError *error) {
        JVOControlPanelController *strongSelf = weakSelf;
        if (strongSelf == nil) {
            return;
        }
        strongSelf.refreshModelsButton.enabled = YES;
        if (modelIdentifiers == nil) {
            strongSelf.modelCatalogStatusLabel.stringValue =
                error.localizedDescription ?: @"Could not load OpenRouter models.";
            strongSelf.modelCatalogStatusLabel.textColor = NSColor.systemRedColor;
            return;
        }
        NSString *selected = strongSelf.openRouterModelCombo.stringValue;
        [strongSelf.openRouterModelCombo removeAllItems];
        [strongSelf.openRouterModelCombo addItemsWithObjectValues:modelIdentifiers];
        strongSelf.openRouterModelCombo.stringValue = selected.length > 0
            ? selected : JVOOpenRouterAutomaticModel;
        strongSelf.modelCatalogStatusLabel.stringValue = [NSString stringWithFormat:
            @"Loaded %lu models. Type to filter or enter any model ID.",
            (unsigned long)modelIdentifiers.count];
        strongSelf.modelCatalogStatusLabel.textColor = NSColor.secondaryLabelColor;
    }];
}

- (void)saveCredential:(NSButton *)sender {
    NSString *account = sender.identifier;
    NSSecureTextField *field = self.credentialFields[account];
    NSTextField *status = self.credentialStatusLabels[account];
    NSError *error = nil;
    if (![JVOCloudCredentialStore setCredential:field.stringValue
                                     forAccount:account
                                          error:&error]) {
        status.stringValue = error.localizedDescription ?: @"Could not save key";
        status.textColor = NSColor.systemRedColor;
        return;
    }
    field.stringValue = @"";
    status.textColor = NSColor.systemGreenColor;
    [self refreshModelSettings];
}

- (void)removeCredential:(NSButton *)sender {
    NSString *account = sender.identifier;
    NSTextField *status = self.credentialStatusLabels[account];
    NSError *error = nil;
    if (![JVOCloudCredentialStore removeCredentialForAccount:account error:&error]) {
        status.stringValue = error.localizedDescription ?: @"Could not remove key";
        status.textColor = NSColor.systemRedColor;
        return;
    }
    self.credentialFields[account].stringValue = @"";
    status.textColor = NSColor.secondaryLabelColor;
    [self refreshModelSettings];
}

- (void)settingChanged:(NSButton *)sender {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL enabled = sender.state == NSControlStateValueOn;
    if (sender == self.historyCheckbox) {
        [self.conversationStore setHistoryEnabled:enabled];
    } else if (sender == self.speakAnswersCheckbox) {
        [defaults setBool:enabled forKey:JVOSpeakResponseContentDefaultsKey];
    } else if (sender == self.notificationContentCheckbox) {
        [defaults setBool:enabled forKey:JVOShowNotificationContentDefaultsKey];
    }
}

- (void)microphoneChanged:(NSPopUpButton *)sender {
    id representedObject = sender.selectedItem.representedObject;
    NSString *deviceUID = [representedObject isKindOfClass:NSString.class]
        ? representedObject : nil;
    [self.coordinator selectMicrophoneUID:deviceUID];
}

- (void)voiceChanged:(NSPopUpButton *)sender {
    NSString *defaultsKey = sender == self.russianVoicePopup
        ? JVORussianVoiceDefaultsKey : JVOEnglishVoiceDefaultsKey;
    NSString *voice = [sender.selectedItem.representedObject isKindOfClass:NSString.class]
        ? sender.selectedItem.representedObject : nil;
    if (voice.length > 0) {
        [NSUserDefaults.standardUserDefaults setObject:voice forKey:defaultsKey];
    }
}

- (void)clearHistory:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Clear Jarvis history?";
    alert.informativeText = @"Saved request and answer text will be removed from this Mac.";
    [alert addButtonWithTitle:@"Clear History"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        [self.conversationStore clearHistory];
    }
}

@end
