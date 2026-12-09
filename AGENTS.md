# AGENTS.md

## Project Shape

- A Theos Objective-C/Logos tweak for YouTube Music, not an Xcode or Node project.
- The tweak target is `YTMusicUltimate`; `YTMusicUltimate.plist` injects only into `com.google.ios.youtubemusic`.
- `Makefile` compiles every `Source/**/*.x`, `*.xm` and `*.m` except `Source/Sideloading.x`, which is added only with `SIDELOADING=1`.
- Resources and localizations are packaged from `layout/Library/Application Support/YTMusicUltimate.bundle`.

## Localization

- User-facing strings use `LOC(@"KEY")` or a per-module `*Localized(@"KEY", @"fallback")` wrapper; keep the inline fallback in sync with `en.lproj`.
- A new key ships with a real translation in all 14 `.lproj` files. Never paste English into a non-English file as a placeholder; if a translation isn't ready, leave the key out of that locale.
- iOS does not fall back to `en.lproj` per key: a missing key shows the literal key with `LOC()` and the inline fallback with the wrappers.
- After editing, `plutil -lint …/*.lproj/Localizable.strings` must pass and every file must have the same key set: `for f in layout/Library/Application\ Support/YTMusicUltimate.bundle/*.lproj/Localizable.strings; do awk -F'"' '/^"[A-Z]/{print $2}' "$f" | sort -u | wc -l; done | sort -u` prints one number.

## Build

- Rootful: `make clean package`; rootless: `make clean package ROOTLESS=1`; roothide: `make clean package ROOTHIDE=1` (needs roothide's Theos fork); sideloading: `make clean package SIDELOADING=1 FINALPACKAGE=1`.
- Local IPA: `THEOS=/path/to/theos scripts/build_sideload_ipa.sh <decrypted.ipa> [output.ipa] [display-name] [bundle-id]` (needs `cyan`: `brew install pipx`, then `pipx install --force https://github.com/asdfzxcvbn/pyzule-rw/archive/main.zip`). `THEOS` defaults to `$HOME/theos`.
- Bump `PACKAGE_VERSION` in `Makefile` and `Version` in `control` before a release package.
- After moving to a new base IPA, run `python3 scripts/hook_drift.py <old.ipa> <new.ipa>`: it lists `%hook` methods and KVC keys that no longer resolve. The usual fix is hooking a renamed class (often `…Impl`) next to the old hook and keeping the old one.

## Toolchain and Tests

- Target `iphone:clang:16.5:13.0`, `ARCHS = arm64`, `INSTALL_TARGET_PROCESSES = YouTubeMusic`. CI pins Theos commit `344ee5925df036dbd1312b783ad5a00d153c2445` with `iPhoneOS16.5.sdk`.
- No lint or formatter. The gates are a Theos build for the affected packaging mode and the host tests.
- `Tests/Host/run.sh` builds `Source/{Lyrics,Translation,Scrobbling,Utils}` plus `Tests/Host/*.m` as one Mac Catalyst app (same `-Wall -Werror`) and runs it in a real `UIApplication`. It must never take the focus: `Tests/Host/YTMUTestQuietWindows.m` keeps it in the background and out of App Nap. It uses `/Applications/Xcode.app` (`XCODE=` to override) through `DEVELOPER_DIR` only, redirects caches with `YTMU_CACHES_ROOT` and wipes its own defaults domain.
- Add a test with `YTMU_TEST(name) { … }` in a `Tests/Host/Test_*.m`. Helpers: `YTMUTestHTTPServer` (local HTTP endpoint), `YTMUTestFakeLLM`, `YTMUTestFakeLyricsProvider`, `YTMUTestSetSettings(@{…})`. Wrap a `YTMU_ASSERT` expression containing a comma in parentheses. Run the suite before every commit that touches those directories.
- Test fixtures, comments and docs use made-up song titles, artists and lyric lines, never real ones.
- `.theos/`, `packages/`, `build/` and `*.ipa` are ignored build output.

## Runtime Architecture

- Feature hooks are top-level Logos files in `Source/`; settings screens are in `Source/Prefs/`.
- One hook per app method. `YTPivotBarView setRenderer:` lives only in `Source/YTMTab.x`; `ELMTouchCommandPropertiesHandler handleTap` only in `Source/SelectableLyrics.x` (it calls `YTMUDownloadHandleTap`); `YTPlayerViewController playbackController:didActivateVideo:withPlaybackData:` only in `Source/SyncedLyrics.x` (it calls `YTMUSponsorBlockVideoDidActivate`); `YTMNowPlayingViewController setPlaying:` and `YTMWatchViewController handleRemoteControlEvent:` only in `Source/SelectableLyrics.x`. Add behaviour there instead of a second `%hook`.
- Settings live in the `YTMUltimate` defaults dictionary and go through `Source/Utils/YTMUSettings` only: `YTMU()` / `YTMUEnabled()` to read, `YTMUSettingsSnapshot()` for a copy, `YTMUSettingsSetObject` / `YTMUSettingsUpdate` to write. Defaults are seeded at launch from `YTMUSettingsBuiltInDefaults()` by `Source/Defaults.x`. Writes post `YTMUSettingsDidChangeNotification`; lyrics and translation changes also post `YTMULyricsSettingsDidChangeNotification`.
- Private objects are read by key only through `Source/Utils/YTMUKVC` (`YTMUSafeValueForKey` and friends), which return nil instead of raising. No new `@try { valueForKey: }`.
- `Source/SelectableLyrics.x` reads the most private keys and breaks first on an app update; with lyrics debug logging on, the `runtime kvc … missing=…` lines at launch name what no longer resolves.

### Lyrics

- `Source/Lyrics/YTMULyricsManager.m` runs the lookup: providers in `Source/Lyrics/Providers/` are asked in parallel, a right-song check (title and artist similarity, names compared across scripts by reading) decides what is accepted, and an AI re-pass with cleaned-up names (and YouTube Music's localized names for Japanese, Chinese and Korean songs) may replace a weaker result. Lyrics found by video id always pass.
- Another version of a song (remix, cover, live) is only a fallback unless the search asked for one; synced lyrics timed for another version are shown unsynced; instrumental versions are skipped.
- A new provider implements `YTMULyricsProvider` and caps every request at about 8 s (`request.timeoutInterval`).
- "No match" means the source answered that it has nothing. A rate limit, block or refusal is an error, whatever status it came with: several sources refuse inside an HTTP 200, so read the body. Refusals pause the source through `YTMURefusalBackoff`. Never switch endpoints, rotate identities or solve challenges to get past a limit. Check a source's own code or docs (or a maintained client) before deciding how it answers.
- NetEase requests are built the way `NeteaseCloudMusicApiEnhanced/api-enhanced` builds them, without a guest account or cookies; when NetEase changes, diff against that project. Musixmatch goes through its app gateway with one persisted token. Genius sits behind Cloudflare and is mainly used to confirm another source's artist.
- Word timings come from Musixmatch richsync, Unison, BetterLyrics and NetEase (`yrc` or the AMLL TTML DB), read in `YTMUWordLyrics.m`. Line-timed lyrics borrow word times from those sources' cached lyrics where lines match; they are never estimated.
- Romanization is `YTMURomanizationService` (Google's transliteration endpoint; `endpointBaseURL` lets tests stand in for it). A refusal (429 / 403 / 503) pauses Google, and the system's own transliteration reads the lines meanwhile or when a request fails; those readings are shown but not cached.
- A view that skips redrawing when nothing changed compares the manager's `resultRevision` / `translationRevision`, never an object's address.
- The lyrics UI is one full-screen panel, `YTMULyricsPanelView` / `YTMULyricsPanelViewController`, with helpers in `YTMULyricsPanel*.m`. The Lyrics chip in the action row and the player's Lyrics tab open it (`Source/SelectableLyrics.x`; the tab through an added `tabBarView:shouldSelectItem:`, which `hook_drift.py` does not check). Panels of at least 700 × 600 pt use the wide or tall layout (`YTMULyricsWideLayout`); smaller ones use the phone layouts. `YTMULyricsQueue` and `YTMULyricsNowPlayingControlsView` look app selectors up at runtime, which `hook_drift.py` does not see: check the list in `YTMULyricsQueue.h` after an app update.
- Cache versions: bump `YTMUTranslationStrategyVersion` (`YTMUTranslationTypes.m`) for cache-incompatible translation changes, `YTMUInnerTubeSchemaVersion` (`YTMUInnerTubeDescriptionFetcher.m`) for the InnerTube cache shape, and the `lyrics-v…` key for the lyrics cache.

### Translation

- `Source/Translation/YTMUTranslator.m`; providers are Google Translate, Anthropic, Gemini, OpenAI-compatible and OpenCode. The three LLM wire formats take an explicit `YTMULLMEndpoint`; a new gateway builds endpoints rather than copying wire code. `YTMUOpenCodeProvider` routes each model to its native API from OpenCode's catalog.
- The lyrics lookup's LLM (title clean-up, lyrics in a description) is `-[YTMUTranslator lyricsLookupLLMProvider]`: the translation provider by default, or its own provider and model. Answers record the model that gave them.
- Blank and symbol-only lines are never sent for translation; the answer is put back at the sung lines' places.
- Errors carry a `YTMUTranslationErrorCode`. Only parse, line-count and empty answers, 5xx and dropped connections are retried once.
- Model pickers list what each provider's `/models` returns for the key (`YTMUModelList`); a configured model missing from the list stays selected.

### Scrobbling

- The 1 Hz now-playing poll runs only while `scrobblingEnabled` is on. The offline queue is flushed in each provider's batch size. Last.fm is only submitted to; names are resolved by `YTMUScrobbleResolver` (cleaner, then ListenBrainz, then the LLM title).

## Directory Map

- `Source/*.x`, `*.xm`: injected hooks, one feature per file. `Source/Headers/`: private app interfaces.
- `Source/Prefs/`: settings screens; each subclasses `YTMUSettingsTableController`, whose controls use the settings key as `accessibilityIdentifier`.
- `Source/Lyrics/`, `Source/Translation/`, `Source/Scrobbling/`: the features above.
- `Source/Utils/`: shared helpers (`YTMUSettings`, `YTMUKVC`, `YTMUPaths`, `YTMUDigest`, `YTMUPlistStore`, `YTMUInflightCoalescer`, `YTMUConcurrencyLimiter`, `YTMUWeakProxy`, `YTMURefusalBackoff`, `YTMUStaleConnectionRetry`). Use them before writing another copy. `Source/Utils/lib/` and `Source/Utils/MobileFFmpeg/` are vendored.
- `layout/…/YTMusicUltimate.bundle/`: icons and `Localizable.strings`. `scripts/`: local helpers.

## Debugging

- Logs are prefixed `[YTMUTranslation]`, `[YTMULyrics]` and `[YTMUScrobble]` and are off by default (`translationDebugLogs` / `scrobbleDebugLogs`).
- `scripts/watch_translation_logs.sh [filter]` streams device logs (needs `libimobiledevice` and a trusted USB device).
- Sideloading workarounds are in `Source/Sideloading.x`, only in sideload builds.
