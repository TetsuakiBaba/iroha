import Cocoa

import InputMethodKit
import IrohaCore
import IrohaDocuments
import IrohaEngine
import IrohaMLX
import IrohaVoice

/// キーイベントを処理するIMEコントローラ。
///
/// - ライブ変換: 入力のたびに読みをLLM（zenz-v3）へ送り、変換結果を未確定文字列として表示
/// - スペースキー: 文節変換モードへ（←→で文節移動、Shift+←→で伸縮、Spaceで候補ウィンドウ、
///   文字を打つと選んでいる文節だけを打ち直す）
/// - Enterで確定、Escでかな表示に戻す/取消、BSで編集
/// - Ctrl+BS: 確定した直後なら確定を取り消し、確定する前の未確定文字列に戻す（`undoCommit`）
/// - F6-F10 / Ctrl+U,I,O,P,T: ひらがな/カタカナ/半角カナ/全角英数/半角英数
/// - Shift+英字: Shiftを押している間だけ英字入力（離すとその英字を固定してかな入力に戻る）
/// - 予測変換（設定・既定OFF）: 読みの先頭が一致する入力履歴の語を最大3件カーソル下の小窓に表示。
///   Tabで選び、選んだまま続きを打つとその候補が入る（`CaretPanel`。未確定文字列には混ぜない）
/// - 打ち間違いの訂正を知らせる小窓: 自動で直したときに「打った読み → 直した読み」を同じ小窓に出す
/// - 句読点スタイルの切り替え（Control+.）の知らせ: 「、。 → ，．」を同じ小窓に出す
@objc(IrohaInputController)
final class IrohaInputController: IMKInputController {

    /// エンジンが読み込むモデルのパス（プロセス起動時に確定。変更は再起動後に反映）。
    /// UserDefaultsの"modelPath"でモデルファイルを差し替えられる
    static let engineModelPath: String = {
        if let path = UserDefaults.standard.string(forKey: "modelPath"), !path.isEmpty {
            return path
        }
        return ZenzEngine.defaultModelPath
    }()

    /// 変換記録から追加学習した LoRA アダプタのパス（UserDefaults "modelAdapterPath"。空なら無し）。
    /// `engineModelPath` と同じくプロセス起動時に確定し、変更は再起動後に反映
    static let engineAdapterPath: String? = {
        if let path = UserDefaults.standard.string(forKey: TrainingSettings.adapterPathKey), !path.isEmpty {
            return path
        }
        return nil
    }()

    /// 学習用ログ（`ConversionLog`）に書くモデル名（ファイル名、拡張子なし。アダプタ使用中は "+アダプタ名"）
    static let engineModelName: String = {
        let base = URL(fileURLWithPath: engineModelPath).deletingPathExtension().lastPathComponent
        guard let adapter = engineAdapterPath else { return base }
        return base + "+" + URL(fileURLWithPath: adapter).deletingPathExtension().lastPathComponent
    }()

    /// 表示用のモデル名（ファイル名。未取得ならその旨）
    static var engineModelDisplayName: String {
        guard FileManager.default.fileExists(atPath: engineModelPath) else {
            return "モデル未取得"
        }
        return engineModelName
    }

    /// かな漢字変換のニューラルネットを動かす仕組み（設定 "inferenceBackend"。プロセス起動時に確定し、
    /// 変更は再起動後に反映）。MLX を選んでいても T5 以外のモデルでは llama.cpp
    static let engineBackend: InferenceBackend = InferenceBackend.resolve(modelPath: engineModelPath)

    /// 変換エンジンはプロセスで1つを共有する（モデルは初回変換時にロード）。
    /// 学習 → ユーザ辞書 → 長い読みの区切り → 異体字の補完 → 辞書ラティス+zenz の順にデコレータで包む
    /// （学習・辞書が空で読みが短ければ素通しなのでふるまいは変わらない）。
    /// 辞書ラティス（azooKey辞書）は候補ウィンドウの候補を読みが正しい語に限るためと、
    /// ユーザ辞書の語を読みの途中に当ててよいか（語の境目か）を決めるために使う。
    /// 辞書がバンドルに無ければzenz単体で動く
    /// 重ね方は iroha-cli・iroha-bench と共通（`EngineAssembly`）
    private static let engine = EngineAssembly.make(
        model: engineBackend == .mlx ? .mlx(mlxEngine) : .llamaCpp(zenz),
        lattice: lattice,
        latticeUse: .candidates,
        notation: { DocumentNotationSettings.configuration },
        userDictionary: { PrivateModeSettings.userDictionary },
        liveTermDictionary: { TermDictionarySettings.liveLookup },
        learning: { LearningSettings.dictionary })

    /// 辞書ラティス。辞書がバンドルに無ければ nil
    private static let lattice: LatticeConverter? = {
        guard let dictionaryURL = LatticeConverter.defaultDictionaryURL() else {
            NSLog("iroha: 辞書ラティスの辞書が見つかりません。zenz単体で変換します")
            return nil
        }
        // 専門辞書（設定 > 辞書・学習）の語は候補ウィンドウの候補を作るときだけ加わる
        return LatticeConverter(dictionaryURL: dictionaryURL) { TermDictionaryStore.shared.current }
    }()

    /// zenzモデルの実体（llama.cpp）。`engineBackend` が MLX なら作られない（static let は初回参照時に作る）
    private static let zenz = ZenzEngine(modelPath: engineModelPath, adapterPath: engineAdapterPath)

    /// MLX で動かす場合のモデルの実体（`engineBackend == .mlx` のときだけ作られる）
    private static let mlxEngine = MLXConversionEngine(modelPath: engineModelPath, adapterPath: engineAdapterPath)

    /// 打ち間違いを読みの段階で直すモデル（既定OFF・設定でON）。モデルが無ければ nil。
    /// 本線は入力の休止で読みそのものを直す（`scheduleTypoCorrection`）。休止より先に
    /// スペースを押したときだけ、読みを書き換えずに候補ウィンドウへ合流させる。
    /// どちらも `ConversionEngine` のデコレータ鎖には入れない（SWIFT-PORT.md §5）。
    ///
    /// モデルはアプリに同梱せず設定でONにしたときに取得するので、**起動時に決め打ちしない**。
    /// 置き場所を1回だけ調べて覚え、取得・削除のときに `invalidateTypoNormalizer()` で捨てる
    /// （ダウンロード直後に再起動なしで効かせるため）
    private static let typoNormalizerLock = NSLock()
    private static var typoNormalizerResolved = false
    private static var typoNormalizerCache: TypoNormalizer?

    static func typoNormalizer() -> TypoNormalizer? {
        typoNormalizerLock.lock()
        defer { typoNormalizerLock.unlock() }
        if !typoNormalizerResolved {
            typoNormalizerCache = TypoNormalizerSettings.makeNormalizer()
            typoNormalizerResolved = true
        }
        return typoNormalizerCache
    }

    /// モデルを取得・削除したときに呼ぶ（次の利用で置き場所を調べ直す）
    static func invalidateTypoNormalizer() {
        typoNormalizerLock.lock()
        typoNormalizerResolved = false
        typoNormalizerCache = nil
        typoNormalizerLock.unlock()
    }

    private enum Mode {
        case composing          // 入力・ライブ変換中
        case segmenting         // 文節変換中（スペースキー押下後）
    }

    /// 文節変換中の1文節
    private struct BunsetsuSegment {
        var reading: String         // ひらがなの読み
        var result: String          // 現在選ばれている変換結果
        var candidates: [String]?   // 取得済みの候補（キャッシュ）
        /// 候補のうち、選んで確定しても学習に記録しないもの。
        /// - ユーザ定義の変換ルール（User Rewriter）の出力: 日付・時刻のように毎回変わる
        /// - ユーザ辞書のうち候補ウィンドウにだけ出す語（ハッシュタグ・定型文など）:
        ///   学習が覚えるとライブ変換に戻ってきてしまう
        var unlearnableCandidates: Set<String> = []
    }

    private var mode: Mode = .composing
    private var composer = IrohaInputController.makeComposer()

    /// スペース押下（文節変換）で 1 回だけ走らせる打ち間違い訂正。候補ウィンドウを開くときに
    /// 待ち合わせる。休止（`typoIdleTask`）で既に直っていれば何も返らない
    private var typoCorrectionTask: Task<TypoCorrection?, Never>?

    /// 入力中の休止で走らせる打ち間違い訂正（読みそのものを直す本線）
    private var typoIdleTask: Task<Void, Never>?
    private var typoIdleGeneration = 0
    /// 直前に自動で直した内容（`original` に戻すため）。直後の Backspace でだけ使える
    private var lastTypoCorrection: (original: String, corrected: String)?
    /// 直後の Backspace で取り消せる状態か（訂正のあと何か打たれたら消える）。
    /// 小窓の寿命はこれに合わせる（出ている ⇒ Backspace で戻せる）
    private var typoUndoAvailable = false {
        didSet { if oldValue, !typoUndoAvailable { hideTypoFeedback() } }
    }
    /// 小窓に出している「何をどう直したか」。出ている間は予測を出さない（同じ小窓を奪い合うため）
    private var typoFeedback: NSAttributedString?
    /// 今の未確定文字列の長さ（UTF-16）。デバッグ表示の窓と鍵のマークをその末尾に合わせる
    private var developerOverlayMarkedLength = 0
    /// 鍵のマーク（`PrivateModeIndicator`）を、キーの処理を終えたアプリのカーソル位置へ置き直す待ち
    private var privateModeIndicatorTask: Task<Void, Never>?
    private static let privateModeIndicatorDelay = Duration.milliseconds(80)
    /// 小窓を出しっぱなしにしないための保険
    private var typoFeedbackTask: Task<Void, Never>?
    /// 小窓のヒント。Backspace の記号（U+232B）はシステムフォントに入っている
    private static let typoFeedbackHint = "⌫ で戻す"
    /// カーソルが動いたあとも古い小窓が残らないよう、これだけ経ったら閉じる
    private static let typoFeedbackLifetime = Duration.seconds(4)
    /// ユーザが取り消した読み。同じ読みをもう一度直しにいかない
    private var typoRejectedReading: String?

    /// 「AIで直す」（`AIFixSettings`）。休止で誤変換の疑いを調べる待ち
    private var aiFixIdleTask: Task<Void, Never>?
    /// 判定・依頼の世代。キーが来たら進めて、古い判定・依頼の結果を捨てる
    private var aiFixGeneration = 0
    /// 窓に「AIで直す」を出している対象（押したときに AI へ送る内容）
    private var aiFixOffer: (reading: String, context: String, shown: String)?
    /// AI に頼んで答えを待っている間のタスク
    private var aiFixRequestTask: Task<Void, Never>?
    /// 窓の知らせ（確認中・このままでよい・失敗）を閉じる待ち
    private var aiFixMessageTask: Task<Void, Never>?
    /// AI の案に差し替えた直後だけ持つ、元の変換（直後の Backspace で戻す）
    private var aiFixUndo: (reading: String, original: String)?
    /// 「今の変換 → AI の案」を `CaretPanel` に出しているか
    private var aiFixFeedbackShown = false
    private var aiFixFeedbackTask: Task<Void, Never>?
    /// AI の案を取り消した読み。同じ読みには窓を出さない
    private var aiFixRejectedReading: String?
    /// AI の答えを待つ上限（押してから待っている操作なので、AI変換の 30 秒より短くする）
    private static let aiFixTimeout = Duration.seconds(10)
    /// 「今の変換 → AI の案」の知らせを閉じるまで（閉じても、次のキーまでは Backspace で戻せる）
    private static let aiFixFeedbackLifetime = Duration.seconds(6)

    /// 差分が文節境界をまたいでいて 1 文節では直せないときに出す「文全体を訂正した候補」。
    /// 選ばれたら先頭の固定部分より後ろの文節をまとめて置き換える（`applyTypoWholeSentenceIfSelected`）
    private var typoWholeSentence: (candidate: String, reading: String, segmentOffset: Int)?

    /// 知らせ（句読点スタイル・プライベートモードの切り替え、変換モデルを使えない）を小窓に出しているか
    /// （予測はこの間だけ小窓を譲る）。どちらも次のキーで閉じる
    private var noticeVisible = false
    /// 知らせを出しっぱなしにしないためのタイマー
    private var noticeTask: Task<Void, Never>?
    /// 切り替えの知らせの寿命（次のキーでも閉じるので、取り消しを待つ訂正の小窓より短くてよい）
    private static let punctuationNoticeLifetime = Duration.seconds(1.5)
    /// 小窓のヒント。同じキーをもう一度押せば戻せる
    private static let punctuationNoticeHint = "⌃. で戻す"
    /// プライベートモードの切り替えの知らせの寿命（句読点より文が長いので少し長く出す）
    private static let privateModeNoticeLifetime = Duration.seconds(2.5)
    /// 変換モデルを使えない知らせの寿命。変換のたびに出し直すので、打ち続けている間は出たままになる
    private static let modelProblemNoticeLifetime = Duration.seconds(4)
    private static let modelProblemNoticeHint = "設定 > モデル"

    /// 句読点スタイル（"、。" または "，．"のセット）
    private static let punctuationStyleKey = "punctuationStyle"
    static var punctuationStyle: String {
        if let style = UserDefaults.standard.string(forKey: punctuationStyleKey),
           style == "、。" || style == "，．" {
            return style
        }
        // 旧設定（読点・句点の個別キー）からの移行
        return UserDefaults.standard.string(forKey: "commaStyle") == "，" ? "，．" : "、。"
    }

    /// 設定（句読点スタイル）を反映したRomajiComposerを作る
    private static func makeComposer() -> RomajiComposer {
        let style = Self.punctuationStyle
        return RomajiComposer(
            commaText: String(style.first ?? "、"),
            periodText: String(style.last ?? "。")
        )
    }

    /// 候補ウィンドウに出す候補数（設定、デフォルト8）
    private var candidateCount: Int {
        let value = UserDefaults.standard.integer(forKey: "candidateCount")
        return value == 0 ? 8 : max(3, min(16, value))
    }
    /// 現在の入力モード（Info.plistのtsInputModeListKeyに対応）
    private var japaneseMode = true

    // MARK: 設定（UserDefaults）

    private static let liveConversionKey = "liveConversion"
    private var liveConversionEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.liveConversionKey) as? Bool ?? true
    }

    // MARK: 状態

    /// F6/F7等による表示の強制上書き（ひらがな・カタカナ・英数）。
    /// 次の入力でfixedChunksへ取り込まれる
    private var displayOverride: String? {
        didSet { if displayOverride == nil { displayOverrideRejectedLearning = nil } }
    }
    /// `displayOverride` が、学習で差し替えた表示を退けて選んだものなら、その学習（確定したら消す）
    private var displayOverrideRejectedLearning: RejectedLearning?

    /// 学習で差し替えた表示（`shown`）を、F6-F10等で別の表示形にして退けたときの記録。
    /// 退けた表示形のまま確定したら、その学習を消す（`forgetRejectedLearnings`）。
    /// Spaceの候補からエンジンの結果に戻して確定したときに学習を消すのと同じ扱い
    private struct RejectedLearning {
        var reading: String
        var engineResult: String
        var shown: String
    }

    /// F6-F10 / Ctrl+U,I,O,P,Tで表示形を指定した部分。
    /// 指定した見た目のまま未確定文字列の先頭に残し、以降の入力ではライブ変換の対象にしない
    private struct FixedChunk {
        enum Kind {
            case display         // F6-F10 / Ctrl+U…T で指定した表示形
            case liveConversion  // Shift+英字で英字入力を始めた時点のライブ変換結果で固定したかな
            case alphabet        // Shift+英字で入力した英字（readingも英字そのまま。かなには戻さない）
            case prediction      // 予測変換で入れた入力履歴の語（読みは履歴の読み。かなには戻さない）
        }
        var reading: String   // 元の読み（BS・Escでかなに戻すときに使う）
        var text: String      // 固定した表示（カタカナ・英数など）
        var kind: Kind = .display
        /// `.prediction` で、候補を入れる前に打っていた読み（Backspace・Escでこの読みに戻す）
        var typedReading: String?
        /// `.alphabet` で、区切り記号で囲んで入れた英字か（Backspace で開き直すときも区切り記号の英字入力に戻す）
        var delimited = false
        /// `.display` で、学習で差し替えた表示を退けて選んだ表示形なら、その学習（確定したら消す）
        var rejectedLearning: RejectedLearning?
    }
    private var fixedChunks: [FixedChunk] = []

    /// 確定の取り消し（Ctrl+Backspace、確定した直後だけ）に使う、確定する前の合成の状態。
    /// 確定に伴う記録（学習・変換記録・入力履歴）も、取り消せる間は書かずにここで持っておき、
    /// 取り消せなくなったとき（次のキー・クリック・フォーカス移動）に書く（`closeCommitUndo`）。
    /// 取り消した確定は本当の確定ではないので、記録に残さない
    private struct CommitUndo {
        var text: String
        var mode: Mode
        var composer: RomajiComposer
        var fixedChunks: [FixedChunk]
        var alphabetRun: String?
        var alphabetRunDelimited: Bool
        var displayOverride: String?
        var displayOverrideRejectedLearning: RejectedLearning?
        var lastConversion: (reading: String, result: String)?
        var segments: [BunsetsuSegment]
        var currentSegmentIndex: Int
        var segmentBaseline: String?
        var segmentEngineBaseline: String?
        var segmentsFromAI: Bool
        var segmentsRetyped: Bool
        var segmentFixedCount: Int
        var compositionHasVoice: Bool
        var voiceUtteranceIDs: [String]
        var recentCommitted: String
        var recentCommittedHasPrivateText: Bool
        var documentContext: String?
        var effects: [() -> Void]
    }
    private var commitUndo: CommitUndo?
    /// 確定の流れの中で作った記録。`commitText` が `commitUndo` に移す
    private var pendingCommitEffects: [() -> Void] = []
    /// Shift+英字で入力中の英字（合成の末尾に付く。nilなら英字入力中でない）。
    /// Shiftを押している間だけ続き、Shiftを離して小文字などを打つと `.alphabet` の固定部分になって
    /// かな入力に戻る（「今日はAIを使う」を1回のEnterで確定できる）。この間 composer は空
    private var alphabetRun: String? {
        didSet { if alphabetRun == nil { alphabetRunDelimited = false } }
    }
    /// 今の英字入力が区切り記号で始めたものか（`DelimitedAlphabetSettings`）。真の間は Shift を離しても
    /// 英字が続き、終わりの記号で終わる。表示では英字の前に開始の記号を出して、英字入力中であることを示す
    private var alphabetRunDelimited = false
    /// 英字入力中の表示（区切り記号で始めたものなら、開始の記号を前に付ける）
    private var alphabetRunDisplay: String {
        guard let alphabetRun else { return "" }
        return alphabetRunDelimited ? String(DelimitedAlphabetSettings.start) + alphabetRun : alphabetRun
    }
    /// 固定部分の表示文字列
    private var fixedText: String { fixedChunks.map(\.text).joined() }
    /// 最後に完了したライブ変換の（読み, 変換結果）
    private var lastConversion: (reading: String, result: String)?
    private var conversionTask: Task<Void, Never>?
    /// 文脈条件付けに使う直前の確定文字列（最大40文字）。
    /// アプリのテキストを読めないときの文脈に使う
    private var recentCommitted = ""
    /// `recentCommitted` にプライベートモード中に確定した文字列が入っているか。
    /// モードを切ったあと、それを左文脈にした確定が変換記録に残らないよう、次の合成の開始で捨てる
    private var recentCommittedHasPrivateText = false
    /// 合成を始めた時点でアプリから読んだカーソル手前のテキスト（`DocumentContextSettings`）。
    /// 設定OFF・アプリが返さないときは nil で `recentCommitted` に代える
    private var documentContext: String?
    /// 今の合成の変換に渡す左文脈（未確定文字列の固定部分は呼び出し側で足す）
    private var conversionContext: String { documentContext ?? recentCommitted }

    /// 文節変換中の状態
    private var segments: [BunsetsuSegment] = []
    /// 文節変換に入った時点のエンジンの変換結果。
    /// これと違う内容で確定されたら「ユーザによる修正」とみなして学習する
    private var segmentBaseline: String?
    /// `segmentBaseline` のうち、学習が差し替える前のエンジンの変換結果（学習が差し替えていなければ同じ）。
    /// 学習の「直す前」として記録する
    private var segmentEngineBaseline: String?
    /// 今の文節列がAI変換の結果から作ったものか（`presentAIResultAsSegments`）。
    /// 真なら確定しても学習・変換記録に残さない
    private var segmentsFromAI = false
    /// 文節変換中に 1 文節を打ち直している状態（`startSegmentEdit`）。nil なら打ち直していない。
    ///
    /// 打ち直すたびに、範囲（`scopeStart` 以降）の読み全体を変換し直して文節に分け直す。
    /// 範囲は、読みから変換した文節を打ち直すなら読みから変換した文節の全部（固定部分は左文脈として使う）、
    /// 固定部分・AI の結果から作った文節を打ち直すならその 1 文節だけ
    private struct SegmentEdit {
        /// 打ち直しの読み（文節ごとに別のローマ字合成を持つ。全体の `composer` は終わったときに合わせる）
        var composer: RomajiComposer
        /// 変換し直す範囲の始まり（文節列の位置）。これより前の文節は変えない
        var scopeStart: Int
        /// 打ち直す前の文節列と選んでいた位置（Esc・空での Backspace で戻す）
        var originalSegments: [BunsetsuSegment]
        var originalIndex: Int
        /// 範囲の中で、打ち直す文節の前・後ろにあった文節（打ち直す前の変換）
        var before: [BunsetsuSegment]
        var after: [BunsetsuSegment]
        /// 範囲より後ろの文節（変えない）
        var outside: [BunsetsuSegment]
        /// 範囲を文節に分け直すか（偽なら 1 文節のまま）
        var splits: Bool
        /// 最後に届いた変換。`editReading` はそのときの打ち直しの読み、`segments` は範囲の文節列、
        /// `current` は打ち直しの読みの終わりを含む文節、`aligned` はその文節の終わりが読みの終わりと一致するか
        var shown: (editReading: String, segments: [BunsetsuSegment], current: Int, aligned: Bool)?
    }
    private var segmentEdit: SegmentEdit?
    /// 今の文節列に、打ち直した文節があるか。読み全体が入力したときと変わっているので、
    /// 真なら確定しても学習・変換記録に残さない（学習は「読み全体 → 確定」と「直す前の結果」で覚える）
    private var segmentsRetyped = false
    /// この文節変換で ←→ で文節を移したか。真のときだけ、文字を打つと選んでいる文節を打ち直す（2026-11-17）。
    /// 偽なら、文字を打つと全文節を確定して次の入力を始める（Space で候補を選んで続きを打つ流れ）
    private var segmentMovedByArrow = false
    /// 文節列の先頭のうち、固定部分（`fixedChunks` と英字入力）から作った文節の数。
    /// 打ち直しを終えたとき、固定部分と `composer` のどちらを合わせるかを決める
    private var segmentFixedCount = 0
    /// 今の合成に「こえ」モードで入れた読みが含まれるか（`insertVoiceTranscript`）。
    /// 声で入れた読みは音声認識の表記から求め直したもので、打った読みではないので、
    /// 真なら確定しても学習・変換記録・入力履歴に残さない。合成の始まりで偽に戻す
    private var compositionHasVoice = false
    /// 今の合成に入れた発話の記録の識別子（`VoiceLog`。記録が ON のときだけ足す）。確定したら確定の記録に入れる
    private var voiceUtteranceIDs: [String] = []
    /// 「こえ」モードで話している間の、音声認識の途中結果（表記）。未確定文字列の末尾に足して見せる（`showVoicePartial`）。
    /// キーを離して認識が終わると、読みに戻した合成に置き換わる。合成の状態（読み・固定部分）には入れない
    private var voicePartial: String?
    /// 声の認識結果を入れる処理の世代（固定部分の前の読みを変換している間に、次の結果が来たら古いほうを捨てる）
    private var voiceInsertGeneration = 0
    private var currentSegmentIndex = 0
    /// 非同期の文節処理が古い状態に適用されるのを防ぐ世代カウンタ
    private var segmentGeneration = 0
    /// Space で文節変換に入ってから文節の区切りが届くまでの間、その文節変換の `segmentGeneration`。
    /// 区切りが届いたら最初の文節の候補ウィンドウを開くので、その前の Space では開かない
    /// （区切る前の読み全体の候補を開いてしまうため）。世代で持つので、確定などで区切りが届かずに
    /// 終わっても、次の文節変換（AIの結果を含む）には効かない
    private var segmentationPendingGeneration: Int?
    private var segmentationPending: Bool { segmentationPendingGeneration == segmentGeneration }
    /// 候補ウィンドウ（`CandidateWindow`）に表示中の候補と、その並び・選択
    private var panelCandidates: [String] = []
    private var panelGrid: CandidateGrid?
    private var panelVisible: Bool { panelGrid != nil }

    /// 英訳確定の進行中フラグと世代（Escや他経路のcommitTextで無効化する）
    private var isTranslating = false
    private var translationGeneration = 0
    private var translationTask: Task<Void, Never>?
    /// 翻訳中表示の状態（翻訳対象の日本語・ストリーミング途中の英文・スピナー）
    private var translatingJapanese = ""
    /// 実行中のプリセット名（結果が届くまでの表示に使う）
    private var translationLabel = ""
    private var translationPartial = ""
    private var translationSpinnerIndex = 0
    private var translationSpinnerTimer: Timer?
    private static let spinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    // MARK: 予測変換の状態

    /// 予測変換: 小窓に出している入力履歴の候補。`reading` は候補を引いたときの読み（`composer.text`）で、
    /// 読みが変わったら引き直す。`selected` は Tab で選んでいる候補（nil なら未選択）
    private var prediction: (reading: String, candidates: [InputHistoryEntry], selected: Int?)?
    /// 最後にキー入力があった時刻（入力の休止時間を測る）
    private var lastKeyEventTime = ContinuousClock.now

    private var isComposing: Bool { !composer.isEmpty || !fixedChunks.isEmpty || alphabetRun != nil }

    /// 変換をやめてかなで見せるときの表示（固定部分 + 入力中のかな）
    private var kanaDisplay: String { fixedText + composer.display + alphabetRunDisplay }

    // MARK: - IMKInputController

    override func recognizedEvents(_ sender: Any!) -> Int {
        // 「こえ」モードは修飾キーの押し離しを見る（設定が OFF のときは今までどおりキーだけを受ける）
        if VoiceInputSettings.isEnabled || VoiceInput.shared.isBusy {
            return Int(NSEvent.EventTypeMask([.keyDown, .flagsChanged]).rawValue)
        }
        return Int(NSEvent.EventTypeMask.keyDown.rawValue)
    }

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        // フォーカスが移ったら文脈をリセット
        recentCommitted = ""
        documentContext = nil
        cancelPrediction()
        hideTypoFeedback()
        hideNotice()
        developerOverlayMarkedLength = 0
        if let client = sender as? IMKTextInput { followPrivateModeIndicator(client: client) }
        VoiceInput.shared.controllerActivated(self)
        // タップ入力の小窓はこのコントローラのカーソル位置に出す
        TapInputFeedback.shared.attach(self) { [weak self] in self?.developerOverlayCaretRect() }
        // 他アプリでのクリック・スクロール・アプリ切替の合図はアクティブなコントローラ（自分）が受ける
        PointerActivityMonitor.shared.handler = { [weak self] event in
            self?.dismissFloatingWindows(for: event)
        }
        // モデルを事前ロード（未ロード時のみ実処理が走る）
        Task { try? await Self.engine.prewarm() }
        Task.detached { TranslationService.prewarm() }
        // 打ち間違い訂正モデル（6.4MB）も先に読む。候補ウィンドウを開くときに待ち合わせるので、
        // 初回だけ読み込みぶん遅れるのを避ける
        if TypoNormalizerSettings.isEnabled, let normalizer = Self.typoNormalizer() {
            Task.detached(priority: .utility) { try? await normalizer.prewarm() }
        }
        // 記号・顔文字・絵文字の表（読み込みと絵文字の字形の確認で約 0.1 秒）も先に読む
        if SymbolCandidateSettings.isEnabled {
            Task.detached(priority: .utility) { _ = SymbolCandidateSettings.table }
        }
        // アップデートの自動確認（1日1回まで、設定でOFF可）
        Task { await UpdateChecker.shared.autoCheckIfDue() }
        // 変換モデルが未取得のままなら再試行（起動時にオフラインだった場合など。60秒スロットル付き）
        ModelDownloader.shared.startIfNeeded()
    }

    override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!) {
        // 入力モード切替（ひらがな⇔英数）の通知
        if let mode = value as? String, mode.hasPrefix("com.apple.inputmethod") {
            let newJapaneseMode = mode.contains("Japanese")
            if japaneseMode != newJapaneseMode {
                commitCurrent(client: sender as? IMKTextInput)
                japaneseMode = newJapaneseMode
            }
        }
        super.setValue(value, forTag: tag, client: sender)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        // 修飾キーの押し離し（「こえ」モードのキー）。アプリにはそのまま渡す
        if let event, event.type == .flagsChanged {
            VoiceInput.shared.handleFlagsChanged(event, controller: self)
            return false
        }
        let handled = handleKey(event, client: sender)
        // アプリに渡したキー（矢印・英数モードの入力など）はアプリが処理してからカーソルが動くので、
        // 鍵のマークは少し待ってから置き直す
        schedulePrivateModeIndicatorFollow()
        return handled
    }

    private func handleKey(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, event.type == .keyDown,
              let client = sender as? IMKTextInput else { return false }
        // 専用デバイス（iroha mic・iroha key）の声のキー（音声は別に届く）。入力の状態には触れない
        if VoiceInput.shared.isDeviceVoiceKey(event) { return true }

        lastKeyEventTime = .now
        // 「こえ」モードのキーを押している間に他のキーが来たら、ショートカットに使ったとみなして録音を捨てる
        VoiceInput.shared.noteKeyDown()
        // 加速度センサのグラフ（開発者モード）。設定が OFF になっていればここでセンサを止める
        KeystrokeAccelerometer.shared.noteKeyDown(event)
        // 句読点スタイルの知らせは次のキーで閉じる（この後の Control+. なら出し直す）
        hideNotice()

        // 確定の取り消し（確定した直後の Ctrl+Backspace）。ほかのキーが来たら取り消せなくする
        if commitUndo != nil {
            if Self.isUndoCommitKey(event), undoCommit(client: client) { return true }
            closeCommitUndo()
        }

        // 「AIで直す」: 窓が出ている間のショートカットと、AI の案に差し替えた直後の Backspace（元に戻す）。
        // ほかのキーが来たら窓を閉じ、判定・依頼をやめる（次の休止で調べ直す）
        if handleAIFixKey(event, client: client) { return true }

        // 予測変換の小窓: Tab で候補を選ぶ。選んだまま他のキーを押すと、その候補を入れてからキーを処理する
        if prediction != nil, mode == .composing, handlePredictionKey(event, client: client) {
            return true
        }
        // キーの処理で読み・状態が変わったら候補を引き直す（変わっていなければ選択はそのまま）
        defer { refreshPrediction() }

        // 選択テキスト処理のグローバルショートカットが未確定文字列と競合しないよう、
        // キー処理後の合成状態を知らせておく（IMKはメインスレッドで呼ぶ）
        defer {
            SelectionActionCoordinator.isIMEComposing =
                isComposing || mode == .segmenting || isTranslating
        }

        // 英訳確定の待機中: Escで取消、それ以外は握りつぶす（応答が止まったときの打ち切りは最大30秒）
        if isTranslating {
            if Int(event.keyCode) == kVK_Escape {
                cancelTranslation(client: client)
            }
            return true
        }

        // 英数/かなキー（JISキーボード）はモードに関わらず処理する
        switch Int(event.keyCode) {
        case kVK_JIS_Eisu:
            if japaneseMode {
                commitCurrent(client: client)
                client.selectMode("com.apple.inputmethod.Roman")
            }
            return true
        case kVK_JIS_Kana:
            if !japaneseMode {
                client.selectMode("com.apple.inputmethod.Japanese")
            }
            return true
        default:
            break
        }

        // プライベートモードの切り替え（設定で決めたキー。入力中かどうか・ひらがな/英数によらず効く）。
        // ユーザが決めたキーなので、AI変換や組み込みのキーより先に見る
        if let shortcut = PrivateModeSettings.shortcut,
           shortcut.matches(keyCode: event.keyCode, modifierFlags: event.modifierFlags) {
            togglePrivateMode(nil)
            return true
        }

        // 原稿のフォルダの切り替え（`DocumentNotationSettings`。設定が ON のときだけ。効き方はプライベートモードと同じ）
        if DocumentNotationSettings.isEnabled, let shortcut = DocumentNotationSettings.profileShortcut,
           shortcut.matches(keyCode: event.keyCode, modifierFlags: event.modifierFlags) {
            DocumentNotationSettings.selectNextProfile()
            showDocumentProfileNotice()
            return true
        }

        // AI変換のショートカット（プリセットごとに設定で自由に決める）: 未確定文字列をAIで変換する。
        // ユーザが決めたキーなので、下の Control+. や Control+U 等の組み込みより先に見る
        if isComposing || mode == .segmenting,
           let preset = AICommitSettings.preset(
            matchingKeyCode: event.keyCode, modifierFlags: event.modifierFlags) {
            return handleAICommit(preset, client: client)
        }

        // Control+. : 句読点スタイル（、。⇄，．）の切り替え（モードに関わらず有効）
        if event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command),
           !event.modifierFlags.contains(.option),
           event.charactersIgnoringModifiers == "." {
            togglePunctuationStyle(nil)
            return true
        }

        // JISキーボードの ¥ キー: 設定で決めた文字（¥ か \、Option でもう一方）を入れる（モードに関わらず）。
        // 読みには入れず、入力中なら確定してから入れる。Shift+¥（|）は対象外。
        // 入力していなくて、キーのままの文字と同じならアプリに任せる（設定を足す前と同じ動き）
        if Int(event.keyCode) == kVK_JIS_Yen,
           event.modifierFlags.intersection([.command, .control, .shift]).isEmpty {
            let text = KeyInputSettings.yenKeyText(option: event.modifierFlags.contains(.option))
            if alphabetRunDelimited, mode == .composing {
                // 区切り記号の英字入力中は確定せず英字に足す
                alphabetRun?.append(text)
                updateMarkedText(client: client, display: currentDisplay)
                return true
            }
            let composing = isComposing || mode == .segmenting
            if !composing, text == event.characters { return false }
            if composing { commitCurrent(client: client) }
            commitText(text, client: client)
            return true
        }

        guard japaneseMode else { return false }

        // 文字の種類を変える Control のキー（設定で選んだ系列。Windows なら Ctrl+U/I/O/P/T、
        // ことえりなら Ctrl+J/K/;/L/:、ATOK なら Ctrl+U/I/O/P/@。`KanaTypeKeyStyle`）
        if event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command),
           isComposing, mode == .composing,
           let characters = event.charactersIgnoringModifiers,
           // Shift つき（Ctrl+Shift+J のモード切り替えなど）は扱わない。@ だけは英語配列で Shift+2 なので許す
           !event.modifierFlags.contains(.shift) || characters == "@",
           let conversion = KeyInputSettings.kanaTypeKeyStyle.conversion(forControlKey: characters) {
            let keyCode: Int
            switch conversion {
            case .hiragana: keyCode = kVK_F6
            case .katakana: keyCode = kVK_F7
            case .halfWidthKatakana: keyCode = kVK_F8
            case .fullWidthAlphanumeric: keyCode = kVK_F9
            case .halfWidthAlphanumeric: keyCode = kVK_F10
            }
            return applyFunctionKeyConversion(keyCode: keyCode, client: client)
        }

        // Command/Control付きのキーはIMEでは扱わない（未確定文字列は確定して逃がす）
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            if isComposing { commitCurrent(client: client) }
            return false
        }

        switch mode {
        case .segmenting:
            return handleSegmenting(event, client: client)
        case .composing:
            return handleComposing(event, client: client)
        }
    }

    override func deactivateServer(_ sender: Any!) {
        VoiceInput.shared.controllerDeactivated(self)
        commitCurrent(client: sender as? IMKTextInput)
        closeCommitUndo()
        endAIFix()
        DeveloperOverlay.shared.hide()
        PrivateModeIndicator.shared.hide()
        TapInputFeedback.shared.detach(self)
        super.deactivateServer(sender)
    }

    override func commitComposition(_ sender: Any!) {
        // クリックやフォーカス移動による確定。小窓の予測は確定に含めない。
        // カーソルが動くので、この確定も前の確定も取り消せなくする
        commitCurrent(client: sender as? IMKTextInput)
        closeCommitUndo()
    }

    /// 他アプリでのクリック・スクロール・アプリ切替（`PointerActivityMonitor`）: カーソル位置に出している
    /// 窓を閉じる。未確定文字列・文節選択の状態は触らず、確定はアプリからの commitComposition に任せる
    /// （マウスイベントがアプリに届く前後どちらで呼ばれるか決まっておらず、ここで確定すると
    /// 移動後のカーソル位置に文字列が入りかねない）。
    /// スクロールでは候補ウィンドウは閉じない（候補を選んでいる途中の小さなスクロールで消えると煩わしい）
    private func dismissFloatingWindows(for event: PointerActivityMonitor.Event) {
        // クリックでカーソルが動くと、確定した文字列の位置が分からなくなる
        if event != .scroll { closeCommitUndo() }
        cancelPrediction()
        hideTypoFeedback()
        hideNotice()
        // 「AIで直す」の窓も閉じる（この窓のクリックは iroha の窓なのでここには来ない）
        if event != .scroll { cancelAIFix() }
        // カーソルが動いた先はアプリに聞くまで分からない。次のキーで出し直す
        PrivateModeIndicator.shared.hide()
        if event != .scroll, panelVisible {
            hidePanel()
        }
        // デバッグ表示はスクロールでは閉じない（読んでいる途中で消えないように）
        if event != .scroll {
            DeveloperOverlay.shared.hide()
        }
    }

    // MARK: - 入力メニュー（メニューバーの入力ソースアイコンから開く）

    override func menu() -> NSMenu! {
        let menu = NSMenu(title: "iroha")

        let settingsItem = NSMenuItem(
            title: "設定...",
            action: #selector(openSettings(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let dictionaryItem = NSMenuItem(
            title: "ユーザ辞書...",
            action: #selector(openUserDictionary(_:)),
            keyEquivalent: ""
        )
        dictionaryItem.target = self
        menu.addItem(dictionaryItem)

        let rewriteRulesItem = NSMenuItem(
            title: "変換ルール...",
            action: #selector(openRewriteRules(_:)),
            keyEquivalent: ""
        )
        rewriteRulesItem.target = self
        menu.addItem(rewriteRulesItem)

        menu.addItem(NSMenuItem.separator())

        let privateItem = NSMenuItem(
            title: "プライベートモード",
            action: #selector(togglePrivateMode(_:)),
            keyEquivalent: PrivateModeSettings.menuKeyEquivalent?.key ?? ""
        )
        if let modifiers = PrivateModeSettings.menuKeyEquivalent?.modifiers {
            privateItem.keyEquivalentModifierMask = modifiers
        }
        privateItem.target = self
        privateItem.state = PrivateModeSettings.isEnabled ? .on : .off
        menu.addItem(privateItem)

        // 原稿のフォルダ（設定が ON で、文書があるときだけ）。下位メニューにせず、見出しの下に並べ、区切り線で囲む。
        // 入力メニューは `indentationLevel` を無視するので（2026-11-07 ユーザの指摘）、字下げは題名の先頭の全角空白で付ける
        let profiles = DocumentNotationSettings.isEnabled ? DocumentNotationStore.shared.snapshot.names : []
        if !profiles.isEmpty {
            menu.addItem(NSMenuItem.separator())
            let header = NSMenuItem(title: "原稿に合わせる", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            let active = DocumentNotationSettings.activeProfile
            let choices: [(title: String, stored: String, isOn: Bool)] =
                [("使わない", DocumentProfileSelection.off, active == nil)]
                + profiles.map { (DocumentNotationSettings.displayName($0), $0, $0 == active) }
            for (index, choice) in choices.enumerated() {
                let item = NSMenuItem(
                    title: "\u{3000}\u{3000}" + choice.title, action: #selector(selectDocumentProfile(_:)),
                    keyEquivalent: "")
                item.target = self
                item.state = choice.isOn ? .on : .off
                item.representedObject = choice.stored
                item.tag = index
                menu.addItem(item)
            }
            menu.addItem(NSMenuItem.separator())
        }

        let liveItem = NSMenuItem(
            title: "ライブ変換",
            action: #selector(toggleLiveConversion(_:)),
            keyEquivalent: ""
        )
        liveItem.target = self
        liveItem.state = liveConversionEnabled ? .on : .off
        menu.addItem(liveItem)

        let predictiveItem = NSMenuItem(
            title: "予測変換",
            action: #selector(togglePredictiveConversion(_:)),
            keyEquivalent: ""
        )
        predictiveItem.target = self
        predictiveItem.state = PredictionSettings.isPredictiveEnabled ? .on : .off
        menu.addItem(predictiveItem)

        let styleItem = NSMenuItem(
            title: "句読点スタイル: \(Self.punctuationStyle)",
            action: #selector(togglePunctuationStyle(_:)),
            keyEquivalent: "."
        )
        styleItem.keyEquivalentModifierMask = [.control]
        styleItem.target = self
        menu.addItem(styleItem)

        menu.addItem(NSMenuItem.separator())

        let modelItem = NSMenuItem(
            title: "モデルフォルダを開く",
            action: #selector(openModelFolder(_:)),
            keyEquivalent: ""
        )
        modelItem.target = self
        menu.addItem(modelItem)

        let updateItem = NSMenuItem(
            title: "アップデートを確認...",
            action: #selector(checkForUpdates(_:)),
            keyEquivalent: ""
        )
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(NSMenuItem.separator())
        // 専用デバイス（iroha mic・iroha key）がつながっている間だけ、電池残量を出す
        if let battery = IrohaDevice.shared.batteryMenuText {
            let batteryItem = NSMenuItem(title: battery, action: nil, keyEquivalent: "")
            batteryItem.isEnabled = false
            menu.addItem(batteryItem)
        }
        // 変換モデルの取得状況（未取得・ダウンロード中・失敗のときだけ表示）。
        // 自分で指定したモデルは取得の対象外なので、ファイルが無いことだけを出す
        let customModelMissing = Self.engineModelPath != ZenzEngine.defaultModelPath
            && !FileManager.default.fileExists(atPath: Self.engineModelPath)
        if let status = customModelMissing
            ? "変換モデルが見つかりません（設定 > モデル）" : ModelDownloader.shared.statusMenuText {
            let statusItem = NSMenuItem(title: status, action: nil, keyEquivalent: "")
            statusItem.isEnabled = false
            menu.addItem(statusItem)
        }
        // モデル名は出さない。アダプタを当てていると
        // 「zenz-v3.1-small-Q5_K_M+zenz-v3.1-small-Q5_K_M-lora-20260922-0837」のように伸びて、
        // 入力ソースのメニュー全体が横に広がってしまう（モデルは 設定 > モデル で見られる）
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let versionItem = NSMenuItem(title: "iroha \(version)", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        return menu
    }

    @objc private func toggleLiveConversion(_ sender: Any?) {
        UserDefaults.standard.set(!liveConversionEnabled, forKey: Self.liveConversionKey)
        // OFFにしたら現在の変換表示をかなに戻す
        if !liveConversionEnabled, isComposing, mode == .composing, let client = client() {
            cancelConversion()
            updateMarkedText(client: client, display: kanaDisplay)
        }
    }

    @objc private func togglePredictiveConversion(_ sender: Any?) {
        UserDefaults.standard.set(!PredictionSettings.isPredictiveEnabled,
                                  forKey: PredictionSettings.predictiveEnabledKey)
        if !PredictionSettings.isPredictiveEnabled { cancelPrediction() }
    }

    /// プライベートモードを切り替え、どちらになったかを小窓に出す（モードの表示は変わらないので、
    /// 知らせないと押し間違いに気づけない）。入れたときは出している予測を閉じる
    @objc private func togglePrivateMode(_ sender: Any?) {
        PrivateModeSettings.toggle()
        if PrivateModeSettings.isEnabled { cancelPrediction() }
        if let client = client() { followPrivateModeIndicator(client: client) }
        let enabled = PrivateModeSettings.isEnabled
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let text = NSMutableAttributedString(
            string: "プライベートモード ",
            attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
        text.append(NSAttributedString(
            string: enabled ? "ON" : "OFF",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]))
        if enabled {
            text.append(NSAttributedString(
                string: "（学習・ユーザ辞書・記録・予測を止めています）",
                attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        let hint = PrivateModeSettings.shortcut.map { "\($0.rawValue) で戻す" } ?? "入力メニューで戻す"
        showNotice(text, hint: hint, lifetime: Self.privateModeNoticeLifetime)
    }

    /// 入力メニューで原稿のフォルダを選んだ。IMK はメニューの操作を、項目そのものではなく
    /// 項目を `kIMKCommandMenuItemName` に入れた辞書で渡してくる
    @objc private func selectDocumentProfile(_ sender: Any?) {
        let item = sender as? NSMenuItem
            ?? (sender as? [String: Any])?[kIMKCommandMenuItemName] as? NSMenuItem
            ?? (sender as? NSDictionary)?[kIMKCommandMenuItemName] as? NSMenuItem
        guard let stored = item?.representedObject as? String else { return }
        DocumentNotationSettings.storedProfile = stored
        showDocumentProfileNotice()
    }

    /// どの原稿のフォルダに切り替わったかを小窓に出す（モードの表示は変わらないので、知らせないと気づけない）
    private func showDocumentProfileNotice() {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let text = NSMutableAttributedString(
            string: "原稿に合わせる ",
            attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
        let name: String
        if DocumentNotationStore.shared.snapshot.names.isEmpty {
            name = "文書がありません"
        } else {
            name = DocumentNotationSettings.activeProfile.map(DocumentNotationSettings.displayName) ?? "使わない"
        }
        text.append(NSAttributedString(
            string: name,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]))
        if PrivateModeSettings.isEnabled {
            text.append(NSAttributedString(
                string: "（プライベートモードの間は止めています）",
                attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        let hint = DocumentNotationSettings.profileShortcut.map { "\($0.rawValue) で切り替え" } ?? "入力メニューで切り替え"
        showNotice(text, hint: hint, lifetime: Self.privateModeNoticeLifetime)
    }

    @objc private func openSettings(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
    }

    // メニュー操作はメインスレッドから来る（SettingsUIStateは@MainActor）
    @MainActor
    @objc private func openUserDictionary(_ sender: Any?) {
        SettingsUIState.shared.openUserDictionary()
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
    }

    @MainActor
    @objc private func openRewriteRules(_ sender: Any?) {
        SettingsUIState.shared.openRewriteRules()
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
    }

    @objc private func togglePunctuationStyle(_ sender: Any?) {
        let oldStyle = Self.punctuationStyle
        let newStyle = oldStyle == "、。" ? "，．" : "、。"
        UserDefaults.standard.set(newStyle, forKey: Self.punctuationStyleKey)
        // 入力中はcomposerを作り直せない（バッファが消える）ため、次の確定時に反映される
        if !isComposing, mode == .composing {
            composer = Self.makeComposer()
        }
        showPunctuationNotice(from: oldStyle, to: newStyle)
    }

    /// 「句読点 、。 → ，．」をカーソル下の小窓に出す。
    ///
    /// Control+. はモードの表示が変わるわけでもアプリのテキストが動くわけでもないので、
    /// 知らせないと次に句読点を打つまでどちらになったのか分からない（押し間違いにも気づけない）。
    /// 訂正の小窓と同じ1枚を使うので、出す前に相手を閉じる（訂正の取り消し自体は効いたままにする）。
    /// カーソル位置を教えてくれないアプリでは出ない（切り替え自体は効く）
    private func showPunctuationNotice(from oldStyle: String, to newStyle: String) {
        showNotice(
            Self.attributedPunctuationNotice(from: oldStyle, to: newStyle),
            hint: Self.punctuationNoticeHint, lifetime: Self.punctuationNoticeLifetime)
    }

    /// 変換がモデルの問題（ファイルが無い・読み込めない）で失敗したら、その理由を小窓に出す。
    ///
    /// 変換できないとライブ変換は読みのまま残り、スペースを押しても何も起きない。ログにしか
    /// 残らないと、設定のパスが古いだけでも「変換が壊れた」ようにしか見えない（2026-09-27、
    /// 消えたモデルを指したままの設定で実際に起きた）。モデル以外の失敗は今までどおりログだけにする
    private func reportConversionError(_ error: Error, context: String) {
        NSLog("iroha: \(context): \(error)")
        guard let message = Self.modelProblemMessage(for: error) else { return }
        showNotice(
            NSAttributedString(string: message, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: NSColor.labelColor,
            ]),
            hint: Self.modelProblemNoticeHint, lifetime: Self.modelProblemNoticeLifetime)
    }

    /// 小窓に出す文言。既定のモデルが無いのは初回の取得待ちなので、入力メニューと同じ取得状況を出す
    private static func modelProblemMessage(for error: Error) -> String? {
        let name = URL(fileURLWithPath: engineModelPath).lastPathComponent
        switch error as? ConversionError {
        case .modelNotFound(let path) where path == ZenzEngine.defaultModelPath:
            return ModelDownloader.shared.statusMenuText ?? "変換モデルを準備中…"
        case .modelNotFound:
            return "変換モデルが見つかりません: \(name)"
        case .modelLoadFailed:
            return "変換モデルを読み込めません: \(name)"
        default:
            return nil
        }
    }

    /// 知らせを小窓に出す。訂正の小窓と同じ1枚を使うので、出す前に相手を閉じる
    /// （訂正の取り消し自体は効いたままにする）。カーソル位置を教えてくれないアプリでは出ない
    private func showNotice(_ text: NSAttributedString, hint: String, lifetime: Duration) {
        hideNotice()
        hideTypoFeedback()
        cancelPrediction()
        guard let client = client(),
              let rect = caretRect(
                client: client, markedTextLength: isComposing ? currentDisplay.utf16.count : 0)
        else { return }
        CaretPanel.shared.show(text, hint: hint, near: rect)
        noticeVisible = true
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled, let self else { return }
            await MainActor.run {
                self.hideNotice()
                // 小窓を譲ったので予測を出せるようになる
                self.refreshPrediction()
            }
        }
    }

    private func hideNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        guard noticeVisible else { return }
        noticeVisible = false
        CaretPanel.shared.hide()
    }

    /// 切り替え前 → 切り替え後。入った側を濃く太くする（`attributedTypoFeedback` と同じ見せ方で、
    /// 半透明の背景の上でも色の違いだけに頼らない）
    private static func attributedPunctuationNotice(
        from oldStyle: String, to newStyle: String
    ) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let result = NSMutableAttributedString(
            string: "句読点 \(oldStyle) → ",
            attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
        result.append(NSAttributedString(
            string: newStyle,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]))
        return result
    }

    @objc private func openModelFolder(_ sender: Any?) {
        let dir = DataDirectory.modelsURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        Task { await UpdateChecker.shared.checkAndPresent() }
    }

    // MARK: - 候補ウィンドウ（CandidateWindow）

    /// 候補ウィンドウで選んでいる候補を文節の結果にする（ウィンドウは開いたまま）。
    /// 選んだだけで未確定文字列に出るので、Return・Escape・文節移動のどれで閉じても最後に選んでいた候補が残る
    private func applyPanelSelection(_ grid: CandidateGrid) {
        panelGrid = grid
        CandidateWindow.shared.update(grid)
        guard mode == .segmenting, panelCandidates.indices.contains(grid.selected),
              segments.indices.contains(currentSegmentIndex) else { return }
        segments[currentSegmentIndex].result = panelCandidates[grid.selected]
        if let client = client() {
            refreshSegmentDisplay(client: client)
        }
    }

    /// 番号キー・クリックで候補を決める: その候補を文節の結果にしてウィンドウを閉じる（確定はしない）
    private func choosePanelCandidate(at index: Int) {
        guard panelVisible, panelCandidates.indices.contains(index),
              mode == .segmenting, segments.indices.contains(currentSegmentIndex) else { return }
        segments[currentSegmentIndex].result = panelCandidates[index]
        hidePanel()
        if let client = client() {
            refreshSegmentDisplay(client: client)
        }
    }

    /// 候補ウィンドウが開いているときの番号キー（1〜9。テンキーも同じ）。修飾キーつきは対象外
    private static func candidateNumber(of event: NSEvent) -> Int? {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let character = event.charactersIgnoringModifiers?.first,
              let number = character.wholeNumberValue, character.isASCII,
              (1...CandidateGrid.rowsPerColumn).contains(number) else { return nil }
        return number
    }

    // MARK: - 入力・ライブ変換中のキー処理

    private func handleComposing(_ event: NSEvent, client: IMKTextInput) -> Bool {
        // 打ち間違いの自動訂正を取り消せるのは「直した直後の Backspace」だけ。
        // ほかのキーが来た時点でその窓は閉じる（以降の Backspace は普通に1文字消す）
        let canUndoTypoCorrection = typoUndoAvailable
        if Int(event.keyCode) != kVK_Delete { typoUndoAvailable = false }

        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard isComposing else {
                // アプリ側で改行される。左文脈はカーソルのある行だけなので、確定文字列の蓄積も捨てる
                // （アプリから読めたときの `LeftContext.normalize` と同じ形にそろえる）
                recentCommitted = ""
                DeveloperOverlay.shared.hide()
                return false
            }
            commitCurrent(client: client)
            // デバッグ表示は Enter での確定で閉じる（確定した入力の数字を次の入力まで残さない）
            DeveloperOverlay.shared.hide()
            return true
        case kVK_Delete:
            if canUndoTypoCorrection {
                if undoTypoCorrection(client: client) { return true }
                // 取り消せる状態ではなかった（読みが変わっている等）。普通の削除に戻す
                typoUndoAvailable = false
            }
            guard isComposing else { return false }
            if alphabetRun == nil, composer.isEmpty, fixedChunks.last?.kind == .prediction {
                // 入れた予測の候補に戻ってきた: 1文字ずつは消さず、候補を入れる前に打っていた読みに戻す
                displayOverride = nil
                undoLastPrediction(client: client)
                return true
            }
            if alphabetRun == nil, composer.isEmpty, fixedChunks.last?.kind == .alphabet {
                // 直前の英字部分に戻ってきた: 英字入力として開き直してから1文字消す
                // （区切り記号で入れた英字なら、区切り記号の英字入力として開き直す）
                let chunk = fixedChunks.removeLast()
                alphabetRun = chunk.text
                alphabetRunDelimited = chunk.delimited
            }
            if alphabetRun != nil {
                displayOverride = nil
                deleteAlphabetBackward(client: client)
                if !isComposing { cancelTypoCorrection() }
                return true
            }
            displayOverride = nil
            // 固定部分しか残っていないときは、直前の固定部分を読みに戻してから削除する
            if composer.isEmpty { unlockLastFixedChunk() }
            composer.deleteBackward()
            // 入力を消し終えたら訂正の状態を捨てる。取り消した読み（`typoRejectedReading`）が残ると、
            // 同じ読みを打ち直したときに訂正が走らない
            if !isComposing { cancelTypoCorrection() }
            // 削除中はライブ変換を止めてかな表示に戻す。漢字のままだと1かな消しただけで
            // 文節構造が変わり、どこを消したのか分からなくなるため。
            // 次の1文字を入力した時点でライブ変換が再開する（そのままEnterならかなで確定）
            conversionTask?.cancel()
            conversionTask = nil
            updateMarkedText(client: client, display: kanaDisplay)
            return true
        case kVK_Escape:
            guard isComposing else { return false }
            if alphabetRun != nil {
                // 英字入力を取り消して、Shiftを押す前の状態（ライブ変換表示）に戻す
                endAlphabetRun()
                updateMarkedText(client: client, display: currentDisplay)
            } else if displayOverride != nil {
                // F6/F7等の上書き表示をやめてかなに戻す
                displayOverride = nil
                updateMarkedText(client: client, display: kanaDisplay)
            } else if composer.isEmpty, fixedChunks.last?.kind == .prediction {
                // 入れた予測の候補を取り消す（Backspaceと同じ。入力全体を消してしまわないように）
                undoLastPrediction(client: client)
            } else if unlockFixedChunks() || lastConversion != nil {
                // 1回目のEsc: 固定した部分をかなに戻し、変換をやめてかな表示にする
                // （英字の固定部分はかなに戻せないのでそのまま残る）
                cancelConversion()
                updateMarkedText(client: client, display: kanaDisplay)
            } else {
                // 2回目のEsc: 入力自体を取り消す
                composer = Self.makeComposer()
                fixedChunks = []
                cancelTypoCorrection()
                updateMarkedText(client: client, display: "")
            }
            return true
        case kVK_Space:
            // 区切り記号の英字入力中の Shift+スペースは、英字の中にスペースを入れる
            if alphabetRunDelimited,
               event.modifierFlags.intersection([.command, .control, .option, .shift]) == .shift {
                alphabetRun?.append(" ")
                updateMarkedText(client: client, display: currentDisplay)
                return true
            }
            // 「z」+ スペースで全角スペース（SKK と同じ。`RomajiComposer.defaultTable` の「z 」）。
            // 未解決のローマ字が「z」のときだけで、それ以外のスペースはこれまでどおり変換を始める
            if alphabetRun == nil,
               event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
               composer.completesKey(with: " ") {
                composer.input(" ")
                composerDidChange(client: client)
                return true
            }
            guard isComposing else {
                // 入力していないときのスペース。設定で常に半角にしていなければ全角を入れる
                // （Shift+スペースは半角のままアプリに任せる）
                guard !KeyInputSettings.alwaysHalfWidthSpace,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
                else { return false }
                commitText("\u{3000}", client: client)
                return true
            }
            enterSegmentMode(client: client)
            return true
        case kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10:
            return applyFunctionKeyConversion(keyCode: Int(event.keyCode), client: client)
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            // 未確定中はカーソル移動でテキスト側に抜けないよう握りつぶす
            return isComposing
        default:
            break
        }

        // 通常の文字入力
        guard let characters = event.characters, let first = characters.first else { return false }
        guard let scalar = first.unicodeScalars.first, scalar.isASCII,
              (0x21...0x7E).contains(scalar.value) else {
            // キーはアプリに渡す（Tabでフォーカスが移ることもある）
            if isComposing { commitCurrent(client: client) }
            return false
        }
        // 区切り記号で囲んだ英字入力（`DelimitedAlphabetSettings`）。Shift+英字より先に見る
        if alphabetRunDelimited {
            if first == DelimitedAlphabetSettings.end {
                finishDelimitedAlphabet(client: client)
            } else {
                alphabetRun?.append(first)
                updateMarkedText(client: client, display: currentDisplay)
            }
            return true
        }
        if DelimitedAlphabetSettings.isEnabled, first == DelimitedAlphabetSettings.start {
            startDelimitedAlphabet(client: client)
            return true
        }
        // Shift+英字（大文字）で英字入力を始める。Shiftを押している間は記号・数字もそのまま英字に足し、
        // Shiftを離して打った文字からはかな入力に戻る（それまでの英字は固定部分になる）
        let shift = event.modifierFlags.contains(.shift)
        // ただし「z」のあとの Shift+L は SKK の「zL」→「⇒」にする（`RomajiComposer.caseSensitiveTable`）
        let completesRomaji = alphabetRun == nil && composer.completesKey(with: first)
        if (Self.startsAlphabetRun(first) && !completesRomaji) || (alphabetRun != nil && shift) {
            inputAlphabet(first, client: client)
            return true
        }
        captureDocumentContextIfStarting(client: client)
        finishAlphabetRun()
        lockDisplayOverride()
        composer.input(first)
        composerDidChange(client: client)
        return true
    }

    /// F6=ひらがな / F7=カタカナ / F8=半角カタカナ / F9=全角英数 / F10=半角英数
    private func applyFunctionKeyConversion(keyCode: Int, client: IMKTextInput) -> Bool {
        guard isComposing else { return false }
        // 固定部分しかない（新しく打った読みがない）ときは対象がない
        guard !composer.isEmpty else { return true }
        conversionTask?.cancel()
        composer.flush()
        let kana = composer.text
        let converted: String?
        switch keyCode {
        case kVK_F6:
            converted = kana
        case kVK_F7:
            converted = hiraganaToKatakana(kana)
        case kVK_F8:
            converted = hiraganaToKatakana(kana).applyingTransform(.fullwidthToHalfwidth, reverse: false)
        case kVK_F9:
            // 全角英数は打鍵通りの文字列が必要（かな削除後は復元できない）
            converted = composer.rawIsReliable
                ? composer.raw.applyingTransform(.fullwidthToHalfwidth, reverse: true) : nil
        case kVK_F10:
            converted = composer.rawIsReliable ? composer.raw : nil
        default:
            converted = nil
        }
        if let converted {
            displayOverride = converted
            displayOverrideRejectedLearning = rejectedLearning(reading: kana, choosing: converted)
            updateMarkedText(client: client, display: fixedText + converted)
        }
        return true  // 変換できない場合もキーは消費する（Fキーがアプリに漏れないように）
    }

    /// ライブ変換が `reading` に学習で差し替えた表示を出していて、`text` がそれと違えば、退けた学習
    private func rejectedLearning(reading: String, choosing text: String) -> RejectedLearning? {
        guard LearningSettings.isActive, let lastConversion, lastConversion.reading == reading,
              lastConversion.result != text,
              let engineResult = Self.engine.engineResult(forReading: reading, shown: lastConversion.result),
              engineResult != lastConversion.result else { return nil }
        return RejectedLearning(reading: reading, engineResult: engineResult, shown: lastConversion.result)
    }

    /// F6-F10等で退けた学習を消す（確定するときに呼ぶ）
    private func forgetRejectedLearnings() {
        guard LearningSettings.isActive else { return }
        var rejected = fixedChunks.compactMap(\.rejectedLearning)
        if displayOverride != nil, let pending = displayOverrideRejectedLearning { rejected.append(pending) }
        guard !rejected.isEmpty else { return }
        deferCommitEffect {
            Task.detached(priority: .utility) {
                for learning in rejected {
                    LearningStore.shared.forget(
                        reading: learning.reading, engineResult: learning.engineResult, result: learning.shown)
                }
            }
        }
    }

    /// F6-F10等で指定した表示形を「固定部分」として取り込む（確定はしない）。
    /// 以降の入力では、この部分をライブ変換にかけ直さない
    private func lockDisplayOverride() {
        guard let text = displayOverride else { return }
        let rejectedLearning = displayOverrideRejectedLearning
        displayOverride = nil
        // applyFunctionKeyConversionでflush済みなので、composer.textが指定した部分の読み
        let reading = composer.text
        guard !text.isEmpty, !reading.isEmpty else { return }
        fixedChunks.append(FixedChunk(reading: reading, text: text, rejectedLearning: rejectedLearning))
        composer = Self.makeComposer()
        // 残りの読みは空になったので、進行中のライブ変換も破棄する
        cancelConversion()
    }

    /// 直前の固定部分を読みに戻してcomposerへ返す
    private func unlockLastFixedChunk() {
        guard let last = fixedChunks.popLast() else { return }
        composer.prependText(last.reading)
    }

    /// 固定部分を読みに戻してcomposerへ返す。英字の固定部分はかなに戻せない（読みに英字が混ざると
    /// エンジンの読み制約が崩れる）し、入れた予測の候補は打った読みと違う読みなので、
    /// 最後の英字・予測部分より後ろだけを戻す。戻したものがあればtrue
    @discardableResult
    private func unlockFixedChunks() -> Bool {
        let start = fixedChunks.lastIndex { $0.kind == .alphabet || $0.kind == .prediction }.map { $0 + 1 } ?? 0
        let unlocking = fixedChunks[start...]
        guard !unlocking.isEmpty else { return false }
        composer.prependText(unlocking.map(\.reading).joined())
        fixedChunks.removeSubrange(start...)
        return true
    }

    // MARK: - 英字入力（Shift+英字）

    /// 大文字の英字なら英字入力を始める（Shift・Caps Lockのどちらでも）
    private static func startsAlphabetRun(_ character: Character) -> Bool {
        character.isASCII && character.isLetter && character.isUppercase
    }

    /// 英字を1文字足す。英字入力中でなければ、入力中のかなをその時点の表示で固定して英字入力を始める。
    /// 文章の途中で英単語を入れるとき、いったん確定して英数モードに切り替えなくてよいようにする。
    /// Shiftを離して普通の文字を打つと `finishAlphabetRun` で英字を固定部分にし、かな入力に戻る
    private func inputAlphabet(_ character: Character, client: IMKTextInput) {
        captureDocumentContextIfStarting(client: client)
        if alphabetRun == nil {
            lockDisplayOverride()
            lockComposerWithLiveConversion()
            alphabetRun = ""
        }
        alphabetRun?.append(character)
        updateMarkedText(client: client, display: currentDisplay)
    }

    /// 入力中のかなを、いま表示している内容（ライブ変換結果があればそれ、なければかな）で
    /// 固定部分にする。英字は読みにならないので、以降この部分を変換し直すことはない
    private func lockComposerWithLiveConversion() {
        conversionTask?.cancel()
        let readingBeforeFlush = composer.text
        composer.flush()
        let reading = composer.text
        guard !reading.isEmpty else {
            cancelConversion()
            return
        }
        let text: String
        if let lastConversion, lastConversion.reading == readingBeforeFlush {
            text = lastConversion.result + reading.dropFirst(readingBeforeFlush.count)
        } else if let lastConversion, readingBeforeFlush.hasPrefix(lastConversion.reading) {
            text = lastConversion.result + reading.dropFirst(lastConversion.reading.count)
        } else {
            text = reading
        }
        fixedChunks.append(FixedChunk(reading: reading, text: text, kind: .liveConversion))
        composer = Self.makeComposer()
        cancelConversion()
    }

    /// 英字入力を終えて、打った英字を固定部分にする（Shiftを離してかな入力に戻るとき）
    private func finishAlphabetRun() {
        guard let run = alphabetRun else { return }
        let delimited = alphabetRunDelimited
        alphabetRun = nil
        guard !run.isEmpty else { return }
        fixedChunks.append(FixedChunk(reading: run, text: run, kind: .alphabet, delimited: delimited))
    }

    // MARK: - 区切り記号で囲んだ英字入力（DelimitedAlphabetSettings）

    /// 開始の記号: 入力中のかなを今の表示で固定し、英字入力を始める（Shift+英字の始まりと同じ）。
    /// Shift+英字の英字入力中なら、それを固定部分にしてから始める
    private func startDelimitedAlphabet(client: IMKTextInput) {
        captureDocumentContextIfStarting(client: client)
        finishAlphabetRun()
        lockDisplayOverride()
        lockComposerWithLiveConversion()
        cancelPrediction()
        alphabetRun = ""
        alphabetRunDelimited = true
        updateMarkedText(client: client, display: currentDisplay)
    }

    /// 終わりの記号: 打った英字を固定部分にしてかな入力に戻る。
    /// 何も打たずに終わりの記号を打ったとき（既定なら「__」）は、開始の記号そのものをかな入力に入れる
    /// （区切りに使っている記号を入れる手段を残すため。ローマ字の表にある記号ならその文字になる）
    private func finishDelimitedAlphabet(client: IMKTextInput) {
        guard alphabetRun?.isEmpty == false else {
            endAlphabetRun()
            composer.input(DelimitedAlphabetSettings.start)
            composerDidChange(client: client)
            return
        }
        finishAlphabetRun()
        updateMarkedText(client: client, display: currentDisplay)
    }

    /// 英字入力の末尾1文字を削除する。空になったら英字入力をやめて元のかな入力に戻る
    /// （区切り記号の英字入力では、英字が空になっても開始の記号を残し、もう一度の Backspace でやめる）
    private func deleteAlphabetBackward(client: IMKTextInput) {
        guard var run = alphabetRun else { return }
        if alphabetRunDelimited, run.isEmpty {
            // 開始の記号だけが残っている: それを消して英字入力をやめる
            endAlphabetRun()
            updateMarkedText(client: client, display: currentDisplay)
            return
        }
        if !run.isEmpty { run.removeLast() }
        if run.isEmpty, !alphabetRunDelimited {
            endAlphabetRun()
        } else {
            alphabetRun = run
        }
        updateMarkedText(client: client, display: currentDisplay)
    }

    /// 英字入力をやめる。英字入力を始めたときに固定したかながあれば、
    /// そのライブ変換結果ごと元に戻す（Shiftを押す前の表示に戻る）
    private func endAlphabetRun() {
        alphabetRun = nil
        guard let last = fixedChunks.last, last.kind == .liveConversion else { return }
        fixedChunks.removeLast()
        composer.prependText(last.reading)
        lastConversion = (last.reading, last.text)
    }

    /// 英字入力の候補: 打鍵通り / 小文字 / 大文字 / 先頭だけ大文字 / 全角
    private static func alphabetCandidates(_ text: String) -> [String] {
        var variants = [text, text.lowercased(), text.uppercased()]
        if let first = text.first {
            variants.append(String(first).uppercased() + text.dropFirst().lowercased())
        }
        if let fullwidth = text.applyingTransform(.fullwidthToHalfwidth, reverse: true) {
            variants.append(fullwidth)
        }
        var results: [String] = []
        for variant in variants where !results.contains(variant) { results.append(variant) }
        return results
    }

    // MARK: - 文節変換モード

    /// スペース押下: 全体を変換し、文節に分割して文節変換モードに入る
    private func enterSegmentMode(client: IMKTextInput) {
        conversionTask?.cancel()
        lockDisplayOverride()
        composer.flush()
        let reading = composer.text
        // 固定部分はそのまま先頭の文節にする（変換し直さない）
        // 英字入力中ならその英字を末尾の固定文節にする（候補は大文字/小文字/全角の変種。エンジンは呼ばない）
        let alphabetSegments = alphabetRun.map {
            [BunsetsuSegment(reading: $0, result: $0, candidates: Self.alphabetCandidates($0))]
        } ?? []
        let fixedSegments = fixedChunks.map { chunk -> BunsetsuSegment in
            switch chunk.kind {
            case .alphabet:
                return BunsetsuSegment(reading: chunk.reading, result: chunk.text,
                                       candidates: Self.alphabetCandidates(chunk.text))
            case .display, .liveConversion, .prediction:
                return BunsetsuSegment(reading: chunk.reading, result: chunk.text, candidates: nil)
            }
        } + alphabetSegments
        let alphabetSegmentIndex: Int? = alphabetSegments.isEmpty ? nil : fixedSegments.count - 1
        let fixedPrefix = fixedText
        guard !reading.isEmpty || !fixedSegments.isEmpty else { return }

        mode = .segmenting
        segmentGeneration += 1
        let generation = segmentGeneration
        segmentEdit = nil
        segmentsRetyped = false
        segmentMovedByArrow = false
        segmentFixedCount = fixedSegments.count

        // 暫定表示: 残りの読み全体を1文節として今の表示内容をそのまま使う
        let interim = (lastConversion?.reading == reading) ? lastConversion!.result : reading
        segments = fixedSegments + (reading.isEmpty ? []
            : [BunsetsuSegment(reading: reading, result: interim, candidates: nil)])
        let cachedConversion = (lastConversion?.reading == reading) ? lastConversion?.result : nil
        segmentBaseline = cachedConversion.map { fixedPrefix + $0 }
        segmentEngineBaseline = cachedConversion.map {
            fixedPrefix + (Self.engine.engineResult(forReading: reading, shown: $0) ?? $0)
        }
        // 英字入力からSpaceで来たときは、その英字の文節を選択して候補を出せるようにする
        currentSegmentIndex = alphabetSegmentIndex ?? min(fixedSegments.count, segments.count - 1)
        refreshSegmentDisplay(client: client)

        // 固定部分だけなら変換するものがない。そのまま選んでいる文節の候補ウィンドウを開く
        guard !reading.isEmpty else {
            openSegmentCandidates(client: client)
            return
        }

        // 合成中の訂正（読みを直す本線）はここで終わり
        cancelTypoCorrection()
        // 休止を待たずにスペースを押した場合の保険。こちらは読みを書き換えず候補ウィンドウに出す。
        // 休止で既に直っていれば訂正は出ない（同じ読みをもう一度見るだけ）
        typoWholeSentence = nil
        startTypoCorrection(reading: reading)

        let context = conversionContext + fixedPrefix
        segmentationPendingGeneration = generation
        conversionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let full: String
                if let cachedConversion {
                    full = cachedConversion
                } else {
                    full = try await Self.measureConversion(.segmenting, reading: reading, controller: self) {
                        try await Self.engine.convert(
                            reading: reading, context: context, candidateCount: 1).first ?? reading
                    }
                }
                let aligned = ReadingAligner.segmentReading(reading, conversion: full)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.mode == .segmenting, generation == self.segmentGeneration else { return }
                    self.segmentBaseline = fixedPrefix + full
                    self.segmentEngineBaseline = fixedPrefix
                        + (Self.engine.engineResult(forReading: reading, shown: full) ?? full)
                    self.segments = fixedSegments + aligned.map {
                        BunsetsuSegment(reading: $0.reading, result: $0.conversion, candidates: nil)
                    }
                    self.currentSegmentIndex = min(fixedSegments.count, self.segments.count - 1)
                    self.segmentationPendingGeneration = nil
                    if let client = self.client() {
                        self.refreshSegmentDisplay(client: client)
                        // 1 回の Space で最初の文節の候補ウィンドウまで開く（2026-10-17。それまでは
                        // 1 回目で文節に分けて表示し、2 回目で候補ウィンドウを開いていた）
                        self.openSegmentCandidates(client: client)
                    }
                }
            } catch is CancellationError {
            } catch {
                await MainActor.run {
                    if self.segmentationPendingGeneration == generation { self.segmentationPendingGeneration = nil }
                    self.reportConversionError(error, context: "文節分割エラー")
                }
            }
        }
    }

    private func handleSegmenting(_ event: NSEvent, client: IMKTextInput) -> Bool {
        // 文節を打ち直している間: 文字・Backspace・Esc はその文節に効く。それ以外のキーは、
        // 打ち直しを終えてから、いつもの文節変換のキーとして処理する（Return で全体を確定、Space で候補など）
        if segmentEdit != nil, let handled = handleSegmentEditKey(event, client: client) {
            return handled
        }
        let shift = event.modifierFlags.contains(.shift)
        switch Int(event.keyCode) {
        case kVK_Space, kVK_DownArrow:
            if var grid = panelGrid {
                grid.next()
                applyPanelSelection(grid)
            } else if !segmentationPending {
                openSegmentCandidates(client: client)
            }
            return true
        case kVK_UpArrow:
            if var grid = panelGrid {
                grid.previous()
                applyPanelSelection(grid)
            }
            return true
        case kVK_Tab where panelVisible:
            // 候補が 1 列に収まらないときだけ、列を横に並べた表に広げる・1 列に戻す。
            // 開いている間の Tab はアプリに渡さない（タブ文字が入らないように）
            if var grid = panelGrid, grid.toggleExpanded() {
                applyPanelSelection(grid)
            }
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            // 候補ウィンドウが開いていても全文節を確定する（選んだ候補は applyPanelSelection で反映済み）。
            // 1 回目の Space で候補ウィンドウが開くので、ここで閉じるだけにすると
            // 「打つ → Space → Enter」で確定できなくなる（Mozc・ことえりと同じく Enter で確定する）。
            // 文節を直し続けるときは ← / → で隣の文節へ移る
            if panelVisible { hidePanel() }
            commitSegments(client: client)
            DeveloperOverlay.shared.hide()
            return true
        case kVK_Escape:
            if panelVisible {
                hidePanel()
                refreshSegmentDisplay(client: client)
            } else {
                // 文節変換をやめてかな入力状態に戻る
                exitSegmentModeToKana(client: client)
            }
            return true
        case kVK_LeftArrow:
            if shift {
                resizeCurrentSegment(by: -1, client: client)
            } else if var grid = panelGrid, grid.isExpanded {
                // 表に広げている間だけ ←→ は隣の列の候補へ移る（文節は動かさない）
                if grid.moveColumn(by: -1) { applyPanelSelection(grid) }
            } else {
                hidePanel()
                moveSegmentSelection(by: -1, client: client)
            }
            return true
        case kVK_RightArrow:
            if shift {
                resizeCurrentSegment(by: +1, client: client)
            } else if var grid = panelGrid, grid.isExpanded {
                if grid.moveColumn(by: +1) { applyPanelSelection(grid) }
            } else {
                hidePanel()
                moveSegmentSelection(by: +1, client: client)
            }
            return true
        case kVK_Delete:
            hidePanel()
            // 選んでいる文節の読みを後ろから 1 文字消す（2026-11-11。それまではかな入力に戻っていた）。
            // 声で入れた文の言いよどみなど、文の途中の文節だけを消すのに使う。かな入力に戻すのは Esc。
            // 文節の区切りがまだ届いていないとき（文節が読み全体の 1 つしかない）は、今までどおりかな入力に戻る
            if !segmentationPending, segments.indices.contains(currentSegmentIndex) {
                startSegmentEdit(nil, client: client)
            } else {
                exitSegmentModeToKana(client: client)
            }
            return true
        default:
            // 候補ウィンドウが開いていれば、番号キーはその列の番号の候補を選ぶ
            // （文字として入れない。その番号の候補が無いときも何もしない）
            if let grid = panelGrid, let number = Self.candidateNumber(of: event) {
                if let index = grid.index(forNumber: number) {
                    choosePanelCandidate(at: index)
                }
                return true
            }
            // ←→ で文節を移したあとの文字入力なら、選んでいる文節をその文字から打ち直す（2026-11-10）。
            // 長い文の一部だけを直すのに、確定してから消して打ち直さなくて済む。
            // 文節を移していなければ、全文節を確定して新しい入力を始める（2026-11-17。Space で候補を選んで
            // そのまま続きを打つと、選んだ文節が打ち直しで置き換わって消えた。ほかの IME と同じ動きに戻す）。
            // 最初の文節を打ち直すときは Backspace から始める。
            // 文節の区切りがまだ届いていないとき（Space の直後。文節が読み全体の 1 つしかない）と、
            // 英字入力を始める文字（Shift+英字・区切り記号）も、確定して新しい入力を始める
            if let characters = event.characters, let first = characters.first,
               let scalar = first.unicodeScalars.first, scalar.isASCII,
               (0x21...0x7E).contains(scalar.value) {
                let startsAlphabet = Self.startsAlphabetRun(first)
                    || (DelimitedAlphabetSettings.isEnabled && first == DelimitedAlphabetSettings.start)
                if segmentMovedByArrow, !segmentationPending, !startsAlphabet,
                   segments.indices.contains(currentSegmentIndex) {
                    startSegmentEdit(first, client: client)
                    return true
                }
                commitSegments(client: client)
                if DelimitedAlphabetSettings.isEnabled, first == DelimitedAlphabetSettings.start {
                    startDelimitedAlphabet(client: client)
                } else if Self.startsAlphabetRun(first) {
                    inputAlphabet(first, client: client)
                } else {
                    captureDocumentContextIfStarting(client: client)
                    composer.input(first)
                    composerDidChange(client: client)
                }
                return true
            }
            commitSegments(client: client)
            return false
        }
    }

    // MARK: - 文節の打ち直し（文節変換中に文字を打つ）

    /// 選んでいる文節を、打った文字から打ち直す。
    ///
    /// 打つたびに、文全体（読みから変換した文節の全部）を新しい読みで変換し直す。打ち直した文節に合わせて
    /// 前後の文節も変わる（「こどもの公演に」の「こどもの」を「だいがくの」にすると「大学の講演に」）。
    /// 固定部分（表示形を指定した部分・英字）は変えず、左文脈として使う。ライブ変換が OFF なら、打ち直している間は
    /// かなのまま見せ、終えたときに変換し直す。
    /// Return で全体を確定、Space で今の文節の候補、←→ で隣の文節へ（いずれも打ち直しを終えてから）。
    /// Esc で、打ち直す前の文節列に戻す。
    /// 文節を空にして終えたら、その文節は消える（表示のとおりに確定する）。
    ///
    /// `character` が nil なら Backspace で始める: 文節の読みをそのまま打ち直しの読みにして、後ろから 1 文字消す
    /// （消している間は変換を止めて読みをかなで見せる。続きを打つか、打ち直しを終えたときに変換し直す）
    private func startSegmentEdit(_ character: Character?, client: IMKTextInput) {
        // 「文全体を訂正した候補」を選んでいたら、ここで文節に反映される
        hidePanel()
        guard segments.indices.contains(currentSegmentIndex) else { return }
        // 候補の取得・文節の伸縮の結果があとから届いて、打ち直している文節を書き換えないようにする
        conversionTask?.cancel()
        segmentGeneration += 1
        typoCorrectionTask?.cancel()
        typoCorrectionTask = nil
        typoWholeSentence = nil
        let index = currentSegmentIndex
        // 読みから変換した文節なら、読みから変換した文節の全部を変換し直す
        let whole = !segmentsFromAI && index >= segmentFixedCount
        let scopeStart = whole ? min(segmentFixedCount, index) : index
        let scopeEnd = whole ? segments.count : index + 1
        var composer = Self.makeComposer()
        if let character {
            composer.input(character)
        } else {
            composer.replaceText(segments[index].reading)
            composer.deleteBackward()
        }
        segmentEdit = SegmentEdit(
            composer: composer, scopeStart: scopeStart, originalSegments: segments, originalIndex: index,
            before: Array(segments[scopeStart..<index]), after: Array(segments[(index + 1)..<scopeEnd]),
            outside: Array(segments[scopeEnd...]), splits: whole)
        segmentsRetyped = true
        if character != nil {
            segmentEditDidChange(client: client)
        } else {
            conversionTask?.cancel()
            showSegmentEdit(client: client)
            endSegmentModeIfEmptied(client: client)
        }
    }

    /// Backspace で最後の文節まで消して未確定文字列が空になったら、文節変換を終える
    /// （かな入力中に Backspace で全部消したときと同じ、何も入力していない状態にする）
    private func endSegmentModeIfEmptied(client: IMKTextInput) {
        guard segmentEdit != nil, segments.allSatisfy({ $0.result.isEmpty }) else { return }
        finishSegmentEdit(client: client, reconverts: false)
        exitSegmentModeToKana(client: client)
    }

    /// 打ち直している間のキー。処理したら true/false（アプリに渡すか）、打ち直しを終えて
    /// いつもの文節変換のキーとして処理を続けるなら nil
    private func handleSegmentEditKey(_ event: NSEvent, client: IMKTextInput) -> Bool? {
        guard var edit = segmentEdit else { return nil }
        switch Int(event.keyCode) {
        case kVK_Delete:
            // 空になったら、それ以上は何もしない（2026-11-11。それまでは打ち直す前に戻していた。
            // Backspace で文節を消せるようにしたので、戻すと、押し続けたときに「消す → 戻る」を繰り返す）。
            // 戻すのは Esc
            if !edit.composer.isEmpty {
                edit.composer.deleteBackward()
                // 削除中は変換を止め、打ち直しの読みをかなで見せる（入力中の Backspace と同じ。次の 1 文字で再開する）
                edit.shown = nil
                segmentEdit = edit
                conversionTask?.cancel()
                showSegmentEdit(client: client)
                endSegmentModeIfEmptied(client: client)
            }
            return true
        case kVK_Escape:
            cancelSegmentEdit(client: client)
            return true
        default:
            if let first = event.characters?.first, let scalar = first.unicodeScalars.first, scalar.isASCII,
               (0x21...0x7E).contains(scalar.value) {
                edit.composer.input(first)
                segmentEdit = edit
                segmentEditDidChange(client: client)
                return true
            }
            // 「z」+ スペースで全角スペース（入力中のスペースと同じ）
            if Int(event.keyCode) == kVK_Space,
               event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
               edit.composer.completesKey(with: " ") {
                edit.composer.input(" ")
                segmentEdit = edit
                segmentEditDidChange(client: client)
                return true
            }
            // Space・↓ はこのあと今の文節の候補を開くので、文節を分け直さない（候補を引く文節が途中で変わらないように）
            let opensCandidates = [kVK_Space, kVK_DownArrow].contains(Int(event.keyCode))
            // 空にした文節はここで消え、選択はその場所に来た文節（次の文節。最後の文節を消したなら前の文節）に移る。
            // 消した文節から見て隣へ行く ← → は、それで済んでいるので、もう 1 つ動かさない
            let removes = edit.composer.isEmpty
            let wasLast = currentSegmentIndex == segments.count - 1
            finishSegmentEdit(client: client, reconverts: !opensCandidates)
            if removes, !event.modifierFlags.contains(.shift) {
                let key = Int(event.keyCode)
                if (key == kVK_RightArrow && !wasLast) || (key == kVK_LeftArrow && wasLast) { return true }
            }
            return nil
        }
    }

    /// 打ち直している範囲の、今見せる文節列と、カーソルを置く文節（範囲の中の位置）。
    ///
    /// 届いている変換が今の読みのものならそれを使う。読みが伸びただけなら、増えたかなと未解決ローマ字を
    /// カーソルのある文節の後ろに足す（その文節の終わりが打ち直しの終わりと一致しているときだけ。一致していないと
    /// 足す場所が読みの順とずれる）。それ以外（変換がまだ無い・文字を消した）は、前後を打ち直す前の変換のままにして、
    /// 打ち直しの読みをかなで見せる
    private func segmentEditSpan(_ edit: SegmentEdit) -> (segments: [BunsetsuSegment], current: Int, exact: Bool) {
        let text = edit.composer.text
        let pending = edit.composer.pending
        if let shown = edit.shown, shown.segments.indices.contains(shown.current) {
            if text == shown.editReading, pending.isEmpty {
                return (shown.segments, shown.current, true)
            }
            if shown.aligned, text.hasPrefix(shown.editReading) {
                var segments = shown.segments
                let added = String(text.dropFirst(shown.editReading.count))
                segments[shown.current].reading += added
                segments[shown.current].result += added + pending
                return (segments, shown.current, false)
            }
        }
        let editing = BunsetsuSegment(reading: text, result: text + pending, candidates: nil)
        return (edit.before + [editing] + edit.after, edit.before.count, false)
    }

    /// 打ち直しの内容を文節列に写して表示する（どの確定の経路でも、表示のとおりに確定されるようにする）
    private func showSegmentEdit(client: IMKTextInput) {
        guard let edit = segmentEdit, edit.scopeStart <= segments.count else { return }
        let span = segmentEditSpan(edit)
        segments = Array(segments[..<edit.scopeStart]) + span.segments + edit.outside
        currentSegmentIndex = edit.scopeStart + span.current
        refreshSegmentDisplay(client: client)
    }

    /// 打ち直しの読みが変わった: 表示を更新し、範囲の読み全体を変換し直す
    private func segmentEditDidChange(client: IMKTextInput) {
        showSegmentEdit(client: client)
        conversionTask?.cancel()
        guard let edit = segmentEdit, liveConversionEnabled else { return }
        let editReading = edit.composer.text
        guard edit.shown?.editReading != editReading else { return }
        let beforeReading = edit.before.map(\.reading).joined()
        let reading = beforeReading + editReading + edit.after.map(\.reading).joined()
        guard !reading.isEmpty else { return }
        let editEnd = beforeReading.count + editReading.count
        let scopeStart = edit.scopeStart
        let splits = edit.splits
        let context = conversionContext + segments[..<min(scopeStart, segments.count)].map(\.result).joined()
        conversionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let full = try await Self.engine.convert(
                    reading: reading, context: context, candidateCount: 1).first ?? reading
                guard !Task.isCancelled else { return }
                let pieces = Self.retypedSegments(reading: reading, conversion: full, splits: splits)
                // 打ち直しの読みの終わりを含む文節
                var end = 0, current = 0, aligned = false
                for (index, piece) in pieces.enumerated() {
                    end += piece.reading.count
                    current = index
                    if end >= editEnd {
                        aligned = end == editEnd && editEnd > 0
                        break
                    }
                }
                let shown = (editReading: editReading, segments: pieces, current: current, aligned: aligned)
                await MainActor.run {
                    guard self.mode == .segmenting, var edit = self.segmentEdit, edit.scopeStart == scopeStart,
                          edit.composer.text.hasPrefix(editReading), let client = self.client() else { return }
                    edit.shown = shown
                    self.segmentEdit = edit
                    self.showSegmentEdit(client: client)
                }
            } catch is CancellationError {
            } catch {
                await MainActor.run { self.reportConversionError(error, context: "変換エラー") }
            }
        }
    }

    /// 変換結果を文節列にする（分け直さない範囲は 1 文節）
    private static func retypedSegments(reading: String, conversion: String, splits: Bool) -> [BunsetsuSegment] {
        guard splits else { return [BunsetsuSegment(reading: reading, result: conversion, candidates: nil)] }
        return ReadingAligner.segmentReading(reading, conversion: conversion).map {
            BunsetsuSegment(reading: $0.reading, result: $0.conversion, candidates: nil)
        }
    }

    /// 打ち直しをやめて、打ち直す前の文節列に戻す
    private func cancelSegmentEdit(client: IMKTextInput) {
        guard let edit = segmentEdit else { return }
        conversionTask?.cancel()
        segmentEdit = nil
        segments = edit.originalSegments
        currentSegmentIndex = edit.originalIndex
        refreshSegmentDisplay(client: client)
    }

    /// 打ち直しを終える: 未解決のローマ字を確定し、文節列を表示のとおりにする。空にした文節は消す。
    /// 全体の読み（`composer`）と固定部分も合わせて、Esc でかなに戻したときに打ち直した読みが出るようにする。
    /// 表示が今の読みの変換になっていなければ（変換が届く前に終えた・文字を消したあと・ライブ変換が OFF）、
    /// 範囲をもう一度変換し直す（Return で確定したときは、表示のとおりに確定されて変換し直さない）
    private func finishSegmentEdit(client: IMKTextInput, reconverts: Bool = true) {
        guard var edit = segmentEdit else { return }
        conversionTask?.cancel()
        edit.composer.flush()
        segmentEdit = nil
        guard edit.scopeStart <= segments.count else { return }
        let span = segmentEditSpan(edit)
        let spanSegments = span.segments.filter { !$0.reading.isEmpty || !$0.result.isEmpty }
        segments = Array(segments[..<edit.scopeStart]) + spanSegments + edit.outside
        let current = edit.scopeStart + min(span.current, max(0, spanSegments.count - 1))
        currentSegmentIndex = max(0, min(current, segments.count - 1))
        if edit.splits {
            // 全体の読みを、読みから変換した文節の読みの並びに合わせる
            composer.replaceText(segments[min(segmentFixedCount, segments.count)...].map(\.reading).joined())
            cancelConversion()
        } else {
            syncCompositionWithRetypedSegment(at: edit.scopeStart, removed: spanSegments.isEmpty)
        }
        segmentGeneration += 1
        // 英字の文節を Backspace で短くしただけなら、英字のままにする（かな漢字変換に通さない。候補は英字の変種）
        let alphabetOnly = !edit.splits && spanSegments.count == 1 && Self.isAlphabetText(spanSegments[0].reading)
            && spanSegments[0].reading == spanSegments[0].result
        if alphabetOnly {
            segments[edit.scopeStart].candidates = Self.alphabetCandidates(spanSegments[0].result)
        }
        refreshSegmentDisplay(client: client)
        if reconverts, !span.exact, !spanSegments.isEmpty, !alphabetOnly {
            reconvertRetypedSpan(start: edit.scopeStart, count: spanSegments.count, splits: edit.splits)
        }
    }

    /// 英字・数字・ASCII の記号だけの文字列か（かなに戻さない固定部分として扱う）
    private static func isAlphabetText(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { $0.isASCII }
    }

    /// 打ち直しを終えたあと、範囲（`start` から `count` 文節）の読みを変換し直して文節に分け直す。
    /// 結果が届くまでに確定した・文節を動かした（伸縮・候補ウィンドウ）なら何もしない
    private func reconvertRetypedSpan(start: Int, count: Int, splits: Bool) {
        guard start + count <= segments.count else { return }
        let span = Array(segments[start..<(start + count)])
        let reading = span.map(\.reading).joined()
        guard !reading.isEmpty else { return }
        let shownResults = span.map(\.result)
        let context = conversionContext + segments[..<start].map(\.result).joined()
        let generation = segmentGeneration
        conversionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let full = try await Self.engine.convert(
                    reading: reading, context: context, candidateCount: 1).first ?? reading
                guard !Task.isCancelled else { return }
                let pieces = Self.retypedSegments(reading: reading, conversion: full, splits: splits)
                await MainActor.run {
                    guard self.mode == .segmenting, generation == self.segmentGeneration, self.segmentEdit == nil,
                          !self.panelVisible, start + count <= self.segments.count,
                          self.segments[start..<(start + count)].map(\.result) == shownResults,
                          let client = self.client() else { return }
                    // 選んでいる文節は、読みの同じ位置を含む文節に移す
                    let selected = self.currentSegmentIndex
                    var offset: Int?
                    if selected >= start, selected < start + count {
                        offset = self.segments[start...selected].reduce(0) { $0 + $1.reading.count }
                    }
                    self.segments.replaceSubrange(start..<(start + count), with: pieces)
                    if let offset {
                        var end = 0, index = 0
                        for (pieceIndex, piece) in pieces.enumerated() {
                            end += piece.reading.count
                            index = pieceIndex
                            if end >= offset { break }
                        }
                        self.currentSegmentIndex = start + index
                    } else if selected >= start + count {
                        self.currentSegmentIndex = selected + pieces.count - count
                    }
                    self.refreshSegmentDisplay(client: client)
                }
            } catch is CancellationError {
            } catch {
                await MainActor.run { self.reportConversionError(error, context: "変換エラー") }
            }
        }
    }

    /// 打ち直した固定部分の文節に合わせて、固定部分（`fixedChunks`・英字入力）を直す。
    /// AI の結果から作った文節列（`segmentsFromAI`）は、もとの読みと対応していないので触らない
    private func syncCompositionWithRetypedSegment(at index: Int, removed: Bool) {
        guard !segmentsFromAI, index < segmentFixedCount else { return }
        // 英字入力中の英字は、固定部分の後ろに 1 つだけある
        var chunk = removed || !segments.indices.contains(index) ? nil
            : FixedChunk(reading: segments[index].reading, text: segments[index].result, kind: .liveConversion)
        // 英字のままの文節（英字を Backspace で短くした）は、英字の固定部分のままにする（かなに戻さない）
        if let text = chunk?.text, chunk?.reading == text, Self.isAlphabetText(text) {
            chunk?.kind = .alphabet
            if index < fixedChunks.count, fixedChunks[index].kind == .alphabet {
                chunk?.delimited = fixedChunks[index].delimited
            }
        }
        if index < fixedChunks.count {
            if let chunk { fixedChunks[index] = chunk } else { fixedChunks.remove(at: index) }
        } else {
            alphabetRun = nil
            if let chunk { fixedChunks.append(chunk) }
        }
        if chunk == nil { segmentFixedCount -= 1 }
    }

    // MARK: - 打ち間違いの訂正（TypoNormalizer）

    /// 入力の休止（既定 300ms）を待って、読みそのものを直す。
    ///
    /// iroha はライブ変換が主で、スペースを押さずに確定することも多い。しかも打ち間違いに
    /// 気づいた人はスペースではなく Backspace を押すので、「変換を要求した時点」では遅い。
    /// 人が入力を止める場所は文節や句の切れ目になりやすく、認知的には変換キーを押す地点に近い。
    ///
    /// 未解決のローマ字が残っている間（`pending`）は走らせない。打ちかけの語を
    /// typo と誤認するのを避けるため（SWIFT-PORT.md §5）
    private func scheduleTypoCorrection() {
        typoIdleTask?.cancel()
        typoIdleTask = nil
        guard TypoNormalizerSettings.isEnabled, let normalizer = Self.typoNormalizer(),
              mode == .composing, alphabetRun == nil, displayOverride == nil,
              composer.pending.isEmpty
        else { return }
        let reading = composer.text
        guard TypoNormalizerSettings.accepts(reading: reading),
              // 直した直後の読み・ユーザが取り消した読みは触らない（直し合いを起こさない）
              reading != lastTypoCorrection?.corrected, reading != typoRejectedReading
        else { return }
        let threshold = TypoNormalizerSettings.threshold
        let minimumLength = TypoNormalizerSettings.minimumLength
        let delay = remainingTypoIdleDelay()
        typoIdleGeneration += 1
        let generation = typoIdleGeneration
        typoIdleTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: delay)
                // 休止中に入力が進んでいたら推論しない（ライブ変換と計算を取り合わない）
                let stillValid = await MainActor.run {
                    generation == self.typoIdleGeneration && self.mode == .composing
                        && self.composer.text == reading && self.composer.pending.isEmpty
                }
                guard stillValid,
                      let correction = try await Self.measureTypoCorrection(
                        .idle, reading: reading, controller: self, operation: {
                            // 数字などで区切った部分にも最低文字数を当てる（短い部分は別の語の typo に見えやすい）
                            try await normalizer.correction(
                                for: reading, threshold: threshold, minimumSegmentLength: minimumLength)
                        }),
                      // 「読みの末尾に足しただけ」は訂正ではなく続きの補完。打ちかけの読みは
                      // 常に終わりが足りなく見えるので、入力中は必ず捨てる
                      !correction.isTrailingInsertionOnly
                else { return }
                await MainActor.run {
                    guard generation == self.typoIdleGeneration, self.mode == .composing,
                          self.composer.text == reading, self.composer.pending.isEmpty,
                          let client = self.client() else { return }
                    self.applyTypoCorrection(correction, client: client)
                }
            } catch is CancellationError {
            } catch {
                NSLog("iroha: 打ち間違い訂正エラー: \(error)")
            }
        }
    }

    /// 読みを訂正後のものに差し替え、その読みで変換し直す
    private func applyTypoCorrection(_ correction: TypoCorrection, client: IMKTextInput) {
        composer.replaceText(correction.corrected)
        lastTypoCorrection = (original: correction.reading, corrected: correction.corrected)
        typoUndoAvailable = true
        cancelPrediction()
        composerDidChange(client: client)
        // 表示を更新したあとに出す（小窓の位置は更新後の未確定文字列の末尾で決まる）
        showTypoFeedback(correction, client: client)
    }

    /// 「打った読み → 直した読み」をカーソル下の小窓に出す。
    ///
    /// 訂正は**読み**に対して起きるが、ライブ変換がONだと画面に出るのは変換後の文字列なので、
    /// 何がどう直ったかは読みの形でしか見せられない。同時に Backspace で戻せることも伝える
    /// （この取り消しは、直されたことに気づいた人が最初に押すキーに充ててある）。
    /// カーソル位置を教えてくれないアプリでは小窓を出さない（取り消し自体は効く）
    private func showTypoFeedback(_ correction: TypoCorrection, client: IMKTextInput) {
        hideTypoFeedback()
        // 予測の候補と同じ小窓に出すので、候補は引っ込める（訂正の小窓が閉じたら出し直す）
        cancelPrediction()
        guard let feedback = TypoCorrectionFeedback.make(from: correction),
              let rect = caretRect(client: client, markedTextLength: currentDisplay.utf16.count), typoUndoAvailable
        else { return }
        let text = Self.attributedTypoFeedback(feedback)
        typoFeedback = text
        CaretPanel.shared.show(text, hint: Self.typoFeedbackHint, near: rect)
        typoFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: Self.typoFeedbackLifetime)
            guard !Task.isCancelled, let self else { return }
            await MainActor.run { self.hideTypoFeedback() }
        }
    }

    /// 小窓を閉じる。Backspace で取り消せる状態が終わったとき（`typoUndoAvailable` の didSet）と、
    /// 出しっぱなしにしないための保険のタイマーから呼ばれる。
    /// **取り消せる状態そのものは終わらせない** — 小窓が消えても、続けて何か打つまでは戻せる
    private func hideTypoFeedback() {
        typoFeedbackTask?.cancel()
        typoFeedbackTask = nil
        guard typoFeedback != nil else { return }
        typoFeedback = nil
        CaretPanel.shared.hide()
        // 小窓を譲ったので予測を出せるようになる
        refreshPrediction()
    }

    /// 変わった部分だけを目立たせる。消えた側は取り消し線、入った側は濃く太く
    /// （半透明の背景の上に出るので、色の違いだけに頼らない）
    private static func attributedTypoFeedback(_ feedback: TypoCorrectionFeedback) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let result = NSMutableAttributedString()
        func append(_ text: String, _ attributes: [NSAttributedString.Key: Any]) {
            guard !text.isEmpty else { return }
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        let faded: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        append(feedback.prefix, faded)
        append(feedback.originalChanged, [
            .font: font,
            .foregroundColor: NSColor.secondaryLabelColor,
            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            .strikethroughColor: NSColor.secondaryLabelColor,
        ])
        append(feedback.suffix, faded)
        append(" → ", faded)
        let kept: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor,
        ]
        append(feedback.prefix, kept)
        append(feedback.correctedChanged, [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ])
        append(feedback.suffix, kept)
        return result
    }

    /// 自動で直した直後の Backspace は、1文字消すのではなく訂正を取り消して打った読みに戻す。
    /// 「直されたけど違う」と思った人が最初に押すキーがこれなので、そこを取り消しに充てる。
    /// 訂正のあと何か打っていれば（`typoUndoAvailable` が false）通常の削除に戻る
    private func undoTypoCorrection(client: IMKTextInput) -> Bool {
        guard typoUndoAvailable, let last = lastTypoCorrection,
              composer.text == last.corrected, composer.pending.isEmpty else { return false }
        composer.replaceText(last.original)
        typoRejectedReading = last.original
        lastTypoCorrection = nil
        typoUndoAvailable = false
        cancelPrediction()
        composerDidChange(client: client)
        return true
    }

    /// 最後の打鍵からの経過を引いた、訂正を走らせるまでの残り時間
    private func remainingTypoIdleDelay() -> Duration {
        let elapsed = lastKeyEventTime.duration(to: .now)
        let delay = TypoNormalizerSettings.idleDelay
        return elapsed >= delay ? .zero : delay - elapsed
    }

    /// 進行中の訂正を捨てる
    private func cancelTypoCorrection() {
        typoIdleTask?.cancel()
        typoIdleTask = nil
        typoIdleGeneration += 1
        lastTypoCorrection = nil
        typoUndoAvailable = false
        typoRejectedReading = nil
    }

    /// 読み全体を打ち間違い訂正モデルに 1 回だけ通す（結果は候補ウィンドウで使う）。
    /// 設定OFF・モデルなし・対象外の読みなら何もしない
    private func startTypoCorrection(reading: String) {
        typoCorrectionTask?.cancel()
        typoCorrectionTask = nil
        guard TypoNormalizerSettings.isEnabled, TypoNormalizerSettings.accepts(reading: reading),
              let normalizer = Self.typoNormalizer() else { return }
        let threshold = TypoNormalizerSettings.threshold
        let minimumLength = TypoNormalizerSettings.minimumLength
        typoCorrectionTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                return try await Self.measureTypoCorrection(.conversion, reading: reading, controller: self) {
                    try await normalizer.correction(
                        for: reading, threshold: threshold, minimumSegmentLength: minimumLength)
                }
            } catch {
                NSLog("iroha: 打ち間違い訂正エラー: \(error)")
                return nil
            }
        }
    }

    /// この文節に当たる訂正候補（訂正後の読みでの変換結果と、訂正後の読みそのもの）。
    /// 差分が文節境界をまたぐときや、しきい値に届かなかったときは空
    private func typoCandidates(
        correction: TypoCorrection?, segmentIndex: Int, segmentReadings: [String], context: String
    ) async -> [String] {
        // 訂正は未確定の読み全体に対して出している。文節の列の先頭には英字や取り入れた予測などの
        // 固定部分が付いていることがあるので、末尾から読みが一致する範囲を探して対応づける
        guard let correction else { return [] }
        guard let placement = correction.placement(inSegmentsWithFixedPrefix: segmentReadings) else {
            // 差分が文節境界をまたいでいる（実測 6.8%）。typo のせいで文節の切り方そのものが
            // 崩れている場合（「さsてえいただいていて」→「さ|sて|えいただいていて」）がこれで、
            // 1 文節を直しても直らない。読み全体を訂正した候補を先頭の文節に出し、
            // 選ばれたら文節ごと置き換える
            return await typoWholeSentenceCandidate(
                correction: correction, segmentIndex: segmentIndex,
                segmentReadings: segmentReadings, context: context)
        }
        guard placement.index == segmentIndex else { return [] }
        var results: [String] = []
        if let converted = try? await Self.engine.convert(
            reading: placement.correctedReading, context: context, candidateCount: 1).first,
           !converted.isEmpty {
            results.append(converted)
        }
        // 訂正後の読みそのものも出す。打ち間違いでローマ字がかなにならずに残った場合
        // （「とうじょうsじない」）は、ひらがなに直るだけで用が足りることがある
        if !results.contains(placement.correctedReading) {
            results.append(placement.correctedReading)
        }
        return results
    }

    /// 文全体を訂正した候補（差分が文節境界をまたぐときだけ）。
    /// 出すのは訂正対象の先頭の文節だけ。選ばれたときの置き換えに使う情報を控えておく
    private func typoWholeSentenceCandidate(
        correction: TypoCorrection, segmentIndex: Int, segmentReadings: [String], context: String
    ) async -> [String] {
        guard let offset = correction.segmentOffset(inSegments: segmentReadings),
              offset == segmentIndex,
              // 文節が1つしかないなら通常の候補生成で足りる（またぐ境界が無い）
              segmentReadings.count - offset > 1,
              let converted = try? await Self.engine.convert(
                reading: correction.corrected, context: context, candidateCount: 1).first,
              !converted.isEmpty
        else { return [] }
        await MainActor.run {
            self.typoWholeSentence = (converted, correction.corrected, offset)
        }
        return [converted]
    }

    /// 「文全体を訂正した候補」を今選んでいるか。
    ///
    /// 候補の反映は `applyPanelSelection` が「その文節の結果を書き換える」形で行うので、
    /// この候補を選んだ瞬間は「先頭の文節＝文全体の訂正」＋「後ろに元のままの文節」という
    /// 半端な状態になる。表示では後ろを隠し（`refreshSegmentDisplay`）、
    /// 候補ウィンドウを閉じるときに文節ごと差し替える（`applyTypoWholeSentenceIfSelected`）
    private var isSelectingTypoWholeSentence: Bool {
        guard let whole = typoWholeSentence, currentSegmentIndex == whole.segmentOffset,
              segments.indices.contains(currentSegmentIndex) else { return false }
        return segments[currentSegmentIndex].result == whole.candidate
    }

    /// 「文全体を訂正した候補」を選んだまま候補ウィンドウを閉じたら、訂正対象の文節を
    /// まとめて差し替える。Return でも Escape でも文節移動でも同じ（irohaは
    /// 「最後に選んでいた候補を残す」動きなので、閉じ方で結果を変えない）
    private func applyTypoWholeSentenceIfSelected() {
        guard isSelectingTypoWholeSentence, let whole = typoWholeSentence,
              whole.segmentOffset <= segments.count else { return }
        let replacement = ReadingAligner.segmentReading(whole.reading, conversion: whole.candidate)
            .map {
                // 訂正由来なので確定しても学習しない（打ち間違えた読みを覚えると
                // ライブ変換に戻ってきてしまう。1文節の訂正候補と同じ扱い）
                BunsetsuSegment(reading: $0.reading, result: $0.conversion,
                                candidates: nil, unlearnableCandidates: [$0.conversion])
            }
        guard !replacement.isEmpty else { return }
        segments = Array(segments[..<whole.segmentOffset]) + replacement
        currentSegmentIndex = min(whole.segmentOffset, segments.count - 1)
        typoWholeSentence = nil
    }

    /// 現在の文節の候補ウィンドウを開く
    private func openSegmentCandidates(client: IMKTextInput) {
        guard segments.indices.contains(currentSegmentIndex) else { return }
        let index = currentSegmentIndex
        if let cached = segments[index].candidates {
            showPanel(with: cached)
            return
        }
        let reading = segments[index].reading
        let context = conversionContext + segments[..<index].map(\.result).joined()
        let generation = segmentGeneration
        let count = candidateCount
        let segmentReadings = segments.map(\.reading)
        let correctionTask = typoCorrectionTask
        Task { [weak self] in
            guard let self else { return }
            do {
                var candidates = try await Self.measureConversion(.candidates, reading: reading, controller: self) {
                    try await Self.engine.convert(reading: reading, context: context, candidateCount: count)
                }
                // 今表示している変換結果を先頭に置く（エンジンの並びが確率順で変わっても、
                // 候補ウィンドウを開いた瞬間に表示が変わらないように）
                let current = await MainActor.run { self.segments.indices.contains(index) ? self.segments[index].result : "" }
                if !current.isEmpty {
                    candidates.removeAll { $0 == current }
                    candidates.insert(current, at: 0)
                }
                // ユーザ定義の変換ルール（User Rewriter）の出力を合流させる。
                // エンジンとは独立した候補生成源で、第一候補（今の表示）はそのままにして
                // その直後に置く（「きょう」→ スペース2回で日付が選べる）
                let rewrites = UserRewriteRuleStore.shared.current.candidates(forReading: reading)
                    .filter { !candidates.contains($0) }
                candidates.insert(contentsOf: rewrites, at: min(1, candidates.count))
                // 打ち間違いの訂正も同じやり方で合流させる（スペース押下時に始めた 1 回ぶんを待つ）。
                // 変換ルールの後ろに置く: ルールはユーザが自分で書いたもので確実性が高い
                let typoFixes = await self.typoCandidates(
                    correction: await correctionTask?.value, segmentIndex: index,
                    segmentReadings: segmentReadings, context: context
                ).filter { !candidates.contains($0) }
                let typoInsertIndex = min(1 + rewrites.count, candidates.count)
                candidates.insert(contentsOf: typoFixes, at: typoInsertIndex)
                // 記号・顔文字・絵文字（Mozc のデータ）。絵文字は 7 番目、顔文字・記号はエンジンの候補の後ろ。
                // 今の表示・変換ルール・訂正は動かさない
                let symbols = SymbolCandidateSettings.isEnabled
                    ? SymbolCandidateSettings.table?.candidates(forReading: reading) ?? SymbolCandidates()
                    : SymbolCandidates()
                candidates = SymbolCandidateMerger.merge(
                    candidates, with: symbols, protectedCount: typoInsertIndex + typoFixes.count)
                // 定番のフォールバック候補（ひらがな・カタカナ）を末尾に追加
                for extra in [reading, hiraganaToKatakana(reading)] where !candidates.contains(extra) {
                    candidates.append(extra)
                }
                // ユーザ辞書のうちライブ変換から除外した語（候補ウィンドウ専用）を含む候補も
                // 学習しない。部分一致で合成された候補（「#tag をつける」等）も対象
                let candidateOnlyWords = UserDictionaryStore.shared.current.candidateOnlyWords(in: reading)
                // 打ち間違いの訂正を選んだ確定も学習しない。学習は読み全体 → 確定文字列を覚えるので、
                // 覚えると打ち間違えた読みがライブ変換で勝手に直るようになる
                // （過剰訂正を候補ウィンドウの中に閉じ込めた意味がなくなる）
                // 記号・顔文字・絵文字も学習しない。覚えると「わらい」だけを打ったときにライブ変換が絵文字になる
                let unlearnable = Set(rewrites).union(typoFixes).union(candidates.filter { candidate in
                    candidateOnlyWords.contains { candidate.contains($0) }
                }).union(SymbolCandidateMerger.unlearnableCandidates(in: candidates, symbols: symbols))
                let finalCandidates = candidates
                await MainActor.run {
                    guard self.mode == .segmenting, generation == self.segmentGeneration,
                          self.currentSegmentIndex == index else { return }
                    self.segments[index].candidates = finalCandidates
                    self.segments[index].unlearnableCandidates = unlearnable
                    self.showPanel(with: finalCandidates)
                }
            } catch {
                await MainActor.run { self.reportConversionError(error, context: "候補生成エラー") }
            }
        }
    }

    private func moveSegmentSelection(by delta: Int, client: IMKTextInput) {
        let newIndex = currentSegmentIndex + delta
        guard segments.indices.contains(newIndex) else { return }
        currentSegmentIndex = newIndex
        // 直したい文節へ移ったので、このあと文字を打てばその文節を打ち直す
        segmentMovedByArrow = true
        refreshSegmentDisplay(client: client)
    }

    /// Shift+←→: 現在の文節の読みを1文字伸縮し、現在文節と以降を再変換する
    private func resizeCurrentSegment(by delta: Int, client: IMKTextInput) {
        hidePanel()
        guard segments.indices.contains(currentSegmentIndex) else { return }
        var currentReading = segments[currentSegmentIndex].reading
        // 現在文節より後ろの読みをまとめる
        var remainderReading = segments[(currentSegmentIndex + 1)...].map(\.reading).joined()

        if delta < 0 {
            guard currentReading.count > 1 else { return }
            remainderReading = String(currentReading.removeLast()) + remainderReading
        } else {
            guard !remainderReading.isEmpty else { return }
            currentReading.append(remainderReading.removeFirst())
        }

        segmentGeneration += 1
        let generation = segmentGeneration
        let index = currentSegmentIndex
        let context = conversionContext + segments[..<index].map(\.result).joined()
        let newCurrentReading = currentReading
        let newRemainderReading = remainderReading

        // 暫定表示: 変更された部分は読みのまま見せる
        segments = Array(segments[..<index])
            + [BunsetsuSegment(reading: newCurrentReading, result: newCurrentReading, candidates: nil)]
            + (newRemainderReading.isEmpty ? []
               : [BunsetsuSegment(reading: newRemainderReading, result: newRemainderReading, candidates: nil)])
        refreshSegmentDisplay(client: client)

        conversionTask?.cancel()
        conversionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (currentResult, remainderFull) = try await Self.measureConversion(
                    .resegmenting, reading: newCurrentReading + newRemainderReading, controller: self
                ) {
                    let current = try await Self.engine.convert(
                        reading: newCurrentReading, context: context, candidateCount: 1).first ?? newCurrentReading
                    guard !newRemainderReading.isEmpty else { return (current, nil as String?) }
                    let remainder = try await Self.engine.convert(
                        reading: newRemainderReading, context: context + current,
                        candidateCount: 1).first ?? newRemainderReading
                    return (current, remainder)
                }
                var remainderSegments: [BunsetsuSegment] = []
                if let remainderFull {
                    remainderSegments = ReadingAligner.segmentReading(
                        newRemainderReading, conversion: remainderFull
                    ).map { BunsetsuSegment(reading: $0.reading, result: $0.conversion, candidates: nil) }
                }
                guard !Task.isCancelled else { return }
                let finalRemainder = remainderSegments
                await MainActor.run {
                    guard self.mode == .segmenting, generation == self.segmentGeneration else { return }
                    self.segments = Array(self.segments[..<index])
                        + [BunsetsuSegment(reading: newCurrentReading, result: currentResult, candidates: nil)]
                        + finalRemainder
                    if let client = self.client() {
                        self.refreshSegmentDisplay(client: client)
                    }
                }
            } catch is CancellationError {
            } catch {
                await MainActor.run { self.reportConversionError(error, context: "文節再変換エラー") }
            }
        }
    }

    /// 文節変換をやめて、読み（かな）の入力状態に戻る
    private func exitSegmentModeToKana(client: IMKTextInput) {
        conversionTask?.cancel()
        typoCorrectionTask?.cancel()
        typoCorrectionTask = nil
        typoWholeSentence = nil
        segmentGeneration += 1
        mode = .composing
        segments = []
        segmentBaseline = nil
        segmentEngineBaseline = nil
        segmentsFromAI = false
        segmentEdit = nil
        segmentsRetyped = false
        segmentMovedByArrow = false
        hidePanel()
        cancelConversion()
        updateMarkedText(client: client, display: kanaDisplay)
    }

    /// 全文節の変換結果を結合して確定する
    private func commitSegments(client: IMKTextInput?) {
        let text = segments.map(\.result).joined()
        forgetRejectedLearnings()
        learnIfCorrected(committed: text)
        logSegmentsCommit(committed: text)
        recordInputHistory(composerText: nil)
        commitText(text.isEmpty ? kanaDisplay : text, client: client)
    }

    /// 文節変換の結果がエンジンの出力と違っていたら、ユーザによる修正として学習する。
    /// 覚えるのは入力の読み全体 → 確定文字列と、直す前にエンジンが出していた結果で、
    /// 次に同じ読みを丸ごと入力し、エンジンがまた同じ結果を出したときだけ再現する。
    /// 学習が差し替えた結果を、ユーザがエンジンの結果に戻して確定したら、その学習を消す
    private func learnIfCorrected(committed: String) {
        guard LearningSettings.isActive, !segmentsFromAI, !segmentsRetyped, !compositionHasVoice,
              !segments.isEmpty, !committed.isEmpty,
              let baseline = segmentBaseline, committed != baseline else { return }
        // 変換ルールの出力（日付・時刻など）や、候補ウィンドウ専用のユーザ辞書語を選んだ確定は
        // 学習しない。覚えると「きょう → 2026/09/06」が翌日以降も第一候補になったり、
        // ライブ変換から除外したハッシュタグが学習経由でライブ変換に出てしまう
        guard !segments.contains(where: { $0.unlearnableCandidates.contains($0.result) }) else { return }
        let reading = segments.map(\.reading).joined()
        let engineResult = segmentEngineBaseline ?? baseline
        deferCommitEffect {
            Task.detached(priority: .utility) {
                if committed == engineResult {
                    LearningStore.shared.forget(reading: reading, engineResult: engineResult, result: baseline)
                } else {
                    LearningStore.shared.record(reading: reading, replaced: engineResult, result: committed)
                }
            }
        }
    }

    // MARK: - 学習用ログ（ConversionLog）

    /// 文節変換での確定を学習用ログに記録する（記録する範囲は `ConversionLogSettings.scope`）。
    /// 学習と同じく変換ルールの出力や候補ウィンドウ専用の語（`unlearnableCandidates`）を含む確定は残さない
    /// （毎回変わる日付や、読みと対応しない定型文は学習例にならない）
    private func logSegmentsCommit(committed: String) {
        guard ConversionLogSettings.isActive, !segmentsFromAI, !segmentsRetyped, !segments.isEmpty,
              !committed.isEmpty,
              !segments.contains(where: { $0.unlearnableCandidates.contains($0.result) }) else { return }
        logConversion(
            mode: .segments, context: conversionContext, reading: segments.map(\.reading).joined(),
            proposed: segmentBaseline, committed: committed,
            segments: segments.map { ConversionLogEntry.Segment(reading: $0.reading, result: $0.result) })
    }

    /// 確定1件を学習用ログに書く（設定OFFなら何もしない。書き込みは非同期）。
    /// - Parameters:
    ///   - context: エンジンに渡した左文脈（文書側の文脈 ＋ 未確定文字列の固定部分）
    ///   - reading: 確定した部分のひらがなの読み
    ///   - proposed: エンジンが提示していた変換結果（不明なら nil）
    ///   - committed: 実際に確定した文字列（固定部分を除く）
    private func logConversion(
        mode: ConversionLogEntry.Mode, context: String, reading: String, proposed: String?,
        committed: String, segments: [ConversionLogEntry.Segment]? = nil
    ) {
        guard ConversionLogSettings.isActive, !reading.isEmpty, !committed.isEmpty else { return }
        // 声で入れた読みは音声認識の表記から求め直したもので、打った読みではない（`compositionHasVoice`）
        guard !compositionHasVoice else { return }
        // プライベートモード中に始めた合成を、モードを切ってから確定した場合。左文脈にモード中の確定が入っている
        if documentContext == nil, recentCommittedHasPrivateText { return }
        let source: ConversionLogEntry.ContextSource =
            documentContext != nil ? .document : (recentCommitted.isEmpty ? .none : .committed)
        let entry = ConversionLogEntry(
            mode: mode, context: context, contextSource: source, reading: reading,
            proposed: proposed, committed: committed, segments: segments, model: Self.engineModelName)
        // 左文脈のない確定・読みをそのままの1文字は記録しない。
        // 「直した確定だけ」の設定なら、モデルの出力をそのまま確定したものも残さない
        guard ConversionLogSettings.shouldRecord(entry) else { return }
        deferCommitEffect { ConversionLog.shared.record(entry) }
    }

    /// 文節列を未確定文字列として表示する（現在の文節は太い下線）
    private func refreshSegmentDisplay(client: IMKTextInput) {
        let attributed = NSMutableAttributedString()
        var selectionLocation = 0
        // 「文全体を訂正した候補」を選んでいる間は、その候補が後ろの文節ぶんまで含んでいるので、
        // 元のままの文節を並べると二重に見えてしまう。確定するまでは隠しておく
        let visibleSegments = isSelectingTypoWholeSentence
            ? Array(segments[...currentSegmentIndex]) : segments
        for (index, segment) in visibleSegments.enumerated() {
            let underline: NSUnderlineStyle = (index == currentSegmentIndex) ? .thick : .single
            attributed.append(NSAttributedString(
                string: segment.result,
                attributes: [
                    .underlineStyle: underline.rawValue,
                    .underlineColor: NSColor.labelColor,
                ]
            ))
            if index == currentSegmentIndex {
                selectionLocation = attributed.string.utf16.count
            }
        }
        client.setMarkedText(
            attributed,
            selectionRange: NSRange(location: selectionLocation, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
        developerOverlayMarkedLength = attributed.length
        followDeveloperOverlay(client: client)
        followPrivateModeIndicator(client: client)
    }

    /// 候補ウィンドウを今の文節の先頭の下に開く。選んでいるのは先頭（今の表示）
    private func showPanel(with candidates: [String]) {
        guard !candidates.isEmpty else { return }
        let segmentStart = segments[..<min(currentSegmentIndex, segments.count)]
            .reduce(0) { $0 + $1.result.utf16.count }
        // 位置を聞いている間に次のキーが来ていたら開かない（文節の状態が変わっている）
        let keyTime = lastKeyEventTime
        let anchor = client().flatMap { caretRect(client: $0, markedTextLength: segmentStart) }
        guard mode == .segmenting, keyTime == lastKeyEventTime else { return }
        panelCandidates = candidates
        let grid = CandidateGrid(count: candidates.count)
        panelGrid = grid
        // 専門辞書の語を含む候補には、辞書の名前の印を付ける
        let lookup = TermDictionaryStore.shared.lookup
        let reading = currentSegmentIndex < segments.count ? segments[currentSegmentIndex].reading : ""
        let labels = lookup.isEmpty ? [] : candidates.map { lookup.labels(reading: reading, candidate: $0) }
        CandidateWindow.shared.show(candidates, labels: labels, grid: grid, near: anchor) { [weak self] index in
            self?.choosePanelCandidate(at: index)
        }
    }

    private func hidePanel() {
        applyTypoWholeSentenceIfSelected()
        CandidateWindow.shared.hide()
        panelGrid = nil
        panelCandidates = []
    }

    // MARK: - ライブ変換

    /// 入力内容が変わった: 表示を更新し、LLM変換を非同期に走らせる
    private func composerDidChange(client: IMKTextInput) {
        conversionTask?.cancel()
        updateMarkedText(client: client, display: currentDisplay)
        // 打ち間違いの訂正はライブ変換のON/OFFに関わらず仕掛ける（読みを直すのが仕事なので）
        scheduleTypoCorrection()
        scheduleAIFixCheck()

        // 予測の候補は手元の入力履歴を引くだけなので、変換の到着や休止を待たずに出す
        refreshPrediction()

        let reading = composer.text
        guard liveConversionEnabled, !reading.isEmpty else { return }
        // 変換済みの読みと同じなら再変換不要
        if lastConversion?.reading == reading { return }

        // 固定部分は変換し直さず、後続の変換の文脈として渡す
        let context = conversionContext + fixedText
        conversionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let candidates = try await Self.measureConversion(.live, reading: reading, controller: self) {
                    try await Self.engine.convert(reading: reading, context: context, candidateCount: 1)
                }
                guard !Task.isCancelled, let best = candidates.first else { return }
                await MainActor.run {
                    self.lastConversion = (reading, best)
                    // 変換中にさらに入力が進んでいたら表示しない（新しい変換の結果を待つ）
                    guard self.mode == .composing, self.composer.text == reading else { return }
                    if self.displayOverride == nil, let client = self.client() {
                        self.updateMarkedText(client: client, display: self.currentDisplay)
                    }
                }
            } catch is CancellationError {
                // 新しい入力に置き換えられた
            } catch {
                await MainActor.run { self.reportConversionError(error, context: "変換エラー") }
            }
        }
    }

    /// 現在表示すべき未確定文字列（変換結果があればそれ、なければかな）+ 未解決ローマ字
    ///
    /// ちらつき防止: 入力が進んで読みが伸びた場合も、前回の変換結果を接頭辞として
    /// 使い続け、新しく増えたかなだけを末尾に足す（新しい変換結果が届いたら置き換わる）
    private var currentDisplay: String {
        // 話している間は、音声認識の途中結果を末尾に足して見せる
        compositionDisplay + (voicePartial ?? "")
    }

    /// 合成の表示（音声認識の途中結果を除く）
    private var compositionDisplay: String {
        let prefix = fixedText
        if alphabetRun != nil { return prefix + composer.display + alphabetRunDisplay }
        if let displayOverride { return prefix + displayOverride }
        if let lastConversion {
            if lastConversion.reading == composer.text {
                return prefix + lastConversion.result + composer.pending
            }
            if composer.text.hasPrefix(lastConversion.reading) {
                let addedKana = composer.text.dropFirst(lastConversion.reading.count)
                return prefix + lastConversion.result + addedKana + composer.pending
            }
        }
        return prefix + composer.display
    }

    private func cancelConversion() {
        conversionTask?.cancel()
        conversionTask = nil
        lastConversion = nil
    }

    // MARK: - 未確定文字列の表示と確定

    private func updateMarkedText(client: IMKTextInput, display: String) {
        let attributed = NSAttributedString(
            string: display,
            attributes: [
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: NSColor.labelColor,
            ]
        )
        client.setMarkedText(
            attributed,
            selectionRange: NSRange(location: display.utf16.count, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
        // 訂正の小窓を出している間にライブ変換の結果が届くと、未確定文字列の長さが変わって
        // カーソルが動く。内容はそのままに位置だけ追う（作り直すとちらつく）
        if typoFeedback != nil,
           let rect = caretRect(client: client, markedTextLength: display.utf16.count), let typoFeedback {
            CaretPanel.shared.show(typoFeedback, hint: Self.typoFeedbackHint, near: rect)
        }
        developerOverlayMarkedLength = display.utf16.count
        followDeveloperOverlay(client: client)
        followPrivateModeIndicator(client: client)
    }

    /// 現在の表示内容（ライブ変換結果 or かな or 文節列）をそのまま確定する。
    /// 小窓に出している予測の候補は、Tabで選んでいなければ確定に含めない
    private func commitCurrent(client: IMKTextInput?) {
        if mode == .segmenting { hidePanel() }
        cancelPrediction()
        // キー入力以外の確定（フォーカス移動等）でも合成状態の変化を知らせる
        defer { SelectionActionCoordinator.isIMEComposing = false }
        forgetRejectedLearnings()
        guard let text = resolveCommitText(logging: true) else { return }
        // 入力中の読み（resolveCommitText で flush 済み）を確定する表記は、確定文字列から固定部分を除いたもの
        let fixedPrefix = fixedText
        recordInputHistory(
            composerText: alphabetRun == nil && text.hasPrefix(fixedPrefix)
                ? String(text.dropFirst(fixedPrefix.count)) : nil)
        commitText(text, client: client)
    }

    /// 通常確定で挿入されるはずの文字列を解決する（composer.flushの副作用あり。
    /// 呼び出し後は必ずcommitTextするか、状態を破棄/維持したまま確定を待つこと）。
    /// `logging` が真なら、解決した内容をそのまま確定するものとして学習用ログに記録する
    /// （AI変換のように別の文字列を確定する呼び出しでは偽にする）
    private func resolveCommitText(logging: Bool = false) -> String? {
        if mode == .segmenting {
            let text = segments.map(\.result).joined()
            return text.isEmpty ? kanaDisplay : text
        }
        guard isComposing else { return nil }
        // 固定部分（F6/F7等で指定した見た目）は常にそのまま先頭に付く
        let prefix = fixedText
        if let alphabetRun {
            // 英字入力中: 固定部分 + 英字をそのまま確定する（composerは空）
            return prefix + composer.display + alphabetRun
        }
        if let displayOverride {
            // F6/F7等で上書き表示中はその内容を確定する
            if logging {
                // applyFunctionKeyConversionでflush済みなので composer.text がこの部分の読み。
                // ライブ変換が同じ読みを変換していれば、それを退けて表示形を選んだ記録になる
                let reading = composer.text
                logConversion(
                    mode: .functionKey, context: conversionContext + prefix, reading: reading,
                    proposed: lastConversion?.reading == reading ? lastConversion?.result : nil,
                    committed: displayOverride)
            }
            return prefix + displayOverride
        }
        // 未解決ローマ字を確定（"n"→"ん"）。flushで増えたかなは変換結果の後ろに付ける
        let readingBeforeFlush = composer.text
        composer.flush()
        let flushedSuffix = String(composer.text.dropFirst(readingBeforeFlush.count))
        if let lastConversion, lastConversion.reading == readingBeforeFlush {
            if logging {
                // ライブ変換の表示をそのまま確定（修正なしの例）。flushで増えたかなは読みにも結果にも付く
                let text = lastConversion.result + flushedSuffix
                logConversion(
                    mode: .live, context: conversionContext + prefix, reading: composer.text,
                    proposed: text, committed: text)
            }
            return prefix + lastConversion.result + flushedSuffix
        }
        if let lastConversion, readingBeforeFlush.hasPrefix(lastConversion.reading) {
            // 変換が追いつく前の確定: 表示と同じく「変換済み接頭辞 + 追加のかな」を確定する
            let addedKana = readingBeforeFlush.dropFirst(lastConversion.reading.count)
            return prefix + lastConversion.result + addedKana + flushedSuffix
        }
        return prefix + composer.display
    }

    // MARK: - AIで直す（誤変換の疑いがあるとき。`AIFixSettings`）

    /// 入力の休止を待って、表示しているライブ変換に誤変換の疑いがあるかを調べ、あれば窓を出す。
    ///
    /// 判定はモデル単体（`ZenzEngine.convertWithConfidence`）でもう一度貪欲に変換して得るマージンで行う。
    /// 表示はデコレータの鎖（学習・ユーザ辞書・原稿の表記など）を通った結果なので、モデル単体の結果と
    /// 一致したときだけ判定する（`AIFixRule.isSuspicious`）。追加の計算は休止 1 回につき生成 1 回。
    /// AI には送らない（送るのは窓を押したとき）
    private func scheduleAIFixCheck() {
        aiFixIdleTask?.cancel()
        aiFixIdleTask = nil
        guard AIFixSettings.isActive, liveConversionEnabled,
              aiFixRequestTask == nil, aiFixUndo == nil else { return }
        let reading = composer.text
        guard !reading.isEmpty, reading.count <= AIFixRule.maximumReadingLength,
              reading != aiFixRejectedReading else { return }
        let threshold = AIFixSettings.threshold
        let delay = remainingTypoIdleDelay()
        aiFixGeneration += 1
        let generation = aiFixGeneration
        aiFixIdleTask = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: delay) } catch { return }
            // その読みのライブ変換が届くのを待つ（届いていなければ表示と比べられない）
            let pendingConversion = await MainActor.run { self.conversionTask }
            await pendingConversion?.value
            let target: (context: String, shown: String)? = await MainActor.run {
                guard generation == self.aiFixGeneration, self.canOfferAIFix(reading: reading),
                      let shown = self.lastConversion?.result else { return nil }
                return (self.conversionContext + self.fixedText, shown)
            }
            guard let target, !Task.isCancelled,
                  let scored = try? await Self.convertWithConfidence(reading: reading, context: target.context),
                  AIFixRule.isSuspicious(scored, shown: target.shown, reading: reading, threshold: threshold)
            else { return }
            await MainActor.run {
                guard generation == self.aiFixGeneration, self.canOfferAIFix(reading: reading),
                      self.lastConversion?.result == target.shown, let client = self.client() else { return }
                self.offerAIFix(reading: reading, context: target.context, shown: target.shown, client: client)
            }
        }
    }

    /// モデル単体の貪欲変換とマージン。推論エンジンに合わせて呼び分ける（MLX のときに `zenz` を参照すると
    /// llama.cpp のモデルも読み込んでしまう）
    private static func convertWithConfidence(reading: String, context: String) async throws -> ScoredConversion {
        switch engineBackend {
        case .mlx: return try await mlxEngine.convertWithConfidence(reading: reading, context: context)
        case .llamaCpp: return try await zenz.convertWithConfidence(reading: reading, context: context)
        }
    }

    /// 窓を出してよい状態か。第一版は合成の状態が単純なときだけにする（固定部分・英字・表示形の上書き・
    /// 未解決のローマ字がない）。打ち間違いの訂正の知らせが出ている間も出さない（訂正の結果を先に見てもらう）
    private func canOfferAIFix(reading: String) -> Bool {
        aiFixBlocker(reading: reading) == nil && typoFeedback == nil
    }

    /// 今の未確定文字列を AI に送れないときの理由（窓に出す）。送れるなら nil
    private func aiFixBlocker(reading: String) -> String? {
        guard AIFixSettings.isActive, mode == .composing, !isTranslating, composer.text == reading else {
            return "今の入力はAIに送れません"
        }
        guard TranslationService.isAvailable else { return "AIサービスが設定されていません（設定 > モデル）" }
        guard reading.count <= AIFixRule.maximumReadingLength else {
            return "\(AIFixRule.maximumReadingLength)文字を超える読みは送れません"
        }
        guard fixedChunks.isEmpty, alphabetRun == nil, displayOverride == nil else {
            return "固定した部分・英字・表示形の切り替えを含む入力は送れません"
        }
        guard composer.pending.isEmpty, lastConversion?.reading == reading else {
            return "変換が終わってから押してください"
        }
        return nil
    }

    private func offerAIFix(reading: String, context: String, shown: String, client: IMKTextInput) {
        // カーソル位置を教えてくれないアプリでは窓を出さない
        let generation = aiFixGeneration
        guard let rect = caretRect(client: client, markedTextLength: currentDisplay.utf16.count),
              generation == aiFixGeneration else { return }
        aiFixOffer = (reading, context, shown)
        AIFixBadge.shared.showOffer(near: rect, shortcut: AIFixSettings.shortcut?.rawValue) { [weak self] in
            guard let self, let client = self.client() else { return }
            self.requestAIFix(client: client)
        }
    }

    /// 窓が出ている間のキーと、AI の案に差し替えた直後のキーを処理する。処理したら true
    private func handleAIFixKey(_ event: NSEvent, client: IMKTextInput) -> Bool {
        if let undo = aiFixUndo {
            aiFixUndo = nil
            hideAIFixFeedback()
            if Int(event.keyCode) == kVK_Delete,
               event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
               undoAIFix(undo, client: client) {
                return true
            }
        }
        // ショートカットは窓が出ていなくても、入力中ならいつでも今の変換を送る（2026-11-08）
        if AIFixSettings.isActive, mode == .composing, !composer.text.isEmpty,
           let shortcut = AIFixSettings.shortcut,
           shortcut.matches(keyCode: event.keyCode, modifierFlags: event.modifierFlags) {
            if aiFixRequestTask != nil { return true }  // 確認中に押し直したときは何もしない
            if aiFixOffer == nil {
                let reading = composer.text
                cancelAIFix()
                if let reason = aiFixBlocker(reading: reading) {
                    showAIFixMessage(reason, client: client)
                    return true
                }
                if let shown = lastConversion?.result {
                    aiFixOffer = (reading, conversionContext + fixedText, shown)
                }
            }
            requestAIFix(client: client)
            return true
        }
        cancelAIFix()
        return false
    }

    /// 窓に出している変換（窓が出ていなければショートカットを押したときの変換）を AI に送る
    private func requestAIFix(client: IMKTextInput) {
        guard let offer = aiFixOffer, aiFixBlocker(reading: offer.reading) == nil,
              lastConversion?.result == offer.shown,
              let rect = caretRect(client: client, markedTextLength: currentDisplay.utf16.count)
        else {
            cancelAIFix()
            return
        }
        aiFixOffer = nil
        aiFixIdleTask?.cancel()
        aiFixIdleTask = nil
        aiFixMessageTask?.cancel()
        AIFixBadge.shared.showMessage("AIで確認中…", near: rect)
        aiFixGeneration += 1
        let generation = aiFixGeneration
        let request = AIRequest(
            instructions: AIFixRule.instructions,
            userMessage: AIFixRule.message(context: offer.context, reading: offer.reading, conversion: offer.shown))
        aiFixRequestTask = Task { [weak self] in
            let result = await Self.runAIFixRequest(request)
            guard let self else { return }
            await MainActor.run {
                guard generation == self.aiFixGeneration else { return }
                self.aiFixRequestTask = nil
                self.finishAIFix(result, offer: offer)
            }
        }
    }

    /// AI に頼む。`aiFixTimeout` を過ぎたら失敗にする
    private static func runAIFixRequest(_ request: AIRequest) async -> Result<String, AIFailure> {
        await withTaskGroup(of: Result<String, AIFailure>?.self) { group in
            group.addTask { await TranslationService.runReportingFailure(request) }
            group.addTask {
                try? await Task.sleep(for: aiFixTimeout)
                return Task.isCancelled ? nil : .failure(AIFailure(message: "10秒で答えが返りませんでした"))
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return .failure(AIFailure(message: "答えが返りませんでした"))
        }
    }

    private func finishAIFix(_ result: Result<String, AIFailure>, offer: (reading: String, context: String, shown: String)) {
        // 待っている間にキーが来ていれば世代が進んでここには来ないが、念のため状態も確かめる
        guard let client = client(), mode == .composing, composer.text == offer.reading,
              lastConversion?.result == offer.shown else {
            AIFixBadge.shared.hide()
            return
        }
        switch result {
        case .failure(let failure):
            let reason = failure.message.count > 40 ? String(failure.message.prefix(40)) + "…" : failure.message
            showAIFixMessage("AIに頼めませんでした（\(reason)）", client: client)
        case .success(let output):
            guard let answer = AIFixRule.answer(from: output, current: offer.shown) else {
                showAIFixMessage("AIの答えを使えませんでした", client: client)
                return
            }
            guard answer != offer.shown else {
                showAIFixMessage("AI: このままでよいようです", client: client)
                return
            }
            AIFixBadge.shared.hide()
            // 文節に区切った未確定文字列にする（Enter で確定、Space で文節ごとに直せる）。
            // AI の結果なので学習にも変換記録にも残さない（`segmentsFromAI`）
            presentAIResultAsSegments(answer, reading: offer.reading, client: client)
            aiFixUndo = (reading: offer.reading, original: offer.shown)
            showAIFixFeedback(original: offer.shown, corrected: answer, client: client)
        }
    }

    /// 窓に短い知らせを出し、少し経ったら閉じる
    private func showAIFixMessage(_ text: String, client: IMKTextInput) {
        guard let rect = caretRect(client: client, markedTextLength: currentDisplay.utf16.count) else {
            AIFixBadge.shared.hide()
            return
        }
        AIFixBadge.shared.showMessage(text, near: rect)
        let generation = aiFixGeneration
        aiFixMessageTask?.cancel()
        aiFixMessageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            await MainActor.run {
                guard generation == self.aiFixGeneration else { return }
                AIFixBadge.shared.hide()
            }
        }
    }

    /// 「今の変換 → AI の案」を行の下の小窓に出す（打ち間違いの訂正の知らせと同じ書式）
    private func showAIFixFeedback(original: String, corrected: String, client: IMKTextInput) {
        guard let feedback = AIFixRule.feedback(original: original, corrected: corrected),
              let rect = caretRect(client: client, markedTextLength: developerOverlayMarkedLength) else { return }
        aiFixFeedbackShown = true
        CaretPanel.shared.show(Self.attributedTypoFeedback(feedback), hint: Self.typoFeedbackHint, near: rect)
        aiFixFeedbackTask?.cancel()
        aiFixFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: Self.aiFixFeedbackLifetime)
            guard !Task.isCancelled, let self else { return }
            await MainActor.run { self.hideAIFixFeedback() }
        }
    }

    private func hideAIFixFeedback() {
        aiFixFeedbackTask?.cancel()
        aiFixFeedbackTask = nil
        guard aiFixFeedbackShown else { return }
        aiFixFeedbackShown = false
        CaretPanel.shared.hide()
    }

    /// AI の案に差し替えた直後の Backspace: 元のライブ変換の表示に戻す
    private func undoAIFix(_ undo: (reading: String, original: String), client: IMKTextInput) -> Bool {
        guard mode == .segmenting, segmentsFromAI, !panelVisible, composer.text == undo.reading else { return false }
        segmentGeneration += 1
        mode = .composing
        segments = []
        segmentBaseline = nil
        segmentEngineBaseline = nil
        segmentsFromAI = false
        typoWholeSentence = nil
        lastConversion = (undo.reading, undo.original)
        aiFixRejectedReading = undo.reading
        updateMarkedText(client: client, display: currentDisplay)
        return true
    }

    /// 窓を閉じ、判定・依頼をやめる
    private func cancelAIFix() {
        aiFixIdleTask?.cancel()
        aiFixIdleTask = nil
        aiFixRequestTask?.cancel()
        aiFixRequestTask = nil
        aiFixMessageTask?.cancel()
        aiFixMessageTask = nil
        aiFixGeneration += 1
        aiFixOffer = nil
        AIFixBadge.shared.hide()
    }

    /// 確定・入力の終わり: 窓も取り消しも閉じる
    private func endAIFix() {
        cancelAIFix()
        aiFixUndo = nil
        aiFixRejectedReading = nil
        hideAIFixFeedback()
    }

    // MARK: - AIで処理して確定（修飾キー+Enter）

    /// AI変換: 現在の未確定文字列をAI（プリセットのプロンプト）で変換する。
    /// 合成状態はリセットせず生かしたまま結果を待つ（Escで通常の未確定状態に戻れる）。
    /// 結果が日本語（校正・言い換えなど）なら確定せず、文節に区切った未確定文字列として返す
    /// （`presentAIResultAsSegments`。Enterで確定、Space・矢印で文節ごとに直せる）。英訳など日本語でない結果はそのまま確定する
    private func handleAICommit(_ preset: AICommitPreset, client: IMKTextInput) -> Bool {
        if mode == .segmenting { hidePanel() }
        guard let japanese = resolveCommitText(), !japanese.isEmpty else { return true }
        // 結果を文節に区切るための読み（resolveCommitText が未解決ローマ字を flush した後の値）
        let reading = mode == .segmenting
            ? segments.map(\.reading).joined()
            : fixedChunks.map(\.reading).joined() + composer.text + (alphabetRun ?? "")
        guard TranslationService.isAvailable else {
            // macOS 26未満 / Apple Intelligence無効 / モデル未選択: 通常の確定にフォールバック
            commitText(japanese, client: client)
            return true
        }
        conversionTask?.cancel()  // ライブ変換の到着で翻訳中表示が上書きされないように
        translationGeneration += 1
        let generation = translationGeneration
        isTranslating = true
        translatingJapanese = japanese
        translationLabel = preset.displayName
        translationPartial = ""
        translationSpinnerIndex = 0
        refreshTranslatingMarkedText(client: client)
        startTranslationSpinner()

        translationTask = Task { [weak self] in
            // ストリーミング: 届いた結果を随時マークテキストに反映する
            let request = preset.request(for: japanese)
            let output = await TranslationService.run(request, onPartial: { [weak self] partial in
                guard let self else { return }
                Task { @MainActor in
                    guard self.isTranslating,
                          generation == self.translationGeneration else { return }
                    self.translationPartial = partial
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let client = self.client() {
                        self.refreshTranslatingMarkedText(client: client)
                    }
                }
            })
            guard let self else { return }
            await MainActor.run {
                guard self.isTranslating,
                      generation == self.translationGeneration else { return }
                self.isTranslating = false
                if let output, Self.containsJapanese(output), let client = self.client() {
                    self.presentAIResultAsSegments(output, reading: reading, client: client)
                    return
                }
                // 失敗・タイムアウト時は日本語をそのまま確定（テキストを失わない）
                self.commitText(output ?? japanese, client: self.client())
            }
        }
        return true
    }

    /// AIの結果（日本語）を、確定せずに文節に区切った未確定文字列として出す。
    /// 読みとの対応は `ReadingAligner` で取る（校正で語や句読点が変わって対応が取れなければ全体で1文節）。
    /// AIの結果は学習にも変換記録にも残さない（`segmentsFromAI`）。読みと対応しない言い換えを覚えると、
    /// ライブ変換に戻ってきて読みと違う文字列が出るため
    private func presentAIResultAsSegments(_ output: String, reading: String, client: IMKTextInput) {
        translationTask = nil
        stopTranslationSpinner()
        conversionTask?.cancel()
        typoWholeSentence = nil
        mode = .segmenting
        segmentGeneration += 1
        segments = ReadingAligner.segmentReading(reading, conversion: output).map {
            BunsetsuSegment(reading: $0.reading, result: $0.conversion, candidates: nil)
        }
        segmentBaseline = output
        segmentEngineBaseline = output
        segmentsFromAI = true
        segmentEdit = nil
        segmentsRetyped = false
        segmentMovedByArrow = false
        segmentFixedCount = 0
        currentSegmentIndex = 0
        refreshSegmentDisplay(client: client)
    }

    /// ひらがな・カタカナ・漢字を1文字でも含むか（AIの結果を確定せずに文節で返すかの判定）
    static func containsJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF,  // ひらがな・カタカナ
                 0x31F0...0x31FF,  // カタカナ拡張
                 0x3400...0x4DBF,  // CJK統合漢字拡張A
                 0x4E00...0x9FFF,  // CJK統合漢字
                 0xF900...0xFAFF,  // CJK互換漢字
                 0xFF66...0xFF9F,  // 半角カタカナ
                 0x20000...0x2FA1F: // CJK統合漢字拡張B以降・互換漢字補助
                return true
            default:
                return false
            }
        }
    }

    /// 処理中の表示: 「日本語 ⇢ (途中までの結果)スピナー」をグレー下線で表示。
    /// スピナーはタイマーで、結果はストリーミングの到着で、それぞれ再描画される
    private func refreshTranslatingMarkedText(client: IMKTextInput) {
        let spinner = Self.spinnerFrames[translationSpinnerIndex % Self.spinnerFrames.count]
        let text = translationPartial.isEmpty
            ? "\(translatingJapanese) ⇢ \(translationLabel) \(spinner)"
            : "\(translatingJapanese) ⇢ \(translationPartial) \(spinner)"
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: NSColor.secondaryLabelColor,
            ]
        )
        client.setMarkedText(
            attributed,
            selectionRange: NSRange(location: text.utf16.count, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
    }

    private func startTranslationSpinner() {
        translationSpinnerTimer?.invalidate()
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self, self.isTranslating else { return }
            self.translationSpinnerIndex += 1
            if let client = self.client() {
                self.refreshTranslatingMarkedText(client: client)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        translationSpinnerTimer = timer
    }

    private func stopTranslationSpinner() {
        translationSpinnerTimer?.invalidate()
        translationSpinnerTimer = nil
    }

    /// 翻訳待ちを取り消し、元の未確定表示に戻す
    private func cancelTranslation(client: IMKTextInput?) {
        translationGeneration += 1
        translationTask?.cancel()
        translationTask = nil
        isTranslating = false
        stopTranslationSpinner()
        guard let client else { return }
        if mode == .segmenting {
            refreshSegmentDisplay(client: client)
        } else {
            updateMarkedText(client: client, display: currentDisplay)
        }
    }

    /// 指定文字列を確定して状態をリセットする
    // MARK: - 「こえ」モード（音声で読みを入れる。`VoiceInput`）

    /// 音声認識の結果を、打った読みと同じように未確定文字列へ入れる（確定はしない）。
    ///
    /// 認識結果（漢字かな交じり）は分かち書きして読みに戻し（`VoiceTranscript`）、読みは合成中の読みの末尾に足して
    /// ライブ変換に任せる。英字・数字など読みに戻さない部分は、Shift+英字と同じ固定部分にする。
    /// 固定部分より前の読みは、固定するときの表示を先に変換しておく（未変換のまま固定するとかなで残るため）。
    /// 英数モードでは合成を作れないので、認識結果の表記をそのまま確定する
    func insertVoiceTranscript(_ recognized: String) {
        guard !isTranslating, let client = client() else { return }
        let style = Self.punctuationStyle
        let transcript = VoiceRecognition.transcript(
            from: recognized, comma: String(style.first ?? "、"), period: String(style.last ?? "。"))
        guard !transcript.isEmpty else {
            clearVoicePartial()
            return
        }
        let utteranceID = VoiceLogSettings.isActive ? UUID().uuidString : nil
        if let utteranceID {
            VoiceLog.shared.record(.utterance(
                id: utteranceID, recognizer: VoiceInputSettings.recognizer.rawValue, recognized: recognized,
                transcript: transcript))
        }
        guard japaneseMode else {
            closeCommitUndo()
            voicePartial = nil
            voiceUtteranceIDs = utteranceID.map { [$0] } ?? []
            commitText(transcript.surface, client: client)
            return
        }
        // 文節変換中なら、そこまでを確定してから続きとして入れる
        if mode == .segmenting { commitCurrent(client: client) }
        closeCommitUndo()
        endAIFix()
        cancelPrediction()
        hideTypoFeedback()
        typoUndoAvailable = false
        captureDocumentContextIfStarting(client: client)
        // 次の 1 文字を打ったときと同じ準備: 英字入力を閉じ、F6 等の表示形を固定する
        finishAlphabetRun()
        lockDisplayOverride()
        composer.flush()

        voiceInsertGeneration += 1
        let generation = voiceInsertGeneration
        // 固定部分の前にある読み（今の合成の読みに続く分を含む）を、左文脈つきで順に変換する
        let parts = transcript.parts
        let needsConversion = parts.enumerated().contains { index, part in
            guard case .fixed = part else { return false }
            return index > 0 || !composer.text.isEmpty
        }
        guard needsConversion else {
            applyVoiceTranscript(transcript, utteranceID: utteranceID, locked: [:], client: client)
            return
        }
        let baseContext = conversionContext + fixedText
        let baseReading = composer.text
        Task { [weak self] in
            guard let self else { return }
            var context = baseContext
            var reading = baseReading
            var locked: [Int: (reading: String, text: String)] = [:]
            for (index, part) in parts.enumerated() {
                switch part {
                case .reading(let kana, _):
                    reading += kana
                case .fixed(let text):
                    if !reading.isEmpty {
                        let converted = (try? await Self.engine.convert(
                            reading: reading, context: context, candidateCount: 1))?.first ?? reading
                        locked[index] = (reading, converted)
                        context += converted
                        reading = ""
                    }
                    context += text
                }
            }
            let result = locked
            await MainActor.run {
                guard generation == self.voiceInsertGeneration, let client = self.client() else { return }
                self.applyVoiceTranscript(transcript, utteranceID: utteranceID, locked: result, client: client)
            }
        }
    }

    /// 読みと固定部分を合成に入れる。`locked` は固定部分（`parts` の位置）ごとの「その前の読み → 変換結果」。
    /// 変換を待つ間に合成が変わって読みが合わなくなっていたら、今のライブ変換の結果かかなで固定する。
    /// `utteranceID` は発話の記録の識別子（記録が OFF なら nil）
    private func applyVoiceTranscript(
        _ transcript: VoiceTranscript, utteranceID: String?, locked: [Int: (reading: String, text: String)],
        client: IMKTextInput
    ) {
        guard !isTranslating else { return }
        if mode == .segmenting { commitCurrent(client: client) }
        captureDocumentContextIfStarting(client: client)
        voicePartial = nil
        // 合成が空のところへ入れたときだけ、あとで音声認識の表記と変換結果を比べる
        // （打った読みに続けたときは、どこからが声の分かを表示から切り分けられない）
        let comparesWithRecognition = !isComposing
        finishAlphabetRun()
        lockDisplayOverride()
        for (index, part) in transcript.parts.enumerated() {
            composer.flush()
            switch part {
            case .reading(let kana, _):
                composer.replaceText(composer.text + kana)
            case .fixed(let fixed):
                let reading = composer.text
                if !reading.isEmpty {
                    let text: String
                    if let conversion = locked[index], conversion.reading == reading {
                        text = conversion.text
                    } else if let lastConversion, lastConversion.reading == reading {
                        text = lastConversion.result
                    } else {
                        text = reading
                    }
                    fixedChunks.append(FixedChunk(reading: reading, text: text, kind: .liveConversion))
                    composer = Self.makeComposer()
                    cancelConversion()
                }
                fixedChunks.append(FixedChunk(reading: fixed, text: fixed, kind: .alphabet))
            }
        }
        compositionHasVoice = true
        if let utteranceID { voiceUtteranceIDs.append(utteranceID) }
        // 声で入れた読みは打ち間違いの訂正に通さない（打鍵の誤りを直すモデルで、認識の誤りは対象外）
        cancelTypoCorrection()
        typoRejectedReading = composer.text
        composerDidChange(client: client)
        if comparesWithRecognition { showVoiceComparison(recognized: transcript.surface) }
    }

    /// 話している間の音声認識の途中結果を、未確定文字列の末尾に足して見せる。見せられたら true
    /// （文節変換中などで見せられないときは false。呼び出し側が小窓に出す）
    func showVoicePartial(_ recognized: String) -> Bool {
        guard mode == .composing, !isTranslating, let client = client() else { return false }
        let surface = VoiceRecognition.transcript(from: recognized).surface
        guard !surface.isEmpty else { return true }
        if voicePartial == nil {
            closeCommitUndo()
            cancelPrediction()
            hideTypoFeedback()
            // 左文脈は、未確定文字列を出す前に読む
            captureDocumentContextIfStarting(client: client)
        }
        voicePartial = surface
        updateMarkedText(client: client, display: currentDisplay)
        return true
    }

    /// 見せていた途中結果を消す（録音を捨てた・認識できなかった）
    func clearVoicePartial() {
        guard voicePartial != nil else { return }
        voicePartial = nil
        if mode == .composing, let client = client() {
            updateMarkedText(client: client, display: currentDisplay)
        }
    }

    /// 音声認識の表記と、iroha が変換した結果の違う箇所を小窓に出す（試作の間の確認用。同じなら「音声認識と同じ」）。
    /// 変換結果はライブ変換と同じ呼び出しで求める（ライブ変換の表示が届くのを待つ仕組みを足さないため）
    private func showVoiceComparison(recognized: String) {
        let style = Self.punctuationStyle
        // 句読点は設定のスタイルで読みに入れているので、比べる側もそろえる
        let recognized = recognized.replacingOccurrences(of: "、", with: String(style.first ?? "、"))
            .replacingOccurrences(of: "。", with: String(style.last ?? "。"))
        let reading = composer.text
        let prefix = fixedText
        let context = conversionContext + prefix
        let generation = voiceInsertGeneration
        Task { [weak self] in
            guard let self else { return }
            var converted = ""
            if !reading.isEmpty {
                converted = (try? await Self.engine.convert(
                    reading: reading, context: context, candidateCount: 1))?.first ?? reading
            }
            let summary = VoiceComparison.summary(recognized: recognized, converted: prefix + converted)
            await MainActor.run {
                guard generation == self.voiceInsertGeneration, self.mode == .composing,
                      self.composer.text == reading else { return }
                TapInputFeedback.shared.show(summary, duration: summary == "音声認識と同じ" ? 1.5 : 6)
            }
        }
    }

    // MARK: - 確定の取り消し

    private func deferCommitEffect(_ effect: @escaping () -> Void) {
        pendingCommitEffects.append(effect)
    }

    /// 確定を取り消せなくする。持っていた記録をここで書く
    /// （確定に至らなかった流れで作った記録が残っていれば、それも書く）
    private func closeCommitUndo() {
        let leftover = pendingCommitEffects
        pendingCommitEffects = []
        leftover.forEach { $0() }
        guard let undo = commitUndo else { return }
        commitUndo = nil
        undo.effects.forEach { $0() }
    }

    /// Ctrl+Backspace（修飾キーは Control だけ）
    private static func isUndoCommitKey(_ event: NSEvent) -> Bool {
        Int(event.keyCode) == kVK_Delete
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function]) == .control
    }

    /// 直前の確定を取り消し、確定する前の未確定文字列に戻す。
    /// カーソルの手前が確定した文字列のままのときだけ行う（アプリから読めない・カーソルが動いた・
    /// 続けて何か入ったときは何もしない）。戻したら true
    private func undoCommit(client: IMKTextInput) -> Bool {
        guard let undo = commitUndo, japaneseMode, !isComposing, mode == .composing else { return false }
        let selection = client.selectedRange()
        let length = undo.text.utf16.count
        guard selection.location != NSNotFound, selection.length == 0, selection.location >= length else {
            return false
        }
        let range = NSRange(location: selection.location - length, length: length)
        guard client.attributedSubstring(from: range)?.string == undo.text else { return false }
        commitUndo = nil
        client.insertText("", replacementRange: range)

        mode = undo.mode
        composer = undo.composer
        fixedChunks = undo.fixedChunks
        alphabetRun = undo.alphabetRun
        alphabetRunDelimited = undo.alphabetRunDelimited
        displayOverride = undo.displayOverride
        displayOverrideRejectedLearning = undo.displayOverrideRejectedLearning
        lastConversion = undo.lastConversion
        segments = undo.segments
        currentSegmentIndex = undo.currentSegmentIndex
        segmentBaseline = undo.segmentBaseline
        segmentEngineBaseline = undo.segmentEngineBaseline
        segmentsFromAI = undo.segmentsFromAI
        segmentsRetyped = undo.segmentsRetyped
        segmentFixedCount = undo.segmentFixedCount
        compositionHasVoice = undo.compositionHasVoice
        voiceUtteranceIDs = undo.voiceUtteranceIDs
        recentCommitted = undo.recentCommitted
        recentCommittedHasPrivateText = undo.recentCommittedHasPrivateText
        documentContext = undo.documentContext
        if mode == .segmenting {
            segmentGeneration += 1
            refreshSegmentDisplay(client: client)
        } else {
            composerDidChange(client: client)
        }
        return true
    }

    private func commitText(_ text: String, client: IMKTextInput?) {
        // 声で入れた入力の確定を記録する（ほかの記録と同じく、取り消せなくなったときに書く）
        if !voiceUtteranceIDs.isEmpty, !text.isEmpty, VoiceLogSettings.isActive {
            let entry = VoiceLogEntry.commit(utterances: voiceUtteranceIDs, committed: text)
            deferCommitEffect { VoiceLog.shared.record(entry) }
        }
        // 前の確定はもう取り消せない（間に別の確定が入った）
        let effects = pendingCommitEffects
        pendingCommitEffects = []
        closeCommitUndo()
        endAIFix()
        let undo = (isComposing || mode == .segmenting) && !text.isEmpty
            ? CommitUndo(
                text: text, mode: mode, composer: composer, fixedChunks: fixedChunks,
                alphabetRun: alphabetRun, alphabetRunDelimited: alphabetRunDelimited,
                displayOverride: displayOverride, displayOverrideRejectedLearning: displayOverrideRejectedLearning,
                lastConversion: lastConversion, segments: segments, currentSegmentIndex: currentSegmentIndex,
                segmentBaseline: segmentBaseline, segmentEngineBaseline: segmentEngineBaseline,
                segmentsFromAI: segmentsFromAI, segmentsRetyped: segmentsRetyped,
                segmentFixedCount: segmentFixedCount, compositionHasVoice: compositionHasVoice,
                voiceUtteranceIDs: voiceUtteranceIDs,
                recentCommitted: recentCommitted,
                recentCommittedHasPrivateText: recentCommittedHasPrivateText, documentContext: documentContext,
                effects: effects)
            : nil
        if undo == nil { effects.forEach { $0() } }
        cancelPrediction()
        // どの経路の確定でも進行中の英訳を無効化する（翻訳完了からの確定も含む）
        isTranslating = false
        translationGeneration += 1
        translationTask?.cancel()
        translationTask = nil
        stopTranslationSpinner()
        cancelConversion()
        composer = Self.makeComposer()  // 設定（句読点スタイル）の変更もここで反映される
        fixedChunks = []
        alphabetRun = nil
        segments = []
        segmentBaseline = nil
        segmentEngineBaseline = nil
        segmentsFromAI = false
        segmentEdit = nil
        segmentsRetyped = false
        segmentMovedByArrow = false
        compositionHasVoice = false
        voiceUtteranceIDs = []
        voicePartial = nil
        // 変換を待っている声の認識結果があっても、確定のあとには入れない
        voiceInsertGeneration += 1
        typoCorrectionTask?.cancel()
        typoCorrectionTask = nil
        typoWholeSentence = nil
        cancelTypoCorrection()
        // 候補ウィンドウを閉じる。文節変換中に文字を打って確定した場合など、
        // hidePanelを経由しない確定経路でパネルが残るのを防ぐ
        hidePanel()
        displayOverride = nil
        mode = .composing
        guard let client else {
            undo?.effects.forEach { $0() }
            return
        }
        commitUndo = undo
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
        client.setMarkedText(
            NSAttributedString(string: ""),
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
        developerOverlayMarkedLength = 0
        followPrivateModeIndicator(client: client)
        recentCommitted = String((recentCommitted + text).suffix(LeftContext.maxLength))
        if PrivateModeSettings.isEnabled { recentCommittedHasPrivateText = true }
        documentContext = nil
    }

    /// 合成が始まる瞬間（未確定文字列がまだ無い）にアプリのカーソル手前のテキストを1回だけ読む。
    /// 合成中は読み直さない（未確定文字列が混ざる・同期IPCが増える）。
    /// デバッグ表示に残っている前の入力の数字もここで消し、読めたかどうかを出し直す
    /// （新しい入力の数字と並べないため）
    private func captureDocumentContextIfStarting(client: IMKTextInput) {
        // 音声認識の途中結果を見せている間は読み直さない（最初の途中結果を出す前に読んである。
        // いま読むと、未確定文字列として見せている途中結果が文脈に混ざる）
        guard !isComposing, voicePartial == nil else { return }
        compositionHasVoice = false
        voiceUtteranceIDs = []
        // デバッグ表示が ON のときは、1 文字目の表示を待たせている処理を工程ごとに測って出す
        let clock = ContinuousClock()
        var lapStart = clock.now
        var laps: [(String, Duration)] = []
        func lap(_ name: String) {
            let now = clock.now
            laps.append((name, now - lapStart))
            lapStart = now
        }
        DeveloperOverlay.shared.hide()
        // AI変換に備えて Apple のモデルを読み込ませておく（間隔は `TranslationService.prewarm` が決める）
        Task.detached { TranslationService.prewarm() }
        if recentCommittedHasPrivateText, !PrivateModeSettings.isEnabled {
            recentCommitted = ""
            recentCommittedHasPrivateText = false
        }
        let result = DocumentContextSettings.inspect(from: client)
        documentContext = result.context
        lap("左文脈")
        if DeveloperOverlaySettings.isEnabled {
            let caret = caretRect(client: client, markedTextLength: 0)
            lap("カーソル位置")
            DeveloperOverlay.shared.reportContext(
                result, fallback: documentContext == nil ? recentCommitted : nil, near: caret)
            lap("表示")
            let imk = FocusedTextProbe.probeIMK(client)
            lap("要素の文字")
            DeveloperOverlay.shared.reportElementText(imk, laps: laps)
        }
    }

    // MARK: - 予測変換（入力履歴）

    /// 入力履歴から、いまの読みの先頭が一致する語を引いて小窓に出す（候補が無ければ閉じる）。
    /// キーの処理・読みの変化のたびに呼ぶ。読みが前回と同じなら引き直さず、Tab の選択もそのまま残す。
    /// 引くのは手元の表なので、休止もライブ変換の到着も待たない。
    /// 英字入力中・F6等の上書き中・訂正や知らせの小窓を出している間は出さない
    private func refreshPrediction() {
        guard PredictionSettings.isActive, mode == .composing, !isTranslating,
              alphabetRun == nil, displayOverride == nil, typoFeedback == nil, !noticeVisible,
              let client = client()
        else {
            cancelPrediction()
            return
        }
        let reading = composer.text
        if let prediction, prediction.reading == reading {
            showPredictionPanel(client: client)
            return
        }
        let candidates = reading.count >= PredictionSettings.minimumPrefixLength
            ? InputHistoryStore.shared.candidates(prefix: reading) : []
        guard !candidates.isEmpty else {
            cancelPrediction()
            return
        }
        prediction = (reading, candidates, nil)
        // カーソル位置を教えてくれないアプリでは出さない（Tabで選べる状態にもしない）
        if !showPredictionPanel(client: client) { prediction = nil }
    }

    /// 小窓に出している候補のキー操作。処理し終えたら true（キーを飲み込む）。
    /// - Tab / ↓: 次の候補を選ぶ（未選択なら1件目）。Shift+Tab / ↑: 前の候補
    /// - 選んでいるときの Esc・Backspace: 選ぶのをやめる（小窓は残す）
    /// - 選んでいるときのそれ以外のキー: その候補を入れてから、キーを普段どおりに処理させる（false を返す）。
    ///   続きを打てば候補の後ろに続き、Return なら候補ごと確定する
    private func handlePredictionKey(_ event: NSEvent, client: IMKTextInput) -> Bool {
        guard var prediction else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let step: Int?
        switch Int(event.keyCode) {
        case kVK_Tab where modifiers.isEmpty, kVK_DownArrow where modifiers.isEmpty:
            step = 1
        case kVK_Tab where modifiers == .shift, kVK_UpArrow where modifiers.isEmpty:
            step = -1
        default:
            step = nil
        }
        if let step {
            let count = prediction.candidates.count
            if let selected = prediction.selected {
                prediction.selected = (selected + step + count) % count
            } else {
                prediction.selected = step > 0 ? 0 : count - 1
            }
            self.prediction = prediction
            showPredictionPanel(client: client)
            return true
        }
        guard let selected = prediction.selected else { return false }
        switch Int(event.keyCode) {
        case kVK_Escape, kVK_Delete:
            prediction.selected = nil
            self.prediction = prediction
            showPredictionPanel(client: client)
            return true
        default:
            applyPrediction(prediction.candidates[selected], client: client)
            return false
        }
    }

    /// 候補を未確定文字列に入れる（確定はしない）。打っていた読みを候補の読み・表記に置き換え、
    /// 以降この部分はライブ変換にかけ直さない。Backspace・Esc で打っていた読みに戻せる
    private func applyPrediction(_ entry: InputHistoryEntry, client: IMKTextInput) {
        cancelPrediction()
        cancelTypoCorrection()
        let typed = composer.text
        fixedChunks.append(FixedChunk(
            reading: entry.reading, text: entry.text, kind: .prediction, typedReading: typed))
        composer = Self.makeComposer()
        cancelConversion()
        updateMarkedText(client: client, display: currentDisplay)
    }

    /// 小窓の候補がクリックされた: その候補を入れる
    private func predictionClicked(at index: Int) {
        guard let prediction, prediction.candidates.indices.contains(index), mode == .composing,
              let client = client() else { return }
        applyPrediction(prediction.candidates[index], client: client)
        refreshPrediction()
    }

    /// 出している候補を捨て、小窓を閉じる
    private func cancelPrediction() {
        guard prediction != nil else { return }
        prediction = nil
        CaretPanel.shared.hide()
    }

    /// 直前に入れた予測の候補を取り消し、候補を入れる前に打っていた読みに戻す
    private func undoLastPrediction(client: IMKTextInput) {
        guard let last = fixedChunks.last, last.kind == .prediction else { return }
        fixedChunks.removeLast()
        composer.prependText(last.typedReading ?? last.reading)
        composerDidChange(client: client)
    }

    /// 候補を、いま打っている読みの始まり（固定部分の直後）の下に出す。打ち進めても窓が横に動かない。
    /// カーソル位置を教えてくれないアプリでは出さず、false を返す
    @discardableResult
    private func showPredictionPanel(client: IMKTextInput) -> Bool {
        // 句読点スタイルの知らせを出している間は同じ小窓を奪わない（数えるほどの時間しか出ていない）
        guard prediction != nil, !noticeVisible,
              let rect = caretRect(client: client, markedTextLength: fixedText.utf16.count), let prediction else { return false }
        CaretPanel.shared.showCandidates(
            prediction.candidates.map(\.text), selected: prediction.selected, near: rect
        ) { [weak self] index in
            self?.predictionClicked(at: index)
        }
        return true
    }

    /// 確定する内容を入力履歴に記録する（予測変換がONのときだけ）。
    /// ローマ字で打った部分だけを対象にし、Shift+英字の部分・AI変換の結果・変換ルールなど学習しない候補を
    /// 選んだ文節は残さない。読みと表記の組から残す単位を切り出すのは `InputHistoryUnits`
    /// （読みにひらがな以外が混ざる・表記に英数字が混ざるものはそこで落ちる）
    /// - Parameter composerText: 入力中の読み（flush 済みの `composer.text`）を確定する表記。文節変換中は使わない
    private func recordInputHistory(composerText: String?) {
        guard PredictionSettings.isActive, !compositionHasVoice else { return }
        var pieces: [(reading: String, text: String)] = []
        if mode == .segmenting {
            guard !segmentsFromAI else { return }
            pieces = segments.filter { !$0.unlearnableCandidates.contains($0.result) }.map { ($0.reading, $0.result) }
        } else {
            pieces = fixedChunks.filter { $0.kind != .alphabet }.map { ($0.reading, $0.text) }
            if let composerText, !composer.text.isEmpty {
                pieces.append((composer.text, composerText))
            }
        }
        guard !pieces.isEmpty else { return }
        deferCommitEffect {
            for piece in pieces {
                InputHistoryStore.shared.record(reading: piece.reading, text: piece.text)
            }
        }
    }

    /// カーソル（未確定文字列の末尾）の位置を表す幅0の矩形（スクリーン座標、高さは行の高さ）。
    ///
    /// `attributes(forCharacterIndex:lineHeightRectangle:)` は「その位置にある文字」の矩形を返し、
    /// 末尾（文字数と同じインデックス）を渡すと先頭に丸めるアプリが多い。そこで末尾の文字（length-1）の
    /// 矩形を取り、その右端をカーソルの位置とする。未確定文字列が無い（確定後）ときと、
    /// 末尾の文字の矩形が取れないときは先頭（=挿入位置）の矩形の左端。ゼロ矩形しか返さないアプリではnil。
    ///
    /// アプリの返事を待つ間に、次のキーが先に処理されることがある。窓を出すときは、出す理由がまだあるかを
    /// 返事のあとに確かめる（そのキーが閉じた窓を出し直すと、閉じる人がいなくなって残り続ける）
    private func caretRect(client: IMKTextInput, markedTextLength: Int) -> NSRect? {
        if markedTextLength > 0 {
            var rect = NSRect.zero
            _ = client.attributes(forCharacterIndex: markedTextLength - 1, lineHeightRectangle: &rect)
            if rect.height > 0 || rect.origin != .zero {
                return NSRect(x: rect.maxX, y: rect.minY, width: 0, height: rect.height)
            }
        }
        var rect = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
        guard rect.height > 0 || rect.origin != .zero else { return nil }
        return NSRect(x: rect.minX, y: rect.minY, width: 0, height: rect.height)
    }

    // MARK: - デバッグ表示（推論時間）

    /// かな漢字変換の要求 1 回を測り、デバッグ表示に出す（設定 > 情報 > 開発者向け。OFF なら測らない）。
    ///
    /// 「全体」は要求してから結果が返るまで。「NN」はそのうち `ZenzEngine` が計算していた時間の合計で、
    /// 差は辞書ラティス・学習・ユーザ辞書などの処理と、先に走っている推論（actor）の待ち時間になる。
    /// 次の入力でタスクが取り消された要求は時間を出さず、次に出す行に取り消しの数として添える
    private static func measureConversion<T>(
        _ kind: DeveloperOverlay.ConversionKind, reading: String, controller: IrohaInputController?,
        _ operation: () async throws -> T
    ) async throws -> T {
        guard DeveloperOverlaySettings.isEnabled else { return try await operation() }
        let timer = InferenceTimer()
        let start = ContinuousClock.now
        let result: T
        do {
            result = try await InferenceTimer.$current.withValue(timer) { try await operation() }
        } catch {
            if Task.isCancelled || error is CancellationError {
                await MainActor.run { DeveloperOverlay.shared.noteCancelledConversion() }
            }
            throw error
        }
        let total = start.duration(to: .now)
        let cancelled = Task.isCancelled
        let snapshot = timer.snapshot
        await MainActor.run {
            if cancelled {
                DeveloperOverlay.shared.noteCancelledConversion()
            } else {
                DeveloperOverlay.shared.reportConversion(
                    kind, total: total, timer: snapshot, readingLength: reading.count,
                    near: controller?.developerOverlayCaretRect())
            }
        }
        return result
    }

    /// 打ち間違いの訂正 1 回を測り、デバッグ表示に出す（OFF なら測らない）。
    /// 訂正は途中で止められない計算なので、取り消しは数えない
    private static func measureTypoCorrection(
        _ trigger: DeveloperOverlay.TypoTrigger, reading: String, controller: IrohaInputController?,
        operation: () async throws -> TypoCorrection?
    ) async throws -> TypoCorrection? {
        guard DeveloperOverlaySettings.isEnabled else { return try await operation() }
        let timer = InferenceTimer()
        let start = ContinuousClock.now
        let correction = try await InferenceTimer.$current.withValue(timer) { try await operation() }
        let total = start.duration(to: .now)
        let snapshot = timer.snapshot
        let outcome: DeveloperOverlay.TypoOutcome
        if let correction {
            // 入力の休止で走らせたときは、末尾に足しただけの訂正を呼び出し側で捨てる
            outcome = trigger == .idle && correction.isTrailingInsertionOnly ? .trailingInsertion : .corrected
        } else {
            outcome = .none
        }
        // 確定などで取り消された訂正は出さない（Enter で閉じたデバッグ表示が後から開き直さないように）
        guard !Task.isCancelled else { return correction }
        await MainActor.run {
            DeveloperOverlay.shared.reportTypo(
                trigger, total: total, timer: snapshot, readingLength: reading.count, outcome: outcome,
                near: controller?.developerOverlayCaretRect())
        }
        return correction
    }

    /// 未確定文字列の末尾（なければカーソル位置）
    private func developerOverlayCaretRect() -> NSRect? {
        guard let client = client() else { return nil }
        return caretRect(client: client, markedTextLength: developerOverlayMarkedLength)
    }

    private func followDeveloperOverlay(client: IMKTextInput) {
        // 窓が出ていなければカーソル位置を問い合わせない（毎打鍵でアプリに聞くことになる）
        guard DeveloperOverlay.shared.isVisible else { return }
        // 出ている間に設定で OFF にされたら閉じる
        guard DeveloperOverlaySettings.isEnabled else {
            DeveloperOverlay.shared.hide()
            return
        }
        DeveloperOverlay.shared.follow(caretRect(client: client, markedTextLength: developerOverlayMarkedLength))
    }

    // MARK: - プライベートモードの鍵のマーク

    /// 鍵のマークをカーソルの右横に置き直す。モードが OFF・設定で出さない・カーソル位置が分からないときは閉じる。
    /// モードの間だけアプリにカーソル位置を聞く（OFF なら問い合わせない）
    private func followPrivateModeIndicator(client: IMKTextInput) {
        guard PrivateModeSettings.isEnabled, PrivateModeSettings.showsCaretIndicator,
              let rect = privateModeIndicatorAnchor(client: client)
        else {
            PrivateModeIndicator.shared.hide()
            return
        }
        PrivateModeIndicator.shared.show(near: rect)
    }

    /// 鍵のマークを置くカーソルの位置（未確定文字列があればその末尾）。
    ///
    /// 縦の位置と行の高さは `caretRect`（候補ウィンドウや小窓と同じ問い合わせ）から取る。横の位置だけは
    /// `firstRect(forCharacterRange:)` に文書上の位置を渡して取り直す。`caretRect` は「末尾の文字の矩形の右端」を
    /// 使うが、テキストエディットでは文字の左端の幅0の矩形が返り、1文字手前になる（行の下に出す窓では
    /// 目立たないが、行の右横に置く鍵のマークは最後の文字に重なった）。逆に `firstRect` は縦が1行ぶん上にずれた
    /// （2026-10-16 テキストエディットで実測。横 507 → 518、縦 1414 → 1428、行の高さ 14）。
    /// `firstRect` が返らない・別の行（折り返し）を指すときは `caretRect` のままにする
    private func privateModeIndicatorAnchor(client: IMKTextInput) -> NSRect? {
        guard let base = caretRect(client: client, markedTextLength: developerOverlayMarkedLength) else { return nil }
        let marked = client.markedRange()
        let location: Int
        if marked.location != NSNotFound, marked.length > 0 {
            location = marked.location + marked.length
        } else {
            let selection = client.selectedRange()
            guard selection.location != NSNotFound else { return base }
            location = selection.location
        }
        var actual = NSRange(location: NSNotFound, length: 0)
        let rect = client.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: &actual)
        guard rect.height > 0, rect.origin != .zero,
              abs(rect.minY - base.minY) <= base.height + 1 else { return base }
        return NSRect(x: rect.minX, y: base.minY, width: 0, height: base.height)
    }

    /// キーをアプリが処理し終えたころに鍵のマークを置き直す（続けて打っている間は最後の1回だけ）
    private func schedulePrivateModeIndicatorFollow() {
        privateModeIndicatorTask?.cancel()
        guard PrivateModeSettings.isEnabled, PrivateModeSettings.showsCaretIndicator else {
            PrivateModeIndicator.shared.hide()
            return
        }
        privateModeIndicatorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.privateModeIndicatorDelay)
            guard !Task.isCancelled, let self, let client = self.client() else { return }
            self.followPrivateModeIndicator(client: client)
        }
    }
}

// キーコード定数（Carbon/HIToolboxの値）
private let kVK_Return = 0x24
private let kVK_Tab = 0x30
private let kVK_Space = 0x31
private let kVK_Delete = 0x33
private let kVK_Escape = 0x35
private let kVK_ANSI_KeypadEnter = 0x4C
private let kVK_F6 = 0x61
private let kVK_F7 = 0x62
private let kVK_F8 = 0x64
private let kVK_F9 = 0x65
private let kVK_F10 = 0x6D
private let kVK_JIS_Eisu = 0x66
private let kVK_JIS_Kana = 0x68
private let kVK_JIS_Yen = 0x5D
private let kVK_LeftArrow = 0x7B
private let kVK_RightArrow = 0x7C
private let kVK_DownArrow = 0x7D
private let kVK_UpArrow = 0x7E
