#import "JVOAudioDeviceMonitor.h"

NSString *const JVOPreferredMicrophoneName = @"G435 Wireless Gaming Headset";
NSString *const JVOSelectedMicrophoneUIDDefaultsKey = @"JVOSelectedMicrophoneUID";

static NSString *const JVOAudioDeviceMonitorErrorDomain = @"JVOAudioDeviceMonitorErrorDomain";

@implementation JVOAudioInputDevice

- (instancetype)initWithDeviceID:(AudioDeviceID)deviceID
                             UID:(NSString *)UID
                            name:(NSString *)name
                   transportType:(UInt32)transportType {
    self = [super init];
    if (self) {
        _deviceID = deviceID;
        _UID = [UID copy];
        _name = [name copy];
        _transportType = transportType;
    }
    return self;
}

@end

@interface JVOSystemAudioDeviceSystem : NSObject <JVOAudioDeviceSystem>
@property(nonatomic, copy, nullable) AudioObjectPropertyListenerBlock listenerBlock;
@end

@implementation JVOSystemAudioDeviceSystem

static NSError *JVOAudioError(OSStatus status, NSString *operation) {
    return [NSError errorWithDomain:JVOAudioDeviceMonitorErrorDomain
                               code:status
                           userInfo:@{NSLocalizedDescriptionKey : operation}];
}

static BOOL JVOAudioDeviceHasInput(AudioDeviceID deviceID) {
    AudioObjectPropertyAddress address = {
        .mSelector = kAudioDevicePropertyStreams,
        .mScope = kAudioDevicePropertyScopeInput,
        .mElement = kAudioObjectPropertyElementMain,
    };
    UInt32 size = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, NULL, &size);
    return status == noErr && size >= sizeof(AudioStreamID);
}

static NSString * _Nullable JVOAudioDeviceString(AudioDeviceID deviceID,
                                                  AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress address = {
        .mSelector = selector,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    CFStringRef value = NULL;
    UInt32 size = sizeof(value);
    OSStatus status = AudioObjectGetPropertyData(deviceID, &address, 0, NULL, &size, &value);
    if (status != noErr || value == NULL) {
        if (value != NULL) {
            CFRelease(value);
        }
        return nil;
    }
    return CFBridgingRelease(value);
}

static BOOL JVOAudioDeviceTransport(AudioDeviceID deviceID, UInt32 *transportType) {
    AudioObjectPropertyAddress address = {
        .mSelector = kAudioDevicePropertyTransportType,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    UInt32 size = sizeof(*transportType);
    return AudioObjectGetPropertyData(deviceID, &address, 0, NULL, &size, transportType) == noErr;
}

- (NSArray<JVOAudioInputDevice *> *)inputDevicesWithError:(NSError **)error {
    AudioObjectPropertyAddress address = {
        .mSelector = kAudioHardwarePropertyDevices,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    UInt32 size = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &address, 0, NULL, &size);
    if (status != noErr) {
        if (error != NULL) {
            *error = JVOAudioError(status, @"Could not enumerate CoreAudio devices.");
        }
        return nil;
    }

    NSUInteger deviceCount = size / sizeof(AudioDeviceID);
    NSMutableData *storage = [NSMutableData dataWithLength:deviceCount * sizeof(AudioDeviceID)];
    status = AudioObjectGetPropertyData(kAudioObjectSystemObject,
                                        &address,
                                        0,
                                        NULL,
                                        &size,
                                        storage.mutableBytes);
    if (status != noErr) {
        if (error != NULL) {
            *error = JVOAudioError(status, @"Could not read CoreAudio devices.");
        }
        return nil;
    }

    AudioDeviceID *deviceIDs = storage.mutableBytes;
    NSMutableArray<JVOAudioInputDevice *> *devices = [NSMutableArray arrayWithCapacity:deviceCount];
    for (NSUInteger index = 0; index < deviceCount; index++) {
        AudioDeviceID deviceID = deviceIDs[index];
        if (!JVOAudioDeviceHasInput(deviceID)) {
            continue;
        }
        NSString *UID = JVOAudioDeviceString(deviceID, kAudioDevicePropertyDeviceUID);
        NSString *name = JVOAudioDeviceString(deviceID, kAudioObjectPropertyName);
        UInt32 transportType = kAudioDeviceTransportTypeUnknown;
        if (UID.length == 0 || name.length == 0 || !JVOAudioDeviceTransport(deviceID, &transportType)) {
            continue;
        }
        [devices addObject:[[JVOAudioInputDevice alloc] initWithDeviceID:deviceID
                                                                     UID:UID
                                                                    name:name
                                                           transportType:transportType]];
    }
    return devices;
}

- (BOOL)startObservingDeviceListWithHandler:(dispatch_block_t)handler error:(NSError **)error {
    if (self.listenerBlock != nil) {
        return YES;
    }
    AudioObjectPropertyAddress address = {
        .mSelector = kAudioHardwarePropertyDevices,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    AudioObjectPropertyListenerBlock listener = ^(UInt32 numberAddresses,
                                                  const AudioObjectPropertyAddress *addresses) {
        (void)numberAddresses;
        (void)addresses;
        handler();
    };
    OSStatus status = AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject,
                                                           &address,
                                                           dispatch_get_main_queue(),
                                                           listener);
    if (status != noErr) {
        if (error != NULL) {
            *error = JVOAudioError(status, @"Could not observe CoreAudio device changes.");
        }
        return NO;
    }
    self.listenerBlock = listener;
    return YES;
}

- (void)stopObservingDeviceList {
    AudioObjectPropertyListenerBlock listener = self.listenerBlock;
    if (listener == nil) {
        return;
    }
    AudioObjectPropertyAddress address = {
        .mSelector = kAudioHardwarePropertyDevices,
        .mScope = kAudioObjectPropertyScopeGlobal,
        .mElement = kAudioObjectPropertyElementMain,
    };
    AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject,
                                           &address,
                                           dispatch_get_main_queue(),
                                           listener);
    self.listenerBlock = nil;
}

- (void)dealloc {
    [self stopObservingDeviceList];
}

@end

@interface JVOAudioDeviceMonitor ()
@property(nonatomic, strong) NSUserDefaults *userDefaults;
@property(nonatomic, strong) id<JVOAudioDeviceSystem> deviceSystem;
@property(nonatomic, copy, readwrite, nullable) NSString *selectedDeviceUID;
@property(nonatomic, copy, nullable) NSString *preferredDeviceUID;
@property(nonatomic) BOOL automaticSelection;
@property(nonatomic, copy, readwrite) NSArray<JVOAudioInputDevice *> *availableInputDevices;
@property(nonatomic, readwrite) BOOL selectedDeviceConnected;
@property(nonatomic, readwrite, getter=isMonitoring) BOOL monitoring;
@property(nonatomic, copy, nullable) JVOAudioDeviceChangeHandler changeHandler;
@end

@implementation JVOAudioDeviceMonitor

- (instancetype)init {
    return [self initWithUserDefaults:NSUserDefaults.standardUserDefaults
                         deviceSystem:[[JVOSystemAudioDeviceSystem alloc] init]];
}

- (instancetype)initWithUserDefaults:(NSUserDefaults *)userDefaults
                        deviceSystem:(id<JVOAudioDeviceSystem>)deviceSystem {
    self = [super init];
    if (self) {
        _userDefaults = userDefaults;
        _deviceSystem = deviceSystem;
        _availableInputDevices = @[];
        NSString *persistedUID = [userDefaults stringForKey:JVOSelectedMicrophoneUIDDefaultsKey];
        _preferredDeviceUID = persistedUID.length > 0 ? [persistedUID copy] : nil;
        _selectedDeviceUID = _preferredDeviceUID;
        _automaticSelection = _preferredDeviceUID.length == 0;
    }
    return self;
}

+ (BOOL)isPhysicalInputDevice:(JVOAudioInputDevice *)device {
    NSString *lowercaseName = device.name.lowercaseString;
    NSArray<NSString *> *virtualNameMarkers = @[
        @"nomachine", @"virtual", @"blackhole", @"soundflower", @"loopback",
        @"vb-cable", @"zoom audio", @"zoomaudiodevice", @"teams audio", @"obs",
        @"ndi", @"aggregate", @"multi-output"
    ];
    for (NSString *marker in virtualNameMarkers) {
        if ([lowercaseName containsString:marker]) {
            return NO;
        }
    }

    switch (device.transportType) {
        case kAudioDeviceTransportTypeBuiltIn:
        case kAudioDeviceTransportTypePCI:
        case kAudioDeviceTransportTypeUSB:
        case kAudioDeviceTransportTypeFireWire:
        case kAudioDeviceTransportTypeBluetooth:
        case kAudioDeviceTransportTypeBluetoothLE:
        case kAudioDeviceTransportTypeThunderbolt:
            return YES;
        default:
            return NO;
    }
}

- (void)startWithChangeHandler:(JVOAudioDeviceChangeHandler)handler {
    self.changeHandler = handler;
    if (self.monitoring) {
        [self refresh];
        return;
    }

    __weak typeof(self) weakSelf = self;
    NSError *error = nil;
    BOOL observing = [self.deviceSystem startObservingDeviceListWithHandler:^{
        [weakSelf refresh];
    } error:&error];
    (void)error;
    self.monitoring = observing;
    if (!observing) {
        self.availableInputDevices = @[];
        self.selectedDeviceConnected = NO;
        [self notifyChange];
        return;
    }
    [self refresh];
}

- (void)stop {
    [self.deviceSystem stopObservingDeviceList];
    self.monitoring = NO;
    self.selectedDeviceConnected = NO;
    self.changeHandler = nil;
}

- (void)selectDeviceUID:(NSString *)deviceUID {
    NSString *normalizedUID = deviceUID.length > 0 ? [deviceUID copy] : nil;
    self.preferredDeviceUID = normalizedUID;
    self.automaticSelection = normalizedUID == nil;
    if (normalizedUID != nil) {
        [self.userDefaults setObject:normalizedUID forKey:JVOSelectedMicrophoneUIDDefaultsKey];
    } else {
        [self.userDefaults removeObjectForKey:JVOSelectedMicrophoneUIDDefaultsKey];
    }
    [self refresh];
}

- (void)refresh {
    NSError *error = nil;
    NSArray<JVOAudioInputDevice *> *enumeratedDevices = [self.deviceSystem inputDevicesWithError:&error];
    (void)error;
    if (enumeratedDevices == nil || !self.monitoring) {
        self.availableInputDevices = @[];
        self.selectedDeviceConnected = NO;
        [self notifyChange];
        return;
    }

    NSMutableArray<JVOAudioInputDevice *> *physicalDevices = [NSMutableArray array];
    for (JVOAudioInputDevice *device in enumeratedDevices) {
        if ([JVOAudioDeviceMonitor isPhysicalInputDevice:device]) {
            [physicalDevices addObject:device];
        }
    }
    [physicalDevices sortUsingComparator:^NSComparisonResult(JVOAudioInputDevice *left,
                                                              JVOAudioInputDevice *right) {
        NSComparisonResult nameResult = [left.name localizedCaseInsensitiveCompare:right.name];
        return nameResult == NSOrderedSame ? [left.UID compare:right.UID] : nameResult;
    }];
    self.availableInputDevices = physicalDevices;

    JVOAudioInputDevice *effectiveDevice = nil;
    if (!self.automaticSelection) {
        for (JVOAudioInputDevice *device in physicalDevices) {
            if ([device.UID isEqualToString:self.preferredDeviceUID]) {
                effectiveDevice = device;
                break;
            }
        }
    }
    if (effectiveDevice == nil) {
        for (JVOAudioInputDevice *device in physicalDevices) {
            if ([device.name isEqualToString:JVOPreferredMicrophoneName]) {
                effectiveDevice = device;
                break;
            }
        }
    }
    effectiveDevice = effectiveDevice ?: physicalDevices.firstObject;
    self.selectedDeviceUID = effectiveDevice.UID;
    self.selectedDeviceConnected = effectiveDevice != nil;
    [self notifyChange];
}

- (void)notifyChange {
    JVOAudioDeviceChangeHandler handler = self.changeHandler;
    if (handler != nil) {
        handler();
    }
}

- (void)dealloc {
    [self.deviceSystem stopObservingDeviceList];
}

@end
