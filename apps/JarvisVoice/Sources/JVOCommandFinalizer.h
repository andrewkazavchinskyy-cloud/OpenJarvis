#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface JVOCommandFinalizer : NSObject

@property(nonatomic, readonly) NSTimeInterval silenceInterval;
@property(nonatomic, readonly, getter=isFinalized) BOOL finalized;

- (instancetype)initWithSilenceInterval:(NSTimeInterval)silenceInterval NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Supplies the newest transcript for the current utterance. Returns a command exactly once
/// when an unnegated terminal marker is present; otherwise returns nil.
- (nullable NSString *)updateTranscript:(NSString *)transcript atTime:(NSTimeInterval)time;

/// Returns the latest nonempty transcript exactly once after the configured silence interval.
- (nullable NSString *)finalizeIfSilentAtTime:(NSTimeInterval)time;

/// Begins a new utterance and clears the once-only finalization latch.
- (void)reset;

@end

NS_ASSUME_NONNULL_END
