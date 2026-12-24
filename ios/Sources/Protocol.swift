import Foundation

enum Language: String, CaseIterable, Identifiable {
    case chinese = "zh-Hans"
    case traditional = "zh-Hant"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"
    case french = "fr"
    case german = "de"
    case spanish = "es"
    case russian = "ru"
    case thai = "th"
    case vietnamese = "vi"
    case indonesian = "id"
    case malay = "ms"
    case arabic = "ar"
    case hindi = "hi"
    case italian = "it"
    case portugueseBR = "pt-BR"
    case portuguesePT = "pt-PT"
    case filipino = "fil"
    case afrikaans = "af"
    case akan = "ak"
    case albanian = "sq"
    case amharic = "am"
    case armenian = "hy"
    case azerbaijani = "az"
    case basque = "eu"
    case belarusian = "be"
    case bengali = "bn"
    case bulgarian = "bg"
    case burmese = "my"
    case catalan = "ca"
    case croatian = "hr"
    case czech = "cs"
    case danish = "da"
    case dutch = "nl"
    case estonian = "et"
    case finnish = "fi"
    case galician = "gl"
    case georgian = "ka"
    case greek = "el"
    case gujarati = "gu"
    case hausa = "ha"
    case hebrew = "he"
    case hungarian = "hu"
    case icelandic = "is"
    case javanese = "jv"
    case kannada = "kn"
    case kazakh = "kk"
    case khmer = "km"
    case kinyarwanda = "rw"
    case lao = "lo"
    case latvian = "lv"
    case lithuanian = "lt"
    case macedonian = "mk"
    case malayalam = "ml"
    case marathi = "mr"
    case mongolian = "mn"
    case nepali = "ne"
    case norwegian = "nb"
    case persian = "fa"
    case polish = "pl"
    case punjabi = "pa"
    case romanian = "ro"
    case serbian = "sr"
    case sindhi = "sd"
    case sinhala = "si"
    case slovak = "sk"
    case slovenian = "sl"
    case sundanese = "su"
    case swahili = "sw"
    case swedish = "sv"
    case tamil = "ta"
    case telugu = "te"
    case turkish = "tr"
    case ukrainian = "uk"
    case urdu = "ur"
    case uzbek = "uz"
    case zulu = "zu"
    // Map regional BCP-47 tags used by iOS and Gemini to supported targets.
    static func fromCode(_ code: String) -> Language? {
        let tag=code.replacingOccurrences(of:"_",with:"-").lowercased()
        let parts=tag.split(separator:"-").map(String.init)
        guard let base=parts.first else { return nil }
        if base == "zh" {
            return parts.contains("hant") || parts.contains("tw") || parts.contains("hk") || parts.contains("mo") ? .traditional : .chinese
        }
        if base == "pt" { return parts.dropFirst().contains("pt") ? .portuguesePT : .portugueseBR }
        if base == "no" || base == "nb" { return .norwegian }
        if base == "iw" { return .hebrew }
        if base == "in" { return .indonesian }
        if base == "tl" { return .filipino }
        return allCases.first { $0.rawValue.lowercased() == tag } ?? allCases.first { $0.rawValue.lowercased() == base }
    }
    static var systemDefault: Language {
        Locale.preferredLanguages.lazy.compactMap { fromCode($0) }.first ?? .english
    }
    func sameSpokenLanguage(as other: Language) -> Bool {
        self == other ||
        ([Language.chinese,.traditional].contains(self) && [Language.chinese,.traditional].contains(other)) ||
        ([Language.portugueseBR,.portuguesePT].contains(self) && [Language.portugueseBR,.portuguesePT].contains(other))
    }
    var id: String { rawValue }
    var label: String {
        switch self {
        case .chinese: return "简体中文"
        case .traditional: return "繁體中文"
        case .english: return "英语 · English"
        case .japanese: return "日语 · 日本語"
        case .korean: return "韩语 · 한국어"
        case .french: return "法语"
        case .german: return "德语"
        case .spanish: return "西班牙语"
        case .russian: return "俄语"
        case .thai: return "泰语"
        case .vietnamese: return "越南语"
        case .indonesian: return "印尼语"
        case .malay: return "马来语"
        case .arabic: return "阿拉伯语"
        case .hindi: return "印地语"
        case .italian: return "意大利语"
        case .portugueseBR: return "葡萄牙语（巴西）"
        case .portuguesePT: return "葡萄牙语（葡萄牙）"
        case .filipino: return "菲律宾语"
        case .afrikaans: return "南非荷兰语"
        case .akan: return "阿坎语"
        case .albanian: return "阿尔巴尼亚语"
        case .amharic: return "阿姆哈拉语"
        case .armenian: return "亚美尼亚语"
        case .azerbaijani: return "阿塞拜疆语"
        case .basque: return "巴斯克语"
        case .belarusian: return "白俄罗斯语"
        case .bengali: return "孟加拉语"
        case .bulgarian: return "保加利亚语"
        case .burmese: return "缅甸语"
        case .catalan: return "加泰罗尼亚语"
        case .croatian: return "克罗地亚语"
        case .czech: return "捷克语"
        case .danish: return "丹麦语"
        case .dutch: return "荷兰语"
        case .estonian: return "爱沙尼亚语"
        case .finnish: return "芬兰语"
        case .galician: return "加利西亚语"
        case .georgian: return "格鲁吉亚语"
        case .greek: return "希腊语"
        case .gujarati: return "古吉拉特语"
        case .hausa: return "豪萨语"
        case .hebrew: return "希伯来语"
        case .hungarian: return "匈牙利语"
        case .icelandic: return "冰岛语"
        case .javanese: return "爪哇语"
        case .kannada: return "卡纳达语"
        case .kazakh: return "哈萨克语"
        case .khmer: return "高棉语"
        case .kinyarwanda: return "卢旺达语"
        case .lao: return "老挝语"
        case .latvian: return "拉脱维亚语"
        case .lithuanian: return "立陶宛语"
        case .macedonian: return "马其顿语"
        case .malayalam: return "马拉雅拉姆语"
        case .marathi: return "马拉地语"
        case .mongolian: return "蒙古语"
        case .nepali: return "尼泊尔语"
        case .norwegian: return "挪威语"
        case .persian: return "波斯语"
        case .polish: return "波兰语"
        case .punjabi: return "旁遮普语"
        case .romanian: return "罗马尼亚语"
        case .serbian: return "塞尔维亚语"
        case .sindhi: return "信德语"
        case .sinhala: return "僧伽罗语"
        case .slovak: return "斯洛伐克语"
        case .slovenian: return "斯洛文尼亚语"
        case .sundanese: return "巽他语"
        case .swahili: return "斯瓦希里语"
        case .swedish: return "瑞典语"
        case .tamil: return "泰米尔语"
        case .telugu: return "泰卢固语"
        case .turkish: return "土耳其语"
        case .ukrainian: return "乌克兰语"
        case .urdu: return "乌尔都语"
        case .uzbek: return "乌兹别克语"
        case .zulu: return "祖鲁语"
        }
    }
}

// Only consume provider-identified input transcripts, never output language.
// Lock one peer per conversation; ignore brief noise, own language and unknown tags.
struct PeerLanguageDetector {
    private var candidate: Language?
    private var evidence = 0
    private(set) var locked: Language?
    mutating func observe(code: String?, text: String, own: Language) -> Language? {
        guard locked == nil, let code=code, let language=Language.fromCode(code) else { return nil }
        if language.sameSpokenLanguage(as:own) { candidate=nil; evidence=0; return nil }
        let letters=text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letters>0 else { return nil }
        if candidate != language { candidate=language; evidence=0 }
        evidence += letters
        let threshold = [Language.chinese,.traditional,.japanese,.korean].contains(language) ? 3 : 6
        guard evidence>=threshold else { return nil }
        locked=language
        return language
    }
}

enum LiveIssue: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(s) = self { return s }; return "未知错误" }
}

enum Wire {
    static let model = "models/gemini-4-live-translate"
    static let host = "generativelanguage.googleapis.com"
    static func setup(_ lang: Language, fastPhrases: Bool = false) -> [String: Any] {
        var result: [String: Any] = ["model": model, "inputAudioTranscription": [:] as [String: Any],
         "outputAudioTranscription": [:] as [String: Any],
         "generationConfig": ["responseModalities": ["AUDIO"],
          "translationConfig": ["targetLanguageCode": lang.rawValue, "echoTargetLanguage": false]]]
        if fastPhrases {
            result["systemInstruction"] = ["parts": [["text": "Translate incrementally in short meaningful phrases as soon as their meaning is clear, during continuous speech. Keep the meaning accurate and complete; do not omit facts or invent content."]]]
        }
        return result
    }
    static func pcm(_ data: Data) -> [String: Any] {
        ["realtimeInput": ["audio": ["mimeType": "audio/pcm;rate=16000", "data": data.base64EncodedString()]]]
    }
    static func text(_ obj: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }
    static func decode(_ bytes: Data) throws -> [String: Any] {
        guard bytes.count <= 1_048_576,
              let result = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw LiveIssue.message("服务器数据格式不正确")
        }
        return result
    }
    static func audio(_ obj: [String: Any]) throws -> [Data] {
        let server = obj["serverContent"] as? [String: Any]
        let turn = server?["modelTurn"] as? [String: Any]
        let parts = turn?["parts"] as? [[String: Any]] ?? []
        return try parts.compactMap { part in
            guard let inline = part["inlineData"] as? [String: Any] else { return nil }
            guard let mime = inline["mimeType"] as? String,
                  mime.lowercased().split(separator: ";").first == "audio/pcm",
                  let encoded = inline["data"] as? String, let data = Data(base64Encoded: encoded),
                  data.count % 2 == 0 else { throw LiveIssue.message("服务器 PCM 格式无效") }
            let rate = mime.lowercased().split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("rate=") }
            guard rate.isEmpty || rate == ["rate=24000"] else {
                throw LiveIssue.message("服务器 PCM 采样率不支持")
            }
            return data
        }
    }
    static func error(_ code: Int) -> String {
        switch code {
        case 401, 403, 16, 7: return "鉴权失败：检查 API Key 和模型权限"
        case 429, 8: return "项目配额不足或请求频率受限"
        case 404, 5: return "模型不可用或项目没有权限"
        case 409, 1008: return "会话策略或空闲超时"
        default: return "Google 接口失败（\(code)）"
        }
    }
}

struct PCMFramer {
    private(set) var pending = Data()
    mutating func append(_ data: Data) -> [Data] {
        pending.append(data)
        var blocks: [Data] = []
        while pending.count >= 3200 {
            blocks.append(Data(pending.prefix(3200)))
            pending.removeFirst(3200)
        }
        return blocks
    }
    mutating func finish() -> Data {
        let result = pending
        pending.removeAll()
        return result
    }
}


// Streaming transcription fragments are deltas, not complete sentences.
// Segment at punctuation or readable length. Never claim phrase timings;
// the visual segmentation is independent of the PCM playback buffer.
struct CaptionRow: Identifiable,Equatable {
    let id:Int
    let text:String
}
struct CaptionTrack: Equatable {
    private(set) var rows:[CaptionRow] = []
    private(set) var pending = ""
    private(set) var revision = 0
    private var nextID = 0
    private var lastUpdate:Date?
    var visibleRows:[CaptionRow] {
        let current=pending.trimmingCharacters(in:.whitespacesAndNewlines)
        return current.isEmpty ? rows : rows + [CaptionRow(id:nextID,text:current)]
    }
    mutating func append(_ fragment:String, now:Date = Date()) {
        guard !fragment.isEmpty else { return }
        for c in fragment {
            // English full stops are only split once whitespace arrives, avoiding 3.14.
            if c.isWhitespace,pending.last == "." { commit() }
            if c.isNewline { commit(); continue }
            if pending.isEmpty && c.isWhitespace { continue }
            pending.append(c)
            let cjk=c.unicodeScalars.contains { (0x2E80...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
            if "。！？!?；;".contains(c) || (pending.count >= 36 && cjk) ||
                (pending.count >= 55 && c.isWhitespace) || pending.count >= 85 { commit() }
        }
        lastUpdate=now;revision &+= 1
    }
    mutating func flushIfIdle(now:Date = Date()) {
        guard !pending.isEmpty,let lastUpdate=lastUpdate,now.timeIntervalSince(lastUpdate) >= 1.5 else { return }
        commit();revision &+= 1
    }
    mutating func flush() { guard !pending.isEmpty else { return };commit();revision &+= 1 }
    private mutating func commit() {
        let line=pending.trimmingCharacters(in:.whitespacesAndNewlines)
        pending=""
        if !line.isEmpty {
            rows.append(CaptionRow(id:nextID,text:line));nextID &+= 1
            if rows.count>60 { rows.removeFirst(rows.count-60) }
        }
    }
}
