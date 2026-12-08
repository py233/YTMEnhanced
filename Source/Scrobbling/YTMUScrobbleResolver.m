#import "YTMUScrobbleResolver.h"
#import "YTMUScrobbleTitleCleaner.h"
#import "YTMUScrobbleManager.h"
#import "Providers/YTMUListenBrainzScrobbler.h"
#import "../Lyrics/YTMULyricsTitleNormalizer.h"
#import "../Lyrics/YTMULyricsTypes.h"
#import "../Translation/YTMUTranslator.h"
#import "../Translation/YTMUTranslationTypes.h"
#import "../Utils/YTMUSettings.h"

// Cache TTL: corrections + MBID assignments are stable on the order
// of months, but we re-query every 30 days so that backend curation
// (artist renames, MBID merges) gets picked up eventually.
static const NSTimeInterval kResolverCacheTTLSeconds = 30 * 24 * 60 * 60;

// Hard cap on cache entries. LRU eviction on insert. Sized to cover
// a typical heavy-listener's library; well below NSUserDefaults
// performance cliffs for dict size.
static const NSUInteger kResolverCacheMaxEntries = 200;

// NSUserDefaults keys (under the existing "YTMUltimate" nested dict).
static NSString *const kListenBrainzCacheKey = @"listenbrainz_metadataCache";

// Until December 2026 a Last.fm tier sat between the cleaner and the
// LLM: `track.search` over several title / artist variants, the most
// listened match winning. Last.fm now answers that method (and every
// other non-scrobbling one) with error 33 unless the key's owner pays
// for Pro, so the tier is gone and its cache is deleted at launch.
static NSString *const kRetiredLastFMCacheKey = @"lastfm_correctionCache";

@interface YTMUScrobbleResolver ()
// In-memory mirror of the ListenBrainz cache. Loaded once at init.
// Each value is a dict shaped like:
//   { @"ts": @(unix), @"track": ..., @"artist": ..., ... }
// "no match" entries carry an empty recordingMBID so a subsequent
// query knows to skip the network call but still pass through Tier 1.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *listenbrainzCache;

// Per-listen guard so back-to-back calls (e.g. broadcaster ticks
// glitching) don't fire duplicate network requests for the same
// signature. Keys are signatures; values are NSNumber boxed BOOL.
@property (nonatomic, strong) NSMutableSet<NSString *> *inflightSignatures;

// Same shape as above but separately for LLM, which is much more
// expensive than corrections so we want a stricter dedupe.
@property (nonatomic, strong) NSMutableSet<NSString *> *inflightLLMVideoIds;
@end

@implementation YTMUScrobbleResolver

+ (instancetype)sharedResolver {
    static YTMUScrobbleResolver *resolver;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        resolver = [[self alloc] init];
    });
    return resolver;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        if (YTMUSettingsObject(kRetiredLastFMCacheKey)) YTMUScrobbleSetDefaults(kRetiredLastFMCacheKey, nil);
        _listenbrainzCache = [self loadCacheForKey:kListenBrainzCacheKey];
        _inflightSignatures = [NSMutableSet set];
        _inflightLLMVideoIds = [NSMutableSet set];
    }
    return self;
}

#pragma mark - Tier 1 (sync)

- (void)applyTier1ToListen:(YTMUListen *)listen {
    if (!listen || ![listen hasMinimumMetadata]) return;
    YTMUScrobbleCleanedMeta *meta = [YTMUScrobbleTitleCleaner cleanTrack:listen.trackName
                                                                 artist:listen.artist
                                                                  album:listen.albumName];
    listen.cleanedTrack = meta.track;
    listen.cleanedArtist = meta.artist;
    listen.cleanedAlbum = meta.album.length ? meta.album : nil;
    BOOL changed = ![meta.track isEqualToString:listen.trackName] || ![meta.artist isEqualToString:listen.artist];
    YTMUScrobbleLog(@"[resolver] tier1%@ track=\"%@\"%@ artist=\"%@\"%@ videoId=%@",
                    changed ? @" CLEANED" : @" passthrough",
                    listen.trackName,
                    changed && ![meta.track isEqualToString:listen.trackName]
                        ? [NSString stringWithFormat:@" → \"%@\"", meta.track] : @"",
                    listen.artist,
                    changed && ![meta.artist isEqualToString:listen.artist]
                        ? [NSString stringWithFormat:@" → \"%@\"", meta.artist] : @"",
                    listen.videoId ?: @"(none)");
}

#pragma mark - Tier 2 + Tier 3 (async)

- (void)resolveAsyncForListen:(YTMUListen *)listen {
    if (!listen || ![listen hasMinimumMetadata]) return;
    NSString *signature = [self signatureForListen:listen];
    @synchronized (self.inflightSignatures) {
        if ([self.inflightSignatures containsObject:signature]) {
            YTMUScrobbleLog(@"[resolver] already inflight, skip signature=%@", signature);
            return;
        }
        [self.inflightSignatures addObject:signature];
    }

    // A cached "no match" is a valid result — honoured without
    // asking again.
    NSDictionary *cachedLB = [self readCache:self.listenbrainzCache key:signature];
    __weak typeof(self) weakSelf = self;
    void (^finish)(void) = ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        @synchronized (strongSelf.inflightSignatures) {
            [strongSelf.inflightSignatures removeObject:signature];
        }
        // Tier 3 fires only when ListenBrainz found no recording. The
        // check reads the listen's mutated state, so it covers both a
        // fresh answer and a cache hit applied earlier in this call.
        BOOL lbMissed = listen.recordingMBID == nil;
        YTMUScrobbleLog(@"[resolver] tier2 summary sig=%@ lb=%@ → tier3=%@",
                        signature,
                        lbMissed ? @"miss" : [NSString stringWithFormat:@"mbid=%@", listen.recordingMBID],
                        lbMissed ? @"will run" : @"skip");
        if (lbMissed) [strongSelf maybeRunLLMNormalizeForListen:listen];
    };
    if (cachedLB) {
        [self applyLBResult:cachedLB toListen:listen fromCache:YES];
        dispatch_async(dispatch_get_main_queue(), finish);
        return;
    }
    [self fetchLBMetadataForListen:listen completion:^{
        dispatch_async(dispatch_get_main_queue(), finish);
    }];
}

#pragma mark - ListenBrainz (Tier 2)

- (void)fetchLBMetadataForListen:(YTMUListen *)listen
                      completion:(void (^)(void))completion {
    YTMUListenBrainzScrobbler *lb = [YTMUScrobbleManager sharedManager].listenbrainz;
    // LB's metadata lookup endpoint rejects unauthenticated requests
    // with HTTP 401 even though some docs imply auth is optional —
    // gate on isConfigured so we don't spam the API with calls that
    // will only ever fail. Users without an LB token still get the
    // LLM tier; LB enrichment just needs the user to paste a token
    // in settings.
    if (![lb isConfigured]) {
        completion();
        return;
    }
    NSString *signature = [self signatureForListen:listen];
    NSString *track = listen.cleanedTrack.length ? listen.cleanedTrack : listen.trackName;
    NSString *artist = listen.cleanedArtist.length ? listen.cleanedArtist : listen.artist;
    NSString *album = listen.cleanedAlbum.length ? listen.cleanedAlbum : listen.albumName;
    [lb fetchMetadataLookupForTrack:track
                             artist:artist
                              album:album
                         completion:^(YTMUListenBrainzMatch *match, NSError *error) {
        if (error) {
            YTMUScrobbleLog(@"[resolver] lb lookup error sig=%@ err=%@", signature, error.localizedDescription);
            completion();
            return;
        }
        NSDictionary *entry;
        if (match) {
            NSMutableDictionary *mutable = [NSMutableDictionary dictionary];
            mutable[@"ts"] = @([[NSDate date] timeIntervalSince1970]);
            mutable[@"track"] = match.track.length ? match.track : @"";
            mutable[@"artist"] = match.artist.length ? match.artist : @"";
            mutable[@"release"] = match.releaseName.length ? match.releaseName : @"";
            mutable[@"recordingMBID"] = match.recordingMBID ?: @"";
            mutable[@"artistMBIDs"] = match.artistMBIDs ?: @[];
            mutable[@"releaseMBID"] = match.releaseMBID ?: @"";
            entry = mutable;
            YTMUScrobbleLog(@"[resolver] lb lookup sig=%@ → mbid=%@", signature, match.recordingMBID);
        } else {
            entry = @{
                @"ts": @([[NSDate date] timeIntervalSince1970]),
                @"recordingMBID": @"",
            };
            YTMUScrobbleLog(@"[resolver] lb lookup sig=%@ → no match", signature);
        }
        [self writeCache:self.listenbrainzCache forKey:signature entry:entry persistTo:kListenBrainzCacheKey];
        [self applyLBResult:entry toListen:listen fromCache:NO];
        completion();
    }];
}

- (void)applyLBResult:(NSDictionary *)entry toListen:(YTMUListen *)listen fromCache:(BOOL)fromCache {
    if (![entry isKindOfClass:[NSDictionary class]]) return;
    id mbid = entry[@"recordingMBID"];
    if (![mbid isKindOfClass:[NSString class]] || [(NSString *)mbid length] == 0) {
        if (fromCache) YTMUScrobbleLog(@"[resolver] lb cache hit (no match) track=\"%@\"", listen.trackName);
        return;
    }
    listen.recordingMBID = mbid;
    id artistMBIDs = entry[@"artistMBIDs"];
    if ([artistMBIDs isKindOfClass:[NSArray class]] && [(NSArray *)artistMBIDs count]) {
        listen.artistMBIDs = artistMBIDs;
    }
    id releaseMBID = entry[@"releaseMBID"];
    if ([releaseMBID isKindOfClass:[NSString class]] && [(NSString *)releaseMBID length]) {
        listen.releaseMBID = releaseMBID;
    }
    // LB's canonical names fill whatever is still empty (LB tends to
    // use original-language titles).
    id track = entry[@"track"];
    id artist = entry[@"artist"];
    if ([track isKindOfClass:[NSString class]] && [(NSString *)track length]
        && !listen.correctedTrack.length) {
        listen.correctedTrack = track;
    }
    if ([artist isKindOfClass:[NSString class]] && [(NSString *)artist length]
        && !listen.correctedArtist.length) {
        listen.correctedArtist = artist;
    }
    if (fromCache) YTMUScrobbleLog(@"[resolver] lb cache hit mbid=%@", mbid);
}

#pragma mark - LLM normalize (Tier 3)

- (void)maybeRunLLMNormalizeForListen:(YTMUListen *)listen {
    NSString *videoId = listen.videoId.length ? listen.videoId : nil;
    if (!videoId) {
        // No videoId = no stable cache key for the LLM normalizer.
        // Skip — the normalizer's blacklist + per-videoId cache rely
        // on a real id; making one up would defeat both.
        return;
    }
    id<YTMULLMCompletionProvider> llm = [[YTMUTranslator sharedTranslator] lyricsLookupLLMProvider];
    if (!llm) {
        YTMUScrobbleLog(@"[resolver] tier3 skipped: no LLM provider configured");
        return;
    }
    YTMULyricsTitleNormalizer *normalizer = [YTMULyricsTitleNormalizer sharedNormalizer];

    @synchronized (self.inflightLLMVideoIds) {
        if ([self.inflightLLMVideoIds containsObject:videoId]) return;
        [self.inflightLLMVideoIds addObject:videoId];
    }

    // Build a search-info struct shaped like the lyrics path passes
    // in. We don't have a YT description handy in the scrobble path,
    // but title/artist/album are usually enough for the LLM to do
    // its job.
    YTMULyricsSearchInfo *info = [[YTMULyricsSearchInfo alloc] init];
    info.title = listen.cleanedTrack.length ? listen.cleanedTrack : listen.trackName;
    info.artist = listen.cleanedArtist.length ? listen.cleanedArtist : listen.artist;
    info.album = listen.cleanedAlbum.length ? listen.cleanedAlbum : listen.albumName;
    info.videoId = videoId;

    YTMULyricsTitleNormalization *cached = [normalizer cachedNormalizationForInfo:info requireRawMetadataMatch:NO model:YTMULLMModelIdentity(llm)];
    if (cached) {
        [self applyLLMNormalization:cached toListen:listen fromCache:YES];
        @synchronized (self.inflightLLMVideoIds) {
            [self.inflightLLMVideoIds removeObject:videoId];
        }
        return;
    }

    YTMUScrobbleLog(@"[resolver] tier3 llm normalize triggered videoId=%@", videoId);
    __weak typeof(self) weakSelf = self;
    NSString *providerName = NSStringFromClass([(id)llm class]);
    [normalizer normalizeForInfo:info
                        provider:llm
                    providerName:providerName
                      completion:^(YTMULyricsTitleNormalization *result, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        @synchronized (strongSelf.inflightLLMVideoIds) {
            [strongSelf.inflightLLMVideoIds removeObject:videoId];
        }
        if (error || !result) {
            YTMUScrobbleLog(@"[resolver] tier3 llm normalize failed videoId=%@ err=%@",
                            videoId, error.localizedDescription);
            return;
        }
        [strongSelf applyLLMNormalization:result toListen:listen fromCache:NO];
    }];
}

- (void)applyLLMNormalization:(YTMULyricsTitleNormalization *)result
                     toListen:(YTMUListen *)listen
                    fromCache:(BOOL)fromCache {
    NSString *llmTitle = result.titleCandidates.firstObject;
    NSString *llmArtist = result.artistCandidates.firstObject;
    // Apply LLM title when we still don't have a correction. The
    // title is the high-value signal — it strips bilingual romaji
    // tails ("- Nemurenai Yoruno Sugoshikata"), VOCALOID brackets,
    // and "[Official Music Video]"-style cruft the regex cleaner
    // doesn't catch for non-English titles.
    if (llmTitle.length && !listen.correctedTrack.length) {
        listen.correctedTrack = llmTitle;
    }
    YTMUScrobbleLog(@"[resolver] tier3 applied%@ track=\"%@\" (llm suggested artist=\"%@\" conf=%.2f)",
                    fromCache ? @" (cache)" : @"",
                    llmTitle ?: @"",
                    llmArtist ?: @"",
                    result.confidence);
    // The LLM's artist is logged, not submitted. The lyrics-side
    // normalizer names the song's real composer (a Vocaloid producer,
    // say), which is right for finding lyrics but not always the name
    // the listen belongs under — an uploader who is their own producer
    // under another alias, for instance. It used to be submitted only
    // when Last.fm's track.search confirmed a real entry under it;
    // with that call gone there is nothing to confirm it against, so
    // the cleaned (or ListenBrainz) artist stays.
}

#pragma mark - Cache

- (NSMutableDictionary<NSString *, NSDictionary *> *)loadCacheForKey:(NSString *)defaultsKey {
    id raw = YTMUSettingsObject(defaultsKey);
    if (![raw isKindOfClass:[NSDictionary class]]) return [NSMutableDictionary dictionary];
    return [NSMutableDictionary dictionaryWithDictionary:raw];
}

- (nullable NSDictionary *)readCache:(NSMutableDictionary<NSString *, NSDictionary *> *)cache
                                 key:(NSString *)key {
    NSDictionary *entry = cache[key];
    if (![entry isKindOfClass:[NSDictionary class]]) return nil;
    NSTimeInterval ts = [entry[@"ts"] doubleValue];
    if ([[NSDate date] timeIntervalSince1970] - ts > kResolverCacheTTLSeconds) {
        // Stale — let it fall through to a fresh fetch.
        return nil;
    }
    return entry;
}

- (void)writeCache:(NSMutableDictionary<NSString *, NSDictionary *> *)cache
            forKey:(NSString *)key
             entry:(NSDictionary *)entry
         persistTo:(NSString *)defaultsKey {
    @synchronized (cache) {
        cache[key] = entry;
        // LRU eviction: when over cap, drop oldest by ts. Naive but
        // 200 entries is small enough that the O(N log N) sort here
        // is negligible vs the cost of skipping a cache hit.
        if (cache.count > kResolverCacheMaxEntries) {
            NSArray<NSString *> *sorted = [cache.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
                NSTimeInterval ta = [cache[a][@"ts"] doubleValue];
                NSTimeInterval tb = [cache[b][@"ts"] doubleValue];
                return ta < tb ? NSOrderedAscending : NSOrderedDescending;
            }];
            NSUInteger toDrop = cache.count - kResolverCacheMaxEntries;
            for (NSUInteger i = 0; i < toDrop && i < sorted.count; i++) {
                [cache removeObjectForKey:sorted[i]];
            }
        }
        // An immutable snapshot goes into the settings dictionary: the
        // live mutable cache keeps changing on network callback queues
        // while the snapshot may be serialised or read elsewhere.
        YTMUScrobbleSetDefaults(defaultsKey, [cache copy]);
    }
}

- (void)clearCaches {
    @synchronized (self.listenbrainzCache) {
        [self.listenbrainzCache removeAllObjects];
        YTMUScrobbleSetDefaults(kListenBrainzCacheKey, @{});
    }
}

#pragma mark - Signature

- (NSString *)signatureForListen:(YTMUListen *)listen {
    // Use raw values (pre-cleanup) so cache hits work even after
    // we tune the Tier 1 rules — if we keyed by cleaned, every rule
    // change would invalidate cached results that are still correct.
    return [NSString stringWithFormat:@"%@|%@",
            listen.trackName ?: @"",
            listen.artist ?: @""];
}

@end
