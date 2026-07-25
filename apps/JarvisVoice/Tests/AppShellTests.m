#import <Foundation/Foundation.h>

#import "JVOAppDelegate.h"
#import "JVOLoginItem.h"
#import "JVOPermissions.h"

static NSInteger JVOFailureCount = 0;

#define JVOAssert(condition, message) \
    do { \
        if (!(condition)) { \
            fprintf(stderr, "FAIL: %s\n", message); \
            JVOFailureCount += 1; \
        } \
    } while (0)

@interface JVOFakePermissionAuthorizer : NSObject <JVOPermissionAuthorizing>
@property(nonatomic) AVAuthorizationStatus microphoneAuthorizationStatus;
@property(nonatomic) SFSpeechRecognizerAuthorizationStatus speechAuthorizationStatus;
@property(nonatomic) NSInteger microphoneRequestCount;
@property(nonatomic) NSInteger speechRequestCount;
@property(nonatomic) BOOL microphoneRequestResult;
@property(nonatomic) SFSpeechRecognizerAuthorizationStatus speechRequestResult;
@end

@implementation JVOFakePermissionAuthorizer

- (void)requestMicrophoneAuthorization:(void (^)(BOOL granted))completion {
    self.microphoneRequestCount += 1;
    if (self.microphoneRequestResult) {
        self.microphoneAuthorizationStatus = AVAuthorizationStatusAuthorized;
    } else {
        self.microphoneAuthorizationStatus = AVAuthorizationStatusDenied;
    }
    completion(self.microphoneRequestResult);
}

- (void)requestSpeechAuthorization:(void (^)(SFSpeechRecognizerAuthorizationStatus status))completion {
    self.speechRequestCount += 1;
    self.speechAuthorizationStatus = self.speechRequestResult;
    completion(self.speechRequestResult);
}

@end

@interface JVOFakeLoginItemService : NSObject <JVOLoginItemServicing>
@property(nonatomic) SMAppServiceStatus status;
@property(nonatomic) NSInteger registerCount;
@property(nonatomic) NSInteger unregisterCount;
@end

@implementation JVOFakeLoginItemService

- (BOOL)registerAndReturnError:(NSError * _Nullable __autoreleasing *)error {
    (void)error;
    self.registerCount += 1;
    self.status = SMAppServiceStatusEnabled;
    return YES;
}

- (BOOL)unregisterAndReturnError:(NSError * _Nullable __autoreleasing *)error {
    (void)error;
    self.unregisterCount += 1;
    self.status = SMAppServiceStatusNotRegistered;
    return YES;
}

@end

static void JVOTestPermissionOnboarding(void) {
    JVOFakePermissionAuthorizer *authorizer = [[JVOFakePermissionAuthorizer alloc] init];
    authorizer.microphoneAuthorizationStatus = AVAuthorizationStatusNotDetermined;
    authorizer.speechAuthorizationStatus = SFSpeechRecognizerAuthorizationStatusNotDetermined;
    authorizer.microphoneRequestResult = YES;
    authorizer.speechRequestResult = SFSpeechRecognizerAuthorizationStatusAuthorized;
    JVOPermissions *permissions = [[JVOPermissions alloc] initWithAuthorizer:authorizer];

    __block BOOL completed = NO;
    __block BOOL granted = NO;
    [permissions requestAuthorizationWithCompletion:^(BOOL result) {
        completed = YES;
        granted = result;
    }];

    JVOAssert(completed, "permission onboarding completes");
    JVOAssert(granted, "permission onboarding reports both grants");
    JVOAssert(authorizer.microphoneRequestCount == 1, "microphone is requested once");
    JVOAssert(authorizer.speechRequestCount == 1, "speech is requested once");
    JVOAssert(permissions.isFullyAuthorized, "fully authorized reflects both permissions");
}

static void JVOTestDeniedPermissionDoesNotPromptAgain(void) {
    JVOFakePermissionAuthorizer *authorizer = [[JVOFakePermissionAuthorizer alloc] init];
    authorizer.microphoneAuthorizationStatus = AVAuthorizationStatusDenied;
    authorizer.speechAuthorizationStatus = SFSpeechRecognizerAuthorizationStatusNotDetermined;
    JVOPermissions *permissions = [[JVOPermissions alloc] initWithAuthorizer:authorizer];

    __block BOOL completed = NO;
    __block BOOL granted = YES;
    [permissions requestAuthorizationWithCompletion:^(BOOL result) {
        completed = YES;
        granted = result;
    }];

    JVOAssert(completed, "denied permission completes synchronously");
    JVOAssert(!granted, "denied microphone prevents listening");
    JVOAssert(authorizer.microphoneRequestCount == 0, "denied microphone is not requested again");
    JVOAssert(authorizer.speechRequestCount == 0, "speech is not requested after microphone denial");
}

static void JVOTestLoginItemToggle(void) {
    JVOFakeLoginItemService *service = [[JVOFakeLoginItemService alloc] init];
    service.status = SMAppServiceStatusNotRegistered;
    JVOLoginItem *loginItem = [[JVOLoginItem alloc] initWithService:service];

    NSError *error = nil;
    JVOAssert([loginItem setEnabled:YES error:&error], "login item registration succeeds");
    JVOAssert(loginItem.enabled, "registered login item is enabled");
    JVOAssert(service.registerCount == 1, "login item registers exactly once");
    JVOAssert([loginItem setEnabled:NO error:&error], "login item unregistration succeeds");
    JVOAssert(!loginItem.enabled, "unregistered login item is disabled");
    JVOAssert(service.unregisterCount == 1, "login item unregisters exactly once");

    service.status = SMAppServiceStatusRequiresApproval;
    JVOAssert(loginItem.requiresApproval, "approval-required status is exposed");
}

static void JVOTestAppShellPlaceholderAPI(void) {
    JVOFakePermissionAuthorizer *authorizer = [[JVOFakePermissionAuthorizer alloc] init];
    authorizer.microphoneAuthorizationStatus = AVAuthorizationStatusAuthorized;
    authorizer.speechAuthorizationStatus = SFSpeechRecognizerAuthorizationStatusAuthorized;
    JVOPermissions *permissions = [[JVOPermissions alloc] initWithAuthorizer:authorizer];
    JVOFakeLoginItemService *service = [[JVOFakeLoginItemService alloc] init];
    JVOLoginItem *loginItem = [[JVOLoginItem alloc] initWithService:service];
    JVOAppDelegate *delegate = [[JVOAppDelegate alloc] initWithPermissions:permissions loginItem:loginItem];

    delegate.statusTitle = @"Running";
    delegate.activeJobTitles = @[@"Index repository", @"Run tests"];
    JVOAssert([delegate.statusTitle isEqualToString:@"Running"], "status title is externally updatable");
    JVOAssert(delegate.activeJobTitles.count == 2, "active job placeholders are externally updatable");

    __block NSInteger stopCount = 0;
    delegate.stopCurrentTaskHandler = ^{
        stopCount += 1;
    };
    [delegate requestStopCurrentTask];
    JVOAssert(stopCount == 0, "disabled stop action does not invoke callback");
    delegate.stopCurrentTaskEnabled = YES;
    [delegate requestStopCurrentTask];
    JVOAssert(stopCount == 1, "enabled stop action invokes callback");
}

int main(void) {
    @autoreleasepool {
        JVOTestPermissionOnboarding();
        JVOTestDeniedPermissionDoesNotPromptAgain();
        JVOTestLoginItemToggle();
        JVOTestAppShellPlaceholderAPI();
    }

    if (JVOFailureCount != 0) {
        fprintf(stderr, "%ld app shell test(s) failed\n", (long)JVOFailureCount);
        return 1;
    }
    printf("All app shell tests passed\n");
    return 0;
}
