#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Synchronous output of the Tier 1 regex pipeline. The three fields
// are always non-nil but may equal the input if nothing was stripped.
@interface YTMUScrobbleCleanedMeta : NSObject
@property (nonatomic, copy) NSString *track;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *album;
@end

// Pure-static utility. Strips YouTube/YT-Music platform noise from
// track/artist/album strings before they get sent to last.fm and
// ListenBrainz. Design notes:
//
//   - "Platform noise" = [Official Music Video] / (Audio) / | Topic
//     etc. — wrapper text that indicates how the upload was framed
//     rather than the song itself.
//   - "Recording-version markers" — (Live) (Remaster) (Acoustic)
//     (Slowed + Reverb) etc. — are PRESERVED. Those usually do
//     correspond to a distinct release on the canonical service,
//     and collapsing them would mis-attribute listens.
//   - When the artist field is empty / the YouTube auto-channel
//     "X - Topic" / equal to a generic channel name, the cleaner
//     also tries to split "Artist – Title" out of the track string.
//
// Rule order matters; rules are applied sequentially via
// NSRegularExpression. References:
//   - pano-scrobbler MetadataUtils.kt (Kotlin port of WebScrobbler
//     filter rules)
//   - last.fm's own canonical-name conventions for English/CJK titles
@interface YTMUScrobbleTitleCleaner : NSObject

+ (YTMUScrobbleCleanedMeta *)cleanTrack:(nullable NSString *)track
                                 artist:(nullable NSString *)artist
                                  album:(nullable NSString *)album;

@end


// Artist name folded for "is this the same artist" comparisons: lowercase,
// separator variants (× ・ · 、 ,) mapped to "&", whitespace removed. Used
// by the cleaner's slash-suffix logic.
NSString *YTMUScrobbleNormalizeArtistForCompare(NSString *_Nullable artist);

NS_ASSUME_NONNULL_END
