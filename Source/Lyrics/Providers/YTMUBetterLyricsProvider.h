#import <Foundation/Foundation.h>
#import "../YTMULyricsTypes.h"

// BetterLyrics (api.betterlyrics.org): Apple Music-style TTML, mostly timed
// word by word. Without an API key it only answers songs it has cached
// (401 otherwise), so a refusal is an ordinary miss.
@interface YTMUBetterLyricsProvider : NSObject <YTMULyricsProvider>
// Where the API lives; host tests point it at a local server.
@property (nonatomic, copy) NSString *endpointBaseURL;
@end
