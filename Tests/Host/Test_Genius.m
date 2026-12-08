// Genius sits behind Cloudflare: a distrusted client gets a 403 challenge
// page, too many requests a 429. The provider used to read either as "no
// match", so a blocked source looked like one that simply had nothing.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "Lyrics/Providers/YTMUGeniusProvider.h"

YTMU_TEST(Genius_blockedSearch_isAnError) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setTextResponse:@"<html><title>Genius</title>cloudflare captcha</html>" contentType:@"text/html" status:403];
    YTMUGeniusProvider *provider = [[YTMUGeniusProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;

    __block YTMULyricsResult *result = nil; __block NSError *error = nil; __block BOOL done = NO;
    [provider searchWithInfo:YTMUTestInfo(@"genius-403", @"Paper Summer", @"Jessa Lark") completion:^(YTMULyricsResult *r, NSError *e) {
        result = r; error = e; done = YES;
    }];
    YTMU_ASSERT(YTMUTestWaitUntil(10, ^BOOL{ return done; }), "the search never finished");
    YTMU_ASSERT(result == nil, "a blocked search produced lyrics");
    YTMU_ASSERT(error.code == 403, "a 403 was reported as %@", error ?: @"no match");
    YTMU_ASSERT([server.requests.firstObject.path hasPrefix:@"/api/search/song"], "asked %@", server.requests.firstObject.path);
    [server stop];
}

// After a 429 the provider stays quiet for the Retry-After it was given
// instead of asking again song after song.
YTMU_TEST(Genius_rateLimited_staysQuietForRetryAfter) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 429;
        headers[@"Retry-After"] = @"120";
        headers[@"Content-Type"] = @"text/plain";
        return [@"Too Many Requests" dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUGeniusProvider *provider = [[YTMUGeniusProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    for (int i = 0; i < 4; i++) {
        __block NSError *error = nil; __block BOOL done = NO;
        [provider searchWithInfo:YTMUTestInfo(@"genius-429", @"Paper Summer", @"Jessa Lark") completion:^(YTMULyricsResult *r, NSError *e) {
            error = e; done = YES;
        }];
        YTMU_ASSERT(YTMUTestWaitUntil(10, ^BOOL{ return done; }), "the search never finished");
        YTMU_ASSERT(error.code == 429, "song %d: a rate limit should be reported as 429, got %@", i, error);
    }
    YTMU_ASSERT_EQ_INT(server.requests.count, 1);   // three more songs, no new requests
    [server stop];
}

// A page without the preloaded state is read from its lyrics blocks. Genius
// nests a header (contributors, translations, title) inside the first block;
// it is left out, and the block's lyrics after it are kept — the block used to
// end at the header's own </div> and be dropped whole.
YTMU_TEST(Genius_lyricsBlocks_skipTheNestedHeader_keepTheFirstVerse) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    NSString *page =
        @"<html><body><div id=\"lyrics-root\">"
        @"<div data-lyrics-container=\"true\" class=\"Lyrics__Container\">"
        @"<div data-exclude-from-selection=\"true\" class=\"LyricsHeader__Container\"><div class=\"LyricsHeader__TitleContainer\">"
        @"<h2>Glass Comet Lyrics</h2></div><div>12 Contributors</div><div>Translations</div></div>"
        @"[Verse 1]<br/>first line of the song<br/><a href=\"/x\"><span>second line</span></a><br/>third line"
        @"</div>"
        @"<div>You might also like</div>"
        @"<div data-lyrics-container=\"true\" class=\"Lyrics__Container\">[Chorus]<br/>chorus line one<br/>chorus line two</div>"
        @"</div></body></html>";
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        if ([req.path hasPrefix:@"/api/search/song"]) {
            headers[@"Content-Type"] = @"application/json";
            return [@"{\"response\":{\"sections\":[{\"hits\":[{\"result\":{\"title\":\"Glass Comet\",\"full_title\":\"Glass Comet by Kiri\","
                    @"\"artist_names\":\"Kiri\",\"primary_artist\":{\"name\":\"Kiri\"},\"path\":\"/Kiri-paper-moon-lyrics\"}}]}]}}"
                    dataUsingEncoding:NSUTF8StringEncoding];
        }
        headers[@"Content-Type"] = @"text/html";
        return [page dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUGeniusProvider *provider = [[YTMUGeniusProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    __block YTMULyricsResult *result = nil; __block BOOL done = NO;
    [provider searchWithInfo:YTMUTestInfo(@"genius-page", @"Glass Comet", @"Tsuyu") completion:^(YTMULyricsResult *r, NSError *e) {
        result = r; done = YES;
    }];
    YTMU_ASSERT(YTMUTestWaitUntil(10, ^BOOL{ return done; }), "the search never finished");
    NSString *lyrics = result.plainLyrics ?: @"";
    YTMU_ASSERT([lyrics containsString:@"first line of the song"] && [lyrics containsString:@"third line"],
                "the first block's lyrics must be kept: %@", lyrics);
    YTMU_ASSERT([lyrics containsString:@"second line"] && [lyrics containsString:@"chorus line two"], "every block: %@", lyrics);
    YTMU_ASSERT(![lyrics containsString:@"Contributors"] && ![lyrics containsString:@"Translations"] && ![lyrics containsString:@"Glass Comet Lyrics"],
                "the header must be left out: %@", lyrics);
    YTMU_ASSERT(![lyrics containsString:@"You might also like"], "text outside the blocks must be left out: %@", lyrics);
    [server stop];
}

// Retry-After comes as seconds or as an HTTP date.
YTMU_TEST(Lyrics_retryAfter_secondsOrDate) {
    NSHTTPURLResponse *(^answer)(NSString *) = ^NSHTTPURLResponse *(NSString *value) {
        return [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://example.com"] statusCode:429 HTTPVersion:@"HTTP/1.1"
                                         headerFields:value ? @{@"Retry-After": value} : @{}];
    };
    YTMU_ASSERT(fabs(YTMULyricsRetryAfter(answer(@"120"), 30, 600) - 120) < 0.01, "seconds");
    YTMU_ASSERT(fabs(YTMULyricsRetryAfter(answer(nil), 30, 600) - 30) < 0.01, "fallback");
    YTMU_ASSERT(fabs(YTMULyricsRetryAfter(answer(@"99999"), 30, 600) - 600) < 0.01, "capped");
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"GMT"];
    formatter.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss 'GMT'";
    NSString *inTwoMinutes = [formatter stringFromDate:[NSDate dateWithTimeIntervalSinceNow:120]];
    NSTimeInterval wait = YTMULyricsRetryAfter(answer(inTwoMinutes), 30, 600);
    YTMU_ASSERT(wait > 110 && wait <= 121, "an HTTP date two minutes ahead gave %.0f s", wait);
}

// A Cloudflare challenge served in place of a song page is a block (an
// error); a real song page without lyrics is a miss, even though every song
// page loads Cloudflare's challenge-platform script too.
YTMU_TEST(Genius_challengePage_isABlock_aSongPageWithoutLyricsIsAMiss) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    NSString *search = @"{\"meta\":{\"status\":200},\"response\":{\"sections\":[{\"hits\":[{\"result\":{\"title\":\"Glass Comet\",\"full_title\":\"Glass Comet by Kiri\","
                       @"\"artist_names\":\"Kiri\",\"primary_artist\":{\"name\":\"Kiri\"},\"path\":\"/Kiri-paper-moon-lyrics\"}}]}]}}";
    NSString *challenge = @"<html><head><title>Just a moment...</title><script>window._cf_chl_opt={cvId:'3'};</script></head>"
                          @"<body>Enable JavaScript and cookies to continue<script src=\"/cdn-cgi/challenge-platform/h/b/orchestrate/chl_page/v1\"></script></body></html>";
    NSString *instrumental = @"<html><head><script src=\"/cdn-cgi/challenge-platform/scripts/jsd/main.js\"></script></head>"
                             @"<body><script>window.__PRELOADED_STATE__ = JSON.parse('{}');</script><div>This song is an instrumental</div></body></html>";
    NSArray<NSString *> *pages = @[challenge, instrumental];
    for (NSUInteger i = 0; i < pages.count; i++) {
        NSString *page = pages[i];
        YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
        server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
            *status = 200;
            BOOL api = [req.path hasPrefix:@"/api/search/song"];
            headers[@"Content-Type"] = api ? @"application/json" : @"text/html";
            return [(api ? search : page) dataUsingEncoding:NSUTF8StringEncoding];
        };
        YTMUGeniusProvider *provider = [[YTMUGeniusProvider alloc] init];
        provider.endpointBaseURL = server.baseURL;
        __block NSError *error = nil; __block YTMULyricsResult *result = nil; __block BOOL done = NO;
        [provider searchWithInfo:YTMUTestInfo(@"genius-cf", @"Glass Comet", @"Tsuyu") completion:^(YTMULyricsResult *r, NSError *e) {
            result = r; error = e; done = YES;
        }];
        YTMU_ASSERT(YTMUTestWaitUntil(10, ^BOOL{ return done; }), "the search never finished");
        YTMU_ASSERT(result == nil, "page %lu: no lyrics either way", (unsigned long)i);
        if (i == 0) YTMU_ASSERT(error != nil, "a challenge page must be an error");
        else YTMU_ASSERT(error == nil, "a song page without lyrics is a plain miss: %@", error);
        [server stop];
    }
}
