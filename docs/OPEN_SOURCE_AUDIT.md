# Live Translator V1 — 开源源码审计
日期：2026-12-24。核对了公开源码、LICENSE、依赖清单；本阶段未复用外部代码，未构建/运行上游移动项目。下列引用是当时的公开分支位置，后续选定复用代码前必须固定提交 SHA、复审依赖许可证并构建。

| 项目 | 核实的许可证 | 源码证据与复用决策 |
|---|---|---|
| [ALAD-Mobile](https://github.com/navidseyedain/ALAD-Mobile) | MIT | [AudioCaptureManager.kt](https://github.com/navidseyedain/ALAD-Mobile/blob/main/app/src/main/kotlin/com/alad/app/core/audio/AudioCaptureManager.kt) 实现 16k PCM16、40ms块、系统捕获；[ALADWebSocketManager.kt](https://github.com/navidseyedain/ALAD-Mobile/blob/main/app/src/main/kotlin/com/alad/app/core/network/ALADWebSocketManager.kt) 仍引用 gemini-3.5-live-translate-preview，解析 inlineData；服务将音频路由至 AudioTrack（24k）。AudioPlayerManager 对 STREAM_MUSIC 修改的是全局音量，不是任意来源 App 独立增益。借鉴采集、解码、服务生命周期；不沿用全局音量写入。Compose BOM 2024.02、OkHttp 4.12、coroutines 1.7.3。 |
| [vtuber-live-translate](https://github.com/xieyuanqing/vtuber-live-translate) | MIT | [GeminiLiveClient.kt](https://github.com/xieyuanqing/vtuber-live-translate/blob/main/android/app/src/main/java/com/xyq/livetranslate/GeminiLiveClient.kt) 使用 gemini-4-live-translate 和 AUDIO，默认 echoTargetLanguage 为 true；接收逻辑明确忽略 modelTurn 音频。KeystoreCrypto 使用 AndroidKeystore AES-GCM。可参考连接、100ms分包、前台服务与重连；必须新增 PCM 播放，不能将 mock 握手测试当作真翻译。OkHttp4.12、AndroidX、MockWebServer、Robolectric。 |
| [Mimi](https://github.com/yuxino/Mimi) | MIT，另有第三方声明 | shared/mimi-runtime/src/core/protocols/realtime/gemini_live.rs 使用 Gemini 4、16k 输入，输出音频仅识别存在标记；rotation.rs 可参考预建替换会话及 drain。Rust/JNI、AndroidX，多提供商偏字幕，不能当语音配音成品。 |
| [Arty](https://github.com/tleyden/arty) | Apache-2.0 | modules/vm-webrtc/ios/AudioMixPlayer.swift 中使用 AVAudioPlayer、WebRTC AVAudioSession mixWithOthers。Expo/RN、WebRTC 与 OpenAI 模型，不证明 L/R 译文隔离。参考交互和系统路由；不采用其模型代码。 |
| [Hearvia](https://github.com/hewigovens/hearvia) | BSL 1.1（限制付费分发，变化日期 2030-10-17） | [CaptureController.swift](https://github.com/hewigovens/hearvia/blob/main/Apps/iOS/Capture/CaptureController.swift) 通过 SCContentSharingPicker、SCStreamConfiguration.capturesAudio 和 excludesCurrentProcessAudio 获取 48k 立体声；使用新 iOS 27 ScreenCaptureKit。只研究能力，不复制 BSL 代码。旧 iOS 15.6 不可使用此路径。 |

源码快照识别：ALAD e6c22492dd302e394d89ce105a617ae93b362d41；vtuber 9748ebfc9b2e02c78e4a758c1bf62e863c2b0409；Mimi 1ee5c978df1dc9bf931109d843b8e1a54d621286；Arty 2e8f1dd8ff7173971de88ae750e2b9a3d4160bb0；Hearvia daf663aa4b4a9455166d691505fde5cd352fac6b。前四项是 GitHub API HEAD/tree 查询返回的标识（不全部确认为 commit），Hearvia 和 Arty commit 已确认；正式依赖需独立 git rev-parse/ls-remote 核对。未完成完整传递依赖许可证审核。

## 实际计划
原生音频引擎使用公开 API；Flutter UI/共享协议，Android Kotlin 与 iOS Swift 插件分别负责录制、播放、路由和密钥。只借鉴架构，不混合整包。引入任何外部源码前附许可证、版权、必要 NOTICE、源路径与版本；本次 Phase 0 原型独立实现。
