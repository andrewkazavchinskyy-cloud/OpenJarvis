#import "JVOContracts.h"

@implementation JVOPresenceSnapshot

- (instancetype)initWithDisplayAwake:(BOOL)displayAwake
                       sessionActive:(BOOL)sessionActive
               physicalInputObserved:(BOOL)physicalInputObserved
         selectedMicrophoneConnected:(BOOL)selectedMicrophoneConnected
                              reason:(NSString *)reason {
    self = [super init];
    if (self) {
        _displayAwake = displayAwake;
        _sessionActive = sessionActive;
        _physicalInputObserved = physicalInputObserved;
        _selectedMicrophoneConnected = selectedMicrophoneConnected;
        _armed = displayAwake && sessionActive && physicalInputObserved && selectedMicrophoneConnected;
        _reason = [reason copy];
    }
    return self;
}

@end

@implementation JVOCommandRequest

- (instancetype)initWithCommand:(NSString *)command
               workingDirectory:(NSString *)workingDirectory
                          model:(NSString *)model
                reasoningEffort:(NSString *)reasoningEffort {
    self = [super init];
    if (self) {
        _command = [command copy];
        _workingDirectory = [workingDirectory copy];
        _model = [model copy];
        _reasoningEffort = [reasoningEffort copy];
    }
    return self;
}

@end

@implementation JVOJobEvent

- (instancetype)initWithState:(JVOJobState)state
                     threadID:(NSString *)threadID
                      message:(NSString *)message
                    timestamp:(NSDate *)timestamp {
    self = [super init];
    if (self) {
        _state = state;
        _threadID = [threadID copy];
        _message = [message copy];
        _timestamp = timestamp;
    }
    return self;
}

@end
