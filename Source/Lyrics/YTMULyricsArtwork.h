#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// High-resolution cover art for the wide lyrics panel. The lock-screen
// artwork YouTube Music publishes is small; the player response carries the
// real thumbnail URLs, and Google's image CDN serves any size of them.

// The same thumbnail at `pixels` × `pixels`: rewrites the `w…-h…` or `s…`
// size segment of a googleusercontent URL. Other hosts (i.ytimg.com video
// stills) come back unchanged. nil for anything that is not an http(s) URL.
NSURL *_Nullable YTMULyricsArtworkResizedURL(NSString *_Nullable urlString, NSUInteger pixels);

// Largest thumbnail URL of the player's current video, read through the
// exception-free KVC helpers; nil when the player or its response is gone.
NSString *_Nullable YTMULyricsArtworkThumbnailURLForPlayer(id _Nullable playerViewController);

// A soft, low-detail version of `image` for a full-screen backdrop: shrunk
// to 48 × 48 and box-blurred (≈ Gaussian), for an image view to stretch.
// nil for nil.
UIImage *_Nullable YTMULyricsBlurredBackdropImage(UIImage *_Nullable image);

// Mean luminance of an image, 0 (black) … 1 (white). The panel dims a pale
// backdrop more so white lyrics stay readable on it.
CGFloat YTMULyricsImageAverageLuminance(UIImage *image);

// The "Plain" backdrop: one colour that still belongs to the song. The
// cover's average colour, weighted toward its colourful pixels, at a
// brightness white lyrics read well on (a grey cover gives a dark grey).
// nil for nil.
UIColor *_Nullable YTMULyricsPlainBackdropColor(UIImage *_Nullable image);

// The "Animated" backdrop's moving parts: `count` soft round patches of
// colour, each cut from a different part of `backdrop` (the blurred cover),
// fading to transparent at the rim; alternately lightened and darkened a
// little so the motion shows even on a cover of one colour. Empty for nil.
NSArray<UIImage *> *YTMULyricsBackdropBlobImages(UIImage *_Nullable backdrop, NSUInteger count);

@interface YTMULyricsArtworkLoader : NSObject
+ (instancetype)sharedLoader;   // 12 images, decoded at up to 1400 px
// A loader of its own (the queue's thumbnails): keeps `limit` images,
// each decoded at most `maxPixelSize` on its longer side.
- (instancetype)initWithCacheLimit:(NSUInteger)limit maxPixelSize:(CGFloat)maxPixelSize;
// Fetches `url` once per `cacheKey` (concurrent requests for the same key
// share one download), decodes it off the main thread and calls back on
// the main thread with the image, or nil on any failure. Cached images
// come back on the next run-loop turn without a request.
- (void)loadImageForKey:(NSString *)cacheKey url:(NSURL *)url completion:(void (^)(UIImage *_Nullable image))completion;
- (nullable UIImage *)cachedImageForKey:(NSString *)cacheKey;
- (void)removeAllCachedImages;
@property (nonatomic, readonly) NSUInteger requestCount;   // downloads started, for tests
@end

NS_ASSUME_NONNULL_END
