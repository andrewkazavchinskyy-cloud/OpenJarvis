#import "JVOPermissions.h"

@interface JVOSystemPermissionAuthorizer : NSObject <JVOPermissionAuthorizing>
@end

@implementation JVOSystemPermissionAuthorizer

- (AVAuthorizationStatus)microphoneAuthorizationStatus {
    return [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
}

- (SFSpeechRecognizerAuthorizationStatus)speechAuthorizationStatus {
    return [SFSpeechRecognizer authorizationStatus];
}

- (void)requestMicrophoneAuthorization:(void (^)(BOOL granted))completion {
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:completion];
}

- (void)requestSpeechAuthorization:(void (^)(SFSpeechRecognizerAuthorizationStatus status))completion {
    [SFSpeechRecognizer requestAuthorization:completion];
}

@end

@interface JVOPermissions ()
@property(nonatomic, strong) id<JVOPermissionAuthorizing> authorizer;
@end

@implementation JVOPermissions

- (instancetype)init {
    return [self initWithAuthorizer:[[JVOSystemPermissionAuthorizer alloc] init]];
}

- (instancetype)initWithAuthorizer:(id<JVOPermissionAuthorizing>)authorizer {
    self = [super init];
    if (self) {
        _authorizer = authorizer;
    }
    return self;
}

- (AVAuthorizationStatus)microphoneAuthorizationStatus {
    return self.authorizer.microphoneAuthorizationStatus;
}

- (SFSpeechRecognizerAuthorizationStatus)speechAuthorizationStatus {
    return self.authorizer.speechAuthorizationStatus;
}

- (BOOL)isFullyAuthorized {
    return self.microphoneAuthorizationStatus == AVAuthorizationStatusAuthorized &&
           self.speechAuthorizationStatus == SFSpeechRecognizerAuthorizationStatusAuthorized;
}

- (void)requestAuthorizationWithCompletion:(JVOPermissionsCompletion)completion {
    AVAuthorizationStatus status = self.microphoneAuthorizationStatus;
    if (status == AVAuthorizationStatusAuthorized) {
        [self requestSpeechAuthorizationWithCompletion:completion];
        return;
    }
    if (status != AVAuthorizationStatusNotDetermined) {
        [self finishWithResult:NO completion:completion];
        return;
    }

    [self.authorizer requestMicrophoneAuthorization:^(BOOL granted) {
        if (!granted) {
            [self finishWithResult:NO completion:completion];
            return;
        }
        [self requestSpeechAuthorizationWithCompletion:completion];
    }];
}

- (void)requestSpeechAuthorizationWithCompletion:(JVOPermissionsCompletion)completion {
    SFSpeechRecognizerAuthorizationStatus status = self.speechAuthorizationStatus;
    if (status == SFSpeechRecognizerAuthorizationStatusAuthorized) {
        [self finishWithResult:YES completion:completion];
        return;
    }
    if (status != SFSpeechRecognizerAuthorizationStatusNotDetermined) {
        [self finishWithResult:NO completion:completion];
        return;
    }

    [self.authorizer requestSpeechAuthorization:^(SFSpeechRecognizerAuthorizationStatus requestedStatus) {
        [self finishWithResult:requestedStatus == SFSpeechRecognizerAuthorizationStatusAuthorized
                    completion:completion];
    }];
}

- (void)finishWithResult:(BOOL)granted completion:(JVOPermissionsCompletion)completion {
    if ([NSThread isMainThread]) {
        completion(granted);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        completion(granted);
    });
}

@end
