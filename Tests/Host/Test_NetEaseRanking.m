// Characterisation of NetEase candidate ranking and keyword generation on a
// fixed fixture. Pure functions of their inputs — no network.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "Lyrics/Providers/YTMUNetEaseProvider.h"

@interface YTMUNetEaseProvider (YTMUTesting)
- (NSArray<NSDictionary *> *)candidateSongsFromSongs:(NSArray<NSDictionary *> *)songs info:(YTMULyricsSearchInfo *)info;
- (NSArray<NSString *> *)keywordsForInfo:(YTMULyricsSearchInfo *)info;
@end

static NSDictionary *Song(NSInteger sid, NSString *name, NSArray<NSString *> *artists, NSTimeInterval seconds) {
    NSMutableArray *ar = [NSMutableArray array];
    for (NSString *a in artists) [ar addObject:@{@"name": a}];
    return @{@"id": @(sid), @"name": name, @"artists": ar, @"duration": @(seconds * 1000)};
}

static YTMULyricsSearchInfo *FixtureInfo(void) {
    YTMULyricsSearchInfo *info = [[YTMULyricsSearchInfo alloc] init];
    info.videoId = @"ne-fixture";
    info.title = @"Keoru - ナミ (feat. IA) [Official Music Video]";
    info.alternativeTitle = @"ナミ - Dorminal";
    info.artist = @"Keoru";
    info.album = @"";
    info.duration = 197;
    info.tags = @[];   // YT Music never ships microformat tags in practice
    return info;
}

static NSArray<NSDictionary *> *FixtureSongs(void) {
    return @[
        Song(1001, @"ナミ", @[@"Keoru", @"IA"], 197),
        Song(1002, @"ナミ (Instrumental)", @[@"Keoru"], 197),
        Song(1003, @"Dorminal", @[@"Keoru", @"IA"], 198),
        Song(1004, @"Dorminal", @[@"Some K-pop Group"], 214),
        Song(1005, @"ペーパーランプ", @[@"THE PALLET"], 197),
        Song(1006, @"ナミ", @[@"Cover Singer"], 230),
        Song(1007, @"Keoru Mega Mix", @[@"Keoru"], 1200),
        Song(1008, @"ナミ", @[@"Keoru", @"IA"], 197),   // duplicate id-different twin of 1001
    ];
}

static NSString *Describe(NSArray<NSDictionary *> *matches) {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSDictionary *m in matches) {
        [parts addObject:[NSString stringWithFormat:@"%@%@", m[@"song"][@"id"], [m[@"strict"] boolValue] ? @"*" : @""]];
    }
    return [parts componentsJoinedByString:@","];
}

YTMU_TEST(NetEase_candidateRanking_golden) {
    YTMUTestSetSettings(@{});
    YTMUNetEaseProvider *p = [[YTMUNetEaseProvider alloc] init];
    NSArray *matches = [p candidateSongsFromSongs:FixtureSongs() info:FixtureInfo()];
    // Captured before the keyword/candidate computation was shared between
    // the two passes: the real "ナミ" twins rank first as strict matches,
    // the Keoru "Dorminal" next, the wrong-artist "Dorminal" still strict
    // (title-only gate), the cover only as an inexact fallback, the
    // instrumental (its lyrics are a placeholder line), THE PALLET and the
    // 20-minute mix excluded.
    YTMU_ASSERT_EQ_STR(Describe(matches), @"1001*,1008*,1003*,1004*,1006");
    YTMU_ASSERT_EQ_STR([[p keywordsForInfo:FixtureInfo()] componentsJoinedByString:@" | "],
                       @"ナミ | ナミ Keoru | ナミ IA | ナミ - Dorminal | ナミ - Dorminal Keoru | ナミ - Dorminal IA | Dorminal | Dorminal Keoru | Dorminal IA");
}

// "Allow inexact matches" was a switch until 2026-12; a stored "off" from
// then no longer leaves the looser candidates out. Wrong songs among them
// are the manager's right-song check's to turn away.
YTMU_TEST(NetEase_candidateRanking_ignoresTheRemovedInexactSwitch) {
    YTMUTestSetSettings(@{@"lyricsShowInexact": @NO});
    YTMUNetEaseProvider *p = [[YTMUNetEaseProvider alloc] init];
    NSArray *matches = [p candidateSongsFromSongs:FixtureSongs() info:FixtureInfo()];
    YTMU_ASSERT_EQ_STR(Describe(matches), @"1001*,1008*,1003*,1004*,1006");
    YTMUTestSetSettings(@{});
}

YTMU_TEST(NetEase_candidateRanking_isIndependentOfInputOrder) {
    YTMUTestSetSettings(@{});
    YTMUNetEaseProvider *p = [[YTMUNetEaseProvider alloc] init];
    NSArray *reversed = [[FixtureSongs() reverseObjectEnumerator] allObjects];
    YTMU_ASSERT_EQ_STR(Describe([p candidateSongsFromSongs:reversed info:FixtureInfo()]),
                       Describe([p candidateSongsFromSongs:FixtureSongs() info:FixtureInfo()]));
}

// NetEase listed "Tightrope (VELTO Remix)" above three plain "Tightrope"s
// and its lyrics, sung to the remix's timings, were shown. The song itself
// goes first; the remix stays as a later candidate, and asked for by name it
// is the song.
YTMU_TEST(NetEase_candidateRanking_unaskedVersionGoesAfterTheSong) {
    YTMUTestSetSettings(@{});
    YTMUNetEaseProvider *p = [[YTMUNetEaseProvider alloc] init];
    NSArray *songs = @[
        Song(2001, @"Tightrope (VELTO Remix)", @[@"Hollis Marrow"], 214),
        Song(2002, @"Tightrope", @[@"Hollis Marrow"], 214),
    ];
    YTMULyricsSearchInfo *info = [[YTMULyricsSearchInfo alloc] init];
    info.videoId = @"ne-version";
    info.title = @"Tightrope";
    info.artist = @"Hollis Marrow";
    info.duration = 214;
    YTMU_ASSERT_EQ_STR(Describe([p candidateSongsFromSongs:songs info:info]), @"2002*,2001*");

    info.title = @"Tightrope (VELTO Remix)";
    NSArray *asked = [p candidateSongsFromSongs:songs info:info];
    YTMU_ASSERT_EQ_STR([asked.firstObject[@"song"][@"id"] description], @"2001");
}
