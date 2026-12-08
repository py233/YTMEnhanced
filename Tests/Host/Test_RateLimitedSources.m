// Unison and BetterLyrics used to read a 429 as "not here", so a rate limit
// looked like a run of songs neither had. Now it is an error with the status,
// the source stays quiet for the Retry-After, and a real "not here" (404, and
// BetterLyrics's 401) is still no match rather than an error.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "Lyrics/Providers/YTMUUnisonProvider.h"
#import "Lyrics/Providers/YTMUBetterLyricsProvider.h"

static NSError *YTMUTestSearchError(id<YTMULyricsProvider> provider, YTMULyricsSearchInfo *info, BOOL *finished) {
    __block NSError *error = nil; __block BOOL done = NO;
    [provider searchWithInfo:info completion:^(YTMULyricsResult *r, NSError *e) { error = e; done = YES; }];
    *finished = YTMUTestWaitUntil(10, ^BOOL{ return done; });
    return error;
}

static YTMUTestHTTPServer *YTMUTestServerAnswering(NSInteger code) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = code;
        if (code == 429) headers[@"Retry-After"] = @"120";
        headers[@"Content-Type"] = @"application/json";
        return [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
    };
    return server;
}

YTMU_TEST(Unison_rateLimited_isAnError_andStaysQuiet) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestHTTPServer *server = YTMUTestServerAnswering(429);
    YTMUUnisonProvider *provider = [[YTMUUnisonProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    for (int i = 0; i < 3; i++) {
        BOOL finished = NO;
        NSError *error = YTMUTestSearchError(provider, YTMUTestInfo(@"unison-429", @"Paper Summer", @"Jessa Lark"), &finished);
        YTMU_ASSERT(finished, "the search never finished");
        YTMU_ASSERT(error.code == 429, "song %d: a rate limit should be reported as 429, got %@", i, error);
    }
    YTMU_ASSERT_EQ_INT(server.requests.count, 1);
    [server stop];
}

YTMU_TEST(Unison_notInTheDatabase_isNoMatch) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestHTTPServer *server = YTMUTestServerAnswering(404);
    YTMUUnisonProvider *provider = [[YTMUUnisonProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    BOOL finished = NO;
    NSError *error = YTMUTestSearchError(provider, YTMUTestInfo(@"unison-404", @"Paper Summer", @"Jessa Lark"), &finished);
    YTMU_ASSERT(finished && !error, "a 404 should be no match, not an error: %@", error);
    [server stop];
}

YTMU_TEST(BetterLyrics_rateLimited_isAnError_andStaysQuiet) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestHTTPServer *server = YTMUTestServerAnswering(429);
    YTMUBetterLyricsProvider *provider = [[YTMUBetterLyricsProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    for (int i = 0; i < 3; i++) {
        BOOL finished = NO;
        NSError *error = YTMUTestSearchError(provider, YTMUTestInfo(@"bl-429", @"Paper Summer", @"Jessa Lark"), &finished);
        YTMU_ASSERT(finished, "the search never finished");
        YTMU_ASSERT(error.code == 429, "song %d: a rate limit should be reported as 429, got %@", i, error);
    }
    YTMU_ASSERT_EQ_INT(server.requests.count, 1);
    [server stop];
}

YTMU_TEST(BetterLyrics_notCachedOrNone_isNoMatch) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    for (NSNumber *code in @[@401, @404]) {
        YTMUTestHTTPServer *server = YTMUTestServerAnswering(code.integerValue);
        YTMUBetterLyricsProvider *provider = [[YTMUBetterLyricsProvider alloc] init];
        provider.endpointBaseURL = server.baseURL;
        BOOL finished = NO;
        NSError *error = YTMUTestSearchError(provider, YTMUTestInfo(@"bl-miss", @"Paper Summer", @"Jessa Lark"), &finished);
        YTMU_ASSERT(finished && !error, "HTTP %@ should be no match, not an error: %@", code, error);
        [server stop];
    }
}

#import "Lyrics/Providers/YTMUYTMusicProvider.h"

@interface YTMUYTMusicProvider (YTMURateTesting)
- (void)postPath:(NSString *)path body:(NSDictionary *)body completion:(void(^)(NSDictionary *json, NSError *error))completion;
- (void)postURL:(NSURL *)url body:(NSDictionary *)body context:(NSDictionary *)context completion:(void(^)(NSDictionary *json, NSError *error))completion;
@end

// Answers with canned replies instead of asking YouTube: `next` and the web
// client's lyrics page through postPath:, the iOS client's through postURL:.
@interface YTMUTestCannedYTMusic : YTMUYTMusicProvider
@property (nonatomic, copy) NSDictionary *nextReply;
@property (nonatomic, copy) NSDictionary *iosBrowseReply;
@property (nonatomic, copy) NSDictionary *webBrowseReply;
@property (nonatomic) NSUInteger webBrowseCount;
@end
@implementation YTMUTestCannedYTMusic
- (void)postPath:(NSString *)path body:(NSDictionary *)body completion:(void(^)(NSDictionary *json, NSError *error))completion {
    if ([path isEqualToString:@"browse"]) {
        self.webBrowseCount += 1;
        completion(self.webBrowseReply, nil);
        return;
    }
    completion(self.nextReply, nil);
}
- (void)postURL:(NSURL *)url body:(NSDictionary *)body context:(NSDictionary *)context completion:(void(^)(NSDictionary *json, NSError *error))completion {
    completion(self.iosBrowseReply, nil);
}
@end

static NSDictionary *YTMUTestNextWithLyricsTab(void) {
    NSDictionary *lyricsTab = @{@"tabRenderer": @{@"title": @"Lyrics", @"endpoint": @{@"browseEndpoint": @{@"browseId": @"MPLYt_test",
        @"browseEndpointContextSupportedConfigs": @{@"browseEndpointContextMusicConfig": @{@"pageType": @"MUSIC_PAGE_TYPE_TRACK_LYRICS"}}}}}};
    return @{@"contents": @{@"singleColumnMusicWatchNextResultsRenderer": @{@"tabbedRenderer": @{@"watchNextTabbedResultsRenderer": @{
        @"tabs": @[@{@"tabRenderer": @{@"title": @"Up next"}}, lyricsTab]}}}}};
}

static NSDictionary *YTMUTestLyricsPage(NSString *text, NSString *shelf) {
    NSString *field = [shelf isEqualToString:@"messageRenderer"] ? @"text" : @"description";
    return @{@"contents": @{@"sectionListRenderer": @{@"contents": @[@{shelf: @{field: @{@"runs": @[@{@"text": text}]}}}]}}};
}

static void YTMUTestYTMusicSearch(YTMUYTMusicProvider *provider, NSString *videoId, YTMULyricsResult **result, NSError **error) {
    __block YTMULyricsResult *r = nil; __block NSError *e = nil; __block BOOL done = NO;
    [provider searchWithInfo:YTMUTestInfo(videoId, @"Paper Summer", @"Jessa Lark") completion:^(YTMULyricsResult *res, NSError *err) { r = res; e = err; done = YES; }];
    YTMUTestWaitUntil(10, ^BOOL{ return done; });
    *result = r; *error = e;
}

// An iOS lyrics page without lyrics is followed by the web client's.
// "Lyrics not available" is
// a song without lyrics; a page with neither lyrics nor that notice is not an
// answer.
YTMU_TEST(YTMusic_lyricsPage_iosWithoutLyrics_asksTheWebClient_andReadsTheNotice) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestCannedYTMusic *provider = [[YTMUTestCannedYTMusic alloc] init];
    provider.nextReply = YTMUTestNextWithLyricsTab();
    YTMULyricsResult *result = nil; NSError *error = nil;

    provider.iosBrowseReply = @{@"responseContext": @{}, @"contents": @{}};
    provider.webBrowseReply = YTMUTestLyricsPage(@"first line\nsecond line\nthird line", @"musicDescriptionShelfRenderer");
    YTMUTestYTMusicSearch(provider, @"yt-web", &result, &error);
    YTMU_ASSERT(result.hasText && !error, "the web client's lyrics were not used: %@", error);
    YTMU_ASSERT_EQ_INT((long)provider.webBrowseCount, 1);

    // Lines without times on the iOS page are the song's plain lyrics; the
    // web client is not asked for them again.
    provider.iosBrowseReply = @{@"contents": @{@"elementRenderer": @{@"newElement": @{@"type": @{@"componentType": @{@"model": @{
        @"timedLyricsModel": @{@"lyricsData": @{@"staticLayout": @YES, @"sourceMessage": @"Source: Test",
            @"timedLyricsData": @[@{@"lyricLine": @"first line"}, @{@"lyricLine": @"♪"}, @{@"lyricLine": @"second line"}, @{@"lyricLine": @"third line"}]}}}}}}}}};
    provider.webBrowseCount = 0;
    YTMUTestYTMusicSearch(provider, @"yt-static", &result, &error);
    YTMU_ASSERT(result.hasText && !result.isSynced && !error, "the iOS page's untimed lines were not read: %@", error);
    YTMU_ASSERT_EQ_STR([result.lineTexts componentsJoinedByString:@"|"], @"first line|second line|third line");
    YTMU_ASSERT_EQ_INT((long)provider.webBrowseCount, 0);

    provider.iosBrowseReply = YTMUTestLyricsPage(@"Lyrics not available", @"messageRenderer");
    provider.webBrowseReply = YTMUTestLyricsPage(@"Lyrics not available", @"messageRenderer");
    YTMUTestYTMusicSearch(provider, @"yt-none", &result, &error);
    YTMU_ASSERT(result == nil && error == nil, "the notice must be a plain miss: %@", error);

    provider.iosBrowseReply = @{@"responseContext": @{}};
    provider.webBrowseReply = @{@"responseContext": @{}};
    YTMUTestYTMusicSearch(provider, @"yt-empty", &result, &error);
    YTMU_ASSERT(result == nil && error != nil, "a page with neither lyrics nor a notice must be an error");
}

// A watch-next reply without any tabs is YouTube not answering, not a song
// without lyrics; one with tabs but no lyrics tab is a real "no lyrics".
YTMU_TEST(YTMusic_nextWithoutTabs_isAnError_withTabsButNoLyrics_isNoMatch) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestCannedYTMusic *provider = [[YTMUTestCannedYTMusic alloc] init];
    provider.nextReply = @{@"responseContext": @{}, @"trackingParams": @"x"};
    BOOL finished = NO;
    NSError *error = YTMUTestSearchError(provider, YTMUTestInfo(@"yt-notabs", @"Paper Summer", @"Jessa Lark"), &finished);
    YTMU_ASSERT(finished && error, "a reply without tabs must be an error");
    provider.nextReply = @{@"contents": @{@"singleColumnMusicWatchNextResultsRenderer": @{@"tabbedRenderer": @{@"watchNextTabbedResultsRenderer": @{
        @"tabs": @[@{@"tabRenderer": @{@"title": @"Up next"}}, @{@"tabRenderer": @{@"title": @"Related"}}]}}}}};
    error = YTMUTestSearchError(provider, YTMUTestInfo(@"yt-nolyrics", @"Paper Summer", @"Jessa Lark"), &finished);
    YTMU_ASSERT(finished && !error, "tabs without a lyrics tab are a plain miss: %@", error);
}
