#import <Foundation/Foundation.h>

#import "JVOCommandFinalizer.h"
#import "JVOModelRouter.h"

static NSUInteger JVOFailureCount = 0;

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        JVOFailureCount++;
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
    }
}

static void JVOAssertEqualStrings(NSString *actual, NSString *expected, NSString *message) {
    BOOL equal = (actual == nil && expected == nil) || [actual isEqualToString:expected];
    if (!equal) {
        JVOFailureCount++;
        fprintf(stderr, "FAIL: %s (expected '%s', got '%s')\n",
                message.UTF8String,
                expected.UTF8String ?: "<nil>",
                actual.UTF8String ?: "<nil>");
    }
}

static void TestAllTerminalMarkers(void) {
    NSArray<NSString *> *markers = @[
        @"готово", @"КОНЕЦ", @"Выполняй", @"запускай", @"DONE", @"Execute", @"go ahead"
    ];
    for (NSString *marker in markers) {
        JVOCommandFinalizer *finalizer = [[JVOCommandFinalizer alloc] initWithSilenceInterval:2.0];
        NSString *transcript = [NSString stringWithFormat:@"Сохрани исходный текст, %@!!!", marker];
        NSString *command = [finalizer updateTranscript:transcript atTime:10.0];
        JVOAssertEqualStrings(command, @"Сохрани исходный текст,",
                              [NSString stringWithFormat:@"recognizes terminal marker %@", marker]);
    }

    JVOCommandFinalizer *punctuatedPhrase = [[JVOCommandFinalizer alloc] initWithSilenceInterval:2.0];
    NSString *command = [punctuatedPhrase updateTranscript:@"Open Spotify, GO—AHEAD?!" atTime:1.0];
    JVOAssertEqualStrings(command, @"Open Spotify,", @"normalizes punctuation inside a phrase marker");
}

static void TestMarkerBoundariesAndNormalization(void) {
    JVOCommandFinalizer *finalizer = [[JVOCommandFinalizer alloc] initWithSilenceInterval:2.0];
    NSString *decomposed = [@"Создай cafe\u0301, ГОТОВО…" decomposedStringWithCanonicalMapping];
    NSString *command = [finalizer updateTranscript:decomposed atTime:1.0];
    JVOAssertEqualStrings(command, @"Создай café,", @"normalizes Unicode before suffix matching");

    [finalizer reset];
    command = [finalizer updateTranscript:@"Скажи done внутри текста и продолжи, ГОТОВО!" atTime:2.0];
    JVOAssertEqualStrings(command, @"Скажи done внутри текста и продолжи,",
                          @"removes only the terminal marker");

    [finalizer reset];
    command = [finalizer updateTranscript:@"done встречается в начале, но команда продолжается" atTime:3.0];
    JVOAssert(command == nil, @"does not match a nonterminal marker");
}

static void TestNegatedAndEmptyMarkers(void) {
    NSArray<NSString *> *negated = @[
        @"Пока не выполняй.", @"Это не надо, запускай!", @"Do not execute!", @"Don't go ahead."
    ];
    for (NSString *transcript in negated) {
        JVOCommandFinalizer *finalizer = [[JVOCommandFinalizer alloc] initWithSilenceInterval:1.0];
        JVOAssert([finalizer updateTranscript:transcript atTime:5.0] == nil,
                  [NSString stringWithFormat:@"ignores negated marker in %@", transcript]);
        JVOAssert(!finalizer.isFinalized, @"negated marker does not latch immediate finalization");
        JVOAssertEqualStrings([finalizer finalizeIfSilentAtTime:6.0], transcript,
                              @"negated marker remains ordinary command text for silence finalization");
    }

    JVOCommandFinalizer *markerOnly = [[JVOCommandFinalizer alloc] initWithSilenceInterval:1.0];
    JVOAssert([markerOnly updateTranscript:@"ГОТОВО!" atTime:1.0] == nil,
              @"marker without a command does not execute");
    JVOAssert(!markerOnly.isFinalized, @"empty marker does not latch the utterance");
    JVOAssertEqualStrings([markerOnly updateTranscript:@"Открой окно, готово" atTime:2.0], @"Открой окно,",
                          @"command can follow an empty marker");
}

static void TestSilenceAndOnceOnlyExecution(void) {
    JVOCommandFinalizer *silence = [[JVOCommandFinalizer alloc] initWithSilenceInterval:3.0];
    JVOAssert([silence updateTranscript:@"Создай заметку" atTime:10.0] == nil,
              @"plain transcript waits for silence");
    JVOAssert([silence updateTranscript:@"Создай заметку" atTime:12.5] == nil,
              @"duplicate partial transcript does not execute");
    JVOAssert([silence finalizeIfSilentAtTime:12.999] == nil,
              @"silence threshold is exclusive below the boundary");
    JVOAssertEqualStrings([silence finalizeIfSilentAtTime:13.0], @"Создай заметку",
                          @"silence finalizes exactly at the configured boundary");
    JVOAssert([silence finalizeIfSilentAtTime:20.0] == nil,
              @"silence finalization executes only once");

    JVOCommandFinalizer *marker = [[JVOCommandFinalizer alloc] initWithSilenceInterval:1.0];
    JVOAssertEqualStrings([marker updateTranscript:@"Открой Spotify, done" atTime:1.0], @"Открой Spotify,",
                          @"terminal marker executes command");
    JVOAssert([marker updateTranscript:@"Открой Spotify, done" atTime:1.1] == nil,
              @"repeated final transcript cannot execute twice");
    JVOAssert([marker finalizeIfSilentAtTime:5.0] == nil,
              @"silence cannot duplicate marker execution");
    [marker reset];
    JVOAssertEqualStrings([marker updateTranscript:@"Открой Spotify, done" atTime:6.0], @"Открой Spotify,",
                          @"reset permits the same command as a new utterance");
}

static void JVOAssertRoute(NSString *command, NSString *model, NSString *effort, NSString *message) {
    JVOModelRoute *route = [JVOModelRouter routeForCommand:command];
    JVOAssertEqualStrings(route.model, model, [message stringByAppendingString:@" model"]);
    JVOAssertEqualStrings(route.reasoningEffort, effort, [message stringByAppendingString:@" effort"]);
}

static void TestModelRouting(void) {
    JVOAssertRoute(@"Открой Spotify и включи новый альбом Kendrick Lamar",
                   @"gpt-5.6-luna", @"low", @"short Russian media task");
    JVOAssertRoute(@"Launch GeForce NOW and open the latest game",
                   @"gpt-5.6-luna", @"low", @"short English UI task");
    JVOAssertRoute(@"Исправь гонку данных в очереди фоновых задач",
                   @"gpt-5.6-sol", @"high", @"normal complex task");
    JVOAssertRoute(@"Open the browser window with the saved profile and display the dashboard tab for the current account right now please",
                   @"gpt-5.6-sol", @"high", @"long UI task exceeds low-latency boundary");
    JVOAssertRoute(@"Исследуй варианты локального распознавания речи и приведи источники",
                   @"gpt-5.6-sol", @"max", @"explicit research task");
    JVOAssertRoute(@"Plan the migration and document the rollback strategy",
                   @"gpt-5.6-sol", @"max", @"explicit planning task");
    JVOAssertRoute(@"Open Spotify, then play the newest album",
                   @"gpt-5.6-sol", @"max", @"explicit multipart takes precedence over short media");
    JVOAssertRoute(@"Tasks:\n- inspect the logs\n- explain the failure",
                   @"gpt-5.6-sol", @"max", @"structured multipart task");
    JVOAssertRoute(@"", @"gpt-5.6-sol", @"high", @"empty command uses conservative default");
}

int main(void) {
    @autoreleasepool {
        TestAllTerminalMarkers();
        TestMarkerBoundariesAndNormalization();
        TestNegatedAndEmptyMarkers();
        TestSilenceAndOnceOnlyExecution();
        TestModelRouting();

        if (JVOFailureCount != 0) {
            fprintf(stderr, "%lu test assertion(s) failed\n", (unsigned long)JVOFailureCount);
            return 1;
        }
        printf("CoreTests: all assertions passed\n");
        return 0;
    }
}
