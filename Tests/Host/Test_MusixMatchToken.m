// Musixmatch through its app's own gateway (apic-appmobile, app_id
// mac-ios-v2.0), as Myzel394/navidrome-musixmatch-plugin calls it: one token
// that lasts hours and is not asked for again after a refusal, a search that
// lists the catalog entries, lyrics fetched per entry (synced first, words
// from richsync), the server's matcher only when the search lists nothing,
// and the API's own status — not HTTP's — deciding what a reply means.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "Lyrics/Providers/YTMUMusixMatchProvider.h"
#import "Lyrics/YTMUWordLyrics.h"
#import "YTMUTestFakeLyricsProvider.h"

@interface YTMUMusixMatchProvider (YTMUTokenTesting)
- (void)getToken:(void(^)(NSString *token, NSError *error))completion;
@end

static NSString *const TokenOK = @"{\"message\":{\"header\":{\"status_code\":200},\"body\":{\"user_token\":\"tok-lives-for-hours\"}}}";

static YTMUMusixMatchProvider *ProviderOn(YTMUTestHTTPServer *server) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});   // no persisted token
    YTMUMusixMatchProvider *p = [[YTMUMusixMatchProvider alloc] init];
    p.endpointBaseURL = server.baseURL;
    return p;
}

static NSString *TokenSync(YTMUMusixMatchProvider *provider, NSError **outError) {
    __block NSString *token = nil; __block NSError *error = nil; __block BOOL done = NO;
    [provider getToken:^(NSString *t, NSError *e) { token = t; error = e; done = YES; }];
    YTMUTestWaitUntil(6, ^BOOL{ return done; });
    if (outError) *outError = error;
    return token;
}

static YTMULyricsResult *SearchSync(YTMUMusixMatchProvider *provider, YTMULyricsSearchInfo *info, NSError **outError) {
    __block YTMULyricsResult *result = nil; __block NSError *error = nil; __block BOOL done = NO;
    [provider searchWithInfo:info completion:^(YTMULyricsResult *r, NSError *e) { result = r; error = e; done = YES; }];
    YTMU_ASSERT(YTMUTestWaitUntil(8, ^BOOL{ return done; }), "search never completed");
    if (outError) *outError = error;
    return result;
}

static NSData *JSONData(id object) {
    return [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
}

static NSDictionary *Call(NSInteger status, id body) {
    return body ? @{@"message": @{@"header": @{@"status_code": @(status)}, @"body": body}}
                : @{@"message": @{@"header": @{@"status_code": @(status)}}};
}

static NSDictionary *Entry(NSInteger trackId, NSString *name, NSString *artist, NSInteger length, BOOL synced, BOOL richsync, BOOL instrumental) {
    return @{@"track": @{@"track_id": @(trackId), @"track_name": name, @"artist_name": artist, @"album_name": @"",
                         @"track_length": @(length), @"has_lyrics": @1, @"instrumental": @(instrumental ? 1 : 0),
                         @"has_subtitles": @(synced ? 1 : 0), @"has_richsync": @(richsync ? 1 : 0)}};
}

// A macro.subtitles.get answer. `lrc` / `richsync` may be nil.
static NSDictionary *Macro(NSDictionary *track, NSString *plain, NSString *lrc, id richsync) {
    NSMutableDictionary *calls = [NSMutableDictionary dictionary];
    if (track) calls[@"matcher.track.get"] = Call(200, @{@"track": track});
    calls[@"track.lyrics.get"] = plain ? Call(200, @{@"lyrics": @{@"lyrics_body": plain}}) : Call(404, nil);
    calls[@"track.subtitles.get"] = lrc ? Call(200, @{@"subtitle_list": @[@{@"subtitle": @{@"subtitle_body": lrc}}]}) : Call(404, nil);
    if (richsync) {
        NSString *body = [[NSString alloc] initWithData:JSONData(richsync) encoding:NSUTF8StringEncoding];
        calls[@"track.richsync.get"] = Call(200, @{@"richsync": @{@"richsync_body": body}});
    }
    return Call(200, @{@"macro_calls": calls});
}

static NSString *QueryValue(NSString *path, NSString *name) {
    NSURLComponents *components = [NSURLComponents componentsWithString:[@"http://h" stringByAppendingString:path]];
    for (NSURLQueryItem *item in components.queryItems) if ([item.name isEqualToString:name]) return item.value;
    return nil;
}

static NSArray<YTMUTestHTTPRequest *> *RequestsFor(YTMUTestHTTPServer *server, NSString *action) {
    NSMutableArray *found = [NSMutableArray array];
    for (YTMUTestHTTPRequest *r in server.requests) if ([r.path containsString:[NSString stringWithFormat:@"/ws/1.1/%@?", action]]) [found addObject:r];
    return found;
}

// Every call is the app gateway's: its host path, app_id, a fresh `t`, the
// app's version and user-agent headers, and no cookie.
YTMU_TEST(MusixMatch_callsAreTheAppGatewaysOnes) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setTextResponse:TokenOK contentType:@"application/json" status:200];
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    YTMU_ASSERT_EQ_STR(TokenSync(provider, NULL), @"tok-lives-for-hours");

    YTMUTestHTTPRequest *request = server.requests.firstObject;
    YTMU_ASSERT([request.path hasPrefix:@"/ws/1.1/token.get?"], "path %@", request.path);
    YTMU_ASSERT_EQ_STR(QueryValue(request.path, @"app_id"), @"mac-ios-v2.0");
    YTMU_ASSERT_EQ_STR(QueryValue(request.path, @"user_language"), @"en");
    long long t = [QueryValue(request.path, @"t") longLongValue];
    long long now = (long long)([[NSDate date] timeIntervalSince1970] * 1000);
    YTMU_ASSERT(llabs(now - t) < 60000, "t should be the time in ms, got %lld", t);
    YTMU_ASSERT_EQ_STR(request.headers[@"x-mxm-app-version"], @"10.1.1");
    YTMU_ASSERT_EQ_STR(request.headers[@"x-user-agent"], @"Musixmatch/2025120901 CFNetwork/3860.300.31 Darwin/25.2.0");
    YTMU_ASSERT_EQ_STR(request.headers[@"accept"], @"application/json");
    YTMU_ASSERT(request.headers[@"cookie"] == nil, "no cookie should be sent, got %@", request.headers[@"cookie"]);
    [server stop];
}

// A real token lasts hours; re-minting per song is what gets an IP flagged.
YTMU_TEST(MusixMatch_tokenIsReusedAcrossSongs_andSurvivesRelaunch) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setTextResponse:TokenOK contentType:@"application/json" status:200];
    YTMUMusixMatchProvider *provider = ProviderOn(server);

    YTMU_ASSERT_EQ_STR(TokenSync(provider, NULL), @"tok-lives-for-hours");
    NSUInteger afterFirst = server.requests.count;
    for (int i = 0; i < 5; i++) YTMU_ASSERT_EQ_STR(TokenSync(provider, NULL), @"tok-lives-for-hours");
    YTMU_ASSERT_EQ_INT(server.requests.count, afterFirst);   // five more songs, zero extra token.get

    // Relaunch: the stored token is still valid, so starting the app is not a request.
    YTMUMusixMatchProvider *relaunched = [[YTMUMusixMatchProvider alloc] init];
    relaunched.endpointBaseURL = server.baseURL;
    YTMU_ASSERT_EQ_STR(TokenSync(relaunched, NULL), @"tok-lives-for-hours");
    YTMU_ASSERT_EQ_INT(server.requests.count, afterFirst);
    [server stop];
}

// Lookups that need a token at the same moment share one token.get.
YTMU_TEST(MusixMatch_concurrentLookups_shareOneTokenRequest) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setTextResponse:TokenOK contentType:@"application/json" status:200];
    server.responseDelay = 0.3;
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    __block NSInteger answered = 0;
    for (int i = 0; i < 6; i++) {
        [provider getToken:^(NSString *token, NSError *error) {
            if ([token isEqualToString:@"tok-lives-for-hours"]) answered++;
        }];
    }
    YTMU_ASSERT(YTMUTestWaitUntil(6, ^BOOL{ return answered == 6; }), "every caller should get the token (got %ld)", (long)answered);
    YTMU_ASSERT_EQ_INT(server.requests.count, 1);
    [server stop];
}

// A burst is answered with HTTP 403; after one, the provider asks nothing for
// a while instead of going on song after song.
YTMU_TEST(MusixMatch_http403_staysQuiet) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        if ([req.path containsString:@"token.get"]) { *status = 200; return [TokenOK dataUsingEncoding:NSUTF8StringEncoding]; }
        *status = 403;
        headers[@"Content-Type"] = @"text/html";
        return [@"<html>Forbidden</html>" dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    for (int i = 0; i < 4; i++) {
        NSError *error = nil;
        YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-403", @"Erase", @"Vexalune");
        info.duration = 180;
        YTMU_ASSERT(SearchSync(provider, info, &error) == nil, "no lyrics");
        YTMU_ASSERT(error != nil, "song %d: a refused search must be an error", i);
    }
    YTMU_ASSERT_EQ_INT(RequestsFor(server, @"track.search").count, 1);   // three more songs, no new searches
    [server stop];
}

// "401 captcha" on a lookup is the WAF, not a stale token: no re-mint (a
// fresh token gets the same answer), and nothing more is asked for a while.
YTMU_TEST(MusixMatch_captcha_coolsDown_withoutReMinting) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
        return [@"{\"message\":{\"header\":{\"status_code\":401,\"hint\":\"captcha\"},\"body\":\"\"}}" dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    for (int i = 0; i < 4; i++) {
        NSError *error = nil;
        YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-captcha", @"Erase", @"Vexalune");
        info.duration = 180;
        YTMU_ASSERT(SearchSync(provider, info, &error) == nil, "no lyrics");
        YTMU_ASSERT(error != nil, "song %d: a captcha must be an error", i);
    }
    YTMU_ASSERT_EQ_INT(RequestsFor(server, @"token.get").count, 1);       // never re-minted
    YTMU_ASSERT_EQ_INT(RequestsFor(server, @"track.search").count, 1);    // three more songs, no new searches
    [server stop];
}

// A token an earlier build minted with the old apic.musixmatch.com credentials
// means nothing to the app gateway.
YTMU_TEST(MusixMatch_tokenFromTheOldCredentials_isNotReused) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setTextResponse:TokenOK contentType:@"application/json" status:200];
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES,
                          @"musixmatch_userToken": @"tok-old",
                          @"musixmatch_userTokenExpiresAt": @([[NSDate date] timeIntervalSince1970] + 3600),
                          @"musixmatch_appId": @"android-player-v1.0"});
    YTMUMusixMatchProvider *provider = [[YTMUMusixMatchProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    YTMU_ASSERT_EQ_STR(TokenSync(provider, NULL), @"tok-lives-for-hours");
    YTMU_ASSERT_EQ_INT(server.requests.count, 1);
    [server stop];
}

// A refused token.get is not asked again for a while — retrying each song is
// the steady beacon that keeps an exit flagged. A retired credential's
// "UpgradeOnly…" token counts as a refusal.
YTMU_TEST(MusixMatch_refusedToken_coolsDown_insteadOfAskingEverySong) {
    for (NSString *answer in @[@"{\"message\":{\"header\":{\"status_code\":401,\"hint\":\"captcha\"}}}",
                               @"{\"message\":{\"header\":{\"status_code\":200},\"body\":{\"user_token\":\"UpgradeOnlyUpgradeOnly\"}}}"]) {
        YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
        [server setTextResponse:answer contentType:@"application/json" status:200];
        YTMUMusixMatchProvider *provider = ProviderOn(server);

        NSError *error = nil;
        YTMU_ASSERT_EQ_INT(TokenSync(provider, &error).length, 0);
        YTMU_ASSERT(error != nil, "a refusal must be an error");
        if ([answer containsString:@"captcha"]) {
            YTMU_ASSERT([error.localizedDescription containsString:@"captcha"],
                        "the reason Musixmatch gave should reach the error: %@", error.localizedDescription);
        }
        YTMU_ASSERT_EQ_INT(server.requests.count, 1);
        for (int i = 0; i < 4; i++) (void)TokenSync(provider, NULL);
        YTMU_ASSERT_EQ_INT(server.requests.count, 1);   // four more songs, no new requests
        [server stop];
    }
}

// The search lists every catalog entry for the song. Entries by another
// artist, instrumental ones and the "no result" placeholder are skipped; of
// the rest, one about as long as the video and synced is fetched first — not
// the live version that is synced but 30 s longer, not a plain-only one — and
// its richsync times the words of its LRC lines. One lyrics request in all.
YTMU_TEST(MusixMatch_search_fetchesTheClosestSyncedEntry_withWordTimes) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    NSString *lrc = @"[00:01.00]hello world\n[00:05.00]second line\n";
    NSArray *richsync = @[@{@"ts": @1.0, @"te": @4.0, @"x": @"hello world",
                            @"l": @[@{@"c": @"hello", @"o": @0}, @{@"c": @" ", @"o": @0.5}, @{@"c": @"world", @"o": @0.6}]},
                          @{@"ts": @5.0, @"te": @8.0, @"x": @"second line",
                            @"l": @[@{@"c": @"second", @"o": @0}, @{@"c": @" ", @"o": @0.4}, @{@"c": @"line", @"o": @0.5}]}];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
        if ([req.path containsString:@"track.search"]) {
            return JSONData(Call(200, @{@"track_list": @[
                Entry(115264642, @"Night Drive", @"Lumen Arc", 200, YES, YES, NO),   // placeholder
                Entry(11, @"Night Drive", @"Other Band", 201, YES, YES, NO),         // another artist's
                Entry(12, @"Night Drive (Instrumental)", @"Lumen Arc", 200, YES, NO, YES),
                Entry(13, @"Night Drive - Live", @"Lumen Arc", 231, YES, YES, NO),   // synced, 30 s longer
                Entry(14, @"Night Drive", @"Lumen Arc", 200, NO, NO, NO),            // plain only
                Entry(15, @"Night Drive", @"Lumen Arc", 203, YES, YES, NO),          // the one
            ]}));
        }
        if ([QueryValue(req.path, @"track_id") isEqualToString:@"15"]) {
            return JSONData(Macro(nil, @"hello world\nsecond line", lrc, richsync));
        }
        return JSONData(Macro(nil, @"wrong lyrics", nil, nil));
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-s", @"Night Drive (Official Audio)", @"Lumen Arc");
    info.duration = 201;

    NSError *error = nil;
    YTMULyricsResult *result = SearchSync(provider, info, &error);
    YTMU_ASSERT(error == nil, "unexpected error %@", error);
    YTMU_ASSERT(result.isSynced, "the synced entry should have been taken");
    YTMU_ASSERT([result.lineTexts containsObject:@"hello world"], "lines %@", result.lineTexts);
    YTMU_ASSERT(result.hasWordTimings, "richsync should time the words");
    // The entry's own length, not the video's: that is what tells lyrics timed
    // for a studio track from ones for the live video playing.
    YTMU_ASSERT(fabs(result.duration - 203) < 0.5, "duration %.0f, the entry is 203 s", result.duration);
    YTMULyricLine *first = nil;
    for (YTMULyricLine *line in result.lines) if ([line.text isEqualToString:@"hello world"]) first = line;
    YTMU_ASSERT_EQ_INT(first.words.count, 2);
    YTMU_ASSERT(NSEqualRanges(first.words[1].range, NSMakeRange(6, 5)), "range %@", NSStringFromRange(first.words[1].range));
    YTMU_ASSERT(fabs(first.words[1].startMs - 1600) < 1 && fabs(first.words[1].endMs - 4000) < 1,
                "world runs 1.6 s → 4.0 s, got %.0f → %.0f", first.words[1].startMs, first.words[1].endMs);

    NSArray *searches = RequestsFor(server, @"track.search");
    YTMU_ASSERT_EQ_INT(searches.count, 1);
    YTMU_ASSERT_EQ_STR(QueryValue([searches.firstObject path], @"q_track"), @"Night Drive");
    NSArray *macros = RequestsFor(server, @"macro.subtitles.get");
    YTMU_ASSERT_EQ_INT(macros.count, 1);
    YTMU_ASSERT_EQ_STR(QueryValue([macros.firstObject path], @"optional_calls"), @"track.richsync");
    [server stop];
}

// Plain lyrics in hand, a second entry is fetched only when the search says it
// is synced; when none is, the plain ones are the answer, without Musixmatch's
// commercial-use footer.
YTMU_TEST(MusixMatch_search_plainOnly_keepsThePlainLyrics_withoutTheFooter) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
        if ([req.path containsString:@"track.search"]) {
            return JSONData(Call(200, @{@"track_list": @[Entry(21, @"Quiet Room", @"Ada Mori", 180, NO, NO, NO),
                                                          Entry(22, @"Quiet Room", @"Ada Mori", 182, NO, NO, NO)]}));
        }
        return JSONData(Macro(nil, @"first line\nsecond line\n\n******* This Lyrics is NOT for Commercial use *******\n(1409624551234)", nil, nil));
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-p", @"Quiet Room", @"Ada Mori");
    info.duration = 180;

    YTMULyricsResult *result = SearchSync(provider, info, NULL);
    YTMU_ASSERT(result && !result.isSynced, "plain lyrics expected");
    YTMU_ASSERT_EQ_STR(result.plainLyrics, @"first line\nsecond line");
    YTMU_ASSERT_EQ_INT(RequestsFor(server, @"macro.subtitles.get").count, 1);
    [server stop];
}

// Musixmatch serves generated gibberish to clients it distrusts; it is not lyrics.
YTMU_TEST(MusixMatch_placeholderGibberish_isNotLyrics) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
        if ([req.path containsString:@"track.search"]) {
            return JSONData(Call(200, @{@"track_list": @[Entry(31, @"Glass Comet", @"Tsuyu", 150, YES, NO, NO)]}));
        }
        return JSONData(Macro(nil, @"Wob gopini den tefe\nwoxica fero gogoh vudob wiya",
                              @"[00:01.00]Wob gopini den tefe\n[00:03.00]woxica fero gogoh vudob wiya\n", nil));
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-g", @"Glass Comet", @"Tsuyu");
    info.duration = 150;
    NSError *declined = nil;
    YTMU_ASSERT(SearchSync(provider, info, &declined) == nil, "gibberish must not be returned as lyrics");
    YTMU_ASSERT(declined != nil, "the placeholder is Musixmatch declining the client: an error, not no lyrics");
    [server stop];
}

// A name in another script lists nothing (森津健志 vs "Kento Morizu"), so the
// server's matcher is asked — with the cleaned title, and without a q_duration
// of 0 when the length is unknown, which makes it match nothing.
YTMU_TEST(MusixMatch_emptySearch_asksTheMatcher) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    NSDictionary *track = @{@"track_id": @41, @"track_name": @"Citron", @"artist_name": @"Kento Morizu"};
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
        if ([req.path containsString:@"track.search"]) return JSONData(Call(200, @{@"track_list": @[]}));
        return JSONData(Macro(track, @"line one\nline two", @"[00:01.00]line one\n[00:05.00]line two\n", nil));
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-m", @"Citron (Official Video)", @"森津健志");
    info.duration = 0;

    YTMULyricsResult *result = SearchSync(provider, info, NULL);
    YTMU_ASSERT(result.isSynced, "the matcher's lyrics should be taken");
    YTMU_ASSERT_EQ_STR(result.title, @"Citron");
    NSArray *macros = RequestsFor(server, @"macro.subtitles.get");
    YTMU_ASSERT_EQ_INT(macros.count, 1);
    YTMU_ASSERT_EQ_STR(QueryValue([macros.firstObject path], @"q_track"), @"Citron");
    YTMU_ASSERT_EQ_STR(QueryValue([macros.firstObject path], @"q_artist"), @"森津健志");
    YTMU_ASSERT(QueryValue([macros.firstObject path], @"q_duration") == nil, "an unknown duration must not be sent");
    [server stop];
}

// One search per song, so it is made with the title alone: the search
// matches every word, and "ぬえろ - ステラノート (feat.IA)" finds nothing.
YTMU_TEST(MusixMatch_searchesWithTheTitleAlone) {
    NSArray *cases = @[
        @[@"ぬえろ - ステラノート (feat.IA)", @"ぬえろ", @"ステラノート"],
        @[@"rinpa - ヨルノキロク / Night Journal feat.初音ミク", @"rinpa", @"ヨルノキロク"],
        @[@"FARTHER / 初音ミク", @"someone", @"FARTHER"],
        @[@"【初音ミク】spiral【オリジナル曲】", @"RIRU", @"spiral"],
        @[@"Veltrix × noam - monochrome", @"Veltrix", @"monochrome"],
        @[@"HIKARIBA「星を数える」Official Music Video", @"HIKARIBA", @"星を数える"],
        @[@"Night Drive (Official Audio)", @"Lumen Arc", @"Night Drive"],
        @[@"Thistle", @"Tsuyu", @"Thistle"],
        @[@"ご案内は、n番乗り場まで。/ ナースロボ_タイプＴ", @"伊藤乃子", @"ご案内は、n番乗り場まで。"],
        @[@"ウィンディロード - (Official Audio)", @"Yua", @"ウィンディロード"],
        @[@"AB/CD Tribute", @"Someone", @"AB/CD Tribute"],
        @[@"Self-Portrait", @"Someone", @"Self-Portrait"],
    ];
    for (NSArray *c in cases) {
        YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
        server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
            *status = 200;
            headers[@"Content-Type"] = @"application/json";
            if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
            return JSONData(Call(200, @{@"track_list": @[]}));
        };
        YTMUMusixMatchProvider *provider = ProviderOn(server);
        YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-t", c[0], c[1]);
        info.duration = 200;
        (void)SearchSync(provider, info, NULL);
        NSString *path = [RequestsFor(server, @"track.search").firstObject path];
        YTMU_ASSERT_EQ_STR(QueryValue(path, @"q_track"), c[2]);
        [server stop];
    }
}

// A title or artist with "&" or "+" must reach the API whole.
YTMU_TEST(MusixMatch_ampersandInANameIsEscaped) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
        return JSONData(Call(200, @{@"track_list": @[]}));
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-amp", @"Salt + Pepper", @"Hollis & Brand");
    info.duration = 200;
    (void)SearchSync(provider, info, NULL);
    NSString *path = [RequestsFor(server, @"track.search").firstObject path];
    YTMU_ASSERT_EQ_STR(QueryValue(path, @"q_artist"), @"Hollis & Brand");
    YTMU_ASSERT_EQ_STR(QueryValue(path, @"q_track"), @"Salt + Pepper");
    [server stop];
}

// The HTTP status is 200 even when the API refuses the call; the real one is
// in message.header. A refused token is dropped and re-minted once — it must
// not read as "no lyrics", which the six-hour cache would make permanent.
YTMU_TEST(MusixMatch_apiLevel401_reMintsTheToken_insteadOfReportingNoMatch) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    __block NSInteger tokensMinted = 0;
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path containsString:@"token.get"]) {
            tokensMinted++;
            return JSONData(Call(200, @{@"user_token": [NSString stringWithFormat:@"tok-%ld", (long)tokensMinted]}));
        }
        if ([QueryValue(req.path, @"usertoken") isEqualToString:@"tok-1"]) {
            return [@"{\"message\":{\"header\":{\"status_code\":401,\"hint\":\"renew\"},\"body\":\"\"}}" dataUsingEncoding:NSUTF8StringEncoding];
        }
        if ([req.path containsString:@"track.search"]) {
            return JSONData(Call(200, @{@"track_list": @[Entry(51, @"Erase", @"Vexalune", 180, YES, NO, NO)]}));
        }
        return JSONData(Macro(nil, @"one\ntwo", @"[00:01.00]one\n[00:03.00]two\n", nil));
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-401", @"Erase", @"Vexalune");
    info.duration = 180;

    NSError *error = nil;
    YTMULyricsResult *result = SearchSync(provider, info, &error);
    YTMU_ASSERT(error == nil, "unexpected error %@", error);
    YTMU_ASSERT(result.isSynced, "the retry with a fresh token should have found lyrics");
    YTMU_ASSERT_EQ_INT(tokensMinted, 2);   // stale token dropped, one fresh mint
    [server stop];
}

// If the API keeps refusing, that must reach the user as the reason it gave —
// never as "no lyrics for this song".
YTMU_TEST(MusixMatch_persistent401_surfacesTheReason_notASilentMiss) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
        return [@"{\"message\":{\"header\":{\"status_code\":401,\"hint\":\"renew\"},\"body\":{\"macro_calls\":{}}}}" dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-401b", @"Erase", @"Vexalune");
    info.duration = 180;

    NSError *error = nil;
    YTMULyricsResult *result = SearchSync(provider, info, &error);
    YTMU_ASSERT(result == nil, "no lyrics should be returned");
    YTMU_ASSERT(error != nil, "a refused call must not look like an empty result");
    YTMU_ASSERT([error.localizedDescription containsString:@"401"] && [error.localizedDescription containsString:@"renew"],
                "the reason should reach the error, got %@", error.localizedDescription);
    [server stop];
}

// Richsync on its own: chunks become words (spaces between them don't), a
// chunk runs to the next one's start and the last to the line's end, lines
// last until the next one starts, and a late first line gets a silent lead-in.
YTMU_TEST(MusixMatch_richsyncLines) {
    NSArray *richsync = @[@{@"ts": @12.5, @"te": @15.0, @"x": @"two words",
                            @"l": @[@{@"c": @"two", @"o": @0}, @{@"c": @" ", @"o": @0.8}, @{@"c": @"words", @"o": @1.0}]},
                          @{@"ts": @2.0, @"te": @4.0, @"x": @"星を数える",
                            @"l": @[@{@"c": @"星", @"o": @0}, @{@"c": @"を", @"o": @0.3}, @{@"c": @"数える", @"o": @0.6}]}];
    NSString *body = [[NSString alloc] initWithData:JSONData(richsync) encoding:NSUTF8StringEncoding];
    NSArray<YTMULyricLine *> *lines = YTMUWordLyricsLinesFromMusixmatchRichsync(body);
    YTMU_ASSERT_EQ_INT(lines.count, 3);
    YTMU_ASSERT_EQ_STR(lines[0].text, @"");
    YTMU_ASSERT_EQ_STR(lines[1].text, @"星を数える");
    YTMU_ASSERT(fabs(lines[1].durationMs - 10500) < 1, "a line lasts until the next starts, got %.0f", lines[1].durationMs);
    YTMU_ASSERT_EQ_INT(lines[1].words.count, 3);
    YTMU_ASSERT(NSEqualRanges(lines[1].words[2].range, NSMakeRange(2, 3)), "range %@", NSStringFromRange(lines[1].words[2].range));
    YTMU_ASSERT(fabs(lines[1].words[2].startMs - 2600) < 1 && fabs(lines[1].words[2].endMs - 4000) < 1, "times");
    YTMU_ASSERT_EQ_STR(lines[2].text, @"two words");
    YTMU_ASSERT_EQ_INT(lines[2].words.count, 2);
    YTMU_ASSERT(fabs(lines[2].words[0].endMs - 13300) < 1, "a word runs to the next chunk, got %.0f", lines[2].words[0].endMs);
    YTMU_ASSERT(YTMUWordLyricsLinesFromMusixmatchRichsync(@"not json").count == 0, "garbage gives no lines");
}

// macro.subtitles.get answers 200 around its sub-calls; one of them refused
// (429 inside, or 401 captcha inside) is an error and a pause, not "this song
// has no lyrics". A sub-call's 404 is still a plain "nothing filed".
YTMU_TEST(MusixMatch_refusedSubCall_isAnError_notNoLyrics) {
    for (NSNumber *inner in @[@429, @401]) {
        YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
        server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
            *status = 200;
            headers[@"Content-Type"] = @"application/json";
            if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
            if ([req.path containsString:@"track.search"]) return JSONData(Call(200, @{@"track_list": @[]}));
            NSDictionary *refused = inner.integerValue == 401
                ? @{@"message": @{@"header": @{@"status_code": @401, @"hint": @"captcha"}}}
                : Call(429, nil);
            return JSONData(Call(200, @{@"macro_calls": @{@"matcher.track.get": refused,
                                                          @"track.lyrics.get": Call(404, nil),
                                                          @"track.subtitles.get": Call(404, nil)}}));
        };
        YTMUMusixMatchProvider *provider = ProviderOn(server);
        YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-sub", @"Erase", @"Vexalune");
        info.duration = 180;
        for (int i = 0; i < 3; i++) {
            NSError *error = nil;
            YTMU_ASSERT(SearchSync(provider, info, &error) == nil, "no lyrics");
            YTMU_ASSERT(error != nil, "inner %@, song %d: a refused sub-call must be an error", inner, i);
        }
        YTMU_ASSERT_EQ_INT(RequestsFor(server, @"macro.subtitles.get").count, 1);   // paused after it
        [server stop];
    }
    // A sub-call's 404 is an answer: no lyrics, no error.
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path containsString:@"token.get"]) return [TokenOK dataUsingEncoding:NSUTF8StringEncoding];
        if ([req.path containsString:@"track.search"]) return JSONData(Call(200, @{@"track_list": @[]}));
        return JSONData(Call(200, @{@"macro_calls": @{@"matcher.track.get": Call(404, nil), @"track.lyrics.get": Call(404, nil)}}));
    };
    YTMUMusixMatchProvider *provider = ProviderOn(server);
    NSError *error = nil;
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-mxm-404", @"Erase", @"Vexalune");
    info.duration = 180;
    YTMU_ASSERT(SearchSync(provider, info, &error) == nil && error == nil, "a 404 inside is a plain miss: %@", error);
    [server stop];
}
