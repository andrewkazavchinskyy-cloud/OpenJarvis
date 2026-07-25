#import "JVOPresenceMonitor.h"

#import <CoreGraphics/CoreGraphics.h>
#import <math.h>

static const NSTimeInterval JVOPresencePollInterval = 0.25;
static const NSTimeInterval JVOWakeInputGraceInterval = 1.0;

@interface JVOPresenceMonitor ()
@property(nonatomic, strong) id<JVOAudioDeviceMonitoring> audioDeviceMonitor;
@property(nonatomic, strong) NSNotificationCenter *notificationCenter;
@property(nonatomic, copy) JVOPresenceBooleanProbe displayAwakeProbe;
@property(nonatomic, copy) JVOPresenceBooleanProbe sessionActiveProbe;
@property(nonatomic, copy) JVOPresenceTimeProbe HIDIdleProbe;
@property(nonatomic, copy) JVOPresenceTimeProbe monotonicProbe;
@property(nonatomic, copy, nullable) JVOPresenceHandler handler;
@property(nonatomic, strong, readwrite, nullable) JVOPresenceSnapshot *currentSnapshot;
@property(nonatomic) BOOL started;
@property(nonatomic) BOOL displayAwake;
@property(nonatomic) BOOL sessionActive;
@property(nonatomic) BOOL physicalInputObserved;
@property(nonatomic) NSTimeInterval witnessEpoch;
@property(nonatomic, strong, nullable) dispatch_source_t HIDTimer;
@end

@implementation JVOPresenceMonitor

static BOOL JVODisplayAwake(void) {
    return !CGDisplayIsAsleep(CGMainDisplayID());
}

static BOOL JVOSessionActive(void) {
    CFDictionaryRef session = CGSessionCopyCurrentDictionary();
    if (session == NULL) {
        return NO;
    }
    NSDictionary *dictionary = CFBridgingRelease(session);
    NSNumber *onConsole = dictionary[(__bridge NSString *)kCGSessionOnConsoleKey];
    NSNumber *loginDone = dictionary[(__bridge NSString *)kCGSessionLoginDoneKey];
    return onConsole.boolValue && loginDone.boolValue;
}

static NSTimeInterval JVOHIDIdleTime(void) {
    return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState,
                                                  kCGAnyInputEventType);
}

- (instancetype)init {
    return [self initWithAudioDeviceMonitor:[[JVOAudioDeviceMonitor alloc] init]];
}

- (instancetype)initWithAudioDeviceMonitor:(id<JVOAudioDeviceMonitoring>)audioDeviceMonitor {
    return [self initWithAudioDeviceMonitor:audioDeviceMonitor
                 workspaceNotificationCenter:NSWorkspace.sharedWorkspace.notificationCenter
                           displayAwakeProbe:^{
                               return JVODisplayAwake();
                           }
                           sessionActiveProbe:^{
                               return JVOSessionActive();
                           }
                                 HIDIdleProbe:^{
                                     return JVOHIDIdleTime();
                                 }
                               monotonicProbe:^{
                                   return NSProcessInfo.processInfo.systemUptime;
                               }];
}

- (instancetype)initWithAudioDeviceMonitor:(id<JVOAudioDeviceMonitoring>)audioDeviceMonitor
                workspaceNotificationCenter:(NSNotificationCenter *)notificationCenter
                          displayAwakeProbe:(JVOPresenceBooleanProbe)displayAwakeProbe
                          sessionActiveProbe:(JVOPresenceBooleanProbe)sessionActiveProbe
                                HIDIdleProbe:(JVOPresenceTimeProbe)HIDIdleProbe
                              monotonicProbe:(JVOPresenceTimeProbe)monotonicProbe {
    self = [super init];
    if (self) {
        _audioDeviceMonitor = audioDeviceMonitor;
        _notificationCenter = notificationCenter;
        _displayAwakeProbe = [displayAwakeProbe copy];
        _sessionActiveProbe = [sessionActiveProbe copy];
        _HIDIdleProbe = [HIDIdleProbe copy];
        _monotonicProbe = [monotonicProbe copy];
    }
    return self;
}

- (void)startWithHandler:(JVOPresenceHandler)handler {
    self.handler = handler;
    if (self.started) {
        [self emitSnapshotIfChanged];
        return;
    }
    self.started = YES;
    self.currentSnapshot = nil;
    self.displayAwake = self.displayAwakeProbe();
    self.sessionActive = self.sessionActiveProbe();
    self.physicalInputObserved = NO;
    self.witnessEpoch = self.monotonicProbe();

    [self.notificationCenter addObserver:self
                                selector:@selector(screensDidSleep:)
                                    name:NSWorkspaceScreensDidSleepNotification
                                  object:nil];
    [self.notificationCenter addObserver:self
                                selector:@selector(screensDidWake:)
                                    name:NSWorkspaceScreensDidWakeNotification
                                  object:nil];
    [self.notificationCenter addObserver:self
                                selector:@selector(sessionDidResignActive:)
                                    name:NSWorkspaceSessionDidResignActiveNotification
                                  object:nil];
    [self.notificationCenter addObserver:self
                                selector:@selector(sessionDidBecomeActive:)
                                    name:NSWorkspaceSessionDidBecomeActiveNotification
                                  object:nil];

    __weak typeof(self) weakSelf = self;
    [self.audioDeviceMonitor startWithChangeHandler:^{
        [weakSelf emitSnapshotIfChanged];
    }];
    [self updateHIDTimer];
    [self refreshPhysicalInputWitness];
    [self emitSnapshotIfChanged];
}

- (void)stop {
    if (!self.started) {
        return;
    }
    self.started = NO;
    [self.notificationCenter removeObserver:self];
    [self cancelHIDTimer];
    [self.audioDeviceMonitor stop];
    self.handler = nil;
    self.currentSnapshot = nil;
    self.physicalInputObserved = NO;
}

- (void)screensDidSleep:(NSNotification *)notification {
    (void)notification;
    self.displayAwake = NO;
    self.physicalInputObserved = NO;
    [self updateHIDTimer];
    [self emitSnapshotIfChanged];
}

- (void)screensDidWake:(NSNotification *)notification {
    (void)notification;
    self.displayAwake = YES;
    [self beginPhysicalWitnessEpoch];
}

- (void)sessionDidResignActive:(NSNotification *)notification {
    (void)notification;
    self.sessionActive = NO;
    self.physicalInputObserved = NO;
    [self updateHIDTimer];
    [self emitSnapshotIfChanged];
}

- (void)sessionDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    self.sessionActive = YES;
    [self beginPhysicalWitnessEpoch];
}

- (void)beginPhysicalWitnessEpoch {
    self.physicalInputObserved = NO;
    self.witnessEpoch = self.monotonicProbe();
    [self updateHIDTimer];
    [self refreshPhysicalInputWitness];
    [self emitSnapshotIfChanged];
}

- (void)refreshPhysicalInputWitness {
    if (!self.started || self.physicalInputObserved || !self.displayAwake || !self.sessionActive) {
        return;
    }
    NSTimeInterval now = self.monotonicProbe();
    NSTimeInterval idleTime = self.HIDIdleProbe();
    if (!isfinite(now) || !isfinite(idleTime) || idleTime < 0.0) {
        [self emitSnapshotIfChanged];
        return;
    }

    NSTimeInterval mostRecentHIDEvent = now - idleTime;
    if (mostRecentHIDEvent + JVOWakeInputGraceInterval < self.witnessEpoch) {
        return;
    }
    self.physicalInputObserved = YES;
    [self cancelHIDTimer];
    [self emitSnapshotIfChanged];
}

- (void)updateHIDTimer {
    BOOL needsTimer = self.started && self.displayAwake && self.sessionActive &&
                      !self.physicalInputObserved;
    if (!needsTimer) {
        [self cancelHIDTimer];
        return;
    }
    if (self.HIDTimer != nil) {
        return;
    }

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,
                                                      0,
                                                      0,
                                                      dispatch_get_main_queue());
    if (timer == nil) {
        return;
    }
    uint64_t interval = (uint64_t)(JVOPresencePollInterval * NSEC_PER_SEC);
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)interval),
                              interval,
                              interval / 10);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        [weakSelf refreshPhysicalInputWitness];
    });
    self.HIDTimer = timer;
    dispatch_resume(timer);
}

- (void)cancelHIDTimer {
    dispatch_source_t timer = self.HIDTimer;
    if (timer == nil) {
        return;
    }
    self.HIDTimer = nil;
    dispatch_source_cancel(timer);
}

- (void)emitSnapshotIfChanged {
    if (!self.started) {
        return;
    }
    BOOL microphoneConnected = self.audioDeviceMonitor.selectedDeviceUID.length > 0 &&
                               self.audioDeviceMonitor.selectedDeviceConnected;
    NSString *reason = nil;
    if (!self.displayAwake) {
        reason = @"Display is asleep.";
    } else if (!self.sessionActive) {
        reason = @"User session is inactive.";
    } else if (!self.physicalInputObserved) {
        reason = @"Waiting for physical input after wake.";
    } else if (!microphoneConnected) {
        reason = @"Configured physical microphone is unavailable.";
    } else {
        reason = @"Presence confirmed.";
    }

    JVOPresenceSnapshot *snapshot = [[JVOPresenceSnapshot alloc]
        initWithDisplayAwake:self.displayAwake
              sessionActive:self.sessionActive
      physicalInputObserved:self.physicalInputObserved
selectedMicrophoneConnected:microphoneConnected
                     reason:reason];
    JVOPresenceSnapshot *previous = self.currentSnapshot;
    if (previous != nil && previous.displayAwake == snapshot.displayAwake &&
        previous.sessionActive == snapshot.sessionActive &&
        previous.physicalInputObserved == snapshot.physicalInputObserved &&
        previous.selectedMicrophoneConnected == snapshot.selectedMicrophoneConnected &&
        [previous.reason isEqualToString:snapshot.reason]) {
        return;
    }
    self.currentSnapshot = snapshot;
    JVOPresenceHandler handler = self.handler;
    if (handler != nil) {
        handler(snapshot);
    }
}

- (void)dealloc {
    [self.notificationCenter removeObserver:self];
    [self cancelHIDTimer];
    [self.audioDeviceMonitor stop];
}

@end
