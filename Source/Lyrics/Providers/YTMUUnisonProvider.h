#import <Foundation/Foundation.h>
#import "../YTMULyricsTypes.h"

// Unison (unison.betterlyrics.org): a public, community-built database of
// synced lyrics, looked up by YouTube video id (and by song and artist when
// the video is not in it). Entries are often timed word by word (TTML).
@interface YTMUUnisonProvider : NSObject <YTMULyricsProvider>
// Where the API lives; host tests point it at a local server.
@property (nonatomic, copy) NSString *endpointBaseURL;
@end
