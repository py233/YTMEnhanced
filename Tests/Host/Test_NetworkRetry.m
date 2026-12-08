// A lookup that found nothing because a source failed on the network asks
// that source once more a few seconds later; "no match", refusals, a song
// that changed meanwhile and a second failure are left alone.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "Lyrics/YTMULyricsManager.h"
#import "Lyrics/YTMULyricsCache.h"

static YTMULyricsManager *RetryManager(NSArray *providers) {
    YTMUTestSetSettings(@{
        @"YTMUltimateIsEnabled": @YES,
        @"syncedLyricsEnabled": @YES,
        @"lyricsTranslationEnabled": @NO,
        @"lyricsRomanization": @NO,
        @"lyricsPreferredSource": @"auto",
        @"translationProvider": @"google-translate",   // no LLM → no AI re-pass
    });
    YTMULyricsManager *m = [YTMULyricsManager sharedManager];
    [m clearCurrent];
    [[YTMULyricsCache sharedCache] clearAll];
    [m setValue:providers forKey:@"providers"];
    [m setValue:@0.5 forKey:@"networkRetrySeconds"];
    [m setValue:[NSMutableSet set] forKey:@"networkRetriedVideoIds"];
    return m;
}

static NSError *Dropped(void) {
    return [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNetworkConnectionLost
                           userInfo:@{NSLocalizedDescriptionKey: @"The network connection was lost."}];
}

static BOOL Settles(YTMULyricsManager *m, YTMULyricsFetchState state) {
    return YTMUTestWaitUntil(5, ^BOOL{ return m.state == state; });
}

YTMU_TEST(NetworkRetry_droppedSource_isAskedAgain_andItsLyricsShown) {
    YTMUTestFakeLyricsProvider *net = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"Net"];
    YTMUTestFakeLyricsProvider *none = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"None"];
    net.error = Dropped();
    YTMULyricsManager *m = RetryManager(@[net, none]);

    [m refreshWithInfo:YTMUTestInfo(@"v-retry", @"Retry Song", @"Artist")];
    YTMU_ASSERT(Settles(m, YTMULyricsFetchStateError), "first pass should end with nothing");
    YTMU_ASSERT_EQ_INT(net.searchCount, 1);
    // the network is back
    net.error = nil;
    net.result = YTMUTestSyncedResult(@"Net", @"Retry Song", @"Artist", 9);
    YTMU_ASSERT(Settles(m, YTMULyricsFetchStateDone), "the retry should show the lyrics");
    YTMU_ASSERT_EQ_STR(m.currentResult.sourceName, @"Net");
    YTMU_ASSERT_EQ_INT(net.searchCount, 2);
    YTMU_ASSERT_EQ_INT(none.searchCount, 1);   // answered "no match": not asked again
    [m setValue:@6.0 forKey:@"networkRetrySeconds"];
}

YTMU_TEST(NetworkRetry_refusalAndNoMatch_areNotRetried) {
    YTMUTestFakeLyricsProvider *refused = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"Refused"];
    YTMUTestFakeLyricsProvider *none = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"None"];
    refused.error = [NSError errorWithDomain:@"YTMUGenius" code:429 userInfo:@{NSLocalizedDescriptionKey: @"HTTP 429"}];
    YTMULyricsManager *m = RetryManager(@[refused, none]);

    [m refreshWithInfo:YTMUTestInfo(@"v-refused", @"Refused Song", @"Artist")];
    YTMU_ASSERT(Settles(m, YTMULyricsFetchStateError), "pass should end with nothing");
    YTMUTestWaitUntil(1.5, ^BOOL{ return NO; });
    YTMU_ASSERT_EQ_INT(refused.searchCount, 1);
    YTMU_ASSERT_EQ_INT(none.searchCount, 1);
    YTMU_ASSERT(m.state == YTMULyricsFetchStateError);
    [m setValue:@6.0 forKey:@"networkRetrySeconds"];
}

YTMU_TEST(NetworkRetry_onlyOncePerVideo) {
    YTMUTestFakeLyricsProvider *net = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"Net"];
    net.error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil];
    YTMULyricsManager *m = RetryManager(@[net]);

    [m refreshWithInfo:YTMUTestInfo(@"v-once", @"Once Song", @"Artist")];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return net.searchCount == 2; }), "one retry expected, got %lu", (unsigned long)net.searchCount);
    YTMUTestWaitUntil(1.5, ^BOOL{ return NO; });
    YTMU_ASSERT_EQ_INT(net.searchCount, 2);
    // the second refresh of the same video (YouTube's own title) asks as usual, without another retry
    [m refreshWithInfo:YTMUTestInfo(@"v-once", @"Once Song (Official)", @"Artist")];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return net.searchCount == 3; }), "refresh should ask");
    YTMUTestWaitUntil(1.5, ^BOOL{ return NO; });
    YTMU_ASSERT_EQ_INT(net.searchCount, 3);
    [m setValue:@6.0 forKey:@"networkRetrySeconds"];
}

YTMU_TEST(NetworkRetry_songChangedMeanwhile_isNotRetried) {
    YTMUTestFakeLyricsProvider *net = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"Net"];
    net.error = Dropped();
    YTMULyricsManager *m = RetryManager(@[net]);

    [m refreshWithInfo:YTMUTestInfo(@"v-first", @"First Song", @"Artist")];
    YTMU_ASSERT(Settles(m, YTMULyricsFetchStateError), "first song ends with nothing");
    net.error = nil;
    net.result = YTMUTestSyncedResult(@"Net", @"Second Song", @"Artist", 5);
    [m refreshWithInfo:YTMUTestInfo(@"v-second", @"Second Song", @"Artist")];
    YTMU_ASSERT(Settles(m, YTMULyricsFetchStateDone), "second song found");
    YTMUTestWaitUntil(1.5, ^BOOL{ return NO; });
    YTMU_ASSERT_EQ_INT(net.searchCount, 2);   // first song once, second song once: no retry for the first
    YTMU_ASSERT_EQ_STR(m.currentResult.title, @"Second Song");
    [m setValue:@6.0 forKey:@"networkRetrySeconds"];
}
