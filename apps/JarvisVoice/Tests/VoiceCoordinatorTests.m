#import <Foundation/Foundation.h>

#import "JVOAppDelegate.h"
#import "JVOAudioDeviceMonitor.h"
#import "JVOContracts.h"
#import "JVOPresenceMonitor.h"
#import "JVOVoiceCoordinator.h"

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static void JVODrainMainQueue(void) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
}

@interface JVOFakeAudioDeviceMonitor : NSObject <JVOAudioDeviceMonitoring>
@end
@implementation JVOFakeAudioDeviceMonitor
- (NSString *)selectedDeviceUID { return @"test-g435"; }
- (BOOL)selectedDeviceConnected { return YES; }
- (void)startWithChangeHandler:(JVOAudioDeviceChangeHandler)handler { (void)handler; }
- (void)stop {}
@end

@interface JVOFakePresenceMonitor : NSObject <JVOPresenceMonitoring>
@property(nonatomic, strong) JVOPresenceSnapshot *testSnapshot;
@property(nonatomic, copy, nullable) JVOPresenceHandler testHandler;
@property(nonatomic) NSUInteger stopCount;
@end
@implementation JVOFakePresenceMonitor
- (JVOPresenceSnapshot *)currentSnapshot { return self.testSnapshot; }
- (void)startWithHandler:(JVOPresenceHandler)handler {
    self.testHandler = handler;
    handler(self.testSnapshot);
}
- (void)stop { self.stopCount += 1; }
@end

@interface JVOFakeAudioCapture : NSObject <JVOAudioCapturing>
@property(nonatomic, copy, readonly) NSString *selectedDeviceUID;
@property(nonatomic, copy, nullable) JVOAudioBufferHandler bufferHandler;
@property(nonatomic) NSUInteger stopCount;
@property(nonatomic) NSUInteger startCount;
@end
@implementation JVOFakeAudioCapture
- (instancetype)init {
    self = [super init];
    if (self) { _selectedDeviceUID = @"test-g435"; }
    return self;
}
- (BOOL)startWithBufferHandler:(JVOAudioBufferHandler)handler error:(NSError **)error {
    (void)error;
    self.startCount += 1;
    self.bufferHandler = handler;
    return YES;
}
- (void)stop { self.stopCount += 1; }
@end

@interface JVOFakeWakeDetector : NSObject <JVOWakeWordDetecting>
@property(nonatomic, copy, nullable) JVOWakeHandler wakeHandler;
@property(nonatomic) NSUInteger stopCount;
@end
@implementation JVOFakeWakeDetector
- (void)startWithWakeHandler:(JVOWakeHandler)wakeHandler errorHandler:(JVOErrorHandler)errorHandler {
    (void)errorHandler;
    self.wakeHandler = wakeHandler;
}
- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer { (void)buffer; }
- (void)stop { self.stopCount += 1; self.wakeHandler = nil; }
- (void)fire { if (self.wakeHandler) { self.wakeHandler(); } }
@end

@interface JVOFakeSpeechEngine : NSObject <JVOSpeechTranscribing>
@property(nonatomic, copy, nullable) JVOTranscriptHandler transcriptHandler;
@property(nonatomic) NSUInteger finishCount;
@property(nonatomic) NSUInteger cancelCount;
@end
@implementation JVOFakeSpeechEngine
- (void)startWithTranscriptHandler:(JVOTranscriptHandler)transcriptHandler
                      errorHandler:(JVOErrorHandler)errorHandler {
    (void)errorHandler;
    self.transcriptHandler = transcriptHandler;
}
- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer { (void)buffer; }
- (void)finish { self.finishCount += 1; }
- (void)cancel { self.cancelCount += 1; }
- (void)emit:(NSString *)text final:(BOOL)isFinal {
    if (self.transcriptHandler) { self.transcriptHandler(text, isFinal); }
}
@end

@interface JVOFakeCodexRunner : NSObject <JVOCodexRunning>
@property(nonatomic, strong, nullable) JVOCommandRequest *lastRequest;
@property(nonatomic, copy, nullable) JVOJobEventHandler eventHandler;
@property(nonatomic, strong, nullable) NSUUID *jobID;
@property(nonatomic, strong) NSMutableArray<NSUUID *> *cancelledJobIDs;
@end
@implementation JVOFakeCodexRunner
- (instancetype)init {
    self = [super init];
    if (self) { _cancelledJobIDs = [NSMutableArray array]; }
    return self;
}
- (NSUUID *)startRequest:(JVOCommandRequest *)request
            eventHandler:(JVOJobEventHandler)eventHandler
                   error:(NSError **)error {
    (void)error;
    self.lastRequest = request;
    self.eventHandler = eventHandler;
    self.jobID = NSUUID.UUID;
    return self.jobID;
}
- (void)cancelJob:(NSUUID *)jobID { [self.cancelledJobIDs addObject:jobID]; }
@end

@interface JVOVoiceCoordinator (Testing)
- (void)finalizeSilentCommandIfNeeded;
@end

@interface JVOTestRig : NSObject
@property(nonatomic, strong) JVOAppDelegate *appDelegate;
@property(nonatomic, strong) JVOFakeAudioDeviceMonitor *audioMonitor;
@property(nonatomic, strong) JVOFakePresenceMonitor *presenceMonitor;
@property(nonatomic, strong) JVOFakeAudioCapture *audioCapture;
@property(nonatomic, strong) JVOFakeCodexRunner *codexRunner;
@property(nonatomic, strong) NSMutableArray<JVOFakeWakeDetector *> *wakeDetectors;
@property(nonatomic, strong) NSMutableArray<JVOFakeSpeechEngine *> *speechEngines;
@property(nonatomic) NSUInteger audioFactoryCount;
@property(nonatomic, strong) JVOVoiceCoordinator *coordinator;
@end

@implementation JVOTestRig
- (instancetype)init {
    self = [super init];
    if (self) {
        _appDelegate = [[JVOAppDelegate alloc] init];
        _audioMonitor = [[JVOFakeAudioDeviceMonitor alloc] init];
        _presenceMonitor = [[JVOFakePresenceMonitor alloc] init];
        _presenceMonitor.testSnapshot = [[JVOPresenceSnapshot alloc]
            initWithDisplayAwake:YES
            sessionActive:YES
            physicalInputObserved:YES
            selectedMicrophoneConnected:YES
            reason:@"Ready"];
        _audioCapture = [[JVOFakeAudioCapture alloc] init];
        _codexRunner = [[JVOFakeCodexRunner alloc] init];
        _wakeDetectors = [NSMutableArray array];
        _speechEngines = [NSMutableArray array];
        __weak typeof(self) weakSelf = self;
        _coordinator = [[JVOVoiceCoordinator alloc]
            initWithAppDelegate:_appDelegate
            audioDeviceMonitor:_audioMonitor
            presenceMonitor:_presenceMonitor
            codexRunner:_codexRunner
            audioCaptureFactory:^id<JVOAudioCapturing>(NSString *deviceUID) {
                weakSelf.audioFactoryCount += 1;
                JVOAssert([deviceUID isEqualToString:@"test-g435"], @"Coordinator must pin selected microphone UID.");
                return weakSelf.audioCapture;
            }
            wakeDetectorFactory:^id<JVOWakeWordDetecting> {
                JVOFakeWakeDetector *detector = [[JVOFakeWakeDetector alloc] init];
                [weakSelf.wakeDetectors addObject:detector];
                return detector;
            }
            speechEngineFactory:^id<JVOSpeechTranscribing> {
                JVOFakeSpeechEngine *engine = [[JVOFakeSpeechEngine alloc] init];
                [weakSelf.speechEngines addObject:engine];
                return engine;
            }];
    }
    return self;
}
- (void)arm {
    [self.coordinator setListeningEnabled:YES];
    JVODrainMainQueue();
    JVODrainMainQueue();
}
- (JVOFakeSpeechEngine *)wake {
    JVOFakeWakeDetector *detector = self.wakeDetectors.lastObject;
    [detector fire];
    JVODrainMainQueue();
    return self.speechEngines.lastObject;
}
@end

static void TestWakeCommandDispatch(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    [rig arm];
    JVOAssert(rig.wakeDetectors.count == 1, @"Armed presence must start wake detection.");
    JVOFakeSpeechEngine *speech = [rig wake];
    [speech emit:@"Открой Spotify, готово" final:YES];
    JVODrainMainQueue();
    JVOAssert([rig.codexRunner.lastRequest.command isEqualToString:@"Открой Spotify,"],
              @"Stable end marker must dispatch the exact command without the marker.");
    JVOAssert([rig.codexRunner.lastRequest.workingDirectory hasSuffix:@"JarvisWorkspace"],
              @"Voice jobs must use the dedicated Jarvis workspace.");
    JVOAssert(speech.finishCount == 1, @"Dispatched speech capture must finish exactly once.");
    JVOAssert(rig.wakeDetectors.count == 2, @"Wake detection must re-arm while the job runs.");
    [rig.coordinator stop];
}

static void TestCancelUtterance(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    [rig arm];
    JVOFakeSpeechEngine *speech = [rig wake];
    [speech emit:@"отмена" final:NO];
    [speech emit:@"отмена" final:NO];
    JVODrainMainQueue();
    JVOAssert(rig.codexRunner.lastRequest == nil, @"A stable cancel utterance must not start Codex.");
    JVOAssert(speech.cancelCount == 1, @"Cancelled utterance must cancel recognition exactly once.");
    JVOAssert(rig.wakeDetectors.count == 2, @"Cancellation must re-arm wake detection.");
    [rig.coordinator stop];
}

static void TestSilenceFinalization(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    [rig arm];
    JVOFakeSpeechEngine *speech = [rig wake];
    [speech emit:@"Открой календарь" final:NO];
    JVODrainMainQueue();
    NSTimeInterval oldTime = NSProcessInfo.processInfo.systemUptime - 4.0;
    [rig.coordinator setValue:@(oldTime) forKey:@"latestTranscriptTime"];
    [rig.coordinator finalizeSilentCommandIfNeeded];
    JVOAssert([rig.codexRunner.lastRequest.command isEqualToString:@"Открой календарь"],
              @"Silence must dispatch the latest nonempty transcript.");
    [rig.coordinator stop];
}

static void TestPresencePauseReusesCapture(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    [rig arm];
    rig.presenceMonitor.testSnapshot = [[JVOPresenceSnapshot alloc]
        initWithDisplayAwake:NO
        sessionActive:YES
        physicalInputObserved:NO
        selectedMicrophoneConnected:YES
        reason:@"Display Sleeping"];
    rig.presenceMonitor.testHandler(rig.presenceMonitor.testSnapshot);
    JVODrainMainQueue();
    rig.presenceMonitor.testSnapshot = [[JVOPresenceSnapshot alloc]
        initWithDisplayAwake:YES
        sessionActive:YES
        physicalInputObserved:YES
        selectedMicrophoneConnected:YES
        reason:@"Ready"];
    rig.presenceMonitor.testHandler(rig.presenceMonitor.testSnapshot);
    JVODrainMainQueue();
    JVOAssert(rig.audioFactoryCount == 1,
              @"Presence pause must reuse the pinned capture instead of deallocating its engine.");
    JVOAssert(rig.audioCapture.stopCount == 1 && rig.audioCapture.startCount == 2,
              @"Presence pause must stop and restart the same capture exactly once.");
    [rig.coordinator stop];
}

static void TestStopCancelsActiveJob(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    [rig arm];
    JVOFakeSpeechEngine *speech = [rig wake];
    [speech emit:@"Проверь почту, выполняй" final:YES];
    JVODrainMainQueue();
    NSUUID *jobID = rig.codexRunner.jobID;
    [rig.coordinator stop];
    JVOAssert([rig.codexRunner.cancelledJobIDs containsObject:jobID],
              @"Stopping the coordinator must cancel every active Codex job.");
    JVOAssert(rig.audioCapture.stopCount == 1, @"Stopping must release audio capture.");
}

int main(void) {
    @autoreleasepool {
        TestWakeCommandDispatch();
        TestCancelUtterance();
        TestSilenceFinalization();
        TestPresencePauseReusesCapture();
        TestStopCancelsActiveJob();
        puts("VoiceCoordinatorTests: PASS");
    }
    return 0;
}
