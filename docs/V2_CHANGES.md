# 0.2.0 · V2
- Inspired by Google Translate listening/conversation and Apple Translate auto translate: single start/stop, compact transcript cards, elapsed timer, independent gains.
- Two-step onboarding (Key, privacy, connection; then language and mode), persistent non-secret settings, secure key store unchanged. No model choice; only Gemini 4 Live Translate. Required platform permissions still apply.
- 78 distinct language options from https://aistudio.google.com/docs/live-api/live-translate#supported-languages (Norwegian nb; documented alias no also accepted by Google).
- Android single-direction starts just one WebSocket instead of two. Stereo channel mapping remains explicit. No automatic paid fallback.
- iOS external app capture remains unavailable; Android external source gain remains system-controlled, not a false independent gain.
- Builds and unit tests must complete before installation files are delivered. Actual language translation, audio hardware, media capture and long-running sessions must be tested on physical hardware. No new real-device claims.
