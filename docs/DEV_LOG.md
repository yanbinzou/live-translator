# 2026-12-24 Phase 0
- 读附件全部840行；新建隔离 Git branch phase0-spike。无用户原工程修改。
- 核验五个 GitHub 源码/许可证；查官方 Google/Android/Apple 文档；阅读官方 coding skill 原文但未安装。
- 环境命令 uname/os-release/command -v/version/df/sdk目录检查，无设备或 SDK/Xcode。
- curl unauthenticated models: HTTP403, TLS 0，不证明实际模型授权。
- 新增真实本地 browser mic 和 Python WAV raw WebSocket 最小探针；token 默认，direct 显式；无假译文或第三方后端。
- python3 -m unittest discover -s tests -v: 5/5 PASS；node --check: PASS；node tests/test_web.mjs: 6 checks PASS。
- python3 -m zipapp: build成功；python3 probe/live_probe.pyz --help成功。
- python3 tests/smoke_browser.py: FAIL，系统包装器 /usr/bin/chromium 找不到 /usr/lib/chromium/chromium。未验证真实浏览器权限、CORS 或输出。
- 无 Key、无设备，真实门禁保持未通过。下一步是本地 API 音频及双耳测试，之后再进入原生构建。

# 2026-12-24 V1 native candidate
- 用户要求先完成一版完整功能再集中编译，优先实现 P0，实际 API/双耳真机依然是验收门禁。采用两端原生，避免 Flutter audio bridge 和平台生命周期差异；共享同一公开 Gemini 协议及测试向量。
- 安装私有构建目录的 JDK17、Gradle8.9、Android SDK35 / build tools35.0.0；独立 Swift 6.1.2 Linux 解析/核心逻辑检查（不是 Xcode）。
- Android 6 个 Kotlin 源文件使用真实 android-35.jar、JDK17、OkHttp/Okio 编译成功，JUnit 5/5；Android APK 正式 Gradle 构建前检查发现 AGP 隐式请求34.0.0 build tools，指定 35.0.0 修正。初次仓库依赖解析失败的根因是 Java 未使用当前环境代理/系统 CA，配置仅保存在本地构建目录后解析成功。
- iOS 所有 Swift 文件语法解析通过；真实 Wire/LiveSession 兼容 FoundationNetworking 的 Linux typecheck 通过；独立核心 Swift package 运行真 XCTest 5/5，修复早期 Float 期望类型错误；Apple 音频 API 编译仍需 macOS。
- Android microphone/external+local media, iOS microphone/local media 已实现实际采播；无真实授权 Key 或手机，设备测试、Google 语音、硬件路由、测试10分钟/轮换尚未进行。
- 仅使用免费标准 GitHub runner，手动工作流，不在每次编辑时触发。
