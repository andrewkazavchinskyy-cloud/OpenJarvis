#import "JVOVoiceCoordinator.h"

#import "JVOAppDelegate.h"
#import "JVOAppleSpeechEngine.h"
#import "JVOAudioCapture.h"
#import "JVOAudioDeviceMonitor.h"
#import "JVOCodexBroker.h"
#import "JVOCommandFinalizer.h"
#import "JVOModelRouter.h"
#import "JVOPresenceMonitor.h"
#import "JVOWakePhraseDetector.h"

static const NSTimeInterval JVOCommandSilenceInterval = 3.0;
static const NSTimeInterval JVOSpeechRetryInterval = 5.0;

@interface JVOVoiceCoordinator ()
@property(nonatomic, weak) JVOAppDelegate *appDelegate;
@property(nonatomic, strong) id<JVOAudioDeviceMonitoring> audioDeviceMonitor;
@property(nonatomic, strong) id<JVOPresenceMonitoring> presenceMonitor;
@property(nonatomic, strong) id<JVOCodexRunning> codexRunner;
@property(nonatomic, copy) JVOAudioCaptureFactory audioCaptureFactory;
@property(nonatomic, copy) JVOWakeDetectorFactory wakeDetectorFactory;
@property(nonatomic, copy) JVOSpeechEngineFactory speechEngineFactory;
@property(nonatomic, strong, nullable) id<JVOAudioCapturing> audioCapture;
@property(nonatomic, strong) NSMutableArray<id<JVOAudioCapturing>> *retiredAudioCaptures;
@property(nonatomic) BOOL audioCaptureRunning;
@property(nonatomic, strong, nullable) id<JVOWakeWordDetecting> wakeDetector;
@property(nonatomic, strong, nullable) id<JVOSpeechTranscribing> commandSpeechEngine;
@property(nonatomic, strong) JVOCommandFinalizer *commandFinalizer;
@property(nonatomic, strong, nullable) dispatch_source_t silenceTimer;
@property(nonatomic, strong) NSMutableDictionary<NSUUID *, NSString *> *activeJobs;
@property(nonatomic, strong) NSMutableArray<NSUUID *> *jobOrder;
@property(nonatomic, copy) NSString *latestTranscript;
@property(nonatomic, copy) NSString *previousTranscript;
@property(nonatomic) NSUInteger repeatedTranscriptCount;
@property(nonatomic) NSTimeInterval latestTranscriptTime;
@property(nonatomic) BOOL listenerEnabled;
@property(nonatomic) BOOL capturingCommand;
@property(nonatomic) BOOL stopped;
@end

@implementation JVOVoiceCoordinator

- (instancetype)initWithAppDelegate:(JVOAppDelegate *)appDelegate {
    JVOAudioDeviceMonitor *audioDeviceMonitor = [[JVOAudioDeviceMonitor alloc] init];
    JVOPresenceMonitor *presenceMonitor = [[JVOPresenceMonitor alloc]
        initWithAudioDeviceMonitor:audioDeviceMonitor];
    return [self initWithAppDelegate:appDelegate
                 audioDeviceMonitor:audioDeviceMonitor
                    presenceMonitor:presenceMonitor
                        codexRunner:[[JVOCodexBroker alloc] init]
                audioCaptureFactory:^id<JVOAudioCapturing>(NSString *deviceUID) {
                    return [[JVOAudioCapture alloc] initWithDeviceUID:deviceUID];
                }
                wakeDetectorFactory:^id<JVOWakeWordDetecting> {
                    return [[JVOWakePhraseDetector alloc] init];
                }
                 speechEngineFactory:^id<JVOSpeechTranscribing> {
                    return [[JVOAppleSpeechEngine alloc] init];
                }];
}

- (instancetype)initWithAppDelegate:(JVOAppDelegate *)appDelegate
                 audioDeviceMonitor:(id<JVOAudioDeviceMonitoring>)audioDeviceMonitor
                    presenceMonitor:(id<JVOPresenceMonitoring>)presenceMonitor
                        codexRunner:(id<JVOCodexRunning>)codexRunner
                audioCaptureFactory:(JVOAudioCaptureFactory)audioCaptureFactory
                wakeDetectorFactory:(JVOWakeDetectorFactory)wakeDetectorFactory
                 speechEngineFactory:(JVOSpeechEngineFactory)speechEngineFactory {
    NSParameterAssert(appDelegate != nil);
    NSParameterAssert(audioDeviceMonitor != nil);
    NSParameterAssert(presenceMonitor != nil);
    NSParameterAssert(codexRunner != nil);
    NSParameterAssert(audioCaptureFactory != nil);
    NSParameterAssert(wakeDetectorFactory != nil);
    NSParameterAssert(speechEngineFactory != nil);
    self = [super init];
    if (self) {
        _appDelegate = appDelegate;
        _audioDeviceMonitor = audioDeviceMonitor;
        _presenceMonitor = presenceMonitor;
        _codexRunner = codexRunner;
        _audioCaptureFactory = [audioCaptureFactory copy];
        _wakeDetectorFactory = [wakeDetectorFactory copy];
        _speechEngineFactory = [speechEngineFactory copy];
        _commandFinalizer = [[JVOCommandFinalizer alloc]
            initWithSilenceInterval:JVOCommandSilenceInterval];
        _activeJobs = [NSMutableDictionary dictionary];
        _jobOrder = [NSMutableArray array];
        _retiredAudioCaptures = [NSMutableArray array];
        _latestTranscript = @"";
        _previousTranscript = @"";
    }
    return self;
}

- (void)setListeningEnabled:(BOOL)enabled {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.stopped || self.listenerEnabled == enabled) {
            return;
        }
        self.listenerEnabled = enabled;
        if (!enabled) {
            [self.presenceMonitor stop];
            [self stopVoicePath];
            self.appDelegate.statusTitle = @"Paused";
            return;
        }
        self.appDelegate.statusTitle = @"Waiting for Local Presence";
        __weak typeof(self) weakSelf = self;
        [self.presenceMonitor startWithHandler:^(JVOPresenceSnapshot *snapshot) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf handlePresenceSnapshot:snapshot];
            });
        }];
    });
}

- (void)handlePresenceSnapshot:(JVOPresenceSnapshot *)snapshot {
    if (!self.listenerEnabled || self.stopped) {
        return;
    }
    if (!snapshot.isArmed) {
        [self stopVoicePath];
        self.appDelegate.statusTitle = snapshot.reason.length > 0
            ? snapshot.reason : @"Waiting for Local Presence";
        return;
    }
    if (!self.audioCaptureRunning && ![self startAudioCapture]) {
        return;
    }
    if (!self.capturingCommand && self.wakeDetector == nil) {
        [self startWakeDetection];
    }
}

- (BOOL)startAudioCapture {
    NSString *deviceUID = self.audioDeviceMonitor.selectedDeviceUID;
    if (deviceUID.length == 0) {
        self.appDelegate.statusTitle = @"G435 USB Microphone Missing";
        return NO;
    }
    id<JVOAudioCapturing> capture = self.audioCapture;
    if (capture != nil && ![capture.selectedDeviceUID isEqualToString:deviceUID]) {
        if (self.audioCaptureRunning) {
            [capture stop];
            self.audioCaptureRunning = NO;
        }
        [self.retiredAudioCaptures addObject:capture];
        self.audioCapture = nil;
        capture = nil;
    }
    __weak typeof(self) weakSelf = self;
    if (capture == nil) {
        NSUInteger reusableIndex = [self.retiredAudioCaptures
            indexOfObjectPassingTest:^BOOL(id<JVOAudioCapturing> candidate, NSUInteger index, BOOL *stop) {
                (void)index;
                (void)stop;
                return [candidate.selectedDeviceUID isEqualToString:deviceUID];
            }];
        if (reusableIndex != NSNotFound) {
            capture = self.retiredAudioCaptures[reusableIndex];
            [self.retiredAudioCaptures removeObjectAtIndex:reusableIndex];
            self.audioCapture = capture;
        }
    }
    if (capture == nil) {
        capture = self.audioCaptureFactory(deviceUID);
        self.audioCapture = capture;
        if ([capture respondsToSelector:@selector(setErrorHandler:)]) {
            [(id)capture setErrorHandler:^(NSError *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf handleVoiceError:error];
                });
            }];
        }
    }
    NSError *error = nil;
    BOOL started = [capture startWithBufferHandler:^(AVAudioPCMBuffer *buffer, AVAudioTime *time) {
        (void)time;
        [weakSelf consumeAudioBuffer:buffer];
    } error:&error];
    if (!started) {
        [self handleVoiceError:error ?: [NSError errorWithDomain:@"JarvisVoice"
                                                             code:1
                                                         userInfo:@{NSLocalizedDescriptionKey: @"Microphone could not start."}]];
        return NO;
    }
    self.audioCaptureRunning = YES;
    return YES;
}

- (void)consumeAudioBuffer:(AVAudioPCMBuffer *)buffer {
    id<JVOWakeWordDetecting> wakeDetector = nil;
    id<JVOSpeechTranscribing> commandEngine = nil;
    @synchronized (self) {
        if (self.capturingCommand) {
            commandEngine = self.commandSpeechEngine;
        } else {
            wakeDetector = self.wakeDetector;
        }
    }
    if (commandEngine != nil) {
        [commandEngine appendAudioBuffer:buffer];
    } else if (wakeDetector != nil) {
        [wakeDetector appendAudioBuffer:buffer];
    }
}
- (void)transitionToWakeDetector:(nullable id<JVOWakeWordDetecting>)wakeDetector
                   commandEngine:(nullable id<JVOSpeechTranscribing>)commandEngine
                       capturing:(BOOL)capturing {
    @synchronized (self) {
        self.wakeDetector = wakeDetector;
        self.commandSpeechEngine = commandEngine;
        self.capturingCommand = capturing;
    }
}


- (void)startWakeDetection {
    if (!self.listenerEnabled || !self.presenceMonitor.currentSnapshot.isArmed || self.wakeDetector != nil) {
        return;
    }
    id<JVOWakeWordDetecting> detector = self.wakeDetectorFactory();
    self.appDelegate.statusTitle = self.activeJobs.count > 0
        ? [NSString stringWithFormat:@"Ready · %lu Running", (unsigned long)self.activeJobs.count]
        : @"Ready";
    __weak typeof(self) weakSelf = self;
    [detector startWithWakeHandler:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf beginCommandCapture];
        });
    } errorHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf handleVoiceError:error];
        });
    }];
    [self transitionToWakeDetector:detector commandEngine:nil capturing:NO];
}

- (void)beginCommandCapture {
    if (self.capturingCommand || !self.listenerEnabled || !self.presenceMonitor.currentSnapshot.isArmed) {
        return;
    }
    id<JVOWakeWordDetecting> detector = self.wakeDetector;
    [detector stop];
    self.latestTranscript = @"";
    self.previousTranscript = @"";
    self.repeatedTranscriptCount = 0;
    self.latestTranscriptTime = NSProcessInfo.processInfo.systemUptime;
    [self.commandFinalizer reset];
    self.appDelegate.statusTitle = @"Listening";
    NSBeep();

    id<JVOSpeechTranscribing> speechEngine = self.speechEngineFactory();
    __weak typeof(self) weakSelf = self;
    [speechEngine startWithTranscriptHandler:^(NSString *text, BOOL isFinal) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf handleTranscript:text isFinal:isFinal];
        });
    } errorHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf handleVoiceError:error];
        });
    }];
    [self transitionToWakeDetector:nil commandEngine:speechEngine capturing:YES];
    [self startSilenceTimer];
}

- (void)handleTranscript:(NSString *)text isFinal:(BOOL)isFinal {
    if (!self.capturingCommand || text.length == 0) {
        return;
    }
    self.latestTranscript = text;
    self.latestTranscriptTime = NSProcessInfo.processInfo.systemUptime;
    if ([text isEqualToString:self.previousTranscript]) {
        self.repeatedTranscriptCount += 1;
    } else {
        self.previousTranscript = text;
        self.repeatedTranscriptCount = 1;
    }
    NSString *normalized = [JVOWakePhraseDetector normalizedTranscript:text];
    BOOL stable = isFinal || self.repeatedTranscriptCount >= 2;
    if (stable && ([normalized isEqualToString:@"отмена"] || [normalized isEqualToString:@"cancel"])) {
        [self cancelCommandCaptureWithStatus:@"Ready"];
        return;
    }
    if (!stable) {
        return;
    }
    NSString *command = [self.commandFinalizer updateTranscript:text atTime:self.latestTranscriptTime];
    if (command.length > 0) {
        [self dispatchCommand:command];
    }
}

- (void)startSilenceTimer {
    [self stopSilenceTimer];
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                      dispatch_get_main_queue());
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                              (uint64_t)(0.25 * NSEC_PER_SEC),
                              (uint64_t)(0.05 * NSEC_PER_SEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        [weakSelf finalizeSilentCommandIfNeeded];
    });
    self.silenceTimer = timer;
    dispatch_resume(timer);
}

- (void)finalizeSilentCommandIfNeeded {
    if (!self.capturingCommand || self.latestTranscript.length == 0) {
        return;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - self.latestTranscriptTime < JVOCommandSilenceInterval) {
        return;
    }
    NSString *command = [self.commandFinalizer updateTranscript:self.latestTranscript
                                                          atTime:self.latestTranscriptTime];
    if (command.length == 0) {
        command = [self.commandFinalizer finalizeIfSilentAtTime:now];
    }
    if (command.length > 0) {
        [self dispatchCommand:command];
    }
}

- (void)dispatchCommand:(NSString *)command {
    if (!self.capturingCommand || command.length == 0) {
        return;
    }
    id<JVOSpeechTranscribing> speechEngine = self.commandSpeechEngine;
    [self transitionToWakeDetector:nil commandEngine:nil capturing:NO];
    [self stopSilenceTimer];
    [speechEngine finish];
    self.appDelegate.statusTitle = @"Starting Agent";

    NSString *workspace = [NSHomeDirectory() stringByAppendingPathComponent:@"JarvisWorkspace"];
    NSError *directoryError = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:workspace
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:&directoryError]) {
        [self handleVoiceError:directoryError];
        return;
    }
    JVOModelRoute *route = [JVOModelRouter routeForCommand:command];
    JVOCommandRequest *request = [[JVOCommandRequest alloc]
        initWithCommand:command
        workingDirectory:workspace
        model:route.model
        reasoningEffort:route.reasoningEffort];
    __weak typeof(self) weakSelf = self;
    NSError *error = nil;
    NSUUID *jobID = [self.codexRunner startRequest:request eventHandler:^(NSUUID *eventJobID,
                                                                         JVOJobEvent *event) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf handleJobEvent:event forJobID:eventJobID];
        });
    } error:&error];
    if (jobID == nil) {
        [self handleVoiceError:error ?: [NSError errorWithDomain:@"JarvisVoice"
                                                             code:2
                                                         userInfo:@{NSLocalizedDescriptionKey: @"Codex could not start."}]];
        return;
    }
    NSString *title = command.length > 60
        ? [[command substringToIndex:60] stringByAppendingString:@"…"] : command;
    self.activeJobs[jobID] = title;
    [self.jobOrder addObject:jobID];
    [self updateJobsUI];
    [self startWakeDetection];
}

- (void)handleJobEvent:(JVOJobEvent *)event forJobID:(NSUUID *)jobID {
    BOOL terminal = event.state == JVOJobStateCompleted || event.state == JVOJobStateFailed ||
                    event.state == JVOJobStateCancelled;
    if (terminal) {
        NSString *title = self.activeJobs[jobID] ?: @"Voice task";
        [self.activeJobs removeObjectForKey:jobID];
        [self.jobOrder removeObject:jobID];
        NSString *body = event.message.length > 0 ? event.message : title;
        NSString *notificationTitle = event.state == JVOJobStateCompleted
            ? @"Jarvis completed" : @"Jarvis task ended";
        [self.appDelegate showNotificationWithTitle:notificationTitle body:body];
    }
    [self updateJobsUI];
}

- (void)updateJobsUI {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (NSUUID *jobID in self.jobOrder) {
        NSString *title = self.activeJobs[jobID];
        if (title != nil) {
            [titles addObject:title];
        }
    }
    self.appDelegate.activeJobTitles = titles;
    self.appDelegate.stopCurrentTaskEnabled = titles.count > 0;
    if (!self.capturingCommand && self.wakeDetector != nil) {
        self.appDelegate.statusTitle = titles.count > 0
            ? [NSString stringWithFormat:@"Ready · %lu Running", (unsigned long)titles.count]
            : @"Ready";
    }
}

- (void)stopCurrentJob {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSUUID *jobID = self.jobOrder.lastObject;
        if (jobID != nil) {
            [self.codexRunner cancelJob:jobID];
        }
    });
}

- (void)cancelCommandCaptureWithStatus:(NSString *)status {
    id<JVOSpeechTranscribing> speechEngine = self.commandSpeechEngine;
    [self transitionToWakeDetector:nil commandEngine:nil capturing:NO];
    [self stopSilenceTimer];
    [speechEngine cancel];
    [self.commandFinalizer reset];
    self.appDelegate.statusTitle = status;
    [self startWakeDetection];
}

- (void)handleVoiceError:(NSError *)error {
    [self stopVoicePath];
    BOOL defaultInputRequired = [error.domain isEqualToString:JVOAudioCaptureErrorDomain] &&
        error.code == JVOAudioCaptureErrorDefaultDeviceRequired;
    self.appDelegate.statusTitle = defaultInputRequired ? @"Set G435 as Default Input" : @"Voice Error";
    [self.appDelegate showNotificationWithTitle:@"Jarvis Voice Error"
                                           body:error.localizedDescription ?: @"Voice input failed."];
    BOOL permanentFailure = defaultInputRequired ||
        ([error.domain isEqualToString:JVOAppleSpeechEngineErrorDomain] &&
         (error.code == JVOAppleSpeechEngineErrorAuthorizationDenied ||
          error.code == JVOAppleSpeechEngineErrorOnDeviceRecognitionUnavailable));
    if (!permanentFailure && self.listenerEnabled && !self.stopped) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(JVOSpeechRetryInterval * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (self.listenerEnabled && self.presenceMonitor.currentSnapshot.isArmed) {
                [self handlePresenceSnapshot:self.presenceMonitor.currentSnapshot];
            }
        });
    }
}

- (void)stopVoicePath {
    id<JVOWakeWordDetecting> wakeDetector = self.wakeDetector;
    id<JVOSpeechTranscribing> speechEngine = self.commandSpeechEngine;
    [self transitionToWakeDetector:nil commandEngine:nil capturing:NO];
    [self stopSilenceTimer];
    [wakeDetector stop];
    [speechEngine cancel];
    if (self.audioCaptureRunning) {
        [self.audioCapture stop];
        self.audioCaptureRunning = NO;
    }
    [self.commandFinalizer reset];
}

- (void)stopSilenceTimer {
    if (self.silenceTimer != nil) {
        dispatch_source_cancel(self.silenceTimer);
        self.silenceTimer = nil;
    }
}

- (void)stop {
    void (^stopBlock)(void) = ^{
        if (self.stopped) {
            return;
        }
        self.stopped = YES;
        [self.presenceMonitor stop];
        [self stopVoicePath];
        for (NSUUID *jobID in [self.jobOrder copy]) {
            [self.codexRunner cancelJob:jobID];
        }
    };
    if (NSThread.isMainThread) {
        stopBlock();
    } else {
        dispatch_sync(dispatch_get_main_queue(), stopBlock);
    }
}

@end
