<h1 align="center">YTMEnhanced</h1>

<p align="center">A YouTube Music iOS tweak with bilingual lyrics, romaji, and real-time scrobbling.</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-000000?style=flat-square&logo=apple&logoColor=white" alt="iOS">
  <img src="https://img.shields.io/badge/License-GPL--3.0-blue?style=flat-square" alt="License: GPL-3.0">
  <a href="https://t.me/YTMEnhanced"><img src="https://img.shields.io/badge/Telegram-26A5E4?style=flat-square&logo=telegram&logoColor=white" alt="Telegram"></a>
</p>

<p align="center">
  <img src="assets/screenshots/lyrics.jpg" alt="Bilingual lyrics — Japanese with romaji, English, and German, each translated line by line" width="100%">
</p>
<p align="center">
  <img src="assets/screenshots/settings.jpg" alt="Lyrics source picker, translation providers, and scrobbling settings" width="100%">
</p>

## Features

- **iPad lyrics page** — on iPad the lyrics get the whole screen, with the cover, player controls and Up Next beside them (landscape) or above them (portrait); reorder the queue by its handles
- **Bilingual lyrics** — original and translation shown line by line, pulled automatically from YouTube Music, NetEase Cloud Music, LRCLIB, Musixmatch, Genius, Unison, BetterLyrics and the video's description; each result is checked against the song's title, artist and length, so another artist's song or another version of it isn't shown
- **Word-by-word lyrics** — a line fills word by word wherever a source times its words, and lights whole where none does
- **Translation** — bring your own LLM key (Anthropic / Gemini / OpenAI-compatible / OpenCode Go or Zen) or use Google Translate; the AI that tidies up messy video titles and reads lyrics from descriptions can be a different, cheaper model
- **Romanization** — romaji shown under each line for Japanese lyrics
- **Scrobbling** — real-time Last.fm and ListenBrainz with an offline queue
- Plus the usual basics — ad removal, background playback, audio downloads, SponsorBlock, seek buttons, playback rate — via [YTMusicUltimate](https://github.com/ginsudev/YTMusicUltimate)

## Build

Sideloaded IPA (needs [Theos](https://theos.dev/) + [`cyan`](https://github.com/asdfzxcvbn/pyzule-rw)):

```sh
scripts/build_sideload_ipa.sh <decrypted_ytm.ipa>
```

Or build a `.deb` with `make clean package` (`ROOTLESS=1` / `ROOTHIDE=1` as needed). You supply your own decrypted YouTube Music `.ipa`.

## Acknowledgements

- [YTMusicUltimate](https://github.com/ginsudev/YTMusicUltimate) — the base tweak this is built on
- [SponsorBlock](https://sponsor.ajay.app/) — segment-skip data
- [LRCLIB](https://lrclib.net/), [NetEase Cloud Music](https://music.163.com/), [Genius](https://genius.com/), [Musixmatch](https://www.musixmatch.com/), [Unison](https://github.com/better-lyrics/unison) and [BetterLyrics](https://github.com/better-lyrics/api), [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db) — lyrics sources
- [api-enhanced](https://github.com/NeteaseCloudMusicApiEnhanced/api-enhanced), [navidrome-musixmatch-plugin](https://github.com/Myzel394/navidrome-musixmatch-plugin), [LyricsGenius](https://github.com/johnwmillr/LyricsGenius), [intellectual](https://github.com/Insprill/intellectual) — how NetEase, Musixmatch and Genius are asked and read
- [Last.fm](https://last.fm/api/) · [ListenBrainz](https://listenbrainz.org/) — scrobbling
- [mobile-ffmpeg](https://github.com/tanersener/mobile-ffmpeg), [MBProgressHUD](https://github.com/jdg/MBProgressHUD) — bundled libraries

## License

GPL-3.0. See [LICENSE](LICENSE).

Not affiliated with YouTube or Google LLC. "YouTube" and "YouTube Music" are trademarks of Google LLC.
