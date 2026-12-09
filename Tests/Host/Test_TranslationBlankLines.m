// Blank and symbols-only lines are not sent for translation: the model gets
// the sung lines only (a stanza break shown as an unnumbered blank line), and
// the answer is put back at those lines' places.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestFakeLLM.h"
#import "Translation/YTMUTranslator.h"
#import "Translation/YTMUTranslationCache.h"
#import "Translation/YTMUTranslationTypes.h"
#import "Translation/YTMUPromptBuilder.h"

static YTMUTestFakeLLM *InstallBlankFake(void) {
    YTMUTestFakeLLM *fake = [[YTMUTestFakeLLM alloc] init];
    [[YTMUTranslator sharedTranslator] setValue:@{@"fake": fake} forKey:@"providers"];
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"translationProvider": @"fake",
                          @"translationTargetLang": @"zh-Hans", @"translationDebugLogs": @NO});
    [[YTMUTranslationCache sharedCache] clearAll];
    return fake;
}

static NSArray *TranslateBlank(NSArray *lines, NSError **outError) {
    __block NSError *err = nil; __block NSArray *got = nil; __block BOOL done = NO;
    [[YTMUTranslator sharedTranslator] translateLines:lines videoId:@"v-blank" title:@"tide (re-recording ver.)" artist:@"nagisa"
        completion:^(NSArray<NSString *> *translated, NSError *error) { got = translated; err = error; done = YES; }];
    YTMUTestWaitUntil(10, ^BOOL{ return done; });
    if (outError) *outError = err;
    return got;
}

// nagisa's "tide": YouTube Music's "♪" (read as a blank line) sat between two
// lines, and qwen3.8-flash filled it with the next line's translation.
YTMU_TEST(Translation_blankLines_areNotSent_andAnswersGoBackInPlace) {
    YTMUTestFakeLLM *fake = InstallBlankFake();
    __block YTMUTranslationRequest *seen = nil;
    fake.translationHandler = ^NSArray<NSString *> *(YTMUTranslationRequest *request, NSError **error) {
        seen = request;
        NSMutableArray *out = [NSMutableArray array];
        for (NSString *line in request.lines) [out addObject:[@"T:" stringByAppendingString:line]];
        return out;
    };
    NSArray *lines = @[@"もう会えない友達を", @"見上げる ずっと", @"", @"今 帰りたい?", @"それとも 眠りたいの?", @"♪", @"..."];
    NSError *error = nil;
    NSArray *got = TranslateBlank(lines, &error);
    YTMU_ASSERT(error == nil, "error %@", error);
    YTMU_ASSERT_EQ_INT(seen.lines.count, 4);
    YTMU_ASSERT((![seen.lines containsObject:@""]), "a blank line was sent: %@", seen.lines);
    YTMU_ASSERT([seen.breaksBefore containsIndex:2] && seen.breaksBefore.count == 1, "breaks %@", seen.breaksBefore);
    YTMU_ASSERT_EQ_INT(got.count, lines.count);
    YTMU_ASSERT_EQ_STR(got[1], @"T:見上げる ずっと");
    YTMU_ASSERT_EQ_STR(got[2], @"");
    YTMU_ASSERT_EQ_STR(got[3], @"T:今 帰りたい?");
    YTMU_ASSERT_EQ_STR(got[4], @"T:それとも 眠りたいの?");
    YTMU_ASSERT_EQ_STR(got[5], @"");
    YTMU_ASSERT_EQ_STR(got[6], @"");

    // Played again: the same answer from the cache, still in place.
    NSUInteger asked = fake.translateCount;
    got = TranslateBlank(lines, &error);
    YTMU_ASSERT_EQ_INT(fake.translateCount, asked);
    YTMU_ASSERT_EQ_STR(got[3], @"T:今 帰りたい?");
}

// The prompt numbers only the sung lines; a break is a blank line between them.
YTMU_TEST(Translation_prompt_showsBreaksUnnumbered) {
    YTMUTranslationRequest *request = [[YTMUTranslationRequest alloc] init];
    request.title = @"tide"; request.artists = @[@"nagisa"];
    request.targetLanguageCode = @"zh-Hans"; request.resolvedTargetLanguage = @"Simplified Chinese";
    request.lines = @[@"a", @"b", @"c"];
    request.breaksBefore = [NSIndexSet indexSetWithIndex:2];
    NSString *prompt = [YTMUPromptBuilder userPromptForRequest:request];
    YTMU_ASSERT([prompt hasSuffix:@"1. a\n2. b\n\n3. c"], "prompt body: %@", [prompt substringFromIndex:MAX(0, (NSInteger)prompt.length - 40)]);
}

// Nothing to translate: no request, every line stays without a translation.
YTMU_TEST(Translation_onlyBlankLines_askNothing) {
    YTMUTestFakeLLM *fake = InstallBlankFake();
    fake.translatedLines = @[@"should not be used"];
    NSError *error = nil;
    NSArray *got = TranslateBlank((@[@"", @"♪", @"..."]), &error);
    YTMU_ASSERT(error == nil, "error %@", error);
    YTMU_ASSERT_EQ_INT(fake.translateCount, 0);
    YTMU_ASSERT(([got isEqualToArray:@[@"", @"", @""]]), "got %@", got);
}
