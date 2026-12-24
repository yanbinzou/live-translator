# iOS first functional candidate

Deployment: iOS/iPadOS 15.6; SwiftUI + native AVFoundation, Security framework; no third-party dependency. Generate reproducible Xcode project via XcodeGen:

```
cd ios
xcodegen generate
xcodebuild -project LiveTranslator.xcodeproj -scheme LiveTranslator -configuration Debug -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
# macOS simulator tests; choose installed simulator
xcodebuild -project LiveTranslator.xcodeproj -scheme LiveTranslator -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO test
```

Installable IPA requires actual successful device build and user signing. Linux cannot compile Apple SDK and no physical hardware/API key available here. App is candidate until real checks, not completed V1. No live claims. On-device capture directly sends to Google with Keychain BYOK; opt-in direct key fallback. Local media via AVAssetReader paced to AVPlayer clock, independent source and translation volume. Audio reader output format checked; no external app capture or DRM. Inactive/background stops sessions. Audio session route check is indicative; actual Bluetooth ear split requires physical listening and accessibility Mono Audio off. Test explicit left/right tones first. App is native rather than Flutter to reduce risky audio platform bridge and dependency minimum OS. No original code from other projects copied.
