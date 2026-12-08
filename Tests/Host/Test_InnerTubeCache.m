// InnerTube metadata cache: round trip, TTL, and stale schema — no network.
#import "YTMUTestKit.h"
#import "Lyrics/YTMUInnerTubeDescriptionFetcher.h"
#import "Utils/YTMUPlistStore.h"

@interface YTMUInnerTubeDescriptionFetcher (YTMUTesting)
- (void)writeCacheMetadata:(YTMUInnerTubeMetadata *)meta forVideoId:(NSString *)videoId;
@property (nonatomic, strong, readonly) YTMUPlistStore *store;
- (YTMUInnerTubeMetadata *)metadataFromResponse:(NSDictionary *)json;
@end

// YouTube's bot check is a player response served with HTTP 200: no
// videoDetails, playabilityStatus LOGIN_REQUIRED. It is not a video without a
// description (which would be cached as one); a video's own answer still is,
// even when its description is empty.
YTMU_TEST(InnerTube_botCheck_isNotAnEmptyDescription) {
    YTMUInnerTubeDescriptionFetcher *f = [YTMUInnerTubeDescriptionFetcher sharedFetcher];
    NSDictionary *botCheck = @{@"responseContext": @{}, @"trackingParams": @"x",
                               @"playabilityStatus": @{@"status": @"LOGIN_REQUIRED", @"reason": @"Sign in to confirm you\u2019re not a bot"}};
    YTMU_ASSERT([f metadataFromResponse:botCheck] == nil, "a bot check must not read as an empty description");
    NSDictionary *empty = @{@"responseContext": @{}, @"playabilityStatus": @{@"status": @"OK"},
                            @"videoDetails": @{@"title": @"A Song", @"shortDescription": @""}};
    YTMUInnerTubeMetadata *meta = [f metadataFromResponse:empty];
    YTMU_ASSERT(meta && meta.videoDescription.length == 0, "a real empty description is still an answer");
    YTMU_ASSERT_EQ_STR(meta.canonicalTitle, @"A Song");
}

YTMU_TEST(InnerTubeCache_roundTrip_ttl_schema) {
    YTMUInnerTubeDescriptionFetcher *f = [YTMUInnerTubeDescriptionFetcher sharedFetcher];
    YTMUInnerTubeMetadata *meta = [[YTMUInnerTubeMetadata alloc] init];
    meta.videoDescription = @"desc text"; meta.canonicalTitle = @"Canonical Title";
    [f writeCacheMetadata:meta forVideoId:@"it-1"];
    YTMU_ASSERT(YTMUTestWaitUntil(3, ^BOOL{ return [f cachedMetadataForVideoId:@"it-1"] != nil; }), "write never landed");
    YTMUInnerTubeMetadata *back = [f cachedMetadataForVideoId:@"it-1"];
    YTMU_ASSERT_EQ_STR(back.videoDescription, @"desc text");
    YTMU_ASSERT_EQ_STR(back.canonicalTitle, @"Canonical Title");
    YTMU_ASSERT([f cachedMetadataForVideoId:@""] == nil, "empty id reads nil");

    // Expired entry (ts 31 days ago) reads as missing.
    NSString *path = [f.store pathForKey:@"it-1"];
    NSMutableDictionary *plist = [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy];
    plist[@"ts"] = @([[NSDate date] timeIntervalSince1970] - 31 * 24 * 3600);
    [plist writeToFile:path atomically:YES];
    YTMU_ASSERT([f cachedMetadataForVideoId:@"it-1"] == nil, "expired entry must not be served");

    // Wrong schema reads as missing.
    plist[@"ts"] = @([[NSDate date] timeIntervalSince1970]);
    plist[@"v"] = @2;
    [plist writeToFile:path atomically:YES];
    YTMU_ASSERT([f cachedMetadataForVideoId:@"it-1"] == nil, "old schema must not be served");
}
