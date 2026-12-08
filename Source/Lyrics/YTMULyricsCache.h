#import <Foundation/Foundation.h>
#import "YTMULyricsTypes.h"

NS_ASSUME_NONNULL_BEGIN

@interface YTMULyricsCache : NSObject
+ (instancetype)sharedCache;
+ (NSString *)cacheKeyForInfo:(YTMULyricsSearchInfo *)info source:(NSString *)source;
// Sources whose answer depends on the video id alone (`answersByVideoId`):
// their key leaves out the title, artist and duration, so a refresh with a
// better title finds what the first lookup stored.
+ (void)registerVideoKeyedSource:(NSString *)source;
- (nullable YTMULyricsResult *)resultForKey:(NSString *)key;
- (void)storeResult:(YTMULyricsResult *)result forKey:(NSString *)key;
- (NSUInteger)clearAll;
// Drops every entry stored for `videoId` (whatever title it was looked up
// under) plus `keys` — the keys for the song as it plays now, which also
// reach entries written before stores were indexed. Returns how many
// entries were on disk.
- (NSUInteger)removeEntriesForVideoId:(NSString *)videoId keys:(NSArray<NSString *> *)keys;
@end

NS_ASSUME_NONNULL_END
