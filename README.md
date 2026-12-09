<h1 align="center">YTMEnhanced</h1>

<p align="center">A YouTube Music tweak for iPhone and iPad with bilingual lyrics, romaji, and real-time scrobbling.</p>

<p align="center">
  <img src="https://img.shields.io/badge/dynamic/yaml?url=https%3A%2F%2Fraw.githubusercontent.com%2Fpy233%2FYTMEnhanced%2Fmain%2Fcontrol&query=%24.Version&label=version&style=flat-square&color=2ea44f" alt="Version">
  <img src="https://img.shields.io/badge/iOS%20%7C%20iPadOS-17.0%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="iOS and iPadOS 17.0+">
  <img src="https://img.shields.io/badge/YouTube%20Music-9.47.2-FF0000?style=flat-square&logo=youtubemusic&logoColor=white" alt="YouTube Music 9.47.2">
  <img src="https://img.shields.io/badge/install-sideload%20%C2%B7%20jailbreak-7B42BC?style=flat-square" alt="Install: sideload or jailbreak">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue?style=flat-square" alt="License: GPL-3.0"></a>
  <a href="https://t.me/YTMEnhanced"><img src="https://img.shields.io/badge/Telegram-%40YTMEnhanced-26A5E4?style=flat-square&logo=telegram&logoColor=white" alt="Telegram: @YTMEnhanced"></a>
</p>

<p align="center">
  <a href="https://raw.githubusercontent.com/py233/YTMEnhanced/main/assets/screenshots/ipad.jpg"><img src="assets/screenshots/ipad.jpg" alt="Lyrics on iPad" width="100%"></a>
</p>
<p align="center">
  <a href="https://raw.githubusercontent.com/py233/YTMEnhanced/main/assets/screenshots/iphone.jpg"><img src="assets/screenshots/iphone.jpg" alt="Lyrics on iPhone" width="100%"></a>
</p>

## Features

- **Bilingual lyrics** — original and translation line by line, pulled automatically from YouTube Music, NetEase Cloud Music, LRCLIB, Musixmatch, Genius and more
- **Lyrics page** — a full-screen page with the player and Up Next, laid out for both iPhone and iPad
- **Word-by-word lyrics** — lines fill word by word wherever the source times its words
- **Translation** — Google Translate, or bring your own key (Anthropic / Gemini / OpenAI-compatible / OpenCode)
- **Romanization** — romaji under each line for Japanese, and readings for Korean, Thai and Hindi
- **Scrobbling** — real-time Last.fm and ListenBrainz with an offline queue
- Plus the usual basics — ad removal, background playback, audio downloads, SponsorBlock, seek buttons, playback rate — via [YTMusicUltimate](https://github.com/dayanch96/YTMusicUltimate)

## Build

Sideloaded IPA (needs [Theos](https://theos.dev/) + [`cyan`](https://github.com/asdfzxcvbn/pyzule-rw)):

```sh
scripts/build_sideload_ipa.sh <decrypted_ytm.ipa>
```

Or run the *Build and Release YTMEnhanced* workflow in your fork with a link to the IPA, or build a `.deb` with `make clean package` (`ROOTLESS=1` / `ROOTHIDE=1` as needed). You supply your own decrypted YouTube Music `.ipa`.

## Acknowledgements

- [YTMusicUltimate](https://github.com/dayanch96/YTMusicUltimate) — the base tweak this is built on
- [SponsorBlock](https://sponsor.ajay.app/) — segment-skip data
- [LRCLIB](https://lrclib.net/), [NetEase Cloud Music](https://music.163.com/), [Musixmatch](https://www.musixmatch.com/), [Genius](https://genius.com/), [Unison](https://github.com/better-lyrics/unison), [BetterLyrics](https://github.com/better-lyrics/api), [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db) — lyrics sources
- [api-enhanced](https://github.com/NeteaseCloudMusicApiEnhanced/api-enhanced), [navidrome-musixmatch-plugin](https://github.com/Myzel394/navidrome-musixmatch-plugin), [LyricsGenius](https://github.com/johnwmillr/LyricsGenius), [intellectual](https://github.com/Insprill/intellectual) — how NetEase, Musixmatch and Genius are queried
- [Last.fm](https://last.fm/api/) · [ListenBrainz](https://listenbrainz.org/) — scrobbling
- [mobile-ffmpeg](https://github.com/tanersener/mobile-ffmpeg), [MBProgressHUD](https://github.com/jdg/MBProgressHUD) — bundled libraries

## License

GPL-3.0. See [LICENSE](LICENSE).

Not affiliated with YouTube or Google LLC. "YouTube" and "YouTube Music" are trademarks of Google LLC.
