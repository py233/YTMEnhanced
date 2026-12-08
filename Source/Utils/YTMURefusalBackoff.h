#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// How long a source is left alone after it refuses a request (a rate limit, a
// WAF answer): the first refusal pauses for `base` (or the server's
// Retry-After), each further refusal in a row doubles that, up to `max`, and
// an answered request resets the count. Asking on through a rate limit at a
// fixed interval is what keeps it in force. Thread-safe.
@interface YTMURefusalBackoff : NSObject

- (instancetype)initWithBase:(NSTimeInterval)base max:(NSTimeInterval)max NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly) NSTimeInterval base;
@property (nonatomic, readonly) NSTimeInterval max;
@property (nonatomic, readonly, getter=isPaused) BOOL paused;
@property (nonatomic, readonly) NSUInteger refusalsInARow;

// Notes a refusal and returns the pause it started: `wait` (the server's
// Retry-After, or `base`) doubled per refusal before it in a row, at most
// `max`. A refusal while already paused came from a request sent alongside the
// one that started the pause: it neither lengthens the pause nor counts, and
// returns 0.
- (NSTimeInterval)noteRefusalWaiting:(NSTimeInterval)wait;
- (void)noteAnswered;
// Pauses for at least `seconds` without counting a refusal (a fixed cooldown).
- (void)pauseFor:(NSTimeInterval)seconds;

@end

NS_ASSUME_NONNULL_END
