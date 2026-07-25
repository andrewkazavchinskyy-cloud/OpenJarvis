#import "JVOAudioCapture.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>

NSErrorDomain const JVOAudioCaptureErrorDomain = @"com.openjarvis.JVOAudioCapture";

static NSError *JVOAudioError(JVOAudioCaptureErrorCode code, NSString *description, OSStatus status) {
    NSMutableDictionary<NSErrorUserInfoKey, id> *userInfo = [@{NSLocalizedDescriptionKey : description} mutableCopy];
    if (status != noErr) {
        userInfo[NSUnderlyingErrorKey] = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil];
    }
    return [NSError errorWithDomain:JVOAudioCaptureErrorDomain code:code userInfo:userInfo];
}

static BOOL JVOResolveDeviceUID(NSString *wantedUID, AudioDeviceID *deviceID, NSError **error) {
    AudioObjectPropertyAddress devicesAddress = {
        .mSelector = kAudioHardwarePropertyDevices,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    UInt32 byteCount = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &devicesAddress, 0, NULL, &byteCount);
    if (status != noErr) {
        if (error != NULL) {
            *error = JVOAudioError(JVOAudioCaptureErrorDeviceUnavailable,
                                   @"Unable to enumerate audio devices.", status);
        }
        return NO;
    }

    NSUInteger count = byteCount / sizeof(AudioDeviceID);
    NSMutableData *storage = [NSMutableData dataWithLength:byteCount];
    status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &devicesAddress, 0, NULL, &byteCount,
                                        storage.mutableBytes);
    if (status != noErr) {
        if (error != NULL) {
            *error = JVOAudioError(JVOAudioCaptureErrorDeviceUnavailable,
                                   @"Unable to read the audio device list.", status);
        }
        return NO;
    }

    AudioDeviceID *devices = storage.mutableBytes;
    AudioObjectPropertyAddress uidAddress = {
        .mSelector = kAudioDevicePropertyDeviceUID,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    for (NSUInteger index = 0; index < count; index++) {
        CFStringRef uid = NULL;
        UInt32 uidSize = sizeof(uid);
        status = AudioObjectGetPropertyData(devices[index], &uidAddress, 0, NULL, &uidSize, &uid);
        if (status == noErr && uid != NULL) {
            BOOL matches = [wantedUID isEqualToString:(__bridge NSString *)uid];
            CFRelease(uid);
            if (matches) {
                *deviceID = devices[index];
                return YES;
            }
        }
    }

    if (error != NULL) {
        *error = JVOAudioError(JVOAudioCaptureErrorDeviceNotFound,
                               [NSString stringWithFormat:@"The selected microphone (%@) is not connected.", wantedUID],
                               noErr);
    }
    return NO;
}

static BOOL JVORequireDefaultInputDevice(AudioDeviceID selectedDeviceID,
                                         NSString *selectedDeviceUID,
                                         NSError **error) {
    AudioObjectPropertyAddress address = {
        .mSelector = kAudioHardwarePropertyDefaultInputDevice,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    AudioDeviceID defaultDeviceID = kAudioObjectUnknown;
    UInt32 size = sizeof(defaultDeviceID);
    OSStatus status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL,
                                                 &size, &defaultDeviceID);
    if (status != noErr || defaultDeviceID == kAudioObjectUnknown) {
        if (error != NULL) {
            *error = JVOAudioError(JVOAudioCaptureErrorDeviceUnavailable,
                                   @"Unable to read the system default microphone.", status);
        }
        return NO;
    }
    if (defaultDeviceID != selectedDeviceID) {
        if (error != NULL) {
            *error = JVOAudioError(
                JVOAudioCaptureErrorDefaultDeviceRequired,
                [NSString stringWithFormat:
                    @"The selected microphone (%@) must be the macOS default input device. "
                     "Choose it in Sound settings, then toggle Listening.",
                    selectedDeviceUID],
                noErr);
        }
        return NO;
    }
    return YES;
}

@interface JVOAudioCapture ()
@property(nonatomic, copy, readwrite) NSString *selectedDeviceUID;
@property(nonatomic, readwrite) AudioDeviceID selectedDeviceID;
@property(nonatomic, strong) AVAudioEngine *engine;
@property(nonatomic, copy) JVOAudioBufferHandler bufferHandler;
@property(nonatomic, strong) dispatch_queue_t stateQueue;
@property(nonatomic, strong, nullable) id configurationObserver;
@property(nonatomic, copy, nullable) AudioObjectPropertyListenerBlock hardwareListener;
@property(nonatomic, copy, nullable) AudioObjectPropertyListenerBlock defaultInputListener;
@property(nonatomic, copy, nullable) AudioObjectPropertyListenerBlock deviceListener;
@property(nonatomic) BOOL running;
@property(nonatomic) BOOL tapInstalled;
@property(nonatomic) BOOL restartScheduled;
@end

@implementation JVOAudioCapture

- (instancetype)initWithDeviceUID:(NSString *)deviceUID {
    NSParameterAssert(deviceUID.length > 0);
    self = [super init];
    if (self) {
        _selectedDeviceUID = [deviceUID copy];
        _selectedDeviceID = kAudioObjectUnknown;
        _stateQueue = dispatch_queue_create("com.openjarvis.audio-capture", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (BOOL)startWithBufferHandler:(JVOAudioBufferHandler)handler error:(NSError **)error {
    NSParameterAssert(handler != nil);
    __block BOOL started = NO;
    __block NSError *startError = nil;
    dispatch_sync(self.stateQueue, ^{
        if (self.running) {
            started = YES;
            return;
        }
        self.bufferHandler = handler;
        self.running = YES;
        started = [self startEngineLocked:&startError];
        if (!started) {
            self.running = NO;
            self.bufferHandler = nil;
            [self teardownEngineLocked];
        }
    });
    if (!started && error != NULL) {
        *error = startError;
    }
    return started;
}

- (void)stop {
    dispatch_sync(self.stateQueue, ^{
        self.running = NO;
        self.restartScheduled = NO;
        [self teardownEngineLocked];
        self.bufferHandler = nil;
        self.selectedDeviceID = kAudioObjectUnknown;
    });
}

- (BOOL)startEngineLocked:(NSError **)error {
    AudioDeviceID deviceID = kAudioObjectUnknown;
    if (!JVOResolveDeviceUID(self.selectedDeviceUID, &deviceID, error)) {
        return NO;
    }

    if (!JVORequireDefaultInputDevice(deviceID, self.selectedDeviceUID, error)) {
        return NO;
    }

    AVAudioEngine *engine = self.engine ?: [[AVAudioEngine alloc] init];
    self.engine = engine;
    AVAudioInputNode *input = engine.inputNode;
    AVAudioFormat *format = [input outputFormatForBus:0];
    if (format.channelCount == 0 || format.sampleRate <= 0.0) {
        if (error != NULL) {
            *error = JVOAudioError(JVOAudioCaptureErrorInvalidFormat,
                                   @"The selected microphone has no usable input format.", noErr);
        }
        return NO;
    }

    JVOAudioBufferHandler handler = self.bufferHandler;
    [input installTapOnBus:0 bufferSize:1024 format:format
                     block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
        handler(buffer, when);
    }];
    self.tapInstalled = YES;

    [engine prepare];
    NSError *engineError = nil;
    if (![engine startAndReturnError:&engineError]) {
        [input removeTapOnBus:0];
        self.tapInstalled = NO;
        if (error != NULL) {
            *error = [NSError errorWithDomain:JVOAudioCaptureErrorDomain
                                         code:JVOAudioCaptureErrorEngineStartFailed
                                     userInfo:@{
                                         NSLocalizedDescriptionKey : @"AVAudioEngine could not start microphone capture.",
                                         NSUnderlyingErrorKey : engineError,
                                     }];
        }
        return NO;
    }

    self.engine = engine;
    self.selectedDeviceID = deviceID;
    [self installChangeObserversLockedForEngine:engine deviceID:deviceID];
    return YES;
}

- (void)installChangeObserversLockedForEngine:(AVAudioEngine *)engine deviceID:(AudioDeviceID)deviceID {
    __weak typeof(self) weakSelf = self;
    self.configurationObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:AVAudioEngineConfigurationChangeNotification
                    object:engine
                     queue:nil
                usingBlock:^(__unused NSNotification *notification) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil) {
            return;
        }
        dispatch_async(self.stateQueue, ^{
            if (self.running && self.engine == engine && !engine.isRunning) {
                [self scheduleRestartLocked];
            }
        });
    }];


    AudioObjectPropertyAddress hardwareAddress = {
        .mSelector = kAudioHardwarePropertyDevices,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    self.hardwareListener = ^(__unused UInt32 count, __unused const AudioObjectPropertyAddress *addresses) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self.running) {
            [self scheduleRestartLocked];
        }
    };
    AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &hardwareAddress,
                                        self.stateQueue, self.hardwareListener);

    AudioObjectPropertyAddress defaultInputAddress = {
        .mSelector = kAudioHardwarePropertyDefaultInputDevice,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    self.defaultInputListener = ^(__unused UInt32 count,
                                  __unused const AudioObjectPropertyAddress *addresses) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self.running) {
            [self scheduleRestartLocked];
        }
    };
    AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &defaultInputAddress,
                                        self.stateQueue, self.defaultInputListener);

    AudioObjectPropertyAddress sampleRateAddress = {
        .mSelector = kAudioDevicePropertyNominalSampleRate,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    self.deviceListener = ^(__unused UInt32 count, __unused const AudioObjectPropertyAddress *addresses) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self.running) {
            [self scheduleRestartLocked];
        }
    };
    AudioObjectAddPropertyListenerBlock(deviceID, &sampleRateAddress, self.stateQueue, self.deviceListener);
}

- (void)scheduleRestartLocked {
    if (self.restartScheduled) {
        return;
    }
    self.restartScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), self.stateQueue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil) {
            return;
        }
        self.restartScheduled = NO;
        if (!self.running) {
            return;
        }
        [self teardownEngineLocked];
        NSError *error = nil;
        if (![self startEngineLocked:&error]) {
            self.running = NO;
            self.bufferHandler = nil;
            self.selectedDeviceID = kAudioObjectUnknown;
            JVOErrorHandler errorHandler = self.errorHandler;
            if (errorHandler != nil) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    errorHandler(error);
                });
            }
        }
    });
}

- (void)teardownEngineLocked {
    AVAudioEngine *engine = self.engine;
    AudioDeviceID deviceID = self.selectedDeviceID;

    if (self.configurationObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:self.configurationObserver];
        self.configurationObserver = nil;
    }
    if (self.hardwareListener != nil) {
        AudioObjectPropertyAddress hardwareAddress = {
            .mSelector = kAudioHardwarePropertyDevices,
            .mScope = kAudioObjectPropertyScopeGlobal,
            .mElement = kAudioObjectPropertyElementMain,
        };
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &hardwareAddress,
                                               self.stateQueue, self.hardwareListener);
        self.hardwareListener = nil;
    }
    if (self.defaultInputListener != nil) {
        AudioObjectPropertyAddress defaultInputAddress = {
            .mSelector = kAudioHardwarePropertyDefaultInputDevice,
            .mScope = kAudioObjectPropertyScopeGlobal,
            .mElement = kAudioObjectPropertyElementMain,
        };
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &defaultInputAddress,
                                               self.stateQueue, self.defaultInputListener);
        self.defaultInputListener = nil;
    }
    if (self.deviceListener != nil && deviceID != kAudioObjectUnknown) {
        AudioObjectPropertyAddress sampleRateAddress = {
            .mSelector = kAudioDevicePropertyNominalSampleRate,
            .mScope = kAudioObjectPropertyScopeGlobal,
            .mElement = kAudioObjectPropertyElementMain,
        };
        AudioObjectRemovePropertyListenerBlock(deviceID, &sampleRateAddress,
                                               self.stateQueue, self.deviceListener);
        self.deviceListener = nil;
    }
    if (engine != nil) {
        [engine stop];
        if (self.tapInstalled) {
            [engine.inputNode removeTapOnBus:0];
            self.tapInstalled = NO;
        }
        [engine reset];
        // Keep one engine for the capture object's lifetime. Reusing the same AUHAL avoids
        // racing AVAudioIOUnit's private property-listener queue during route recovery.
    }
}

- (void)dealloc {
    [self teardownEngineLocked];
}

@end
