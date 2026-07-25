#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, JVOCommandKind) {
    JVOCommandKindAction,
    JVOCommandKindQuestion,
};

typedef NS_ENUM(NSInteger, JVOCommandRisk) {
    JVOCommandRiskRoutine,
    JVOCommandRiskConfirmationRequired,
};

@interface JVOCommandClassification : NSObject
@property(nonatomic, readonly) JVOCommandKind kind;
@property(nonatomic, readonly) JVOCommandRisk risk;
- (instancetype)initWithKind:(JVOCommandKind)kind
                        risk:(JVOCommandRisk)risk NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface JVOCommandClassifier : NSObject
+ (JVOCommandClassification *)classificationForCommand:(NSString *)command;
@end

NS_ASSUME_NONNULL_END
