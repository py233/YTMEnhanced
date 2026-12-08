// Word-timed lyrics: the TTML and NetEase yrc readers, matching yrc words to
// NetEase's LRC lines, how much of a line is lit at a moment, the Unison and
// BetterLyrics sources, and how lyrics that time only lines borrow word
// times from those sources. Lyrics in the fixtures are made up.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "Lyrics/YTMUWordLyrics.h"
#import "Lyrics/YTMULyricsPanelSupport.h"
#import "Lyrics/YTMULyricsCache.h"
#import "Lyrics/YTMULyricsManager.h"
#import "Lyrics/Providers/YTMUUnisonProvider.h"
#import "Lyrics/Providers/YTMUBetterLyricsProvider.h"
#import "Lyrics/Providers/YTMUNetEaseProvider.h"
#include <math.h>

@interface YTMULyricsCache (YTMUWordTesting)
- (void)clearMemoryCache;
@end
@interface YTMUNetEaseProvider (YTMUWordTesting)
- (void)fetchWordLibraryLinesForSongId:(NSNumber *)songId baseIndex:(NSUInteger)index completion:(void (^)(NSArray<YTMULyricLine *> *lines))completion;
@end

static NSString *WordText(YTMULyricLine *line, NSUInteger index) {
    return index < line.words.count ? [line.text substringWithRange:line.words[index].range] : @"<none>";
}

#pragma mark - Times

YTMU_TEST(WordLyrics_parseTime_readsEveryTTMLForm) {
    YTMU_ASSERT(fabs(YTMUWordLyricsParseTime(@"18.893") - 18893) < 0.01, "bare seconds");
    YTMU_ASSERT(fabs(YTMUWordLyricsParseTime(@"1:02.5") - 62500) < 0.01, "m:ss.f");
    YTMU_ASSERT(fabs(YTMUWordLyricsParseTime(@"1:02:03.4") - 3723400) < 0.01, "h:m:s.f");
    YTMU_ASSERT(fabs(YTMUWordLyricsParseTime(@"12.5s") - 12500) < 0.01, "seconds with a unit");
    YTMU_ASSERT(fabs(YTMUWordLyricsParseTime(@"500ms") - 500) < 0.01, "milliseconds");
    YTMU_ASSERT(fabs(YTMUWordLyricsParseTime(@"1.5m") - 90000) < 0.01, "minutes");
    YTMU_ASSERT(fabs(YTMUWordLyricsParseTime(@" 3:00 ") - 180000) < 0.01, "spaces around");
    YTMU_ASSERT(isnan(YTMUWordLyricsParseTime(@"")), "empty");
    YTMU_ASSERT(isnan(YTMUWordLyricsParseTime(nil)), "nil");
    YTMU_ASSERT(isnan(YTMUWordLyricsParseTime(@"abc")), "words");
    YTMU_ASSERT(isnan(YTMUWordLyricsParseTime(@"-1.0")), "negative");
    YTMU_ASSERT(isnan(YTMUWordLyricsParseTime(@"1.5:00")), "a fraction before a colon");
    YTMU_ASSERT(isnan(YTMUWordLyricsParseTime(@"1:2:3:4")), "too many parts");
}

#pragma mark - TTML

static NSString *const WordTTML =
    @"<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\" xmlns:itunes=\"http://music.apple.com/lyric-ttml-internal\" itunes:timing=\"Word\">\n"
    @"  <head><metadata><ttm:agent type=\"person\" xml:id=\"v1\"><ttm:name>Someone</ttm:name></ttm:agent></metadata></head>\n"
    @"  <body dur=\"3:00\">\n"
    @"    <div>\n"
    @"      <p begin=\"18.893\" end=\"22.228\" ttm:agent=\"v1\"><span begin=\"18.893\" end=\"19.255\">Paper</span> <span begin=\"19.255\" end=\"19.538\">boats</span> <span begin=\"19.538\" end=\"20.071\">drift</span></p>\n"
    @"      <p begin=\"1:08.012\" end=\"1:12.005\"><span begin=\"1:08.785\" end=\"1:09.007\">Light</span><span begin=\"1:09.007\" end=\"1:09.281\">house</span> <span begin=\"1:09.281\" end=\"1:10.000\">&amp; me</span> <span ttm:role=\"x-bg\"><span begin=\"1:08.012\" end=\"1:08.653\">(ooh</span> <span begin=\"1:08.653\" end=\"1:10.634\">ooh)</span></span></p>\n"
    @"      <p begin=\"24.0\" end=\"26.0\"><span begin=\"24.0\" end=\"25.0\">Early</span>\n"
    @"         <span begin=\"25.0\" end=\"26.0\">ones</span></p>\n"
    @"    </div>\n"
    @"  </body>\n"
    @"</tt>";

YTMU_TEST(WordLyrics_TTML_linesAndWords) {
    NSArray<YTMULyricLine *> *lines = YTMUWordLyricsLinesFromTTML(WordTTML, NULL);
    // An empty first line (the first one starts at 18.9 s), then by time.
    YTMU_ASSERT_EQ_INT(lines.count, 4);
    YTMU_ASSERT_EQ_STR(lines[0].text, @"");
    YTMU_ASSERT_EQ_INT((long long)lines[0].timeInMs, 0);
    YTMU_ASSERT_EQ_STR(lines[1].text, @"Paper boats drift");
    YTMU_ASSERT_EQ_STR(lines[2].text, @"Early ones");
    YTMU_ASSERT_EQ_STR(lines[3].text, @"Lighthouse & me");     // background vocals left out, entity read
    YTMU_ASSERT_EQ_INT((long long)lines[1].timeInMs, 18893);
    YTMU_ASSERT_EQ_STR(lines[1].time, @"00:18.89");
    // LRC meaning of the duration: to the next line; the last one to its end.
    YTMU_ASSERT_EQ_INT((long long)llround(lines[1].durationMs), 24000 - 18893);
    YTMU_ASSERT_EQ_INT((long long)llround(lines[3].durationMs), 72005 - 68012);

    YTMU_ASSERT_EQ_INT(lines[1].words.count, 3);
    YTMU_ASSERT_EQ_STR(WordText(lines[1], 0), @"Paper");
    YTMU_ASSERT_EQ_STR(WordText(lines[1], 1), @"boats");
    YTMU_ASSERT_EQ_STR(WordText(lines[1], 2), @"drift");
    YTMU_ASSERT_EQ_INT((long long)lines[1].words[1].startMs, 19255);
    YTMU_ASSERT_EQ_INT((long long)lines[1].words[1].endMs, 19538);
    // Syllables sung as one word stay separate pieces; the newline between
    // spans became one space.
    YTMU_ASSERT_EQ_INT(lines[3].words.count, 3);
    YTMU_ASSERT_EQ_STR(WordText(lines[3], 0), @"Light");
    YTMU_ASSERT_EQ_STR(WordText(lines[3], 1), @"house");
    YTMU_ASSERT_EQ_STR(WordText(lines[3], 2), @"& me");
    YTMU_ASSERT_EQ_STR(WordText(lines[2], 1), @"ones");
    YTMU_ASSERT(lines[0].words.count == 0, "the empty line has no words");
}

YTMU_TEST(WordLyrics_TTML_lineTimedAndUntimedDocuments) {
    NSString *lineTimed = @"<tt><body><div><p begin=\"0.2\" end=\"2\">First line</p><p begin=\"2\" end=\"4\">Second line</p></div></body></tt>";
    NSArray<YTMULyricLine *> *lines = YTMUWordLyricsLinesFromTTML(lineTimed, NULL);
    YTMU_ASSERT_EQ_INT(lines.count, 2);
    YTMU_ASSERT_EQ_STR(lines[1].text, @"Second line");
    YTMU_ASSERT(lines[0].words.count == 0 && lines[1].words.count == 0, "timed by line only");

    NSString *untimed = @"<tt><body><div><p>Only words</p><p>No times</p></div></body></tt>";
    NSArray<NSString *> *texts = nil;
    YTMU_ASSERT_EQ_INT(YTMUWordLyricsLinesFromTTML(untimed, &texts).count, 0);
    YTMU_ASSERT((texts.count == 2 && [texts[1] isEqualToString:@"No times"]), "untimed texts handed back: %@", texts);

    YTMU_ASSERT_EQ_INT(YTMUWordLyricsLinesFromTTML(@"", NULL).count, 0);
    YTMU_ASSERT_EQ_INT(YTMUWordLyricsLinesFromTTML(@"not xml at all", NULL).count, 0);
}

#pragma mark - NetEase yrc

static NSString *const WordYRC =
    @"{\"t\":0,\"c\":[{\"tx\":\"作词: \"},{\"tx\":\"某人\"}]}\n"
    @"[22310,4300](22310,2880,0)都 (25190,310,0)是(25500,290,0)雨(25790,230,0)天\n"
    @"[28570,2000](28570,250,0)Hello (28820,200,0)again(29020,0,0) \n"
    @"[40000,2000](40000,500,0)都 (40500,500,0)是(41000,500,0)雨(41500,500,0)天\n";

YTMU_TEST(WordLyrics_netEaseYRC_linesAndWords) {
    NSArray<YTMULyricLine *> *lines = YTMUWordLyricsLinesFromNetEaseYRC(WordYRC);
    YTMU_ASSERT_EQ_INT(lines.count, 3);   // the JSON credit line skipped
    YTMU_ASSERT_EQ_STR(lines[0].text, @"都 是雨天");
    YTMU_ASSERT_EQ_INT((long long)lines[0].timeInMs, 22310);
    YTMU_ASSERT_EQ_INT(lines[0].words.count, 4);
    YTMU_ASSERT_EQ_STR(WordText(lines[0], 0), @"都");      // its trailing space is not part of it
    YTMU_ASSERT_EQ_STR(WordText(lines[0], 3), @"天");
    YTMU_ASSERT_EQ_INT((long long)lines[0].words[0].endMs, 22310 + 2880);
    YTMU_ASSERT_EQ_STR(lines[1].text, @"Hello again");     // a whitespace-only last word dropped
    YTMU_ASSERT_EQ_INT(lines[1].words.count, 2);
    YTMU_ASSERT_EQ_INT(YTMUWordLyricsLinesFromNetEaseYRC(@"").count, 0);
    YTMU_ASSERT_EQ_INT(YTMUWordLyricsLinesFromNetEaseYRC(@"[00:01.00]an LRC line").count, 0);
}

YTMU_TEST(WordLyrics_attach_matchesTextAndNearestTime) {
    NSArray<YTMULyricLine *> *yrc = YTMUWordLyricsLinesFromNetEaseYRC(WordYRC);
    NSArray<YTMULyricLine *> *lrc = @[
        [YTMULyricLine lineWithTime:@"00:00.00" timeInMs:0 durationMs:22290 text:@""],
        [YTMULyricLine lineWithTime:@"00:22.29" timeInMs:22290 durationMs:6210 text:@"都是雨天"],     // spacing differs
        [YTMULyricLine lineWithTime:@"00:28.50" timeInMs:28500 durationMs:11450 text:@"hello  again"], // case and spacing
        [YTMULyricLine lineWithTime:@"00:39.95" timeInMs:39950 durationMs:5000 text:@"都 是雨天"],     // the repeat: its own words
        [YTMULyricLine lineWithTime:@"00:44.95" timeInMs:44950 durationMs:5000 text:@"另外的一句"],   // no partner
    ];
    NSArray<YTMULyricLine *> *out = YTMUWordLyricsAttach(lrc, yrc);
    YTMU_ASSERT_EQ_INT(out.count, 5);
    YTMU_ASSERT(out[0].words.count == 0, "the empty line");
    YTMU_ASSERT_EQ_INT(out[1].words.count, 4);
    YTMU_ASSERT_EQ_STR(WordText(out[1], 0), @"都");
    YTMU_ASSERT_EQ_STR(WordText(out[1], 1), @"是");
    YTMU_ASSERT_EQ_INT((long long)out[1].words[0].startMs, 22310);
    YTMU_ASSERT_EQ_STR(WordText(out[2], 0), @"hello");
    YTMU_ASSERT_EQ_STR(WordText(out[2], 1), @"again");
    YTMU_ASSERT_EQ_INT((long long)out[3].words[0].startMs, 40000);   // not the first chorus's words
    YTMU_ASSERT(out[4].words.count == 0, "a line with no partner keeps none");
    YTMU_ASSERT(lrc[1].words.count == 0, "the input lines are left alone");
}

YTMU_TEST(WordLyrics_attachBest_takesTheSetThatTimesMoreLines) {
    NSArray<YTMULyricLine *> *lrc = @[
        [YTMULyricLine lineWithTime:@"" timeInMs:22290 durationMs:6210 text:@"都 是雨天"],
        [YTMULyricLine lineWithTime:@"" timeInMs:28500 durationMs:11450 text:@"Hello again"],
    ];
    NSArray<YTMULyricLine *> *yrc = YTMUWordLyricsLinesFromNetEaseYRC(WordYRC);   // times both
    NSArray<YTMULyricLine *> *partial = @[yrc[1]];                                  // times one
    NSUInteger chosen = 99;
    NSArray<YTMULyricLine *> *out = YTMUWordLyricsAttachBest(lrc, @[partial, yrc], &chosen);
    YTMU_ASSERT_EQ_INT(chosen, 1);
    YTMU_ASSERT(out[0].words.count == 4 && out[1].words.count == 2, "both lines timed");
    out = YTMUWordLyricsAttachBest(lrc, @[yrc, yrc], &chosen);
    YTMU_ASSERT_EQ_INT(chosen, 0);   // the first on a tie
    out = YTMUWordLyricsAttachBest(lrc, @[@[], @[]], &chosen);
    YTMU_ASSERT(chosen == NSNotFound && out.count == 2 && !out[0].words.count, "nothing to lend: plain copies");
    YTMU_ASSERT(out[0] != lrc[0], "copies, not the input");
}

YTMU_TEST(WordLyrics_netEaseWordLibrary_byIdWithAMirror) {
    YTMUTestHTTPServer *github = [YTMUTestHTTPServer start];
    YTMUTestHTTPServer *cdn = [YTMUTestHTTPServer start];
    YTMUNetEaseProvider *provider = [[YTMUNetEaseProvider alloc] init];
    YTMU_ASSERT([provider.wordLibraryBaseURLs.firstObject containsString:@"amll-ttml-db"], "the AMLL library by default");
    provider.wordLibraryBaseURLs = @[github.baseURL, cdn.baseURL];
    NSArray<YTMULyricLine *> *(^fetch)(void) = ^NSArray<YTMULyricLine *> *{
        __block NSArray<YTMULyricLine *> *lines = nil;
        [provider fetchWordLibraryLinesForSongId:@123456 baseIndex:0 completion:^(NSArray<YTMULyricLine *> *got) { lines = got; }];
        YTMUTestWaitUntil(10, ^BOOL{ return lines != nil; });
        return lines;
    };

    [github setTextResponse:WordTTML contentType:@"application/ttml+xml" status:200];
    NSArray<YTMULyricLine *> *lines = fetch();
    YTMU_ASSERT_EQ_INT(lines.count, 4);
    YTMU_ASSERT_EQ_STR(github.requests.lastObject.path, @"/ncm-lyrics/123456.ttml");
    YTMU_ASSERT_EQ_INT(cdn.requests.count, 0);

    // Not in the library: no need to ask the CDN.
    [github setTextResponse:@"Not found" contentType:@"text/plain" status:404];
    YTMU_ASSERT_EQ_INT(fetch().count, 0);
    YTMU_ASSERT_EQ_INT(cdn.requests.count, 0);

    // GitHub failing: the CDN answers.
    [github setTextResponse:@"Bad gateway" contentType:@"text/plain" status:502];
    [cdn setTextResponse:WordTTML contentType:@"text/plain" status:200];
    YTMU_ASSERT_EQ_INT(fetch().count, 4);
    YTMU_ASSERT_EQ_INT(cdn.requests.count, 1);
    [cdn setTextResponse:@"oops" contentType:@"text/plain" status:500];
    YTMU_ASSERT_EQ_INT(fetch().count, 0);
    [cdn stop];
    [github stop];
}

#pragma mark - Fill

YTMU_TEST(WordLyrics_fill_followsTheWords) {
    // "Paper boats" (11): Paper 1000–1500, boats 2000–3000.
    NSArray<YTMULyricWord *> *words = @[
        [YTMULyricWord wordWithRange:NSMakeRange(0, 5) startMs:1000 endMs:1500],
        [YTMULyricWord wordWithRange:NSMakeRange(6, 5) startMs:2000 endMs:3000],
    ];
    YTMU_ASSERT(YTMULyricWordsFill(words, 11, 900) == 0.0, "nothing before the first word");
    YTMU_ASSERT(fabs(YTMULyricWordsFill(words, 11, 1250) - 2.5 / 11.0) < 0.001, "half of the first word");
    YTMU_ASSERT(fabs(YTMULyricWordsFill(words, 11, 1700) - 5.0 / 11.0) < 0.001, "held between words");
    YTMU_ASSERT(fabs(YTMULyricWordsFill(words, 11, 2500) - 8.5 / 11.0) < 0.001, "half of the second");
    YTMU_ASSERT(YTMULyricWordsFill(words, 11, 3000) == 1.0, "all of it once the last word ends");
    YTMU_ASSERT(YTMULyricWordsFill(@[], 11, 1250) == 1.0, "no words: the whole line");
    YTMU_ASSERT(YTMULyricWordsFill(words, 0, 1250) == 1.0, "no text");
}

#pragma mark - Cache

YTMU_TEST(WordLyrics_wordsSurviveTheDiskCache) {
    YTMUTestSetSettings(@{@"translationDebugLogs": @NO});
    YTMULyricsResult *result = YTMUTestWordTimedResult(@"W", @"Cache Words", @"Artist", 3);
    NSString *key = [YTMULyricsCache cacheKeyForInfo:YTMUTestInfo(@"v-words-cache", @"Cache Words", @"Artist") source:@"W"];
    [[YTMULyricsCache sharedCache] storeResult:result forKey:key];
    __block YTMULyricsResult *read = nil;
    YTMU_ASSERT(YTMUTestWaitUntil(3, ^BOOL{
        [[YTMULyricsCache sharedCache] clearMemoryCache];
        read = [[YTMULyricsCache sharedCache] resultForKey:key];
        return read != nil;
    }), "never reached the disk");
    YTMU_ASSERT(read.hasWordTimings, "words read back");
    YTMU_ASSERT_EQ_INT(read.lines[1].words.count, 3);
    YTMU_ASSERT_EQ_STR(WordText(read.lines[1], 1), @"line");
    YTMU_ASSERT_EQ_INT((long long)read.lines[1].words[2].startMs, 1600);
    YTMU_ASSERT([key containsString:@"lyrics-v10::"], "cache version bumped for the new field");
}

#pragma mark - Unison

static NSDictionary *UnisonEnvelope(NSString *videoId, NSString *song, NSString *artist, NSString *format, NSString *lyrics) {
    return @{@"success": @YES, @"data": @{@"id": @1, @"videoId": videoId, @"song": song, @"artist": artist,
                                         @"format": format, @"syncType": @"richsync", @"lyrics": lyrics, @"confidence": @"low"}};
}

static YTMULyricsResult *RunProvider(id<YTMULyricsProvider> provider, YTMULyricsSearchInfo *info, NSError **errorOut) {
    __block YTMULyricsResult *result = nil;
    __block NSError *error = nil;
    __block BOOL done = NO;
    [provider searchWithInfo:info completion:^(YTMULyricsResult *r, NSError *e) {
        result = r;
        error = e;
        done = YES;
    }];
    YTMUTestWaitUntil(10, ^BOOL{ return done; });
    if (errorOut) *errorOut = error;
    return result;
}

YTMU_TEST(WordLyrics_unison_videoHitCarriesWords) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setJSONResponse:UnisonEnvelope(@"vid123", @"Paper Boats (Remastered)", @"Other Name", @"ttml", WordTTML) status:200];
    YTMUUnisonProvider *provider = [[YTMUUnisonProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"vid123", @"Paper Boats (Official Video)", @"Someone");
    info.album = @"Harbour";
    NSError *error = nil;
    YTMULyricsResult *result = RunProvider(provider, info, &error);
    YTMU_ASSERT(result && !error, "a hit, got %@ / %@", result, error);
    YTMU_ASSERT_EQ_STR(result.sourceName, YTMULyricsSourceUnison);
    YTMU_ASSERT(result.isSynced && result.hasWordTimings, "word-timed lines");
    YTMU_ASSERT_EQ_STR(result.lines[1].text, @"Paper boats drift");
    // This very video: the song is the one asked about, whatever Unison calls it.
    YTMU_ASSERT_EQ_STR(result.title, info.title);
    YTMU_ASSERT_EQ_STR(result.artists.firstObject, @"Someone");
    YTMUTestHTTPRequest *request = server.requests.firstObject;
    YTMU_ASSERT([request.path hasPrefix:@"/lyrics?"], "path %@", request.path);
    YTMU_ASSERT([request.path containsString:@"v=vid123"] && [request.path containsString:@"duration=200"] &&
                [request.path containsString:@"album=Harbour"], "query %@", request.path);
    NSString *agent = nil;
    for (NSString *name in request.headers) {
        if ([name caseInsensitiveCompare:@"User-Agent"] == NSOrderedSame) agent = request.headers[name];
    }
    YTMU_ASSERT([agent hasPrefix:@"YTMEnhanced/"], "identifies itself: %@", agent);
    [server stop];
}

YTMU_TEST(WordLyrics_unison_songMatchAndMisses) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    YTMUUnisonProvider *provider = [[YTMUUnisonProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"vid-other", @"Paper Boats", @"Someone");

    // Found by song and artist (another video): judged by what it says it is.
    [server setJSONResponse:UnisonEnvelope(@"vid-elsewhere", @"Paper Boats", @"Someone, Guest", @"lrc", @"[00:01.00]One\n[00:02.00]Two") status:200];
    NSError *error = nil;
    YTMULyricsResult *result = RunProvider(provider, info, &error);
    YTMU_ASSERT(result && result.isSynced && !result.hasWordTimings, "an LRC entry: lines, no words");
    YTMU_ASSERT_EQ_STR(result.title, @"Paper Boats");
    YTMU_ASSERT((result.artists.count == 2 && [result.artists[1] isEqualToString:@"Guest"]), "artists %@", result.artists);

    // Not in the database or an empty envelope: a quiet miss. (A 429 is an
    // error: Test_RateLimitedSources.)
    for (NSNumber *status in @[@404]) {
        [server setJSONResponse:@{@"success": @NO, @"code": @"NOT_FOUND"} status:status.integerValue];
        result = RunProvider(provider, info, &error);
        YTMU_ASSERT(!result && !error, "HTTP %@ is a miss, not an error", status);
    }
    [server setJSONResponse:@{@"success": @NO} status:200];
    YTMU_ASSERT(!RunProvider(provider, info, &error) && !error, "success:false");
    [server setJSONResponse:@{@"error": @"boom"} status:500];
    YTMU_ASSERT(!RunProvider(provider, info, &error) && error, "a server error is an error");

    // Nothing to look up by: no request at all.
    NSUInteger before = server.requests.count;
    YTMULyricsSearchInfo *bare = [[YTMULyricsSearchInfo alloc] init];
    bare.title = @"Only A Title";
    YTMU_ASSERT(!RunProvider(provider, bare, &error) && !error, "no video id and no artist");
    YTMU_ASSERT_EQ_INT(server.requests.count, before);
    [server stop];
}

#pragma mark - BetterLyrics

YTMU_TEST(WordLyrics_betterLyrics_cachedHitAndKeyRefusal) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    YTMUBetterLyricsProvider *provider = [[YTMUBetterLyricsProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"vid-bl", @"Paper Boats (Official Audio)", @"Someone");

    [server setJSONResponse:@{@"ttml": WordTTML} status:200];
    NSError *error = nil;
    YTMULyricsResult *result = RunProvider(provider, info, &error);
    YTMU_ASSERT(result && !error && result.hasWordTimings, "a word-timed hit");
    YTMU_ASSERT_EQ_STR(result.sourceName, YTMULyricsSourceBetterLyrics);
    YTMU_ASSERT_EQ_STR(result.lines[3].text, @"Lighthouse & me");
    YTMUTestHTTPRequest *request = server.requests.lastObject;
    YTMU_ASSERT([request.path hasPrefix:@"/getLyrics?"] && [request.path containsString:@"s=Paper%20Boats"] &&
                ![request.path containsString:@"Official"] && [request.path containsString:@"a=Someone"] &&
                [request.path containsString:@"d=200"], "cleaned title, artist and length: %@", request.path);

    // Uncached songs need an API key: a quiet miss, like 404. (A 429 is an
    // error: Test_RateLimitedSources.)
    for (NSNumber *status in @[@401, @404]) {
        [server setJSONResponse:@{@"error": @"API key required"} status:status.integerValue];
        result = RunProvider(provider, info, &error);
        YTMU_ASSERT(!result && !error, "HTTP %@ is a miss", status);
    }
    [server setJSONResponse:@{@"ttml": @""} status:200];
    YTMU_ASSERT(!RunProvider(provider, info, &error) && !error, "empty TTML");
    [server stop];
}

#pragma mark - Manager

static YTMULyricsManager *WordManager(NSArray *providers, NSDictionary *extra) {
    NSMutableDictionary *settings = [@{
        @"YTMUltimateIsEnabled": @YES,
        @"syncedLyricsEnabled": @YES,
        @"lyricsTranslationEnabled": @NO,
        @"lyricsRomanization": @NO,
        @"lyricsPreferredSource": @"auto",
        @"lyricsShowInexact": @YES,
        @"translationProvider": @"google-translate",
        @"translationDebugLogs": @NO,
    } mutableCopy];
    [settings addEntriesFromDictionary:extra ?: @{}];
    YTMUTestSetSettings(settings);
    YTMULyricsManager *m = [YTMULyricsManager sharedManager];
    [m clearCurrent];
    [[YTMULyricsCache sharedCache] clearAll];
    [m setValue:providers forKey:@"providers"];
    return m;
}

static void WordManagerReset(YTMULyricsManager *m) {
    [m setValue:@[] forKey:@"providers"];
    [m clearCurrent];
}

// `source`'s lyrics of the song every word-timed test source shares: the
// same "Shared line N" texts, each line's words "Shared", "line", "N" sung
// for 300 ms each from `offsetMs` after the line's start (1 s apart).
static YTMULyricsResult *WordShared(NSString *source, NSString *title, NSUInteger count, NSTimeInterval offsetMs, BOOL timed) {
    YTMULyricsResult *r = timed ? YTMUTestWordTimedResult(@"Shared", title, @"Artist", count)
                                : YTMUTestSyncedResult(@"Shared", title, @"Artist", count);
    r.sourceName = source;
    NSMutableArray<YTMULyricLine *> *lines = [NSMutableArray array];
    for (YTMULyricLine *line in r.lines) {
        YTMULyricLine *moved = [line copy];
        moved.timeInMs += offsetMs;
        NSMutableArray<YTMULyricWord *> *words = [NSMutableArray array];
        for (YTMULyricWord *word in line.words) {
            [words addObject:[YTMULyricWord wordWithRange:word.range startMs:word.startMs + offsetMs endMs:word.endMs + offsetMs]];
        }
        moved.words = words;
        [lines addObject:moved];
    }
    r.lines = lines;
    return r;
}

YTMU_TEST(WordLyrics_borrow_followsTheShownLinesTiming) {
    YTMULyricsResult *shown = WordShared(@"Lines", @"S", 4, 0, NO);
    YTMULyricsResult *other = WordShared(@"Words", @"S", 4, 1200, YES);
    // One line of the other source a little off the rest: the median holds.
    NSMutableArray<YTMULyricLine *> *otherLines = [other.lines mutableCopy];
    YTMULyricLine *odd = [otherLines[3] copy];
    odd.timeInMs += 900;
    otherLines[3] = odd;
    NSUInteger chosen = 7;
    NSArray<YTMULyricLine *> *lines = YTMUWordLyricsBorrow(shown.lines, @[otherLines], &chosen);
    YTMU_ASSERT_EQ_INT(chosen, 0);
    YTMU_ASSERT_EQ_INT(lines.count, 4);
    for (NSUInteger i = 0; i < 4; i++) {
        YTMU_ASSERT_EQ_STR(lines[i].text, shown.lines[i].text);
        YTMU_ASSERT(lines[i].timeInMs == shown.lines[i].timeInMs, "line %lu keeps its time", (unsigned long)i);
        YTMU_ASSERT_EQ_INT(lines[i].words.count, 3);
        YTMU_ASSERT(fabs(lines[i].words[0].startMs - lines[i].timeInMs) < 1, "line %lu: first word at the line's start, not %.0f after",
                    (unsigned long)i, lines[i].words[0].startMs - lines[i].timeInMs);
        YTMU_ASSERT_EQ_STR(WordText(lines[i], 1), @"line");
    }
    YTMU_ASSERT(shown.lines[0].words.count == 0, "the shown lines are copied, not changed");
}

// Only lines whose text matches take words: another version of the song
// lends nothing, and the source that matches more lines is chosen.
YTMU_TEST(WordLyrics_borrow_onlyMatchingLines) {
    YTMULyricsResult *shown = WordShared(@"Lines", @"S", 6, 0, NO);
    YTMULyricsResult *english = YTMUTestWordTimedResult(@"English", @"S", @"Artist", 6);   // "English line N"
    NSUInteger chosen = 7;
    NSArray<YTMULyricLine *> *lines = YTMUWordLyricsBorrow(shown.lines, @[english.lines], &chosen);
    YTMU_ASSERT_EQ_INT(chosen, NSNotFound);
    for (YTMULyricLine *line in lines) YTMU_ASSERT(line.words.count == 0, "another version lent words");

    // Half the lines differ in one source, none in the other.
    YTMULyricsResult *partial = WordShared(@"Partial", @"S", 6, 0, YES);
    NSMutableArray<YTMULyricLine *> *partialLines = [partial.lines mutableCopy];
    for (NSUInteger i = 0; i < 6; i += 2) {
        YTMULyricLine *changed = [partialLines[i] copy];
        changed.text = [changed.text stringByAppendingString:@" (live)"];
        partialLines[i] = changed;
    }
    YTMULyricsResult *full = WordShared(@"Full", @"S", 6, 0, YES);
    lines = YTMUWordLyricsBorrow(shown.lines, @[partialLines, full.lines], &chosen);
    YTMU_ASSERT_EQ_INT(chosen, 1);
    lines = YTMUWordLyricsBorrow(shown.lines, @[partialLines], &chosen);
    YTMU_ASSERT_EQ_INT(chosen, 0);
    for (NSUInteger i = 0; i < 6; i++) {
        YTMU_ASSERT((lines[i].words.count > 0) == (i % 2 == 1), "line %lu: words only where the text matches", (unsigned long)i);
    }
}

static YTMULyricsManager *BorrowManager(NSArray *providers) {
    YTMULyricsManager *m = WordManager(providers, nil);
    [m setValue:@0.05 forKey:@"probeDelaySeconds"];
    return m;
}

// The lyrics the usual order picks stay on screen; a source that times
// words and has the same lines lends them its word times once the
// availability probe has fetched it — no extra request.
YTMU_TEST(WordLyrics_manager_borrowsWordTimesKeepsTheLyrics) {
    YTMUTestFakeLyricsProvider *line = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"LineSource"];
    YTMUTestFakeLyricsProvider *word = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"WordSource"];
    line.result = WordShared(@"LineSource", @"Borrow Song", 8, 0, NO);
    word.result = WordShared(@"WordSource", @"Borrow Song", 8, 400, YES);
    word.timesWords = YES;
    YTMULyricsManager *m = BorrowManager(@[line, word]);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-borrow", @"Borrow Song", @"Artist");
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return m.state == YTMULyricsFetchStateDone; }), "done");
    YTMU_ASSERT_EQ_STR(m.currentResult.sourceName, @"LineSource");
    YTMU_ASSERT(YTMUTestWaitUntil(3, ^BOOL{ return m.currentResult.hasWordTimings; }), "no words borrowed");
    YTMU_ASSERT_EQ_STR(m.currentResult.sourceName, @"LineSource");
    YTMU_ASSERT_EQ_STR(m.currentResult.wordTimingsSource, @"WordSource");
    YTMU_ASSERT_EQ_STR(m.currentResult.lines[2].text, line.result.lines[2].text);
    YTMU_ASSERT(fabs(m.currentResult.lines[2].words[0].startMs - m.currentResult.lines[2].timeInMs) < 1, "words on the shown lines' timing");
    YTMU_ASSERT_EQ_INT(word.searchCount, 1);
    YTMU_ASSERT_EQ_INT(line.searchCount, 1);

    // The cache keeps what each source served.
    YTMULyricsResult *cached = [[YTMULyricsCache sharedCache] resultForKey:[YTMULyricsCache cacheKeyForInfo:info source:@"LineSource"]];
    YTMU_ASSERT(cached.hasText && !cached.hasWordTimings, "borrowed words went into the line source's cache entry");
    [[YTMULyricsCache sharedCache] storeResult:m.currentResult forKey:@"borrow-store"];
    YTMU_ASSERT(![[YTMULyricsCache sharedCache] resultForKey:@"borrow-store"].hasWordTimings, "storing the shown result keeps borrowed words");
    YTMU_ASSERT(m.currentResult.hasWordTimings, "storing took the words off the shown result");

    // Played again: borrowed at once, from the cache.
    [m clearCurrent];
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return m.state == YTMULyricsFetchStateDone; }), "done again");
    YTMU_ASSERT(m.currentResult.hasWordTimings && [m.currentResult.sourceName isEqualToString:@"LineSource"], "replay: words with the lyrics");
    WordManagerReset(m);
}

// Another version of the song from the word source (other lines) changes
// nothing; a source's own word times are not replaced; nothing at all when
// no source times words.
YTMU_TEST(WordLyrics_manager_borrowsNothingThatDoesNotMatch) {
    YTMUTestFakeLyricsProvider *line = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"LineSource"];
    YTMUTestFakeLyricsProvider *word = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"WordSource"];
    line.result = WordShared(@"LineSource", @"Version Song", 8, 0, NO);
    word.result = YTMUTestWordTimedResult(@"WordSource", @"Version Song", @"Artist", 8);   // "WordSource line N"
    word.timesWords = YES;
    YTMULyricsManager *m = BorrowManager(@[line, word]);
    [m refreshWithInfo:YTMUTestInfo(@"v-borrow-version", @"Version Song", @"Artist")];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return m.state == YTMULyricsFetchStateDone && word.searchCount == 1; }), "done and probed");
    YTMUTestWaitUntil(0.3, ^BOOL{ return NO; });
    YTMU_ASSERT(!m.currentResult.hasWordTimings, "another version lent words");
    YTMU_ASSERT_EQ_STR(m.currentResult.sourceName, @"LineSource");

    // The source that won times its own words: kept as they are.
    YTMUTestFakeLyricsProvider *own = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"OwnWords"];
    own.result = WordShared(@"OwnWords", @"Own Song", 8, 0, YES);
    own.timesWords = YES;
    word.result = WordShared(@"WordSource", @"Own Song", 8, 250, YES);
    m = BorrowManager(@[own, word]);
    [m refreshWithInfo:YTMUTestInfo(@"v-borrow-own", @"Own Song", @"Artist")];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return m.state == YTMULyricsFetchStateDone && word.searchCount == 2; }), "done and probed");
    YTMUTestWaitUntil(0.3, ^BOOL{ return NO; });
    YTMU_ASSERT_EQ_STR(m.currentResult.sourceName, @"OwnWords");
    YTMU_ASSERT(m.currentResult.wordTimingsSource.length == 0, "its own words were replaced by %@", m.currentResult.wordTimingsSource);

    // A word source of another song (wrong title and artist) lends nothing.
    YTMUTestFakeLyricsProvider *stranger = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"Stranger"];
    stranger.result = WordShared(@"Stranger", @"Completely Different", 8, 0, YES);
    stranger.result.artists = @[@"Someone Else"];
    stranger.timesWords = YES;
    line.result = WordShared(@"LineSource", @"Real Song", 8, 0, NO);
    m = BorrowManager(@[line, stranger]);
    [m refreshWithInfo:YTMUTestInfo(@"v-borrow-stranger", @"Real Song", @"Artist")];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return m.state == YTMULyricsFetchStateDone && stranger.searchCount == 1; }), "done and probed");
    YTMUTestWaitUntil(0.3, ^BOOL{ return NO; });
    YTMU_ASSERT(!m.currentResult.hasWordTimings, "another song lent words");
    WordManagerReset(m);
}
