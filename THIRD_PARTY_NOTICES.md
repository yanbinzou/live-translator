# 第三方说明
Phase 0 浏览器 HTML 使用浏览器内建 Web API，不打包第三方软件。
Python 使用标准库及运行时依赖 websockets 16.0（BSD-3-Clause；源码 https://github.com/python-websockets/websockets，Python zipapp 不打包该依赖）。测试可选 Playwright（Apache-2.0，仅测试）。未复制任何调研仓库源代码，授权情况见 docs/OPEN_SOURCE_AUDIT.md。后续引入原生 SDK/Flutter/依赖或引用任何源码前，固定版本并随最终源/包提供完整版权及许可证。

## 原生 V1 运行依赖与测试/构建依赖
- Kotlin stdlib 2.0.21（JetBrains Apache-2.0，Maven POM 已核对）；OkHttp 4.12.0（Square Apache-2.0，Maven POM 已核对）；Okio JVM 3.6.0（Square Apache-2.0，Maven POM 已核对）；JetBrains annotations 13.0（Apache-2.0）。相应 JAR 按依赖管理器获取，不从调研项目复制。OkHttp 内部公共后缀列表包含额外 NOTICE，见 docs/licenses。
- Android 纯 JVM 测试 JUnit 4.13.2（EPL-1.0），Hamcrest Core 1.3（BSD），org.json:json:20240303（POM 记载 Public Domain，链接 https://github.com/stleary/JSON-java/blob/master/LICENSE）。这些为测试依赖，不打进生产 APK。
- 构建用 Gradle 8.9、AGP 8.7.3、Kotlin Android plugin 2.0.21、XcodeGen（MIT，https://github.com/yonaskolb/XcodeGen）、Android SDK/Apple SDK 按各自许可；iOS 应用仅依赖 Apple 公共系统框架。
- 不包含 Google API Key、原始音频、用户账号数据。完整外部源码许可审计仍见 OPEN_SOURCE_AUDIT.md；未直接复制五个参考仓库的代码。
