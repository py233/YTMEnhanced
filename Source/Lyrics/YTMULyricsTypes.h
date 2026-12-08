#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const YTMULyricsSourceYTMusic;
extern NSString *const YTMULyricsSourceLRCLib;
extern NSString *const YTMULyricsSourceNetEase;
extern NSString *const YTMULyricsSourceMusixMatch;
extern NSString *const YTMULyricsSourceGenius;
// Word-timed sources: Unison (community lyrics keyed by YouTube video id) and
// BetterLyrics (Apple Music-style TTML, served from its cache without a key).
extern NSString *const YTMULyricsSourceUnison;
extern NSString *const YTMULyricsSourceBetterLyrics;
// Synthetic provider that uses the user's LLM to extract lyrics that the
// uploader pasted into the YouTube video description. No timestamps —
// surfaces as plain (non-karaoke) lyrics. Always last in the chain.
extern NSString *const YTMULyricsSourceDescription;

extern NSString *const YTMULyricsDidUpdateNotification;
extern NSString *const YTMULyricsStateDidChangeNotification;
extern NSString *const YTMULyricsSettingsDidChangeNotification;
extern NSString *const YTMULyricsSettingChangedKey;

typedef NS_ENUM(NSInteger, YTMULyricsFetchState) {
    YTMULyricsFetchStateIdle = 0,
    YTMULyricsFetchStateFetching = 1,
    YTMULyricsFetchStateDone = 2,
    YTMULyricsFetchStateError = 3,
};

// One sung word (or syllable) of a line: when it is sung, and which
// characters of the line's text it covers (UTF-16 range into `text`).
@interface YTMULyricWord : NSObject <NSCopying, NSSecureCoding>
@property (nonatomic) NSTimeInterval startMs;
@property (nonatomic) NSTimeInterval endMs;
@property (nonatomic) NSRange range;
+ (instancetype)wordWithRange:(NSRange)range startMs:(NSTimeInterval)startMs endMs:(NSTimeInterval)endMs;
@end

@interface YTMULyricLine : NSObject <NSCopying, NSSecureCoding>
@property (nonatomic, copy) NSString *time;
@property (nonatomic) NSTimeInterval timeInMs;
// Time to the next line's start (the LRC meaning), not when this line ends.
@property (nonatomic) NSTimeInterval durationMs;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *romanizedText;
// When each word of `text` is sung, for sources that time words (NetEase
// yrc, TTML). Empty when only the line is timed.
@property (nonatomic, copy) NSArray<YTMULyricWord *> *words;
+ (instancetype)lineWithTime:(NSString *)time
                    timeInMs:(NSTimeInterval)timeInMs
                  durationMs:(NSTimeInterval)durationMs
                        text:(NSString *)text;
@end

@interface YTMULyricsResult : NSObject <NSCopying, NSSecureCoding>
@property (nonatomic, copy) NSString *sourceName;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSArray<NSString *> *artists;
// Other names the source knows the artists by (NetEase lists 川風邪 also as
// "kawakaze"). Only for telling whether this is the song searched for; never
// shown.
@property (nonatomic, copy) NSArray<NSString *> *artistAliases;
@property (nonatomic, copy) NSString *plainLyrics;
@property (nonatomic, copy) NSArray<YTMULyricLine *> *lines;
@property (nonatomic, copy) NSArray<NSString *> *romanizedLineTexts;
@property (nonatomic, copy) NSArray<NSString *> *officialTranslatedLines;
@property (nonatomic, copy) NSString *officialTranslationLanguage;
@property (nonatomic, copy) NSString *officialTranslationProvider;
@property (nonatomic) NSTimeInterval duration;
@property (nonatomic) BOOL inexact;
// Found by the video's id rather than by title and artist (YouTube Music's
// own lyrics), so it is this video's song whatever the title says.
@property (nonatomic) BOOL matchedByVideoId;
// The source the lines' word times were borrowed from, when the lyrics'
// own source times only lines (see -[YTMULyricsManager borrowWordTimings…]);
// empty when the words, if any, are the source's own. Memory only: the
// lyrics cache keeps what each source served, and the borrowing is redone
// from the other sources' cached lyrics.
@property (nonatomic, copy) NSString *wordTimingsSource;
- (NSArray<NSString *> *)lineTexts;
- (BOOL)hasText;
- (BOOL)isSynced;
// Some line carries word timings.
- (BOOL)hasWordTimings;
// The same lyrics without their times: the lines' texts as plain lyrics, with
// the romanized and translated lines of the lines that have text.
- (YTMULyricsResult *)unsyncedCopy;
@end

@interface YTMULyricsSearchInfo : NSObject <NSCopying>
@property (nonatomic, copy) NSString *videoId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *alternativeTitle;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *album;
@property (nonatomic) NSTimeInterval duration;
@property (nonatomic, copy) NSArray<NSString *> *tags;
// Truncated YouTube video shortDescription. Many doujin/cover/individual
// uploads on YouTube Music carry the real staff list (曲: ... / 唄: ...
// / 作詞: ...) here even when the title/author look misleading. We only
// feed it to the AI title normalizer; the lyrics providers themselves
// don't read this field.
@property (nonatomic, copy) NSString *shortDescription;
// The player's own title and artist, set when this info searches with other
// names (the AI's, or YouTube Music's in another language). The right-song
// check compares a result with them as well: the re-pass is another way to
// find the same song, and the AI calling 霜焼のミト "ミト" must not turn away
// 霜焼のミト's song.
@property (nonatomic, copy) NSString *playerTitle;
@property (nonatomic, copy) NSString *playerArtist;
@end

@protocol YTMULyricsProvider <NSObject>
- (NSString *)providerName;
- (void)searchWithInfo:(YTMULyricsSearchInfo *)info
            completion:(void(^)(YTMULyricsResult *_Nullable result, NSError *_Nullable error))completion;
@optional
// YES for a source that can time single words. When the lyrics shown time
// only lines, the manager borrows word times from these sources' lyrics of
// the same song, line by line where the text matches.
- (BOOL)providesWordTimings;
// YES for a source that looks lyrics up by the video's id alone, so its
// answer does not depend on the title or artist: the manager caches it per
// video, and a later refresh with a better title reuses it.
- (BOOL)answersByVideoId;
@end

BOOL YTMULyricsDebugLoggingEnabled(void);
void YTMULyricsLogImpl(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
// Macro, not a function, so the argument expressions are only evaluated
// when logging is actually on — several call sites pass things like
// `manager.displayLineTexts.count`, which re-splits the whole lyric.
#define YTMULyricsLog(...) do { if (YTMULyricsDebugLoggingEnabled()) YTMULyricsLogImpl(__VA_ARGS__); } while (0)

NSString *YTMULyricsSettingsString(NSString *key, NSString *fallback);
BOOL YTMULyricsSettingsBool(NSString *key, BOOL fallback);
NSInteger YTMULyricsSettingsInteger(NSString *key, NSInteger fallback);
NSInteger YTMULyricsClampTimingOffsetMs(NSInteger value);
NSString *YTMULyricsTimingOffsetKeyForInfo(YTMULyricsSearchInfo *info);
NSInteger YTMULyricsTimingOffsetForKey(NSString *key);
NSInteger YTMULyricsCurrentTimingOffsetForKey(NSString *key);
void YTMULyricsActivateTimingOffsetForInfo(YTMULyricsSearchInfo *info, BOOL notify);
void YTMULyricsSetTimingOffsetForKey(NSString *key, NSInteger value, BOOL notify);

// Process-wide cache of compiled regexes keyed by (pattern, options).
// NSRegularExpression compilation costs tens of microseconds and the
// matching helpers below run inside O(candidates × titles) scoring loops,
// so every pattern literal in the lyrics code goes through this instead
// of +regularExpressionWithPattern:. Thread-safe; returns nil only for an
// invalid pattern (all callers pass literals).
NSRegularExpression *_Nullable YTMULyricsCachedRegex(NSString *pattern, NSRegularExpressionOptions options);
// `value` matches `pattern` anywhere (regex search). Same truth table as
// [value rangeOfString:pattern options:NSRegularExpressionSearch|…].location != NSNotFound.
BOOL YTMULyricsRegexMatches(NSString *_Nullable value, NSString *pattern, NSRegularExpressionOptions options);

NSString *YTMULyricsNormalizeLoose(NSString *value);
NSString *YTMULyricsCompactString(NSString *value);
CGFloat YTMULyricsSimilarity(NSString *left, NSString *right);
// YTMULyricsSimilarity for two names (artists), which also reads a name
// written in kana, hangul or hanzi out in Latin letters when the other one
// is written in Latin: English YouTube Music shows ソラミネ as "Soramine"
// and ぬえろ as "nuero". The reading counts only when it is near-exact.
// Kanji are read both as Mandarin (林森 = "Lin Sen") and the Japanese way
// (伊藤乃子 = "ito noco", 森村コータ = "Kota Morimura", either word order).
CGFloat YTMULyricsNameSimilarity(NSString *left, NSString *right);
// "(instrumental)", "off vocal", "karaoke", "inst.", "伴奏", "カラオケ"…: a
// version of the song without the singing.
BOOL YTMULyricsTitleIsInstrumentalVersion(NSString *title);
// The words that name a version of a song: remix, live, cover, ver., TV size,
// カバー… Any of them anywhere in the title.
BOOL YTMULyricsTitleMentionsVersion(NSString *title);
// The title names a version in a bracket or after a dash ("Hana (Pelto &
// Riri Remix)", "Blue - Live"); words of the title itself ("Live Tomorrow",
// "Cover the Sky") do not.
BOOL YTMULyricsTitleNamesVersion(NSString *title);
// The candidate names a version and none of the searched titles mentions
// one: a remix or a cover where the song itself was searched for.
BOOL YTMULyricsTitleIsUnaskedVersion(NSString *candidate, NSArray<NSString *> *searched);
NSArray<NSString *> *YTMULyricsSplitArtists(NSString *artist, NSArray<NSString *> *_Nullable tags);
NSString *YTMULyricsStripSearchNoise(NSString *value);
NSString *YTMULyricsEncodeQuery(NSString *value);
// How long a rate-limited answer asks to be left alone: its Retry-After,
// either seconds ("120") or an HTTP date, else `fallback`; at most `cap`.
NSTimeInterval YTMULyricsRetryAfter(NSURLResponse *_Nullable response, NSTimeInterval fallback, NSTimeInterval cap);
NSString *YTMULyricsJSONStringFromObject(id object);
id _Nullable YTMULyricsJSONValueAtPath(id _Nullable object, NSArray *path);
NSDictionary *_Nullable YTMULyricsJSONDictionaryAtPath(id _Nullable object, NSArray *path);
NSArray *_Nullable YTMULyricsJSONArrayAtPath(id _Nullable object, NSArray *path);
NSString *_Nullable YTMULyricsJSONStringAtPath(id _Nullable object, NSArray *path);
NSNumber *_Nullable YTMULyricsJSONNumberAtPath(id _Nullable object, NSArray *path);

NS_ASSUME_NONNULL_END
