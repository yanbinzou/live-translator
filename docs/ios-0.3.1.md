# Live Translator iOS 0.3.1 真机反馈修复

## 反馈与定位
- 0.3.0 扬声器模式在用户设备没有输入电平、没有译音。该模式独有的 Voice Processing 路径与之前可用的普通采集链路不同。无法仅凭现象证明系统内部原因，先恢复普通内置麦克风 PCM 采集和明确的单声道外放。
- 双耳翻译迟到、缺音：0.3.0 默认插入变速处理器；服务端 interrupted 会清空整个待播放声道；2 秒队列溢出会抛弃头部。三处均为真实代码风险，不等同于已证明每一次丢音的根因。0.3.1 默认直通原速、不清空已收译文，6 秒有限队列；更长积压仍有丢样保护，并显示数量。智能追赶保留为双耳实验，默认关闭。Google Gemini 4 Live Translate 自身延迟或语音生成缺失尚不能通过应用端完全消除。
- 系统广播用户确认是 App 内自动停止（不是崩溃）。原本在建立 Gemini 会话后才尝试 App Group，并缺少充分的广播扩展检查。新版联网前明确检查 .appex、配套标识与可写容器；运行失败保留具体状态、清理本地接收器。签名不支持 App Group 时不启动远程连接；没有 Apple 授权能力无法通过本应用绕过。

## 行为及测试
- 扬声器固定双向，不继承耳机单向设置。外放时使用原生单声道 source node 和正常内置麦克风录音；已开始播报则自动暂停上传真实麦克风内容（持续上传静音以保持会话），结束 + 约 450ms 恢复。请轮流说话，不是同时多人插话式全双工；否则会遗漏重叠发言。无需手动点方向。
- 4 秒无麦克风 PCM 自动尝试重建一次本地音频图；仍无帧则显示具体错误。设置“延迟诊断”显示麦克风回调、PCM 转换时间、失败、掉帧、各方向已返回 PCM、非静音渲染时间、服务端中断、外放门控时间。仅内存计数，不记录实际音频、Key 或字幕。
- 真实音频硬件、Google 模型、用户签名、App Group 与 ReplayKit 仍需真机验收。自动化覆盖 PCM 转换、实际 AVAudioEngine 离线单声道渲染、双向选择、环形队列、中断和静音门控、广播配置与本地传输等；以 CI 实际日志为准，不把模拟器离线测试当成真实翻译。
- Google 官方实时翻译文档：https://ai.google.dev/gemini-api/docs/live-api/live-translate
- Apple ReplayKit：https://developer.apple.com/documentation/replaykit

## 安装
同一主 Bundle ID com.yanbinzou.livetranslator，0.3.1 build 6，iOS 15.6 及以上。IPA 无签名；保留原版同一主 ID 及同一签名团队才能保留已有 Keychain。外部广播需签入主应用及 .broadcast 扩展且两者具有相同有效 App Group；默认 group.com.yanbinzou.livetranslator。普通自签可能不支持 App Group。保留上一版本作回退。Android 不在本轮修改。
