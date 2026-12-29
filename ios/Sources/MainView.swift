import SwiftUI
import UIKit
import AVKit
import ReplayKit
import UniformTypeIdentifiers

@MainActor struct MainView: View {
    @ObservedObject var model: Translator
    @AppStorage("v2.consent") private var consent = false
    @AppStorage("v2.introDone") private var introDone = false
    @State private var settings = false
    @State private var importer = false
    @State private var dragging = false
    @State private var seekValue = 0.0
    @State private var started: Date?
    @State private var captionChoice=1
    private var engaged: Bool { model.active || model.busy || model.paused }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 8) {
                        Text(model.mode.title).font(.title.bold())
                        Text(model.mode.dialog ? "\(model.left.label)  ⇄  \(model.peerLabel)" : "自动识别 → \(model.left.label)")
                            .font(.subheadline).foregroundColor(.secondary)
                        Label(model.status, systemImage: engaged ? "waveform" : "circle")
                            .font(.footnote).foregroundColor(model.active ? .green : .secondary)
                            .multilineTextAlignment(.center).accessibilityIdentifier("status")
                    }.frame(maxWidth: .infinity)
                    if let hint=model.peerHint {
                        Text(hint).font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                    modePicker
                    if model.mode.dialog {
                        Label(model.headphonesDetected ? "当前输出：耳机" : "当前未检测到耳机输出",
                              systemImage:model.headphonesDetected ? "headphones" : "speaker.wave.2")
                            .font(.caption).foregroundColor(.secondary).frame(maxWidth:.infinity,alignment:.center)
                    }
                    if !model.mode.dialog {
                        Picker("音频来源", selection: Binding(get:{model.mode},set:{model.chooseMode($0)})) {
                            Text("本地音视频").tag(Translator.Mode.media)
                            Text("系统广播 · 实验").tag(Translator.Mode.external)
                        }.pickerStyle(.segmented).disabled(engaged)
                    }
                    if model.mode == .media { mediaCard }
                    if model.mode == .external { externalCard }
                    if model.mode == .speaker {
                        Label("手机扬声器对话 · 无需分享耳机",systemImage:"speaker.wave.2").font(.callout)
                            .foregroundColor(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                        Picker("输出方式",selection:Binding(get:{model.speakerSplit},set:{model.chooseSpeakerSplit($0)})) {
                            Text("双方外放").tag(false)
                            Text("耳机 + 外放").tag(true)
                        }.pickerStyle(.segmented).disabled(model.busy || model.paused || model.finishing)
                        if model.active && model.speakerAlternating {
                            Text(model.alternateRouteLabel).font(.caption).foregroundColor(.secondary)
                        }
                    }
                    VStack(spacing: 12) {
                        Image(systemName: model.mode == .conversation ? "headphones" : (model.mode == .speaker ? "speaker.wave.2" : "waveform"))
                            .font(.system(size: 48, weight: .light)).foregroundColor(.blue)
                        if let started = started, engaged {
                            Text(started, style: .timer).font(.title2.monospacedDigit())
                        } else { Text("00:00").font(.title2.monospacedDigit()).foregroundColor(.secondary) }
                        ProgressView(value: model.inputLevel).accessibilityLabel("输入音量")
                        if model.speakerPlaybackMute { Text("正在播报，收音稍后自动恢复").font(.caption).foregroundColor(.secondary) }
                        Button {
                            if engaged { model.requestStop() }
                            else if !model.keySaved || !consent { settings = true }
                            else if model.mode == .media && model.mediaName.isEmpty { importer = true }
                            else { model.start() }
                        } label: {
                            Label(model.finishing ? "立即停止" : (engaged ? "停止翻译" : "开始翻译"), systemImage: engaged ? "stop.fill" : "play.fill")
                                .font(.headline).frame(maxWidth: .infinity).padding(12)
                        }.buttonStyle(.borderedProminent).tint(engaged ? .red : .blue)
                        if engaged && !model.finishing && model.mode != .external {
                            Button(model.paused ? "继续" : "暂停") { if model.paused { model.resume() } else { model.pause() } }
                                .disabled(model.busy)
                        }
                    }.playerCard()
                    latencyCard
                    VStack(alignment: .leading, spacing: 10) {
                        if model.mode == .conversation {
                            HStack {
                                Label(model.swapped ? "右耳 · 我的译文" : "左耳 · 我的译文", systemImage: "headphones")
                                Spacer()
                                Button { model.swapped.toggle() } label: { Label("交换", systemImage: "arrow.left.arrow.right") }
                            }.font(.subheadline)
                            GainRow(label: model.left.label, value: $model.leftGain)
                            GainRow(label: model.peerLabel, value: $model.rightGain)
                            Text("对方：\(model.swapped ? "左耳" : "右耳") · \(model.direction.rawValue)").font(.caption).foregroundColor(.secondary)
                        } else if model.mode == .speaker {
                            Label(model.speakerSplit ? "我的译文 → 耳机 · 对方译文 → 外放" : "双向译文 · 手机扬声器",systemImage:"speaker.wave.2")
                            GainRow(label:model.left.label,value:$model.leftGain)
                            GainRow(label:model.peerLabel,value:$model.rightGain)
                            if model.speakerParallel {
                                Toggle("边播边听（实验）",isOn:$model.splitContinuous)
                            }
                            Text(model.speakerListeningLabel).font(.caption).foregroundColor(.secondary)
                        } else {
                            if model.mode == .media { GainRow(label: "原声", value: $model.sourceGain) }
                            else { Text("原声音量由系统及来源 App 控制").font(.caption).foregroundColor(.secondary) }
                            GainRow(label: "译文", value: $model.leftGain)
                        }
                    }.playerCard()
                    captionPanel
                    Text("字幕仅保留在本次会话内 · 音频直接发往 Google").font(.caption).foregroundColor(.secondary)
                }.padding(20).frame(maxWidth: 640).frame(maxWidth: .infinity)
            }.background(Color(UIColor.systemGroupedBackground))
            .navigationTitle("Live Translator").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
                Button { settings = true } label: { Image(systemName: "gearshape").accessibilityLabel("设置") }
            } }
            .sheet(isPresented: $settings) { SettingsView(model: model, consent: $consent, introDone: $introDone) }
            .onAppear { if !introDone || !model.keySaved || !consent { settings = true } }
            .onChange(of: engaged) { running in if running { started = Date() } else { started = nil } }
            .onChange(of:model.mode) { value in if !value.dialog && captionChoice == 2 { captionChoice=1 } }
            .fileImporter(isPresented:$importer, allowedContentTypes:[.audio,.movie], allowsMultipleSelection:false) { result in
                if case .success(let urls) = result, let url = urls.first { model.load(url) }
            }
        }.navigationViewStyle(.stack)
    }
    private var modePicker: some View {
        HStack(spacing:8) {
            modeTile(.conversation,"双耳同传","headphones",model.mode == .conversation)
            modeTile(.speaker,"扬声器","speaker.wave.2",model.mode == .speaker)
            modeTile(.media,"媒体翻译","play.rectangle",!model.mode.dialog)
        }
    }
    private func modeTile(_ mode:Translator.Mode,_ label:String,_ symbol:String,_ selected:Bool) -> some View {
        Button {
            if model.mode != mode { model.chooseMode(mode) }
        } label: {
            VStack(spacing:6) {
                Image(systemName:symbol).font(.title3)
                Text(label).font(.caption.bold()).lineLimit(1)
            }.padding(.vertical,12).frame(maxWidth:.infinity)
                .foregroundColor(selected ? .white : .blue)
                .background(selected ? Color.blue : Color(UIColor.secondarySystemGroupedBackground))
                .cornerRadius(13)
        }.buttonStyle(.plain).disabled(engaged && !(model.active && !model.finishing && model.mode.dialog && mode.dialog)).accessibilityLabel(label).accessibilityIdentifier("mode-"+mode.rawValue).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var externalCard: some View {
        VStack(alignment:.leading,spacing:10) {
            Label("系统音频 · 实验",systemImage:"record.circle").font(.headline)
            Text("开始翻译并连接成功后，点击广播按钮，在系统弹窗选择 Live Translator，再离开本应用播放允许捕获的媒体。").font(.caption)
            if model.broadcastReady {
                HStack {
                    Text(model.broadcastStarted ? "广播进行中" : "开启系统广播")
                    Spacer()
                    SystemBroadcastPicker().frame(width:48,height:48)
                }
                Text(model.broadcastStats).font(.caption.monospacedDigit())
            }
            Text("不采集屏幕图像或外部麦克风；iOS 可能限制音频、后台运行或捕获到本机译音。仅翻译有授权的内容。停止翻译后，请在控制中心停止系统广播。").font(.caption).foregroundColor(.secondary)
            Text("需要保持广播扩展与主应用一致的 App Group 签名；如果系统不显示广播入口或无法连接，请使用本地媒体模式。").font(.caption2).foregroundColor(.secondary)
        }.playerCard()
    }
    private var latencyCard: some View {
        VStack(alignment:.leading, spacing:12) {
            HStack {
                Label("翻译延迟",systemImage:"clock").font(.subheadline.bold())
                Spacer()
                Text(model.active ? String(format:"%.2f× 播放",model.playbackRate) : "首音 / 积压").font(.caption).foregroundColor(.secondary)
            }
            ForEach(latencyChannels,id:\.self) { channel in
                let badge = model.latencyBadges.first { $0.channel == channel }
                let first = badge?.firstRenderMs
                let waiting = badge?.waitingMs
                let queue = badge?.queuedMs
                HStack(spacing:12) {
                    Text(latencyChannelName(channel)).font(.caption.bold()).frame(minWidth:60,alignment:.leading)
                    Spacer(minLength:0)
                    latencyValue(waiting != nil && first == nil ? "等待首音" : "首译音", first ?? waiting, color: first == nil ? .secondary : .blue)
                    Divider().frame(height:32)
                    latencyValue("播放积压",queue,color: (queue ?? 0) >= 1000 ? .orange : .primary)
                }.accessibilityElement(children:.combine)
            }
            Text("首译音为本次首次有效输入至播放引擎；积压是本机队列，不代表逐句延迟或蓝牙实际延迟。").font(.caption2).foregroundColor(.secondary)
        }.playerCard()
    }
    private var latencyChannels: [Int] {
        let channels = Translator.channels(for:model.mode,direction:model.direction)
        return model.mode == .conversation && model.swapped ? channels.reversed().map { $0 } : channels
    }
    private func latencyChannelName(_ channel:Int) -> String {
        if !model.mode.dialog { return "译音" }
        if model.mode == .speaker { return channel == 0 ? "我的译文" : "对方译文" }
        if model.mono { return "双耳" }
        return (channel == 0) != model.swapped ? "左耳" : "右耳"
    }
    private func latencyValue(_ label:String,_ ms:Int?,color:Color) -> some View {
        VStack(alignment:.trailing,spacing:3) {
            Text(label).font(.caption2).foregroundColor(.secondary)
            Text(ms.map { String(format:"%.1f 秒",Double($0)/1000) } ?? "—")
                .font(.subheadline.monospacedDigit().bold()).foregroundColor(color)
        }
    }
    private var mediaCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { importer = true } label: { Label(model.mediaName.isEmpty ? "选择本地音视频" : model.mediaName, systemImage: "folder") }.disabled(engaged)
            if model.mediaDuration > 0 {
                PlayerLayerView(player: model.media.player).frame(height: 180).background(Color.black).cornerRadius(10)
                Slider(value: Binding(get: { dragging ? seekValue : min(model.mediaDuration,model.mediaPosition) }, set: { seekValue=$0 }), in: 0...max(0.1,model.mediaDuration), onEditingChanged: { editing in
                    dragging=editing; if !editing { model.seek(seekValue) }
                }).disabled(model.busy)
                HStack { Text(time(model.mediaPosition)); Spacer(); Text(time(model.mediaDuration)) }.font(.caption.monospacedDigit())
            }
        }.playerCard()
    }
    private func time(_ value: Double) -> String { let n = Int(max(0,value));return String(format:"%02d:%02d",n/60,n%60) }
    private var captionPanel: some View {
        VStack(spacing:12) {
            HStack {
                Label("实时字幕",systemImage:"text.alignleft").font(.subheadline.bold());Spacer()
                let selected = captionChoice == 0 ? model.input : (captionChoice == 2 && model.mode.dialog ? model.translatedRight : model.translatedLeft)
                if !selected.visibleRows.isEmpty {
                    Button { UIPasteboard.general.string=selected.visibleRows.map(\.text).joined(separator:"\n") } label: {
                        Image(systemName:"doc.on.doc").accessibilityLabel("复制当前字幕")
                    }
                }
            }
            #if DEBUG
            if model.captionLayoutPreview {
                Text("字幕样式预览 · 示例文本，非真实翻译").font(.caption.bold()).foregroundColor(.orange)
            }
            #endif
            Picker("字幕",selection:$captionChoice) {
                Text("原文").tag(0)
                Text(model.mode.dialog ? "我的译文" : "译文").tag(1)
                if model.mode.dialog { Text("对方译文").tag(2) }
            }.pickerStyle(.segmented)
            if captionChoice == 0 { RollingCaptionCard(title:"原文",track:model.input,color:.primary).id(0) }
            else if captionChoice == 2 && model.mode.dialog { RollingCaptionCard(title:"对方译文",track:model.translatedRight,color:.green).id(2) }
            else { RollingCaptionCard(title:model.mode.dialog ? "我的译文" : "译文",track:model.translatedLeft,color:.blue).id(1) }
        }.playerCard()
    }
}

@MainActor struct SettingsView: View {
    @ObservedObject var model: Translator
    @Binding var consent: Bool
    @Binding var introDone: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var reveal = false
    @State private var page = 0
    private var engaged: Bool { model.active || model.busy || model.paused }
    var body: some View {
        NavigationView {
            Form {
                if !introDone {
                    Section {
                        Image(systemName: page == 0 ? "headphones" : "gearshape").font(.largeTitle).foregroundColor(.blue)
                        Text(page == 0 ? "让不同语言自然对话" : "选择你的翻译语言").font(.title2.bold())
                        Text("第 \(page+1) 步 / 2").foregroundColor(.secondary)
                    }
                }
                if introDone || page == 0 {
                    Section(header: Text("1 · 连接与隐私")) {
                        Text("Gemini 4 Live Translate · 专用语音翻译").font(.subheadline)
                        if reveal { TextField("Google AI Studio API Key", text: $key).autocapitalization(.none).disableAutocorrection(true) }
                        else { SecureField("Google AI Studio API Key", text: $key).autocapitalization(.none).disableAutocorrection(true) }
                        Toggle("显示正在输入的 Key", isOn: $reveal)
                        Button("安全保存 Key") { model.saveKey(key); key = ""; reveal = false }.disabled(engaged || key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        Text(model.keySaved ? "已保存在本机 Keychain" : "尚未配置").foregroundColor(.secondary)
                        Link("获取 Google AI Studio API Key", destination: URL(string:"https://aistudio.google.com/app/apikey")!)
                        Toggle("已告知谈话参与者并同意音频发往 Google", isOn: $consent)
                            .onChange(of: consent) { allowed in if !allowed && engaged { model.stop("已撤回音频上传同意") } }
                        Text("免费层数据可能用于改进服务；配额及费用由你自己的 Google 项目决定。").font(.caption)
                        Button("测试连接") { model.connectionTest() }.disabled(!model.keySaved || engaged)
                        Text(model.status).font(.caption)
                        DisclosureGroup("高级连接设置") {
                            Toggle("直接 Key 连接（兼容模式）", isOn: $model.direct).disabled(engaged)
                            Text("默认使用短期凭证；兼容模式会在 Google WSS URL 使用 Key。").font(.caption)
                            Button("删除 Key", role:.destructive) { model.removeKey();key="" }.disabled(engaged)
                            Link("查看项目额度", destination: URL(string:"https://aistudio.google.com/rate-limit")!)
                        }
                    }
                }
                if introDone || page == 1 {
                    Section(header: Text("2 · 默认场景与语言")) {
                        Toggle("智能追赶播放（双耳实验）",isOn:$model.catchUp).disabled(engaged)
                        Text("默认关闭，直通原速低延迟；仅双耳模式可选开启作对照测试。").font(.caption)
                        Picker("模式", selection:Binding(get:{model.mode},set:{model.chooseMode($0)})) { ForEach(Translator.Mode.allCases,id:\.self) { Text($0.rawValue).tag($0) } }.disabled(engaged)
                        Picker(!model.mode.dialog ? "译文语言" : "我的语言", selection:$model.left) { ForEach(Language.allCases) { Text($0.label).tag($0) } }.disabled(engaged)
                        Button("恢复手机系统语言") { model.left=Language.systemDefault }.disabled(engaged)
                        if model.mode.dialog {
                            Toggle("自动识别对方语言", isOn:$model.autoPeer).disabled(engaged)
                            if model.autoPeer {
                                Picker("未识别前的对方语言", selection:$model.right) { ForEach(Language.allCases) { Text($0.label).tag($0) } }.disabled(engaged)
                                Text("你可以先说话，暂时译为\(model.fallbackPeer.label)。识别到不同的对方语言后自动切换；若目标语言变化，切换期间的语音可能需要重说。").font(.caption)
                            } else {
                                Picker("对方语言", selection:$model.right) { ForEach(Language.allCases) { Text($0.label).tag($0) } }.disabled(engaged)
                            }
                            if model.mode == .conversation {
                                Picker("翻译方向", selection:$model.direction) { ForEach(Translator.Direction.allCases,id:\.self) { Text($0.rawValue).tag($0) } }.disabled(engaged)
                                Toggle("双耳同声（仅单方向）", isOn:$model.mono).disabled(engaged)
                                Toggle("交换左右耳", isOn:$model.swapped)
                                Button("测试左右耳分离") { model.testChannels() }.disabled(engaged)
                                Text("两人各戴一只耳机，关闭系统单声道/空间音频。\n当前输出：\(model.route)").font(.caption)
                            } else {
                                Text("耳机 + 外放默认自动交替，适合问路、购物等短对话。").font(.caption)
                                if model.splitSupported {
                                    Toggle("独立并行输出（实验）",isOn:$model.preferParallel).disabled(engaged)
                                    Text("需支持双路音频的耳机；不确定时保持关闭。").font(.caption)
                                }
                            }
                        } else { Text("本地媒体支持独立音量。系统广播为实验功能，必须亲自授权，受 iOS 与内容保护限制。").font(.caption) }
                    }
                }
                if introDone {
                    Section(header: Text("延迟诊断")) {
                        Text(model.latencyText).font(.caption.monospacedDigit()).textSelection(.enabled)
                        Text("仅统计本次会话首次有效输入与每个声道首包；不代表每句话的真实端到端延迟。").font(.caption)
                    }
                }
                if !introDone {
                    Section {
                        if page == 0 { Button("下一步") { page=1 }.disabled(!model.keySaved || !consent || engaged) }
                        else {
                            Button("完成，开始使用") { introDone=true;dismiss() }
                                .disabled(model.mode.dialog && ((!model.autoPeer && model.left.sameSpokenLanguage(as:model.right)) || (model.mode == .conversation && model.mono && model.direction == .both)))
                            Button("上一步") { page=0 }
                        }
                    }
                }
            }.navigationTitle(introDone ? "设置" : "首次使用")
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button(introDone ? "完成" : "稍后") { key="";dismiss() } } }
        }.navigationViewStyle(.stack)
    }
}
struct GainRow: View {
    let label: String
    @Binding var value: Double
    var body: some View {
        HStack { Text(label).font(.subheadline).lineLimit(1); Slider(value:$value,in:0...1).accessibilityLabel(label); Text("\(Int(value*100))%").font(.caption.monospacedDigit()).frame(width:42,alignment:.trailing) }
    }
}
private extension View {
    func playerCard() -> some View { padding(16).frame(maxWidth:.infinity,alignment:.leading).background(Color(UIColor.secondarySystemGroupedBackground)).cornerRadius(18) }
}

struct SystemBroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame:.zero)
        picker.preferredExtension = (Bundle.main.bundleIdentifier ?? "com.yanbinzou.livetranslator") + ".broadcast"
        picker.showsMicrophoneButton = false
        return picker
    }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView,context:Context) {}
}


private struct RollingCaptionCard: View {
    let title:String
    let track:CaptionTrack
    let color:Color
    @State private var follow=true
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(title).font(.caption.bold()).foregroundColor(.secondary)
                Spacer()
                if !follow { Button("回到最新") { follow=true }.font(.caption) }
            }
            if track.visibleRows.isEmpty {
                Text("等待语音…").foregroundColor(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:10) {
                            ForEach(track.visibleRows) { row in
                                let latest = track.visibleRows.last?.id == row.id
                                Text(row.text).font(latest ? .body.weight(.semibold) : .body)
                                    .foregroundColor(latest ? color : Color.secondary)
                                    .frame(maxWidth:.infinity,alignment:.leading)
                                    .padding(.vertical,4).textSelection(.enabled).id(row.id)
                            }
                            Color.clear.frame(height:1).id("latest")
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    .frame(height:150)
                    .simultaneousGesture(DragGesture(minimumDistance:12).onChanged { _ in follow=false })
                    .onAppear { proxy.scrollTo("latest",anchor:.bottom) }
                    .onChange(of:track.revision) { _ in
                        if follow { proxy.scrollTo("latest",anchor:.bottom) }
                    }
                    .onChange(of:follow) { value in if value { proxy.scrollTo("latest",anchor:.bottom) } }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
