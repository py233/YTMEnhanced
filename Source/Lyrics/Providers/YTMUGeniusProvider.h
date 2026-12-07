#import "../YTMULyricsTypes.h"

@interface YTMUGeniusProvider : NSObject <YTMULyricsProvider>
// https://genius.com; the host tests point it at a local server.
@property (nonatomic, copy) NSString *endpointBaseURL;
@end
