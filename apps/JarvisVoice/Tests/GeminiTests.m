#import <Foundation/Foundation.h>

#import "JVOGeminiClient.h"

@interface JVOGeminiClient (Testing)
+ (nullable NSString *)answerFromResponseData:(NSData *)data
                                interactionID:(NSString * _Nullable * _Nullable)interactionID
                                         error:(NSError **)error;
@end

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static NSData *JVOJSONData(id object) {
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:&error];
    JVOAssert(data != nil, [NSString stringWithFormat:@"Fixture serialization failed: %@", error]);
    return data;
}

static void TestCurrentInteractionSchema(void) {
    NSDictionary *response = @{
        @"id" : @"interaction_test",
        @"steps" : @[
            @{
                @"type" : @"user_input",
                @"content" : @[@{@"type" : @"text", @"text" : @"private question"}],
            },
            @{
                @"type" : @"model_output",
                @"content" : @[
                    @{@"type" : @"text", @"text" : @"First sentence."},
                    @{@"type" : @"text", @"text" : @"Second sentence."},
                ],
            },
        ],
    };
    NSString *interactionID = nil;
    NSError *error = nil;
    NSString *answer = [JVOGeminiClient answerFromResponseData:JVOJSONData(response)
                                                 interactionID:&interactionID
                                                          error:&error];
    JVOAssert(error == nil &&
                  [answer isEqualToString:@"First sentence. Second sentence."] &&
                  [interactionID isEqualToString:@"interaction_test"],
              @"The current Interactions steps schema must parse deterministically.");
}

static void TestMalformedAndLegacyResponsesFailClosed(void) {
    for (id response in @[
             @{},
             @{@"outputs" : @[@{@"type" : @"text", @"text" : @"legacy"}]},
             @{@"steps" : @[@{@"type" : @"model_output", @"content" : @[]}]}]) {
        NSError *error = nil;
        NSString *answer = [JVOGeminiClient answerFromResponseData:JVOJSONData(response)
                                                     interactionID:nil
                                                              error:&error];
        JVOAssert(answer == nil &&
                      [error.domain isEqualToString:JVOGeminiClientErrorDomain],
                  @"Malformed or legacy responses must fail closed.");
    }
    NSMutableData *oversized = [NSMutableData dataWithLength:129 * 1024];
    NSError *error = nil;
    JVOAssert([JVOGeminiClient answerFromResponseData:oversized
                                        interactionID:nil
                                                 error:&error] == nil &&
                  [error.domain isEqualToString:JVOGeminiClientErrorDomain],
              @"Oversized provider responses must be rejected before parsing.");
}


int main(void) {
    @autoreleasepool {
        TestCurrentInteractionSchema();
        TestMalformedAndLegacyResponsesFailClosed();
        puts("GeminiTests: PASS");
    }
    return 0;
}
