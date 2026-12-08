// Scrobble name resolution since Last.fm made every method but scrobbling
// and sign-in Pro-only (1 December 2026, error 33 otherwise): the resolver
// no longer asks Last.fm, so a signed-in Last.fm account does not hold the
// LLM title back, and the old Last.fm lookup cache is deleted.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestFakeLLM.h"
#import "Scrobbling/YTMUScrobbleResolver.h"
#import "Scrobbling/YTMUScrobbleTypes.h"
#import "Lyrics/YTMULyricsTitleNormalizer.h"
#import "Translation/YTMUTranslator.h"
#import "Utils/YTMUSettings.h"

static NSDictionary *RSLastFMSignedIn(void) {
    return @{@"YTMUltimateIsEnabled": @YES, @"scrobblingEnabled": @YES, @"scrobbleDebugLogs": @NO,
             @"lastfm_enabled": @YES, @"lastfm_apiKey": @"key", @"lastfm_apiSecret": @"secret",
             @"lastfm_sessionKey": @"session", @"lastfm_username": @"someone",
             @"translationProvider": @"fake"};
}

YTMU_TEST(ScrobbleResolver_deletesTheRetiredLastFMLookupCache) {
    NSMutableDictionary *settings = [RSLastFMSignedIn() mutableCopy];
    settings[@"lastfm_correctionCache"] = @{@"ナミ|Keoru": @{@"ts": @1, @"track": @"ナミ", @"artist": @"Keoru"}};
    settings[@"listenbrainz_metadataCache"] = @{@"ナミ|Keoru": @{@"ts": @1, @"recordingMBID": @""}};
    YTMUTestSetSettings(settings);
    (void)[[YTMUScrobbleResolver alloc] init];
    YTMU_ASSERT(YTMUTestSettings()[@"lastfm_correctionCache"] == nil, "the Last.fm lookup cache should be gone");
    YTMU_ASSERT(YTMUTestSettings()[@"listenbrainz_metadataCache"] != nil, "the ListenBrainz cache stays");
}

YTMU_TEST(ScrobbleResolver_lastFMSignedIn_titleComesFromTheLLM_artistStaysCleaned) {
    YTMUTestSetSettings(RSLastFMSignedIn());   // ListenBrainz has no token: its lookup is skipped
    YTMUTestFakeLLM *llm = [[YTMUTestFakeLLM alloc] init];
    llm.responseText = @"{\"title_primary\":\"ナミ\",\"title_alts\":[],\"artist_primary\":\"Someone Else\",\"artist_alts\":[],\"language\":\"ja\",\"confidence\":0.95}";
    YTMUTranslator *translator = [YTMUTranslator sharedTranslator];
    id savedProviders = [translator valueForKey:@"providers"];
    [translator setValue:@{@"fake": llm} forKey:@"providers"];
    [[YTMULyricsTitleNormalizer sharedNormalizer] clearCache];

    YTMUScrobbleResolver *resolver = [[YTMUScrobbleResolver alloc] init];
    YTMUListen *listen = [[YTMUListen alloc] init];
    listen.trackName = @"【MV】ナミ (Official)"; listen.artist = @"Keoru"; listen.videoId = @"rs-llm-title";
    listen.durationSeconds = 200; listen.startedAtUnix = 1700000000;
    [resolver applyTier1ToListen:listen];
    [resolver resolveAsyncForListen:listen];

    BOOL titled = YTMUTestWaitUntil(5, ^BOOL{ return listen.correctedTrack.length > 0; });
    [translator setValue:savedProviders forKey:@"providers"];
    YTMU_ASSERT(titled, "the LLM tier never ran (llm calls=%lu)", (unsigned long)llm.callCount);
    YTMU_ASSERT_EQ_STR(listen.correctedTrack, @"ナミ");
    YTMU_ASSERT_EQ_INT(llm.callCount, 1);
    // An unconfirmed LLM artist is never submitted.
    YTMU_ASSERT(listen.correctedArtist == nil, "artist should stay the cleaned one, got %@", listen.correctedArtist);
    YTMU_ASSERT_EQ_STR([listen bestArtist], @"Keoru");
    YTMU_ASSERT_EQ_STR([listen bestTrack], @"ナミ");
}
