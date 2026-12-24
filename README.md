# Live Translator · 实时语音翻译

一款使用自己 Google AI Studio API Key 的 Android / iOS 实时语音翻译软件，无开发者服务器、无需注册第三方账号、无内置 API Key。

**Android 0.2.0 / iOS 0.3.1（修复候选）** · [Android 构建记录与安装包](https://github.com/yanbinzou/live-translator/actions/runs/51532009343)

## 功能 / Features

- 双耳同传：两人分别戴同一副立体声耳机的一只，左右声道各自播放对应译文，支持交换与独立音量。
- 专用 Gemini 4 Live Translate，78 种官方文档支持的语言；单向模式仅开一个会话，双向使用两个。
- 首次使用引导、安全保存 Key、记住语种/模式/音量、播放器式开始/停止、原文译文字幕。
- Android 外部 App 音频：经系统 MediaProjection 授权且来源允许时捕获；独立译音音量，外部原声由系统/来源 App 控制。
- Android / iOS 本地媒体：播放非 DRM 音视频并独立调节原声及译音。iOS 系统广播捕获为实验功能，需有效 App Group 签名、系统许可及来源允许；不支持任意应用及受保护内容。
- Android 10+，iOS / iPadOS 15.6+。实际耳机路由、网络和 API 配额影响体验。

## 如何使用

1. 在 [Google AI Studio](https://aistudio.google.com/app/apikey) 获取自己的 Key；请核对项目是否免费以及用量限制。
2. 首次打开，在应用内安全保存 Key，检查连接、确认音频隐私、选择语言和模式。
3. 回到首页，开始翻译。双耳模式请关闭系统单声道、空间音频，先测试左右分离。
4. 不要在 issue、聊天、截图、日志或源代码中粘贴 API Key。
5. Android APK 为测试签名；不同签名可能无法覆盖安装。iOS IPA 未签名，须自行签名。

## 源码与构建 / Source & build

- [Android 原生 Kotlin](android/) · JDK 17 / Gradle 8.9 / Android SDK 35
- [iOS 原生 SwiftUI](ios/) · macOS / Xcode / XcodeGen
- [协议探针](probe/) · [测试](tests/) · [开发文档](docs/)
- `cd android && gradle --no-daemon :app:testDebugUnitTest :app:assembleDebug`
- `cd ios && xcodegen generate && xcodebuild -project LiveTranslator.xcodeproj -scheme LiveTranslator -sdk iphoneos -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`
- GitHub Actions 使用公开仓库的标准免费 runner；不依赖开发者 Apple/Google 凭证。历史 V1/V2 ZIP 作为可复现快照保留，源码目录为可读开发入口。

## 隐私及边界 / Privacy

音频只在用户同意后直接上传 Google，API Key 使用本机 Keychain / Android Keystore 安全保存。默认不持久保存原始音频或字幕。Google 免费层数据可能用于改进产品，付费项目可能收费；请查看自己的 [配额](https://aistudio.google.com/rate-limit) 和 [官方模型文档](https://aistudio.google.com/docs/models/gemini-4-live-translate)。

不破解 DRM，不承诺捕获所有外部 App，不伪造设备测试。V1 已收到用户实时翻译成功反馈；V2 的硬件双耳分离、长会话和媒体模式仍须实机验证。

## License

Original project source: MIT. See [LICENSE](LICENSE). Third-party dependencies retain their respective licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [docs/licenses](docs/licenses/). Google Gemini and platform SDKs are subject to their own terms.


## iOS 0.3.0

新增首页三场景、无耳机扬声器对话、智能追赶播放及实验性 ReplayKit 系统音频翻译。详情、实机限制、App Group 签名和验收步骤：[iOS 0.3.0 使用与测试说明](docs/ios-0.3.0.md)。

## iOS 0.3.1（真机反馈修复候选）

恢复内置麦克风普通 PCM 采集、外放单声道双向播报、自动防回声轮流对话；默认原速直通。系统广播启动前签名能力预检。详见 [修复说明及真机验收](docs/ios-0.3.1.md)。
