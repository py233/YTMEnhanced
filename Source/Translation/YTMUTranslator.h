#import <Foundation/Foundation.h>
#import "YTMUTranslationTypes.h"

NS_ASSUME_NONNULL_BEGIN

@interface YTMUTranslator : NSObject

+ (instancetype)sharedTranslator;

- (void)translateLines:(NSArray<NSString *> *)lines
               videoId:(NSString *)videoId
                 title:(nullable NSString *)title
                artist:(nullable NSString *)artist
            completion:(void(^)(NSArray<NSString *> *_Nullable translatedLines, NSError *_Nullable error))completion;

// Returns the LLM-capable provider for the user's currently selected
// translationProvider setting, or nil if (a) no provider is selected,
// (b) the selected provider is Google Translate (which doesn't expose a
// generic chat completion), or (c) no API key is configured. Used by the
// title normalizer to piggyback on the existing translation credentials.
- (nullable id<YTMULLMCompletionProvider>)currentLLMCompletionProvider;

// Display name of the provider currently selected for translation. Useful
// for diagnostic logging from the normalizer.
- (NSString *)currentProviderName;

// The LLM the lyrics lookup asks (title clean-up, lyrics in a video's
// description, the scrobble resolver's last resort). `lyricsLookupProvider`
// picks it: YTMULyricsLookupSameAsTranslation (the default) is exactly
// -currentLLMCompletionProvider, so nil while translation uses Google
// Translate; a provider name asks that provider with its own key, base URL
// and plan and the model in `lyricsLookupModel_<provider>` (empty: that
// provider's translation model). nil as well when the chosen provider has
// no API key.
- (nullable id<YTMULLMCompletionProvider>)lyricsLookupLLMProvider;

// The provider name -lyricsLookupLLMProvider asks, for logs.
- (NSString *)lyricsLookupProviderName;

// The model the lookup asks for `provider` ("" when the provider's own
// translation model is used).
- (NSString *)lyricsLookupModelForProvider:(NSString *)provider;

@end

// `lyricsLookupProvider` value meaning "the translation provider and model".
extern NSString *const YTMULyricsLookupSameAsTranslation;

// Whether `provider` has the API key it needs (Google Translate and
// providers this build does not know need none).
BOOL YTMUTranslationProviderHasAPIKey(NSString *provider);

// The `lyricsLookupProvider` value to store when translation switches from
// `previous` to `next`. Switching from an AI to Google Translate while the
// lookup is "same as translation" keeps the lookup on that AI (when its key
// is saved) instead of turning it off with the translation; anything else
// leaves `lookup` as it is.
NSString *YTMULyricsLookupProviderAfterTranslationSwitch(NSString *_Nullable previous, NSString *_Nullable next, NSString *_Nullable lookup);

NS_ASSUME_NONNULL_END
