# Live Translator V1 — Phase 0 环境检查与技术验证报告
**2026-12-24 | 结论：可行（受平台限制），Phase 0 尚未通过真实 API / 真机门禁。**

完整阅读《Live_Translator_V1_Development_Spec.md》840行；按 P0 区分真实实测、官方资料、静态/离线验证和未测。未创建服务端、未读取或使用用户既有 API Key、未开启计费或上传音频、未改用户已有项目。

## 1. 环境检查（实际执行）
| 项目 | 实际观察 |
|---|---|
| 计算机 | Dot 云电脑 Debian 13，Linux x86_64，可用磁盘约19GB |
| 仓库 | 隔离新项目 live-translator-v1，Git 分支 phase0-spike；没有覆盖任何既有仓库；未推送 |
| 运行时 | Python 3.12.16、Node 24.24.0、Git 2.56.1、OpenJDK 21.0.13.1（java存在，javac未找到） |
| Android | Flutter、Dart、Gradle、Android SDK / adb / sdkmanager 未找到；没有连接 Android 实机，也未发现 /dev/kvm。SDK/JDK安装与构建尚待完成 |
| iOS | 无 macOS、Xcode / xcodebuild、Swift；不能本机构建 IPA |
| 音频 | ffmpeg 存在；未见 /dev/snd；无连接耳机、无法真实录麦和听音 |
| 网络 | curl 公共 models 路径（无密钥）返回 HTTP 403，TLS 验证结果0；仅说明HTTP响应到达，不能证明鉴权/Live可用 |
| Python WebSocket | websockets 16.0 可导入；已实际构建 zipapp |
| 本地浏览器 | /usr/bin/chromium 启动包装器存在，执行失败：/usr/lib/chromium/chromium 不存在；实际浏览器烟测未通过，JS离线检查已通过 |

开发工具后续选型：Android SDK + JDK/Gradle + 与 iOS 15.6 兼容的 Flutter 版本；Android 最低 API 29，iOS deployment target 15.6 或更低（需最终依赖审核）。iOS 通过可授权的 Mac 或免费 public GitHub CI（须用户选择/授权新仓库、提供可用 runner；签名另行处理），不可将 CI 配置当成已构建。

## 2. 官方 Gemini 接口审计
- 稳定模型 gemini-4-live-translate，语音输入及语音/文本输出，不能走普通 generateContent / Interactions。16kHz PCM16 LE 单声道，100ms = 3200B；24kHz PCM16 LE 单声道译音。**中文为 zh-Hans / zh-Hant，不能直接照抄示例 zh。** 英 en、日 ja。
- 两个独立会话设置不同 targetLanguageCode、echoTargetLanguage=false；同一输入同时发送，译音分别进入 L/R。官方支持目标语言静默，但实际模型是否在双人交替、串音、重叠说话、同项目并发时正确运行仍须实测。
- 无后端 BYOK：用户 Key 只在原生安全储存及内存；用 x-goog-api-key 向 Google POST /v1beta/auth_tokens，限制 model、setup、一次会话、短时间有效。短期凭证连接 BidiGenerateContentConstrained。CLI 使用 Authorization: Token，浏览器因 WebSocket header 限制使用短期 access_token query。必要时明确用户选择 direct key URL，绝不默认回退、日志不记录 URL、拒绝重定向（CLI）。
- 接收循环持续处理 serverContent.inputTranscription/outputTranscription 及所有 modelTurn.parts.inlineData；握手不代表成功。真正验收需语音上行、非静音译音、可听及语义正确、方向隔离。浏览器原型仅输出统计，不保留字幕/录音；正式 App 再实现字幕。
- 60 分钟为最大会话时长、GoAway 约提前50秒、120秒空闲断开（1008/409）。短期令牌过期独立于会话期限；必须提前轮换，遇到配额/鉴权错误暂停而非无限重试。
- 免费层级模型卡输入/输出免费；公开限额表为20,000 输入 TPM（项目级、非 Key 级），实际以用户额度为准。每路实时输入约1500 token/min，两路约3000 token/min，不代表长期并发一定可用；输入/输出 token 限制也需实测。付费项目可能产生费用，免费层级数据可能用于产品改进。禁止未经授权开启计费。
- 已阅读官方 coding skill 原始文件（未运行 npx 安装第三方程序；安装不是 API 成功的前提）。主机 Python 协议原型采用 raw WebSocket，不需要额外 SDK。

官方资料：
https://aistudio.google.com/docs/models/gemini-4-live-translate
https://aistudio.google.com/docs/live-api/live-translate
https://aistudio.google.com/docs/live-api/ephemeral-tokens
https://aistudio.google.com/api-reference/live
https://aistudio.google.com/docs/rate-limits#gemini-4-live-translate
https://aistudio.google.com/docs/api-key
https://github.com/google-gemini/gemini-skills/tree/main/skills/gemini-live-api-dev

## 3. 开源源码核对
见 OPEN_SOURCE_AUDIT.md。五个根 LICENSE 和实际实现已核对，无第三方源码直接复制入本原型。ALAD 真实采播但目前旧模型及全局音量控制；vtuber 已接4但丢模型音频；Mimi偏字幕；Arty仅参考原生音频会话；Hearvia BSL 不复制。上游工程编译及递归依赖许可未验证。

## 4. 平台可行性和关键设计修正
- 模式 A：同一立体声音频设备输出 L/R 两语，不是两条蓝牙连接。原生 AudioTrack stereo / AVAudioEngine stereo，手机内置 mic 优先、A2DP 优先而非 HFP/SCO。真实 route 检查及路由变化停止默认公开扬声器泄漏；实际双耳佩戴（系统单声道关闭、平衡居中）测试，否则降级或停止。偏好设置不等于实际路由；软件交织测试不证明蓝牙物理声道。
- Android Mode B：MediaProjection + AudioPlaybackCapture（API29+），RECORD_AUDIO、每次授权、正确的 mediaProjection 前台服务及 callback 清理，匹配 media/game/unknown，排除自身 UID 并禁止自身译音捕获。静音可能是来源限制或真实静音，不能仅凭 0 电平声称 DRM。Audio Focus MAY_DUCK 仅请求，不承诺单独压低来源。Android 15+ focus 限制及 Android14+ FGS 权限/启动顺序需按目标SDK验证。
- iOS 15.6：内置本地非 DRM 文件优先，AVPlayer + PreEffects MTAudioProcessingTap 获取增益前 PCM；原声增益调整后继续供译音，或 AVAssetReader 按 PTS 读 PCM 作备选。译音独立播放；seek/pause 清理旧会话/缓冲。必须实测原声0仍有上行、译音有声；ReplayKit 非任意 App 通用捕获。不能持续 duckOthers。
- 新发现：较新 iOS 27 ScreenCaptureKit 有官方屏幕捕获能力，可在新系统进行独立授权的实验；不适用于 iOS 15.6，不保证所有音频/DRM。V1 主线仍为内置播放器。
- 官方参考：
  https://developer.android.com/media/platform/av-capture
  https://developer.android.com/develop/background-work/services/fgs/service-types
  https://developer.android.com/media/optimize/audio-focus
  https://developer.android.com/reference/android/media/AudioRouting
  https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/allowbluetootha2dp
  https://developer.apple.com/library/archive/qa/qa1783/_index.html
  https://developer.apple.com/documentation/replaykit
  https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios
  https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/duckothers

## 5. 已交付可执行 Phase 0 原型（不是移动 App）
- probe/Live_Translator_Phase0.html：本地浏览器诊断工具，不是静态 UI；真实 getUserMedia → 流式降采样 → 16k PCM16 → Google WebSocket → 24k PCM 解码 → 独立左右输入 ChannelMerger → 声卡；本地输入 Key，默认短期令牌，不保留凭证和录音。20秒上行、8秒 drain 后自行停止，也可手动停止。原始 key URL 仅显式勾选；双会话均 setupComplete 后才发音频。
- probe/live_probe.pyz / live_probe.py：真实 WAV 文件流测试工具；可分别或同步两会话、token 和直接 key 显式选项、独立 PCM WAV 保存、输入与输出统计；不保存字幕、无假数据。WAV 有真实返回才写入；离线双声道文件仅验证分配，并非实时对齐。CLI 需 Python 3.11+ 与 websockets 16.0。无麦克风设备亦可使用用户自录文件。
- 真实音频上行未测：这里没有合法且明确用于本项目的 Key 和实机。不存在假音频成功或模拟 API 返回。
- 离线单测 5/5（Python）通过；Web JS 6项检查通过（格式、48k/44.1k重采样帧长、字段、掩码和安全默认）；zipapp 实际构建且 --help 成功；浏览器 smoke failed（缺实际 Chromium）。数字测试信号仅内存校验，不是翻译结果。
- 本阶段未完成 SDK 安装与 APK/IPA；用户需求规定 Phase 0 真实验收前不得宣称 Phase 1 已完成。
- 风险：浏览器 file:// 权限、CORS、短期 token setup 是否实际接受、WS Origin、终端网络均待用户本地验证。CLI 不依赖浏览器 CORS。浏览器 ScriptProcessor 仅诊断用，生产版使用原生实时音频路径。

## 6. 阶段门禁和后续交付
| 阶段 | 实际交付 / 验收 |
|---|---|
| Phase0 | 本报告、源码审计、可执行诊断及日志已完成；待真实 Key / 音频 / 双会话测试、耳机、Android/iOS route gate |
| Phase1 | Flutter shell + 两平台插件 + Keystore/Keychain + 真实连接测试；实际 Android 构建、iOS 有可用Xcode才构建 |
| Phase2 | 双会话、PCM、字幕、独立声道、交换及手动降级；中英/中日/英日、10分钟两人佩戴实测 |
| Phase3 | Android 捕获前台服务、授权撤销、自身音频排除、允许/禁止来源测试；实际APK |
| Phase4 | iOS 自有媒体PCM、两独立增益、停止/seek；Xcode 工程及可用环境下IPA，外部捕获明确不可用/实验性 |
| Phase5 | 长时间、GoAway/网络/蓝牙/配额/释放/隐私、最终APK/工程/有条件IPA、许可证及真实设备日志 |

**决策：可继续研发，但目前不能签署 Phase 0 通过。** 最短下一步：用户在本地诊断页填自己的 AI Studio Key（不发聊天），戴耳机，选择单向简体中文并说一句英语；确认非静音译音和正确语言后，再选择左右中英并交替说话。若不希望自己操作，需明确授权合适的本地测试环境及密钥录入方式。不要把密钥、录音或私人字幕贴回聊天；仅反馈状态、统计和脱敏错误。
