#import <Foundation/Foundation.h>

#import "JVOCommandFinalizer.h"
#import "JVOCommandClassifier.h"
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

static void JVOAssertRoute(NSString *command, NSString *provider, NSString *model,
                           NSString *effort, NSString *message) {
    JVOModelRoute *route = [JVOModelRouter routeForCommand:command];
    JVOAssertEqualStrings(route.provider, provider,
                          [message stringByAppendingString:@" provider"]);
    JVOAssertEqualStrings(route.model, model, [message stringByAppendingString:@" model"]);
    JVOAssertEqualStrings(route.reasoningEffort, effort, [message stringByAppendingString:@" effort"]);
}

static void TestModelRouting(void) {
    JVOAssertRoute(@"Открой Spotify и включи новый альбом Kendrick Lamar",
                   JVOProviderCodex, @"gpt-5.6-luna", @"low", @"short Russian media task");
    JVOAssertRoute(@"Launch GeForce NOW and open the latest game",
                   JVOProviderCodex, @"gpt-5.6-luna", @"low", @"short English UI task");
    JVOAssertRoute(@"Исправь гонку данных в очереди фоновых задач",
                   JVOProviderCodex, @"gpt-5.6-sol", @"high", @"normal complex task");
    JVOAssertRoute(@"Open the browser window with the saved profile and display the dashboard tab for the current account right now please",
                   JVOProviderCodex, @"gpt-5.6-sol", @"high",
                   @"long UI task exceeds low-latency boundary");
    JVOAssertRoute(@"Исследуй варианты локального распознавания речи и приведи источники",
                   JVOProviderCodex, @"gpt-5.6-sol", @"max", @"explicit research task");
    JVOAssertRoute(@"Plan the migration and document the rollback strategy",
                   JVOProviderCodex, @"gpt-5.6-sol", @"max", @"explicit planning task");
    JVOAssertRoute(@"Open Spotify, then play the newest album",
                   JVOProviderCodex, @"gpt-5.6-sol", @"max",
                   @"explicit multipart takes precedence over short media");
    JVOAssertRoute(@"Tasks:\n- inspect the logs\n- explain the failure",
                   JVOProviderCodex, @"gpt-5.6-sol", @"max", @"structured multipart task");
    JVOAssertRoute(@"", JVOProviderCodex, @"gpt-5.6-sol", @"high",
                   @"empty command uses conservative default");

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id previousProvider = [defaults objectForKey:JVOQuestionProviderDefaultsKey];
    id previousModel = [defaults objectForKey:JVOOpenRouterModelDefaultsKey];
    @try {
        [defaults setObject:JVOProviderOpenRouter forKey:JVOQuestionProviderDefaultsKey];
        [defaults setObject:@"anthropic/claude-opus-5-fast"
                     forKey:JVOOpenRouterModelDefaultsKey];
        JVOAssertRoute(@"Какой сегодня день?", JVOProviderOpenRouter,
                       @"anthropic/claude-opus-5-fast", @"low",
                       @"OpenRouter questions preserve the selected model");
        [defaults setObject:JVOProviderXAI forKey:JVOQuestionProviderDefaultsKey];
        JVOAssertRoute(@"What time is it?", JVOProviderXAI, @"grok-4.5", @"low",
                       @"Grok can be selected explicitly");
        [defaults setObject:JVOProviderAutomatic forKey:JVOQuestionProviderDefaultsKey];
        JVOAssertRoute(@"What time is it?", JVOProviderAutomatic, @"grok-4.5", @"low",
                       @"Automatic cloud fallback remains explicit");
    } @finally {
        if (previousProvider == nil) {
            [defaults removeObjectForKey:JVOQuestionProviderDefaultsKey];
        } else {
            [defaults setObject:previousProvider forKey:JVOQuestionProviderDefaultsKey];
        }
        if (previousModel == nil) {
            [defaults removeObjectForKey:JVOOpenRouterModelDefaultsKey];
        } else {
            [defaults setObject:previousModel forKey:JVOOpenRouterModelDefaultsKey];
        }
    }
}

static void TestCommandClassification(void) {
    JVOCommandClassification *russianQuestion =
        [JVOCommandClassifier classificationForCommand:@"Какой новый альбом выпустил Kendrick Lamar?"];
    JVOAssert(russianQuestion.kind == JVOCommandKindQuestion,
              @"classifies a Russian question");
    JVOCommandClassification *englishQuestion =
        [JVOCommandClassifier classificationForCommand:@"Tell me what is playing in Spotify"];
    JVOAssert(englishQuestion.kind == JVOCommandKindQuestion,
              @"classifies an English question");
    JVOCommandClassification *routineMedia =
        [JVOCommandClassifier classificationForCommand:@"Выключи музыку в Spotify"];
    JVOAssert(routineMedia.kind == JVOCommandKindAction &&
                  routineMedia.risk == JVOCommandRiskRoutine,
              @"media playback remains a routine action");
    NSArray<NSString *> *riskyCommands = @[
        @"Удалить этот файл", @"Выключить Mac mini", @"Отправить письмо",
        @"Оплатить заказ", @"Перезагрузить компьютер", @"Установить приложение"
    ];
    for (NSString *command in riskyCommands) {
        JVOCommandClassification *classification =
            [JVOCommandClassifier classificationForCommand:command];
        JVOAssert(classification.risk == JVOCommandRiskConfirmationRequired,
                  [NSString stringWithFormat:@"requires confirmation for %@", command]);
    }
}

int main(void) {
    @autoreleasepool {
        TestAllTerminalMarkers();
        TestMarkerBoundariesAndNormalization();
        TestNegatedAndEmptyMarkers();
        TestSilenceAndOnceOnlyExecution();
        TestModelRouting();
        TestCommandClassification();

        if (JVOFailureCount != 0) {
            fprintf(stderr, "%lu test assertion(s) failed\n", (unsigned long)JVOFailureCount);
            return 1;
        }
        printf("CoreTests: all assertions passed\n");
        return 0;
    }
}
