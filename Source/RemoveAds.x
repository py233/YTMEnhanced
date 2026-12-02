#import <Foundation/Foundation.h>
#import "Utils/YTMUSettings.h"

static BOOL removeAds(void) {
    return YTMU(@"YTMUltimateIsEnabled") && YTMU(@"noAds");
}

%hook YTAdsInnerTubeContextDecorator
- (void)decorateContext:(id)arg1 {
    if (!removeAds()) return %orig;
}
%end

// 9.47 renamed the decorator to …Impl and added the service type; the hook
// above stays for older app builds.
%hook YTAdsInnerTubeContextDecoratorImpl
- (void)decorateContext:(id)context serviceType:(NSInteger)serviceType {
    if (!removeAds()) %orig;
}
%end

%hook YTDataUtils
- (id)spamSignalsDictionary {
    return removeAds() ? nil : %orig;
}
%end

%hook YTAdShieldUtils
- (id)spamSignalsDictionary {
    return removeAds() ? nil : %orig;
}
- (id)spamSignalsDictionaryWithoutIDFA {
    return removeAds() ? nil : %orig;
}
%end

%hook YTIPlayerResponse
- (BOOL)isMonetized {
    return removeAds() ? NO : %orig;
}
- (id)paidContentOverlayElementRendererOptions {
    return removeAds() ? nil : %orig;
}
- (BOOL)isCuepointAdsEnabled {
    return removeAds() ? NO : %orig;
}
- (id)adIntroRenderer {
    return removeAds() ? nil : %orig;
}
- (BOOL)isDAIEnabledPlayback {
    return removeAds() ? YES : %orig;
}
%end
