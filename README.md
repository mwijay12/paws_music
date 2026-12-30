<div align="center">
  <img src="assets/images/app_logo.png" alt="Audenic Music logo" width="112" height="112" />
  <h1>Audenic Music</h1>
  <p>
    <strong>Premium Offline, YouTube Music, Free Live Radio &amp; Shorts Player for Android — now building for Windows too</strong><br />
    Adaptive Liquid Glass UI · Material You · Word-synced multi-provider lyrics · Free Online Radio · Listening Recap Stories · Ed25519-signed OTA Updates
  </p>

  <p>
    <img src="https://img.shields.io/badge/version-3.0.0%2B4027-7C5CFF?style=flat-square" alt="Version 3.0.0+4027" />
    <img src="https://img.shields.io/badge/Flutter-3.44.8-0175C2?style=flat-square&logo=flutter&logoColor=white" alt="Flutter 3.44.8" />
    <img src="https://img.shields.io/badge/Android-minSdk%2026%20%7C%20compileSdk%2037-3DDC84?style=flat-square&logo=android&logoColor=black" alt="Android minSdk 26, compileSdk 37" />
    <img src="https://img.shields.io/badge/State-Riverpod%203%20%2B%20Drift%20v3-0A0A0D?style=flat-square" alt="Riverpod 3 and Drift v3" />
    <img src="https://img.shields.io/badge/Windows-Desktop%20CI-0078D6?style=flat-square&logo=windows&logoColor=white" alt="Windows desktop build" />
    <img src="https://img.shields.io/badge/i18n-EN%20%7C%20VI-4ADE80?style=flat-square" alt="English and Vietnamese" />
  </p>
</div>

---

**Audenic Music** (launcher label: **Audenic Music**; the internal application ID `com.example.paws_music`, database name, and platform channel names are intentionally retained from the project's earlier internal identity per [`ADR-001`](docs/decisions/ADR-001-APPLICATION-IDENTITY.md), so existing installs, libraries, playlists and OTA updates carry over in place) is a premium offline, online and live-radio player for **Android** — with a first **Windows desktop** build in CI — built with **Flutter**, **Riverpod 3**, **Drift v3 (`sqlite3` Native Assets)**, **`just_audio`**, **`video_player`**, and **`audio_service`**.

Designed around a dark-OLED, DeviceTier-aware **Liquid Glass** aesthetic with opt-in **Material You Dynamic Color**, bundled **Google Sans** typography, and full **English / Tiếng Việt** localization, it unifies local audio playback, authenticated YouTube Music streaming, free live radio from the open Radio Browser index, a vertical **Shorts** feed of your own on-device videos, word-synced multi-provider lyrics with shareable Lyric Cards, in-place Music Video + PiP, offline Listening Recap Stories, a 5-band equalizer with auto-headroom protection, Android Auto, Discord RPC, Jam rooms, and Ed25519-signed in-app OTA updates.

> **How builds are distributed today:** GitHub Actions builds this repository on every push. Download the Android debug APK, the signed release APK (once the maintainer configures the signing secrets), or the Windows desktop zip from the **Artifacts** section of the latest workflow run — see [Download & install](#-download--install) below. Release builds are **fail-closed**: without proper release credentials the build refuses to produce an APK instead of silently falling back to debug signing.

---

## ✨ Features — current version (3.0.0+4027)

### 🎵 Local library, downloads & playback engine
- **Native MediaStore scanning** through the hardened `com.example.paws_music/media_scanner` Kotlin bridge: local MP3/AAC/M4A/OGG/OPUS/FLAC/WAV files, plus portrait **Shorts videos** (`READ_MEDIA_VIDEO`), all indexed into a background **Drift SQLite v3** database. Smart downloads, playlists (pin/reorder/multi-select/undo-remove), favorites, history, and **1200×1200 HD artwork** included.
- **Hardened playback core**: gapless sliding window and mixed-source crossfades between local files and streams, cosine-eased AudioFocus ducking, **ReplayGain**, **5-band hardware EQ with auto-headroom**, speed/pitch/reverb presets, Skip Silence, A-B section loop, SponsorBlock auto-skip, and a Sleep Timer.
- **System media integration**: Android MediaSession notification with the Audenic equalizer-bars icon, lock-screen and Bluetooth controls, **Android Auto** browse + voice search, opt-in **Last.fm / ListenBrainz scrobbling**, **Discord Rich Presence**, and real-time **Jam** listening rooms.

### ▶️ YouTube Music online
- Signed-in and anonymous Home / Explore / Hybrid Radio shelves via InnerTube, isolated search results, and **two-way sync** (likes, playlists, history/watchtime, cross-device server queue).
- **Encrypted WebView Google login** (credentials in Android KeyStore AES-256-GCM, WebView artifacts purged after extraction), Brand/Personal channel switching, studio counterparts, and a **token-authenticated loopback stream proxy** with Range backpressure and CDN failover.
- In-place **Music Video + Picture-in-Picture** for `ytm://` tracks (muted, position-synced, automatic 360p fallback).

### 📻 Free Online Radio (Radio Browser)
- 30,000+ free stations from the open [Radio Browser](https://www.radio-browser.info/) index — no API key, no account, no ads: Top Rated / Most Listened ranking, Country / Genre / Language facets with live counts (including a **Tanzania** quick chip), debounced search, community voting, and automatic mirror failover (`de1/de2/nl1/at1`). http-only community streams are supported for media playback, exactly like other open players; every Audenic API call stays HTTPS.
- Plays through the exact same queue, mini-player and media-notification pipeline as local files. Heart stations into **Your Favorite Stations** (persisted on-device), plus curated built-in **Audenic Picks** (SomaFM, Nightride FM, Radio Paradise…) that keep working offline, and custom stream URLs.

### 🎬 Shorts (in Library)
- **Library → Shorts** opens a full-screen vertical snap feed of the portrait videos already on your phone (TikTok/WhatsApp/Reels downloads), scanned via MediaStore — current clip autoplays and loops, neighbours preload, distant players are disposed to keep scrolling smooth. Tap to play/pause, speaker button to mute.

### 📝 Lyrics — faster, everywhere
- **Five parallel providers** (LyricsPlus → BetterLyrics → SimpMusic → LRCLIB → lyrics.ovh plain-text last resort) with a **word-synced fast path**: the moment a high-quality synced result lands, it is used immediately instead of waiting for every timeout. The app also **prefetches each song's lyrics into the on-disk cache as playback starts**, so karaoke is usually instant. Local `.lrc` files always win first.
- Word-by-word karaoke animation (duo/background vocal styling, offline romanization, batched translation, per-output delay memory), long-press any line to share a 3× PNG **Lyric Card**, and optional **live lyric line in the media notification / Android Auto**.
- **Listening Recap Stories**: offline swipeable story cards generated from your local SQLite history, with PNG sharing, plus a full Statistics screen.

### 💎 Liquid Glass UI & platform polish
- DeviceTier-aware glass (flagship / mid-range / low-end blur budgets with specular highlights and isolated repaint boundaries), frosted navigation pill or NavigationRail, predictive back, animated splash with reduced-motion support, OLED Pure Black theme, Material You dynamic color, and **>=48dp** targets that survive large font scaling.
- **Windows desktop (v1)**: the same Dart UI, library, YouTube Music, radio and lyrics run on Windows from the CI artifact (see Download). Android-only bridges (media-session notification, MediaStore Shorts, APK updater) degrade gracefully; Windows media controls and folder-based Shorts are on the roadmap below.

---

## 📲 Download & install

All builds are produced by GitHub Actions — no local toolchain needed:

1. **Android (debug APK):** open this repository's **Actions** tab → latest **Android CI** run → **Artifacts → `audentic-debug-apk`** → unzip → install `app-debug.apk`.
2. **Android (signed release APK):** same run → **`audentic-signed-apk`** artifact (appears once the maintainer has configured the `PAWS_*` signing secrets — see [Signing](#-signing-identity--updates)). ⚠️ A signed release has a different signature than the debug APK: **uninstall the debug build first**, then install the signed one. All later signed updates then install seamlessly over it.
3. **Windows:** **Actions → Windows Desktop CI** → **`audentic-windows`** (zip) → unzip → run `audenic_music.exe`. Keep the exe inside its folder with the DLLs and `data` directory — do not move it alone. Windows SmartScreen may warn because the app is not code-signed yet: choose **More info → Run anyway**.

---

## 🛠️ Build from source

Prerequisites: **Flutter 3.44.8 (stable)** and **JDK 17**.

```bash
flutter pub get

# Static analysis (must be clean)
flutter analyze --no-pub

# Full Flutter test suite with coverage (60% line-coverage gate in CI)
flutter test --no-pub --coverage
python3 scripts/ci/check_coverage.py --lcov coverage/lcov.info --threshold 60

# Native Android unit tests
cd android && ./gradlew :app:testDebugUnitTest && cd ..

# Debug APK (any machine with the toolchains above)
flutter build apk --debug
```

**Release APK signing (maintainer only, fail-closed):** release tasks refuse to run without credentials. Configure either `android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword` — gitignored, never commit it) or the CI environment variables `PAWS_KEYSTORE_PATH`, `PAWS_KEYSTORE_PASSWORD`, `PAWS_KEY_ALIAS`, `PAWS_KEY_PASSWORD` pointing at a PKCS12 keystore, then:

```bash
flutter build apk --release
```

**Windows desktop:** the `windows/` platform folder is scaffolded in CI by the [Windows Desktop CI](.github/workflows/windows-ci.yml) workflow (throwaway `flutter create` + Audenic `app_icon.ico`, with a CMake workaround for the MSVC coroutine-header issue in `permission_handler_windows`). To build locally, enable desktop support (`flutter config --enable-windows-desktop`), scaffold once with `flutter create --platforms=windows --project-name audenic_music .`, and run `flutter build windows --release`.

---

## 🏗️ Architecture & project layout

```mermaid
flowchart TB
    subgraph UI["Presentation (Adaptive Material 3 + Liquid Glass + Material You)"]
        Router["GoRouter & AppShell (Bottom Pill / NavigationRail + MiniPlayer)"]
        Screens["Screens: Home, Explore, Radio, Library + Shorts, Search, Player (+Video/PiP), Lyrics, Recap, Stats, Settings"]
        Widgets["Widgets: GlassContainer (DeviceTier), YTM feeds, LyricCardSheet, ArtworkImage, Charts"]
    end
    subgraph State["State (Flutter Riverpod 3)"]
        Providers["Providers: player, online_music, radio_browser, shorts, device_tier, downloads, library, lyrics, jam, update"]
    end
    subgraph Domain["Repositories & Core Services"]
        AudioSvc["AudioPlayerService + PawsAudioHandler (Android Auto, live lyrics, desktop-safe) + EQ + ReplayGain + SleepTimer"]
        YtmSvc["YouTubeBackend / InnerTube + StreamProxy + ChallengeSolver + Counterparts + SponsorBlock"]
        OtherSvc["MusicLibraryService (MediaStore), RadioBrowserService, ShortsService, LyricsAggregator (5 providers), Scrobble, DiscordRPC, Jam, OTA"]
    end
    subgraph DataNative["Persistence, Network & Native"]
        DB["Drift SQLite v3 (Native Assets) + SharedPreferences + Encrypted secure storage"]
        Net["YouTube Music / CDN / Radio Browser / Lyrics providers / SponsorBlock / GitHub OTA"]
        Native["Kotlin bridges: media_scanner (audio + portrait video), ytm_auth, device_info, app_updater, artwork, secure store"]
    end
    Router --> Screens --> Widgets --> Providers
    Providers --> AudioSvc & YtmSvc & OtherSvc
    AudioSvc --> YtmSvc & Native
    YtmSvc --> Net & Native
    OtherSvc --> DB & Net & Native
    Providers --> DB
```

```text
paws_music/
├── .github/workflows/
│   ├── android-ci.yml                 # Analyze, tests, coverage gate, Debug APK, signing guard + Signed Release APK job
│   ├── windows-ci.yml                 # Windows desktop release build (scaffolds windows/ in CI) -> audentic-windows.zip
│   ├── android-release.yml            # Signed R8 universal + split-ABI APKs & AAB release, cert SHA-256 pinning
│   └── docs-policy.yml                # Production documentation allowlist & Markdown link check
├── android/app/
│   ├── build.gradle.kts               # minSdk 26, compileSdk 37, R8 shrink, fail-closed PKCS12 signing (env or key.properties)
│   ├── proguard-rules.pro             # Keep rules for Drift/SQLite and plugins
│   └── src/main/
│       ├── AndroidManifest.xml        # Audenic Music label, predictive back, PiP, Android Auto, media permissions
│       ├── kotlin/com/example/paws_music/
│       │   ├── MainActivity.kt / PawsEngineServicesPlugin.kt  # media_scanner (audio + Shorts video), device_info, updater, auth
│       │   ├── YouTubeLoginActivity.kt, YouTubeChallengeSolver.kt, SecureSessionStore.kt, AudioEffectsManager.kt
│       │   └── MediaArtworkHelper.kt
│       └── res/drawable/ic_stat_audentic.xml   # Equalizer-bars media notification icon
├── assets/
│   ├── branding/app_icon.ico          # Windows app icon (from the Audenic logo)
│   ├── fonts/                         # Bundled GoogleSans-{Regular,Italic,Medium,SemiBold,Bold}.ttf
│   └── images/app_logo.png            # Audenic equalizer-"A" logo (launcher, splash, About)
├── docs/                              # IN_APP_UPDATE_GUIDE.md + decisions (ADR-001, ADR-002) — allowlisted docs only
├── lib/
│   ├── main.dart / app.dart           # Boot, crash reporting, MaterialApp.router, desktop-safe media-session init
│   ├── core/                          # constants & routes, EN/VI l10n, services (audio, radio, shorts, lyrics, youtube, …), theme, utils
│   ├── models/ providers/ repositories/
│   ├── screens/                       # home, explore, radio, library, shorts, search, player, lyrics, playlists, queue,
│   │                                  # albums, artists, favorites, history, statistics (recap), equalizer, song_details, settings, splash
│   └── widgets/                       # GlassContainer, feeds, LyricCardSheet, MiniPlayer, ArtworkImage, charts…
├── scripts/ci/                        # coverage gate, docs-policy checker, git-hook installer (+ Python unit tests)
├── test/                              # Flutter unit/widget tests (coverage gate >= 60%)
├── tool/sign_ota_manifest.dart        # Offline Ed25519 OTA manifest signing & verification CLI
├── update/manifest.json               # Live Ed25519-signed OTA manifest (expiresAt <= 90 days)
└── pubspec.yaml                       # version 3.0.0+4027, dependencies, assets & fonts
```

---

## 🔐 Signing, identity & updates

Two independent keys protect two different things — never confuse them:

- **APK signing key (release builds):** a permanent PKCS12 upload key (RSA-4096, alias `audenic`). The Gradle configuration is **fail-closed**: release tasks error out unless the keystore + passwords are supplied via `android/key.properties` locally or the `PAWS_KEYSTORE_PATH` / `PAWS_KEYSTORE_PASSWORD` / `PAWS_KEY_ALIAS` / `PAWS_KEY_PASSWORD` environment variables in CI (keystore delivered as the `PAWS_KEYSTORE_BASE64` GitHub Secret). The keystore file itself is **never committed** (`*.p12`, `*.jks`, `key.properties` are gitignored) and must be backed up offline by the maintainer — losing it means users must uninstall to change signature.
- **OTA manifest key (in-app updates):** Ed25519 signatures over `update/manifest.json`, produced offline with `tool/sign_ota_manifest.dart`, with mandatory expiry (<= 90 days), anti-downgrade version checks and native APK certificate parity before install. See [`docs/IN_APP_UPDATE_GUIDE.md`](docs/IN_APP_UPDATE_GUIDE.md).
- **Stable internal identity:** `applicationId`, database file, platform channels and backup paths stay unchanged across rebrands (see [`ADR-001`](docs/decisions/ADR-001-APPLICATION-IDENTITY.md)) so installs upgrade in place.

---

## 🗺️ Roadmap — possible add-ons

Planned usefulness upgrades, roughly in priority order:

- **Swahili (Kiswahili) localization** alongside EN/VI, starting with core navigation and the player.
- **Windows media controls** (SMTC taskbar integration) and a **folder-picker Shorts feed** on desktop; then **Linux/macOS** CI builds following the Windows pattern.
- **GitHub Releases automation**: publish signed APK + Windows zip per tag and point the in-app OTA updater at Audenic releases.
- **Split-ABI signed APKs** (arm64-v8a / armeabi-v7a / x86_64) to shrink download size, plus a Play Store AAB track when a Play account is ready.
- **Home-screen widget** (now-playing + favorites) and richer Android Auto browsing.
- **Podcasts/RSS** inside the Radio section, a **lyrics correction** flow, and optional **Drive backup** of library/playlists.

---

## 📚 Production documentation

This repository enforces a strict **Production Documentation Allowlist** via CI and Git hooks (see [`CONTRIBUTING.md`](CONTRIBUTING.md#5-production-documentation-policy-strict-allowlist)). Only the following production documents are permitted in the repo:

- **[CHANGELOG.md](CHANGELOG.md)** — Release history and `[Unreleased]` tracking
- **[CONTRIBUTING.md](CONTRIBUTING.md)** — Development setup, PR workflow, testing, security restrictions, and documentation policy
- **[In-App Update & Key Governance Guide](docs/IN_APP_UPDATE_GUIDE.md)** — Ed25519 OTA architecture, signing CLI, key rotation/revocation, and rollback SOP
- **[ADR-001: Application Identity](docs/decisions/ADR-001-APPLICATION-IDENTITY.md)** — Package ID decision and GitHub APK vs Google Play policy boundaries
- **[ADR-002: Dependency & Toolchain Strategy](docs/decisions/ADR-002-DEPENDENCY-TOOLCHAIN-STRATEGY.md)** — Dependency retirements and Android AGP/`compileSdk` alignment

Long-form guides (such as the feature & code walkthrough PDF) are kept **outside** the repo tree on the maintainer's Drive, because the policy checker rejects additional document files here.

---

## 👤 Credits

**Made by Mwijay Davie** — Dar es Salaam, Tanzania.

- Phone / WhatsApp: **0620641695** (+255 620 641 695)
- Website: [https://altra.tanzaniareach.com/](https://altra.tanzaniareach.com/)

Music data & services: YouTube Music (InnerTube), [Radio Browser](https://www.radio-browser.info/) community index, LyricsPlus, BetterLyrics, SimpMusic, LRCLIB and lyrics.ovh lyric providers, SponsorBlock, and the Last.fm/ListenBrainz/Discord integrations. Built with Flutter, Riverpod, Drift and Kotlin Android bridges.
