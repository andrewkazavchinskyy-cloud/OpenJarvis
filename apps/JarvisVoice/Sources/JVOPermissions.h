#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>
#import <Speech/Speech.h>

NS_ASSUME_NONNULL_BEGIN

@protocol JVOPermissionAuthorizing <NSObject>
@property(nonatomic, readonly) AVAuthorizationStatus microphoneAuthorizationStatus;
@property(nonatomic, readonly) SFSpeechRecognizerAuthorizationStatus speechAuthorizationStatus;
- (void)requestMicrophoneAuthorization:(void (^)(BOOL granted))completion;
- (void)requestSpeechAuthorization:(void (^)(SFSpeechRecognizerAuthorizationStatus status))completion;
@end

typedef void (^JVOPermissionsCompletion)(BOOL granted);

@interface JVOPermissions : NSObject
@property(nonatomic, readonly) AVAuthorizationStatus microphoneAuthorizationStatus;
@property(nonatomic, readonly) SFSpeechRecognizerAuthorizationStatus speechAuthorizationStatus;
@property(nonatomic, readonly, getter=isFullyAuthorized) BOOL fullyAuthorized;
- (instancetype)init;
- (instancetype)initWithAuthorizer:(id<JVOPermissionAuthorizing>)authorizer NS_DESIGNATED_INITIALIZER;
- (void)requestAuthorizationWithCompletion:(JVOPermissionsCompletion)completion;
@end

NS_ASSUME_NONNULL_END
