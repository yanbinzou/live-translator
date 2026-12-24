# Live Translator V1 (0.1.0 candidate)
Android + iOS BYOK real-time speech translation. No developer backend, accounts or analytics. All audio goes directly to Google Gemini 4 Live Translate only after explicit local consent. No API key in repository or CI.

## Implemented source
Native Kotlin (Android 10 / API 29+) and SwiftUI (iOS/iPadOS 15.6+) are used to avoid framework audio bridge latency and keep full control of capture, routing, permission lifecycle, and independent gain. Both implement the same documented Gemini Developer API protocol. No upstream proprietary source or BSL code incorporated.

- Mode A: shared mono mic PCM, language pair selection (Chinese/English/Japanese), target-language silence, two Live sessions, bounded PCM queue and stereo L/R output, swap, manual direction, route checks, diagnostic channel test, real transcripts, volume, pause/resume/stop. Physical separation and dual session service acceptance require actual device tests.
- Mode B Android: OS-authorized playback capture, foreground service, media/game/unknown usage, own UID exclusion, independent translated audio gain, optional Audio Focus duck request, does not promise to change original external app volume nor bypass content restrictions.
- Mode B Android local player: system document picker, non-DRM audio/video MediaPlayer, separate MediaCodec PCM decoder before original gain, independent translation gain, pause/seek, video SurfaceView. Device validation pending.
- Mode B iOS: locally selected non-DRM media, original audio/video player, independent original/translation volume, PCM decode before gain, pause/seek, no general third-party capture promise.
- Keychain/Keystore, ephemeral constrained token as preferred method; explicitly selected direct key mode for compatibility. No backend, no raw audio or transcript persistence by default.
- Connection setup check is real but not translation verification. Quota/invalid key errors terminate; reconnection bounded.

## Builds
Android JDK17 / Gradle8.9 / SDK35: `cd android && gradle --no-daemon :app:testDebugUnitTest :app:assembleDebug`.
iOS Xcode/macOS / XcodeGen: `cd ios && xcodegen generate && xcodebuild -project LiveTranslator.xcodeproj -scheme LiveTranslator -sdk iphoneos -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`.
CI builds both on standard GitHub-hosted runners, with manual dispatch and finite artifact retention. An unsigned iOS IPA needs user-side signing; debug APK is installation-signed by build tools. Only real built packages are labeled as such.

## Installation & first use
Before audio test, confirm an AI Studio project with the intended billing/quota. Enter Key *in the app* only, save securely, select languages and headphones, explicitly confirm audio processing, and run a short single-direction test. Use physical earphones to verify L/R; disable system mono audio. Never send Key in chat/issues or screenshot. For iOS local media, import a local non-DRM file and confirm that source gain zero still produces translated audio. No claim of DRM capture or universal external source control. If API Key/permission/quota fails, read the app's sanitized status.

**Status:** source candidate, no real Gemini/audio or earphone acceptance yet. Build and offline tests do not establish hardware performance. See `docs/V1_ACCEPTANCE.md`, `docs/PHASE0_SPIKE_REPORT.md`, `docs/OPEN_SOURCE_AUDIT.md` and `docs/DEV_LOG.md`.
