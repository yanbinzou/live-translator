# V1 真实设备验收状态
全部尚未验证。云电脑无手机、双耳蓝牙耳机、可访问麦克风、Mac/Xcode。Android source 实际 Kotlin 编译和 5 JVM 单测通过；iOS 核心 Swift 实际编译/5 XCTest 通过（Linux，Apple 音频 API 未编译）。这些结果不代表真实设备功能。
- API token mint / WS setup / translated PCM / dual concurrency — 未测 (无本项目授权 Key)
- Android API29+ mic + A2DP / media capture / FGS / revocation / feedback / local MediaCodec + SurfaceView / original gain0 / seek — 未测
- iOS 15.6 mic + A2DP / local file decode / source gain0 / seek — 未测
- Mono route fallback、10分钟双人会话、语言组合、60分钟/令牌轮换 — 未测
测试对象必须获同意。音频真输出需听音判断；无实际音频和耳机证据不可标为通过。
