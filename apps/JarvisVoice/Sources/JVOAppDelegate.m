#import "JVOAppDelegate.h"

#import "JVOLoginItem.h"
#import "JVOConversationStore.h"
#import "JVOModelRouter.h"
#import "JVOPermissions.h"
#import "JVOVoiceCoordinator.h"

#import <ServiceManagement/ServiceManagement.h>
#import <Speech/Speech.h>
#import <UserNotifications/UserNotifications.h>
#import <os/log.h>

static NSString *const JVOProductName = @"Jarvis Voice";
static NSString *const JVOListeningEnabledDefaultsKey = @"JVOListeningEnabled";
static NSString *const JVOOnboardingCompletedDefaultsKey = @"JVOOnboardingCompleted";

static os_log_t JVOAppLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.andrej.jarvisvoice", "lifecycle");
    });
    return log;
}

@interface JVOAppDelegate () <UNUserNotificationCenterDelegate>
@property(nonatomic, strong) JVOPermissions *permissions;
@property(nonatomic, strong) JVOLoginItem *loginItem;
@property(nonatomic, strong, nullable) NSStatusItem *statusItem;
@property(nonatomic, strong, nullable) NSMenuItem *statusMenuItem;
@property(nonatomic, strong, nullable) NSMenuItem *listeningMenuItem;
@property(nonatomic, strong, nullable) NSMenuItem *loginItemMenuItem;
@property(nonatomic, strong, nullable) NSMenuItem *privacyMenuItem;
@property(nonatomic, strong, nullable) NSMenuItem *stopTaskMenuItem;
@property(nonatomic, strong, nullable) NSMenu *activeJobsMenu;
@property(nonatomic, readwrite, getter=isListeningEnabled) BOOL listeningEnabled;
@property(nonatomic) BOOL notificationAuthorizationRequested;
@end

@implementation JVOAppDelegate

- (instancetype)init {
    return [self initWithPermissions:[[JVOPermissions alloc] init]
                           loginItem:[[JVOLoginItem alloc] init]];
}

- (instancetype)initWithPermissions:(JVOPermissions *)permissions loginItem:(JVOLoginItem *)loginItem {
    self = [super init];
    if (self) {
        [NSUserDefaults.standardUserDefaults registerDefaults:@{
            JVOQuestionProviderDefaultsKey : JVOProviderCodex,
            JVOOpenRouterModelDefaultsKey : JVOOpenRouterAutomaticModel,
            JVOConversationHistoryEnabledDefaultsKey : @YES,
            JVOSpeakResponseContentDefaultsKey : @YES,
        }];
        _permissions = permissions;
        _loginItem = loginItem;
        _statusTitle = @"Paused";
        _activeJobTitles = @[];
    }
    return self;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [UNUserNotificationCenter currentNotificationCenter].delegate = self;
    [self configureStatusItem];
    [self enableLoginItemIfNeeded];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![defaults boolForKey:JVOOnboardingCompletedDefaultsKey]) {
        self.statusTitle = @"Requesting Access";
        [self updateMenu];
        [NSApp activateIgnoringOtherApps:YES];
        [self.permissions requestAuthorizationWithCompletion:^(BOOL granted) {
            [defaults setBool:YES forKey:JVOOnboardingCompletedDefaultsKey];
            self.listeningEnabled = granted;
            self.statusTitle = granted ? @"Starting" : @"Permissions Required";
            if (granted) {
                [self requestNotificationAuthorizationIfNeeded];
            }
        }];
        return;
    }
    BOOL savedListeningEnabled = [defaults boolForKey:JVOListeningEnabledDefaultsKey];
    AVAuthorizationStatus microphoneStatus = self.permissions.microphoneAuthorizationStatus;
    SFSpeechRecognizerAuthorizationStatus speechStatus =
        self.permissions.speechAuthorizationStatus;
    BOOL shouldResumeListening =
        savedListeningEnabled &&
        microphoneStatus == AVAuthorizationStatusAuthorized &&
        speechStatus == SFSpeechRecognizerAuthorizationStatusAuthorized;
    os_log_info(JVOAppLog(),
                "startup saved_listening=%{public}d microphone_status=%{public}ld "
                "speech_status=%{public}ld resume=%{public}d",
                savedListeningEnabled, (long)microphoneStatus, (long)speechStatus,
                shouldResumeListening);
    BOOL authorizationCanBeRequested =
        microphoneStatus == AVAuthorizationStatusNotDetermined ||
        speechStatus == SFSpeechRecognizerAuthorizationStatusNotDetermined;
    if (savedListeningEnabled && authorizationCanBeRequested) {
        self.statusTitle = @"Requesting Access";
        [self updateMenu];
        os_log_info(JVOAppLog(), "startup requesting_voice_authorization");
        [NSApp activateIgnoringOtherApps:YES];
        [self.permissions requestAuthorizationWithCompletion:^(BOOL granted) {
            os_log_info(JVOAppLog(),
                        "startup voice_authorization_granted=%{public}d", granted);
            self.listeningEnabled = granted;
            self.statusTitle = granted ? @"Starting" : @"Permissions Required";
            if (granted) {
                [self requestNotificationAuthorizationIfNeeded];
            }
        }];
        return;
    }
    self.listeningEnabled = shouldResumeListening;
    self.statusTitle = shouldResumeListening ? @"Starting" : @"Paused";
    [self updateMenu];
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender
                    hasVisibleWindows:(BOOL)hasVisibleWindows {
    (void)sender;
    (void)hasVisibleWindows;
    if (self.openControlPanelHandler) {
        self.openControlPanelHandler();
    }
    return YES;
}


- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    if (self.statusItem) {
        [[NSStatusBar systemStatusBar] removeStatusItem:self.statusItem];
        self.statusItem = nil;
    }
}

- (void)enableLoginItemIfNeeded {
    if (self.loginItem.enabled || self.loginItem.requiresApproval) {
        return;
    }
    NSError *error = nil;
    if (![self.loginItem setEnabled:YES error:&error]) {
        [self showNotificationWithTitle:@"Jarvis Login Item"
                                   body:error.localizedDescription ?: @"Could not enable launch at login."];
    }
}

- (void)setListeningEnabled:(BOOL)listeningEnabled {
    if (_listeningEnabled == listeningEnabled) {
        [self updateUIOnMainThread];
        return;
    }
    _listeningEnabled = listeningEnabled;
    [NSUserDefaults.standardUserDefaults setBool:listeningEnabled forKey:JVOListeningEnabledDefaultsKey];
    [self updateUIOnMainThread];
    if (self.listeningChangedHandler) {
        self.listeningChangedHandler(listeningEnabled);
    }
}

- (void)setStatusTitle:(NSString *)statusTitle {
    _statusTitle = [statusTitle copy];
    [self updateUIOnMainThread];
}

- (void)setActiveJobTitles:(NSArray<NSString *> *)activeJobTitles {
    _activeJobTitles = [activeJobTitles copy];
    [self updateUIOnMainThread];
}

- (void)setStopCurrentTaskEnabled:(BOOL)stopCurrentTaskEnabled {
    _stopCurrentTaskEnabled = stopCurrentTaskEnabled;
    [self updateUIOnMainThread];
}

- (void)setStopCurrentTaskHandler:(JVOStopCurrentTaskHandler)stopCurrentTaskHandler {
    _stopCurrentTaskHandler = [stopCurrentTaskHandler copy];
    [self updateUIOnMainThread];
}

- (void)requestStopCurrentTask {
    if (self.stopCurrentTaskEnabled && self.stopCurrentTaskHandler) {
        self.stopCurrentTaskHandler();
    }
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    (void)menu;
    [self updateMenu];
}

- (void)configureStatusItem {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    self.statusItem.button.toolTip = JVOProductName;

    NSMenu *menu = [[NSMenu alloc] initWithTitle:JVOProductName];
    menu.delegate = self;

    self.statusMenuItem = [[NSMenuItem alloc] initWithTitle:JVOProductName action:nil keyEquivalent:@""];
    self.statusMenuItem.enabled = NO;
    [menu addItem:self.statusMenuItem];
    [menu addItem:[self menuItemWithTitle:@"Open Jarvis Voice…" action:@selector(openControlPanel:)]];
    [menu addItem:[NSMenuItem separatorItem]];

    self.listeningMenuItem = [self menuItemWithTitle:@"Listening" action:@selector(toggleListening:)];
    [menu addItem:self.listeningMenuItem];

    NSMenuItem *activeJobsItem = [[NSMenuItem alloc] initWithTitle:@"Active Jobs" action:nil keyEquivalent:@""];
    self.activeJobsMenu = [[NSMenu alloc] initWithTitle:@"Active Jobs"];
    activeJobsItem.submenu = self.activeJobsMenu;
    [menu addItem:activeJobsItem];

    self.stopTaskMenuItem = [self menuItemWithTitle:@"Stop Current Task" action:@selector(stopCurrentTask:)];
    [menu addItem:self.stopTaskMenuItem];
    [menu addItem:[NSMenuItem separatorItem]];

    self.loginItemMenuItem = [self menuItemWithTitle:@"Enable at Login" action:@selector(toggleLoginItem:)];
    [menu addItem:self.loginItemMenuItem];

    self.privacyMenuItem = [self menuItemWithTitle:@"Open Privacy Settings" action:@selector(openPrivacySettings:)];
    [menu addItem:self.privacyMenuItem];
    [menu addItem:[NSMenuItem separatorItem]];

    [menu addItem:[self menuItemWithTitle:@"Quit Jarvis Voice" action:@selector(quit:)]];
    self.statusItem.menu = menu;
}

- (NSMenuItem *)menuItemWithTitle:(NSString *)title action:(SEL)action {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    return item;
}

- (void)updateUIOnMainThread {
    if ([NSThread isMainThread]) {
        [self updateMenu];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateMenu];
    });
}

- (void)updateMenu {
    NSString *displayTitle = [NSString stringWithFormat:@"Jarvis: %@", self.statusTitle];
    self.statusItem.button.title = displayTitle;
    self.statusMenuItem.title = displayTitle;

    self.listeningMenuItem.state = self.listeningEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.stopTaskMenuItem.enabled = self.stopCurrentTaskEnabled && self.stopCurrentTaskHandler != nil;

    self.loginItemMenuItem.state = self.loginItem.enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.loginItemMenuItem.title = self.loginItem.requiresApproval
        ? @"Enable at Login (Approval Required)"
        : @"Enable at Login";

    self.privacyMenuItem.hidden = self.permissions.isFullyAuthorized;
    [self rebuildActiveJobsMenu];
}

- (void)rebuildActiveJobsMenu {
    [self.activeJobsMenu removeAllItems];
    if (self.activeJobTitles.count == 0) {
        NSMenuItem *emptyItem = [[NSMenuItem alloc] initWithTitle:@"No Active Jobs" action:nil keyEquivalent:@""];
        emptyItem.enabled = NO;
        [self.activeJobsMenu addItem:emptyItem];
        return;
    }

    for (NSString *jobTitle in self.activeJobTitles) {
        NSMenuItem *jobItem = [[NSMenuItem alloc] initWithTitle:jobTitle action:nil keyEquivalent:@""];
        jobItem.enabled = NO;
        [self.activeJobsMenu addItem:jobItem];
    }
}

- (void)toggleListening:(id)sender {
    (void)sender;
    if (self.listeningEnabled) {
        self.listeningEnabled = NO;
        self.statusTitle = @"Paused";
        [self postNotificationWithTitle:JVOProductName body:@"Listening is paused."];
        return;
    }

    self.statusTitle = @"Requesting Access";
    [self.permissions requestAuthorizationWithCompletion:^(BOOL granted) {
        self.listeningEnabled = granted;
        self.statusTitle = granted ? @"Ready" : @"Permissions Required";
        if (granted) {
            [self requestNotificationAuthorizationIfNeeded];
            [self postNotificationWithTitle:JVOProductName body:@"Listening is enabled."];
        }
    }];
}

- (void)toggleLoginItem:(id)sender {
    (void)sender;
    BOOL enable = !self.loginItem.enabled;
    NSError *error = nil;
    if (![self.loginItem setEnabled:enable error:&error]) {
        self.statusTitle = @"Login Item Error";
        [self postNotificationWithTitle:@"Login Item Error"
                                   body:error.localizedDescription ?: @"The login item could not be updated."];
    }
    if (self.loginItem.requiresApproval) {
        [SMAppService openSystemSettingsLoginItems];
    }
    [self updateMenu];
}

- (void)openControlPanel:(id)sender {
    (void)sender;
    if (self.openControlPanelHandler) {
        self.openControlPanelHandler();
    }
}

- (void)stopCurrentTask:(id)sender {
    (void)sender;
    [self requestStopCurrentTask];
}

- (void)openPrivacySettings:(id)sender {
    (void)sender;
    NSString *pane = self.permissions.microphoneAuthorizationStatus != AVAuthorizationStatusAuthorized
        ? @"Privacy_Microphone"
        : @"Privacy_SpeechRecognition";
    NSString *urlString = [NSString stringWithFormat:
        @"x-apple.systempreferences:com.apple.preference.security?%@", pane];
    NSURL *url = [NSURL URLWithString:urlString];
    if (url) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

- (void)quit:(id)sender {
    (void)sender;
    [NSApp terminate:nil];
}

- (void)requestNotificationAuthorizationIfNeeded {
    if (self.notificationAuthorizationRequested) {
        return;
    }
    self.notificationAuthorizationRequested = YES;
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus != UNAuthorizationStatusNotDetermined) {
            return;
        }
        [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
                              completionHandler:^(BOOL granted, NSError *error) {
            (void)granted;
            (void)error;
        }];
    }];
}

- (void)showNotificationWithTitle:(NSString *)title body:(NSString *)body {
    [self postNotificationWithTitle:title body:body];
}

- (void)postNotificationWithTitle:(NSString *)title body:(NSString *)body {
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        BOOL authorized = settings.authorizationStatus == UNAuthorizationStatusAuthorized ||
                          settings.authorizationStatus == UNAuthorizationStatusProvisional;
        if (!authorized) {
            return;
        }
        UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
        content.title = title;
        content.body = body;
        content.sound = [UNNotificationSound defaultSound];
        UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString
                                                                               content:content
                                                                               trigger:nil];
        [center addNotificationRequest:request withCompletionHandler:nil];
    }];
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions options))completionHandler {
    (void)center;
    (void)notification;
    completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound);
}

@end
