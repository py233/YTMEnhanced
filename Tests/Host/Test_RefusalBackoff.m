// The pause a source gets after refusing a request (NetEase 405, Genius 429,
// Musixmatch 403): doubled per refusal in a row, capped, reset by an answer,
// and not lengthened by requests that were already in flight.
#import "YTMUTestKit.h"
#import "Utils/YTMURefusalBackoff.h"

static BOOL YTMUTestWaitUnpaused(YTMURefusalBackoff *backoff) {
    return YTMUTestWaitUntil(2, ^BOOL{ return !backoff.isPaused; });
}

YTMU_TEST(RefusalBackoff_doublesPerRefusalInARow_upToTheCap_andAnAnswerResets) {
    YTMURefusalBackoff *backoff = [[YTMURefusalBackoff alloc] initWithBase:0.05 max:0.3];
    YTMU_ASSERT(!backoff.isPaused, "a new back-off should not be paused");
    NSTimeInterval expected[] = {0.05, 0.1, 0.2, 0.3, 0.3};
    for (int i = 0; i < 5; i++) {
        NSTimeInterval pause = [backoff noteRefusalWaiting:0];
        YTMU_ASSERT(fabs(pause - expected[i]) < 0.001, "refusal %d: expected %.2f s, got %.3f", i + 1, expected[i], pause);
        YTMU_ASSERT(backoff.isPaused, "refusal %d should pause", i + 1);
        YTMU_ASSERT(YTMUTestWaitUnpaused(backoff), "the pause after refusal %d never ended", i + 1);
    }
    [backoff noteAnswered];
    YTMU_ASSERT(fabs([backoff noteRefusalWaiting:0] - 0.05) < 0.001, "an answer should start the count again");
}

YTMU_TEST(RefusalBackoff_refusalWhilePaused_neitherCountsNorLengthens) {
    YTMURefusalBackoff *backoff = [[YTMURefusalBackoff alloc] initWithBase:0.2 max:5];
    YTMU_ASSERT(fabs([backoff noteRefusalWaiting:0] - 0.2) < 0.001, "the first refusal pauses for the base");
    // Two more requests sent alongside the first are refused too.
    YTMU_ASSERT([backoff noteRefusalWaiting:0] == 0, "a refusal while paused starts nothing");
    YTMU_ASSERT([backoff noteRefusalWaiting:0] == 0, "a refusal while paused starts nothing");
    YTMU_ASSERT_EQ_INT(backoff.refusalsInARow, 1);
    YTMU_ASSERT(YTMUTestWaitUnpaused(backoff), "the pause never ended");
    YTMU_ASSERT(fabs([backoff noteRefusalWaiting:0] - 0.4) < 0.001, "the next refusal in a row doubles once");
}

YTMU_TEST(RefusalBackoff_retryAfterIsTheBase_andAFixedPauseDoesNotCount) {
    YTMURefusalBackoff *backoff = [[YTMURefusalBackoff alloc] initWithBase:0.05 max:1];
    YTMU_ASSERT(fabs([backoff noteRefusalWaiting:0.15] - 0.15) < 0.001, "a Retry-After replaces the base");
    YTMU_ASSERT(YTMUTestWaitUnpaused(backoff), "the pause never ended");
    YTMU_ASSERT(fabs([backoff noteRefusalWaiting:0.15] - 0.3) < 0.001, "and is doubled like it");
    YTMU_ASSERT(YTMUTestWaitUnpaused(backoff), "the pause never ended");
    [backoff noteAnswered];
    [backoff pauseFor:0.1];
    YTMU_ASSERT(backoff.isPaused, "pauseFor should pause");
    YTMU_ASSERT_EQ_INT(backoff.refusalsInARow, 0);
}
