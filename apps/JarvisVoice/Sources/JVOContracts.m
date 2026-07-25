#import "JVOContracts.h"

NSString *const JVOProviderAutomatic = @"automatic";
NSString *const JVOProviderCodex = @"codex";
NSString *const JVOProviderXAI = @"xai";
NSString *const JVOProviderGemini = @"gemini";
NSString *const JVOProviderOpenRouter = @"openrouter";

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
                       provider:(NSString *)provider
                          model:(NSString *)model
                reasoningEffort:(NSString *)reasoningEffort {
    self = [super init];
    if (self) {
        _command = [command copy];
        _workingDirectory = [workingDirectory copy];
        _provider = [provider copy];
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
    return [self initWithState:state threadID:threadID message:message
                      provider:nil model:nil timestamp:timestamp];
}

- (instancetype)initWithState:(JVOJobState)state
                     threadID:(NSString *)threadID
                      message:(NSString *)message
                     provider:(NSString *)provider
                        model:(NSString *)model
                    timestamp:(NSDate *)timestamp {
    self = [super init];
    if (self) {
        _state = state;
        _threadID = [threadID copy];
        _message = [message copy];
        _provider = [provider copy];
        _model = [model copy];
        _timestamp = timestamp;
    }
    return self;
}

@end
