#import "../YTMULyricsTypes.h"

@interface YTMUNetEaseProvider : NSObject <YTMULyricsProvider>
// Where the AMLL TTML DB (amll-dev/amll-ttml-db: community-made word-timed
// lyrics, CC0, filed by NetEase song id) is read from, in order: GitHub
// itself, then the jsDelivr CDN (which answers 403 for some files of so big a
// repository). The host tests point it at a local server.
@property (nonatomic, copy) NSArray<NSString *> *wordLibraryBaseURLs;
// Where the eapi requests go (https://interfacepc.music.163.com,
// api-enhanced's eapiDomain); the host tests point it at a local server.
@property (nonatomic, copy) NSString *endpointBaseURL;
@end
