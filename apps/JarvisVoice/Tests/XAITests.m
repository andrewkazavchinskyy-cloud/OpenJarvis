#import <Foundation/Foundation.h>

#import "JVOXAIClient.h"

@interface JVOXAIClient (Testing)
+ (nullable NSString *)answerFromResponseData:(NSData *)data
                                   responseID:(NSString * _Nullable * _Nullable)responseID
                                        error:(NSError **)error;
+ (nullable NSString *)errorDescriptionFromResponseData:(NSData *)data;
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

static void TestCurrentResponsesSchema(void) {
    NSDictionary *response = @{
        @"id" : @"resp_test",
        @"output" : @[
            @{ @"type" : @"reasoning", @"content" : @[] },
            @{
                @"type" : @"message",
                @"role" : @"assistant",
                @"content" : @[
                    @{@"type" : @"output_text", @"text" : @"First sentence."},
                    @{@"type" : @"output_text", @"text" : @"Second sentence."},
                ],
            },
        ],
    };
    NSString *responseID = nil;
    NSError *error = nil;
    NSString *answer = [JVOXAIClient answerFromResponseData:JVOJSONData(response)
                                                 responseID:&responseID
                                                      error:&error];
    JVOAssert(error == nil &&
                  [answer isEqualToString:@"First sentence. Second sentence."] &&
                  [responseID isEqualToString:@"resp_test"],
              @"The current xAI Responses schema must parse deterministically.");
}

static void TestMalformedResponsesFailClosed(void) {
    for (id response in @[
             @{},
             @{@"choices" : @[@{@"message" : @{@"content" : @"legacy"}}]},
             @{@"output" : @[@{@"type" : @"message", @"content" : @[]}]}]) {
        NSError *error = nil;
        NSString *answer = [JVOXAIClient answerFromResponseData:JVOJSONData(response)
                                                     responseID:nil
                                                          error:&error];
        JVOAssert(answer == nil && [error.domain isEqualToString:JVOXAIClientErrorDomain],
                  @"Malformed or non-Responses payloads must fail closed.");
    }
    NSMutableData *oversized = [NSMutableData dataWithLength:129 * 1024];
    NSError *error = nil;
    JVOAssert([JVOXAIClient answerFromResponseData:oversized
                                       responseID:nil
                                            error:&error] == nil &&
                  [error.domain isEqualToString:JVOXAIClientErrorDomain],
              @"Oversized xAI responses must be rejected before parsing.");
}

static void TestProviderErrorMessageParsing(void) {
    NSString *message = [JVOXAIClient errorDescriptionFromResponseData:JVOJSONData(@{
        @"error" : @{@"message" : @"Unsupported request field"},
    })];
    JVOAssert([message isEqualToString:@"Unsupported request field"],
              @"Provider validation errors must remain diagnosable.");
    JVOAssert([JVOXAIClient errorDescriptionFromResponseData:JVOJSONData(@{})] == nil,
              @"Responses without a provider error must not invent one.");
}


int main(void) {
    @autoreleasepool {
        TestCurrentResponsesSchema();
        TestMalformedResponsesFailClosed();
        TestProviderErrorMessageParsing();
        puts("XAITests: PASS");
    }
    return 0;
}
