#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "YTMULyricsTypes.h"

NS_ASSUME_NONNULL_BEGIN

// Word-timed lyrics: the formats that time single words, and how much of a
// line has been sung at a given moment. The karaoke fill lights a line from
// these timings only; a line without them lights whole.

// A TTML time expression in ms: "18.893", "1:02.5", "1:02:03.4", "12.5s",
// "500ms", "1.5m", "1h". NAN for anything else.
NSTimeInterval YTMUWordLyricsParseTime(NSString *_Nullable value);

// The lines of a TTML document (Apple Music style, as BetterLyrics and Unison
// serve it): each <p> of the body is a line, each timed <span> in it a word.
// Spans with a role (background vocals, translations, pronunciations) are
// left out. Lines come sorted, timed like LRC lines (durationMs runs to the
// next line) and, like the LRC parser's, behind an empty line when the first
// one starts late. A document whose lines carry no times returns no lines
// and hands their texts back through `untimedTexts`.
NSArray<YTMULyricLine *> *YTMUWordLyricsLinesFromTTML(NSString *_Nullable ttml,
                                                      NSArray<NSString *> *_Nullable *_Nullable untimedTexts);

// The lines of NetEase's word-timed "yrc" lyrics:
// "[lineStart,lineDuration](wordStart,wordDuration,0)word(…)word", in ms.
// The JSON credit lines it opens with are skipped.
NSArray<YTMULyricLine *> *YTMUWordLyricsLinesFromNetEaseYRC(NSString *_Nullable yrc);

// The lines of Musixmatch's word-timed "richsync" body: a JSON array of
// {"ts", "te", "x", "l": [{"c", "o"}]} lines, times in seconds, each chunk's
// offset counted from its line's start. Timed like LRC lines, behind an empty
// line when the first one starts late.
NSArray<YTMULyricLine *> *YTMUWordLyricsLinesFromMusixmatchRichsync(NSString *_Nullable richsync);

// Copies of `lines` carrying the words of `timed`: a line takes them from the
// unclaimed timed line with the same text (whitespace and case aside) that
// starts nearest to it, within 5 s. A line with no such partner keeps none.
NSArray<YTMULyricLine *> *YTMUWordLyricsAttach(NSArray<YTMULyricLine *> *lines,
                                               NSArray<YTMULyricLine *> *timed);

// YTMUWordLyricsAttach with whichever of `timedSets` times the most lines
// (the earlier set on a tie); `chosen` is that set's index, NSNotFound (and
// plain copies of `lines`) when none times any.
NSArray<YTMULyricLine *> *YTMUWordLyricsAttachBest(NSArray<YTMULyricLine *> *lines,
                                                   NSArray<NSArray<YTMULyricLine *> *> *timedSets,
                                                   NSUInteger *_Nullable chosen);

// For lyrics of the same song from another source: YTMUWordLyricsAttachBest,
// with the borrowed words moved by how much later (or earlier) that source
// starts the lines it matched than `lines` do — the median over those lines
// — so they follow these lines' timing: two sources' timings of one song are
// often a constant apart (a longer intro, another upload). Lines without a
// partner of the same text within 5 s keep no words.
NSArray<YTMULyricLine *> *YTMUWordLyricsBorrow(NSArray<YTMULyricLine *> *lines,
                                               NSArray<NSArray<YTMULyricLine *> *> *timedSets,
                                               NSUInteger *_Nullable chosen);

// How much of a line of `textLength` characters has been sung at `timeMs`,
// 0…1: every finished word, the word being sung in proportion to its time,
// and the whole line (trailing punctuation too) once the last word ends.
// 1 when there are no words to go by.
CGFloat YTMULyricWordsFill(NSArray<YTMULyricWord *> *_Nullable words, NSUInteger textLength, NSTimeInterval timeMs);

NS_ASSUME_NONNULL_END
