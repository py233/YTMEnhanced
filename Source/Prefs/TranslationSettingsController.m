#import "TranslationSettingsController.h"
#import "../Headers/ABCSwitch.h"
#import "../Translation/YTMUTranslationTypes.h"
#import "../Translation/YTMUTranslator.h"
#import "../Translation/YTMUPromptBuilder.h"
#import "../Translation/YTMUTranslationCache.h"
#import "../Translation/Providers/YTMUOpenCodeProvider.h"
#import "../Lyrics/YTMULyricsCache.h"
#import "../Lyrics/YTMULyricsManager.h"
#import "../Lyrics/YTMULyricsTitleNormalizer.h"
#import "../Lyrics/YTMULyricsDescriptionExtractor.h"
#import "../Lyrics/YTMUInnerTubeDescriptionFetcher.h"
#import "../Lyrics/YTMULyricsTypes.h"
#import "../Utils/YTMUSettings.h"

@interface YTMUTranslationLanguageController : UITableViewController
@property (nonatomic, copy) NSArray<NSDictionary *> *languages;
@property (nonatomic, copy) NSString *selectedCode;
@property (nonatomic, copy) void (^selectionHandler)(NSString *code);
@end

@implementation YTMUTranslationLanguageController

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.languages.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"languageCell"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"languageCell"];
    NSDictionary *language = self.languages[indexPath.row];
    cell.textLabel.text = language[@"title"];
    cell.accessoryType = [language[@"code"] isEqualToString:self.selectedCode] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *language = self.languages[indexPath.row];
    if (self.selectionHandler) self.selectionHandler(language[@"code"]);
    [self.navigationController popViewControllerAnimated:YES];
}

@end

@implementation TranslationSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LOC(@"TRANSLATION_SETTINGS");
    if (@available(iOS 14.0, *)) {
        self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeGeneric;
    }
    [self ensureDefaults];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(keyboardWillShow:) name:UIKeyboardWillShowNotification object:nil];
    [nc addObserver:self selector:@selector(keyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - Keyboard avoidance

- (void)keyboardWillShow:(NSNotification *)note {
    NSDictionary *info = note.userInfo;
    CGRect endFrame = [info[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect endInView = [self.view convertRect:endFrame fromView:nil];
    CGFloat overlap = MAX(0, CGRectGetMaxY(self.tableView.frame) - CGRectGetMinY(endInView));
    NSTimeInterval duration = [info[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve = (UIViewAnimationCurve)[info[UIKeyboardAnimationCurveUserInfoKey] integerValue];

    [UIView animateWithDuration:duration delay:0 options:(UIViewAnimationOptions)(curve << 16) animations:^{
        UIEdgeInsets inset = self.tableView.contentInset;
        inset.bottom = overlap;
        self.tableView.contentInset = inset;
        UIEdgeInsets indicator = self.tableView.verticalScrollIndicatorInsets;
        indicator.bottom = overlap;
        self.tableView.verticalScrollIndicatorInsets = indicator;
    } completion:nil];

    UITextField *active = self.activeTextField;
    if (active) {
        UITableViewCell *cell = (UITableViewCell *)active.superview;
        while (cell && ![cell isKindOfClass:[UITableViewCell class]]) cell = (UITableViewCell *)cell.superview;
        NSIndexPath *indexPath = cell ? [self.tableView indexPathForCell:cell] : nil;
        if (indexPath) {
            [self.tableView scrollToRowAtIndexPath:indexPath atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
        }
    }
}

- (void)keyboardWillHide:(NSNotification *)note {
    NSTimeInterval duration = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve = (UIViewAnimationCurve)[note.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    [UIView animateWithDuration:duration delay:0 options:(UIViewAnimationOptions)(curve << 16) animations:^{
        UIEdgeInsets inset = self.tableView.contentInset;
        inset.bottom = 0;
        self.tableView.contentInset = inset;
        UIEdgeInsets indicator = self.tableView.verticalScrollIndicatorInsets;
        indicator.bottom = 0;
        self.tableView.verticalScrollIndicatorInsets = indicator;
    } completion:nil];
}

- (void)textFieldDidBeginEditing:(UITextField *)textField {
    self.activeTextField = textField;
}

- (void)ensureDefaults {
    // Same table Source/Defaults.x applies at launch; harmless to repeat.
    YTMUSettingsRegisterDefaults(YTMUSettingsBuiltInDefaults());
}

- (NSDictionary *)settings {
    return YTMUSettingsSnapshot();
}

- (void)setSetting:(id)value forKey:(NSString *)key {
    [self setSettings:@{key ?: @"": value ?: @""} notificationKey:key];
}

- (void)setSettings:(NSDictionary<NSString *, id> *)values notificationKey:(NSString *)notificationKey {
    YTMUSettingsUpdate(^(NSMutableDictionary<NSString *, id> *settings) {
        [values enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
            if (key.length) settings[key] = value ?: @"";
        }];
    }, values.allKeys);
    YTMULyricsLog(@"settings changed keys=%@", values.allKeys);
    NSDictionary *userInfo = notificationKey.length ? @{YTMULyricsSettingChangedKey: notificationKey} : @{};
    [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsSettingsDidChangeNotification object:self userInfo:userInfo];
}

- (NSString *)stringSetting:(NSString *)key fallback:(NSString *)fallback {
    id value = [self settings][key];
    if ([value isKindOfClass:[NSString class]] && [(NSString *)value length]) return value;
    return fallback ?: @"";
}

- (BOOL)boolSetting:(NSString *)key fallback:(BOOL)fallback {
    id value = [self settings][key];
    return value == nil ? fallback : [value boolValue];
}

- (NSString *)currentProvider {
    NSString *provider = [self stringSetting:@"translationProvider" fallback:YTMUTranslationProviderGoogle];
    NSArray *valid = @[YTMUTranslationProviderGoogle, YTMUTranslationProviderAnthropic, YTMUTranslationProviderGemini, YTMUTranslationProviderOpenAI, YTMUTranslationProviderOpenCode];
    return [valid containsObject:provider] ? provider : YTMUTranslationProviderGoogle;
}

- (NSArray<NSDictionary *> *)translationProviderOptions {
    return @[
        @{@"key": YTMUTranslationProviderGoogle, @"title": LOC(@"PROVIDER_GOOGLE")},
        @{@"key": YTMUTranslationProviderAnthropic, @"title": LOC(@"PROVIDER_ANTHROPIC")},
        @{@"key": YTMUTranslationProviderGemini, @"title": LOC(@"PROVIDER_GEMINI")},
        @{@"key": YTMUTranslationProviderOpenAI, @"title": LOC(@"PROVIDER_OPENAI")},
        @{@"key": YTMUTranslationProviderOpenCode, @"title": LOC(@"PROVIDER_OPENCODE")},
    ];
}

- (NSArray<NSDictionary *> *)openCodePlanOptions {
    return @[
        @{@"key": YTMUOpenCodePlanGo, @"title": LOC(@"OPENCODE_PLAN_GO")},
        @{@"key": YTMUOpenCodePlanZen, @"title": LOC(@"OPENCODE_PLAN_ZEN")},
    ];
}

- (NSArray<NSDictionary *> *)lineEffectOptions {
    return @[
        @{@"key": @"fancy", @"title": LOC(@"LYRICS_EFFECT_FANCY")},
        @{@"key": @"scale", @"title": LOC(@"LYRICS_EFFECT_SCALE")},
        @{@"key": @"offset", @"title": LOC(@"LYRICS_EFFECT_OFFSET")},
        @{@"key": @"focus", @"title": LOC(@"LYRICS_EFFECT_FOCUS")},
    ];
}

- (NSArray<NSDictionary *> *)defaultTextOptions {
    return @[
        @{@"key": @"♪", @"title": @"♪"},
        @{@"key": @"space", @"title": @"\" \""},
        @{@"key": @"dots", @"title": @"..."},
        @{@"key": @"bullets", @"title": @"•••"},
        @{@"key": @"dash", @"title": @"———"},
    ];
}

- (NSArray<NSDictionary *> *)chineseConversionOptions {
    return @[
        @{@"key": @"disabled", @"title": LOC(@"LYRICS_CHINESE_DISABLED")},
        @{@"key": @"simplifiedToTraditional", @"title": LOC(@"LYRICS_CHINESE_S2T")},
        @{@"key": @"traditionalToSimplified", @"title": LOC(@"LYRICS_CHINESE_T2S")},
    ];
}

- (NSString *)titleForKey:(NSString *)key inOptions:(NSArray<NSDictionary *> *)options fallback:(NSString *)fallback {
    for (NSDictionary *option in options) {
        if ([option[@"key"] isEqualToString:key]) return option[@"title"];
    }
    return fallback ?: key;
}

- (NSString *)modelFallbackForProvider:(NSString *)provider {
    return YTMUTranslationDefaultModelForProvider(provider);
}

// The API key row of an LLM provider. The translation section and the
// lookup section show the same setting, so a key typed in one is the key
// the other uses.
- (NSDictionary *)apiKeyRowForProvider:(NSString *)provider {
    return @{@"title": LOC(@"TRANSLATION_API_KEY"), @"key": [@"translationApiKey_" stringByAppendingString:provider], @"secure": @(YES), @"fallback": @""};
}

// Where an LLM provider's requests go: its base URL, or OpenCode's plan.
// Shared between the two sections like the key.
- (NSArray<NSDictionary *> *)endpointRowsForProvider:(NSString *)provider {
    NSMutableArray *rows = [NSMutableArray array];
    // Base URL override is available for every API-based provider so
    // users can route through OpenRouter / Cloudflare AI Gateway /
    // self-hosted proxies for any of them. Each provider has its own
    // setting key so switching between them doesn't share state.
    if ([provider isEqualToString:YTMUTranslationProviderOpenAI]) {
        [rows addObject:@{@"title": LOC(@"TRANSLATION_BASE_URL"), @"key": @"translationBaseUrl", @"secure": @(NO), @"fallback": @"https://api.openai.com/v1"}];
    } else if ([provider isEqualToString:YTMUTranslationProviderAnthropic]) {
        [rows addObject:@{@"title": LOC(@"TRANSLATION_BASE_URL"), @"key": @"translationBaseUrl_anthropic", @"secure": @(NO), @"fallback": @"https://api.anthropic.com"}];
    } else if ([provider isEqualToString:YTMUTranslationProviderGemini]) {
        [rows addObject:@{@"title": LOC(@"TRANSLATION_BASE_URL"), @"key": @"translationBaseUrl_gemini", @"secure": @(NO), @"fallback": @"https://generativelanguage.googleapis.com"}];
    } else if ([provider isEqualToString:YTMUTranslationProviderOpenCode]) {
        // No base URL: the plan picks the gateway, and the model catalog
        // picks each model's API under it.
        [rows addObject:@{@"title": LOC(@"TRANSLATION_OPENCODE_PLAN"), @"key": @"translationOpenCodePlan", @"type": @"plan"}];
    }
    return rows;
}

- (NSArray<NSDictionary *> *)providerConfigRows {
    NSString *provider = [self currentProvider];
    if ([provider isEqualToString:YTMUTranslationProviderGoogle]) return @[];
    NSMutableArray *rows = [NSMutableArray arrayWithObject:[self apiKeyRowForProvider:provider]];
    // Model is a tappable picker row (type=model): tapping fetches the
    // provider's available models from its /models endpoint and shows
    // a chooser, with a manual-entry fallback for relays with custom
    // names or when the fetch fails.
    [rows addObject:@{@"title": LOC(@"TRANSLATION_MODEL"), @"key": [@"translationModel_" stringByAppendingString:provider], @"secure": @(NO), @"fallback": [self modelFallbackForProvider:provider], @"type": @"model"}];
    [rows addObjectsFromArray:[self endpointRowsForProvider:provider]];
    // Availability test button: fires a one-shot completion with the
    // current key/model/baseURL through the real provider path and
    // reports whether the model actually answers.
    [rows addObject:@{@"type": @"test"}];
    return rows;
}

#pragma mark - Lyrics lookup model

// Section 5: which LLM the lyrics lookup asks (-[YTMUTranslator
// lyricsLookupLLMProvider]). "Same as translation" ("No AI" while that is
// Google Translate) or any LLM provider. A provider gets its own model row
// and test row; one that is not the translation provider also shows its
// key and base URL / plan rows here, so it can be set up without switching
// the translation to it (they are the same settings the translation uses).
- (NSString *)lookupProvider {
    NSString *provider = [self stringSetting:@"lyricsLookupProvider" fallback:YTMULyricsLookupSameAsTranslation];
    NSArray *valid = @[YTMUTranslationProviderAnthropic, YTMUTranslationProviderGemini, YTMUTranslationProviderOpenAI, YTMUTranslationProviderOpenCode];
    return [valid containsObject:provider] ? provider : YTMULyricsLookupSameAsTranslation;
}

- (NSString *)lookupSameAsTranslationTitle {
    // Same as Google Translate is no AI at all; say so rather than make
    // "same as translation" look like a working lookup.
    if ([[self currentProvider] isEqualToString:YTMUTranslationProviderGoogle]) return LOC(@"LYRICS_LOOKUP_NO_AI");
    return LOC(@"LYRICS_LOOKUP_SAME_AS_TRANSLATION");
}

- (NSArray<NSDictionary *> *)lookupProviderOptions {
    NSMutableArray *options = [NSMutableArray arrayWithObject:@{@"key": YTMULyricsLookupSameAsTranslation, @"title": [self lookupSameAsTranslationTitle]}];
    for (NSDictionary *option in [self translationProviderOptions]) {
        if ([option[@"key"] isEqualToString:YTMUTranslationProviderGoogle]) continue;
        [options addObject:option];
    }
    return options;
}

- (NSString *)lookupProviderTitle {
    NSString *provider = [self lookupProvider];
    if ([provider isEqualToString:YTMULyricsLookupSameAsTranslation]) return [self lookupSameAsTranslationTitle];
    return [self titleForKey:provider inOptions:[self translationProviderOptions] fallback:provider];
}

- (NSArray<NSDictionary *> *)lookupRows {
    NSMutableArray *rows = [NSMutableArray arrayWithObject:@{@"type": @"lookupProvider"}];
    NSString *provider = [self lookupProvider];
    if ([provider isEqualToString:YTMULyricsLookupSameAsTranslation]) return rows;
    // Empty means "that provider's translation model", which the row shows.
    BOOL ownConnection = ![provider isEqualToString:[self currentProvider]];
    if (ownConnection) [rows addObject:[self apiKeyRowForProvider:provider]];
    NSString *translationModel = [self stringSetting:[@"translationModel_" stringByAppendingString:provider] fallback:[self modelFallbackForProvider:provider]];
    [rows addObject:@{@"title": LOC(@"TRANSLATION_MODEL"), @"key": [@"lyricsLookupModel_" stringByAppendingString:provider],
                      @"fallback": translationModel, @"provider": provider, @"type": @"model", @"emptyIsFallback": @YES}];
    if (ownConnection) [rows addObjectsFromArray:[self endpointRowsForProvider:provider]];
    [rows addObject:@{@"type": @"lookupTest"}];
    return rows;
}

- (NSArray<NSDictionary *> *)languageOptions {
    NSArray *codes = @[@"auto", @"zh-CN", @"zh-TW", @"en", @"ja", @"ko", @"fr", @"de", @"es", @"pt-BR", @"pt-PT", @"it", @"nl", @"ru", @"uk", @"pl", @"tr", @"ar", @"he", @"fa", @"hi", @"bn", @"ur", @"ta", @"te", @"mr", @"id", @"ms", @"vi", @"th", @"fil", @"sw", @"sv", @"no", @"da", @"fi", @"cs", @"ro", @"hu", @"el", @"bg", @"sr", @"hr", @"sk", @"lt"];
    NSMutableArray *languages = [NSMutableArray arrayWithCapacity:codes.count];
    for (NSString *code in codes) [languages addObject:@{@"code": code, @"title": [self languageTitleForCode:code]}];
    return languages;
}

- (NSString *)languageTitleForCode:(NSString *)code {
    // The "follow app language" entry IS localized to the user's UI
    // language — it's a meta-instruction ("translate into whichever
    // language the app interface is currently in"), and the natural
    // reader is whoever is configuring the setting in their own UI
    // language. So a zh-Hans user sees "跟随应用语言", an en user
    // sees "Follow app language", etc. This is the only row in the
    // picker that follows UI language; everything else is the
    // language's own native name (autoglottonym).
    if ([code isEqualToString:@"auto"]) return LOC(@"TRANSLATION_FOLLOW_APP_LANG");
    // Show each language by its OWN native name (autoglottonym) — same
    // convention as pear-desktop, Telegram, iOS Settings. The picker
    // shows TARGET languages, so the natural reader of each row is a
    // speaker of that language; translating them all into the user's
    // UI language just obscures the choice whenever the user's device
    // language differs from the lyric target. Final rendering looks
    // like (for a zh-Hans user):
    //     跟随应用语言    ← localized to UI language
    //     简体中文
    //     繁體中文
    //     English
    //     日本語
    //     Português (Brasil)
    NSLocale *nativeLocale = [NSLocale localeWithLocaleIdentifier:code];
    NSString *native = [nativeLocale displayNameForKey:NSLocaleIdentifier value:code];
    if (native.length) {
        // Capitalize Latin-script names like "français" /
        // "português (brasil)" to match Apple's language-picker style.
        // CJK / RTL scripts have no case and pass through unchanged.
        return [native capitalizedStringWithLocale:nativeLocale];
    }
    // Defensive fallback: any code where NSLocale returns nothing.
    // Filipino's `fil` is the historical offender; everything else
    // NSLocale handles natively.
    static NSDictionary *manualFallback = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        manualFallback = @{
            @"fil": @"Filipino",
        };
    });
    return manualFallback[code] ?: code;
}

#pragma mark - Cells

// switchCellWithTitle:… and choiceCellWithTitle:… come from YTMUSettingsTableController.

#pragma mark - Table view

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewAutomaticDimension;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 8;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 5 ? LOC(@"LYRICS_LOOKUP_FOOTER") : nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 1;
    if (section == 1) return 2;
    if (section == 2) return 1;
    if (section == 3) return 2;
    if (section == 4) return [self providerConfigRows].count;
    if (section == 5) return [self lookupRows].count;
    if (section == 6) return 1;
    if (section == 7) return 1;
    return 0;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        return [self switchCellWithTitle:LOC(@"BILINGUAL_LYRICS")
                                  detail:LOC(@"BILINGUAL_LYRICS_DESC")
                                     key:@"lyricsTranslationEnabled"
                                fallback:[self boolSetting:@"bilingualLyrics" fallback:NO]
                                  action:@selector(toggleTranslation:)];
    }

    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            NSString *key = [self stringSetting:@"lyricsDefaultText" fallback:@"♪"];
            return [self choiceCellWithTitle:LOC(@"LYRICS_DEFAULT_TEXT") detail:[self titleForKey:key inOptions:[self defaultTextOptions] fallback:key]];
        }
        NSString *key = [self stringSetting:@"lyricsConvertChinese" fallback:@"disabled"];
        return [self choiceCellWithTitle:LOC(@"LYRICS_CHINESE_CONVERSION") detail:[self titleForKey:key inOptions:[self chineseConversionOptions] fallback:key]];
    }

    if (indexPath.section == 2) {
        return [self switchCellWithTitle:LOC(@"LYRICS_SHOW_INEXACT") detail:@"" key:@"lyricsShowInexact" fallback:YES action:@selector(toggleSwitch:)];
    }

    if (indexPath.section == 3) {
        if (indexPath.row == 0) {
            NSString *provider = [self currentProvider];
            return [self choiceCellWithTitle:LOC(@"TRANSLATION_PROVIDER") detail:[self titleForKey:provider inOptions:[self translationProviderOptions] fallback:provider]];
        }
        NSString *language = [self stringSetting:@"translationTargetLang" fallback:@"auto"];
        return [self choiceCellWithTitle:LOC(@"TRANSLATION_TARGET_LANG") detail:[self languageTitleForCode:language]];
    }

    if (indexPath.section == 4 || indexPath.section == 5) {
        NSArray *rows = indexPath.section == 4 ? [self providerConfigRows] : [self lookupRows];
        NSDictionary *row = rows[indexPath.row];
        if ([row[@"type"] isEqualToString:@"lookupProvider"]) {
            return [self choiceCellWithTitle:LOC(@"LYRICS_LOOKUP_MODEL") detail:[self lookupProviderTitle]];
        }
        // Model row: render as a tappable Value1 cell showing the
        // current model, with a disclosure chevron. Tap handling is in
        // didSelectRowAtIndexPath (fetch + chooser).
        if ([row[@"type"] isEqualToString:@"model"]) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"modelPickerCell"];
            cell.textLabel.text = row[@"title"];
            NSString *current = [self stringSetting:row[@"key"] fallback:row[@"fallback"]];
            cell.detailTextLabel.text = current.length ? current : row[@"fallback"];
            cell.detailTextLabel.adjustsFontSizeToFitWidth = YES;
            cell.detailTextLabel.minimumScaleFactor = 0.6;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if ([row[@"type"] isEqualToString:@"plan"]) {
            NSString *plan = [self stringSetting:row[@"key"] fallback:YTMUOpenCodePlanGo];
            return [self choiceCellWithTitle:row[@"title"] detail:[self titleForKey:plan inOptions:[self openCodePlanOptions] fallback:plan]];
        }
        if ([row[@"type"] isEqualToString:@"test"] || [row[@"type"] isEqualToString:@"lookupTest"]) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"modelTestCell"];
            cell.textLabel.text = LOC(@"TRANSLATION_TEST_MODEL");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.textLabel.textAlignment = NSTextAlignmentCenter;
            cell.imageView.image = [UIImage systemImageNamed:@"checkmark.seal"];
            cell.imageView.tintColor = [UIColor systemBlueColor];
            return cell;
        }
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"textFieldCell"];
        cell.textLabel.text = row[@"title"];
        cell.textLabel.adjustsFontSizeToFitWidth = YES;
        UITextField *textField = [[UITextField alloc] initWithFrame:CGRectMake(0, 0, 210, 36)];
        textField.text = [self stringSetting:row[@"key"] fallback:row[@"fallback"]];
        textField.placeholder = row[@"fallback"];
        textField.font = [UIFont systemFontOfSize:13.0];
        textField.textAlignment = NSTextAlignmentRight;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.secureTextEntry = [row[@"secure"] boolValue];
        textField.accessibilityIdentifier = row[@"key"];
        textField.inputAccessoryView = [self KBToolbar:textField];
        textField.delegate = self;
        cell.accessoryView = textField;
        return cell;
    }

    if (indexPath.section == 6) {
        return [self switchCellWithTitle:LOC(@"TRANSLATION_DEBUG_LOGS") detail:LOC(@"TRANSLATION_DEBUG_LOGS_DESC") key:@"translationDebugLogs" fallback:NO action:@selector(toggleSwitch:)];
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"clearCacheCell"];
    cell.textLabel.text = LOC(@"TRANSLATION_CLEAR_CACHE");
    cell.textLabel.textColor = [UIColor systemRedColor];
    cell.imageView.image = [UIImage systemImageNamed:@"trash"];
    cell.imageView.tintColor = [UIColor systemRedColor];
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 4 || indexPath.section == 5) {
        NSArray *rows = indexPath.section == 4 ? [self providerConfigRows] : [self lookupRows];
        if (indexPath.row >= (NSInteger)rows.count) return NO;
        NSString *type = rows[indexPath.row][@"type"];
        return [@[@"model", @"test", @"plan", @"lookupProvider", @"lookupTest"] containsObject:type ?: @""];
    }
    return indexPath.section == 1 || indexPath.section == 3 || indexPath.section == 7;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 1) {
        if (indexPath.row == 0) [self showOptionPickerWithTitle:LOC(@"LYRICS_DEFAULT_TEXT") key:@"lyricsDefaultText" options:[self defaultTextOptions] reloadSections:[NSIndexSet indexSetWithIndex:1]];
        else [self showOptionPickerWithTitle:LOC(@"LYRICS_CHINESE_CONVERSION") key:@"lyricsConvertChinese" options:[self chineseConversionOptions] reloadSections:[NSIndexSet indexSetWithIndex:1]];
    } else if (indexPath.section == 3 && indexPath.row == 0) {
        [self showProviderPicker];
    } else if (indexPath.section == 3 && indexPath.row == 1) {
        [self showLanguagePicker];
    } else if (indexPath.section == 4) {
        NSArray *rows = [self providerConfigRows];
        if (indexPath.row < (NSInteger)rows.count) {
            NSString *type = rows[indexPath.row][@"type"];
            if ([type isEqualToString:@"model"]) {
                [self showModelPickerForRow:rows[indexPath.row] atIndexPath:indexPath];
            } else if ([type isEqualToString:@"test"]) {
                [self runModelTestAtIndexPath:indexPath];
            } else if ([type isEqualToString:@"plan"]) {
                [self showOptionPickerWithTitle:rows[indexPath.row][@"title"]
                                            key:rows[indexPath.row][@"key"]
                                        options:[self openCodePlanOptions]
                                 reloadSections:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(4, 2)]];
            }
        }
    } else if (indexPath.section == 5) {
        NSArray *rows = [self lookupRows];
        if (indexPath.row < (NSInteger)rows.count) {
            NSString *type = rows[indexPath.row][@"type"];
            if ([type isEqualToString:@"lookupProvider"]) {
                [self showOptionPickerWithTitle:LOC(@"LYRICS_LOOKUP_MODEL")
                                            key:@"lyricsLookupProvider"
                                        options:[self lookupProviderOptions]
                                 reloadSections:[NSIndexSet indexSetWithIndex:5]];
            } else if ([type isEqualToString:@"model"]) {
                [self showModelPickerForRow:rows[indexPath.row] atIndexPath:indexPath];
            } else if ([type isEqualToString:@"plan"]) {
                [self showOptionPickerWithTitle:rows[indexPath.row][@"title"]
                                            key:rows[indexPath.row][@"key"]
                                        options:[self openCodePlanOptions]
                                 reloadSections:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(4, 2)]];
            } else if ([type isEqualToString:@"lookupTest"]) {
                [self runModelTestAtIndexPath:indexPath];
            }
        }
    } else if (indexPath.section == 7) {
        [self clearCaches];
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

#pragma mark - Actions

- (void)toggleSwitch:(UISwitch *)sender {
    [self setSetting:@(sender.isOn) forKey:sender.accessibilityIdentifier];
}

- (void)toggleTranslation:(UISwitch *)sender {
    [self setSettings:@{@"lyricsTranslationEnabled": @(sender.isOn),
                        @"bilingualLyrics": @(sender.isOn),
                        @"syncedLyricsEnabled": @(sender.isOn)}
      notificationKey:@"lyricsTranslationEnabled"];
}

- (void)showOptionPickerWithTitle:(NSString *)title key:(NSString *)key options:(NSArray<NSDictionary *> *)options reloadSections:(NSIndexSet *)sections {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSDictionary *option in options) {
        NSString *value = option[@"key"];
        [alert addAction:[UIAlertAction actionWithTitle:option[@"title"] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self setSetting:value forKey:key];
            [self.tableView reloadSections:sections withRowAnimation:UITableViewRowAnimationAutomatic];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
    alert.popoverPresentationController.sourceView = self.view;
    alert.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1, 1);
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showProviderPicker {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"TRANSLATION_PROVIDER") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSDictionary *option in [self translationProviderOptions]) {
        NSString *value = option[@"key"];
        [alert addAction:[UIAlertAction actionWithTitle:option[@"title"] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self selectTranslationProvider:value];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
    alert.popoverPresentationController.sourceView = self.view;
    alert.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1, 1);
    [self presentViewController:alert animated:YES completion:nil];
}

// Moving the translation from an AI to Google Translate keeps the lyrics
// lookup on that AI (YTMULyricsLookupProviderAfterTranslationSwitch): its
// key, model and plan are already set up, and the lookup should not go
// quiet because the translation changed.
- (void)selectTranslationProvider:(NSString *)provider {
    NSString *previous = [self currentProvider];
    NSString *lookup = [self stringSetting:@"lyricsLookupProvider" fallback:YTMULyricsLookupSameAsTranslation];
    NSString *nextLookup = YTMULyricsLookupProviderAfterTranslationSwitch(previous, provider, lookup);
    NSMutableDictionary *values = [NSMutableDictionary dictionaryWithObject:provider forKey:@"translationProvider"];
    if (![nextLookup isEqualToString:lookup]) values[@"lyricsLookupProvider"] = nextLookup;
    [self setSettings:values notificationKey:@"translationProvider"];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(3, 3)] withRowAnimation:UITableViewRowAnimationAutomatic];
}

- (void)showLanguagePicker {
    YTMUTranslationLanguageController *controller = [[YTMUTranslationLanguageController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    controller.title = LOC(@"TRANSLATION_TARGET_LANG");
    controller.languages = [self languageOptions];
    controller.selectedCode = [self stringSetting:@"translationTargetLang" fallback:@"auto"];
    controller.selectionHandler = ^(NSString *code) {
        [self setSetting:code forKey:@"translationTargetLang"];
        [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:1 inSection:3]] withRowAnimation:UITableViewRowAnimationAutomatic];
    };
    [self.navigationController pushViewController:controller animated:YES];
}

#pragma mark - Model picker

// Tap on the Model row: fetch the provider's available models from its
// /models endpoint, then push a searchable-style chooser (reusing the
// language list controller) with a manual-entry fallback at the top.
- (void)showModelPickerForRow:(NSDictionary *)row atIndexPath:(NSIndexPath *)indexPath {
    NSString *provider = row[@"provider"] ?: [self currentProvider];
    NSString *modelKey = row[@"key"];
    NSString *fallback = row[@"fallback"];
    // A lookup model left empty follows that provider's translation model.
    NSString *stored = [row[@"emptyIsFallback"] boolValue] ? @"" : fallback;
    NSIndexSet *sections = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(4, 2)];

    // Spinner on the cell while fetching.
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spinner startAnimating];
    cell.accessoryView = spinner;

    __weak typeof(self) weakSelf = self;
    [self fetchModelsForProvider:provider completion:^(NSArray<NSString *> *models, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        // Restore the cell accessory.
        UITableViewCell *liveCell = [strongSelf.tableView cellForRowAtIndexPath:indexPath];
        liveCell.accessoryView = nil;
        liveCell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;

        if (error || models.count == 0) {
            // Fetch failed / empty — offer manual entry instead of dead-ending.
            NSString *msg = error.localizedDescription ?: @"";
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"TRANSLATION_MODEL_FETCH_FAILED") message:msg preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LOC(@"TRANSLATION_MODEL_ENTER_MANUALLY") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                [strongSelf showManualModelEntryForKey:modelKey fallback:fallback stored:stored];
            }]];
            [alert addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
            [strongSelf presentViewController:alert animated:YES completion:nil];
            return;
        }

        // Build the chooser list: manual-entry sentinel first, then models.
        NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
        [items addObject:@{@"title": LOC(@"TRANSLATION_MODEL_ENTER_MANUALLY"), @"code": @"__manual__"}];
        for (NSString *m in models) {
            [items addObject:@{@"title": m, @"code": m}];
        }
        YTMUTranslationLanguageController *picker = [[YTMUTranslationLanguageController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        picker.title = LOC(@"TRANSLATION_SELECT_MODEL");
        picker.languages = items;
        picker.selectedCode = [strongSelf stringSetting:modelKey fallback:fallback];
        picker.selectionHandler = ^(NSString *code) {
            typeof(self) s = weakSelf;
            if (!s) return;
            if ([code isEqualToString:@"__manual__"]) {
                [s showManualModelEntryForKey:modelKey fallback:fallback stored:stored];
                return;
            }
            [s setSetting:code forKey:modelKey];
            [s.tableView reloadSections:sections withRowAnimation:UITableViewRowAnimationAutomatic];
        };
        [strongSelf.navigationController pushViewController:picker animated:YES];
    }];
}

// `stored` is what an empty entry saves: the fallback model, or "" for a
// lookup model that then follows the translation model.
- (void)showManualModelEntryForKey:(NSString *)modelKey fallback:(NSString *)fallback stored:(NSString *)stored {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"TRANSLATION_MODEL") message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = [self stringSetting:modelKey fallback:fallback];
        tf.placeholder = fallback;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LOC(@"DONE") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        typeof(self) s = weakSelf;
        NSString *value = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        [s setSetting:(value.length ? value : stored) forKey:modelKey];
        [s.tableView reloadSections:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(4, 2)] withRowAnimation:UITableViewRowAnimationAutomatic];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

// GET the provider's model list. OpenAI-compatible (incl. new-api and
// other relays) → {baseURL}/models, Bearer auth, `.data[].id`.
// Anthropic → {baseURL}/v1/models, x-api-key, `.data[].id`. Gemini →
// {baseURL}/v1beta/models?key=, `.models[].name` (strip "models/",
// keep only generateContent-capable). OpenCode → the plan's public
// catalog, chat models it serves to other apps (no key needed).
// Completion runs on the main queue.
- (void)fetchModelsForProvider:(NSString *)provider completion:(void (^)(NSArray<NSString *> *models, NSError *error))completion {
    if ([provider isEqualToString:YTMUTranslationProviderOpenCode]) {
        [[[YTMUOpenCodeProvider alloc] init] fetchCallableModelsFresh:YES completion:completion];
        return;
    }
    NSString *key = [self stringSetting:[@"translationApiKey_" stringByAppendingString:provider] fallback:@""];
    void (^finish)(NSArray *, NSError *) = ^(NSArray *models, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(models, error); });
    };
    NSError *(^mkError)(NSString *) = ^NSError *(NSString *msg) {
        return [NSError errorWithDomain:@"YTMUModelFetch" code:1 userInfo:@{NSLocalizedDescriptionKey: msg ?: @""}];
    };
    if (key.length == 0) { finish(nil, mkError(LOC(@"TRANSLATION_MODEL_NEED_KEY"))); return; }

    NSString *base;
    NSMutableURLRequest *req;
    BOOL gemini = NO;
    if ([provider isEqualToString:YTMUTranslationProviderOpenAI]) {
        base = [self stringSetting:@"translationBaseUrl" fallback:@"https://api.openai.com/v1"];
        base = [self trimTrailingSlash:base];
        req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:@"/models"]]];
        [req setValue:[@"Bearer " stringByAppendingString:key] forHTTPHeaderField:@"Authorization"];
    } else if ([provider isEqualToString:YTMUTranslationProviderAnthropic]) {
        base = [self stringSetting:@"translationBaseUrl_anthropic" fallback:@"https://api.anthropic.com"];
        base = [self trimTrailingSlash:base];
        req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:@"/v1/models"]]];
        [req setValue:key forHTTPHeaderField:@"x-api-key"];
        [req setValue:@"2023-06-01" forHTTPHeaderField:@"anthropic-version"];
    } else if ([provider isEqualToString:YTMUTranslationProviderGemini]) {
        gemini = YES;
        base = [self stringSetting:@"translationBaseUrl_gemini" fallback:@"https://generativelanguage.googleapis.com"];
        base = [self trimTrailingSlash:base];
        NSString *enc = [key stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
        NSString *url = [NSString stringWithFormat:@"%@/v1beta/models?key=%@", base, enc ?: @""];
        req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    } else {
        finish(nil, mkError(@"")); return;
    }
    req.HTTPMethod = @"GET";
    req.timeoutInterval = 20.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];

    BOOL isGemini = gemini;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) { finish(nil, error); return; }
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (status < 200 || status >= 300 || ![json isKindOfClass:[NSDictionary class]]) {
            finish(nil, mkError([NSString stringWithFormat:@"HTTP %ld", (long)status]));
            return;
        }
        NSMutableArray<NSString *> *ids = [NSMutableArray array];
        if (isGemini) {
            id arr = json[@"models"];
            if ([arr isKindOfClass:[NSArray class]]) {
                for (id m in arr) {
                    if (![m isKindOfClass:[NSDictionary class]]) continue;
                    id methods = m[@"supportedGenerationMethods"];
                    if ([methods isKindOfClass:[NSArray class]] && ![methods containsObject:@"generateContent"]) continue;
                    NSString *name = [m[@"name"] isKindOfClass:[NSString class]] ? m[@"name"] : nil;
                    if (!name.length) continue;
                    if ([name hasPrefix:@"models/"]) name = [name substringFromIndex:7];
                    [ids addObject:name];
                }
            }
        } else {
            id arr = json[@"data"];
            if ([arr isKindOfClass:[NSArray class]]) {
                for (id m in arr) {
                    if (![m isKindOfClass:[NSDictionary class]]) continue;
                    NSString *mid = [m[@"id"] isKindOfClass:[NSString class]] ? m[@"id"] : nil;
                    if (mid.length) [ids addObject:mid];
                }
            }
        }
        [ids sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [a caseInsensitiveCompare:b];
        }];
        finish(ids, nil);
    }] resume];
}

- (NSString *)trimTrailingSlash:(NSString *)s {
    NSString *out = s ?: @"";
    while ([out hasSuffix:@"/"]) out = [out substringToIndex:out.length - 1];
    return out;
}

#pragma mark - Model availability test

// Fire a one-shot completion through the real provider path (same
// interface the translator uses: Responses / Messages / generateContent)
// with the user's current key + model + base URL, and report whether
// the model actually answers. This catches bad keys, wrong base URLs,
// deprecated/unavailable model names, and relay misconfig before the
// user discovers them mid-song.
- (void)runModelTestAtIndexPath:(NSIndexPath *)indexPath {
    YTMUTranslator *translator = [YTMUTranslator sharedTranslator];
    BOOL lookup = indexPath.section == 5;
    id<YTMULLMCompletionProvider> llm = lookup ? [translator lyricsLookupLLMProvider] : [translator currentLLMCompletionProvider];
    NSString *label = lookup ? YTMULLMModelIdentity(llm) : [translator currentProviderName];
    if (!label.length) label = lookup ? [translator lyricsLookupProviderName] : [translator currentProviderName];
    if (!llm) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"TRANSLATION_TEST_FAILED") message:LOC(@"TRANSLATION_TEST_NO_PROVIDER") preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LOC(@"DONE") style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spinner startAnimating];
    cell.accessoryView = spinner;

    __weak typeof(self) weakSelf = self;
    [llm completeWithSystemPrompt:@"You are a connectivity probe. Reply with exactly: OK"
                       userPrompt:@"ping"
                   expectJSONMode:NO
                       completion:^(NSString *text, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) s = weakSelf;
            if (!s) return;
            UITableViewCell *live = [s.tableView cellForRowAtIndexPath:indexPath];
            live.accessoryView = nil;

            NSString *trimmed = [(text ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            BOOL ok = (error == nil) && trimmed.length > 0;
            NSString *title = ok ? LOC(@"TRANSLATION_TEST_SUCCESS") : LOC(@"TRANSLATION_TEST_FAILED");
            NSString *msg;
            if (ok) {
                NSString *snippet = trimmed.length > 80 ? [trimmed substringToIndex:80] : trimmed;
                msg = [NSString stringWithFormat:@"%@ → \"%@\"", label, snippet];
            } else {
                msg = error.localizedDescription ?: @"";
            }
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LOC(@"DONE") style:UIAlertActionStyleDefault handler:nil]];
            [s presentViewController:alert animated:YES completion:nil];
        });
    }];
}

#pragma mark - Clearing caches

// Choices instead of one wipe: the song that is playing (looked up again at
// once), one kind of stored result, or everything. Settings and keys are
// never touched.
- (void)clearCaches {
    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    BOOL hasSong = manager.activeVideoId.length > 0 || manager.lastSearchInfo.videoId.length > 0;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:LOC(@"TRANSLATION_CLEAR_CACHE")
                                                                   message:LOC(@"CACHE_CLEAR_MESSAGE")
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    if (hasSong) {
        [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"CACHE_CLEAR_CURRENT_SONG") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [weakSelf setClearCacheBusy:YES];
            [[YTMULyricsManager sharedManager] forgetCurrentSongWithCompletion:^(NSUInteger removed, BOOL hadSong) {
                [weakSelf setClearCacheBusy:NO];
                [weakSelf showClearedMessage:[NSString stringWithFormat:[weakSelf localizedFormat:@"CACHE_CLEARED_SONG_FORMAT" fallback:@"Removed %lu stored entries for this song. Looking it up again."], (unsigned long)removed]];
            }];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"CACHE_CLEAR_LYRICS") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf clearInBackground:^NSUInteger{
            NSUInteger n = [[YTMULyricsCache sharedCache] clearAll];
            [[YTMUInnerTubeDescriptionFetcher sharedFetcher] clearCache];
            [[YTMULyricsManager sharedManager] clearRomanizationCache];
            return n;
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"CACHE_CLEAR_TRANSLATIONS") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf clearInBackground:^NSUInteger{ return [[YTMUTranslationCache sharedCache] clearAll]; }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"CACHE_CLEAR_TRANSLATION_FAILURES") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf clearInBackground:^NSUInteger{ return [[YTMUTranslationCache sharedCache] removeRememberedFailures]; }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"CACHE_CLEAR_AI_LOOKUP") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf clearInBackground:^NSUInteger{
            [[YTMULyricsTitleNormalizer sharedNormalizer] clearCache];
            [[YTMULyricsDescriptionExtractor sharedExtractor] clearCache];
            return NSNotFound;
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"CACHE_CLEAR_ALL") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [weakSelf clearEverything];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:LOC(@"CANCEL") style:UIAlertActionStyleCancel handler:nil]];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:7]];
    sheet.popoverPresentationController.sourceView = cell ?: self.view;
    sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (NSString *)localizedFormat:(NSString *)key fallback:(NSString *)fallback {
    return [NSBundle.ytmu_defaultBundle localizedStringForKey:key value:fallback table:nil];
}

- (void)setClearCacheBusy:(BOOL)busy {
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:7]];
    if (!busy) { cell.accessoryView = nil; return; }
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spinner startAnimating];
    cell.accessoryView = spinner;
}

- (void)showClearedMessage:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LOC(@"DONE") message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LOC(@"DONE") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

// Runs `work` off the main thread; it returns how many entries it removed,
// or NSNotFound when the store does not count them.
- (void)clearInBackground:(NSUInteger (^)(void))work {
    [self setClearCacheBusy:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSUInteger removed = work();
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf setClearCacheBusy:NO];
            NSString *message = removed == NSNotFound ? @""
                : [NSString stringWithFormat:[weakSelf localizedFormat:@"CACHE_CLEARED_COUNT_FORMAT" fallback:@"Removed %lu stored entries."], (unsigned long)removed];
            [weakSelf showClearedMessage:message];
        });
    });
}

- (void)clearEverything {
    [self setClearCacheBusy:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSUInteger translations = [[YTMUTranslationCache sharedCache] clearAll];
        NSUInteger lyrics = [[YTMULyricsCache sharedCache] clearAll];
        [[YTMULyricsManager sharedManager] clearRomanizationCache];
        [[YTMULyricsTitleNormalizer sharedNormalizer] clearCache];
        [[YTMULyricsDescriptionExtractor sharedExtractor] clearCache];
        [[YTMUInnerTubeDescriptionFetcher sharedFetcher] clearCache];
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf setClearCacheBusy:NO];
            NSString *format = [weakSelf localizedFormat:@"TRANSLATION_CACHE_CLEARED_FORMAT"
                                                fallback:@"Lyrics: %lu\nTranslations: %lu\nRomanization: in-memory cache cleared"];
            [weakSelf showClearedMessage:[NSString stringWithFormat:format, (unsigned long)lyrics, (unsigned long)translations]];
        });
    });
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    if (self.activeTextField == textField) self.activeTextField = nil;
    NSString *key = textField.accessibilityIdentifier;
    if (!key.length) return;
    NSString *value = [textField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    [self setSetting:value forKey:key];
    textField.text = [self stringSetting:key fallback:textField.placeholder ?: @""];
}

- (UIView *)KBToolbar:(UITextField *)textField {
    UIToolbar *toolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, CGRectGetWidth(self.view.frame), 44)];
    toolbar.barStyle = UIBarStyleDefault;
    UIBarButtonItem *flexibleSpace = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *hideKeyboardButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(hideKeyboard)];
    [toolbar setItems:@[flexibleSpace, hideKeyboardButton]];
    return toolbar;
}

- (void)hideKeyboard {
    [self.view endEditing:YES];
}

@end
