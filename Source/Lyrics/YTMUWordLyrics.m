#import "YTMUWordLyrics.h"
#include <math.h>

static NSString *YTMUWordLyricsTimeString(NSTimeInterval timeInMs) {
    NSInteger totalMs = MAX(0, (NSInteger)llround(timeInMs));
    return [NSString stringWithFormat:@"%02ld:%02ld.%02ld",
            (long)(totalMs / 60000), (long)((totalMs % 60000) / 1000), (long)((totalMs % 1000) / 10)];
}

// A non-negative decimal with nothing around it.
static BOOL YTMUWordLyricsScanNumber(NSString *text, double *out) {
    if (!text.length) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"0123456789."];
    if ([text rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) return NO;
    NSScanner *scanner = [NSScanner scannerWithString:text];
    double value = 0;
    if (![scanner scanDouble:&value] || !scanner.isAtEnd || !isfinite(value)) return NO;
    *out = value;
    return YES;
}

NSTimeInterval YTMUWordLyricsParseTime(NSString *value) {
    NSString *v = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!v.length) return NAN;
    // Offset form: a number and a unit.
    NSArray<NSArray *> *units = @[@[@"ms", @1.0], @[@"s", @1000.0], @[@"m", @60000.0], @[@"h", @3600000.0]];
    for (NSArray *unit in units) {
        NSString *suffix = unit[0];
        if (![v hasSuffix:suffix]) continue;
        double number = 0;
        if (!YTMUWordLyricsScanNumber([v substringToIndex:v.length - suffix.length], &number)) return NAN;
        return number * [unit[1] doubleValue];
    }
    // Clock form: [[h:]m:]s[.fraction]; a bare number is seconds.
    NSArray<NSString *> *parts = [v componentsSeparatedByString:@":"];
    if (parts.count > 3) return NAN;
    double seconds = 0;
    for (NSUInteger i = 0; i < parts.count; i++) {
        double number = 0;
        if (!YTMUWordLyricsScanNumber(parts[i], &number)) return NAN;
        if (i + 1 < parts.count && [parts[i] containsString:@"."]) return NAN;
        seconds = seconds * 60 + number;
    }
    return seconds * 1000.0;
}

#pragma mark - TTML

@interface YTMUTTMLSpan : NSObject
@property (nonatomic) BOOL skipped;          // has a role: background vocals, translation, …
@property (nonatomic) BOOL timed;            // a word of the lead line
@property (nonatomic) BOOL hasTimedChild;    // syllables inside: they are the words
@property (nonatomic) NSTimeInterval startMs;
@property (nonatomic) NSTimeInterval endMs;
@property (nonatomic) NSUInteger location;
@end
@implementation YTMUTTMLSpan
@end

@interface YTMUTTMLReader : NSObject <NSXMLParserDelegate>
@property (nonatomic, strong) NSMutableArray<YTMULyricLine *> *lines;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *lineEnds;
@property (nonatomic, strong) NSMutableArray<NSString *> *untimedTexts;
@property (nonatomic) BOOL inBody;
@property (nonatomic) BOOL inLine;
@property (nonatomic) NSInteger skipDepth;
@property (nonatomic, strong) NSMutableArray<YTMUTTMLSpan *> *spans;
@property (nonatomic, strong) NSMutableString *text;
@property (nonatomic, strong) NSMutableArray<YTMULyricWord *> *words;
@property (nonatomic) NSTimeInterval lineBegin;
@property (nonatomic) NSTimeInterval lineEnd;
@end

@implementation YTMUTTMLReader

- (instancetype)init {
    self = [super init];
    if (self) {
        _lines = [NSMutableArray array];
        _lineEnds = [NSMutableArray array];
        _untimedTexts = [NSMutableArray array];
        _spans = [NSMutableArray array];
    }
    return self;
}

static NSString *YTMUTTMLLocalName(NSString *name) {
    NSRange colon = [name rangeOfString:@":" options:NSBackwardsSearch];
    return colon.location == NSNotFound ? name : [name substringFromIndex:colon.location + 1];
}

static NSString *YTMUTTMLAttribute(NSDictionary<NSString *, NSString *> *attributes, NSString *localName) {
    for (NSString *key in attributes) {
        if ([YTMUTTMLLocalName(key) isEqualToString:localName]) return attributes[key];
    }
    return nil;
}

// Whitespace runs become one space, and a line never starts with one, so the
// word ranges recorded while reading are already the final ones.
- (void)appendText:(NSString *)string {
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger i = 0;
    while (i < string.length) {
        NSRange gap = [string rangeOfCharacterFromSet:space options:0 range:NSMakeRange(i, string.length - i)];
        NSUInteger end = gap.location == NSNotFound ? string.length : gap.location;
        if (end > i) [self.text appendString:[string substringWithRange:NSMakeRange(i, end - i)]];
        if (gap.location == NSNotFound) break;
        if (self.text.length && [self.text characterAtIndex:self.text.length - 1] != ' ') [self.text appendString:@" "];
        i = NSMaxRange(gap);
    }
}

- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)elementName namespaceURI:(NSString *)namespaceURI qualifiedName:(NSString *)qName attributes:(NSDictionary<NSString *, NSString *> *)attributes {
    NSString *name = YTMUTTMLLocalName(elementName);
    if ([name isEqualToString:@"body"]) {
        self.inBody = YES;
    } else if ([name isEqualToString:@"p"] && self.inBody) {
        self.inLine = YES;
        self.skipDepth = 0;
        [self.spans removeAllObjects];
        self.text = [NSMutableString string];
        self.words = [NSMutableArray array];
        self.lineBegin = YTMUWordLyricsParseTime(YTMUTTMLAttribute(attributes, @"begin"));
        self.lineEnd = YTMUWordLyricsParseTime(YTMUTTMLAttribute(attributes, @"end"));
    } else if ([name isEqualToString:@"span"] && self.inLine) {
        YTMUTTMLSpan *span = [[YTMUTTMLSpan alloc] init];
        span.skipped = YTMUTTMLAttribute(attributes, @"role").length > 0;
        span.startMs = YTMUWordLyricsParseTime(YTMUTTMLAttribute(attributes, @"begin"));
        span.endMs = YTMUWordLyricsParseTime(YTMUTTMLAttribute(attributes, @"end"));
        span.timed = !span.skipped && self.skipDepth == 0 && isfinite(span.startMs);
        span.location = self.text.length;
        if (span.skipped) self.skipDepth += 1;
        [self.spans addObject:span];
    } else if ([name isEqualToString:@"br"] && self.inLine && self.skipDepth == 0) {
        [self appendText:@" "];
    }
}

- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)string {
    if (self.inLine && self.skipDepth == 0) [self appendText:string];
}

- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)elementName namespaceURI:(NSString *)namespaceURI qualifiedName:(NSString *)qName {
    NSString *name = YTMUTTMLLocalName(elementName);
    if ([name isEqualToString:@"span"] && self.inLine && self.spans.count) {
        YTMUTTMLSpan *span = self.spans.lastObject;
        [self.spans removeLastObject];
        if (span.skipped) {
            self.skipDepth = MAX(0, self.skipDepth - 1);
            return;
        }
        if (!span.timed || span.hasTimedChild) return;
        NSUInteger location = span.location;
        // A space the line already ended with belongs before the word.
        if (location < self.text.length && [self.text characterAtIndex:location] == ' ') location += 1;
        if (self.text.length <= location) return;
        NSTimeInterval end = isfinite(span.endMs) && span.endMs >= span.startMs ? span.endMs : span.startMs;
        [self.words addObject:[YTMULyricWord wordWithRange:NSMakeRange(location, self.text.length - location)
                                                   startMs:span.startMs
                                                     endMs:end]];
        for (YTMUTTMLSpan *parent in self.spans) {
            if (parent.timed) parent.hasTimedChild = YES;
        }
    } else if ([name isEqualToString:@"p"] && self.inLine) {
        self.inLine = NO;
        [self finishLine];
    } else if ([name isEqualToString:@"body"]) {
        self.inBody = NO;
    }
}

- (void)finishLine {
    NSMutableString *text = self.text;
    while (text.length && [text characterAtIndex:text.length - 1] == ' ') [text deleteCharactersInRange:NSMakeRange(text.length - 1, 1)];
    if (!text.length) return;
    NSMutableArray<YTMULyricWord *> *words = [NSMutableArray array];
    for (YTMULyricWord *word in self.words) {
        if (word.range.location >= text.length) continue;
        NSUInteger length = MIN(word.range.length, text.length - word.range.location);
        while (length && [text characterAtIndex:word.range.location + length - 1] == ' ') length -= 1;
        if (!length) continue;
        [words addObject:[YTMULyricWord wordWithRange:NSMakeRange(word.range.location, length) startMs:word.startMs endMs:word.endMs]];
    }
    [words sortUsingComparator:^NSComparisonResult(YTMULyricWord *a, YTMULyricWord *b) {
        return a.range.location < b.range.location ? NSOrderedAscending : (a.range.location > b.range.location ? NSOrderedDescending : NSOrderedSame);
    }];
    NSTimeInterval begin = self.lineBegin;
    if (!isfinite(begin)) {
        for (YTMULyricWord *word in words) begin = isfinite(begin) ? MIN(begin, word.startMs) : word.startMs;
    }
    if (!isfinite(begin)) {
        [self.untimedTexts addObject:[text copy]];
        return;
    }
    NSTimeInterval end = isfinite(self.lineEnd) ? self.lineEnd : begin;
    for (YTMULyricWord *word in words) end = MAX(end, word.endMs);
    YTMULyricLine *line = [YTMULyricLine lineWithTime:YTMUWordLyricsTimeString(begin) timeInMs:begin durationMs:0 text:[text copy]];
    line.words = words;
    [self.lines addObject:line];
    [self.lineEnds addObject:@(end)];
}

@end

NSArray<YTMULyricLine *> *YTMUWordLyricsLinesFromTTML(NSString *ttml, NSArray<NSString *> **untimedTexts) {
    if (untimedTexts) *untimedTexts = @[];
    NSData *data = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return @[];
    YTMUTTMLReader *reader = [[YTMUTTMLReader alloc] init];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:data];
    parser.delegate = reader;
    parser.shouldProcessNamespaces = NO;
    parser.shouldResolveExternalEntities = NO;
    [parser parse];   // a malformed tail still leaves the lines read before it

    NSMutableArray<NSNumber *> *order = [NSMutableArray array];
    for (NSUInteger i = 0; i < reader.lines.count; i++) [order addObject:@(i)];
    [order sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        NSTimeInterval ta = reader.lines[a.unsignedIntegerValue].timeInMs;
        NSTimeInterval tb = reader.lines[b.unsignedIntegerValue].timeInMs;
        if (ta != tb) return ta < tb ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];
    NSMutableArray<YTMULyricLine *> *lines = [NSMutableArray arrayWithCapacity:order.count];
    for (NSUInteger i = 0; i < order.count; i++) {
        NSUInteger index = order[i].unsignedIntegerValue;
        YTMULyricLine *line = reader.lines[index];
        if (i + 1 < order.count) {
            line.durationMs = MAX(0, reader.lines[order[i + 1].unsignedIntegerValue].timeInMs - line.timeInMs);
        } else {
            NSTimeInterval end = reader.lineEnds[index].doubleValue;
            line.durationMs = end > line.timeInMs ? end - line.timeInMs : 3500;
        }
        [lines addObject:line];
    }
    if (lines.count && lines.firstObject.timeInMs > 300) {
        [lines insertObject:[YTMULyricLine lineWithTime:@"00:00.00" timeInMs:0 durationMs:lines.firstObject.timeInMs text:@""] atIndex:0];
    }
    if (!lines.count && untimedTexts) *untimedTexts = [reader.untimedTexts copy];
    return lines;
}

#pragma mark - NetEase yrc

// `text` trimmed, its words' ranges moved with it (and cut back to their
// non-space characters); nil when nothing is left.
static YTMULyricLine *YTMUWordLyricsTrimmedLine(NSString *text, NSArray<YTMULyricWord *> *words,
                                                NSTimeInterval start, NSTimeInterval duration) {
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger lead = 0;
    while (lead < text.length && [space characterIsMember:[text characterAtIndex:lead]]) lead += 1;
    NSUInteger tail = text.length;
    while (tail > lead && [space characterIsMember:[text characterAtIndex:tail - 1]]) tail -= 1;
    if (tail <= lead) return nil;
    NSString *trimmed = [text substringWithRange:NSMakeRange(lead, tail - lead)];
    NSMutableArray<YTMULyricWord *> *kept = [NSMutableArray array];
    for (YTMULyricWord *word in words) {
        NSUInteger from = MAX(word.range.location, lead);
        NSUInteger to = MIN(NSMaxRange(word.range), tail);
        while (from < to && [space characterIsMember:[text characterAtIndex:from]]) from += 1;
        while (to > from && [space characterIsMember:[text characterAtIndex:to - 1]]) to -= 1;
        if (to <= from) continue;
        [kept addObject:[YTMULyricWord wordWithRange:NSMakeRange(from - lead, to - from) startMs:word.startMs endMs:word.endMs]];
    }
    YTMULyricLine *line = [YTMULyricLine lineWithTime:YTMUWordLyricsTimeString(start) timeInMs:start durationMs:duration text:trimmed];
    line.words = kept;
    return line;
}

NSArray<YTMULyricLine *> *YTMUWordLyricsLinesFromNetEaseYRC(NSString *yrc) {
    if (!yrc.length) return @[];
    NSRegularExpression *header = YTMULyricsCachedRegex(@"^\\[(\\d+),(\\d+)\\](.*)$", 0);
    NSRegularExpression *token = YTMULyricsCachedRegex(@"\\((\\d+),(\\d+),-?\\d+\\)", 0);
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSMutableArray<YTMULyricLine *> *lines = [NSMutableArray array];
    for (NSString *raw in [yrc componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *row = [raw stringByTrimmingCharactersInSet:space];
        if (!row.length || [row hasPrefix:@"{"]) continue;
        NSTextCheckingResult *match = [header firstMatchInString:row options:0 range:NSMakeRange(0, row.length)];
        if (!match) continue;
        NSTimeInterval start = [[row substringWithRange:[match rangeAtIndex:1]] doubleValue];
        NSTimeInterval duration = [[row substringWithRange:[match rangeAtIndex:2]] doubleValue];
        NSString *rest = [row substringWithRange:[match rangeAtIndex:3]];

        NSMutableString *text = [NSMutableString string];
        NSMutableArray<YTMULyricWord *> *words = [NSMutableArray array];
        NSArray<NSTextCheckingResult *> *tokens = [token matchesInString:rest options:0 range:NSMakeRange(0, rest.length)];
        NSUInteger cursor = 0;
        for (NSUInteger i = 0; i < tokens.count; i++) {
            NSTextCheckingResult *t = tokens[i];
            if (t.range.location > cursor) [text appendString:[rest substringWithRange:NSMakeRange(cursor, t.range.location - cursor)]];
            NSUInteger textStart = NSMaxRange(t.range);
            NSUInteger textEnd = i + 1 < tokens.count ? tokens[i + 1].range.location : rest.length;
            NSString *wordText = [rest substringWithRange:NSMakeRange(textStart, textEnd - textStart)];
            NSTimeInterval wordStart = [[rest substringWithRange:[t rangeAtIndex:1]] doubleValue];
            NSTimeInterval wordDuration = [[rest substringWithRange:[t rangeAtIndex:2]] doubleValue];
            if (wordText.length) {
                [words addObject:[YTMULyricWord wordWithRange:NSMakeRange(text.length, wordText.length)
                                                      startMs:wordStart
                                                        endMs:wordStart + wordDuration]];
                [text appendString:wordText];
            }
            cursor = textEnd;
        }
        if (!tokens.count) [text appendString:rest];

        YTMULyricLine *line = YTMUWordLyricsTrimmedLine(text, words, start, duration);
        if (line) [lines addObject:line];
    }
    return lines;
}

#pragma mark - Musixmatch richsync

// Musixmatch's richsync body is a JSON array with one object per line:
// {"ts": start s, "te": end s, "x": text, "l": [{"c": chunk, "o": offset s
// from ts}, …]}, the chunks spelling out the text — words and the spaces
// between them. A chunk runs until the next one starts, the last until te.
NSArray<YTMULyricLine *> *YTMUWordLyricsLinesFromMusixmatchRichsync(NSString *richsync) {
    NSData *data = [richsync dataUsingEncoding:NSUTF8StringEncoding];
    id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![json isKindOfClass:[NSArray class]]) return @[];
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSMutableArray<YTMULyricLine *> *lines = [NSMutableArray array];
    for (id row in (NSArray *)json) {
        if (![row isKindOfClass:[NSDictionary class]]) continue;
        id ts = row[@"ts"], te = row[@"te"];
        if (![ts isKindOfClass:[NSNumber class]]) continue;
        NSTimeInterval start = [ts doubleValue] * 1000.0;
        NSTimeInterval end = [te isKindOfClass:[NSNumber class]] ? [te doubleValue] * 1000.0 : start;
        if (!isfinite(start) || start < 0) continue;

        NSMutableString *text = [NSMutableString string];
        NSMutableArray<YTMULyricWord *> *words = [NSMutableArray array];
        NSArray *chunks = [row[@"l"] isKindOfClass:[NSArray class]] ? row[@"l"] : @[];
        for (NSUInteger i = 0; i < chunks.count; i++) {
            NSDictionary *chunk = [chunks[i] isKindOfClass:[NSDictionary class]] ? chunks[i] : nil;
            NSString *c = [chunk[@"c"] isKindOfClass:[NSString class]] ? chunk[@"c"] : @"";
            if (!c.length) continue;
            NSTimeInterval wordStart = start + ([chunk[@"o"] isKindOfClass:[NSNumber class]] ? [chunk[@"o"] doubleValue] * 1000.0 : 0);
            NSTimeInterval wordEnd = end;
            for (NSUInteger j = i + 1; j < chunks.count; j++) {
                NSDictionary *next = [chunks[j] isKindOfClass:[NSDictionary class]] ? chunks[j] : nil;
                if ([next[@"o"] isKindOfClass:[NSNumber class]]) { wordEnd = start + [next[@"o"] doubleValue] * 1000.0; break; }
            }
            if ([c stringByTrimmingCharactersInSet:space].length) {
                [words addObject:[YTMULyricWord wordWithRange:NSMakeRange(text.length, c.length)
                                                      startMs:wordStart
                                                        endMs:MAX(wordStart, wordEnd)]];
            }
            [text appendString:c];
        }
        if (!text.length && [row[@"x"] isKindOfClass:[NSString class]]) [text appendString:row[@"x"]];
        YTMULyricLine *line = YTMUWordLyricsTrimmedLine(text, words, start, MAX(0, end - start));
        if (line) [lines addObject:line];
    }
    [lines sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(YTMULyricLine *a, YTMULyricLine *b) {
        if (a.timeInMs == b.timeInMs) return NSOrderedSame;
        return a.timeInMs < b.timeInMs ? NSOrderedAscending : NSOrderedDescending;
    }];
    // LRC meaning: a line lasts until the next one starts.
    for (NSUInteger i = 0; i + 1 < lines.count; i++) {
        lines[i].durationMs = MAX(0, lines[i + 1].timeInMs - lines[i].timeInMs);
    }
    if (lines.count && lines.firstObject.timeInMs > 300) {
        [lines insertObject:[YTMULyricLine lineWithTime:@"00:00.00" timeInMs:0 durationMs:lines.firstObject.timeInMs text:@""] atIndex:0];
    }
    return lines;
}

#pragma mark - Attaching

// The positions of a text's non-whitespace characters, and those characters.
static NSString *YTMUWordLyricsCompact(NSString *text, NSMutableArray<NSNumber *> *positions) {
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (NSUInteger i = 0; i < text.length; i++) {
        if (![space characterIsMember:[text characterAtIndex:i]]) [positions addObject:@(i)];
    }
    return [[text componentsSeparatedByCharactersInSet:space] componentsJoinedByString:@""];
}

static NSArray<YTMULyricWord *> *YTMUWordLyricsMapWords(YTMULyricLine *from, YTMULyricLine *to) {
    NSMutableArray<NSNumber *> *fromPositions = [NSMutableArray array];
    NSMutableArray<NSNumber *> *toPositions = [NSMutableArray array];
    NSString *fromCompact = YTMUWordLyricsCompact(from.text ?: @"", fromPositions);
    NSString *toCompact = YTMUWordLyricsCompact(to.text ?: @"", toPositions);
    if (!fromCompact.length || fromCompact.length != toCompact.length ||
        [fromCompact caseInsensitiveCompare:toCompact] != NSOrderedSame) return nil;
    // compact index of each original position in `from`
    NSMutableArray<YTMULyricWord *> *words = [NSMutableArray array];
    NSUInteger compactIndex = 0;
    for (YTMULyricWord *word in from.words) {
        while (compactIndex < fromPositions.count && fromPositions[compactIndex].unsignedIntegerValue < word.range.location) compactIndex += 1;
        NSUInteger first = compactIndex;
        NSUInteger last = first;
        while (last < fromPositions.count && fromPositions[last].unsignedIntegerValue < NSMaxRange(word.range)) last += 1;
        if (last == first) continue;   // a word of only spaces
        NSUInteger start = toPositions[first].unsignedIntegerValue;
        NSUInteger end = toPositions[last - 1].unsignedIntegerValue + 1;
        [words addObject:[YTMULyricWord wordWithRange:NSMakeRange(start, end - start) startMs:word.startMs endMs:word.endMs]];
        compactIndex = last;
    }
    return words;
}

// YTMUWordLyricsAttach, also noting for each line the index into `timed` of
// the line it took its words from (NSNotFound for none).
static NSArray<YTMULyricLine *> *YTMUWordLyricsAttachNoting(NSArray<YTMULyricLine *> *lines, NSArray<YTMULyricLine *> *timed,
                                                            NSMutableArray<NSNumber *> *partners) {
    NSMutableArray<YTMULyricLine *> *out = [NSMutableArray arrayWithCapacity:lines.count];
    NSMutableIndexSet *claimed = [NSMutableIndexSet indexSet];
    for (YTMULyricLine *line in lines) {
        YTMULyricLine *copy = [line copy];
        NSUInteger best = NSNotFound;
        NSTimeInterval bestDelta = 5000.0;
        NSArray<YTMULyricWord *> *bestWords = nil;
        for (NSUInteger i = 0; i < timed.count; i++) {
            if ([claimed containsIndex:i] || !timed[i].words.count) continue;
            NSTimeInterval delta = fabs(timed[i].timeInMs - line.timeInMs);
            if (delta > bestDelta) continue;
            NSArray<YTMULyricWord *> *words = YTMUWordLyricsMapWords(timed[i], line);
            if (!words.count) continue;
            best = i;
            bestDelta = delta;
            bestWords = words;
        }
        if (best != NSNotFound) {
            [claimed addIndex:best];
            copy.words = bestWords;
        }
        [partners addObject:@(best)];
        [out addObject:copy];
    }
    return out;
}

NSArray<YTMULyricLine *> *YTMUWordLyricsAttach(NSArray<YTMULyricLine *> *lines, NSArray<YTMULyricLine *> *timed) {
    return YTMUWordLyricsAttachNoting(lines, timed, [NSMutableArray array]);
}

NSArray<YTMULyricLine *> *YTMUWordLyricsBorrow(NSArray<YTMULyricLine *> *lines,
                                               NSArray<NSArray<YTMULyricLine *> *> *timedSets,
                                               NSUInteger *chosen) {
    NSArray<YTMULyricLine *> *best = nil;
    NSArray<NSNumber *> *bestPartners = nil;
    NSUInteger bestIndex = NSNotFound, bestCount = 0;
    for (NSUInteger i = 0; i < timedSets.count; i++) {
        if (!timedSets[i].count) continue;
        NSMutableArray<NSNumber *> *partners = [NSMutableArray array];
        NSArray<YTMULyricLine *> *attached = YTMUWordLyricsAttachNoting(lines, timedSets[i], partners);
        NSUInteger count = 0;
        for (YTMULyricLine *line in attached) {
            if (line.words.count) count++;
        }
        if (count > bestCount) {
            best = attached;
            bestPartners = partners;
            bestIndex = i;
            bestCount = count;
        }
    }
    if (chosen) *chosen = bestIndex;
    if (!best) {
        NSMutableArray<YTMULyricLine *> *copies = [NSMutableArray arrayWithCapacity:lines.count];
        for (YTMULyricLine *line in lines) [copies addObject:[line copy]];
        return copies;
    }
    // How much later the other source starts its matched lines than these
    // (the median, so one odd line doesn't move the rest).
    NSArray<YTMULyricLine *> *timed = timedSets[bestIndex];
    NSMutableArray<NSNumber *> *offsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < best.count; i++) {
        NSUInteger partner = bestPartners[i].unsignedIntegerValue;
        if (partner != NSNotFound) [offsets addObject:@(timed[partner].timeInMs - lines[i].timeInMs)];
    }
    [offsets sortUsingSelector:@selector(compare:)];
    NSUInteger middle = offsets.count / 2;
    NSTimeInterval offset = offsets.count % 2 ? offsets[middle].doubleValue
                                              : (offsets[middle - 1].doubleValue + offsets[middle].doubleValue) / 2.0;
    if (offset == 0) return best;
    for (YTMULyricLine *line in best) {
        NSMutableArray<YTMULyricWord *> *moved = [NSMutableArray arrayWithCapacity:line.words.count];
        for (YTMULyricWord *word in line.words) {
            [moved addObject:[YTMULyricWord wordWithRange:word.range startMs:word.startMs - offset endMs:word.endMs - offset]];
        }
        line.words = moved;
    }
    return best;
}

#pragma mark - Fill

NSArray<YTMULyricLine *> *YTMUWordLyricsAttachBest(NSArray<YTMULyricLine *> *lines,
                                                   NSArray<NSArray<YTMULyricLine *> *> *timedSets,
                                                   NSUInteger *chosen) {
    NSArray<YTMULyricLine *> *best = nil;
    NSUInteger bestIndex = NSNotFound, bestCount = 0;
    for (NSUInteger i = 0; i < timedSets.count; i++) {
        if (!timedSets[i].count) continue;
        NSArray<YTMULyricLine *> *attached = YTMUWordLyricsAttach(lines, timedSets[i]);
        NSUInteger count = 0;
        for (YTMULyricLine *line in attached) {
            if (line.words.count) count++;
        }
        if (count > bestCount) {
            best = attached;
            bestIndex = i;
            bestCount = count;
        }
    }
    if (chosen) *chosen = bestIndex;
    if (best) return best;
    NSMutableArray<YTMULyricLine *> *copies = [NSMutableArray arrayWithCapacity:lines.count];
    for (YTMULyricLine *line in lines) [copies addObject:[line copy]];
    return copies;
}

CGFloat YTMULyricWordsFill(NSArray<YTMULyricWord *> *words, NSUInteger textLength, NSTimeInterval timeMs) {
    if (!textLength || !words.count) return 1.0;
    NSTimeInterval lastEnd = 0;
    for (YTMULyricWord *word in words) lastEnd = MAX(lastEnd, word.endMs);
    if (timeMs >= lastEnd) return 1.0;
    double lit = 0;
    for (YTMULyricWord *word in words) {
        if (timeMs < word.startMs) break;
        if (timeMs >= word.endMs || word.endMs <= word.startMs) {
            lit = NSMaxRange(word.range);
            continue;
        }
        lit = word.range.location + word.range.length * (timeMs - word.startMs) / (word.endMs - word.startMs);
        break;
    }
    return (CGFloat)MIN(1.0, MAX(0.0, lit / (double)textLength));
}
