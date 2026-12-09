#import "YTMULyricsTypes.h"
#import "../Utils/YTMUSettings.h"

NSString *const YTMULyricsSourceYTMusic = @"YTMusic";
NSString *const YTMULyricsSourceLRCLib = @"LRCLIB";
NSString *const YTMULyricsSourceNetEase = @"NetEase";
NSString *const YTMULyricsSourceMusixMatch = @"Musixmatch";
NSString *const YTMULyricsSourceGenius = @"Genius";
NSString *const YTMULyricsSourceUnison = @"Unison";
NSString *const YTMULyricsSourceBetterLyrics = @"BetterLyrics";
NSString *const YTMULyricsSourceDescription = @"Description";

NSString *const YTMULyricsDidUpdateNotification = @"YTMULyricsDidUpdateNotification";
NSString *const YTMULyricsStateDidChangeNotification = @"YTMULyricsStateDidChangeNotification";
NSString *const YTMULyricsSettingsDidChangeNotification = @"YTMULyricsSettingsDidChangeNotification";
NSString *const YTMULyricsSettingChangedKey = @"key";

@implementation YTMULyricWord

+ (BOOL)supportsSecureCoding {
    return YES;
}

+ (instancetype)wordWithRange:(NSRange)range startMs:(NSTimeInterval)startMs endMs:(NSTimeInterval)endMs {
    YTMULyricWord *word = [[self alloc] init];
    word.range = range;
    word.startMs = startMs;
    word.endMs = endMs;
    return word;
}

- (id)copyWithZone:(NSZone *)zone {
    YTMULyricWord *copy = [[[self class] allocWithZone:zone] init];
    copy.range = self.range;
    copy.startMs = self.startMs;
    copy.endMs = self.endMs;
    return copy;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeDouble:self.startMs forKey:@"startMs"];
    [coder encodeDouble:self.endMs forKey:@"endMs"];
    [coder encodeInteger:(NSInteger)self.range.location forKey:@"location"];
    [coder encodeInteger:(NSInteger)self.range.length forKey:@"length"];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super init];
    if (self) {
        _startMs = [coder decodeDoubleForKey:@"startMs"];
        _endMs = [coder decodeDoubleForKey:@"endMs"];
        NSInteger location = [coder decodeIntegerForKey:@"location"];
        NSInteger length = [coder decodeIntegerForKey:@"length"];
        _range = NSMakeRange((NSUInteger)MAX(0, location), (NSUInteger)MAX(0, length));
    }
    return self;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<word %@ %.0f-%.0f>", NSStringFromRange(self.range), self.startMs, self.endMs];
}

@end

@implementation YTMULyricLine

+ (BOOL)supportsSecureCoding {
    return YES;
}

+ (instancetype)lineWithTime:(NSString *)time
                    timeInMs:(NSTimeInterval)timeInMs
                  durationMs:(NSTimeInterval)durationMs
                        text:(NSString *)text {
    YTMULyricLine *line = [[self alloc] init];
    line.time = time ?: @"";
    line.timeInMs = timeInMs;
    line.durationMs = durationMs;
    line.text = text ?: @"";
    line.romanizedText = @"";
    line.words = @[];
    return line;
}

- (id)copyWithZone:(NSZone *)zone {
    YTMULyricLine *copy = [[[self class] allocWithZone:zone] init];
    copy.time = self.time ?: @"";
    copy.timeInMs = self.timeInMs;
    copy.durationMs = self.durationMs;
    copy.text = self.text ?: @"";
    copy.romanizedText = self.romanizedText ?: @"";
    copy.words = self.words ?: @[];
    return copy;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:self.time ?: @"" forKey:@"time"];
    [coder encodeDouble:self.timeInMs forKey:@"timeInMs"];
    [coder encodeDouble:self.durationMs forKey:@"durationMs"];
    [coder encodeObject:self.text ?: @"" forKey:@"text"];
    [coder encodeObject:self.romanizedText ?: @"" forKey:@"romanizedText"];
    if (self.words.count) [coder encodeObject:self.words forKey:@"words"];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super init];
    if (self) {
        _time = [coder decodeObjectOfClass:[NSString class] forKey:@"time"] ?: @"";
        _timeInMs = [coder decodeDoubleForKey:@"timeInMs"];
        _durationMs = [coder decodeDoubleForKey:@"durationMs"];
        _text = [coder decodeObjectOfClass:[NSString class] forKey:@"text"] ?: @"";
        _romanizedText = [coder decodeObjectOfClass:[NSString class] forKey:@"romanizedText"] ?: @"";
        NSArray *words = [coder decodeObjectOfClasses:[NSSet setWithObjects:[NSArray class], [YTMULyricWord class], nil] forKey:@"words"];
        _words = [words isKindOfClass:[NSArray class]] ? words : @[];
    }
    return self;
}

@end

@implementation YTMULyricsResult

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _sourceName = @"";
        _title = @"";
        _artists = @[];
        _plainLyrics = @"";
        _lines = @[];
        _romanizedLineTexts = @[];
        _officialTranslatedLines = @[];
        _officialTranslationLanguage = @"";
        _officialTranslationProvider = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    YTMULyricsResult *copy = [[[self class] allocWithZone:zone] init];
    copy.sourceName = self.sourceName ?: @"";
    copy.title = self.title ?: @"";
    copy.artists = [[NSArray alloc] initWithArray:self.artists ?: @[] copyItems:YES];
    copy.plainLyrics = self.plainLyrics ?: @"";
    copy.lines = [[NSArray alloc] initWithArray:self.lines ?: @[] copyItems:YES];
    copy.romanizedLineTexts = [self.romanizedLineTexts copy] ?: @[];
    copy.officialTranslatedLines = [self.officialTranslatedLines copy] ?: @[];
    copy.officialTranslationLanguage = self.officialTranslationLanguage ?: @"";
    copy.officialTranslationProvider = self.officialTranslationProvider ?: @"";
    copy.duration = self.duration;
    copy.inexact = self.inexact;
    copy.wordTimingsSource = self.wordTimingsSource ?: @"";
    copy.artistAliases = self.artistAliases ?: @[];
    copy.matchedByVideoId = self.matchedByVideoId;
    return copy;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:self.sourceName ?: @"" forKey:@"sourceName"];
    [coder encodeObject:self.title ?: @"" forKey:@"title"];
    [coder encodeObject:self.artists ?: @[] forKey:@"artists"];
    if (self.artistAliases.count) [coder encodeObject:self.artistAliases forKey:@"artistAliases"];
    if (self.matchedByVideoId) [coder encodeBool:YES forKey:@"matchedByVideoId"];
    [coder encodeObject:self.plainLyrics ?: @"" forKey:@"plainLyrics"];
    [coder encodeObject:self.lines ?: @[] forKey:@"lines"];
    [coder encodeObject:self.romanizedLineTexts ?: @[] forKey:@"romanizedLineTexts"];
    [coder encodeObject:self.officialTranslatedLines ?: @[] forKey:@"officialTranslatedLines"];
    [coder encodeObject:self.officialTranslationLanguage ?: @"" forKey:@"officialTranslationLanguage"];
    [coder encodeObject:self.officialTranslationProvider ?: @"" forKey:@"officialTranslationProvider"];
    [coder encodeDouble:self.duration forKey:@"duration"];
    [coder encodeBool:self.inexact forKey:@"inexact"];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [self init];
    if (self) {
        NSSet *stringArrayClasses = [NSSet setWithObjects:[NSArray class], [NSString class], nil];
        NSSet *lineArrayClasses = [NSSet setWithObjects:[NSArray class], [YTMULyricLine class], nil];
        _sourceName = [coder decodeObjectOfClass:[NSString class] forKey:@"sourceName"] ?: @"";
        _title = [coder decodeObjectOfClass:[NSString class] forKey:@"title"] ?: @"";
        _artists = [coder decodeObjectOfClasses:stringArrayClasses forKey:@"artists"] ?: @[];
        _artistAliases = [coder decodeObjectOfClasses:stringArrayClasses forKey:@"artistAliases"] ?: @[];
        _matchedByVideoId = [coder decodeBoolForKey:@"matchedByVideoId"];
        _plainLyrics = [coder decodeObjectOfClass:[NSString class] forKey:@"plainLyrics"] ?: @"";
        _lines = [coder decodeObjectOfClasses:lineArrayClasses forKey:@"lines"] ?: @[];
        _romanizedLineTexts = [coder decodeObjectOfClasses:stringArrayClasses forKey:@"romanizedLineTexts"] ?: @[];
        _officialTranslatedLines = [coder decodeObjectOfClasses:stringArrayClasses forKey:@"officialTranslatedLines"] ?: @[];
        _officialTranslationLanguage = [coder decodeObjectOfClass:[NSString class] forKey:@"officialTranslationLanguage"] ?: @"";
        _officialTranslationProvider = [coder decodeObjectOfClass:[NSString class] forKey:@"officialTranslationProvider"] ?: @"";
        _duration = [coder decodeDoubleForKey:@"duration"];
        _inexact = [coder decodeBoolForKey:@"inexact"];
    }
    return self;
}

- (NSArray<NSString *> *)lineTexts {
    if ([self isSynced]) {
        NSMutableArray *texts = [NSMutableArray arrayWithCapacity:self.lines.count];
        for (YTMULyricLine *line in self.lines) {
            [texts addObject:line.text ?: @""];
        }
        return texts;
    }

    NSArray *raw = [self.plainLyrics componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray *texts = [NSMutableArray arrayWithCapacity:raw.count];
    for (NSString *line in raw) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length) [texts addObject:trimmed];
    }
    return texts;
}

- (BOOL)hasText {
    if (self.plainLyrics.length) return YES;
    for (YTMULyricLine *line in self.lines) {
        if ([line.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length) return YES;
    }
    return NO;
}

- (BOOL)isSynced {
    return self.lines.count > 0;
}

- (BOOL)hasWordTimings {
    for (YTMULyricLine *line in self.lines) {
        if (line.words.count) return YES;
    }
    return NO;
}

- (YTMULyricsResult *)unsyncedCopy {
    YTMULyricsResult *copy = [self copy];
    if (!self.lines.count) return copy;
    NSCharacterSet *blank = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger count = self.lines.count;
    BOOL keepRomanized = self.romanizedLineTexts.count == count;
    BOOL keepTranslated = self.officialTranslatedLines.count == count;
    NSMutableArray<NSString *> *texts = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSString *> *romanized = [NSMutableArray array];
    NSMutableArray<NSString *> *translated = [NSMutableArray array];
    [self.lines enumerateObjectsUsingBlock:^(YTMULyricLine *line, NSUInteger idx, BOOL *stop) {
        NSString *text = [line.text ?: @"" stringByTrimmingCharactersInSet:blank];
        if (!text.length) return;
        [texts addObject:text];
        if (keepRomanized) [romanized addObject:self.romanizedLineTexts[idx] ?: @""];
        if (keepTranslated) [translated addObject:self.officialTranslatedLines[idx] ?: @""];
    }];
    copy.plainLyrics = [texts componentsJoinedByString:@"\n"];
    copy.lines = @[];
    copy.romanizedLineTexts = keepRomanized ? romanized : @[];
    copy.officialTranslatedLines = keepTranslated ? translated : @[];
    copy.wordTimingsSource = @"";
    return copy;
}

@end

@implementation YTMULyricsSearchInfo

- (instancetype)init {
    self = [super init];
    if (self) {
        _videoId = @"";
        _title = @"";
        _alternativeTitle = @"";
        _artist = @"";
        _album = @"";
        _tags = @[];
        _shortDescription = @"";
        _playerTitle = @"";
        _playerArtist = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    YTMULyricsSearchInfo *copy = [[[self class] allocWithZone:zone] init];
    copy.videoId = self.videoId ?: @"";
    copy.title = self.title ?: @"";
    copy.alternativeTitle = self.alternativeTitle ?: @"";
    copy.artist = self.artist ?: @"";
    copy.album = self.album ?: @"";
    copy.duration = self.duration;
    copy.tags = [self.tags copy] ?: @[];
    copy.shortDescription = self.shortDescription ?: @"";
    copy.playerTitle = self.playerTitle ?: @"";
    copy.playerArtist = self.playerArtist ?: @"";
    return copy;
}

@end

BOOL YTMULyricsDebugLoggingEnabled(void) {
    return YTMUSettingsBool(@"translationDebugLogs", NO);
}

void YTMULyricsLogImpl(NSString *format, ...) {
    if (!YTMULyricsDebugLoggingEnabled() || !format.length) return;

    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSLog(@"[YTMULyrics] %@", message);
}

NSString *YTMULyricsSettingsString(NSString *key, NSString *fallback) {
    return YTMUSettingsString(key, fallback);
}

BOOL YTMULyricsSettingsBool(NSString *key, BOOL fallback) {
    return YTMUSettingsBool(key, fallback);
}

NSInteger YTMULyricsSettingsInteger(NSString *key, NSInteger fallback) {
    return YTMUSettingsInteger(key, fallback);
}

NSInteger YTMULyricsClampTimingOffsetMs(NSInteger value) {
    return MIN(10000, MAX(-10000, value));
}

static NSDictionary *YTMULyricsTimingOffsetsIn(NSDictionary *settings) {
    return [settings[@"lyricsTimingOffsets"] isKindOfClass:[NSDictionary class]] ? settings[@"lyricsTimingOffsets"] : @{};
}

static void YTMULyricsPostTimingOffsetChange(BOOL notify) {
    if (!notify) return;
    [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsSettingsDidChangeNotification
                                                        object:nil
                                                      userInfo:@{YTMULyricsSettingChangedKey: @"lyricsTimingOffsetMs"}];
}

NSString *YTMULyricsTimingOffsetKeyForInfo(YTMULyricsSearchInfo *info) {
    NSString *videoId = [info.videoId stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (videoId.length) return [@"video:" stringByAppendingString:videoId];

    NSString *titleKey = YTMULyricsCompactString(info.title ?: @"");
    NSString *artistKey = YTMULyricsCompactString(info.artist ?: @"");
    NSInteger duration = (NSInteger)llround(info.duration > 0 ? info.duration : 0);
    if (!titleKey.length && !artistKey.length) return @"";
    return [NSString stringWithFormat:@"song:%@:%@:%ld", titleKey, artistKey, (long)duration];
}

NSInteger YTMULyricsTimingOffsetForKey(NSString *key) {
    if (!key.length) return 0;
    id value = YTMULyricsTimingOffsetsIn(YTMUSettingsSnapshot())[key];
    return [value respondsToSelector:@selector(integerValue)] ? YTMULyricsClampTimingOffsetMs([value integerValue]) : 0;
}

NSInteger YTMULyricsCurrentTimingOffsetForKey(NSString *key) {
    NSDictionary *settings = YTMUSettingsSnapshot();
    NSString *activeKey = [settings[@"lyricsTimingOffsetActiveKey"] isKindOfClass:[NSString class]] ? settings[@"lyricsTimingOffsetActiveKey"] : @"";
    if (key.length && [activeKey isEqualToString:key]) {
        id value = settings[@"lyricsTimingOffsetMs"];
        return [value respondsToSelector:@selector(integerValue)] ? YTMULyricsClampTimingOffsetMs([value integerValue]) : 0;
    }
    return YTMULyricsTimingOffsetForKey(key);
}

// Runs on every song change. The facade skips the write (and the
// notification) when the active key and offset are already what they
// would become, so a plain song change no longer rewrites the settings.
void YTMULyricsActivateTimingOffsetForInfo(YTMULyricsSearchInfo *info, BOOL notify) {
    NSString *key = YTMULyricsTimingOffsetKeyForInfo(info) ?: @"";
    __block BOOL changed = NO;
    YTMUSettingsUpdate(^(NSMutableDictionary<NSString *, id> *settings) {
        id stored = YTMULyricsTimingOffsetsIn(settings)[key];
        NSInteger offset = [stored respondsToSelector:@selector(integerValue)] ? YTMULyricsClampTimingOffsetMs([stored integerValue]) : 0;
        NSString *currentKey = [settings[@"lyricsTimingOffsetActiveKey"] isKindOfClass:[NSString class]] ? settings[@"lyricsTimingOffsetActiveKey"] : @"";
        NSInteger currentOffset = [settings[@"lyricsTimingOffsetMs"] respondsToSelector:@selector(integerValue)] ? [settings[@"lyricsTimingOffsetMs"] integerValue] : 0;
        changed = ![currentKey isEqualToString:key] || currentOffset != offset;
        settings[@"lyricsTimingOffsetActiveKey"] = key;
        settings[@"lyricsTimingOffsetMs"] = @(offset);
    }, @[@"lyricsTimingOffsetMs"]);
    if (changed) YTMULyricsPostTimingOffsetChange(notify);
}

void YTMULyricsSetTimingOffsetForKey(NSString *key, NSInteger value, BOOL notify) {
    NSInteger clamped = YTMULyricsClampTimingOffsetMs(value);
    YTMUSettingsUpdate(^(NSMutableDictionary<NSString *, id> *settings) {
        NSMutableDictionary *offsets = [YTMULyricsTimingOffsetsIn(settings) mutableCopy];
        NSString *activeKey = key.length ? key : ([settings[@"lyricsTimingOffsetActiveKey"] isKindOfClass:[NSString class]] ? settings[@"lyricsTimingOffsetActiveKey"] : @"");

        if (activeKey.length) {
            if (clamped == 0) {
                [offsets removeObjectForKey:activeKey];
            } else {
                offsets[activeKey] = @(clamped);
            }
            while (offsets.count > 512) {
                NSString *drop = nil;
                for (NSString *candidate in offsets.allKeys) {
                    if (![candidate isEqualToString:activeKey]) {
                        drop = candidate;
                        break;
                    }
                }
                if (!drop.length) break;
                [offsets removeObjectForKey:drop];
            }
        }

        settings[@"lyricsTimingOffsets"] = offsets;
        settings[@"lyricsTimingOffsetActiveKey"] = activeKey ?: @"";
        settings[@"lyricsTimingOffsetMs"] = @(clamped);
    }, @[@"lyricsTimingOffsetMs"]);
    YTMULyricsPostTimingOffsetChange(notify);
}

NSRegularExpression *YTMULyricsCachedRegex(NSString *pattern, NSRegularExpressionOptions options) {
    static NSCache<NSString *, NSRegularExpression *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [[NSCache alloc] init]; });
    NSString *key = [NSString stringWithFormat:@"%lu|%@", (unsigned long)options, pattern];
    NSRegularExpression *regex = [cache objectForKey:key];
    if (regex) return regex;
    regex = [NSRegularExpression regularExpressionWithPattern:pattern options:options error:nil];
    if (regex) [cache setObject:regex forKey:key];
    return regex;
}

BOOL YTMULyricsRegexMatches(NSString *value, NSString *pattern, NSRegularExpressionOptions options) {
    if (!value.length) return NO;
    NSRegularExpression *regex = YTMULyricsCachedRegex(pattern, options);
    return [regex firstMatchInString:value options:0 range:NSMakeRange(0, value.length)] != nil;
}

static NSString *YTMULyricsCollapseWhitespace(NSString *value) {
    return [YTMULyricsCachedRegex(@"\\s+", 0) stringByReplacingMatchesInString:value options:0 range:NSMakeRange(0, value.length) withTemplate:@" "];
}

NSString *YTMULyricsNormalizeLoose(NSString *value) {
    if (!value.length) return @"";
    NSMutableString *mutable = [[value stringByFoldingWithOptions:NSWidthInsensitiveSearch | NSCaseInsensitiveSearch
                                                           locale:[NSLocale currentLocale]] mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformFullwidthHalfwidth, NO);
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformStripCombiningMarks, NO);
    NSString *lower = [mutable.lowercaseString stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    NSString *collapsed = YTMULyricsCollapseWhitespace(lower);
    return [collapsed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

BOOL YTMULyricsTitleIsInstrumentalVersion(NSString *title) {
    if (!title.length) return NO;
    NSRegularExpression *regex = YTMULyricsCachedRegex(@"instrumental|off[\\s_-]?vocal|karaoke|(?<![\\p{L}])inst(?![\\p{L}])|カラオケ|伴奏|纯音乐|純音楽|オフボーカル", NSRegularExpressionCaseInsensitive);
    return [regex firstMatchInString:title options:0 range:NSMakeRange(0, title.length)] != nil;
}

// "short" is a version only as a word of its own and not as in "Short Film":
// Hollis Marrow's "Lantern (Official Video) (Short Film with Studio Nimbus …)"
// read as a title naming a version, so Musixmatch's "Lantern (Live)" was not
// taken for another version and replaced LRCLIB's "Lantern".
static NSRegularExpression *YTMULyricsVersionRegex(void) {
    return YTMULyricsCachedRegex(@"remix|\\bver\\b|version|\\blive\\b|\\btour\\b|first\\s*take|retake|remake|re-?record|acoustic|cover|slowed|sped|speed|nightcore|\\bedit|arrange|\\binst\\b|instrumental|off[\\s_-]?vocal|karaoke|tv\\s*size|\\bshorts?\\b(?!\\s*(?:film|movie|story|stories|anime|animation|drama)s?\\b)|extended|カバー|ライブ|リミックス|アレンジ|弾き語り", NSRegularExpressionCaseInsensitive);
}

BOOL YTMULyricsTitleMentionsVersion(NSString *title) {
    if (!title.length) return NO;
    return [YTMULyricsVersionRegex() firstMatchInString:title options:0 range:NSMakeRange(0, title.length)] != nil;
}

BOOL YTMULyricsTitleNamesVersion(NSString *title) {
    if (!title.length) return NO;
    NSRegularExpression *parts = YTMULyricsCachedRegex(@"[\\(（\\[［【〔]([^\\)）\\]］】〕]*)[\\)）\\]］】〕]|\\s[-–—~～]\\s(.+)$", 0);
    for (NSTextCheckingResult *match in [parts matchesInString:title options:0 range:NSMakeRange(0, title.length)]) {
        for (NSUInteger i = 1; i < match.numberOfRanges; i++) {
            NSRange range = [match rangeAtIndex:i];
            if (range.location == NSNotFound) continue;
            if ([YTMULyricsVersionRegex() firstMatchInString:title options:0 range:range]) return YES;
        }
    }
    return NO;
}

BOOL YTMULyricsTitleIsUnaskedVersion(NSString *candidate, NSArray<NSString *> *searched) {
    if (!YTMULyricsTitleNamesVersion(candidate)) return NO;
    for (NSString *title in searched) {
        if ([title isKindOfClass:[NSString class]] && YTMULyricsTitleMentionsVersion(title)) return NO;
    }
    return YES;
}

NSString *YTMULyricsCompactString(NSString *value) {
    // Memoised: the similarity helpers call this in O(candidates × titles)
    // loops with the same few strings on one side of every comparison.
    static NSCache<NSString *, NSString *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [[NSCache alloc] init]; cache.countLimit = 2048; });
    if (!value.length) return @"";
    NSString *cached = [cache objectForKey:value];
    if (cached) return cached;
    NSString *normalized = YTMULyricsNormalizeLoose(value);
    NSString *compact = [YTMULyricsCachedRegex(@"[^\\p{L}\\p{N}]+", 0) stringByReplacingMatchesInString:normalized options:0 range:NSMakeRange(0, normalized.length) withTemplate:@""];
    [cache setObject:compact forKey:[value copy]];
    return compact;
}

static NSUInteger YTMULevenshtein(NSString *a, NSString *b) {
    NSUInteger m = a.length;
    NSUInteger n = b.length;
    if (m == 0) return n;
    if (n == 0) return m;

    // Plain C buffers: the boxed-NSNumber version allocated O(m·n) objects
    // and this runs thousands of times per NetEase search.
    unichar *ca = malloc(m * sizeof(unichar));
    unichar *cb = malloc(n * sizeof(unichar));
    NSUInteger *prev = malloc((n + 1) * sizeof(NSUInteger));
    NSUInteger *cur = malloc((n + 1) * sizeof(NSUInteger));
    [a getCharacters:ca range:NSMakeRange(0, m)];
    [b getCharacters:cb range:NSMakeRange(0, n)];
    for (NSUInteger j = 0; j <= n; j++) prev[j] = j;

    for (NSUInteger i = 1; i <= m; i++) {
        cur[0] = i;
        for (NSUInteger j = 1; j <= n; j++) {
            NSUInteger cost = ca[i - 1] == cb[j - 1] ? 0 : 1;
            NSUInteger del = prev[j] + 1;
            NSUInteger ins = cur[j - 1] + 1;
            NSUInteger sub = prev[j - 1] + cost;
            cur[j] = MIN(MIN(del, ins), sub);
        }
        NSUInteger *tmp = prev;
        prev = cur;
        cur = tmp;
    }
    NSUInteger distance = prev[n];
    free(ca); free(cb); free(prev); free(cur);
    return distance;
}

// YES when `needle` occurs in `haystack` as a whole word or segment — the
// characters around the match are not letters or digits. "Hi Zen" inside
// "Hi Zen (Official Audio)" qualifies; "Sky" inside "Skyflower" does not.
static BOOL YTMULyricsContainsAtBoundary(NSString *haystack, NSString *needle) {
    // A title's own closing punctuation ("帰りたくない。") is not part of the
    // words to look for: "帰りたくない (feat. 鏡音レン)" has no "。".
    static NSCharacterSet *edges;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *set = [NSMutableCharacterSet whitespaceAndNewlineCharacterSet];
        [set formUnionWithCharacterSet:[NSCharacterSet punctuationCharacterSet]];
        [set formUnionWithCharacterSet:[NSCharacterSet symbolCharacterSet]];
        edges = [set copy];
    });
    NSString *trimmed = [needle stringByTrimmingCharactersInSet:edges];
    if (!trimmed.length || !haystack.length) return NO;
    NSRange range = [haystack rangeOfString:trimmed options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch];
    if (range.location == NSNotFound) return NO;
    NSCharacterSet *alphanumeric = [NSCharacterSet alphanumericCharacterSet];
    if (range.location > 0 && [alphanumeric characterIsMember:[haystack characterAtIndex:range.location - 1]]) return NO;
    NSUInteger end = NSMaxRange(range);
    if (end < haystack.length && [alphanumeric characterIsMember:[haystack characterAtIndex:end]]) return NO;
    return YES;
}

CGFloat YTMULyricsSimilarity(NSString *left, NSString *right) {
    NSString *a = YTMULyricsCompactString(left);
    NSString *b = YTMULyricsCompactString(right);
    if (!a.length || !b.length) return 0;
    if ([a isEqualToString:b]) return 1;
    // Containment counts as near-equality when the strings are of
    // comparable length ("terminal" inside "ナミwindless") or when the
    // shorter one is a whole segment of the longer ("Hi Zen" inside
    // "Hi Zen (Official Audio)"). A short title buried inside a longer word
    // ("Sky" in "Skyflower") is a different song and falls through to the
    // edit distance.
    NSUInteger shorter = MIN(a.length, b.length);
    NSUInteger longer = MAX(a.length, b.length);
    if (shorter >= 3 && ([a containsString:b] || [b containsString:a])) {
        NSString *longerOriginal = a.length >= b.length ? left : right;
        NSString *shorterOriginal = a.length >= b.length ? right : left;
        if (shorter * 2 >= longer || YTMULyricsContainsAtBoundary(longerOriginal, shorterOriginal)) return 0.94;
    }
    NSUInteger maxLen = MAX(a.length, b.length);
    NSUInteger distance = YTMULevenshtein(a, b);
    return MAX(0, 1.0 - ((CGFloat)distance / (CGFloat)maxLen));
}

static BOOL YTMULyricsHasNonLatinLetters(NSString *value) {
    return YTMULyricsRegexMatches(value, @"[\\p{Hiragana}\\p{Katakana}\\p{Han}\\p{Hangul}]", 0);
}

static NSString *YTMULyricsLatinReading(NSString *value) {
    static NSCache<NSString *, NSString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 2000;
    });
    NSString *cached = [cache objectForKey:value];
    if (cached) return cached;
    NSMutableString *mutable = [value mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformToLatin, NO);
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformStripCombiningMarks, NO);
    NSString *reading = [mutable copy];
    [cache setObject:reading forKey:value];
    return reading;
}

// A name with kanji read the Japanese way, by the system's Japanese
// tokenizer: 森村コータ is "mori mura kō ta" and 伊藤乃子 "itou no ko",
// where the Mandarin reading above gives "san cun tota" / "zuo teng nai zi".
static NSString *YTMULyricsJapaneseReading(NSString *value) {
    static NSCache<NSString *, NSString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 2000;
    });
    NSString *cached = [cache objectForKey:value];
    if (cached) return cached;
    CFLocaleRef locale = CFLocaleCreate(NULL, CFSTR("ja"));
    CFStringTokenizerRef tokenizer = CFStringTokenizerCreate(NULL, (__bridge CFStringRef)value, CFRangeMake(0, (CFIndex)value.length),
                                                             kCFStringTokenizerUnitWordBoundary, locale);
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    while (CFStringTokenizerAdvanceToNextToken(tokenizer) != kCFStringTokenizerTokenNone) {
        CFRange range = CFStringTokenizerGetCurrentTokenRange(tokenizer);
        NSString *latin = CFBridgingRelease(CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription));
        [words addObject:latin.length ? latin : [value substringWithRange:NSMakeRange((NSUInteger)range.location, (NSUInteger)range.length)]];
    }
    CFRelease(tokenizer);
    if (locale) CFRelease(locale);
    NSString *reading = [words componentsJoinedByString:@" "];
    [cache setObject:reading forKey:value];
    return reading;
}

// Romaji without the long vowels a reading spells out and a written name
// usually drops ("satou" / "Sato", "yuuki" / "Yuki").
static NSString *YTMULyricsRomajiKey(NSString *value) {
    NSString *compact = YTMULyricsCompactString(value);
    compact = [compact stringByReplacingOccurrencesOfString:@"ou" withString:@"o"];
    return [compact stringByReplacingOccurrencesOfString:@"uu" withString:@"u"];
}

// How near a Japanese reading is to the Latin `name`, taken in its own word
// order or the other way round: English YouTube Music writes 森村コータ as
// "Kota Morimura". An edit distance only — a reading merely contained in a
// longer name is not that name.
static CGFloat YTMULyricsJapaneseReadingSimilarity(NSString *reading, NSString *name) {
    NSString *read = YTMULyricsRomajiKey(reading);
    if (!read.length) return 0;
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *word in [name componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
        if (word.length) [words addObject:word];
    }
    NSMutableArray<NSString *> *orders = [NSMutableArray arrayWithObject:name];
    if (words.count > 1) [orders addObject:[words.reverseObjectEnumerator.allObjects componentsJoinedByString:@" "]];
    CGFloat best = 0;
    for (NSString *order in orders) {
        NSString *key = YTMULyricsRomajiKey(order);
        if (!key.length) continue;
        NSUInteger distance = YTMULevenshtein(read, key);
        best = MAX(best, 1.0 - (CGFloat)distance / (CGFloat)MAX(read.length, key.length));
    }
    return best;
}

CGFloat YTMULyricsNameSimilarity(NSString *left, NSString *right) {
    CGFloat direct = YTMULyricsSimilarity(left, right);
    if (direct >= 1 || !left.length || !right.length) return direct;
    BOOL leftScript = YTMULyricsHasNonLatinLetters(left);
    BOOL rightScript = YTMULyricsHasNonLatinLetters(right);
    if (leftScript == rightScript) return direct;
    NSString *latin = leftScript ? right : left;
    NSString *other = leftScript ? left : right;
    if (!YTMULyricsRegexMatches(latin, @"[A-Za-z]", 0)) return direct;
    CGFloat read = YTMULyricsSimilarity(YTMULyricsLatinReading(other), latin);
    if (YTMULyricsRegexMatches(other, @"\\p{Han}", 0)) {
        read = MAX(read, YTMULyricsJapaneseReadingSimilarity(YTMULyricsJapaneseReading(other), latin));
    }
    return read >= 0.85 ? MAX(direct, read) : direct;
}

// "feat." needs no space after it ("(feat.IA)", "feat.初音ミク"); a bare
// "feat" / "ft" does, so "feather" and "loft" stay.
NSString *YTMULyricsStripSearchNoise(NSString *value) {
    if (!value.length) return @"";
    NSString *out = value;
    NSArray<NSString *> *patterns = @[
        @"[\\s\\u3000]*[\\(\\[\\{（【［][^\\)\\]\\}）】］]*(?:feat|ft|featuring)(?:\\.|\\s)\\s*[^\\)\\]\\}）】］]*[\\)\\]\\}）】］]",
        @"[\\s\\u3000]*[\\(\\[\\{（【［][^\\)\\]\\}）】］]*(?:official|music\\s*video|mv|pv|lyric\\s*video|lyrics?|audio|visualizer)[^\\)\\]\\}）】］]*[\\)\\]\\}）】］]",
        @"(?:official|music\\s*video|mv|pv|lyric\\s*video|lyrics?|audio|visualizer|full\\s*ver\\.?|short\\s*ver\\.?)",
        @"(?:公式|オフィシャル|ミュージックビデオ|歌詞付き|字幕|中文字幕|中日字幕|ＭＶ|ＰＶ)",
        @"(?:^|[\\s\\u3000\\(（\\[])(?:feat|ft|featuring)(?:\\.|\\s)\\s*.+$"
    ];
    for (NSString *pattern in patterns) {
        NSRegularExpression *re = YTMULyricsCachedRegex(pattern, NSRegularExpressionCaseInsensitive);
        out = [re stringByReplacingMatchesInString:out options:0 range:NSMakeRange(0, out.length) withTemplate:@" "];
    }
    out = YTMULyricsCollapseWhitespace(out);
    return [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSArray<NSString *> *YTMULyricsSplitArtists(NSString *artist, NSArray<NSString *> *tags) {
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    NSMutableArray<NSString *> *sources = [NSMutableArray array];
    if (artist.length) [sources addObject:artist];
    for (NSString *tag in tags ?: @[]) if (tag.length) [sources addObject:tag];

    NSRegularExpression *splitter = YTMULyricsCachedRegex(@"\\s*(?:[&,、，/／|｜;；]|\\band\\b|\\bfeat\\.?\\b|\\bft\\.?\\b)\\s*",
                                                        NSRegularExpressionCaseInsensitive);
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *source in sources) {
        NSString *split = [splitter stringByReplacingMatchesInString:source options:0 range:NSMakeRange(0, source.length) withTemplate:@"\n"];
        NSArray *parts = [split componentsSeparatedByString:@"\n"];
        for (NSString *part in parts) {
            NSString *clean = YTMULyricsStripSearchNoise(part);
            NSString *key = YTMULyricsCompactString(clean);
            if (clean.length && ![seen containsObject:key]) {
                [seen addObject:key];
                [items addObject:clean];
            }
        }
    }
    return items;
}

NSTimeInterval YTMULyricsRetryAfter(NSURLResponse *response, NSTimeInterval fallback, NSTimeInterval cap) {
    NSString *value = [response isKindOfClass:[NSHTTPURLResponse class]]
        ? [[(NSHTTPURLResponse *)response valueForHTTPHeaderField:@"Retry-After"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]
        : nil;
    NSTimeInterval wait = fallback;
    if (value.length) {
        NSScanner *scanner = [NSScanner scannerWithString:value];
        double seconds = 0;
        if ([scanner scanDouble:&seconds] && scanner.isAtEnd) {
            wait = MAX(0, seconds);
        } else {
            NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
            formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"GMT"];
            formatter.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss zzz";
            NSDate *date = [formatter dateFromString:value];
            if (date) wait = MAX(0, [date timeIntervalSinceNow]);
        }
    }
    return MIN(wait, cap);
}

// URLQueryAllowedCharacterSet is the set allowed in a query as a whole, so it
// leaves "&", "=" and "+" alone: "Hollis & Brand" then ends the parameter
// at the "&", and servers read a "+" as a space. A value escapes them too.
NSString *YTMULyricsEncodeQuery(NSString *value) {
    static NSCharacterSet *allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *set = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
        [set removeCharactersInString:@"&=+;#"];
        allowed = [set copy];
    });
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

NSString *YTMULyricsJSONStringFromObject(id object) {
    if (!object) return @"{}";
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!data) return @"{}";
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"{}";
}

id YTMULyricsJSONValueAtPath(id object, NSArray *path) {
    id current = object;
    for (id key in path ?: @[]) {
        if (!current || current == (id)kCFNull) return nil;
        if ([key isKindOfClass:[NSString class]]) {
            if (![current isKindOfClass:[NSDictionary class]]) return nil;
            current = ((NSDictionary *)current)[key];
        } else if ([key isKindOfClass:[NSNumber class]]) {
            if (![current isKindOfClass:[NSArray class]]) return nil;
            NSUInteger index = [key unsignedIntegerValue];
            NSArray *array = (NSArray *)current;
            if (index >= array.count) return nil;
            current = array[index];
        } else {
            return nil;
        }
    }
    return current == (id)kCFNull ? nil : current;
}

NSDictionary *YTMULyricsJSONDictionaryAtPath(id object, NSArray *path) {
    id value = YTMULyricsJSONValueAtPath(object, path);
    return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

NSArray *YTMULyricsJSONArrayAtPath(id object, NSArray *path) {
    id value = YTMULyricsJSONValueAtPath(object, path);
    return [value isKindOfClass:[NSArray class]] ? value : nil;
}

NSString *YTMULyricsJSONStringAtPath(id object, NSArray *path) {
    id value = YTMULyricsJSONValueAtPath(object, path);
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

NSNumber *YTMULyricsJSONNumberAtPath(id object, NSArray *path) {
    id value = YTMULyricsJSONValueAtPath(object, path);
    if ([value isKindOfClass:[NSNumber class]]) return value;
    if ([value isKindOfClass:[NSString class]]) {
        NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!text.length) return nil;
        NSScanner *scanner = [NSScanner scannerWithString:text];
        double parsed = 0;
        if ([scanner scanDouble:&parsed] && scanner.isAtEnd && isfinite(parsed)) return @(parsed);
    }
    return nil;
}
