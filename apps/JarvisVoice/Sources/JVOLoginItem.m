#import "JVOLoginItem.h"

@interface JVOLoginItem ()
@property(nonatomic, strong) id<JVOLoginItemServicing> service;
@end

@implementation JVOLoginItem

- (instancetype)init {
    id<JVOLoginItemServicing> service = (id<JVOLoginItemServicing>)SMAppService.mainAppService;
    return [self initWithService:service];
}

- (instancetype)initWithService:(id<JVOLoginItemServicing>)service {
    self = [super init];
    if (self) {
        _service = service;
    }
    return self;
}

- (BOOL)isEnabled {
    return self.service.status == SMAppServiceStatusEnabled;
}

- (BOOL)requiresApproval {
    return self.service.status == SMAppServiceStatusRequiresApproval;
}

- (BOOL)setEnabled:(BOOL)enabled error:(NSError * _Nullable __autoreleasing *)error {
    if (enabled == self.enabled) {
        return YES;
    }
    if (enabled) {
        return [self.service registerAndReturnError:error];
    }
    return [self.service unregisterAndReturnError:error];
}

@end
