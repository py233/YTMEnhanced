// Telling the right song from a same-titled other one when the player's
// artist is only the uploading channel: artists the video itself credits,
// the other names a source files an artist under, instrumental versions,
// and lyrics found by the video's id.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "YTMUTestHTTPServer.h"
#import "YTMUTestFakeLLM.h"
#import "Lyrics/YTMULyricsTitleNormalizer.h"
#import "Lyrics/YTMUInnerTubeDescriptionFetcher.h"
#import "Translation/YTMUTranslator.h"
#import "Lyrics/YTMULyricsManager.h"
#import "Lyrics/YTMULyricsCache.h"
#import "Lyrics/Providers/YTMUNetEaseProvider.h"

@interface YTMUNetEaseProvider (MatchingTesting)
- (NSArray<NSDictionary *> *)candidateSongsFromSongs:(NSArray<NSDictionary *> *)songs info:(YTMULyricsSearchInfo *)info;
@end

@interface YTMULyricsManager (MatchingTesting)
- (double)qualityScoreForResult:(YTMULyricsResult *)result forInfo:(YTMULyricsSearchInfo *)info;
@end

static YTMULyricsManager *MatchingManager(NSArray *providers) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES, @"lyricsTranslationEnabled": @NO,
                          @"lyricsRomanization": @NO, @"lyricsPreferredSource": @"auto", @"lyricsShowInexact": @YES,
                          @"translationProvider": @"google-translate", @"translationDebugLogs": @NO});
    YTMULyricsManager *m = [YTMULyricsManager sharedManager];
    [m clearCurrent];
    [[YTMULyricsCache sharedCache] clearAll];
    [m setValue:providers forKey:@"providers"];
    return m;
}

static YTMULyricsResult *ShownAfterRefresh(YTMULyricsManager *m, YTMULyricsSearchInfo *info) {
    [m refreshWithInfo:info];
    YTMUTestWaitUntil(5, ^BOOL{ return m.state == YTMULyricsFetchStateDone || m.state == YTMULyricsFetchStateError; });
    return m.currentResult;
}

YTMU_TEST(Matching_artistNamedInVideoTitle_isTheSong) {
    // Channel "fuyunoeru" uploads あかるいラジオ工房's song.
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE1"];
    ne.result = YTMUTestSyncedResult(@"MatchNE1", @"揺れる、n番線の灯。", @"あかるいラジオ工房", 20);
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMULyricsResult *shown = ShownAfterRefresh(m, YTMUTestInfo(@"m-credit-title", @"揺れる、n番線の灯。／ あかるいラジオ工房", @"fuyunoeru"));
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchNE1");
}

YTMU_TEST(Matching_artistNamedInDescription_isTheSong) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE2"];
    ne.result = YTMUTestSyncedResult(@"MatchNE2", @"Rooftop (ルーフトップ)", @"Lilac Kiriha", 20);
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"m-credit-desc", @"ルーフトップ", @"伊藤乃子");
    info.shortDescription = @"ルーフトップ / lilackiriha Ver.\nvocal _ 初音ミク";
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, info).sourceName, @"MatchNE2");
}

YTMU_TEST(Matching_artistAlias_matchesRomanizedChannel) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE3"];
    YTMULyricsResult *result = YTMUTestSyncedResult(@"MatchNE3", @"帰郷", @"川風邪", 20);
    result.artistAliases = @[@"kawakaze"];
    ne.result = result;
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-alias", @"帰郷", @"kawakaze")).sourceName, @"MatchNE3");
}

YTMU_TEST(Matching_uncreditedOtherArtist_isStillRejected) {
    // Same title, an artist neither the channel, the title nor the
    // description mentions: a different song (THE PALLET for a Keoru search).
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE4"];
    ne.result = YTMUTestSyncedResult(@"MatchNE4", @"ペーパーランプ", @"THE PALLET", 20);
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"m-other", @"ペーパーランプ", @"Keoru");
    info.shortDescription = @"Music & Lyrics: Keoru\nIllust: someone";
    YTMU_ASSERT(ShownAfterRefresh(m, info) == nil, "a same-titled song by an uncredited artist was shown");
}

YTMU_TEST(Matching_instrumentalVersion_isNotTheSong) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE5"];
    ne.result = YTMUTestSyncedResult(@"MatchNE5", @"again..歩いて (instrumental)", @"Suzune", 20);
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMU_ASSERT(ShownAfterRefresh(m, YTMUTestInfo(@"m-inst", @"again..歩いて (feat. 音街ウナ)", @"Suzune")) == nil,
                "the instrumental version was shown for the sung one");
    YTMU_ASSERT(YTMULyricsTitleIsInstrumentalVersion(@"Song (Off Vocal)"), "off vocal");
    YTMU_ASSERT(YTMULyricsTitleIsInstrumentalVersion(@"Song [Inst.]"), "inst.");
    YTMU_ASSERT(YTMULyricsTitleIsInstrumentalVersion(@"曲名 (カラオケ)"), "karaoke");
    YTMU_ASSERT(!YTMULyricsTitleIsInstrumentalVersion(@"Instinct"), "a word starting with inst");
    YTMU_ASSERT(!YTMULyricsTitleIsInstrumentalVersion(@"Install"), "install");
}

YTMU_TEST(Matching_videoKeyedLyrics_surviveARefreshWithABetterTitle) {
    // The first lookup (player's romanized title) finds the video's own
    // synced lyrics; the refresh with the canonical title must not lose them
    // even when that source then fails.
    YTMUTestFakeLyricsProvider *yt = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchYT"];
    yt.keyedByVideo = YES;
    YTMULyricsResult *own = YTMUTestSyncedResult(@"MatchYT", @"Seiunkouro", @"Fuyunose", 30);
    own.matchedByVideoId = YES;
    yt.result = own;
    YTMUTestFakeLyricsProvider *desc = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchDesc"];
    desc.result = YTMUTestPlainResult(@"MatchDesc", @"星雲航路", @"Fuyunose", 30);
    YTMULyricsManager *m = MatchingManager(@[yt, desc]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-video", @"Seiunkouro", @"Fuyunose")).sourceName, @"MatchYT");
    NSUInteger asked = yt.searchCount;
    yt.result = nil;   // a dropped connection on the second lookup
    YTMULyricsResult *shown = ShownAfterRefresh(m, YTMUTestInfo(@"m-video", @"星雲航路 feat.ぴんぴん 【Seiunkoro - Fuyunose】", @"Fuyunose"));
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchYT");
    YTMU_ASSERT(shown.isSynced, "the synced lyrics were replaced");
    YTMU_ASSERT_EQ_INT(yt.searchCount, asked);
}

YTMU_TEST(NetEase_aliasesCount_andInstrumentalVersionsAreSkipped) {
    YTMUNetEaseProvider *p = [[YTMUNetEaseProvider alloc] init];
    YTMUTestSetSettings(@{@"lyricsShowInexact": @YES});
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"ne-alias", @"帰郷", @"kawakaze");
    info.duration = 200;
    NSArray *songs = @[
        @{@"id": @1, @"name": @"帰郷 (Instrumental)", @"artists": @[@{@"name": @"川風邪", @"alias": @[@"kawakaze"]}], @"duration": @(200000)},
        @{@"id": @2, @"name": @"帰郷", @"artists": @[@{@"name": @"川風邪", @"alias": @[@"kawakaze"]}], @"duration": @(200000)},
    ];
    NSArray<NSDictionary *> *matches = [p candidateSongsFromSongs:songs info:info];
    YTMU_ASSERT(matches.count >= 1, "no candidate kept");
    NSDictionary *first = matches.firstObject[@"song"];
    YTMU_ASSERT_EQ_INT([first[@"id"] integerValue], 2);
    for (NSDictionary *match in matches) YTMU_ASSERT([match[@"song"][@"id"] integerValue] != 1, "instrumental kept");
    YTMU_ASSERT([matches.firstObject[@"strict"] boolValue], "the alias should make it an exact match, got %@", matches.firstObject);
}

// The real shape of the alias case: NetEase's song search lists 港町事変
// with no other names; only the artist's own record says "Harbor Incidents"
// (a translated name, so no reading of the kanji finds it). The song is still
// the right one for the channel "Harbor Incidents", through the real manager.
YTMU_TEST(NetEase_artistRecordAliases_matchTheChannelName) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        NSString *body = @"{\"code\":200}";
        if ([request.path hasPrefix:@"/eapi/cloudsearch/"]) {
            body = @"{\"code\":200,\"result\":{\"songs\":[{\"id\":3319720513,\"name\":\"帰郷\","
                    "\"artists\":[{\"id\":121621452,\"name\":\"港町事変\",\"alias\":[],\"tns\":[]}],\"duration\":203105}]}}";
        } else if ([request.path hasPrefix:@"/eapi/song/lyric"]) {
            body = @"{\"code\":200,\"lrc\":{\"lyric\":\"[00:10.00]一行目の歌詞\\n[00:20.00]二行目の歌詞\\n[00:30.00]三行目の歌詞\\n\"}}";
        } else if ([request.path hasPrefix:@"/eapi/artist/head/info/get"]) {
            body = @"{\"code\":200,\"data\":{\"artist\":{\"id\":121621452,\"name\":\"港町事変\",\"alias\":[\"Harbor Incidents\"],\"transNames\":[]}}}";
        }
        return [body dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUNetEaseProvider *netease = [[YTMUNetEaseProvider alloc] init];
    netease.endpointBaseURL = server.baseURL;
    netease.wordLibraryBaseURLs = @[];
    YTMULyricsManager *m = MatchingManager(@[netease]);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"ne-record-alias", @"帰郷", @"Harbor Incidents");
    info.duration = 203;
    YTMULyricsResult *shown = ShownAfterRefresh(m, info);
    BOOL askedRecord = NO;
    for (YTMUTestHTTPRequest *request in server.requests) if ([request.path hasPrefix:@"/eapi/artist/head/info/get"]) askedRecord = YES;
    YTMU_ASSERT(askedRecord, "the artist's record was never asked for");
    YTMU_ASSERT([shown.sourceName isEqualToString:@"NetEase"] && [shown.plainLyrics containsString:@"二行目の歌詞"], "港町事変's 帰郷 was not accepted for the channel Harbor Incidents (shown %@ %@)", shown.sourceName, shown.title);
    YTMU_ASSERT([shown.artistAliases containsObject:@"Harbor Incidents"], "aliases %@", shown.artistAliases);
    [server stop];
}

// Genius names the artist with its English name ("港町事変 (Tokyo
// Incidents)"), so it passes for the channel "Harbor Incidents"; NetEase
// names the same song's artist "港町事変" alone (a translated name, which no
// reading turns into the English one) and was turned away before Genius
// answered. The synced NetEase lyrics are the same song, and the better ones.
YTMU_TEST(Matching_sameSongConfirmedByAnotherSource_isTaken) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE7"];
    ne.result = YTMUTestSyncedResult(@"MatchNE7", @"冬が始まる", @"港町事変", 20);
    YTMUTestFakeLyricsProvider *genius = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchGenius7"];
    genius.result = YTMUTestPlainResult(@"MatchGenius7", @"冬が始まる (Start of the Winter)", @"港町事変 (Harbor Incidents)", 20);
    YTMULyricsManager *m = MatchingManager(@[ne, genius]);
    YTMULyricsResult *shown = ShownAfterRefresh(m, YTMUTestInfo(@"m-confirm", @"冬が始まる", @"Harbor Incidents"));
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchNE7");
    YTMU_ASSERT(shown.isSynced, "the synced lyrics were not taken");
}

// The confirmation needs the same artist, not just the same title.
YTMU_TEST(Matching_sameTitleOtherArtist_isNotConfirmed) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE8"];
    ne.result = YTMUTestSyncedResult(@"MatchNE8", @"冬が始まる", @"かぼす", 20);
    YTMUTestFakeLyricsProvider *genius = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchGenius8"];
    genius.result = YTMUTestPlainResult(@"MatchGenius8", @"冬が始まる (Start of the Winter)", @"港町事変 (Harbor Incidents)", 20);
    YTMULyricsManager *m = MatchingManager(@[ne, genius]);
    YTMULyricsResult *shown = ShownAfterRefresh(m, YTMUTestInfo(@"m-confirm-other", @"冬が始まる", @"Harbor Incidents"));
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchGenius8");
}

// "(feat. …)" or a translated title in brackets is the same song; a remix,
// a cover or a live take is not, so it confirms only the same version.
YTMU_TEST(Matching_otherVersion_doesNotConfirm) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE9"];
    ne.result = YTMUTestSyncedResult(@"MatchNE9", @"冬が始まる", @"港町事変", 20);
    YTMUTestFakeLyricsProvider *genius = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchGenius9"];
    genius.result = YTMUTestPlainResult(@"MatchGenius9", @"冬が始まる (Acoustic Ver.)", @"港町事変 (Harbor Incidents)", 20);
    YTMULyricsManager *m = MatchingManager(@[ne, genius]);
    YTMULyricsResult *shown = ShownAfterRefresh(m, YTMUTestInfo(@"m-confirm-version", @"冬が始まる (Acoustic Ver.)", @"Harbor Incidents"));
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchGenius9");
}

// English YouTube Music writes Japanese artists in Latin letters ("nuero",
// "Soramine"); the sources keep the original. A name in kana or hangul
// reads out to the same letters, so it matches; a different name does not.
YTMU_TEST(Names_kanaArtistMatchesItsRomanization) {
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"ぬえろ", @"nuero") >= 0.85, "ぬえろ/nuero %.2f", YTMULyricsNameSimilarity(@"ぬえろ", @"nuero"));
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"Soramine", @"ソラミネ") >= 0.85, "ソラミネ");
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"モモツカゼ", @"Momotsukaze") >= 0.85, "モモツカゼ");
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"林森", @"Lin Sen") >= 0.85, "林森");
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"ぬえろ", @"ponta") < 0.3, "ぬえろ/ponta %.2f", YTMULyricsNameSimilarity(@"ぬえろ", @"ponta"));
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"ソラミネ", @"HIKARIBA") < 0.3, "ソラミネ/HIKARIBA");
    // Kanji are read the Japanese way too, in either word order; a reading
    // only partly the same is another name.
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"伊藤乃子", @"ito noco") >= 0.85, "伊藤乃子 %.2f", YTMULyricsNameSimilarity(@"伊藤乃子", @"ito noco"));
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"森村コータ", @"Kota Morimura") >= 0.85, "森村コータ %.2f", YTMULyricsNameSimilarity(@"森村コータ", @"Kota Morimura"));
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"Kawakaze", @"川風邪") >= 0.85, "川風邪");
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"伊藤乃子", @"sato hana") < 0.3, "伊藤乃子/sato hana %.2f", YTMULyricsNameSimilarity(@"伊藤乃子", @"sato hana"));
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"森村コータ", @"Kota") < 0.3, "森村コータ/Kota");
    YTMU_ASSERT(YTMULyricsNameSimilarity(@"港町事変", @"Harbor Incidents") < 0.3, "a translated name is not a reading");
}

// After the AI cleans "Planetes" to "ステラノート", NetEase's ぬえろ is the
// channel "nuero"; before, the artist read as a different one.
YTMU_TEST(Matching_kanaArtist_isTheRomanizedChannel) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE10"];
    ne.result = YTMUTestSyncedResult(@"MatchNE10", @"ステラノート (feat. IA)", @"ぬえろ", 20);
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMULyricsResult *shown = ShownAfterRefresh(m, YTMUTestInfo(@"m-kana", @"ステラノート", @"nuero"));
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchNE10");
}

// A title's own closing "。" kept "帰りたくない。" from matching NetEase's
// "帰りたくない (feat. 鏡音レン)" by the same artist.
YTMU_TEST(Matching_titlePunctuation_doesNotHideTheSong) {
    YTMU_ASSERT(YTMULyricsSimilarity(@"帰りたくない。", @"帰りたくない (feat. 鏡音レン)") >= 0.5, "similarity %.2f", YTMULyricsSimilarity(@"帰りたくない。", @"帰りたくない (feat. 鏡音レン)"));
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE11"];
    ne.result = YTMUTestSyncedResult(@"MatchNE11", @"帰りたくない (feat. 鏡音レン)", @"Kitsune3", 20);
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMULyricsResult *shown = ShownAfterRefresh(m, YTMUTestInfo(@"m-punct", @"帰りたくない。", @"Kitsune 3"));
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchNE11");
}

// Same title, an artist only faintly like the player's: another song.
// TOKAMERIC's "Horizon" (an instrumental) took Vantorre / KAMERA's lyrics
// at a likeness of 0.33, and Keoru's 海と灯台 森川ミオ's 海と白 through her
// other name "Mio Morikawa" (0.38). A spelling variant is still the artist.
YTMU_TEST(Matching_faintlyAlikeArtist_isAnotherSong) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE16"];
    ne.result = YTMUTestSyncedResult(@"MatchNE16", @"Horizon", @"KAMERA", 20);
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMU_ASSERT(ShownAfterRefresh(m, YTMUTestInfo(@"m-faint", @"Horizon", @"TOKAMERIC")) == nil, "KAMERA's Horizon was taken for TOKAMERIC's");

    YTMUTestFakeLyricsProvider *alias = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE17"];
    YTMULyricsResult *other = YTMUTestSyncedResult(@"MatchNE17", @"海と白", @"森川ミオ", 20);
    other.artistAliases = @[@"Mio Morikawa"];
    alias.result = other;
    m = MatchingManager(@[alias]);
    YTMU_ASSERT(ShownAfterRefresh(m, YTMUTestInfo(@"m-faint-alias", @"海と灯台", @"Keoru")) == nil, "海と白 was taken for 海と灯台");

    YTMUTestFakeLyricsProvider *variant = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE18"];
    variant.result = YTMUTestSyncedResult(@"MatchNE18", @"Citron", @"Kento Moridzu", 20);
    m = MatchingManager(@[variant]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-variant", @"Citron", @"Kento Morizu")).sourceName, @"MatchNE18");

    // The same letters in another order are another artist.
    YTMUTestFakeLyricsProvider *anagram = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchGE28"];
    anagram.result = YTMUTestPlainResult(@"MatchGE28", @"Reverie", @"ILMERIA", 20);
    m = MatchingManager(@[anagram]);
    YTMU_ASSERT(ShownAfterRefresh(m, YTMUTestInfo(@"m-anagram", @"reverie", @"ilermia.")) == nil, "ILMERIA's Reverie was taken for ilermia.'s");
    YTMUTestFakeLyricsProvider *vowel = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE28"];
    vowel.result = YTMUTestSyncedResult(@"MatchNE28", @"Hidamari", @"Saaki", 20);
    m = MatchingManager(@[vowel]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-long-vowel", @"Hidamari", @"Saki")).sourceName, @"MatchNE28");
}

// A two-character title is too short to count as contained in NetEase's
// "星砂 (feat. 灯)" by the same artist; a featuring credit is left out when
// titles are compared. A remix of it is still another version.
YTMU_TEST(Matching_shortTitle_withFeaturingCredit_isTheSong) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE14"];
    ne.result = YTMUTestSyncedResult(@"MatchNE14", @"星砂 (feat. 灯)", @"RIRU", 20);
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-short", @"星砂", @"RIRU")).sourceName, @"MatchNE14");

    YTMUTestFakeLyricsProvider *remix = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE15"];
    remix.result = YTMUTestSyncedResult(@"MatchNE15", @"星砂 (Remix)", @"RIRU", 20);
    m = MatchingManager(@[remix]);
    YTMU_ASSERT(ShownAfterRefresh(m, YTMUTestInfo(@"m-short-remix", @"星砂", @"RIRU")) == nil, "a remix was taken for the song");
}

// English YouTube Music shows 港町事変's 散歩日誌 as "Walking Journal" by
// "Harbor Incidents". The AI gets the title back but not the Japanese name,
// so NetEase's right song fails the artist check twice; YouTube Music's own
// Japanese names find it.
static YTMULyricsManager *LocalizedManager(YTMUTestFakeLyricsProvider *provider, NSString *language, YTMUTestHTTPServer *server) {
    YTMUTestFakeLLM *llm = [[YTMUTestFakeLLM alloc] init];
    llm.responseText = [NSString stringWithFormat:@"{\"title_primary\":\"散歩日誌\",\"title_alts\":[],\"artist_primary\":\"Harbor Incidents\",\"artist_alts\":[],\"language\":\"%@\",\"confidence\":0.9}", language];
    [[YTMUTranslator sharedTranslator] setValue:@{@"fake": llm} forKey:@"providers"];
    [[YTMULyricsTitleNormalizer sharedNormalizer] clearCache];
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES, @"lyricsTranslationEnabled": @NO,
                          @"lyricsRomanization": @NO, @"lyricsPreferredSource": @"auto", @"lyricsShowInexact": @YES,
                          @"translationProvider": @"fake", @"translationDebugLogs": @NO});
    [YTMUInnerTubeDescriptionFetcher sharedFetcher].musicEndpointBaseURL = server.baseURL;
    YTMULyricsManager *m = [YTMULyricsManager sharedManager];
    [m clearCurrent]; [[YTMULyricsCache sharedCache] clearAll];
    [m setValue:@[provider] forKey:@"providers"];
    return m;
}

static YTMUTestHTTPServer *LocalizedNamesServer(void) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        NSString *body = [[NSString alloc] initWithData:request.body ?: [NSData data] encoding:NSUTF8StringEncoding] ?: @"";
        BOOL japanese = [body containsString:@"\"hl\":\"ja\""];
        NSString *json = japanese ? @"{\"videoDetails\":{\"title\":\"散歩日誌\",\"author\":\"港町事変\"}}"
                                  : @"{\"videoDetails\":{\"title\":\"Walking Journal\",\"author\":\"Harbor Incidents\"}}";
        return [json dataUsingEncoding:NSUTF8StringEncoding];
    };
    return server;
}

YTMU_TEST(Matching_localizedNames_findTheKanjiArtist) {
    YTMUTestHTTPServer *server = LocalizedNamesServer();
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE12"];
    ne.result = YTMUTestSyncedResult(@"MatchNE12", @"散歩日誌", @"港町事変", 20);
    YTMULyricsManager *m = LocalizedManager(ne, @"ja", server);
    [m refreshWithInfo:YTMUTestInfo(@"m-localized", @"Walking Journal", @"Harbor Incidents")];
    YTMU_ASSERT(YTMUTestWaitUntil(8, ^BOOL{ return [m.currentResult.sourceName isEqualToString:@"MatchNE12"]; }),
                "港町事変's 散歩日誌 was not found by the Japanese names (shown %@)", m.currentResult.sourceName);
    BOOL askedJapanese = NO;
    for (YTMUTestHTTPRequest *request in server.requests) {
        NSString *body = [[NSString alloc] initWithData:request.body ?: [NSData data] encoding:NSUTF8StringEncoding];
        if ([request.path hasPrefix:@"/youtubei/v1/player"] && [body containsString:@"WEB_REMIX"] && [body containsString:@"\"hl\":\"ja\""]) askedJapanese = YES;
    }
    YTMU_ASSERT(askedJapanese, "YouTube Music was not asked for the Japanese names");
    [YTMUInnerTubeDescriptionFetcher sharedFetcher].musicEndpointBaseURL = nil;
    [server stop];
}

// An English song is never searched again by localized names.
YTMU_TEST(Matching_localizedNames_notAskedForEnglishSongs) {
    YTMUTestHTTPServer *server = LocalizedNamesServer();
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE13"];
    ne.result = YTMUTestSyncedResult(@"MatchNE13", @"散歩日誌", @"港町事変", 20);
    YTMULyricsManager *m = LocalizedManager(ne, @"en", server);
    [m refreshWithInfo:YTMUTestInfo(@"m-localized-en", @"Walking Journal", @"Harbor Incidents")];
    YTMUTestWaitUntil(4, ^BOOL{ return NO; });
    YTMU_ASSERT(![m.currentResult.sourceName isEqualToString:@"MatchNE13"], "an English song took the other artist's lyrics");
    for (YTMUTestHTTPRequest *request in server.requests) YTMU_ASSERT(![request.path hasPrefix:@"/youtubei/v1/player"], "asked for localized names");
    [YTMUInnerTubeDescriptionFetcher sharedFetcher].musicEndpointBaseURL = nil;
    [server stop];
}

// Nubeo's "Dusk" is not "Dusk on us", which only contains its title, though
// Nubeo sings on it. Run-on words naming a version ("Spiral remake") or an
// artist set off by a separator ("Pixelbrook - Hana") leave it the song.
YTMU_TEST(Matching_titleRunOn_isAnotherSong) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE20"];
    YTMULyricsResult *dawn = YTMUTestSyncedResult(@"MatchNE20", @"Dusk on us (feat. K!T, Nubeo & Opal)", @"Town Line Net", 20);
    dawn.artists = @[@"Town Line Net", @"K!T", @"Nubeo", @"OPAL"];
    ne.result = dawn;
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMU_ASSERT(ShownAfterRefresh(m, YTMUTestInfo(@"m-runon", @"Dusk", @"Nubeo")) == nil, "\"Dusk on us\" was taken for \"Dusk\"");

    YTMUTestFakeLyricsProvider *remake = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE21"];
    remake.result = YTMUTestSyncedResult(@"MatchNE21", @"Spiral remake", @"RIRU", 20);
    m = MatchingManager(@[remake]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-runon-version", @"spiral", @"RIRU")).sourceName, @"MatchNE21");

    YTMUTestFakeLyricsProvider *prefixed = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE22"];
    prefixed.result = YTMUTestSyncedResult(@"MatchNE22", @"Pixelbrook - Hana ft. Hatsune Miku", @"Pixelbrook", 20);
    m = MatchingManager(@[prefixed]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-runon-credit", @"Hana", @"Pixelbrook")).sourceName, @"MatchNE22");
}

// Words in front of the searched title make another song as well: Genius's
// "Silent Tower and Pale Gray Rain Pt. 1" was taken for velisa's "Gray rain".
YTMU_TEST(Matching_titleWithWordsInFront_isAnotherSong) {
    YTMUTestFakeLyricsProvider *genius = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchGenius24"];
    genius.result = YTMUTestPlainResult(@"MatchGenius24", @"Silent Tower and Pale Gray Rain Pt. 1", @"velisa", 7);
    YTMULyricsManager *m = MatchingManager(@[genius]);
    YTMU_ASSERT(ShownAfterRefresh(m, YTMUTestInfo(@"m-runon-front", @"Gray rain", @"velisa")) == nil,
                "\"Silent Tower and Pale Gray Rain Pt. 1\" was taken for \"Gray rain\"");

    YTMUTestFakeLyricsProvider *same = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchGenius25"];
    same.result = YTMUTestPlainResult(@"MatchGenius25", @"Gray Rain", @"velisa", 7);
    m = MatchingManager(@[same]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-runon-front-same", @"Gray rain", @"velisa")).sourceName, @"MatchGenius25");
}

// A remix has the song's words to other timings. In a re-pass NetEase's
// "Hana (Pelto & Riri Remix)" scored 1.00 and replaced LRCLIB's "Hana",
// which scored 0.85; asked for by name, the remix is the song.
YTMU_TEST(Matching_score_unaskedVersionRanksBelowTheSong) {
    YTMULyricsManager *m = MatchingManager(@[]);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"m-score-version", @"Hana", @"Pixelbrook");
    YTMULyricsResult *song = YTMUTestSyncedResult(@"S1", @"Hana", @"Pixelbrook", 20);
    YTMULyricsResult *remix = YTMUTestSyncedResult(@"S2", @"Hana (Pelto & Riri Remix)", @"Pelto", 20);
    remix.artists = @[@"Pelto", @"Pixelbrook"];
    double songScore = [m qualityScoreForResult:song forInfo:info];
    double remixScore = [m qualityScoreForResult:remix forInfo:info];
    YTMU_ASSERT(remixScore < 0.85, "the remix scored %.2f", remixScore);
    YTMU_ASSERT(remixScore < songScore, "the remix scored %.2f against the song's %.2f", remixScore, songScore);

    YTMULyricsSearchInfo *asked = YTMUTestInfo(@"m-score-version-asked", @"Hana (Pelto & Riri Remix)", @"Pixelbrook");
    YTMU_ASSERT([m qualityScoreForResult:remix forInfo:asked] > 0.99, "the remix asked for by name scored %.2f",
                [m qualityScoreForResult:remix forInfo:asked]);

    // The first pass does not stop at another version: a later source's
    // song is taken, and the version only when it is all there is.
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE26"];
    ne.result = YTMUTestSyncedResult(@"MatchNE26", @"Tightrope (VELTO Remix)", @"Hollis Marrow", 20);
    YTMUTestFakeLyricsProvider *lr = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchLR26"];
    lr.result = YTMUTestSyncedResult(@"MatchLR26", @"Tightrope", @"Hollis Marrow", 20);
    m = MatchingManager(@[ne, lr]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-version-pass", @"Tightrope", @"Hollis Marrow")).sourceName, @"MatchLR26");
    m = MatchingManager(@[ne]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, YTMUTestInfo(@"m-version-only", @"Tightrope", @"Hollis Marrow")).sourceName, @"MatchNE26");

    // A word of the title itself names no version.
    YTMULyricsResult *live = YTMUTestSyncedResult(@"S3", @"Live Tomorrow", @"Mirage Club", 20);
    YTMU_ASSERT([m qualityScoreForResult:live forInfo:YTMUTestInfo(@"m-score-title-word", @"Live Tomorrow", @"Mirage Club")] > 0.99,
                "\"Live Tomorrow\" was scored as another version");
}

// Lyrics timed for another version: LRCLIB's studio "線描の詩" (307 s) for the
// 369 s "Live Version" would light its lines at the wrong moments, so they are
// shown unsynced, and a later source timed for the video itself wins.
YTMU_TEST(Matching_lyricsTimedForAnotherVersion_areShownUnsynced) {
    YTMUTestFakeLyricsProvider *lr = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchLR27"];
    lr.result = YTMUTestSyncedResult(@"MatchLR27", @"線描の詩", @"Mr. BLUE PLUM", 6);
    NSMutableArray<YTMULyricLine *> *lines = [lr.result.lines mutableCopy];
    [lines insertObject:[YTMULyricLine lineWithTime:@"" timeInMs:500 durationMs:500 text:@" "] atIndex:1];
    lr.result.lines = lines;
    lr.result.romanizedLineTexts = @[@"r1", @"", @"r2", @"r3", @"r4", @"r5", @"r6"];
    lr.result.duration = 307;
    // The app's second refresh: the video's own title, and YouTube Music's
    // first one kept as the alternative.
    YTMULyricsSearchInfo *live = YTMUTestInfo(@"m-timing-live", @"Mr. BLUE PLUM「線描の詩」Official Live Lyric Video", @"Mr. BLUE PLUM");
    live.alternativeTitle = @"Senbyouno Uta (Live Version)";
    live.duration = 369;
    YTMULyricsManager *m = MatchingManager(@[lr]);
    YTMULyricsResult *shown = ShownAfterRefresh(m, live);
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchLR27");
    YTMU_ASSERT(!shown.isSynced, "lyrics timed 62 s off were shown synced");
    YTMU_ASSERT((shown.lineTexts.count == 6), "the unsynced lyrics have %lu lines", (unsigned long)shown.lineTexts.count);
    YTMU_ASSERT_EQ_STR(shown.lineTexts.firstObject, @"MatchLR27 line 1");
    YTMU_ASSERT_EQ_STR([shown.romanizedLineTexts componentsJoinedByString:@","], @"r1,r2,r3,r4,r5,r6");

    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE27"];
    ne.result = YTMUTestSyncedResult(@"MatchNE27", @"線描の詩 (Live)", @"Mr. BLUE PLUM", 20);
    ne.result.duration = 368;
    m = MatchingManager(@[lr, ne]);
    shown = ShownAfterRefresh(m, live);
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchNE27");
    YTMU_ASSERT(shown.isSynced, "the live take's own synced lyrics were not shown synced");

    // The studio song: the same lyrics fit.
    YTMULyricsSearchInfo *studio = YTMUTestInfo(@"m-timing-studio", @"線描の詩", @"Mr. BLUE PLUM");
    studio.duration = 309;
    m = MatchingManager(@[lr]);
    YTMU_ASSERT(ShownAfterRefresh(m, studio).isSynced, "the studio song's own lyrics were shown unsynced");
    // A music video longer than the song names no version: its extra time
    // may be after the singing, so the lyrics stay synced.
    studio.videoId = @"m-timing-mv";
    studio.duration = 340;
    m = MatchingManager(@[lr]);
    YTMU_ASSERT(ShownAfterRefresh(m, studio).isSynced, "a music video's lyrics were shown unsynced");

    // The other way round: a tour recording for the studio song, 13 s apart.
    YTMUTestFakeLyricsProvider *tour = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE27b"];
    tour.result = YTMUTestSyncedResult(@"MatchNE27b", @"MONOLITH (Tour 2023 “if i were a cloud,”)", @"Kumobungaku", 20);
    tour.result.duration = 337;
    YTMULyricsSearchInfo *monolithInfo = YTMUTestInfo(@"m-timing-tour", @"MONOLITH", @"Kumobungaku");
    monolithInfo.duration = 324;
    m = MatchingManager(@[tour]);
    shown = ShownAfterRefresh(m, monolithInfo);
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchNE27b");
    YTMU_ASSERT(!shown.isSynced, "a tour recording's timings were shown for the studio song");
}

// The AI calls 霜焼のミト "ミト". Its re-pass finds 霜焼のミト's song, the
// artist the player itself names; "ミト" alone is not alike enough to
// "霜焼のミト", and the player's own names used to be left out of the check.
YTMU_TEST(Matching_repass_keepsThePlayersArtist) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE19"];
    ne.result = YTMUTestSyncedResult(@"MatchNE19", @"灯り、揺れる鼓動 (feat. ナースロボ＿タイプT)", @"霜焼のミト", 20);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"m-repass-player", @"灯り、揺れる鼓動 ver.ミト", @"霜焼のミト");
    YTMULyricsManager *m = MatchingManager(@[ne]);
    YTMU_ASSERT(ShownAfterRefresh(m, info) == nil, "the raw title already matched, so this test proves nothing");

    YTMUTestFakeLLM *llm = [[YTMUTestFakeLLM alloc] init];
    llm.responseText = @"{\"title_primary\":\"灯り、揺れる鼓動\",\"title_alts\":[],\"artist_primary\":\"エト\",\"artist_alts\":[],\"language\":\"ja\",\"confidence\":0.6}";
    [[YTMUTranslator sharedTranslator] setValue:@{@"fake": llm} forKey:@"providers"];
    [[YTMULyricsTitleNormalizer sharedNormalizer] clearCache];
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES, @"lyricsTranslationEnabled": @NO,
                          @"lyricsRomanization": @NO, @"lyricsPreferredSource": @"auto", @"lyricsShowInexact": @YES,
                          @"translationProvider": @"fake", @"translationDebugLogs": @NO});
    [m clearCurrent]; [[YTMULyricsCache sharedCache] clearAll];
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(8, ^BOOL{ return [m.currentResult.sourceName isEqualToString:@"MatchNE19"]; }),
                "霜焼のミト's song was turned away for the AI's \"エト\" (shown %@)", m.currentResult.sourceName);
    YTMU_ASSERT_EQ_STR(ne.lastInfo.title, @"灯り、揺れる鼓動");
}

// The second refresh carries the video's own title ("ステラ / 初音ミク -
// Velin:K"), which only the description's plain lyrics match. The AI's "ステラ"
// finds NetEase's synced "ステラ (feat. 初音ミク)", and the score must count it
// as the same title: by edit distance alone it is 0.25 away, and the plain
// lyrics used to stay.
YTMU_TEST(Matching_repass_syncedShortTitleBeatsPlainDescription) {
    YTMUTestFakeLyricsProvider *ne = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchNE23"];
    ne.result = YTMUTestSyncedResult(@"MatchNE23", @"ステラ (feat. 初音ミク)", @"Velin:K", 20);
    YTMUTestFakeLyricsProvider *desc = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchDesc23"];
    desc.result = YTMUTestPlainResult(@"MatchDesc23", @"ステラ / 初音ミク - Velin:K", @"Velin:K", 20);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"m-repass-score", @"ステラ / 初音ミク - Velin:K", @"Velin:K");
    YTMULyricsManager *m = MatchingManager(@[ne, desc]);
    YTMU_ASSERT_EQ_STR(ShownAfterRefresh(m, info).sourceName, @"MatchDesc23");

    YTMUTestFakeLLM *llm = [[YTMUTestFakeLLM alloc] init];
    llm.responseText = @"{\"title_primary\":\"ステラ\",\"title_alts\":[\"Luna\"],\"artist_primary\":\"Velin:K\",\"artist_alts\":[],\"language\":\"ja\",\"confidence\":0.95}";
    [[YTMUTranslator sharedTranslator] setValue:@{@"fake": llm} forKey:@"providers"];
    [[YTMULyricsTitleNormalizer sharedNormalizer] clearCache];
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES, @"lyricsTranslationEnabled": @NO,
                          @"lyricsRomanization": @NO, @"lyricsPreferredSource": @"auto", @"lyricsShowInexact": @YES,
                          @"translationProvider": @"fake", @"translationDebugLogs": @NO});
    [m clearCurrent]; [[YTMULyricsCache sharedCache] clearAll];
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(8, ^BOOL{ return [m.currentResult.sourceName isEqualToString:@"MatchNE23"]; }),
                "the plain description lyrics stayed over NetEase's synced ones (shown %@)", m.currentResult.sourceName);
    YTMU_ASSERT(m.currentResult.isSynced, "not synced");
}

// "short" names a version only as a word of its own ("Short ver.", "TV size
// short", #shorts), never as in "Short Film": the video "Lantern (Official
// Video) (Short Film with Studio Nimbus & Streamline)" is the song itself.
YTMU_TEST(Matching_versionWords_shortFilmIsNotAVersion) {
    NSString *film = @"Hollis Marrow & Kesset - Lantern (Official Video) (Short Film with Studio Nimbus & Streamline)";
    YTMU_ASSERT(!YTMULyricsTitleMentionsVersion(film), "\"Short Film\" read as a version");
    YTMU_ASSERT(!YTMULyricsTitleMentionsVersion(@"Shortbread Morning"), "\"Shortbread\" read as a version");
    YTMU_ASSERT(YTMULyricsTitleNamesVersion(@"Lantern (Short ver.)"), "\"Short ver.\" not read as a version");
    YTMU_ASSERT(YTMULyricsTitleNamesVersion(@"Lantern (TV Size Short)"), "\"TV Size Short\" not read as a version");
    YTMU_ASSERT(YTMULyricsTitleMentionsVersion(@"Lantern #shorts"), "#shorts not read as a version");
    YTMU_ASSERT(YTMULyricsTitleIsUnaskedVersion(@"Lantern (Live)", (@[film, @"Lantern"])), "the live take was not another version");
}

// The video's title carries the artists and "(Short Film …)", so the raw
// pass's right song (LRCLIB's "Lantern") scored low against it; the AI's
// re-pass then took Musixmatch's "Lantern (Live)" at 1.00 and replaced it.
YTMU_TEST(Matching_repass_liveTakeDoesNotReplaceTheSong) {
    YTMUTestFakeLyricsProvider *mx = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchMX30"];
    YTMUTestFakeLyricsProvider *lr = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchLR30"];
    lr.result = YTMUTestSyncedResult(@"MatchLR30", @"Lantern", @"Hollis Marrow", 22);
    lr.result.artists = @[@"Hollis Marrow", @"Kesset"];
    lr.result.inexact = YES;   // LRCLIB found it by search, which is what sends the AI looking
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"m-repass-live",
        @"Hollis Marrow & Kesset - Lantern (Official Video) (Short Film with Studio Nimbus & Streamline)", @"Hollis Marrow & Kesset");
    YTMULyricsManager *m = MatchingManager(@[mx, lr]);

    YTMUTestFakeLLM *llm = [[YTMUTestFakeLLM alloc] init];
    llm.responseText = @"{\"title_primary\":\"Lantern\",\"title_alts\":[],\"artist_primary\":\"Hollis Marrow\",\"artist_alts\":[\"Kesset\"],\"language\":\"en\",\"confidence\":0.95}";
    [[YTMUTranslator sharedTranslator] setValue:@{@"fake": llm} forKey:@"providers"];
    [[YTMULyricsTitleNormalizer sharedNormalizer] clearCache];
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES, @"lyricsTranslationEnabled": @NO,
                          @"lyricsRomanization": @NO, @"lyricsPreferredSource": @"auto", @"lyricsShowInexact": @YES,
                          @"translationProvider": @"fake", @"translationDebugLogs": @NO});
    [m clearCurrent]; [[YTMULyricsCache sharedCache] clearAll];
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return [m.currentResult.sourceName isEqualToString:@"MatchLR30"]; }),
                "the raw pass did not show LRCLIB's \"Lantern\" (shown %@)", m.currentResult.sourceName);
    // Musixmatch knows only the live take, and only under the AI's names.
    mx.result = YTMUTestSyncedResult(@"MatchMX30", @"Lantern (Live)", @"Hollis Marrow", 22);
    YTMU_ASSERT(YTMUTestWaitUntil(8, ^BOOL{ return mx.searchCount > 0 && [mx.lastInfo.title isEqualToString:@"Lantern"]; }),
                "the re-pass never asked with the AI's title (asked %@)", mx.lastInfo.title);
    YTMUTestWaitUntil(1.5, ^BOOL{ return NO; });   // let the re-pass decide
    YTMU_ASSERT_EQ_STR(m.currentResult.title, @"Lantern");
}

// Musixmatch's "線描の詩" is the 307 s studio track; the video is the 369 s
// "Live Version". Its lines would light up a minute early, so they are shown
// unsynced, as LRCLIB's same lyrics already were.
YTMU_TEST(Matching_studioTimedLyrics_forALiveVideo_areShownUnsynced) {
    YTMUTestFakeLyricsProvider *mx = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"MatchMX31"];
    mx.result = YTMUTestSyncedResult(@"MatchMX31", @"線描の詩", @"Mr. BLUE PLUM", 30);
    mx.result.duration = 307;
    // The app's second refresh: the video's own title, the player's kept.
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"m-live-studio", @"Mr. BLUE PLUM「線描の詩」Official Live Lyric Video", @"Mr. BLUE PLUM");
    info.alternativeTitle = @"Senbyouno Uta (Live Version)";
    info.duration = 369;
    YTMULyricsResult *shown = ShownAfterRefresh(MatchingManager(@[mx]), info);
    YTMU_ASSERT_EQ_STR(shown.sourceName, @"MatchMX31");
    YTMU_ASSERT(!shown.isSynced, "studio-timed lyrics were shown synced on the live video");
}
