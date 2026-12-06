#import "YTMULyricsArtwork.h"
#import "../Utils/YTMUKVC.h"

NSURL *YTMULyricsArtworkResizedURL(NSString *urlString, NSUInteger pixels) {
    if (![urlString isKindOfClass:[NSString class]] || !urlString.length || pixels == 0) return nil;
    NSURL *url = [NSURL URLWithString:urlString];
    NSString *scheme = url.scheme.lowercaseString;
    if (!url || !([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"]) || !url.host.length) return nil;

    NSString *host = url.host.lowercaseString;
    BOOL resizable = [host hasSuffix:@"googleusercontent.com"] || [host hasSuffix:@"ggpht.com"];
    if (!resizable) return url;

    // The size options follow the last '=' of the path: "=w544-h544-l90-rj",
    // "=s120-c-k-no". Only the size token changes; the rest (crop, format)
    // is kept as the app asked for it.
    NSRange equals = [urlString rangeOfString:@"=" options:NSBackwardsSearch];
    NSRange query = [urlString rangeOfString:@"?"];
    if (query.location != NSNotFound && (equals.location == NSNotFound || equals.location > query.location)) return url;
    NSString *size = [NSString stringWithFormat:@"w%lu-h%lu", (unsigned long)pixels, (unsigned long)pixels];
    if (equals.location == NSNotFound) {
        return [NSURL URLWithString:[urlString stringByAppendingFormat:@"=%@", size]] ?: url;
    }

    NSString *base = [urlString substringToIndex:equals.location + 1];
    NSString *options = [urlString substringFromIndex:equals.location + 1];
    NSMutableArray<NSString *> *tokens = [[options componentsSeparatedByString:@"-"] mutableCopy];
    BOOL replaced = NO;
    for (NSUInteger idx = 0; idx < tokens.count; idx++) {
        NSString *token = tokens[idx];
        BOOL numeric = token.length > 1 && [[token substringFromIndex:1] rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound;
        if (!numeric) continue;
        unichar head = [token characterAtIndex:0];
        if (head == 'w' && idx + 1 < tokens.count && [tokens[idx + 1] hasPrefix:@"h"]) {
            tokens[idx] = [NSString stringWithFormat:@"w%lu", (unsigned long)pixels];
            tokens[idx + 1] = [NSString stringWithFormat:@"h%lu", (unsigned long)pixels];
            replaced = YES;
            break;
        }
        if (head == 's') {
            tokens[idx] = [NSString stringWithFormat:@"s%lu", (unsigned long)pixels];
            replaced = YES;
            break;
        }
    }
    if (!replaced) [tokens insertObject:size atIndex:0];
    return [NSURL URLWithString:[base stringByAppendingString:[tokens componentsJoinedByString:@"-"]]] ?: url;
}

NSString *YTMULyricsArtworkThumbnailURLForPlayer(id playerViewController) {
    if (!playerViewController) return nil;
    id response = YTMUSafeValueForKey(playerViewController, @"playerResponse") ?: YTMUSafeValueForKey(playerViewController, @"contentPlayerResponse");
    id thumbnails = YTMUSafeValueForKeyPath(response, @"playerData.videoDetails.thumbnail.thumbnailsArray");
    if (![thumbnails isKindOfClass:[NSArray class]]) return nil;
    NSString *best = nil;
    double bestWidth = -1;
    for (id thumbnail in (NSArray *)thumbnails) {
        id urlValue = YTMUSafeValueForKey(thumbnail, @"URL") ?: YTMUSafeValueForKey(thumbnail, @"url");
        if (![urlValue isKindOfClass:[NSString class]] || ![(NSString *)urlValue length]) continue;
        id widthValue = YTMUSafeValueForKey(thumbnail, @"width");
        double width = [widthValue respondsToSelector:@selector(doubleValue)] ? [widthValue doubleValue] : 0;
        // Ties go to the later entry: the array is ordered small to large.
        if (width >= bestWidth) {
            bestWidth = width;
            best = urlValue;
        }
    }
    return best;
}

static UIImage *YTMULyricsRedraw(UIImage *image, CGSize size) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextSetInterpolationQuality(context.CGContext, kCGInterpolationHigh);
        CGSize source = image.size;
        CGFloat scale = MAX(size.width / MAX(1.0, source.width), size.height / MAX(1.0, source.height));
        CGSize drawn = CGSizeMake(source.width * scale, source.height * scale);
        [image drawInRect:CGRectMake((size.width - drawn.width) / 2.0, (size.height - drawn.height) / 2.0, drawn.width, drawn.height)];
    }];
}

// One horizontal or vertical box-blur pass over RGBA8 pixels, edges
// clamped. Three passes each way approximate a Gaussian.
static void YTMULyricsBoxBlurPass(const uint8_t *src, uint8_t *dst, size_t width, size_t height, size_t bytesPerRow, NSInteger radius, BOOL horizontal) {
    size_t lines = horizontal ? height : width;
    size_t length = horizontal ? width : height;
    NSInteger window = radius * 2 + 1;
    for (size_t line = 0; line < lines; line++) {
        for (size_t channel = 0; channel < 4; channel++) {
            #define YTMU_PIXEL(pos) (horizontal ? src[line * bytesPerRow + (size_t)(pos) * 4 + channel] \
                                                : src[(size_t)(pos) * bytesPerRow + line * 4 + channel])
            NSInteger sum = 0;
            for (NSInteger k = -radius; k <= radius; k++) {
                NSInteger pos = MIN(MAX(k, 0), (NSInteger)length - 1);
                sum += YTMU_PIXEL(pos);
            }
            for (size_t i = 0; i < length; i++) {
                size_t out = horizontal ? line * bytesPerRow + i * 4 + channel : i * bytesPerRow + line * 4 + channel;
                dst[out] = (uint8_t)(sum / window);
                NSInteger add = MIN((NSInteger)i + radius + 1, (NSInteger)length - 1);
                NSInteger drop = MAX((NSInteger)i - radius, 0);
                sum += YTMU_PIXEL(add) - YTMU_PIXEL(drop);
            }
            #undef YTMU_PIXEL
        }
    }
}

UIImage *YTMULyricsBlurredBackdropImage(UIImage *image) {
    if (!image || image.size.width < 1.0 || image.size.height < 1.0) return nil;
    // Shrink to a few dozen pixels, then blur those properly: what is left
    // is the cover's colour fields, which the image view stretches to the
    // screen with the GPU's filtering. Plain C, so no CoreImage / Accelerate
    // dependency, and a 48 × 48 blur costs well under a millisecond.
    const size_t side = 48;
    CGImageRef small = YTMULyricsRedraw(image, CGSizeMake(side, side)).CGImage;
    if (!small) return nil;
    const size_t bytesPerRow = side * 4;
    uint8_t *pixels = calloc(side * bytesPerRow, 1);
    uint8_t *scratch = calloc(side * bytesPerRow, 1);
    if (!pixels || !scratch) {
        free(pixels);
        free(scratch);
        return nil;
    }
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, side, side, 8, bytesPerRow, space,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) {
        free(pixels);
        free(scratch);
        return nil;
    }
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), small);
    for (NSInteger pass = 0; pass < 3; pass++) {
        YTMULyricsBoxBlurPass(pixels, scratch, side, side, bytesPerRow, 3, YES);
        YTMULyricsBoxBlurPass(scratch, pixels, side, side, bytesPerRow, 3, NO);
    }
    // Blurring greys colours out; push them back a little so the backdrop
    // carries the cover's hue the way Apple Music's does.
    for (size_t i = 0; i < side * side; i++) {
        uint8_t *px = pixels + i * 4;
        double luma = 0.299 * px[0] + 0.587 * px[1] + 0.114 * px[2];
        for (int c = 0; c < 3; c++) {
            double boosted = luma + (px[c] - luma) * 1.35;
            px[c] = (uint8_t)MIN((double)px[3], MAX(0.0, round(boosted)));
        }
    }
    CGImageRef blurred = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    free(pixels);
    free(scratch);
    if (!blurred) return nil;
    UIImage *result = [UIImage imageWithCGImage:blurred scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(blurred);
    return result;
}

CGFloat YTMULyricsImageAverageLuminance(UIImage *image) {
    CGImageRef cgImage = image.CGImage;
    if (!cgImage) return 0.0;
    // 8 × 8 is plenty for an average and costs nothing.
    enum { side = 8 };
    uint8_t pixels[side * side * 4];
    memset(pixels, 0, sizeof(pixels));
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, side, side, 8, side * 4, space,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) return 0.0;
    CGContextSetInterpolationQuality(context, kCGInterpolationMedium);
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), cgImage);
    CGContextRelease(context);
    double total = 0.0;
    for (size_t i = 0; i < side * side; i++) {
        const uint8_t *px = pixels + i * 4;
        total += (0.299 * px[0] + 0.587 * px[1] + 0.114 * px[2]) / 255.0;
    }
    return (CGFloat)(total / (double)(side * side));
}

UIColor *YTMULyricsPlainBackdropColor(UIImage *image) {
    CGImageRef cgImage = image.CGImage;
    if (!cgImage) return nil;
    enum { side = 12 };
    uint8_t pixels[side * side * 4];
    memset(pixels, 0, sizeof(pixels));
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, side, side, 8, side * 4, space,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) return nil;
    CGContextSetInterpolationQuality(context, kCGInterpolationMedium);
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), cgImage);
    CGContextRelease(context);
    // A plain average of a cover is mud; weight each pixel by how colourful
    // it is, so a red title on a grey photo gives a red.
    double r = 0.0, g = 0.0, b = 0.0, weights = 0.0;
    for (size_t i = 0; i < side * side; i++) {
        const uint8_t *px = pixels + i * 4;
        double pr = px[0] / 255.0, pg = px[1] / 255.0, pb = px[2] / 255.0;
        double maxC = MAX(pr, MAX(pg, pb)), minC = MIN(pr, MIN(pg, pb));
        double saturation = maxC > 0.0 ? (maxC - minC) / maxC : 0.0;
        double weight = 0.12 + saturation * saturation * 2.0 + (maxC < 0.08 ? -0.08 : 0.0);
        r += pr * weight; g += pg * weight; b += pb * weight; weights += weight;
    }
    if (weights <= 0.0) return [UIColor colorWithWhite:0.14 alpha:1.0];
    UIColor *average = [UIColor colorWithRed:r / weights green:g / weights blue:b / weights alpha:1.0];
    CGFloat hue = 0.0, saturation = 0.0, brightness = 0.0, alpha = 1.0;
    if (![average getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha]) return [UIColor colorWithWhite:0.14 alpha:1.0];
    if (saturation < 0.10) return [UIColor colorWithHue:hue saturation:saturation brightness:0.18 alpha:1.0];
    return [UIColor colorWithHue:hue saturation:MIN(0.80, saturation * 1.2 + 0.06) brightness:0.34 alpha:1.0];
}

NSArray<UIImage *> *YTMULyricsBackdropBlobImages(UIImage *backdrop, NSUInteger count) {
    CGImageRef source = backdrop.CGImage;
    if (!source || count == 0) return @[];
    // Which part of the cover each patch is cut from (unit rects).
    const CGRect crops[] = {
        {{0.00, 0.00}, {0.62, 0.62}}, {{0.38, 0.38}, {0.62, 0.62}},
        {{0.38, 0.00}, {0.62, 0.62}}, {{0.00, 0.38}, {0.62, 0.62}},
    };
    const size_t cropCount = sizeof(crops) / sizeof(crops[0]);
    const size_t side = 64;
    NSMutableArray<UIImage *> *blobs = [NSMutableArray arrayWithCapacity:count];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    for (NSUInteger idx = 0; idx < count; idx++) {
        CGContextRef context = CGBitmapContextCreate(NULL, side, side, 8, side * 4, space,
                                                     kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        if (!context) continue;
        CGContextSetInterpolationQuality(context, kCGInterpolationMedium);
        CGRect crop = crops[idx % cropCount];
        // Draw the whole backdrop scaled so that `crop` fills the patch.
        CGFloat scaleX = side / crop.size.width, scaleY = side / crop.size.height;
        CGRect drawn = CGRectMake(-crop.origin.x * scaleX, -(1.0 - crop.origin.y - crop.size.height) * scaleY, scaleX, scaleY);
        CGContextDrawImage(context, drawn, source);
        // Every other patch a little lighter or darker than the cover.
        if (idx % 3 != 0) {
            CGContextSetBlendMode(context, kCGBlendModeSourceAtop);
            CGContextSetFillColorWithColor(context, (idx % 3 == 1 ? [UIColor colorWithWhite:1.0 alpha:0.16] : [UIColor colorWithWhite:0.0 alpha:0.22]).CGColor);
            CGContextFillRect(context, CGRectMake(0, 0, side, side));
        }
        // A soft round edge: keep the middle, fade to nothing at the rim.
        CGFloat components[] = {0, 0, 0, 1,  0, 0, 0, 0.55,  0, 0, 0, 0};
        CGFloat locations[] = {0.0, 0.55, 1.0};
        CGGradientRef gradient = CGGradientCreateWithColorComponents(space, components, locations, 3);
        CGContextSetBlendMode(context, kCGBlendModeDestinationIn);
        CGPoint center = CGPointMake(side / 2.0, side / 2.0);
        CGContextDrawRadialGradient(context, gradient, center, 0.0, center, side / 2.0, kCGGradientDrawsAfterEndLocation);   // and clear past the rim
        CGGradientRelease(gradient);
        CGImageRef blob = CGBitmapContextCreateImage(context);
        CGContextRelease(context);
        if (!blob) continue;
        [blobs addObject:[UIImage imageWithCGImage:blob scale:1.0 orientation:UIImageOrientationUp]];
        CGImageRelease(blob);
    }
    CGColorSpaceRelease(space);
    return blobs;
}

@interface YTMULyricsArtworkLoader ()
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *cache;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray *> *pending;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, readwrite) NSUInteger requestCount;
@property (nonatomic) CGFloat maxPixelSize;
@end

@implementation YTMULyricsArtworkLoader

+ (instancetype)sharedLoader {
    static YTMULyricsArtworkLoader *loader;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ loader = [[self alloc] init]; });
    return loader;
}

- (instancetype)init {
    return [self initWithCacheLimit:12 maxPixelSize:1400.0];
}

- (instancetype)initWithCacheLimit:(NSUInteger)limit maxPixelSize:(CGFloat)maxPixelSize {
    self = [super init];
    if (self) {
        _maxPixelSize = MAX(16.0, maxPixelSize);
        _cache = [[NSCache alloc] init];
        _cache.countLimit = MAX((NSUInteger)1, limit);
        _pending = [NSMutableDictionary dictionary];
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration defaultSessionConfiguration];
        configuration.timeoutIntervalForRequest = 8.0;
        configuration.timeoutIntervalForResource = 15.0;
        _session = [NSURLSession sessionWithConfiguration:configuration];
    }
    return self;
}

- (UIImage *)cachedImageForKey:(NSString *)cacheKey {
    return cacheKey.length ? [self.cache objectForKey:cacheKey] : nil;
}

- (void)removeAllCachedImages {
    [self.cache removeAllObjects];
}

- (void)loadImageForKey:(NSString *)cacheKey url:(NSURL *)url completion:(void (^)(UIImage *))completion {
    if (!completion) return;
    if (!cacheKey.length || !url) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return;
    }
    UIImage *cached = [self.cache objectForKey:cacheKey];
    if (cached) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(cached); });
        return;
    }
    @synchronized (self) {
        NSMutableArray *waiting = self.pending[cacheKey];
        if (waiting) {
            [waiting addObject:[completion copy]];
            return;
        }
        self.pending[cacheKey] = [NSMutableArray arrayWithObject:[completion copy]];
        self.requestCount += 1;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 8.0;
    __weak YTMULyricsArtworkLoader *weakSelf = self;
    NSURLSessionDataTask *task = [self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 200;
        UIImage *image = nil;
        CGFloat maxPixels = weakSelf.maxPixelSize ?: 1400.0;
        if (!error && status >= 200 && status < 300 && data.length) {
            UIImage *decoded = [UIImage imageWithData:data];
            if (decoded.size.width >= 1.0 && decoded.size.height >= 1.0) {
                // Draw once here so the first frame on screen does not pay
                // for JPEG decoding on the main thread; cap the size, a
                // 2048 px original is wasted on a 400 pt cover (and a
                // queue thumbnail needs far less).
                CGFloat longest = MAX(decoded.size.width, decoded.size.height);
                CGFloat factor = MIN(1.0, maxPixels / longest);
                CGSize size = CGSizeMake(round(decoded.size.width * factor), round(decoded.size.height * factor));
                UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
                format.scale = 1.0;
                image = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
                    [decoded drawInRect:CGRectMake(0, 0, size.width, size.height)];
                }];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            YTMULyricsArtworkLoader *strongSelf = weakSelf;
            if (!strongSelf) return;
            NSArray *callbacks = nil;
            @synchronized (strongSelf) {
                callbacks = [strongSelf.pending[cacheKey] copy];
                [strongSelf.pending removeObjectForKey:cacheKey];
            }
            if (image) [strongSelf.cache setObject:image forKey:cacheKey];
            for (void (^callback)(UIImage *) in callbacks) callback(image);
        });
    }];
    [task resume];
}

@end
