#import <Foundation/Foundation.h>
#import <math.h>

#import "JVOAudioDeviceMonitor.h"
#import "JVOPresenceMonitor.h"

static NSUInteger JVOTestFailures = 0;
static NSMutableArray<NSString *> *JVOTestSuites;

#define JVO_CHECK(condition)                                                                    \
    do {                                                                                        \
        if (!(condition)) {                                                                     \
            NSLog(@"FAIL %s:%d: %s", __FILE__, __LINE__, #condition);                          \
            JVOTestFailures++;                                                                  \
        }                                                                                       \
    } while (0)

@interface JVOFakeAudioDeviceSystem : NSObject <JVOAudioDeviceSystem>
@property(nonatomic, copy) NSArray<JVOAudioInputDevice *> *devices;
@property(nonatomic) BOOL observationSucceeds;
@property(nonatomic, copy, nullable) dispatch_block_t observer;
- (void)sendDeviceListChange;
@end

@implementation JVOFakeAudioDeviceSystem

- (NSArray<JVOAudioInputDevice *> *)inputDevicesWithError:(NSError **)error {
    if (error != NULL) {
        *error = nil;
    }
    return self.devices;
}

- (BOOL)startObservingDeviceListWithHandler:(dispatch_block_t)handler error:(NSError **)error {
    if (!self.observationSucceeds) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"test" code:1 userInfo:nil];
        }
        return NO;
    }
    self.observer = handler;
    return YES;
}

- (void)stopObservingDeviceList {
    self.observer = nil;
}

- (void)sendDeviceListChange {
    if (self.observer != nil) {
        self.observer();
    }
}

@end

@interface JVOFakeAudioMonitor : NSObject <JVOAudioDeviceMonitoring>
@property(nonatomic, copy, nullable) NSString *selectedDeviceUID;
@property(nonatomic) BOOL selectedDeviceConnected;
@property(nonatomic, copy) NSArray<JVOAudioInputDevice *> *availableInputDevices;
@property(nonatomic, copy, nullable) JVOAudioDeviceChangeHandler changeHandler;
- (void)setConnectedAndNotify:(BOOL)connected;
@end

@implementation JVOFakeAudioMonitor

- (void)startWithChangeHandler:(JVOAudioDeviceChangeHandler)handler {
    self.changeHandler = handler;
    handler();
}

- (void)stop {
    self.changeHandler = nil;
}

- (void)setConnectedAndNotify:(BOOL)connected {
    self.selectedDeviceConnected = connected;
    if (self.changeHandler != nil) {
        self.changeHandler();
    }
}

@end

static JVOAudioInputDevice *JVOTestDevice(AudioDeviceID deviceID,
                                          NSString *UID,
                                          NSString *name,
                                          UInt32 transportType) {
    return [[JVOAudioInputDevice alloc] initWithDeviceID:deviceID
                                                     UID:UID
                                                    name:name
                                           transportType:transportType];
}

static NSUserDefaults *JVOTestDefaults(NSString *name) {
    NSString *suite = [@"com.openjarvis.PresenceTests." stringByAppendingString:name];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    [defaults removePersistentDomainForName:suite];
    [JVOTestSuites addObject:suite];
    return defaults;
}

static void JVOTestAudioSelectionAndDisconnection(void) {
    NSUserDefaults *defaults = JVOTestDefaults(@"selection");
    JVOFakeAudioDeviceSystem *system = [[JVOFakeAudioDeviceSystem alloc] init];
    system.observationSucceeds = YES;
    JVOAudioInputDevice *builtIn = JVOTestDevice(1,
                                                 @"builtin",
                                                 @"MacBook Microphone",
                                                 kAudioDeviceTransportTypeBuiltIn);
    JVOAudioInputDevice *noMachine = JVOTestDevice(2,
                                                   @"nomachine",
                                                   @"NoMachine Audio Adapter",
                                                   kAudioDeviceTransportTypeUSB);
    JVOAudioInputDevice *virtualG435 = JVOTestDevice(3,
                                                     @"fake-g435",
                                                     JVOPreferredMicrophoneName,
                                                     kAudioDeviceTransportTypeVirtual);
    JVOAudioInputDevice *G435 = JVOTestDevice(4,
                                              @"g435",
                                              JVOPreferredMicrophoneName,
                                              kAudioDeviceTransportTypeUSB);
    system.devices = @[noMachine, builtIn, virtualG435, G435];

    JVOAudioDeviceMonitor *monitor = [[JVOAudioDeviceMonitor alloc] initWithUserDefaults:defaults
                                                                           deviceSystem:system];
    __block NSUInteger changes = 0;
    [monitor startWithChangeHandler:^{
        changes++;
    }];
    JVO_CHECK(changes == 1);
    JVO_CHECK([monitor.selectedDeviceUID isEqualToString:@"g435"]);
    JVO_CHECK(monitor.selectedDeviceConnected);
    JVO_CHECK(monitor.availableInputDevices.count == 2);
    JVO_CHECK([defaults stringForKey:JVOSelectedMicrophoneUIDDefaultsKey] == nil);

    system.devices = @[builtIn];
    [system sendDeviceListChange];
    JVO_CHECK(changes == 2);
    JVO_CHECK([monitor.selectedDeviceUID isEqualToString:@"builtin"]);
    JVO_CHECK(monitor.selectedDeviceConnected);
    JVO_CHECK([defaults stringForKey:JVOSelectedMicrophoneUIDDefaultsKey] == nil);
    system.devices = @[builtIn, G435];
    [system sendDeviceListChange];
    JVO_CHECK([monitor.selectedDeviceUID isEqualToString:@"g435"]);
    [monitor stop];
}

static void JVOTestPersistedAndExplicitSelection(void) {
    NSUserDefaults *persistedDefaults = JVOTestDefaults(@"persisted");
    [persistedDefaults setObject:@"builtin" forKey:JVOSelectedMicrophoneUIDDefaultsKey];
    JVOFakeAudioDeviceSystem *persistedSystem = [[JVOFakeAudioDeviceSystem alloc] init];
    persistedSystem.observationSucceeds = YES;
    JVOAudioInputDevice *builtIn = JVOTestDevice(10,
                                                 @"builtin",
                                                 @"MacBook Microphone",
                                                 kAudioDeviceTransportTypeBuiltIn);
    JVOAudioInputDevice *G435 = JVOTestDevice(11,
                                              @"g435",
                                              JVOPreferredMicrophoneName,
                                              kAudioDeviceTransportTypeBluetooth);
    persistedSystem.devices = @[G435, builtIn];
    JVOAudioDeviceMonitor *persistedMonitor =
        [[JVOAudioDeviceMonitor alloc] initWithUserDefaults:persistedDefaults
                                               deviceSystem:persistedSystem];
    [persistedMonitor startWithChangeHandler:^{}];
    JVO_CHECK([persistedMonitor.selectedDeviceUID isEqualToString:@"builtin"]);
    JVO_CHECK(persistedMonitor.selectedDeviceConnected);
    [persistedMonitor stop];

    NSUserDefaults *explicitDefaults = JVOTestDefaults(@"explicit");
    JVOFakeAudioDeviceSystem *explicitSystem = [[JVOFakeAudioDeviceSystem alloc] init];
    explicitSystem.observationSucceeds = YES;
    explicitSystem.devices = @[builtIn];
    JVOAudioDeviceMonitor *explicitMonitor =
        [[JVOAudioDeviceMonitor alloc] initWithUserDefaults:explicitDefaults
                                               deviceSystem:explicitSystem];
    [explicitMonitor startWithChangeHandler:^{}];
    JVO_CHECK([explicitMonitor.selectedDeviceUID isEqualToString:@"builtin"]);
    JVO_CHECK(explicitMonitor.selectedDeviceConnected);
    JVO_CHECK([explicitDefaults stringForKey:JVOSelectedMicrophoneUIDDefaultsKey] == nil);
    [explicitMonitor selectDeviceUID:@"builtin"];
    JVO_CHECK(explicitMonitor.selectedDeviceConnected);
    JVO_CHECK([[explicitDefaults stringForKey:JVOSelectedMicrophoneUIDDefaultsKey]
        isEqualToString:@"builtin"]);
    [explicitMonitor stop];
}

static void JVOTestAudioObservationFailureIsClosed(void) {
    NSUserDefaults *defaults = JVOTestDefaults(@"observation-failure");
    [defaults setObject:@"g435" forKey:JVOSelectedMicrophoneUIDDefaultsKey];
    JVOFakeAudioDeviceSystem *system = [[JVOFakeAudioDeviceSystem alloc] init];
    system.observationSucceeds = NO;
    system.devices = @[JVOTestDevice(20,
                                     @"g435",
                                     JVOPreferredMicrophoneName,
                                     kAudioDeviceTransportTypeUSB)];
    JVOAudioDeviceMonitor *monitor = [[JVOAudioDeviceMonitor alloc] initWithUserDefaults:defaults
                                                                           deviceSystem:system];
    [monitor startWithChangeHandler:^{}];
    JVO_CHECK(!monitor.isMonitoring);
    JVO_CHECK(!monitor.selectedDeviceConnected);
    JVO_CHECK(monitor.availableInputDevices.count == 0);
    [monitor stop];
}

static void JVOTestPresenceTransitions(void) {
    JVOFakeAudioMonitor *audio = [[JVOFakeAudioMonitor alloc] init];
    audio.selectedDeviceUID = @"g435";
    audio.selectedDeviceConnected = YES;
    NSNotificationCenter *center = [[NSNotificationCenter alloc] init];
    __block BOOL displayAwake = YES;
    __block BOOL sessionActive = YES;
    __block NSTimeInterval now = 100.0;
    __block NSTimeInterval HIDIdle = 10.0;
    JVOPresenceMonitor *monitor =
        [[JVOPresenceMonitor alloc] initWithAudioDeviceMonitor:audio
                                  workspaceNotificationCenter:center
                                            displayAwakeProbe:^{
                                                return displayAwake;
                                            }
                                            sessionActiveProbe:^{
                                                return sessionActive;
                                            }
                                                  HIDIdleProbe:^{
                                                      return HIDIdle;
                                                  }
                                                monotonicProbe:^{
                                                    return now;
                                                }];
    __block NSMutableArray<JVOPresenceSnapshot *> *snapshots = [NSMutableArray array];
    [monitor startWithHandler:^(JVOPresenceSnapshot *snapshot) {
        [snapshots addObject:snapshot];
    }];
    JVO_CHECK(!monitor.currentSnapshot.isArmed);
    JVO_CHECK(!monitor.currentSnapshot.physicalInputObserved);

    now = 101.0;
    HIDIdle = 0.2;
    [monitor refreshPhysicalInputWitness];
    JVO_CHECK(monitor.currentSnapshot.physicalInputObserved);
    JVO_CHECK(monitor.currentSnapshot.isArmed);

    [center postNotificationName:NSWorkspaceSessionDidResignActiveNotification object:nil];
    JVO_CHECK(!monitor.currentSnapshot.sessionActive);
    JVO_CHECK(!monitor.currentSnapshot.isArmed);

    now = 200.0;
    HIDIdle = 10.0;
    [center postNotificationName:NSWorkspaceSessionDidBecomeActiveNotification object:nil];
    JVO_CHECK(monitor.currentSnapshot.sessionActive);
    JVO_CHECK(!monitor.currentSnapshot.physicalInputObserved);
    now = 201.0;
    HIDIdle = 0.1;
    [monitor refreshPhysicalInputWitness];
    JVO_CHECK(monitor.currentSnapshot.isArmed);

    [center postNotificationName:NSWorkspaceScreensDidSleepNotification object:nil];
    JVO_CHECK(!monitor.currentSnapshot.displayAwake);
    JVO_CHECK(!monitor.currentSnapshot.isArmed);
    now = 300.0;
    HIDIdle = 10.0;
    [center postNotificationName:NSWorkspaceScreensDidWakeNotification object:nil];
    JVO_CHECK(monitor.currentSnapshot.displayAwake);
    JVO_CHECK(!monitor.currentSnapshot.physicalInputObserved);

    [audio setConnectedAndNotify:NO];
    now = 301.0;
    HIDIdle = 0.1;
    [monitor refreshPhysicalInputWitness];
    JVO_CHECK(monitor.currentSnapshot.physicalInputObserved);
    JVO_CHECK(!monitor.currentSnapshot.selectedMicrophoneConnected);
    JVO_CHECK(!monitor.currentSnapshot.isArmed);
    [audio setConnectedAndNotify:YES];
    JVO_CHECK(monitor.currentSnapshot.isArmed);
    JVO_CHECK(snapshots.count >= 8);
    [monitor stop];

    displayAwake = NO;
    sessionActive = NO;
    JVO_CHECK(monitor.currentSnapshot == nil);
}

static void JVOTestPresenceProbeFailuresStayUnarmed(void) {
    JVOFakeAudioMonitor *audio = [[JVOFakeAudioMonitor alloc] init];
    audio.selectedDeviceUID = @"g435";
    audio.selectedDeviceConnected = YES;
    NSNotificationCenter *center = [[NSNotificationCenter alloc] init];
    __block NSTimeInterval HIDIdle = NAN;
    JVOPresenceMonitor *monitor =
        [[JVOPresenceMonitor alloc] initWithAudioDeviceMonitor:audio
                                  workspaceNotificationCenter:center
                                            displayAwakeProbe:^{
                                                return NO;
                                            }
                                            sessionActiveProbe:^{
                                                return YES;
                                            }
                                                  HIDIdleProbe:^{
                                                      return HIDIdle;
                                                  }
                                                monotonicProbe:^{
                                                    return 400.0;
                                                }];
    [monitor startWithHandler:^(JVOPresenceSnapshot *snapshot) {
        (void)snapshot;
    }];
    JVO_CHECK(!monitor.currentSnapshot.displayAwake);
    JVO_CHECK(!monitor.currentSnapshot.physicalInputObserved);
    JVO_CHECK(!monitor.currentSnapshot.isArmed);

    [center postNotificationName:NSWorkspaceScreensDidWakeNotification object:nil];
    JVO_CHECK(!monitor.currentSnapshot.physicalInputObserved);
    JVO_CHECK(!monitor.currentSnapshot.isArmed);
    HIDIdle = -1.0;
    [monitor refreshPhysicalInputWitness];
    JVO_CHECK(!monitor.currentSnapshot.physicalInputObserved);
    JVO_CHECK(!monitor.currentSnapshot.isArmed);
    [monitor stop];
}

int JVOExecutePresenceTests(void) {
    @autoreleasepool {
        JVOTestFailures = 0;
        JVOTestSuites = [NSMutableArray array];
        JVOTestAudioSelectionAndDisconnection();
        JVOTestPersistedAndExplicitSelection();
        JVOTestAudioObservationFailureIsClosed();
        JVOTestPresenceTransitions();
        JVOTestPresenceProbeFailuresStayUnarmed();
        if (JVOTestFailures == 0) {
            NSLog(@"PresenceTests passed");
        }
        for (NSString *suite in JVOTestSuites) {
            [NSUserDefaults.standardUserDefaults removePersistentDomainForName:suite];
        }
        return (int)JVOTestFailures;
    }
}

int main(void) {
    return JVOExecutePresenceTests();
}
