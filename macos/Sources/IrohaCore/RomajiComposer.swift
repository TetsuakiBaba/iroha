import Foundation

/// ローマ字入力を逐次ひらがなに変換する合成器。
/// MS-IME/mozc互換の規則:
///   - 「nn」「n'」→「ん」、「n」+子音 →「ん」+子音
///   - 同一子音の連続 →「っ」（tch も「っ」+ ch）
///   - 対応しない文字はそのまま通す
public struct RomajiComposer: Sendable, Equatable {
    /// 確定済みのかな文字列
    public private(set) var text: String = ""
    /// 未解決のローマ字（例: "ky" の状態）
    public private(set) var pending: String = ""
    /// 打鍵されたままの文字列（F9/F10の英数変換用）
    public private(set) var raw: String = ""
    /// rawが表示内容と対応しているか（かな部分を削除するとずれるためfalseになる）
    public private(set) var rawIsReliable: Bool = true
    /// `text` の 1 文字ごとに、どのローマ字にもならず英字のまま出した文字か（`text` と同じ長さ）。
    /// 「tes」+「t」の「s」のように、あとの打鍵（Backspace のあとの母音）とつなげ直す対象を見分ける（issue #4、2026-12-01）
    private var literalMarks: [Bool] = []

    /// 変換テーブル（句読点スタイルを反映したもの）
    private let table: [String: String]

    /// - Parameters:
    ///   - commaText: 「,」キーで入力する文字（"、" または "，"）
    ///   - periodText: 「.」キーで入力する文字（"。" または "．"）
    public init(commaText: String = "、", periodText: String = "。") {
        var table = Self.defaultTable
        table[","] = commaText
        table["."] = periodText
        self.table = table
    }

    /// 画面表示用の未確定文字列（かな + 未解決ローマ字）
    public var display: String { text + pending }

    public var isEmpty: Bool { text.isEmpty && pending.isEmpty }

    public mutating func input(_ character: Character) {
        raw.append(character)
        // 大文字を区別するキー（「zL」→「⇒」）は小文字にする前に引く
        if let exact = Self.caseSensitiveTable[pending + String(character)] {
            appendText(exact)
            pending = ""
            return
        }
        // 英字は小文字に正規化して扱う
        let c = Character(character.lowercased())
        if pending.isEmpty { rejoinLiteralTail(with: c) }
        pending.append(c)
        resolve()
    }

    public mutating func input(_ string: String) {
        for c in string { input(c) }
    }

    /// 表示上の末尾1文字を削除する
    public mutating func deleteBackward() {
        if !pending.isEmpty {
            pending.removeLast()
            // 未解決ローマ字の削除はrawと1対1で対応する
            if !raw.isEmpty { raw.removeLast() }
        } else if !text.isEmpty {
            text.removeLast()
            if !literalMarks.isEmpty { literalMarks.removeLast() }
            // かな1文字は複数打鍵に対応するためrawとの対応が崩れる
            rawIsReliable = false
        }
    }

    /// 未解決の末尾を確定する（"n" → "ん"、それ以外はそのまま残す）。
    /// 確定したあとは、英字のまま出した文字もあとの打鍵とつなげ直さない
    public mutating func flush() {
        while !pending.isEmpty {
            if let value = self.table[pending] {
                appendText(value)
                pending = ""
            } else {
                // 先頭から可能な限り変換し、残りは文字として確定
                let before = pending
                forceResolveHead()
                if pending == before {
                    appendText(String(pending.removeFirst()))
                }
            }
        }
        literalMarks = Array(repeating: false, count: text.count)
    }

    /// 確定済みかなの先頭に文字列を挿入する（固定表示を解除して読みに戻すときに使う）
    public mutating func prependText(_ kana: String) {
        guard !kana.isEmpty else { return }
        text = kana + text
        literalMarks = Array(repeating: false, count: text.count - literalMarks.count) + literalMarks
        // 挿入したかなは打鍵列と対応しないためrawは使えなくなる
        raw = ""
        rawIsReliable = false
    }

    /// 確定済みかなを丸ごと置き換える（打ち間違いの自動訂正で読みを直すときに使う）。
    /// 置き換えた読みは打鍵列と対応しなくなるので `raw`（F9/F10の英数変換）は捨てる
    public mutating func replaceText(_ kana: String) {
        text = kana
        literalMarks = Array(repeating: false, count: text.count)
        raw = ""
        rawIsReliable = false
    }

    public mutating func clear() {
        text = ""
        literalMarks = []
        pending = ""
        raw = ""
        rawIsReliable = true
    }

    // MARK: - 変換規則

    private mutating func resolve() {
        while !pending.isEmpty {
            let canExtend = Self.prefixes.contains(pending)
            if let exact = self.table[pending], !canExtend {
                appendText(exact)
                pending = ""
                continue
            }
            if canExtend {
                return  // 次の入力を待つ（例: "k", "n", "ch"）
            }
            forceResolveHead()
        }
    }

    /// pending がどのキーの接頭辞でもないときに先頭部分を強制的に解決する
    private mutating func forceResolveHead() {
        // 最長一致する完全なキーを探す（例: "nk" → "n"=ん を出して "k" を残す）
        for length in stride(from: pending.count - 1, through: 1, by: -1) {
            let prefix = String(pending.prefix(length))
            if let value = self.table[prefix] {
                appendText(value)
                pending.removeFirst(length)
                return
            }
        }
        // 促音: 同一子音の連続、または tch
        if pending.count >= 2 {
            let c0 = pending[pending.startIndex]
            let c1 = pending[pending.index(after: pending.startIndex)]
            if (c0 == c1 && Self.sokuonConsonants.contains(c0)) || (c0 == "t" && c1 == "c") {
                appendText("っ")
                pending.removeFirst()
                return
            }
        }
        // 「n」+子音（および単独の n の確定）→「ん」
        if pending.first == "n" {
            appendText("ん")
            pending.removeFirst()
            return
        }
        // 変換不能な文字はそのまま出力（あとの打鍵とつなげ直せるように印を付ける）
        appendText(String(pending.removeFirst()), literal: true)
    }

    /// `text` の末尾に足し、足した文字の印を付ける
    private mutating func appendText(_ string: String, literal: Bool = false) {
        let before = text.count
        text += string
        let added = text.count - before
        if added > 0 {
            literalMarks += Array(repeating: literal, count: added)
        }
        // 結合文字が前の文字と 1 文字になったときなど、長さがずれたら印を作り直す（つなげ直さない側に倒す）
        if literalMarks.count != text.count {
            literalMarks = Array(repeating: false, count: text.count)
        }
    }

    /// 未解決のローマ字が無いところへ `character` を打ったとき、`text` の末尾にある英字のまま出した文字と
    /// つなげるとローマ字（の途中）になるなら、その文字を未解決のローマ字に戻す。
    /// 「tes」+「t」で「s」が英字のまま出たあと、Backspace で「t」を消して「u」を打つと「す」になる。
    /// 「てsと」から「と」を消して「u」を打ったときも同じ（issue #4）
    private mutating func rejoinLiteralTail(with character: Character) {
        guard literalMarks.count == text.count, literalMarks.last == true else { return }
        let tailLength = literalMarks.reversed().prefix(while: { $0 }).count
        let tail = String(text.suffix(tailLength))
        // つなげるのは最も長いもの（「zq」の「q」を消して「h」→「zh」）
        for length in stride(from: tail.count, through: 1, by: -1) {
            let candidate = String(tail.suffix(length)) + String(character)
            if self.table[candidate] != nil || Self.prefixes.contains(candidate) {
                text.removeLast(length)
                literalMarks.removeLast(length)
                pending = String(tail.suffix(length))
                return
            }
        }
    }

    private static let sokuonConsonants = Set("bcdfghjklmpqrstvwxyz")

    /// Google日本語入力（Mozc の romanji-hiragana.tsv）と同じ綴りを受け付ける（2026-11-24 に照合して足りない綴りを足した）
    static let defaultTable: [String: String] = [
        // 母音
        "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お",
        // か行
        "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
        "kya": "きゃ", "kyi": "きぃ", "kyu": "きゅ", "kye": "きぇ", "kyo": "きょ",
        "kwa": "くぁ", "kwi": "くぃ", "kwu": "くぅ", "kwe": "くぇ", "kwo": "くぉ",
        "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
        "gya": "ぎゃ", "gyi": "ぎぃ", "gyu": "ぎゅ", "gye": "ぎぇ", "gyo": "ぎょ",
        "gwa": "ぐぁ", "gwi": "ぐぃ", "gwu": "ぐぅ", "gwe": "ぐぇ", "gwo": "ぐぉ",
        // さ行
        "sa": "さ", "si": "し", "su": "す", "se": "せ", "so": "そ",
        "sha": "しゃ", "shi": "し", "shu": "しゅ", "she": "しぇ", "sho": "しょ",
        "sya": "しゃ", "syi": "しぃ", "syu": "しゅ", "sye": "しぇ", "syo": "しょ",
        "swa": "すぁ", "swi": "すぃ", "swu": "すぅ", "swe": "すぇ", "swo": "すぉ",
        "za": "ざ", "zi": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
        "ja": "じゃ", "ji": "じ", "ju": "じゅ", "je": "じぇ", "jo": "じょ",
        "jya": "じゃ", "jyi": "じぃ", "jyu": "じゅ", "jye": "じぇ", "jyo": "じょ",
        "zya": "じゃ", "zyi": "じぃ", "zyu": "じゅ", "zye": "じぇ", "zyo": "じょ",
        "zwa": "ずぁ", "zwi": "ずぃ", "zwu": "ずぅ", "zwe": "ずぇ", "zwo": "ずぉ",
        // た行
        "ta": "た", "ti": "ち", "tu": "つ", "te": "て", "to": "と",
        "cha": "ちゃ", "chi": "ち", "chu": "ちゅ", "che": "ちぇ", "cho": "ちょ",
        "tya": "ちゃ", "tyi": "ちぃ", "tyu": "ちゅ", "tye": "ちぇ", "tyo": "ちょ",
        "cya": "ちゃ", "cyi": "ちぃ", "cyu": "ちゅ", "cye": "ちぇ", "cyo": "ちょ",
        "tsu": "つ", "tsa": "つぁ", "tsi": "つぃ", "tse": "つぇ", "tso": "つぉ",
        "tha": "てゃ", "thi": "てぃ", "thu": "てゅ", "the": "てぇ", "tho": "てょ",
        "twa": "とぁ", "twi": "とぃ", "twu": "とぅ", "twe": "とぇ", "two": "とぉ",
        "t'i": "てぃ", "t'u": "とぅ", "t'yu": "てゅ",
        "da": "だ", "di": "ぢ", "du": "づ", "de": "で", "do": "ど",
        "dya": "ぢゃ", "dyi": "ぢぃ", "dyu": "ぢゅ", "dye": "ぢぇ", "dyo": "ぢょ",
        "dha": "でゃ", "dhi": "でぃ", "dhu": "でゅ", "dhe": "でぇ", "dho": "でょ",
        "dwa": "どぁ", "dwi": "どぃ", "dwu": "どぅ", "dwe": "どぇ", "dwo": "どぉ",
        "d'i": "でぃ", "d'u": "どぅ", "d'yu": "でゅ",
        // な行
        "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
        "nya": "にゃ", "nyi": "にぃ", "nyu": "にゅ", "nye": "にぇ", "nyo": "にょ",
        "nn": "ん", "n'": "ん",
        // は行
        "ha": "は", "hi": "ひ", "hu": "ふ", "he": "へ", "ho": "ほ",
        "hya": "ひゃ", "hyi": "ひぃ", "hyu": "ひゅ", "hye": "ひぇ", "hyo": "ひょ",
        "fa": "ふぁ", "fi": "ふぃ", "fu": "ふ", "fe": "ふぇ", "fo": "ふぉ",
        "fya": "ふゃ", "fyu": "ふゅ", "fyo": "ふょ",
        "hwa": "ふぁ", "hwi": "ふぃ", "hwe": "ふぇ", "hwo": "ふぉ", "hwyu": "ふゅ",
        "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
        "bya": "びゃ", "byi": "びぃ", "byu": "びゅ", "bye": "びぇ", "byo": "びょ",
        "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
        "pya": "ぴゃ", "pyi": "ぴぃ", "pyu": "ぴゅ", "pye": "ぴぇ", "pyo": "ぴょ",
        // ま行
        "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
        "mya": "みゃ", "myi": "みぃ", "myu": "みゅ", "mye": "みぇ", "myo": "みょ",
        // や行
        "ya": "や", "yu": "ゆ", "yo": "よ", "ye": "いぇ",
        // ら行
        "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
        "rya": "りゃ", "ryi": "りぃ", "ryu": "りゅ", "rye": "りぇ", "ryo": "りょ",
        // わ行
        "wa": "わ", "wi": "うぃ", "wu": "う", "we": "うぇ", "wo": "を",
        "wha": "うぁ", "whi": "うぃ", "whu": "う", "whe": "うぇ", "who": "うぉ",
        "wyi": "ゐ", "wye": "ゑ",
        // ゔ
        "va": "ゔぁ", "vi": "ゔぃ", "vu": "ゔ", "ve": "ゔぇ", "vo": "ゔぉ",
        "vya": "ゔゃ", "vyi": "ゔぃ", "vyu": "ゔゅ", "vye": "ゔぇ", "vyo": "ゔょ",
        // c/q 系（Google日本語入力互換）
        "ca": "か", "ci": "し", "cu": "く", "ce": "せ", "co": "こ",
        "qa": "くぁ", "qi": "くぃ", "qu": "く", "qe": "くぇ", "qo": "くぉ",
        // 小書き
        "la": "ぁ", "li": "ぃ", "lu": "ぅ", "le": "ぇ", "lo": "ぉ",
        "xa": "ぁ", "xi": "ぃ", "xu": "ぅ", "xe": "ぇ", "xo": "ぉ",
        "ltu": "っ", "xtu": "っ", "ltsu": "っ", "xtsu": "っ",
        "lya": "ゃ", "lyi": "ぃ", "lyu": "ゅ", "lye": "ぇ", "lyo": "ょ",
        "xya": "ゃ", "xyi": "ぃ", "xyu": "ゅ", "xye": "ぇ", "xyo": "ょ",
        "lwa": "ゎ", "xwa": "ゎ",
        "xka": "ヵ", "xke": "ヶ", "lka": "ヵ", "lke": "ヶ",
        "xn": "ん",
        // 記号
        "-": "ー", ",": "、", ".": "。", "/": "・",
        "[": "「", "]": "」", "!": "！", "?": "？", "~": "〜",
        // z で始まる記号（2026-11-18）。上の 10 個は Google日本語入力（Mozc の romanji-hiragana.tsv）と同じ、
        // 下は SKK（ddskk の skk-rom-kana-base-rule-list）にだけあるもの。
        // 「z 」（z + スペース）はスペースが変換キーなので、コントローラが `completesKey(with:)` を見て渡す
        "zh": "←", "zj": "↓", "zk": "↑", "zl": "→",
        "z.": "…", "z,": "‥", "z/": "・", "z-": "〜", "z[": "『", "z]": "』",
        "z ": "\u{3000}", "z*": "※", "z0": "○", "z@": "◎", "z:": "゜", "z;": "゛",
        "z{": "【", "z}": "】", "z(": "（", "z)": "）", "zn": "ー",
    ]

    /// 大文字を区別するキー（SKK の「zL」→「⇒」）。`input` は英字を小文字にそろえて `defaultTable` を引くので、
    /// 小文字にする前にこちらを引く。Shift+英字は英字入力を始めるので、コントローラは `completesKey(with:)` が
    /// 真のときだけ合成器へ渡す
    static let caseSensitiveTable: [String: String] = [
        "zL": "⇒",
    ]

    /// 未解決のローマ字にこの文字を足すと、通常の入力では合成器に渡らない文字で終わるキー
    /// （「z」+ スペース、「z」+ Shift+L）がちょうど完成するか。
    /// 大文字は `caseSensitiveTable` だけを見る（「z」+ Shift+H を「zh」とみなして ← にしない）
    public func completesKey(with character: Character) -> Bool {
        let key = pending + String(character)
        if Self.caseSensitiveTable[key] != nil { return true }
        return !character.isUppercase && table[key] != nil
    }

    /// 全キーの真の接頭辞集合（次の入力を待つべきか判定に使う）
    static let prefixes: Set<String> = {
        var set = Set<String>()
        for key in defaultTable.keys {
            var prefix = key
            while prefix.count > 1 {
                prefix.removeLast()
                set.insert(prefix)
            }
        }
        // 「n」+子音 → 「ん」を機能させるため "n" 自体は完全キーにしない代わりに
        // 接頭辞として待つ（na, ni, ... nn, n' の接頭辞なので自動的に含まれる）
        return set
    }()
}
