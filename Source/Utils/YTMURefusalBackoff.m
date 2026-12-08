#import "YTMURefusalBackoff.h"

@implementation YTMURefusalBackoff {
    NSTimeInterval _pausedUntil;  // guarded by @synchronized (self)
    NSUInteger _refusalsInARow;   // guarded by @synchronized (self)
}

- (instancetype)initWithBase:(NSTimeInterval)base max:(NSTimeInterval)max {
    self = [super init];
    if (self) {
        _base = base;
        _max = MAX(base, max);
    }
    return self;
}

- (BOOL)isPaused {
    @synchronized (self) {
        return _pausedUntil > [[NSDate date] timeIntervalSince1970];
    }
}

- (NSUInteger)refusalsInARow {
    @synchronized (self) {
        return _refusalsInARow;
    }
}

- (NSTimeInterval)noteRefusalWaiting:(NSTimeInterval)wait {
    @synchronized (self) {
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if (_pausedUntil > now) return 0;
        NSTimeInterval pause = wait > 0 ? wait : _base;
        pause = MIN(_max, pause * (double)(1u << MIN(_refusalsInARow, (NSUInteger)10)));
        _refusalsInARow += 1;
        _pausedUntil = now + pause;
        return pause;
    }
}

- (void)noteAnswered {
    @synchronized (self) {
        _refusalsInARow = 0;
    }
}

- (void)pauseFor:(NSTimeInterval)seconds {
    @synchronized (self) {
        _pausedUntil = MAX(_pausedUntil, [[NSDate date] timeIntervalSince1970] + seconds);
    }
}

@end
