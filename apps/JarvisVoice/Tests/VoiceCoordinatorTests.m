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

static void JVODrainSpeechCooldown(void) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.55]];
}

@interface JVOFakeAudioDeviceMonitor : NSObject <JVOAudioDeviceMonitoring>
@property(nonatomic, copy, nullable) NSString *selectedDeviceUID;
@property(nonatomic, copy) NSArray<JVOAudioInputDevice *> *availableInputDevices;
@property(nonatomic) BOOL selectedDeviceConnected;
@end
@implementation JVOFakeAudioDeviceMonitor
- (instancetype)init {
    self = [super init];
    if (self) {
        _selectedDeviceUID = @"test-g435";
        _selectedDeviceConnected = YES;
        _availableInputDevices = @[[[JVOAudioInputDevice alloc] initWithDeviceID:1
                                                                            UID:@"test-g435"
                                                                           name:@"Test Microphone"
                                                                  transportType:kAudioDeviceTransportTypeUSB]];
    }
    return self;
}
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
- (instancetype)initWithDeviceUID:(NSString *)deviceUID;
@end
@implementation JVOFakeAudioCapture
- (instancetype)initWithDeviceUID:(NSString *)deviceUID {
    self = [super init];
    if (self) { _selectedDeviceUID = [deviceUID copy]; }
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
@property(nonatomic) NSUInteger appendCount;
@end
@implementation JVOFakeWakeDetector
- (void)startWithWakeHandler:(JVOWakeHandler)wakeHandler errorHandler:(JVOErrorHandler)errorHandler {
    (void)errorHandler;
    self.wakeHandler = wakeHandler;
}
- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer {
    (void)buffer;
    self.appendCount += 1;
}
- (void)stop { self.stopCount += 1; self.wakeHandler = nil; }
- (void)fireWithInitialText:(NSString *)text final:(BOOL)isFinal {
    if (self.wakeHandler) { self.wakeHandler(text, isFinal); }
}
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

@interface JVOFakeCommandAudioTranscriber : NSObject <JVOCommandAudioTranscribing>
@property(nonatomic, getter=isAvailable) BOOL available;
@property(nonatomic, copy, nullable) NSString *transcript;
@property(nonatomic) NSUInteger appendCount;
@property(nonatomic, strong, nullable) NSError *error;
@property(nonatomic) NSUInteger beginCount;
@property(nonatomic) NSUInteger finishCount;
@property(nonatomic) NSUInteger cancelCount;
@property(nonatomic) NSUInteger stopCount;
@property(nonatomic) BOOL autoComplete;
@property(nonatomic, copy, nullable) JVOCommandAudioTranscriptionHandler pendingCompletion;
- (void)completePending;
@end
@implementation JVOFakeCommandAudioTranscriber
- (instancetype)init {
    self = [super init];
    if (self) {
        _available = YES;
        _autoComplete = YES;
    }
    return self;
}
- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer {
    (void)buffer;
    self.appendCount += 1;
}
- (void)beginCommand { self.beginCount += 1; }
- (void)finishCommandWithCompletion:(JVOCommandAudioTranscriptionHandler)completion {
    self.finishCount += 1;
    self.pendingCompletion = completion;
    if (self.autoComplete) {
        [self completePending];
    }
}
- (void)completePending {
    JVOCommandAudioTranscriptionHandler completion = self.pendingCompletion;
    self.pendingCompletion = nil;
    if (completion != nil) {
        completion(self.transcript, self.error);
    }
}
- (void)cancelCommand { self.cancelCount += 1; }
- (void)stop { self.stopCount += 1; }
@end

@interface JVOFakeTextSpeaker : NSObject <JVOTextSpeaking>
@property(nonatomic, getter=isSpeaking) BOOL speaking;
@property(nonatomic) BOOL autoComplete;
@property(nonatomic, copy, nullable) JVOSpeechOutputCompletion activeCompletion;
@property(nonatomic, strong) NSMutableArray<NSString *> *spokenTexts;
- (void)finishSpeaking;
@end
@implementation JVOFakeTextSpeaker
- (instancetype)init {
    self = [super init];
    if (self) {
        _spokenTexts = [NSMutableArray array];
        _autoComplete = YES;
    }
    return self;
}
- (void)speakText:(NSString *)text completion:(JVOSpeechOutputCompletion)completion {
    [self.spokenTexts addObject:text];
    self.speaking = YES;
    self.activeCompletion = completion;
    if (self.autoComplete) {
        [self finishSpeaking];
    }
}
- (void)finishSpeaking {
    self.speaking = NO;
    JVOSpeechOutputCompletion completion = self.activeCompletion;
    self.activeCompletion = nil;
    if (completion != nil) { completion(YES); }
}
- (void)stop {
    self.speaking = NO;
    self.activeCompletion = nil;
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

@interface JVOFakeAppDelegate : JVOAppDelegate
@end

@implementation JVOFakeAppDelegate
- (void)showNotificationWithTitle:(NSString *)title body:(NSString *)body {
    (void)title;
    (void)body;
}
@end

@interface JVOTestRig : NSObject
@property(nonatomic, strong) JVOAppDelegate *appDelegate;
@property(nonatomic, strong) JVOFakeAudioDeviceMonitor *audioMonitor;
@property(nonatomic, strong) JVOFakePresenceMonitor *presenceMonitor;
@property(nonatomic, strong) JVOFakeAudioCapture *audioCapture;
@property(nonatomic, strong) NSMutableDictionary<NSString *, JVOFakeAudioCapture *> *audioCaptures;
@property(nonatomic, strong) JVOFakeCodexRunner *codexRunner;
@property(nonatomic, strong) NSMutableArray<JVOFakeWakeDetector *> *wakeDetectors;
@property(nonatomic, strong) NSMutableArray<JVOFakeSpeechEngine *> *speechEngines;
@property(nonatomic, strong) JVOFakeCommandAudioTranscriber *commandTranscriber;
@property(nonatomic, strong) JVOFakeTextSpeaker *textSpeaker;
@property(nonatomic) NSUInteger audioFactoryCount;
@property(nonatomic, strong) JVOVoiceCoordinator *coordinator;
@end

@implementation JVOTestRig
- (instancetype)init {
    self = [super init];
    if (self) {
        _appDelegate = [[JVOFakeAppDelegate alloc] init];
        _audioMonitor = [[JVOFakeAudioDeviceMonitor alloc] init];
        _presenceMonitor = [[JVOFakePresenceMonitor alloc] init];
        _presenceMonitor.testSnapshot = [[JVOPresenceSnapshot alloc]
            initWithDisplayAwake:YES
            sessionActive:YES
            physicalInputObserved:YES
            selectedMicrophoneConnected:YES
            reason:@"Ready"];
        _audioCaptures = [NSMutableDictionary dictionary];
        _codexRunner = [[JVOFakeCodexRunner alloc] init];
        _wakeDetectors = [NSMutableArray array];
        _speechEngines = [NSMutableArray array];
        _commandTranscriber = [[JVOFakeCommandAudioTranscriber alloc] init];
        _textSpeaker = [[JVOFakeTextSpeaker alloc] init];
        __weak typeof(self) weakSelf = self;
        _coordinator = [[JVOVoiceCoordinator alloc]
            initWithAppDelegate:_appDelegate
            audioDeviceMonitor:_audioMonitor
            presenceMonitor:_presenceMonitor
            codexRunner:_codexRunner
            audioCaptureFactory:^id<JVOAudioCapturing>(NSString *deviceUID) {
                weakSelf.audioFactoryCount += 1;
                JVOFakeAudioCapture *capture =
                    [[JVOFakeAudioCapture alloc] initWithDeviceUID:deviceUID];
                weakSelf.audioCaptures[deviceUID] = capture;
                if ([deviceUID isEqualToString:@"test-g435"]) {
                    weakSelf.audioCapture = capture;
                }
                return capture;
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
            }
            commandAudioTranscriber:_commandTranscriber
                         textSpeaker:_textSpeaker];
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
    [detector fireWithInitialText:@"" final:NO];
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
    JVODrainSpeechCooldown();
    JVOAssert([rig.codexRunner.lastRequest.command isEqualToString:@"Открой Spotify,"],
              @"Stable end marker must dispatch the exact command without the marker.");
    JVOAssert([rig.codexRunner.lastRequest.workingDirectory hasSuffix:@"JarvisWorkspace"],
              @"Voice jobs must use the dedicated Jarvis workspace.");
    JVOAssert(speech.finishCount == 1, @"Dispatched speech capture must finish exactly once.");
    JVOAssert(rig.wakeDetectors.count == 2, @"Wake detection must re-arm while the job runs.");
    [rig.coordinator stop];
}

static void TestContinuousWakeCommandDispatch(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    [rig arm];
    JVOFakeWakeDetector *detector = rig.wakeDetectors.lastObject;
    [detector fireWithInitialText:@"Открой Spotify, конец" final:YES];
    JVODrainMainQueue();
    JVOAssert([rig.codexRunner.lastRequest.command isEqualToString:@"Открой Spotify,"],
              @"A command spoken in the wake utterance must dispatch without a second transcript.");
    JVOAssert(rig.speechEngines.lastObject.finishCount == 1,
              @"Continuous wake command must close the newly prepared command recognizer.");
    [rig.coordinator stop];
}

static void TestLocalTranscriptionOverridesAppleFallback(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    rig.commandTranscriber.transcript = @"Hi Jarvis, закрой Spotify, конец";
    [rig arm];
    JVOFakeSpeechEngine *speech = [rig wake];
    [speech emit:@"открой Spotify, конец" final:YES];
    JVODrainMainQueue();
    JVOAssert([rig.codexRunner.lastRequest.command isEqualToString:@"закрой Spotify,"],
              @"Local Whisper must replace the Apple fallback with the complete command.");
    JVOAssert(rig.commandTranscriber.beginCount == 1 &&
                  rig.commandTranscriber.finishCount == 1,
              @"Exactly one local transcription must run for one command.");
    [rig.coordinator stop];
}

static void TestPresenceLossSuppressesLateLocalTranscript(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    rig.commandTranscriber.autoComplete = NO;
    rig.commandTranscriber.transcript = @"Hi Jarvis, late command, done";
    [rig arm];
    JVOFakeSpeechEngine *speech = [rig wake];
    [speech emit:@"fallback command, done" final:YES];
    JVODrainMainQueue();
    JVOAssert(rig.codexRunner.lastRequest == nil,
              @"Codex must wait for the pending local transcript.");
    rig.presenceMonitor.testSnapshot = [[JVOPresenceSnapshot alloc]
        initWithDisplayAwake:NO
        sessionActive:YES
        physicalInputObserved:NO
        selectedMicrophoneConnected:YES
        reason:@"Display Sleeping"];
    rig.presenceMonitor.testHandler(rig.presenceMonitor.testSnapshot);
    JVODrainMainQueue();
    [rig.commandTranscriber completePending];
    JVODrainMainQueue();
    JVOAssert(rig.codexRunner.lastRequest == nil,
              @"Presence loss must suppress a late local transcription result.");
    JVOAssert(rig.commandTranscriber.cancelCount > 0,
              @"Presence loss must cancel command-audio transcription.");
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

static void TestSpeechOutputSuppressesMicrophoneLoop(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    rig.textSpeaker.autoComplete = NO;
    [rig arm];
    JVOFakeWakeDetector *initialDetector = rig.wakeDetectors.lastObject;
    JVOFakeSpeechEngine *speech = [rig wake];
    [speech emit:@"Открой Spotify, конец" final:YES];
    JVODrainMainQueue();
    JVOAssert(rig.textSpeaker.isSpeaking,
              @"Action acknowledgement must keep speech output active.");
    JVOAssert(rig.wakeDetectors.count == 1,
              @"Wake detection must remain paused while TTS is speaking.");
    JVOAssert([[rig.coordinator valueForKey:@"activeAudioDeviceUID"]
                  isEqualToString:@"test-g435"],
              @"The TTS loop test must inject audio through the active microphone.");

    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:16000
                                                                          channels:1];
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format
                                                            frameCapacity:160];
    buffer.frameLength = 160;
    rig.audioCapture.bufferHandler(buffer, nil);
    JVOAssert(initialDetector.appendCount == 0 &&
                  rig.commandTranscriber.appendCount == 0,
              @"TTS audio must not enter wake detection or local command capture.");

    [rig.textSpeaker finishSpeaking];
    JVOAssert(rig.wakeDetectors.count == 1,
              @"Wake detection must wait for the acoustic cooldown.");
    JVODrainSpeechCooldown();
    JVOAssert(rig.wakeDetectors.count == 2,
              @"Wake detection must resume after TTS completion and cooldown.");
    [rig.coordinator stop];
}

static void TestQuestionAnswerIsSpoken(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id previous = [defaults objectForKey:JVOSpeakResponseContentDefaultsKey];
    [defaults setBool:YES forKey:JVOSpeakResponseContentDefaultsKey];
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    [rig arm];
    JVOFakeSpeechEngine *speech = [rig wake];
    [speech emit:@"Какой сегодня день, конец" final:YES];
    JVODrainMainQueue();
    JVOAssert(rig.codexRunner.lastRequest != nil,
              @"A spoken question must start a provider request.");
    JVOJobEvent *event = [[JVOJobEvent alloc] initWithState:JVOJobStateCompleted
                                                  threadID:@"question-thread"
                                                   message:@"Сегодня суббота."
                                                 timestamp:NSDate.date];
    rig.codexRunner.eventHandler(rig.codexRunner.jobID, event);
    JVODrainMainQueue();
    JVOAssert([rig.textSpeaker.spokenTexts.lastObject isEqualToString:@"Сегодня суббота."],
              @"A completed question must speak the provider answer.");
    [rig.coordinator stop];
    if (previous != nil) {
        [defaults setObject:previous forKey:JVOSpeakResponseContentDefaultsKey];
    } else {
        [defaults removeObjectForKey:JVOSpeakResponseContentDefaultsKey];
    }
}


static AVAudioPCMBuffer *JVOTestFloatBuffer(float amplitude) {
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:16000
                                                                          channels:1];
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format
                                                            frameCapacity:256];
    buffer.frameLength = 256;
    for (AVAudioFrameCount index = 0; index < buffer.frameLength; index++) {
        buffer.floatChannelData[0][index] = amplitude;
    }
    return buffer;
}

static void TestMultipleMicrophonesAndAutomaticSwitching(void) {
    JVOTestRig *rig = [[JVOTestRig alloc] init];
    rig.audioMonitor.availableInputDevices = @[
        [[JVOAudioInputDevice alloc] initWithDeviceID:1
                                                 UID:@"test-g435"
                                                name:@"USB Headset"
                                       transportType:kAudioDeviceTransportTypeUSB],
        [[JVOAudioInputDevice alloc] initWithDeviceID:2
                                                 UID:@"builtin"
                                                name:@"Built-in Microphone"
                                       transportType:kAudioDeviceTransportTypeBuiltIn],
        [[JVOAudioInputDevice alloc] initWithDeviceID:3
                                                 UID:@"bluetooth"
                                                name:@"Bluetooth Headset"
                                       transportType:kAudioDeviceTransportTypeBluetooth],
    ];
    [rig arm];
    JVOAssert(rig.audioFactoryCount == 2 &&
                  rig.audioCaptures[@"test-g435"] != nil &&
                  rig.audioCaptures[@"builtin"] != nil &&
                  rig.audioCaptures[@"bluetooth"] == nil,
              @"All non-Bluetooth physical microphones must be monitored concurrently.");
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
    rig.audioCaptures[@"test-g435"].bufferHandler(JVOTestFloatBuffer(0.0), nil);
    rig.audioCaptures[@"builtin"].bufferHandler(JVOTestFloatBuffer(0.25), nil);
    JVODrainMainQueue();
    JVOAssert([[rig.coordinator valueForKey:@"activeAudioDeviceUID"]
                  isEqualToString:@"builtin"],
              @"Speech energy on another microphone must switch the active source.");
    NSUInteger appendCount = rig.commandTranscriber.appendCount;
    rig.audioCaptures[@"builtin"].bufferHandler(JVOTestFloatBuffer(0.25), nil);
    JVOAssert(rig.commandTranscriber.appendCount == appendCount + 1,
              @"Only the selected active microphone must feed recognition.");
    [rig.coordinator stop];
}

int main(void) {
    @autoreleasepool {
        TestWakeCommandDispatch();
        TestLocalTranscriptionOverridesAppleFallback();
        TestPresenceLossSuppressesLateLocalTranscript();
        TestCancelUtterance();
        TestContinuousWakeCommandDispatch();
        TestSilenceFinalization();
        TestPresencePauseReusesCapture();
        TestStopCancelsActiveJob();
        TestSpeechOutputSuppressesMicrophoneLoop();
        TestQuestionAnswerIsSpoken();
        TestMultipleMicrophonesAndAutomaticSwitching();
        puts("VoiceCoordinatorTests: PASS");
    }
    return 0;
}
