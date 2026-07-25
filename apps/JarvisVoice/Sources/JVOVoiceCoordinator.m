#import "JVOVoiceCoordinator.h"

#import "JVOAppDelegate.h"
#import "JVOAppleSpeechEngine.h"
#import "JVOAudioCapture.h"
#import "JVOAudioDeviceMonitor.h"
#import "JVOCodexBroker.h"
#import "JVOCommandFinalizer.h"
#import "JVOCommandClassifier.h"
#import "JVOConversationStore.h"
#import "JVOModelRouter.h"
#import "JVOLocalWhisperTranscriber.h"
#import "JVOPresenceMonitor.h"
#import "JVORoutedAgentRunner.h"
#import "JVOWakePhraseDetector.h"
#import "JVOTextSpeaker.h"
#import <math.h>
#import <os/log.h>

static os_log_t JVOVoiceLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.andrej.jarvisvoice", "voice");
    });
    return log;
}


static const NSTimeInterval JVOCommandSilenceInterval = 3.0;
static const NSTimeInterval JVOSpeechRetryInterval = 5.0;
NSString *const JVOShowNotificationContentDefaultsKey = @"JVOShowNotificationContent";
NSString *const JVOSpeakResponseContentDefaultsKey = @"JVOSpeakResponseContent";

static BOOL JVOTextContainsCyrillic(NSString *text) {
    return [text rangeOfString:@"[\\p{Cyrillic}]"
                      options:NSRegularExpressionSearch].location != NSNotFound;
}

static double JVOAudioBufferRMS(AVAudioPCMBuffer *buffer) {
    AVAudioFrameCount frameCount = MIN(buffer.frameLength, (AVAudioFrameCount)256);
    if (frameCount == 0 || buffer.format.channelCount == 0) {
        return 0.0;
    }
    double sum = 0.0;
    if (buffer.format.commonFormat == AVAudioPCMFormatFloat32 &&
        buffer.floatChannelData != NULL) {
        const float *samples = buffer.floatChannelData[0];
        for (AVAudioFrameCount index = 0; index < frameCount; index++) {
            double sample = samples[index];
            sum += sample * sample;
        }
    } else if (buffer.format.commonFormat == AVAudioPCMFormatInt16 &&
               buffer.int16ChannelData != NULL) {
        const int16_t *samples = buffer.int16ChannelData[0];
        for (AVAudioFrameCount index = 0; index < frameCount; index++) {
            double sample = samples[index] / 32768.0;
            sum += sample * sample;
        }
    } else if (buffer.format.commonFormat == AVAudioPCMFormatInt32 &&
               buffer.int32ChannelData != NULL) {
        const int32_t *samples = buffer.int32ChannelData[0];
        for (AVAudioFrameCount index = 0; index < frameCount; index++) {
            double sample = samples[index] / 2147483648.0;
            sum += sample * sample;
        }
    } else {
        return 0.0;
    }
    return sqrt(sum / frameCount);
}

@interface JVOVoiceCoordinator ()
@property(nonatomic, weak) JVOAppDelegate *appDelegate;
@property(nonatomic, strong) id<JVOAudioDeviceMonitoring> audioDeviceMonitor;
@property(nonatomic, strong) id<JVOPresenceMonitoring> presenceMonitor;
@property(nonatomic, strong) id<JVOCodexRunning> codexRunner;
@property(nonatomic, copy) JVOAudioCaptureFactory audioCaptureFactory;
@property(nonatomic, copy) JVOWakeDetectorFactory wakeDetectorFactory;
@property(nonatomic, copy) JVOSpeechEngineFactory speechEngineFactory;
@property(nonatomic, strong) id<JVOCommandAudioTranscribing> commandAudioTranscriber;
@property(nonatomic, strong) NSMutableDictionary<NSString *, id<JVOAudioCapturing>> *audioCaptures;
@property(nonatomic, strong) id<JVOTextSpeaking> textSpeaker;
@property(nonatomic, strong) NSMutableSet<NSString *> *runningAudioDeviceUIDs;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *audioEnergy;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *audioEnergyTimestamps;
@property(nonatomic, copy, nullable) NSString *activeAudioDeviceUID;
@property(nonatomic, copy, nullable) NSString *pendingAudioDeviceUID;
@property(nonatomic) NSTimeInterval lastAudioDeviceSwitchTime;
@property(nonatomic) BOOL audioCaptureRunning;
@property(nonatomic, strong, nullable) id<JVOWakeWordDetecting> wakeDetector;
@property(nonatomic, strong, nullable) id<JVOSpeechTranscribing> commandSpeechEngine;
@property(nonatomic, strong) JVOCommandFinalizer *commandFinalizer;
@property(nonatomic, strong, nullable) dispatch_source_t silenceTimer;
@property(nonatomic, strong) NSMutableDictionary<NSUUID *, NSString *> *activeJobs;
@property(nonatomic, strong) NSMutableArray<NSUUID *> *jobOrder;
@property(nonatomic, strong) NSMutableDictionary<NSUUID *, JVOCommandClassification *> *jobClassifications;
@property(nonatomic, strong, nullable) JVOConversationStore *conversationStore;
@property(nonatomic, copy) NSString *latestTranscript;
@property(nonatomic, copy) NSString *previousTranscript;
@property(nonatomic, copy) NSString *commandPrefix;
@property(nonatomic) NSUInteger repeatedTranscriptCount;
@property(nonatomic) NSTimeInterval latestTranscriptTime;
@property(nonatomic) BOOL listenerEnabled;
@property(nonatomic) BOOL capturingCommand;
@property(nonatomic) BOOL stopped;
@property(nonatomic) NSUInteger voiceGeneration;
@property(nonatomic) NSTimeInterval speechOutputCooldownUntil;
@end

@implementation JVOVoiceCoordinator

- (instancetype)initWithAppDelegate:(JVOAppDelegate *)appDelegate {
    JVOAudioDeviceMonitor *audioDeviceMonitor = [[JVOAudioDeviceMonitor alloc] init];
    JVOPresenceMonitor *presenceMonitor = [[JVOPresenceMonitor alloc]
        initWithAudioDeviceMonitor:audioDeviceMonitor];
    self = [self initWithAppDelegate:appDelegate
                 audioDeviceMonitor:audioDeviceMonitor
                    presenceMonitor:presenceMonitor
                        codexRunner:[[JVORoutedAgentRunner alloc] init]
                audioCaptureFactory:^id<JVOAudioCapturing>(NSString *deviceUID) {
                    return [[JVOAudioCapture alloc] initWithDeviceUID:deviceUID];
                }
                wakeDetectorFactory:^id<JVOWakeWordDetecting> {
                    return [[JVOWakePhraseDetector alloc] init];
                }
                 speechEngineFactory:^id<JVOSpeechTranscribing> {
                    return [[JVOAppleSpeechEngine alloc] init];
                }
              commandAudioTranscriber:[[JVOLocalWhisperTranscriber alloc] init]
                           textSpeaker:[[JVOTextSpeaker alloc] init]];
    if (self) {
        _conversationStore = JVOConversationStore.defaultStore;
    }
    return self;
}

- (instancetype)initWithAppDelegate:(JVOAppDelegate *)appDelegate
                 audioDeviceMonitor:(id<JVOAudioDeviceMonitoring>)audioDeviceMonitor
                    presenceMonitor:(id<JVOPresenceMonitoring>)presenceMonitor
                        codexRunner:(id<JVOCodexRunning>)codexRunner
                audioCaptureFactory:(JVOAudioCaptureFactory)audioCaptureFactory
                wakeDetectorFactory:(JVOWakeDetectorFactory)wakeDetectorFactory
                 speechEngineFactory:(JVOSpeechEngineFactory)speechEngineFactory
              commandAudioTranscriber:(id<JVOCommandAudioTranscribing>)commandAudioTranscriber
                           textSpeaker:(id<JVOTextSpeaking>)textSpeaker {
    NSParameterAssert(appDelegate != nil);
    NSParameterAssert(audioDeviceMonitor != nil);
    NSParameterAssert(presenceMonitor != nil);
    NSParameterAssert(codexRunner != nil);
    NSParameterAssert(audioCaptureFactory != nil);
    NSParameterAssert(wakeDetectorFactory != nil);
    NSParameterAssert(speechEngineFactory != nil);
    NSParameterAssert(commandAudioTranscriber != nil);
    NSParameterAssert(textSpeaker != nil);
    self = [super init];
    if (self) {
        _appDelegate = appDelegate;
        _audioDeviceMonitor = audioDeviceMonitor;
        _presenceMonitor = presenceMonitor;
        _codexRunner = codexRunner;
        _audioCaptureFactory = [audioCaptureFactory copy];
        _wakeDetectorFactory = [wakeDetectorFactory copy];
        _speechEngineFactory = [speechEngineFactory copy];
        _commandAudioTranscriber = commandAudioTranscriber;
        _textSpeaker = textSpeaker;
        _commandFinalizer = [[JVOCommandFinalizer alloc]
            initWithSilenceInterval:JVOCommandSilenceInterval];
        _activeJobs = [NSMutableDictionary dictionary];
        _jobOrder = [NSMutableArray array];
        _jobClassifications = [NSMutableDictionary dictionary];
        _audioCaptures = [NSMutableDictionary dictionary];
        _runningAudioDeviceUIDs = [NSMutableSet set];
        _audioEnergy = [NSMutableDictionary dictionary];
        _audioEnergyTimestamps = [NSMutableDictionary dictionary];
        _latestTranscript = @"";
        _previousTranscript = @"";
        _commandPrefix = @"";
    }
    return self;
}

- (void)setListeningEnabled:(BOOL)enabled {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.stopped || self.listenerEnabled == enabled) {
            return;
        }
        os_log_info(JVOVoiceLog(), "listening_enabled=%{public}d", enabled);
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
    os_log_info(JVOVoiceLog(),
                "presence armed=%{public}d display=%{public}d session=%{public}d "
                "input=%{public}d microphone=%{public}d",
                snapshot.isArmed, snapshot.displayAwake, snapshot.sessionActive,
                snapshot.physicalInputObserved, snapshot.selectedMicrophoneConnected);
    if (!snapshot.isArmed) {
        [self.textSpeaker stop];
        [self stopVoicePath];
        self.appDelegate.statusTitle = snapshot.reason.length > 0
            ? snapshot.reason : @"Waiting for Local Presence";
        return;
    }
    if (![self startAudioCapture]) {
        return;
    }
    if (!self.capturingCommand && self.wakeDetector == nil) {
        [self startWakeDetection];
    }
}

- (BOOL)startAudioCapture {
    NSMutableArray<NSString *> *deviceUIDs = [NSMutableArray array];
    for (JVOAudioInputDevice *device in self.audioDeviceMonitor.availableInputDevices) {
        BOOL Bluetooth = device.transportType == kAudioDeviceTransportTypeBluetooth ||
            device.transportType == kAudioDeviceTransportTypeBluetoothLE;
        BOOL explicitlySelected = [device.UID isEqualToString:
            self.audioDeviceMonitor.selectedDeviceUID];
        if (device.UID.length > 0 && (!Bluetooth || explicitlySelected)) {
            [deviceUIDs addObject:device.UID];
        }
    }
    if (deviceUIDs.count == 0 && self.audioDeviceMonitor.selectedDeviceUID.length > 0) {
        [deviceUIDs addObject:self.audioDeviceMonitor.selectedDeviceUID];
    }
    NSSet<NSString *> *desiredUIDs = [NSSet setWithArray:deviceUIDs];
    for (NSString *runningUID in self.runningAudioDeviceUIDs.allObjects) {
        if (![desiredUIDs containsObject:runningUID]) {
            [self.audioCaptures[runningUID] stop];
            [self.runningAudioDeviceUIDs removeObject:runningUID];
            [self.audioEnergy removeObjectForKey:runningUID];
            [self.audioEnergyTimestamps removeObjectForKey:runningUID];
        }
    }

    __weak typeof(self) weakSelf = self;
    NSError *lastError = nil;
    for (NSString *deviceUID in deviceUIDs) {
        if ([self.runningAudioDeviceUIDs containsObject:deviceUID]) {
            continue;
        }
        id<JVOAudioCapturing> capture = self.audioCaptures[deviceUID];
        if (capture == nil) {
            capture = self.audioCaptureFactory(deviceUID);
            self.audioCaptures[deviceUID] = capture;
            if ([capture respondsToSelector:@selector(setErrorHandler:)]) {
                [(id)capture setErrorHandler:^(NSError *error) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [weakSelf handleAudioCaptureFailure:error deviceUID:deviceUID];
                    });
                }];
            }
        }
        NSError *startError = nil;
        BOOL started = [capture startWithBufferHandler:^(AVAudioPCMBuffer *buffer,
                                                          AVAudioTime *time) {
            (void)time;
            [weakSelf consumeAudioBuffer:buffer fromDeviceUID:deviceUID];
        } error:&startError];
        if (started) {
            [self.runningAudioDeviceUIDs addObject:deviceUID];
        } else {
            lastError = startError;
            os_log_info(JVOVoiceLog(), "audio_capture_device_failed code=%{public}ld",
                        (long)startError.code);
        }
    }

    self.audioCaptureRunning = self.runningAudioDeviceUIDs.count > 0;
    if (!self.audioCaptureRunning) {
        NSError *error = lastError ?: [NSError errorWithDomain:@"JarvisVoice"
                                                           code:1
                                                       userInfo:@{
            NSLocalizedDescriptionKey : @"No connected microphone could start."
        }];
        [self handleVoiceError:error];
        return NO;
    }
    if (![self.runningAudioDeviceUIDs containsObject:self.activeAudioDeviceUID]) {
        NSString *preferredUID = self.audioDeviceMonitor.selectedDeviceUID;
        self.activeAudioDeviceUID = [self.runningAudioDeviceUIDs containsObject:preferredUID]
            ? preferredUID : self.runningAudioDeviceUIDs.anyObject;
        self.lastAudioDeviceSwitchTime = NSProcessInfo.processInfo.systemUptime;
    }
    os_log_info(JVOVoiceLog(), "audio_captures_running count=%{public}lu",
                (unsigned long)self.runningAudioDeviceUIDs.count);
    return YES;
}

- (void)consumeAudioBuffer:(AVAudioPCMBuffer *)buffer fromDeviceUID:(NSString *)deviceUID {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.textSpeaker.isSpeaking || now < self.speechOutputCooldownUntil) {
        return;
    }
    double energy = JVOAudioBufferRMS(buffer);
    __block BOOL routeBuffer = NO;
    __block BOOL shouldSwitch = NO;
    @synchronized (self) {
        double previousEnergy = self.audioEnergy[deviceUID].doubleValue;
        double smoothedEnergy = previousEnergy * 0.72 + energy * 0.28;
        self.audioEnergy[deviceUID] = @(smoothedEnergy);
        self.audioEnergyTimestamps[deviceUID] = @(now);
        if ([deviceUID isEqualToString:self.activeAudioDeviceUID]) {
            routeBuffer = YES;
        } else if (!self.capturingCommand && self.pendingAudioDeviceUID == nil &&
                   now - self.lastAudioDeviceSwitchTime >= 0.25) {
            double activeEnergy = self.audioEnergy[self.activeAudioDeviceUID].doubleValue;
            NSTimeInterval activeTimestamp =
                self.audioEnergyTimestamps[self.activeAudioDeviceUID].doubleValue;
            if (now - activeTimestamp > 0.35) {
                activeEnergy = 0.0;
            }
            if (smoothedEnergy >= 0.012 && smoothedEnergy > activeEnergy * 1.7) {
                self.pendingAudioDeviceUID = deviceUID;
                shouldSwitch = YES;
            }
        }
    }
    if (shouldSwitch) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self activateAudioDeviceUID:deviceUID];
        });
    }
    if (!routeBuffer) {
        return;
    }
    [self.commandAudioTranscriber appendAudioBuffer:buffer];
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
- (void)activateAudioDeviceUID:(NSString *)deviceUID {
    @synchronized (self) {
        self.pendingAudioDeviceUID = nil;
        if (self.capturingCommand || ![self.runningAudioDeviceUIDs containsObject:deviceUID] ||
            [self.activeAudioDeviceUID isEqualToString:deviceUID]) {
            return;
        }
    }
    self.voiceGeneration += 1;
    id<JVOWakeWordDetecting> detector = self.wakeDetector;
    [self transitionToWakeDetector:nil commandEngine:nil capturing:NO];
    [detector stop];
    [self.commandAudioTranscriber cancelCommand];
    @synchronized (self) {
        self.activeAudioDeviceUID = deviceUID;
        self.lastAudioDeviceSwitchTime = NSProcessInfo.processInfo.systemUptime;
    }
    os_log_info(JVOVoiceLog(), "active_microphone_switched");
    if (!self.textSpeaker.isSpeaking) {
        [self startWakeDetection];
    }
}

- (void)handleAudioCaptureFailure:(NSError *)error deviceUID:(NSString *)deviceUID {
    [self.audioCaptures[deviceUID] stop];
    [self.runningAudioDeviceUIDs removeObject:deviceUID];
    self.audioCaptureRunning = self.runningAudioDeviceUIDs.count > 0;
    if ([self.activeAudioDeviceUID isEqualToString:deviceUID]) {
        self.activeAudioDeviceUID = nil;
    }
    if (!self.audioCaptureRunning) {
        [self handleVoiceError:error];
        return;
    }
    [self activateAudioDeviceUID:self.runningAudioDeviceUIDs.anyObject];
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
    if (self.stopped || !self.listenerEnabled ||
        !self.presenceMonitor.currentSnapshot.isArmed || self.wakeDetector != nil) {
        return;
    }
    id<JVOWakeWordDetecting> detector = self.wakeDetectorFactory();
    self.appDelegate.statusTitle = self.activeJobs.count > 0
        ? [NSString stringWithFormat:@"Ready · %lu Running", (unsigned long)self.activeJobs.count]
        : @"Ready";
    os_log_info(JVOVoiceLog(), "wake_detection_started");
    __weak typeof(self) weakSelf = self;
    NSUInteger generation = self.voiceGeneration;
    [detector startWithWakeHandler:^(NSString *initialCommandText, BOOL transcriptIsFinal) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakSelf.voiceGeneration != generation) {
                return;
            }
            [weakSelf beginCommandCaptureWithInitialText:initialCommandText
                                       transcriptIsFinal:transcriptIsFinal];
        });
    } errorHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakSelf.voiceGeneration == generation) {
                [weakSelf handleVoiceError:error];
            }
        });
    }];
    [self transitionToWakeDetector:detector commandEngine:nil capturing:NO];
}

- (void)beginCommandCaptureWithInitialText:(NSString *)initialCommandText
                         transcriptIsFinal:(BOOL)transcriptIsFinal {
    if (self.capturingCommand || !self.listenerEnabled || !self.presenceMonitor.currentSnapshot.isArmed) {
        return;
    }
    self.voiceGeneration += 1;
    NSUInteger generation = self.voiceGeneration;
    os_log_info(JVOVoiceLog(),
                "command_capture_started initial_characters=%{public}lu initial_final=%{public}d",
                (unsigned long)initialCommandText.length, transcriptIsFinal);
    [self.commandAudioTranscriber beginCommand];
    id<JVOWakeWordDetecting> detector = self.wakeDetector;
    [detector stop];
    self.commandPrefix = initialCommandText ?: @"";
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
            [weakSelf handleTranscript:text isFinal:isFinal generation:generation];
        });
    } errorHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakSelf.voiceGeneration == generation) {
                [weakSelf handleVoiceError:error];
            }
        });
    }];
    [self transitionToWakeDetector:nil commandEngine:speechEngine capturing:YES];
    [self startSilenceTimer];
    if (initialCommandText.length > 0) {
        [self processCommandTranscript:initialCommandText isFinal:transcriptIsFinal];
    }
}
- (void)handleTranscript:(NSString *)text isFinal:(BOOL)isFinal generation:(NSUInteger)generation {
    if (generation != self.voiceGeneration || !self.capturingCommand || text.length == 0) {
        return;
    }
    NSString *effectiveText = self.commandPrefix.length == 0
        ? text
        : [NSString stringWithFormat:@"%@ %@", self.commandPrefix, text];
    [self processCommandTranscript:effectiveText isFinal:isFinal];
}

- (void)processCommandTranscript:(NSString *)text isFinal:(BOOL)isFinal {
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
        os_log_info(JVOVoiceLog(), "command_finalized_by_silence characters=%{public}lu",
                    (unsigned long)command.length);
        [self dispatchCommand:command];
    }
}

- (void)dispatchCommand:(NSString *)fallbackCommand {
    if (!self.capturingCommand || fallbackCommand.length == 0) {
        return;
    }
    id<JVOSpeechTranscribing> speechEngine = self.commandSpeechEngine;
    [self transitionToWakeDetector:nil commandEngine:nil capturing:NO];
    self.commandPrefix = @"";
    [self stopSilenceTimer];
    [speechEngine finish];
    self.appDelegate.statusTitle = self.commandAudioTranscriber.available
        ? @"Transcribing Locally" : @"Starting Agent";
    os_log_info(JVOVoiceLog(),
                "command_audio_finalized fallback_characters=%{public}lu local_available=%{public}d",
                (unsigned long)fallbackCommand.length, self.commandAudioTranscriber.available);

    NSUInteger generation = self.voiceGeneration;
    __weak typeof(self) weakSelf = self;
    [self.commandAudioTranscriber finishCommandWithCompletion:^(
        NSString *localTranscript, NSError *transcriptionError) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil || self.stopped || generation != self.voiceGeneration ||
            !self.listenerEnabled || !self.presenceMonitor.currentSnapshot.isArmed) {
            return;
        }
        NSString *command = fallbackCommand;
        if (localTranscript.length > 0) {
            command = [self commandFromLocalTranscript:localTranscript fallback:fallbackCommand];
            os_log_info(JVOVoiceLog(), "local_transcription_used characters=%{public}lu",
                        (unsigned long)localTranscript.length);
        } else if (transcriptionError != nil) {
            os_log_info(JVOVoiceLog(), "local_transcription_fallback code=%{public}ld",
                        (long)transcriptionError.code);
        }
        [self launchCodexForCommand:command];
    }];
}

- (NSString *)commandFromLocalTranscript:(NSString *)transcript fallback:(NSString *)fallback {
    NSString *trimmed = [transcript stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) {
        return fallback;
    }
    NSString *afterWake =
        [JVOWakePhraseDetector commandTextAfterWakePhraseInTranscript:trimmed];
    NSString *candidate = afterWake != nil ? afterWake : trimmed;
    if (candidate.length == 0) {
        return fallback;
    }
    JVOCommandFinalizer *finalizer = [[JVOCommandFinalizer alloc]
        initWithSilenceInterval:JVOCommandSilenceInterval];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSString *command = [finalizer updateTranscript:candidate atTime:now];
    if (command.length == 0) {
        command = [finalizer finalizeIfSilentAtTime:now + JVOCommandSilenceInterval];
    }
    return command.length > 0 ? command : fallback;
}

- (void)launchCodexForCommand:(NSString *)command {
    os_log_info(JVOVoiceLog(), "command_finalized characters=%{public}lu",
                (unsigned long)command.length);
    JVOCommandClassification *classification =
        [JVOCommandClassifier classificationForCommand:command];
    if (classification.risk == JVOCommandRiskConfirmationRequired) {
        NSString *message = JVOTextContainsCyrillic(command)
            ? @"Для этого действия нужно подтверждение в приложении."
            : @"This action requires confirmation in the app.";
        self.appDelegate.statusTitle = @"Confirmation Required";
        [self.appDelegate showNotificationWithTitle:@"Jarvis confirmation required" body:message];
        [self speakResponse:message];
        return;
    }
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
    os_log_info(JVOVoiceLog(),
                "agent_route provider=%{public}@ model=%{public}@ effort=%{public}@",
                route.provider, route.model, route.reasoningEffort);
    JVOCommandRequest *request = [[JVOCommandRequest alloc]
        initWithCommand:command
        workingDirectory:workspace
        provider:route.provider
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
                                                         userInfo:@{
                                                             NSLocalizedDescriptionKey:
                                                                 @"Codex could not start."
                                                         }]];
        return;
    }
    os_log_info(JVOVoiceLog(), "codex_job_started id=%{public}@", jobID.UUIDString);
    NSString *title = command.length > 60
        ? [[command substringToIndex:60] stringByAppendingString:@"…"] : command;
    self.activeJobs[jobID] = title;
    [self.jobOrder addObject:jobID];
    self.jobClassifications[jobID] = classification;
    [self.conversationStore recordRequestID:jobID
                                    command:command
                                       kind:classification.kind == JVOCommandKindQuestion
                                            ? @"question" : @"action"
                                   provider:route.provider
                                      model:route.model
                                  timestamp:NSDate.date];
    [self updateJobsUI];
    if (classification.kind == JVOCommandKindAction) {
        [self speakResponse:JVOTextContainsCyrillic(command) ? @"Выполняю." : @"Working on it."];
    } else {
        [self startWakeDetection];
    }
}

- (void)handleJobEvent:(JVOJobEvent *)event forJobID:(NSUUID *)jobID {
    os_log_info(JVOVoiceLog(),
                "codex_job_event id=%{public}@ state=%{public}ld message_characters=%{public}lu",
                jobID.UUIDString, (long)event.state, (unsigned long)event.message.length);
    [self.conversationStore recordEvent:event requestID:jobID];
    BOOL terminal = event.state == JVOJobStateCompleted || event.state == JVOJobStateFailed ||
                    event.state == JVOJobStateCancelled;
    if (terminal) {
        JVOCommandClassification *classification = self.jobClassifications[jobID];
        NSString *title = self.activeJobs[jobID] ?: @"Voice task";
        [self.activeJobs removeObjectForKey:jobID];
        [self.jobOrder removeObject:jobID];
        [self.jobClassifications removeObjectForKey:jobID];
        BOOL showNotificationContent = [NSUserDefaults.standardUserDefaults
            boolForKey:JVOShowNotificationContentDefaultsKey];
        NSString *body = showNotificationContent && event.message.length > 0
            ? event.message
            : (event.state == JVOJobStateCompleted
                   ? @"The voice task completed."
                   : @"The voice task ended.");
        NSString *notificationTitle = event.state == JVOJobStateCompleted
            ? @"Jarvis completed" : @"Jarvis task ended";
        [self.appDelegate showNotificationWithTitle:notificationTitle body:body];
        if (event.state == JVOJobStateCompleted) {
            BOOL speakResponseContent = [NSUserDefaults.standardUserDefaults
                boolForKey:JVOSpeakResponseContentDefaultsKey];
            NSString *spoken = speakResponseContent &&
                classification.kind == JVOCommandKindQuestion && event.message.length > 0
                ? event.message
                : (JVOTextContainsCyrillic(title) ? @"Готово." : @"Done.");
            [self speakResponse:spoken];
        } else if (event.state == JVOJobStateFailed) {
            [self speakResponse:JVOTextContainsCyrillic(title)
                ? @"Не удалось выполнить." : @"I couldn't complete that."];
        }
    }
    [self updateJobsUI];
}

- (void)speakResponse:(NSString *)text {
    if (text.length == 0 || !self.listenerEnabled ||
        !self.presenceMonitor.currentSnapshot.isArmed || self.stopped) {
        return;
    }
    if (!self.textSpeaker.isSpeaking) {
        self.voiceGeneration += 1;
        id<JVOWakeWordDetecting> detector = self.wakeDetector;
        [self transitionToWakeDetector:nil commandEngine:nil capturing:NO];
        [detector stop];
    }
    __weak typeof(self) weakSelf = self;
    [self.textSpeaker speakText:text completion:^(__unused BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil || self.textSpeaker.isSpeaking) {
            return;
        }
        self.speechOutputCooldownUntil = NSProcessInfo.processInfo.systemUptime + 0.45;
        NSUInteger generation = self.voiceGeneration;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (self.voiceGeneration == generation && self.listenerEnabled && !self.stopped &&
                self.presenceMonitor.currentSnapshot.isArmed && !self.capturingCommand) {
                [self startWakeDetection];
            }
        });
    }];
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
    self.voiceGeneration += 1;
    id<JVOSpeechTranscribing> speechEngine = self.commandSpeechEngine;
    [self transitionToWakeDetector:nil commandEngine:nil capturing:NO];
    self.commandPrefix = @"";
    os_log_info(JVOVoiceLog(), "command_capture_cancelled");
    [self stopSilenceTimer];
    [speechEngine cancel];
    [self.commandAudioTranscriber cancelCommand];
    [self.commandFinalizer reset];
    self.appDelegate.statusTitle = status;
    [self startWakeDetection];
}

- (void)handleVoiceError:(NSError *)error {
    os_log_error(JVOVoiceLog(), "voice_error domain=%{public}@ code=%{public}ld",
                 error.domain, (long)error.code);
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
    self.voiceGeneration += 1;
    id<JVOWakeWordDetecting> wakeDetector = self.wakeDetector;
    id<JVOSpeechTranscribing> speechEngine = self.commandSpeechEngine;
    [self transitionToWakeDetector:nil commandEngine:nil capturing:NO];
    self.commandPrefix = @"";
    [self stopSilenceTimer];
    [self.textSpeaker stop];
    [wakeDetector stop];
    [speechEngine cancel];
    [self.commandAudioTranscriber cancelCommand];
    for (NSString *deviceUID in self.runningAudioDeviceUIDs.allObjects) {
        [self.audioCaptures[deviceUID] stop];
    }
    [self.runningAudioDeviceUIDs removeAllObjects];
    self.activeAudioDeviceUID = nil;
    self.pendingAudioDeviceUID = nil;
    self.audioCaptureRunning = NO;
    os_log_info(JVOVoiceLog(), "audio_captures_stopped");
    [self.commandFinalizer reset];
}
- (NSArray<JVOAudioInputDevice *> *)availableMicrophones {
    return [self.audioDeviceMonitor.availableInputDevices copy];
}

- (NSString *)selectedMicrophoneUID {
    return self.audioDeviceMonitor.selectedDeviceUID;
}

- (void)selectMicrophoneUID:(NSString *)deviceUID {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self.audioDeviceMonitor respondsToSelector:@selector(selectDeviceUID:)]) {
            [(JVOAudioDeviceMonitor *)self.audioDeviceMonitor selectDeviceUID:deviceUID];
        }
    });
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
        [self.textSpeaker stop];
        [self.commandAudioTranscriber stop];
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
