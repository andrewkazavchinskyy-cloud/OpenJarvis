#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

#import "JVOLocalWhisperTranscriber.h"

@interface JVOLocalWhisperTranscriber (Testing)
- (instancetype)initWithExecutablePath:(NSString *)executablePath
                             modelPath:(NSString *)modelPath
                        preRollSeconds:(NSTimeInterval)preRollSeconds
                        startupTimeout:(NSTimeInterval)startupTimeout
                        requestTimeout:(NSTimeInterval)requestTimeout
                           idleTimeout:(NSTimeInterval)idleTimeout
                 temporaryDirectoryURL:(NSURL *)temporaryDirectoryURL;
@end

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static BOOL JVOWaitUntil(BOOL (^condition)(void), NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!condition() && deadline.timeIntervalSinceNow > 0.0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return condition();
}

static NSURL *JVOTestRoot(void) {
    NSString *name = [@"JarvisVoiceTests-" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSURL *root = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:name] isDirectory:YES];
    NSError *error = nil;
    JVOAssert([NSFileManager.defaultManager createDirectoryAtURL:root
                                     withIntermediateDirectories:YES
                                                      attributes:@{
                                                          NSFilePosixPermissions : @0700
                                                      }
                                                           error:&error],
              [NSString stringWithFormat:@"Could not create test directory: %@", error]);
    return root;
}

static NSString *JVOFakeServerPath(void) {
    NSString *path = [NSFileManager.defaultManager.currentDirectoryPath
        stringByAppendingPathComponent:@"Tests/Fixtures/fake_whisper_server.py"];
    JVOAssert([NSFileManager.defaultManager isExecutableFileAtPath:path],
              @"The fake Whisper server fixture must be executable.");
    return path;
}

static NSString *JVOModelAtRoot(NSURL *root, NSString *behavior) {
    NSURL *modelURL = [root URLByAppendingPathComponent:
        [NSString stringWithFormat:@"model-%@.txt", behavior]];
    NSError *error = nil;
    JVOAssert([behavior writeToURL:modelURL
                        atomically:YES
                          encoding:NSUTF8StringEncoding
                             error:&error],
              [NSString stringWithFormat:@"Could not write test model: %@", error]);
    return modelURL.path;
}

static AVAudioPCMBuffer *JVOTestAudioBuffer(void) {
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:16000.0
                                                                          channels:1];
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format
                                                            frameCapacity:1600];
    JVOAssert(buffer != nil, @"A test PCM buffer must be allocated.");
    buffer.frameLength = 1600;
    if (buffer.floatChannelData != NULL) {
        memset(buffer.floatChannelData[0], 0, sizeof(float) * buffer.frameLength);
    }
    return buffer;
}

static JVOLocalWhisperTranscriber *JVOTranscriber(NSURL *root,
                                                   NSString *behavior,
                                                   NSTimeInterval requestTimeout) {
    NSURL *audioDirectory = [root URLByAppendingPathComponent:@"audio" isDirectory:YES];
    return [[JVOLocalWhisperTranscriber alloc]
        initWithExecutablePath:JVOFakeServerPath()
                     modelPath:JVOModelAtRoot(root, behavior)
                preRollSeconds:1.0
                startupTimeout:1.5
                requestTimeout:requestTimeout
                   idleTimeout:0.05
         temporaryDirectoryURL:audioDirectory];
}

static void JVOStartRequest(JVOLocalWhisperTranscriber *transcriber,
                            JVOCommandAudioTranscriptionHandler completion) {
    [transcriber appendAudioBuffer:JVOTestAudioBuffer()];
    [transcriber beginCommand];
    [transcriber appendAudioBuffer:JVOTestAudioBuffer()];
    [transcriber finishCommandWithCompletion:completion];
}

static void JVORemoveTestRoot(NSURL *root) {
    [NSFileManager.defaultManager removeItemAtURL:root error:nil];
}

static void TestUnavailableCompletesExactlyOnce(void) {
    NSURL *root = JVOTestRoot();
    JVOLocalWhisperTranscriber *transcriber = [[JVOLocalWhisperTranscriber alloc]
        initWithExecutablePath:[root URLByAppendingPathComponent:@"missing"].path
                     modelPath:[root URLByAppendingPathComponent:@"missing-model"].path
                preRollSeconds:0.0];
    __block NSUInteger completionCount = 0;
    __block NSError *receivedError = nil;
    [transcriber finishCommandWithCompletion:^(NSString *text, NSError *error) {
        (void)text;
        completionCount += 1;
        receivedError = error;
    }];
    JVOAssert(JVOWaitUntil(^BOOL { return completionCount == 1; }, 1.0),
              @"Unavailable configuration must complete.");
    [transcriber cancelCommand];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    JVOAssert(completionCount == 1 &&
                  [receivedError.domain isEqualToString:JVOLocalWhisperErrorDomain] &&
                  receivedError.code == JVOLocalWhisperErrorUnavailable,
              @"Unavailable completion must be delivered exactly once with a stable error.");
    [transcriber stop];
    JVORemoveTestRoot(root);
}

static void TestNoAudio(void) {
    NSURL *root = JVOTestRoot();
    JVOLocalWhisperTranscriber *transcriber = JVOTranscriber(root, @"success", 1.0);
    __block NSError *receivedError = nil;
    [transcriber finishCommandWithCompletion:^(NSString *text, NSError *error) {
        (void)text;
        receivedError = error;
    }];
    JVOAssert(JVOWaitUntil(^BOOL { return receivedError != nil; }, 1.0) &&
                  receivedError.code == JVOLocalWhisperErrorNoAudio,
              @"An empty command must return the no-audio error.");
    [transcriber stop];
    JVORemoveTestRoot(root);
}

static void TestSuccessAndTemporaryCleanup(void) {
    NSURL *root = JVOTestRoot();
    JVOLocalWhisperTranscriber *transcriber = JVOTranscriber(root, @"success", 1.0);
    __block NSString *receivedText = nil;
    __block NSError *receivedError = nil;
    __block NSUInteger completionCount = 0;
    JVOStartRequest(transcriber, ^(NSString *text, NSError *error) {
        completionCount += 1;
        receivedText = text;
        receivedError = error;
    });
    JVOAssert(JVOWaitUntil(^BOOL { return completionCount == 1; }, 3.0),
              @"A successful local transcription must complete.");
    JVOAssert(receivedError == nil &&
                  [receivedText isEqualToString:@"Hi Jarvis, test command, done"],
              @"Service annotations must be removed without changing spoken text.");
    NSURL *audioDirectory = [root URLByAppendingPathComponent:@"audio" isDirectory:YES];
    NSArray<NSURL *> *files = [NSFileManager.defaultManager
        contentsOfDirectoryAtURL:audioDirectory
      includingPropertiesForKeys:nil
                         options:0
                           error:nil];
    JVOAssert(files.count == 0, @"Temporary command audio must be removed after use.");
    [transcriber stop];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    JVOAssert(completionCount == 1, @"Stopping after success must not deliver again.");
    JVORemoveTestRoot(root);
}

static void TestWorkerFailureAndBoundedResponse(void) {
    for (NSString *behavior in @[@"failure", @"oversized"]) {
        NSURL *root = JVOTestRoot();
        JVOLocalWhisperTranscriber *transcriber = JVOTranscriber(root, behavior, 1.0);
        __block NSError *receivedError = nil;
        JVOStartRequest(transcriber, ^(NSString *text, NSError *error) {
            (void)text;
            receivedError = error;
        });
        JVOAssert(JVOWaitUntil(^BOOL { return receivedError != nil; }, 3.0) &&
                      receivedError.code == JVOLocalWhisperErrorTranscriptionFailed,
                  [NSString stringWithFormat:@"%@ must fail with a bounded error.", behavior]);
        [transcriber stop];
        JVORemoveTestRoot(root);
    }
}

static void TestLaunchFailure(void) {
    NSURL *root = JVOTestRoot();
    NSURL *audioDirectory = [root URLByAppendingPathComponent:@"audio" isDirectory:YES];
    JVOLocalWhisperTranscriber *transcriber = [[JVOLocalWhisperTranscriber alloc]
        initWithExecutablePath:@"/usr/bin/true"
                     modelPath:JVOModelAtRoot(root, @"success")
                preRollSeconds:1.0
                startupTimeout:0.15
                requestTimeout:0.5
                   idleTimeout:0.05
         temporaryDirectoryURL:audioDirectory];
    __block NSError *receivedError = nil;
    JVOStartRequest(transcriber, ^(NSString *text, NSError *error) {
        (void)text;
        receivedError = error;
    });
    JVOAssert(JVOWaitUntil(^BOOL { return receivedError != nil; }, 2.0) &&
                  receivedError.code == JVOLocalWhisperErrorLaunchFailed,
              @"A worker that exits during startup must fail deterministically.");
    [transcriber stop];
    JVORemoveTestRoot(root);
}

static void TestTimeout(void) {
    NSURL *root = JVOTestRoot();
    JVOLocalWhisperTranscriber *transcriber = JVOTranscriber(root, @"timeout", 0.15);
    __block NSError *receivedError = nil;
    __block NSUInteger completionCount = 0;
    JVOStartRequest(transcriber, ^(NSString *text, NSError *error) {
        (void)text;
        completionCount += 1;
        receivedError = error;
    });
    JVOAssert(JVOWaitUntil(^BOOL { return completionCount == 1; }, 2.0) &&
                  receivedError.code == JVOLocalWhisperErrorTimedOut,
              @"A stalled local worker must hit the configured deadline.");
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
    JVOAssert(completionCount == 1, @"A timeout and late network callback must complete once.");
    [transcriber stop];
    JVORemoveTestRoot(root);
}

static void TestCancelAndStopSuppressLateCompletion(void) {
    for (NSNumber *stopInsteadOfCancel in @[@NO, @YES]) {
        NSURL *root = JVOTestRoot();
        JVOLocalWhisperTranscriber *transcriber = JVOTranscriber(root, @"timeout", 1.0);
        __block NSError *receivedError = nil;
        __block NSUInteger completionCount = 0;
        JVOStartRequest(transcriber, ^(NSString *text, NSError *error) {
            (void)text;
            completionCount += 1;
            receivedError = error;
        });
        if (stopInsteadOfCancel.boolValue) {
            [transcriber stop];
        } else {
            [transcriber cancelCommand];
        }
        JVOAssert(JVOWaitUntil(^BOOL { return completionCount == 1; }, 1.0) &&
                      receivedError.code == JVOLocalWhisperErrorCancelled,
                  @"Cancel and stop must return a stable cancellation.");
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
        JVOAssert(completionCount == 1,
                  @"Cancel and stop must suppress every late worker completion.");
        [transcriber stop];
        JVORemoveTestRoot(root);
    }
}

static void TestStaleAudioCleanup(void) {
    NSURL *root = JVOTestRoot();
    NSURL *audioDirectory = [root URLByAppendingPathComponent:@"audio" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:audioDirectory
                           withIntermediateDirectories:YES
                                            attributes:@{NSFilePosixPermissions : @0700}
                                                 error:nil];
    NSURL *oldAudio = [audioDirectory URLByAppendingPathComponent:@"old.wav"];
    NSURL *freshAudio = [audioDirectory URLByAppendingPathComponent:@"fresh.wav"];
    [NSData.data writeToURL:oldAudio atomically:YES];
    [NSData.data writeToURL:freshAudio atomically:YES];
    [NSFileManager.defaultManager setAttributes:@{
        NSFileModificationDate : [NSDate dateWithTimeIntervalSinceNow:-7200.0]
    } ofItemAtPath:oldAudio.path error:nil];
    JVOLocalWhisperTranscriber *transcriber = [[JVOLocalWhisperTranscriber alloc]
        initWithExecutablePath:@"/missing"
                     modelPath:@"/missing"
                preRollSeconds:0.0
                startupTimeout:0.1
                requestTimeout:0.1
                   idleTimeout:0.0
         temporaryDirectoryURL:audioDirectory];
    JVOAssert(![NSFileManager.defaultManager fileExistsAtPath:oldAudio.path] &&
                  [NSFileManager.defaultManager fileExistsAtPath:freshAudio.path],
              @"Startup cleanup must remove only stale command-audio files.");
    [transcriber stop];
    JVORemoveTestRoot(root);
}

int main(void) {
    @autoreleasepool {
        TestUnavailableCompletesExactlyOnce();
        TestNoAudio();
        TestSuccessAndTemporaryCleanup();
        TestWorkerFailureAndBoundedResponse();
        TestLaunchFailure();
        TestTimeout();
        TestCancelAndStopSuppressLateCompletion();
        TestStaleAudioCleanup();
        puts("LocalWhisperTests: PASS");
    }
    return 0;
}
