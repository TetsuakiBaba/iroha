import ApplicationServices
import SwiftUI
import IrohaCore
import IrohaVoice
import IrohaDocuments
import IrohaMLX

/// 設定ウィンドウのタブ
enum SettingsTab: Hashable {
    case input       // 入力・変換のふるまい
    case dictionary  // ユーザ辞書・変換ルール・変換の学習・変換記録
    case selection   // 他アプリの選択テキストのAI編集 + 選択した文字数の表示
    case model       // かな漢字変換に使うモデルとAIサービス
    case about       // アップデートとバージョン情報
}

/// 設定ウィンドウの一時的な表示状態（メニューから直接ユーザ辞書を開く等）。
/// ウィンドウの生成タイミングに依存しないよう、プロセスで1つを共有する
@MainActor
final class SettingsUIState: ObservableObject {
    static let shared = SettingsUIState()
    @Published var selectedTab: SettingsTab = .input
    @Published var showingUserDictionary = false
    @Published var showingRewriteRules = false
    @Published var showingConversionLog = false
    @Published var showingLearning = false
    @Published var showingDocumentNotation = false
    @Published var showingInputHistory = false

    /// メニューの「ユーザ辞書...」から呼ぶ: 辞書・学習タブを開いて編集シートを出す
    func openUserDictionary() {
        selectedTab = .dictionary
        showingUserDictionary = true
    }

    /// メニューの「変換ルール...」から呼ぶ: 辞書・学習タブを開いてルール編集シートを出す
    func openRewriteRules() {
        selectedTab = .dictionary
        showingRewriteRules = true
    }
}

/// irohaの設定ウィンドウ。値はUserDefaults（irohaのドメイン）に保存され、
/// コントローラ側が都度読み出す。
struct SettingsView: View {
    @ObservedObject private var uiState = SettingsUIState.shared

    var body: some View {
        TabView(selection: $uiState.selectedTab) {
            InputSettingsTab()
                .tabItem { Label("入力", systemImage: "keyboard") }
                .tag(SettingsTab.input)
            DictionarySettingsTab()
                .tabItem { Label("辞書・学習", systemImage: "character.book.closed") }
                .tag(SettingsTab.dictionary)
            SelectionSettingsTab()
                .tabItem { Label("選択テキスト", systemImage: "cursorarrow.rays") }
                .tag(SettingsTab.selection)
            ModelSettingsTab()
                .tabItem { Label("モデル", systemImage: "cube") }
                .tag(SettingsTab.model)
            AboutSettingsTab()
                .tabItem { Label("情報", systemImage: "info.circle") }
                .tag(SettingsTab.about)
        }
        // タブごとに高さが変わらないよう固定サイズにする（収まらない分はフォーム内でスクロール）。
        // macOS 26ではタブがタイトルバーに入るため、全項目が折り畳まれない幅が要る
        .frame(minWidth: 660, idealWidth: 660, minHeight: 690, idealHeight: 690)
        .sheet(isPresented: $uiState.showingUserDictionary) { UserDictionaryView() }
        .sheet(isPresented: $uiState.showingRewriteRules) { UserRewriteRulesView() }
        .sheet(isPresented: $uiState.showingConversionLog) { ConversionLogView() }
        .sheet(isPresented: $uiState.showingLearning) { LearningView() }
        .sheet(isPresented: $uiState.showingDocumentNotation) { DocumentNotationView() }
        .sheet(isPresented: $uiState.showingInputHistory) { InputHistoryView() }
    }
}

// MARK: - 入力

private struct InputSettingsTab: View {
    @AppStorage("liveConversion") private var liveConversion = true
    @AppStorage(DocumentContextSettings.enabledKey) private var documentContext = true
    @AppStorage(DeveloperModeSettings.enabledKey) private var developerMode = false
    @AppStorage("candidateCount") private var candidateCount = 8
    @AppStorage("punctuationStyle") private var punctuationStyle = "、。"
    @AppStorage(KeyInputSettings.yenKeyCharacterKey) private var yenKeyCharacter = KeyInputSettings.yen
    @AppStorage(KeyInputSettings.alwaysHalfWidthSpaceKey) private var alwaysHalfWidthSpace = true
    @AppStorage(KeyInputSettings.kanaTypeKeyStyleKey) private var kanaTypeKeyStyle = KanaTypeKeyStyle.defaultStyle.rawValue
    @AppStorage(SecureInputNoticeSettings.enabledKey) private var secureInputNotice = true
    @AppStorage(PredictionSettings.predictiveEnabledKey) private var predictiveConversion = false
    @AppStorage(PrivateModeSettings.enabledKey) private var privateMode = false
    @AppStorage(AccelerometerSettings.enabledKey) private var accelerometer = false
    @AppStorage(TypoNormalizerSettings.enabledKey) private var typoNormalizer = false
    @ObservedObject private var typoDownloader = TypoNormalizerDownloader.shared
    @ObservedObject private var virtualMic = IrohaVirtualMic.shared
    @AppStorage(TypoNormalizerSettings.thresholdKey)
    private var typoThreshold = TypoNormalizer.defaultThreshold
    @AppStorage(TypoNormalizerSettings.delayMillisecondsKey)
    private var typoDelayMs = TypoNormalizerSettings.defaultDelayMilliseconds
    @AppStorage(TypoNormalizerSettings.minimumLengthKey)
    private var typoMinLength = TypoNormalizerSettings.defaultMinimumLength

    var body: some View {
        Form {
            Section("変換") {
                Toggle("ライブ変換", isOn: $liveConversion)
                Stepper(value: $candidateCount, in: 3...16) {
                    HStack {
                        HelpLabel(
                            title: "候補ウィンドウでモデルが並べる候補数",
                            help: "この数の下に、読みが一致する辞書の残りの候補（単漢字・異体字・人名など）が続きます。")
                        Spacer()
                        Text("\(candidateCount)").foregroundStyle(.secondary)
                    }
                }
                if developerMode {
                    HelpToggle(
                        title: "アプリの文章を文脈に使う", isOn: $documentContext,
                        help: "入力を始めた位置の手前にある文章（最大40文字）をアプリから読み取り、変換の文脈にします。"
                            + "文章の途中に書き足すときや、別のアプリに移った直後でも前後に合った変換になります。"
                            + "文章を返さないアプリでは、irohaで直前に確定した文字列を文脈にします。",
                        developer: true)
                }
            }

            Section("打ち間違いの訂正") {
                HelpToggle(
                    title: "打ち間違いを自動で直す", isOn: $typoNormalizer,
                    help: "入力の手が止まったとき、読みの打ち間違い（隣のキー・抜け・重複・入れ替え・"
                        + "「っ」の過不足）を直してから変換します。直したときは何をどう直したかを"
                        + "カーソルの下に表示し、そのままBackspaceを押すと打ったとおりの読みに戻せます。"
                        + "休止を待たずにスペースを押したときは、"
                        + "読みは変えずに候補ウィンドウに訂正を足します。"
                        + "訂正に使うモデルはアプリに含まれていないので、ONにしたときに1回だけダウンロードします。")
                .onChange(of: typoNormalizer) { _, enabled in
                    // 訂正モデルはアプリに同梱していない。ONにした時点で取りにいく（OFFのまま勝手に通信しない）
                    if enabled {
                        if typoDownloader.installed == nil { typoDownloader.install() }
                    } else if typoDownloader.isBusy {
                        typoDownloader.cancel()
                    }
                }
                // モデルの欄（版・削除・入れ替え）と訂正の細かな調整は開発者モードだけで出す。
                // 一般ユーザの画面では、取得中と失敗のときだけ状態を出す
                if developerMode {
                    TypoNormalizerModelRow()
                } else {
                    TypoNormalizerStatusRow(isEnabled: typoNormalizer)
                }
                if developerMode {
                    TypoDelayRow(milliseconds: $typoDelayMs, isDisabled: !typoNormalizer)
                    LabeledContent {
                        HStack {
                            Text("\(typoMinLength)文字").foregroundStyle(.secondary).monospacedDigit()
                            Stepper("訂正する読みの最低文字数", value: $typoMinLength,
                                    in: TypoNormalizerSettings.minimumLengthRange)
                                .labelsHidden()
                                .disabled(!typoNormalizer)
                        }
                    } label: {
                        HelpLabel(
                            title: "訂正する読みの最低文字数",
                            help: "読みがこの文字数に満たないときは直しません。短い読みは正しく打っていても"
                                + "別の語の打ち間違いに見えやすいためです（例:「さど」が「さいど」に直る）。",
                            isDisabled: !typoNormalizer, developer: true)
                    }
                    TypoThresholdRow(threshold: $typoThreshold, isDisabled: !typoNormalizer)
                }
            }

            Section("予測変換") {
                HelpToggle(
                    title: "入力履歴から予測する", isOn: $predictiveConversion,
                    help: "入力中、読みの先頭が一致する語を、これまでに確定した語（入力履歴）から"
                        + "最大3件カーソルの下に表示します。読みを2文字打つと出ます。"
                        + "Tabで選び（押すたびに次の候補、Shift+Tabで前の候補）、選んだまま続きを打つと"
                        + "その候補が入ります。Returnで入れて確定、Escで選ぶのをやめます。クリックでも入ります。"
                        + "入れた部分はBackspaceで打った読みに戻せます。"
                        + "入力履歴はこの設定がONの間だけ、ローマ字で入力して確定した語を記録します"
                        + "（Shift+英字で入れた英字やF9・F10で英数にした部分は記録しません）。"
                        + "記録はデータフォルダの input-history/ にMacごとのファイルとして残り、"
                        + "同じデータフォルダを使うMacの間で合算されます。")
                if privateMode, predictiveConversion {
                    PrivateModePausedNote(text: "プライベートモードの間は、予測も入力履歴の記録も止めています")
                }
                InputHistoryRow(isEnabled: predictiveConversion && !privateMode)
            }

            Section("句読点・記号・スペース") {
                Picker(selection: $punctuationStyle) {
                    Text("、。").tag("、。")
                    Text("，．").tag("，．")
                } label: {
                    HelpLabel(
                        title: "句読点スタイル",
                        help: "変更は次の入力から反映されます。入力中は ⌃.（control + ピリオド）でも切り替えられます。")
                }
                .pickerStyle(.segmented)
                Picker(selection: $yenKeyCharacter) {
                    Text("¥（円記号）").tag(KeyInputSettings.yen)
                    Text("\\（バックスラッシュ）").tag(KeyInputSettings.backslash)
                } label: {
                    HelpLabel(
                        title: "¥キーで入力する文字",
                        help: "JISキーボードの ¥ キーで入る文字です。Option+¥ ではもう一方が入ります。"
                            + "ひらがな・英数のどちらのモードでも効きます。入力中に押すと、入力中の文字を確定してから入ります。"
                            + "USキーボードの \\ キーには関係しません。")
                }
                .pickerStyle(.segmented)
                HelpToggle(
                    title: "スペースを常に半角にする", isOn: $alwaysHalfWidthSpace,
                    help: "ONでは、ひらがなモードで入力していないときのスペースも半角になります。"
                        + "OFFにすると全角スペースが入り、Shift+スペースで半角が入ります。"
                        + "入力中のスペースは変換に使うので、この設定には関係しません。英数モードでは常に半角です。")
                Picker(selection: $kanaTypeKeyStyle) {
                    Text("Windows（Ctrl+U・I・O・P・T）").tag(KanaTypeKeyStyle.windows.rawValue)
                    Text("macOS 標準（Ctrl+J・K・;・L・:）").tag(KanaTypeKeyStyle.kotoeri.rawValue)
                    Text("ATOK（Ctrl+U・I・O・P・@）").tag(KanaTypeKeyStyle.atok.rawValue)
                } label: {
                    HelpLabel(
                        title: "文字の種類を変えるキー",
                        help: "入力中（Spaceを押す前）に、入力中の文字をひらがな・カタカナ・半角カタカナ・全角英数・半角英数に変える"
                            + "Controlのキーの組み合わせを、ほかの日本語入力に合わせて選びます。"
                            + "Windows（Microsoft IME）: Ctrl+U ひらがな・Ctrl+I カタカナ・Ctrl+O 半角カタカナ・Ctrl+P 全角英数・Ctrl+T 半角英数。"
                            + "macOS 標準（日本語入力・ことえり）: Ctrl+J ひらがな・Ctrl+K カタカナ・Ctrl+; 半角カタカナ・Ctrl+L 全角英数・"
                            + "Ctrl+: 半角英数（英語配列のキーボードでは Ctrl+'）。"
                            + "ATOK: Windows と同じで、半角英数だけ Ctrl+@。"
                            + "F6〜F10（ひらがな・カタカナ・半角カタカナ・全角英数・半角英数）はどれを選んでも使えます。"
                            + "選んだ組み合わせにないControlのキーを入力中に押すと、入力中の文字を確定してから、キーをアプリに渡します。")
                }
            }

            Section("入力メニュー") {
                HelpToggle(
                    title: "irohaを選べないときに知らせる", isOn: $secureInputNotice,
                    help: "パスワードの入力中、アプリはキー入力を他から読めないようにする保護（Secure Input）を有効にします。"
                        + "その間、入力メニューでirohaが灰色になり選べません。アプリによってはパスワードの画面を離れても"
                        + "保護を解除しないことがあり、そのアプリを終了するまで続きます。"
                        + "ONにすると、保護を有効にしたままのアプリが前面にないとき、そのアプリの名前と戻し方を"
                        + "マウスポインタの近くに表示します（同じアプリについては、保護が解除されるまで1回だけ）。"
                        + "パスワード欄に入力している間は表示しません。")
            }

            // 「こえ」モードは一般ユーザ向け（2026-11-11 に開発者モードから出した。既定 OFF のまま）
            VoiceInputSection()

            if developerMode {
                IrohaDeviceSection()
                DelimitedAlphabetSection()
            } else if virtualMic.installation != .none {
                InstalledVirtualMicSection()
            }

            // 加速度センサを利用するとき（設定 > 情報 > 開発者向け）だけ出す
            if developerMode && accelerometer && KeystrokeAccelerometer.isSensorPresent {
                TapInputSection()
            }

            // 未確定文字列をAIに渡して確定する（使うAIサービスは「モデル」タブで選ぶ）
            Section {
                AICommitPresetEditor(index: 0)
                AICommitPresetEditor(index: 1)
                AICommitPresetEditor(index: 2)
            } header: {
                HelpSectionHeader(
                    title: "AI変換",
                    help: "修飾キー+Returnで、入力中の未確定文字列をAIに渡します。"
                        + "結果が日本語なら文節に区切った未確定文字列で返し、もう一度Returnで確定します。"
                        + "英訳など日本語を含まない結果はそのまま確定します。"
                        + "ショートカットは「Option+Return」「Shift+Cmd+J」のように修飾キー（Cmd・Ctrl・Option・Shift）と"
                        + "キーを + でつないで書きます。入力中（未確定文字列があるとき）だけ効きます。"
                        + "⌃Returnは、テキストエディットなど多くのアプリでmacOSが右クリックメニューに使うため効きません。"
                        + "使うAIサービスは「モデル」タブで選びます。")
            }

            if developerMode {
                AIFixSection()
            }
        }
        .formStyle(.grouped)
        .onAppear { virtualMic.refreshInstallation() }
    }
}

/// 誤変換の疑いがあるときに「AIで直す」を出す（`AIFixSettings`。開発者モードの項目）
private struct AIFixSection: View {
    @AppStorage(AIFixSettings.enabledKey) private var enabled = false
    @AppStorage(AIFixSettings.thresholdKey) private var threshold = Double(AIFixRule.defaultThreshold)
    @AppStorage(AIFixSettings.shortcutKey) private var hotkey = AIFixSettings.defaultShortcut
    @AppStorage(PrivateModeSettings.enabledKey) private var privateMode = false

    var body: some View {
        Section {
            HelpToggle(
                title: "誤変換の疑いがあるとき「AIで直す」を出す", isOn: $enabled,
                help: "ライブ変換の結果に誤変換の疑いがあると、入力が止まったときに未確定文字列の右上に「AIで直す」を出します。"
                    + "クリックするかショートカットを押すと、前の文脈・読み・変換結果をAI変換と同じAIサービス（「モデル」タブで選ぶ）に送り、"
                    + "返ってきた案に未確定文字列を差し替えます。直後にBackspaceを押すと元の変換に戻ります。"
                    + "AIに送るのは押したときだけです。AIの案で確定した文は、学習にも変換記録にも残しません。"
                    + "疑いの判定には、モデルが変換したときの同音異義語どうしの確率の差を使います。"
                    + "学習やユーザ辞書で差し替わった変換、固定した部分や英字を含む入力、80文字を超える読みでは出しません。"
                    + "プライベートモードの間は働きません。"
                    + "測定（iroha-bench-v1、閾値2.0、AIに直させた場合）では、正解率がClaude Opus 5.5で69.1%→74.3%、"
                    + "Claude Sonnet 5.5で70.7%になり、Claude Haiku 5.5では差が確かめられず、"
                    + "Apple Intelligenceは正しい変換を多く書き換えました。")
            if privateMode && enabled {
                PrivateModePausedNote(text: "プライベートモードの間は止めています")
            }
            HStack {
                HelpLabel(
                    title: "閾値",
                    help: "同音異義語どうしの確率の差（自然対数）の最小値がこの値より小さい変換を疑います。"
                        + "大きくするほど多くの変換に「AIで直す」が出ます。測定では、0.5で文の15〜18%、"
                        + "1.0で28〜30%、2.0で50〜54%に出ました。")
                Slider(value: $threshold, in: 0.25...3, step: 0.25)
                    .disabled(!enabled)
                Text(String(format: "%.2f", threshold))
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
            HStack {
                HelpLabel(
                    title: "ショートカット",
                    help: "「AIで直す」が出ていなくても、入力中ならいつでも今の変換をAIに送ります。「Ctrl+Option+A」のように、修飾キー（Cmd・Ctrl・Option・Shift）と"
                        + "キーを + でつないで書きます。Cmd・Ctrl・Optionのどれかを含めてください。"
                        + "空にすると、窓のクリックだけになります。")
                TextField("", text: $hotkey, prompt: Text("例: \(AIFixSettings.defaultShortcut)"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .disabled(!enabled)
                Group {
                    let shortcut = AICommitShortcut(rawValue: hotkey)
                    if shortcut.isEmpty {
                        Text("クリックだけ").font(.caption).foregroundStyle(.secondary)
                    } else if !shortcut.isValid {
                        Text("認識できない形式です").font(.caption).foregroundStyle(.red)
                    } else if !PrivateModeSettings.isUsable(shortcut) {
                        Text("Cmd・Ctrl・Optionのどれかを含めてください").font(.caption).foregroundStyle(.red)
                    } else {
                        Image(systemName: "checkmark.circle").foregroundStyle(.green)
                    }
                }
                Spacer()
            }
        } header: {
            HelpSectionHeader(title: "AIで直す", developer: true)
        }
    }
}

/// 区切り記号で囲んで英字を入力する（開発者モードの項目）。開始・終わりの記号は1文字の記号から選べる
/// タップ入力（`TapInput`）。⌘ を押しながら本体をダブルタップしたときに送るキーショートカットを決める
private struct TapInputSection: View {
    @AppStorage(TapInputSettings.enabledKey) private var enabled = false
    @AppStorage(TapInputSettings.doubleTapShortcutKey) private var shortcut = ""
    @State private var accessibilityGranted = AXIsProcessTrusted()
    @State private var lastDetection = TapInput.lastDetection

    var body: some View {
        Section {
            HelpToggle(
                title: "タップ入力を使う", isOn: $enabled,
                help: "ONの間、⌘を押してから離すまでに本体を叩いた回数を、加速度センサの揺れから数えます。"
                    + "⌘を押している間にほかのキー・クリック・修飾キーを使ったときは数えません。"
                    + "この設定は他のMacと同期しません。")
            HStack {
                HelpLabel(
                    title: "⌘ + ダブルタップ",
                    help: "⌘を押したまま本体を2回叩いて⌘を離すと、ここに書いたキーを押したのと同じ入力を、"
                        + "前面のアプリに送ります。irohaのショートカット（AI変換など）も、ほかのアプリのショートカットも呼び出せます。"
                        + "「Option+Return」のように、修飾キー（Cmd・Ctrl・Option・Shift）とキーを + でつないで書きます。"
                        + "空にすると何も送りません。",
                    isDisabled: !enabled)
                TextField("", text: $shortcut, prompt: Text("例: Option+Return"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .disabled(!enabled)
                Group {
                    if shortcut.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("なし").font(.caption).foregroundStyle(.secondary)
                    } else if !GlobalShortcut.isValid(shortcut) {
                        Text("認識できない形式です").font(.caption).foregroundStyle(.red)
                    } else {
                        Image(systemName: "checkmark.circle").foregroundStyle(.green)
                    }
                }
                Spacer()
            }
            if enabled && !accessibilityGranted {
                HStack {
                    Label("キーを送るにはアクセシビリティの許可が要ります", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("システム設定を開く") {
                        if let url = URL(
                            string: "x-apple.systempreferences:"
                                + "com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("再確認") { accessibilityGranted = AXIsProcessTrusted() }
                }
            }
            if enabled {
                LabeledContent("直近の検出") {
                    Text(lastDetection.map(describe) ?? "まだありません")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            HelpSectionHeader(
                title: "タップ入力",
                help: "試験的な機能です。⌘を押したまま本体（パームレストなど）を指で叩くと、叩いた回数に応じたキーを送ります。"
                    + "今はダブルタップ（2回）だけです。叩いた回数は加速度センサの揺れから数えるので、"
                    + "強さや場所によっては数え違えることがあります。本体を置いた机を叩いても数えることがあります。"
                    + "ふたを閉じて外付けのキーボードだけで使っているときは使えません。", developer: true)
        }
        .onAppear { accessibilityGranted = AXIsProcessTrusted() }
        .onReceive(NotificationCenter.default.publisher(for: TapInput.detectedNotification)) { _ in
            lastDetection = TapInput.lastDetection
        }
    }

    private func describe(_ detection: TapInput.Detection) -> String {
        "\(detection.message)（\(detection.date.formatted(date: .omitted, time: .standard))）"
    }
}

/// いろはの専用デバイス（`IrohaDevice`。試作の iroha mic・iroha key。開発者モードの節。2026-12-18）
private struct IrohaDeviceSection: View {
    @AppStorage(IrohaDeviceSettings.enabledKey) private var enabled = false
    @AppStorage(VoiceInputSettings.enabledKey) private var voiceEnabled = false
    @ObservedObject private var device = IrohaDevice.shared
    @AppStorage(IrohaVirtualMicSettings.enabledKey) private var virtualMicEnabled = false
    @ObservedObject private var virtualMic = IrohaVirtualMic.shared
    /// 使うのをやめたときに、仮想マイクも取り除くかを尋ねる
    @State private var askingRemoval = false

    var body: some View {
        Section {
            HelpToggle(
                title: "専用デバイスを使う", isOn: $enabled,
                help: "試作中のirohaの専用デバイス（マイクとボタンの iroha mic、キーボードの iroha key）を使うための設定です。"
                    + "ほかのマイクやキーボードでは何も変わりません。ONにすると、ペアリング済みの専用デバイスにBluetoothでつなぎ、"
                    + "つながった機器の種類を表示します。iroha mic と iroha key は同時には使えません（先につながった1台を使います）。"
                    + "専用デバイスの声のキーを押しながら話すと、専用デバイスのマイクの音声が届き、「こえ」モードと同じように"
                    + "認識結果が入力中の文字に入ります（「こえ」モードがONのときだけ。このMacのマイクは使いません）。"
                    + "irohaで入力しているときだけ使えます（それ以外のときに押しても、届いた音声を使わずに捨てます）。"
                    + "つながっている間、F13キーは声のキーとして扱い、入力には使いません。"
                    + "iroha mic のEnterキーを押したまま本体を動かすとスクロールします。滑らかに動かすにはアクセシビリティの許可が要ります"
                    + "（無ければ、マウスのホイールのように1目盛りずつ動きます）。"
                    + "Bluetoothの許可が要ります。音声は保存せず、irohaが外部に送ることもありません。この設定は他のMacと同期しません。")
                .onChange(of: enabled) { _, on in
                    // ここでだけ Bluetooth の許可を求める（入力の途中でダイアログを出さない）
                    if on { IrohaDevice.shared.requestAccess() } else { IrohaDevice.shared.sync() }
                    if !on, virtualMicEnabled { askRemoval() }
                }
                .onChange(of: virtualMicEnabled) { _, on in
                    if !on { askRemoval() }
                }
                .alert("仮想マイクも取り除きますか？", isPresented: $askingRemoval) {
                    Button("取り除く", role: .destructive) { virtualMic.remove() }
                    Button("残す", role: .cancel) {}
                } message: {
                    Text(VirtualMicRow.removalNote
                        + "\n\n残すと、声の流れないマイクとして一覧に出続けます。あとからこの画面で取り除けます。")
                }
            if enabled {
                LabeledContent("接続") {
                    switch device.state {
                    case .connected(let kind):
                        Label(
                            kind.map { "\($0.name) につながっています" } ?? "つながっています（種類が分からない古いファームウェア）",
                            systemImage: "checkmark.circle"
                        ).foregroundStyle(.secondary)
                    case .searching:
                        Text("見つかりません（つながるのを待っています）").foregroundStyle(.secondary)
                    case .bluetoothOff:
                        Text("Bluetoothが使えません").foregroundStyle(.orange)
                    case .notAuthorized, .off:
                        HStack {
                            Text("Bluetoothが許可されていません").foregroundStyle(.orange)
                            Button("許可を求める") { IrohaDevice.shared.requestAccess() }
                            Button("システム設定を開く") {
                                if let url = URL(
                                    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                    }
                }
                if !voiceEnabled {
                    Label("声の入力には、上の「こえ」モードをONにしてください", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HelpToggle(
                    title: "ほかのアプリのマイクとしても使う", isOn: $virtualMicEnabled,
                    help: "専用デバイスの声を、Zoomや文字起こしのアプリなど、iroha以外のアプリでも使えるようにします。"
                        + "仮想マイク（ソフトウェアで作ったマイク）をこのMacに入れると、アプリのマイクの一覧に「iroha mic」が出るので、"
                        + "それを選んでください。声が流れるのは専用デバイスの声のキーを押している間だけで、離している間は無音です。"
                        + "どれかのアプリが「iroha mic」で録音している間は、声はそのアプリだけに流れ、「こえ」モードでの入力には使いません。"
                        + "音声は保存せず、irohaが外部に送ることもありません（受け取ったアプリの扱いは、そのアプリによります）。"
                        + "入れる・取り除くときはMacの管理者のパスワードが要り、鳴っている音や通話の音が一度途切れます。"
                        + "OFFにすると、仮想マイクも取り除くかを尋ねます（残すと、無音のマイクとして一覧に出続けます）。この設定は他のMacと同期しません。")
            }
            // 使うのをやめても、入っている間は取り除けるように出しておく
            if (enabled && virtualMicEnabled) || virtualMic.installation != .none {
                VirtualMicRow(isActive: enabled && virtualMicEnabled)
            }
        } header: {
            HelpSectionHeader(
                title: "専用デバイス",
                help: "試作中のirohaの専用デバイス（iroha mic・iroha key）の設定です。", developer: true)
        }
    }

    private func askRemoval() {
        guard virtualMic.installation != .none, !virtualMic.isChanging else { return }
        askingRemoval = true
    }
}

/// 仮想マイク「iroha mic」の状態と、入れる・取り除くボタン
private struct VirtualMicRow: View {
    /// 専用デバイスの声を流す設定になっているか（OFF でも、入っていれば取り除けるように行は出す）
    let isActive: Bool
    @ObservedObject private var virtualMic = IrohaVirtualMic.shared
    @State private var confirmingInstall = false
    @State private var confirmingRemoval = false

    var body: some View {
        LabeledContent("仮想マイク「iroha mic」") {
            HStack {
                if virtualMic.isChanging {
                    ProgressView().controlSize(.small)
                } else {
                    switch virtualMic.installation {
                    case .none:
                        Text("このMacに入っていません").foregroundStyle(.orange)
                        Button("入れる…") { confirmingInstall = true }
                    case .outdated where isActive:
                        Text("新しい版があります").foregroundStyle(.orange)
                        Button("更新…") { confirmingInstall = true }
                        Button("取り除く…") { confirmingRemoval = true }
                    case .outdated, .current:
                        if isActive {
                            Text(!virtualMic.isAvailable ? "マイクの一覧に出ていません"
                                : virtualMic.isInUse ? "ほかのアプリが使っています" : "使えます")
                                .foregroundStyle(virtualMic.isAvailable ? Color.secondary : Color.orange)
                        } else {
                            Text("残っています（声は流れません）").foregroundStyle(.secondary)
                        }
                        Button("取り除く…") { confirmingRemoval = true }
                    }
                }
            }
            .fixedSize()
        }
        .alert("仮想マイクを入れますか？", isPresented: $confirmingInstall) {
            Button("入れる") { virtualMic.install() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("このMacの全部のアプリで使えるマイク「iroha mic」を入れます。管理者のパスワードが要ります。"
                + "入れ終わるときに、鳴っている音・通話・録音が一度途切れます。")
        }
        .alert("仮想マイクを取り除きますか？", isPresented: $confirmingRemoval) {
            Button("取り除く", role: .destructive) { virtualMic.remove() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(Self.removalNote)
        }
        if let message = virtualMic.errorMessage {
            Text(message).font(.caption).foregroundStyle(.red)
        }
    }

    static let removalNote = "ほかのアプリのマイクの一覧から「iroha mic」が消えます。管理者のパスワードが要ります。"
        + "鳴っている音・通話・録音が一度途切れます。"
}

/// 開発者モードが OFF でも、仮想マイクが入っている間だけ出す（取り除く場所が見えなくならないように。2026-12-28）
private struct InstalledVirtualMicSection: View {
    @AppStorage(IrohaDeviceSettings.enabledKey) private var deviceEnabled = false
    @AppStorage(IrohaVirtualMicSettings.enabledKey) private var virtualMicEnabled = false

    var body: some View {
        Section {
            VirtualMicRow(isActive: deviceEnabled && virtualMicEnabled)
        } header: {
            HelpSectionHeader(
                title: "仮想マイク",
                help: "irohaの専用デバイスの声を、ほかのアプリのマイクとしても使うために、このMacに入れたものです。"
                    + "専用デバイスの設定は、設定 > 情報 の開発者モードをONにすると、このタブに出ます。"
                    + "使わないときは取り除けます。取り除いても、irohaの日本語入力や「こえ」モードは変わりません。")
        }
    }
}

/// 「こえ」モード（`VoiceInput`）。キーを押している間だけ録音し、認識結果を読みに戻して未確定文字列に入れる
private struct VoiceInputSection: View {
    @AppStorage(VoiceInputSettings.enabledKey) private var enabled = false
    @AppStorage(VoiceInputSettings.holdKeyKey) private var holdKey = VoiceInputSettings.HoldKey.rightCommand.rawValue
    @AppStorage(VoiceInputSettings.recognizerKey) private var recognizer = VoiceRecognizerKind.speech.rawValue
    @AppStorage(VoiceInputSettings.otherInputSourcesKey) private var otherInputSources = false
    @State private var accessibilityGranted = AXIsProcessTrusted()
    @AppStorage(VoiceLogSettings.enabledKey) private var logEnabled = false
    @AppStorage(DeveloperModeSettings.enabledKey) private var developerMode = false
    @AppStorage(PrivateModeSettings.enabledKey) private var privateMode = false
    @State private var loggedCount: Int?
    @State private var microphone = VoiceMicrophone.status
    @State private var assets: VoiceAssetStatus?
    @State private var downloadProgress: Double?
    @State private var downloadError: String?

    private var supported: Bool { VoiceRecognition.isSupported }
    private var recognizerKind: VoiceRecognizerKind { VoiceRecognizerKind(rawValue: recognizer) ?? .speech }

    var body: some View {
        Section {
            HelpToggle(
                title: supported ? "「こえ」モードを使う" : "「こえ」モードを使う（macOS 26 以降）", isOn: $enabled,
                help: "ONの間、下で決めたキーを押している間だけマイクで録音し、キーを離すと、話した内容を入力中の文字（未確定文字列）に入れます。"
                    + "確定はしません。話した内容は読み（ひらがな）に戻してからirohaのかな漢字変換に通すので、"
                    + "キーボードで打ったときと同じように、Spaceで候補を選ぶ・文節を区切り直す・続きをキーボードで打つ・Returnで確定する、ができます。"
                    + "英字・数字は読みに戻さず、音声認識が出した表記のまま入ります。"
                    + "話している間は、音声認識の途中結果が入力中の文字として見えます。"
                    + "キーを離したあと、音声認識の表記とirohaの変換が違う箇所だけをカーソルの近くに数秒表示します。"
                    + "キーを押してすぐ離したとき、押している間にほかのキーやクリックを使ったとき（ショートカット）は録音を捨てます。"
                    + "音声認識はこのMacの中で行い、音声を外部に送りません。"
                    + "声で入れた文は、変換の学習・変換記録・入力履歴に残しません（読みが打ったものではないため）。"
                    + "英数モードでは、音声認識の表記をそのまま入れます。この設定は他のMacと同期しません。",
                isDisabled: !supported)
                .disabled(!supported)
            Picker(selection: $holdKey) {
                ForEach(VoiceInputSettings.HoldKey.allCases) { key in
                    Text(key.label).tag(key.rawValue)
                }
            } label: {
                HelpLabel(
                    title: "押している間だけ録音するキー",
                    help: "このキーだけを押し続けている間、録音します。ほかのキーと一緒に押したとき（右⌘+Cなど）は録音しません。"
                        + "JIS配列のMacBookには右Optionがありません。"
                        + "fn（地球儀）は、システム設定 > キーボードで「地球儀キーを押して」に別の動作を割り当てていると、その動作も起きます。",
                    isDisabled: !enabled)
            }
            .disabled(!enabled)
            HelpToggle(
                title: "iroha 以外の入力ソースでも使う", isOn: $otherInputSources,
                help: "ONの間、ABC やほかの入力メソッド（英数の入力に別の入力メソッドを使っている場合など）を選んでいるときも、"
                    + "上で決めたキーを押し続けると録音を始めます。録音を始めるときに入力ソースを iroha（ひらがな）に切り替え、"
                    + "認識結果は iroha の入力中の文字（未確定文字列）に入ります。確定したあとも入力ソースは iroha のままです。"
                    + "iroha 以外の入力ソースのときにキーを見るため、アクセシビリティの許可が要ります。"
                    + "iroha が一度も起動していないとき（ログインしてから iroha を一度も選んでいないなど）は使えません。"
                    + "この設定は他のMacと同期しません。",
                isDisabled: !enabled)
                .disabled(!enabled)
            if enabled && otherInputSources && !accessibilityGranted {
                HStack {
                    Label("iroha 以外の入力ソースでキーを見るにはアクセシビリティの許可が要ります",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("システム設定を開く") {
                        if let url = URL(
                            string: "x-apple.systempreferences:"
                                + "com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("再確認") { accessibilityGranted = AXIsProcessTrusted() }
                }
            }
            Picker(selection: $recognizer) {
                Text("新しいモデル").tag(VoiceRecognizerKind.speech.rawValue)
                Text("音声入力と同じ系統").tag(VoiceRecognizerKind.dictation.rawValue)
            } label: {
                HelpLabel(
                    title: "音声認識",
                    help: "macOS の 2 種類の音声認識から選びます。どちらもこのMacの中で動きます。"
                        + "「新しいモデル」（SpeechTranscriber）は速く、句点や疑問符は文が終わったと見たときだけ付けます。読点はほとんど付けません。"
                        + "「音声入力と同じ系統」（DictationTranscriber）は読点も付けます。",
                    isDisabled: !enabled)
            }
            .disabled(!enabled)
            if enabled {
                microphoneRow
                assetsRow
            }
            if developerMode {
                logRows
            }
        } header: {
            HelpSectionHeader(
                title: "「こえ」モード",
                help: "試作中の機能です。音声で話した内容を、キーボードで打った読みと同じようにかな漢字変換へ通します。"
                    + "音声認識の出した表記から読みを求め直すので、読みを取り違えることがあります"
                    + "（人名、「何時」をいつと読む、など）。そのときはSpaceの候補やキーボードで直します。")
        }
        .task(id: recognizer) { await refresh() }
        .onChange(of: enabled) { _, _ in Task { await refresh() } }
        .onAppear { accessibilityGranted = AXIsProcessTrusted() }
        .task(id: logEnabled) { await refreshLoggedCount() }
    }

    /// 認識結果の記録（`VoiceLogSettings`。開発者モードの項目）
    @ViewBuilder
    private var logRows: some View {
        HelpToggle(
            title: "認識結果を記録する", isOn: $logEnabled,
            help: "ONの間、キーを離して認識が終わるたびに、音声認識が返した文字列と、それを読みに戻したものを記録します。"
                + "声で入れた文を確定したときは、確定した文字列も記録します（候補やキーボードで直したあとの文）。"
                + "話した内容と直して確定した文を並べて、フィラー（「えー」「あの」など）の除き方を調べるための記録です。"
                + "記録はデータフォルダの logs/voice/ に、Macごと・月ごとのファイル（1行1件のJSON）で残ります。"
                + "音声そのものは残しません。プライベートモードの間は記録しません。この設定は他のMacと同期しません。",
            isDisabled: !enabled, developer: true)
            .disabled(!enabled)
        if logEnabled {
            if privateMode {
                PrivateModePausedNote(text: "プライベートモードの間は、認識結果を記録していません")
            }
            LabeledContent("記録した発話") {
                HStack {
                    Text(loggedCount.map { "\($0) 件" } ?? "…").foregroundStyle(.secondary)
                    Button("Finderで表示") {
                        let dir = VoiceLog.defaultDirectory
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(dir)
                    }
                    Button("再読み込み") { Task { await refreshLoggedCount() } }
                }
            }
        }
    }

    private func refreshLoggedCount() async {
        guard logEnabled else { return }
        let count = await Task.detached(priority: .utility) { VoiceLog.shared.utteranceCount() }.value
        loggedCount = count
    }

    @ViewBuilder
    private var microphoneRow: some View {
        LabeledContent("マイク") {
            switch microphone {
            case .authorized:
                Label("許可されています", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            case .notDetermined:
                HStack {
                    Text("未許可").foregroundStyle(.orange)
                    Button("許可を求める") {
                        Task {
                            _ = await VoiceMicrophone.requestAccess()
                            microphone = VoiceMicrophone.status
                        }
                    }
                }
            case .denied:
                HStack {
                    Text("許可されていません").foregroundStyle(.orange)
                    Button("システム設定を開く") {
                        if let url = URL(
                            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("再確認") { microphone = VoiceMicrophone.status }
                }
            }
        }
    }

    @ViewBuilder
    private var assetsRow: some View {
        LabeledContent("音声認識のデータ") {
            if let downloadProgress {
                ProgressView(value: downloadProgress).frame(width: 160)
            } else {
                switch assets {
                case .installed:
                    Label("入っています", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                case .notInstalled:
                    HStack {
                        Text("入っていません").foregroundStyle(.orange)
                        Button("ダウンロード") { download() }
                    }
                case .downloading:
                    Text("ダウンロード中").foregroundStyle(.secondary)
                case .unsupported:
                    Text("このMacでは使えません").foregroundStyle(.orange)
                case nil:
                    Text("確認中").foregroundStyle(.secondary)
                }
            }
        }
        if let downloadError {
            Text(downloadError).font(.caption).foregroundStyle(.red)
        }
    }

    private func refresh() async {
        microphone = VoiceMicrophone.status
        assets = await VoiceRecognition.assetStatus(kind: recognizerKind)
    }

    private func download() {
        let kind = recognizerKind
        downloadProgress = 0
        downloadError = nil
        Task {
            do {
                try await VoiceRecognition.installAssets(kind: kind) { value in
                    DispatchQueue.main.async { if downloadProgress != nil { downloadProgress = value } }
                }
            } catch {
                downloadError = "ダウンロードできません: \(error.localizedDescription)"
            }
            downloadProgress = nil
            await refresh()
        }
    }
}

private struct DelimitedAlphabetSection: View {
    @AppStorage(DelimitedAlphabetSettings.enabledKey) private var enabled = false
    @AppStorage(DelimitedAlphabetSettings.startKey) private var start = DelimitedAlphabetSettings.defaultSymbol
    @AppStorage(DelimitedAlphabetSettings.endKey) private var end = DelimitedAlphabetSettings.defaultSymbol

    var body: some View {
        Section {
            HelpToggle(
                title: "記号で囲んだ部分を英字で入力する", isOn: $enabled,
                help: "かな入力のまま、開始の記号を打つと英字入力になり、終わりの記号を打つまで打ったとおりの英字が入ります"
                    + "（例: kyouha_iPhone_wotukau →「今日はiPhoneを使う」）。大文字・小文字はShiftで打ち分けます。"
                    + "英字の中にスペースを入れるときはShift+スペースを押します。"
                    + "英字は確定されずに入力の途中に残るので、英数モードに切り替えずに1回のReturnで確定できます。"
                    + "英字入力中は、英字の前に開始の記号が表示されます。終わりの記号を打たずにReturnを押すと、そこまでの英字で確定します。"
                    + "記号そのものを入れるときは、開始の記号のあとすぐに終わりの記号を打ちます（既定なら「__」）。")
            symbolField(title: "開始の記号", text: $start)
            symbolField(title: "終わりの記号", text: $end)
        } header: {
            HelpSectionHeader(title: "区切り記号で英字を入力", developer: true)
        }
    }

    private func symbolField(title: String, text: Binding<String>) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 2) {
                TextField(title, text: text)
                    .labelsHidden()
                    .multilineTextAlignment(.center)
                    .frame(width: 48)
                    .disabled(!enabled)
                if !DelimitedAlphabetSettings.isValid(text.wrappedValue) {
                    Text("英字・数字以外の記号1文字にしてください。今は「\(DelimitedAlphabetSettings.defaultSymbol)」を使います")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }
}

/// 入力履歴の件数と、確認・編集・変換記録からの取り込み
private struct InputHistoryRow: View {
    let isEnabled: Bool
    @ObservedObject private var uiState = SettingsUIState.shared
    @State private var count = InputHistoryStore.shared.count
    @State private var importMessage: String?

    var body: some View {
        LabeledContent {
            HStack {
                Text("\(count) 語").foregroundStyle(.secondary)
                Button("確認・編集...") { uiState.showingInputHistory = true }
                    .disabled(count == 0)
                Button("変換記録から取り込む") {
                    let imported = InputHistoryStore.shared.importConversionLog()
                    importMessage = imported == 0 ? "新しい記録はありません" : "\(imported) 件の確定を取り込みました"
                }
                .disabled(!isEnabled)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HelpLabel(
                    title: "入力履歴",
                    help: "「変換記録から取り込む」は、辞書・学習タブの「変換記録」に残っている"
                        + "このMacの確定を入力履歴に足します。前回取り込んだ後の記録だけを足すので、"
                        + "何度押しても二重には数えません。",
                    isDisabled: !isEnabled)
                if let importMessage {
                    Text(importMessage).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: InputHistoryStore.didChangeNotification)) { _ in
            count = InputHistoryStore.shared.count
        }
    }
}

/// 訂正モデルの取得状況。アプリに同梱していないので、ONにした時点でここから落としてくる。
///
/// 重みは本体コード(MIT)と別ライセンス（CC BY-SA 4.0）なので、配布物を分けてある。
/// 取得したものは `<データフォルダ>/models/typo-normalizer/` に入り、保存場所を共有フォルダに
/// している人は1回落とせば全部のMacで使える
/// 一般ユーザの画面の訂正モデルの状態。取得中と失敗のときだけ出す（入っていれば何も出さない）。
/// 画面を開いたときに、ONなのにモデルが無い・古いモデルのままなら入れ直す
private struct TypoNormalizerStatusRow: View {
    let isEnabled: Bool
    @ObservedObject private var downloader = TypoNormalizerDownloader.shared

    var body: some View {
        Group {
            switch downloader.state {
            case .loadingCatalog:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("訂正モデルを準備中…").foregroundStyle(.secondary)
                }
            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 6) {
                    Text("訂正モデルをダウンロード中 \(Int(progress * 100))%").foregroundStyle(.secondary)
                    ProgressView(value: progress)
                }
            case .verifying:
                Text("訂正モデルを検証中…").foregroundStyle(.secondary)
            case .failed(let message):
                HStack {
                    Text("訂正モデルを取得できませんでした: \(message)")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    if isEnabled {
                        Button("再試行") { downloader.ensureCurrentModel() }
                    }
                }
            case .idle:
                EmptyView()
            }
        }
        .onAppear {
            if isEnabled { downloader.ensureCurrentModel() }
        }
    }
}

private struct TypoNormalizerModelRow: View {
    @ObservedObject private var downloader = TypoNormalizerDownloader.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                HelpLabel(title: "訂正モデル", help: downloader.offerDescription, developer: true)
                Spacer()
                content
            }
            if case .downloading(let progress) = downloader.state {
                ProgressView(value: progress)
            }
            if case .failed(let message) = downloader.state {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let notice = downloader.outdatedNotice, !downloader.isBusy {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { downloader.refreshCatalogIfNeeded() }
    }

    @ViewBuilder
    private var content: some View {
        switch downloader.state {
        case .loadingCatalog:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("確認中…").foregroundStyle(.secondary)
            }
        case .downloading(let progress):
            HStack(spacing: 6) {
                Text("ダウンロード中 \(Int(progress * 100))%").foregroundStyle(.secondary)
                Button("中止") { downloader.cancel() }
            }
        case .verifying:
            Text("検証中…").foregroundStyle(.secondary)
        case .idle, .failed:
            if let installed = downloader.installed {
                HStack(spacing: 6) {
                    // 名前（「標準」）だけでは版が分からないので ID（iroha-typo-v2 など）を添える
                    Text("\(installed.name)（\(installed.id)）").foregroundStyle(.secondary)
                    Button("削除") { downloader.remove() }
                }
            } else {
                Button("ダウンロード") { downloader.install() }
            }
        }
    }
}

/// 打ち間違いの訂正を走らせるまでの休止時間（ミリ秒）
private struct TypoDelayRow: View {
    @Binding var milliseconds: Int
    var isDisabled = false
    private static let step = 50.0
    private static let range = Double(TypoNormalizerSettings.delayMillisecondsRange.lowerBound)
        ... Double(TypoNormalizerSettings.delayMillisecondsRange.upperBound)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                HelpLabel(
                    title: "訂正するまでの休止時間",
                    help: "キーを離してからこの時間だけ何も押さなければ訂正します。"
                        + "短いほど早く直りますが、語の途中で考えているだけのときにも動きます。",
                    isDisabled: isDisabled, developer: true)
                Spacer()
                Text("\(milliseconds) ms")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: sliderValue, in: Self.range, step: Self.step)
                .disabled(isDisabled)
        }
    }

    private var sliderValue: Binding<Double> {
        Binding(
            get: { Double(milliseconds) },
            set: { milliseconds = Int(($0 / Self.step).rounded() * Self.step) }
        )
    }
}

/// 打ち間違い訂正を採用する margin のしきい値。既定 2.5（`TypoNormalizer.defaultThreshold`）。
///
/// 数字そのものはユーザに意味が伝わらないので、目安の言葉を添える。
/// 訂正率・過剰訂正率の実測値は合成した打ち間違いの分布で測ったもので、実際の打ち間違いの
/// 分布ではないため、UIでは割合を約束しない（SWIFT-PORT.md §1）
private struct TypoThresholdRow: View {
    @Binding var threshold: Double
    var isDisabled = false

    /// しきい値の目安。境目は test 10,000 件で測った曲線の形に合わせてある
    /// （2.0 付近から過剰訂正が 1% を切り、5.0 を超えると訂正がほとんど出なくなる）
    private var label: String {
        switch threshold {
        case ..<1.0: return "よく拾う"
        case ..<3.0: return threshold == TypoNormalizer.defaultThreshold ? "標準・既定" : "標準"
        case ..<5.0: return "慎重"
        default: return "ほとんど出さない"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                HelpLabel(
                    title: "訂正を出す確信の強さ",
                    help: "大きくするほど、モデルがよほど確信したときしか直しません。"
                        + "小さくすると打ち間違いをよく拾いますが、正しく打った読みも直してしまいます。",
                    isDisabled: isDisabled, developer: true)
                Spacer()
                Text(String(format: "%.1f", threshold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Text("（\(label)）")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Slider(value: $threshold, in: 0...8, step: 0.5) {
                    EmptyView()
                } minimumValueLabel: {
                    Text("よく拾う").font(.caption).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text("慎重").font(.caption).foregroundStyle(.secondary)
                }
                Button("既定") { threshold = TypoNormalizer.defaultThreshold }
                    .disabled(threshold == TypoNormalizer.defaultThreshold)
            }
            .disabled(isDisabled)
        }
    }
}

// MARK: - 辞書・学習

/// 自分の原稿に合わせる（`DocumentNotationSettings`）
/// 開発者モードの節（2026-11-07 に一般ユーザの画面から移した）
private struct DocumentNotationSection: View {
    let privateMode: Bool
    @AppStorage(DocumentNotationSettings.enabledKey) private var enabled = false
    @AppStorage(DocumentNotationSettings.weightKey) private var weight = DocumentNotationSettings.defaultWeight
    @AppStorage(DocumentNotationSettings.topicWeightKey) private var topicWeight = DocumentNotationSettings.defaultTopicWeight
    @AppStorage(DocumentNotationSettings.profileKey) private var storedProfile = ""
    @ObservedObject private var store = DocumentNotationStore.shared
    @ObservedObject private var uiState = SettingsUIState.shared

    var body: some View {
        Section {
            HelpToggle(
                title: "原稿の表記と用語に合わせる", isOn: $enabled,
                help: "フォルダに置いた自分の文書（PDF・Word・テキスト）で、同じ読みの語をどの表記で何回書いたかを数え、"
                    + "変換に2つのことを加えます。"
                    + "表記: 多く使った書き方が選ばれやすくなります"
                    + "（「及び」を53回・「および」を30回書いていれば「及び」になりやすい）。"
                    + "対象は送り仮名やかな書きの違いのように同じ語の書き分けで、あなたが2通り以上の書き方をしている語だけです。"
                    + "用語: 入力している内容（カーソルの手前の文と、変換中の文）が文書のどれかと同じ話題のときだけ、"
                    + "その文書で使った語が、同じ読みの別の語より選ばれやすくなります"
                    + "（楽譜の論文の話題なら「きふ」が「寄付」より「記譜」に）。話題が違う文章では何もしません。"
                    + "どちらも必ず置き換えるのではなく、変換モデルの判断に加えるだけなので、文脈に合わない書き換えはしません。"
                    + "「において」「ていく」「という」のような言い回しの中のかなは数えません。"
                    + "文書はデータフォルダの documents フォルダに置きます。文書を足したり入れ替えたりすると、1分ほどで読み直します。"
                    + "documents の中にフォルダを作ると（例: documents/論文、documents/小説）、フォルダごとに分けて、"
                    + "使うフォルダを1つ選べます。このとき documents の直下に置いたファイルは使いません。"
                    + "論文を書くときは「論文」、日常の文章では「使わない」のように、入力メニューかショートカットで切り替えます。"
                    + "「使わない」を選んでいる間の変換は、この設定が OFF のときと同じです。"
                    + "文書の中身はこのMacの中だけで使い、どこにも送りません。"
                    + "この設定は他のMacと同期します（どのフォルダを選んでいるかは同期しません）。")
            if enabled, privateMode {
                PrivateModePausedNote(text: "プライベートモードの間は、原稿に合わせるのを止めています")
            }
            LabeledContent("文書のフォルダ") {
                HStack {
                    Text(statusText).foregroundStyle(.secondary)
                    Button("一覧...") { uiState.showingDocumentNotation = true }
                        .disabled(store.variantGroups.isEmpty)
                    Button("Finderで表示") {
                        let url = DocumentNotationSettings.folderURL
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(url)
                    }
                    Button("読み直す") { DocumentNotationStore.shared.reloadIfNeeded(force: true) }
                        .disabled(!enabled || store.status == .loading)
                }
            }
            if enabled, case .ready(let profiles, _, _) = store.status, !profiles.isEmpty {
                LabeledContent("使う原稿") {
                    Picker("", selection: profileSelection) {
                        Text("使わない").tag(DocumentProfileSelection.off)
                        ForEach(profiles, id: \.name) { profile in
                            Text("\(DocumentNotationSettings.displayName(profile.name))（\(profile.documents) 件）")
                                .tag(profile.name)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                DocumentProfileShortcutField()
            }
            if case .ready(_, let ignoredFiles, let failures) = store.status {
                if !ignoredFiles.isEmpty {
                    Text("フォルダに分けているので、documents の直下のファイルは使っていません: \(ignoredFiles.joined(separator: "、"))")
                        .font(.caption).foregroundStyle(.orange)
                }
                if !failures.isEmpty {
                    Text("読めなかった文書: \(failures.joined(separator: "、"))")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            LabeledContent {
                HStack {
                    Slider(value: $weight, in: 0...4, step: 0.5).frame(width: 180)
                    Text(String(format: "%.1f", weight)).monospacedDigit().frame(width: 32)
                }
            } label: {
                HelpLabel(
                    title: "表記に合わせる強さ",
                    help: "変換モデルの点数に、原稿の書き方から見た点数をどれだけの重みで足すかです（既定 2.0、0 で使わない）。"
                        + "大きいほど原稿の表記に寄りますが、別の語への書き換えも起きやすくなります"
                        + "（論文12本で測ったとき、4.0 では「おすすめ」が「お進め」になりました）。")
            }
            LabeledContent {
                HStack {
                    Slider(value: $topicWeight, in: 0...4, step: 0.5).frame(width: 180)
                    Text(String(format: "%.1f", topicWeight)).monospacedDigit().frame(width: 32)
                }
            } label: {
                HelpLabel(
                    title: "用語に合わせる強さ",
                    help: "話題が近い文書の語の使い方から見た点数を、話題の近さ（0〜1）とこの重みをかけて足します"
                        + "（既定 2.0、0 で使わない）。論文12本で測ったとき、2.0 では同じ原稿の続きの文で正解が 231 から 237 に増え、"
                        + "関係のない文はほぼ変わりませんでした。4.0 では 241 に増えますが、"
                        + "ほかの研究報告の文で「期間」が「機関」になるような書き換えが出ました。")
            }
        } header: {
            HelpSectionHeader(title: "自分の原稿に合わせる", developer: true)
        }
        .onChange(of: enabled) { _, isOn in
            if isOn { DocumentNotationStore.shared.reloadIfNeeded() }
        }
    }

    /// 使う原稿の選択。保存値が無い・消えたフォルダを指すときも、実際に使うフォルダを選んだ状態で見せる
    private var profileSelection: Binding<String> {
        Binding(
            get: {
                _ = storedProfile  // 保存値が変わったら描き直す
                return DocumentNotationSettings.activeProfile ?? DocumentProfileSelection.off
            },
            set: { storedProfile = $0 })
    }

    private var statusText: String {
        guard enabled else { return "OFF" }
        switch store.status {
        case .idle: return "まだ読んでいません"
        case .loading: return "読み込み中..."
        case .ready(let profiles, _, _):
            let documents = profiles.reduce(0) { $0 + $1.documents }
            if documents == 0 { return "文書がありません" }
            if profiles.count == 1 { return "文書 \(documents) 件・使い分け \(profiles[0].variantReadings) 語" }
            return "フォルダ \(profiles.count) 個・文書 \(documents) 件"
        }
    }
}

/// 専門辞書（設定 > 辞書・学習）。配布している辞書の一覧から、1つずつ追加・削除する
private struct TermDictionarySection: View {
    @ObservedObject private var downloader = TermDictionaryDownloader.shared

    var body: some View {
        Section {
            if let catalog = downloader.catalog {
                ForEach(catalog.groups, id: \.name) { group in
                    FormSubheader(group.name)
                    ForEach(group.dictionaries) { dictionary in
                        TermDictionaryRow(
                            id: dictionary.id, name: dictionary.name, entries: dictionary.entries,
                            help: Self.help(for: dictionary), dictionary: dictionary)
                    }
                }
                // データフォルダに置いたが一覧に無い辞書（公開前の辞書を手で置いたときなど）も、
                // ライブ変換の切り替えと削除ができるように出す
                let unlisted = downloader.installed.values
                    .filter { catalog.dictionary(id: $0.id) == nil }
                    .sorted { $0.id < $1.id }
                if !unlisted.isEmpty {
                    FormSubheader("一覧にない辞書")
                    ForEach(unlisted) { record in
                        TermDictionaryRow(
                            id: record.id, name: record.name, entries: record.entries,
                            help: "配布している辞書の一覧に無い辞書です（データの保存場所に置かれたもの）。"
                                + "\(record.group)。ライセンス: \(record.license)",
                            dictionary: nil)
                    }
                }
            } else {
                catalogStatus
                // 一覧が取れなくても、入れている辞書は外せるようにする
                ForEach(downloader.installed.values.sorted { $0.id < $1.id }) { record in
                    TermDictionaryRow(
                        id: record.id, name: record.name, entries: record.entries,
                        help: "\(record.group)。ライセンス: \(record.license)", dictionary: nil)
                }
            }
        } header: {
            HelpSectionHeader(
                title: "専門辞書",
                help: "分野の用語や地名・人名の辞書を追加すると、その語を文節の候補ウィンドウに出します"
                    + "（スペースキーで変換したときの候補）。並び順は変換モデルが前後の文から決めます。"
                    + "ライブ変換で最初に出る変換は変えません（辞書ごとの「ライブ変換にも使う」をONにした辞書だけは、"
                    + "ユーザ辞書と同じくライブ変換でもその語に置き換えます）。候補から選んで確定すると、"
                    + "変換の学習で次からその語に変換します。"
                    + "辞書はアプリに含まれていません。追加を押したときにダウンロードし、"
                    + "データの保存場所の中に置きます（共有フォルダにしていれば他のMacでも使えます）。"
                    + "辞書ごとの出典とライセンスは「?」と、設定 > 情報 のライセンス一覧にあります。"
                    + "辞書が作り直されたときは、この画面を開いたときに入れ直します。")
        }
        .onAppear { if downloader.catalog == nil { downloader.refreshCatalog() } }
    }

    @ViewBuilder
    private var catalogStatus: some View {
        switch downloader.catalogState {
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("辞書の一覧を取得中…").foregroundStyle(.secondary)
            }
        case .failed(let message):
            HStack {
                Text("辞書の一覧を取得できませんでした: \(message)")
                    .font(.caption)
                    .foregroundStyle(.red)
                Spacer()
                Button("再試行") { downloader.refreshCatalog() }
            }
        case .idle:
            EmptyView()
        }
    }

    private static func help(for dictionary: TermDictionaryCatalog.Dictionary) -> String {
        var lines: [String] = []
        if let summary = dictionary.summary { lines.append(summary + "。") }
        if let samples = dictionary.samples, !samples.isEmpty {
            lines.append("収録している語の例: "
                + samples.map { "\($0.word)（\($0.reading)）" }.joined(separator: "、"))
        }
        let megabytes = Double(dictionary.file.bytes) / 1_000_000
        lines.append(String(format: "ダウンロードする大きさは約%.1fMBです。", megabytes))
        for source in dictionary.sources {
            lines.append("出典: \(source.name)（© \(source.holder)、\(source.license)）\(source.url)")
            if let licenseURL = source.licenseURL { lines.append("ライセンス文書: \(licenseURL)") }
        }
        lines.append("元データから読みをひらがなにそろえ、重複を除くなど加工して作っています。"
            + "辞書は元データと同じライセンスで配布しており、内容の正確さは保証しません。")
        return lines.joined(separator: "\n")
    }
}

/// 専門辞書の1行（名前・語数・追加/削除）
private struct TermDictionaryRow: View {
    let id: String
    let name: String
    let entries: Int
    let help: String
    /// カタログの項目（一覧が取れていないときは nil。そのときは追加できない）
    let dictionary: TermDictionaryCatalog.Dictionary?
    @ObservedObject private var downloader = TermDictionaryDownloader.shared
    @AppStorage(TermDictionarySettings.liveConversionKey) private var liveConversion = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                HelpLabel(title: name, help: help)
                Text("\(entries.formatted())語").foregroundStyle(.secondary)
                Spacer()
                control
            }
            if downloader.installed[id] != nil {
                HelpToggle(
                    title: "ライブ変換にも使う", isOn: usesInLiveConversion,
                    help: "入力中の変換（ライブ変換）でも、この辞書の語に置き換えます。"
                        + "ユーザ辞書と同じく、読みが辞書の語と一致すれば、スペースキーを押さなくてもその語になり、"
                        + "候補ウィンドウでも先頭に出します。読みの一部が一致したときは、"
                        + "そこが語の区切りになる場合だけ置き換えます。"
                        + "同じ読みに辞書の語が2つ以上ある読み（胃がん・胃癌など）は、どれにするかを決められないので"
                        + "置き換えず、これまでどおり候補ウィンドウにだけ出します。"
                        + "ユーザ辞書に同じ読みがあればユーザ辞書の語を使います。"
                        + "同じ読みの一般の語（例えば人名の辞書なら、人名と同じ読みの言葉）が出なくなることがあります。"
                        + "その語を候補から選んで確定すると、変換の学習で次からその語に戻ります。"
                        + "プライベートモードの間は使いません。")
                    .padding(.leading, 12)
            }
            if case .downloading(let value) = downloader.progress[id] {
                ProgressView(value: value)
            }
            if case .failed(let message) = downloader.progress[id] {
                Text(message).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var usesInLiveConversion: Binding<Bool> {
        Binding(
            get: { TermDictionarySettings.ids(from: liveConversion).contains(id) },
            set: { isOn in
                var ids = TermDictionarySettings.ids(from: liveConversion)
                if isOn { ids.insert(id) } else { ids.remove(id) }
                liveConversion = TermDictionarySettings.text(from: ids)
            })
    }

    @ViewBuilder
    private var control: some View {
        if case .downloading = downloader.progress[id] {
            HStack(spacing: 6) {
                Text("ダウンロード中").foregroundStyle(.secondary)
                Button("中止") { downloader.remove(id: id) }
            }
        } else if downloader.installed[id] != nil {
            Button("削除") { downloader.remove(id: id) }
        } else if let dictionary {
            Button("追加") { downloader.install(dictionary) }
        }
    }
}

private struct DictionarySettingsTab: View {
    @AppStorage(LearningSettings.enabledKey) private var learningEnabled = true
    @AppStorage(ConversionLogSettings.enabledKey) private var conversionLogEnabled = false
    @AppStorage(ConversionLogSettings.scopeKey) private var conversionLogScope = ConversionLogSettings.Scope.all.rawValue
    @AppStorage(UserDictionarySync.autoSyncKey) private var syncSystemDictionary = false
    @AppStorage(PrivateModeSettings.enabledKey) private var privateMode = false
    @AppStorage(PrivateModeSettings.caretIndicatorKey) private var privateModeCaretIndicator = true
    @AppStorage(SymbolCandidateSettings.enabledKey) private var symbolCandidates = true
    @AppStorage(DeveloperModeSettings.enabledKey) private var developerMode = false
    @ObservedObject private var uiState = SettingsUIState.shared

    @State private var userDictionaryCount = UserDictionaryStore.shared.entries.count
    @State private var rewriteRuleCount = UserRewriteRuleStore.shared.rules.count
    @State private var learningCount = LearningStore.shared.count
    @State private var conversionLogSize = ConversionLog.shared.totalSize()
    @State private var conversionLogCount = ConversionLog.shared.entryCount()
    @State private var showingConversionLogDeleteConfirmation = false

    var body: some View {
        Form {
            Section("プライベートモード") {
                HelpToggle(
                    title: "プライベートモードを使う", isOn: $privateMode,
                    help: "ONの間は、入力した内容を残さず、これまでの入力に基づく候補も出しません。"
                        + "止めるのは、変換の学習（覚えることも、覚えた変換に差し替えることもしません）・"
                        + "ユーザ辞書・変換記録・入力履歴の記録と予測変換です。変換はiroha本来の結果になります。"
                        + "それぞれの設定は変えないので、OFFに戻すと元の動作になります。"
                        + "変換ルールは候補ウィンドウにだけ出るもので、そのまま使います。"
                        + "AI変換・選択テキストのAI処理は、操作したときにだけ文章をAIサービスに送るもので、止めません。"
                        + "入力メニュー（メニューバーの入力ソースのアイコン）とショートカットでも切り替えられます。"
                        + "切り替えたときは、ON/OFFのどちらになったかをカーソルの下に表示します。"
                        + "ON/OFFは他のMacには同期しません。")
                HelpToggle(
                    title: "カーソルの横に鍵マークを出す", isOn: $privateModeCaretIndicator,
                    help: "プライベートモードの間、入力しているカーソルの右横に鍵のマークを出し続けます。"
                        + "クリックやスクロール、アプリの切り替えでいったん消え、次にキーを押すと出ます。"
                        + "カーソルの位置を教えてくれないアプリでは出ません。")
                PrivateModeShortcutField()
            }

            Section("ユーザ辞書") {
                LabeledContent("登録単語") {
                    HStack {
                        Text("\(userDictionaryCount) 件").foregroundStyle(.secondary)
                        Button("編集...") { uiState.showingUserDictionary = true }
                    }
                }
                HelpToggle(
                    title: "起動時にmacOSのユーザ辞書を取り込む", isOn: $syncSystemDictionary,
                    help: "「システム設定 > キーボード > ユーザ辞書」に登録した単語を取り込みます"
                        + "（読み取りのみ。macOS側の辞書は変更しません）。"
                        + "取り込んだ単語をirohaで編集すると、以後の取り込みでは上書きされません。")
            }

            TermDictionarySection()

            if developerMode {
                DocumentNotationSection(privateMode: privateMode)
            }

            Section {
                LabeledContent("登録ルール") {
                    HStack {
                        Text("\(rewriteRuleCount) 件").foregroundStyle(.secondary)
                        Button("編集...") { uiState.showingRewriteRules = true }
                    }
                }
            } header: {
                HelpSectionHeader(
                    title: "変換ルール",
                    help: "トリガー（よみ）と出力の組を登録すると、文節の読みがトリガーに一致したとき"
                        + "出力を変換候補に加えます。出力には {{date:yyyy/MM/dd}} や {{time:HH:mm}} の"
                        + "ようなプレースホルダを書けて、変換のたびに今の日付・時刻に置き換わります"
                        + "（例:「きょう」→ 2026/09/06）。")
            }

            if developerMode {
                Section {
                    HelpToggle(
                        title: "記号・顔文字・絵文字を候補に出す", isOn: $symbolCandidates,
                        help: "文節の読みに合う記号・顔文字・絵文字を候補ウィンドウに加えます"
                            + "（「やじるし」→ →、「にこにこ」→ (^^)、「わらい」→ 😂）。"
                            + "絵文字は上から7番目に、顔文字と記号は辞書の候補の後ろに並べます。"
                            + "「えもじ」ですべての絵文字、「かおもじ」ですべての顔文字を出します。"
                            + "データはGoogle日本語入力のオープンソース版Mozcのものです。"
                            + "このMacで描けない新しい絵文字は出しません。"
                            + "ライブ変換には使わず、選んで確定しても学習しません。")
                } header: {
                    HelpSectionHeader(title: "記号・顔文字・絵文字", developer: true)
                }
            }

            Section("変換の学習") {
                HelpToggle(
                    title: "変換の修正を学習する", isOn: $learningEnabled,
                    help: "文節変換（スペースキー）で候補を選び直して確定すると、入力した読みの全体・"
                        + "確定した文字列・直す前の変換結果を覚えます。次に同じ読みを入力して、変換結果が"
                        + "直す前と同じになったときに、覚えた文字列に差し替えます"
                        + "（「きしゃ」を「貴社」に直すと、次から「きしゃ」はそう変換されます）。"
                        + "前の文章によって変換結果が変わったときは差し替えず、候補ウィンドウに出します。"
                        + "読みの一部には当てはめません。")
                if privateMode, learningEnabled {
                    PrivateModePausedNote(text: "プライベートモードの間は、学習も、学習した変換への差し替えも止めています")
                }
                LabeledContent("学習した変換") {
                    HStack {
                        Text("\(learningCount) 件").foregroundStyle(.secondary)
                        Button("編集...") { uiState.showingLearning = true }
                        Button("Finderで表示") {
                            // 学習ファイル（learning.json）をFinderで選択状態にして見せる。
                            // まだ1件も学習していなくてファイルが無いときはフォルダを開く
                            let url = LearningStore.defaultURL
                            if FileManager.default.fileExists(atPath: url.path) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            } else {
                                let dir = url.deletingLastPathComponent()
                                try? FileManager.default.createDirectory(
                                    at: dir, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(dir)
                            }
                        }
                        Button("リセット") { LearningStore.shared.reset() }
                            .disabled(learningCount == 0)
                    }
                }
            }

            Section("変換記録") {
                HelpToggle(
                    title: "確定した変換を記録する", isOn: $conversionLogEnabled,
                    help: "確定した変換を、そのときモデルに渡した文脈（カーソル手前の文章の末尾40文字）・読み・"
                        + "モデルの出力・確定した文字列とともに1件ずつ記録します。"
                        + "追加学習は「この文脈でこの読みならこう変換する」を学ぶので、"
                        + "左文脈のない確定（起動直後やフォーカス移動直後の1語目）は記録しません。"
                        + "「確認・編集...」で中身を見て、打ち間違いをそのまま確定した行は直すか削除できます。"
                        + "記録はデータフォルダ内の logs/conversions/ にこのMacのファイルとして残るだけで、"
                        + "どこにも送信されません。あとでこの記録を使って、自分の入力に合わせた変換モデルの"
                        + "追加学習（LoRAなど）ができます。上の「変換の学習」とは別のもので、"
                        + "記録しても変換の動作は変わりません。書いていた文章の一部がそのまま残るため、"
                        + "この設定は他のMacには同期されません。")
                if privateMode, conversionLogEnabled {
                    PrivateModePausedNote(text: "プライベートモードの間は記録しません")
                }
                Picker("記録する範囲", selection: $conversionLogScope) {
                    ForEach(ConversionLogSettings.Scope.allCases) { scope in
                        Text(scope.label).tag(scope.rawValue)
                    }
                }
                .disabled(!conversionLogEnabled)
                LabeledContent("記録したデータ") {
                    HStack {
                        Text("\(conversionLogCount) 件（\(Self.formatSize(conversionLogSize))）")
                            .foregroundStyle(.secondary)
                        Button("確認・編集...") { uiState.showingConversionLog = true }
                            .disabled(conversionLogCount == 0)
                        Button("削除...") { showingConversionLogDeleteConfirmation = true }
                            .disabled(conversionLogSize == 0)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "記録した変換をすべて削除しますか？", isPresented: $showingConversionLogDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("削除", role: .destructive) { ConversionLog.shared.removeAll() }
        } message: {
            Text("logs/conversions/ 内のファイルを削除します。この操作は取り消せません。")
        }
        .onReceive(
            NotificationCenter.default.publisher(for: ConversionLog.didChangeNotification)
        ) { _ in
            conversionLogSize = ConversionLog.shared.totalSize()
            conversionLogCount = ConversionLog.shared.entryCount()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UserDictionaryStore.didChangeNotification)
        ) { _ in
            userDictionaryCount = UserDictionaryStore.shared.entries.count
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UserRewriteRuleStore.didChangeNotification)
        ) { _ in
            rewriteRuleCount = UserRewriteRuleStore.shared.rules.count
        }
        .onReceive(
            NotificationCenter.default.publisher(for: LearningStore.didChangeNotification)
        ) { _ in
            learningCount = LearningStore.shared.count
        }
    }

    /// 変換記録の合計サイズの表示（0なら「なし」）
    private static func formatSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "なし" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

// MARK: - 選択テキスト（他アプリの選択テキストのAI編集 + 選択した文字数の表示）

private struct SelectionSettingsTab: View {
    @AppStorage(SelectionSettings.enabledKey) private var selectionEnabled = false
    @AppStorage(SelectionSettings.triggerModeKey) private var triggerMode = "bubble"
    @AppStorage(SelectionSettings.onDemandHotkeyKey) private var onDemandHotkey = "Ctrl+0"
    @AppStorage(SelectionSettings.excludedBundleIdsKey) private var excludedBundleIds = ""
    @AppStorage(SelectionSettings.characterCountKey) private var characterCount = false
    @AppStorage(DeveloperModeSettings.enabledKey) private var developerMode = false

    var body: some View {
        Form {
            Section {
                SelectionIntroRows(selectionEnabled: $selectionEnabled)
            } header: {
                HelpSectionHeader(
                    title: "選択テキストのAI編集",
                    help: "処理に使うAIサービス（Apple Intelligence・Ollamaなど）は「モデル」タブで設定します。")
            }

            Section("マウスで選択したとき") {
                Picker("トリガー", selection: $triggerMode) {
                    ForEach(SelectionTriggerMode.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
                .disabled(!selectionEnabled)
            }

            Section {
                HotkeyField(label: "ショートカット", hotkey: $onDemandHotkey)
                    .disabled(!selectionEnabled)
            } header: {
                HelpSectionHeader(
                    title: "その場でAIに指示",
                    help: "選択テキストに自由な指示を出せます（選択なしで押すとテキスト生成になります）。")
            }

            Section {
                SelectionPresetEditor(index: 0)
                SelectionPresetEditor(index: 1)
                SelectionPresetEditor(index: 2)
                SelectionPresetEditor(index: 3)
                SelectionPresetEditor(index: 4)
            } header: {
                HelpSectionHeader(
                    title: "プリセット",
                    help: "プリセットのショートカットは、テキストを選択していないときに押すと"
                        + "「テキストを生成」の入力欄になり、結果をカーソル位置へ挿入します。")
            }

            if developerMode {
                Section {
                    TextField(
                        "", text: $excludedBundleIds,
                        prompt: Text("com.example.app, com.example.other"))
                        .textFieldStyle(.roundedBorder)
                        .disabled(!selectionEnabled)
                } header: {
                    HelpSectionHeader(
                        title: "除外するアプリ",
                        help: "ここに書いたバンドルIDのアプリでは、マウス選択のトリガーを出しません"
                            + "（カンマまたは改行区切り）。", developer: true)
                }
            }

            // AI編集とは独立した機能（マウスで選択した文字数を選択範囲の近くに出す）。
            // アクセシビリティ権限と除外するアプリの設定はAI編集と共通なのでこのタブに置く
            Section("選択した文字数の表示") {
                HelpToggle(
                    title: "選択した文字数を表示する", isOn: $characterCount,
                    help: "マウスで選択（ドラッグ・ダブルクリック）すると、選択範囲の近くに文字数を数秒表示します"
                        + "（改行は数えず、空白があれば空白を除いた数も併記）。"
                        + "かな・漢字を含まない英語の文では、単語数と文字数を「152 words (812 chars)」のように出します"
                        + "（単語はスペースや改行で区切られたまとまりで、Microsoft Wordと同じ数え方です）。"
                        + "AI編集がONのときはアイコンに添えて表示します。"
                        + "アクセシビリティ権限が必要で、除外するアプリの設定も共通です。"
                        + "キーボードでの選択（Shift+矢印・⌘A）には反応しません。")
            }
        }
        .formStyle(.grouped)
    }
}

/// カード内の小見出し行（グループ内の区分け用）
private struct FormSubheader: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .padding(.top, 4)
    }
}

/// 「選択テキストのAI編集」グループの導入行（有効化トグルと権限の状態）
private struct SelectionIntroRows: View {
    @Binding var selectionEnabled: Bool
    @State private var accessibilityGranted = AXIsProcessTrusted()

    var body: some View {
        HelpToggle(
            title: "選択テキストのAI編集を有効にする", isOn: $selectionEnabled,
            help: "どのアプリでも、選択したテキストをショートカットやマウス操作からAIで"
                + "処理して置き換えられます。"
                + "ショートカットはirohaが起動している間だけ有効です"
                + "（ログイン後に一度日本語入力すると起動します）。")
            .onAppear { accessibilityGranted = AXIsProcessTrusted() }
        LabeledContent {
            HStack {
                if accessibilityGranted {
                    Label("許可済み", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("未許可", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("システム設定を開く") {
                        if let url = URL(
                            string: "x-apple.systempreferences:"
                                + "com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Button("再確認") { accessibilityGranted = AXIsProcessTrusted() }
            }
        } label: {
            HelpLabel(title: "アクセシビリティ権限", help: "選択テキストの取得と置換にアクセシビリティ権限が必要です。")
        }
    }
}

/// AIサービス（バックエンド）の設定セクション。「モデル」タブに置き、
/// 入力タブの「AI変換」と選択テキストのAI編集が共通で使う
private struct AIServiceSection: View {
    @AppStorage(TranslationBackend.userDefaultsKey) private var translationService = "apple"
    @AppStorage("ollamaModel") private var ollamaModel = ""
    @AppStorage("lmStudioModel") private var lmStudioModel = ""
    @AppStorage("openAIModel") private var openAIModel = ""
    @AppStorage("openAIEndpoint") private var openAIEndpoint = ""
    // APIキーはキーチェーンから裏で読む（`SecretStore`。main thread で読むと、ダイアログに答えるまで入力が止まる）。
    // 読み終わるまでは覚えている値で表示し、欄は操作できないようにする
    @State private var openAIKey = SecretStore.cachedValue(RemoteTranslator.openAIKeyAccount) ?? ""
    @AppStorage("claudeModel") private var claudeModel = RemoteTranslator.claudeDefaultModel
    @State private var claudeKey = SecretStore.cachedValue(RemoteTranslator.claudeKeyAccount) ?? ""
    @State private var keysLoaded = SecretStore.cachedValue(RemoteTranslator.openAIKeyAccount) != nil
        && SecretStore.cachedValue(RemoteTranslator.claudeKeyAccount) != nil

    @State private var remoteModels: [String] = []
    @State private var remoteModelsError: String?
    /// エラーではない案内（Claude で APIキーがまだ無いとき）。赤で出さない
    @State private var remoteModelsNote: String?
    @State private var loadingRemoteModels = false

    var body: some View {
        Section("AIサービス") {
            Picker(selection: $translationService) {
                Text("Apple Intelligence（オンデバイス）").tag("apple")
                Text("Ollama").tag("ollama")
                Text("LM Studio").tag("lmstudio")
                Text("OpenAI互換（外部API）").tag("openai")
                Text("Claude（外部API）").tag("claude")
            } label: {
                HelpLabel(title: "サービス", help: translationCaption)
            }
            if translationService == "openai" {
                VStack(alignment: .leading, spacing: 4) {
                    Text("エンドポイント")
                    TextField(
                        "", text: $openAIEndpoint,
                        prompt: Text("https://api.openai.com/v1"))
                        .textFieldStyle(.roundedBorder)
                }
                HStack {
                    Text("APIキー")
                    SecureField("", text: $openAIKey, prompt: keyFieldPrompt)
                        .textFieldStyle(.roundedBorder)
                        .disabled(!keysLoaded)
                        .onChange(of: openAIKey) {
                            guard keysLoaded else { return }
                            SecretStore.set(openAIKey, for: RemoteTranslator.openAIKeyAccount)
                        }
                }
            }
            if translationService == "claude" {
                HStack {
                    Text("APIキー")
                    SecureField("", text: $claudeKey, prompt: keyFieldPrompt)
                        .textFieldStyle(.roundedBorder)
                        .disabled(!keysLoaded)
                        .onChange(of: claudeKey) {
                            guard keysLoaded else { return }
                            SecretStore.set(claudeKey, for: RemoteTranslator.claudeKeyAccount)
                        }
                        // 入れ終えたら（Return）モデル一覧を取り直す
                        .onSubmit { fetchRemoteModels() }
                }
            }
            if translationService == "openai", remoteModels.isEmpty {
                // 一覧が取れないサービスもあるので手入力を許す
                HStack {
                    Text("モデル")
                    TextField("", text: $openAIModel, prompt: Text("gpt-4o-mini"))
                        .textFieldStyle(.roundedBorder)
                }
            } else if translationService == "claude", remoteModels.isEmpty {
                // APIキーを入れる前・一覧が取れないときも、既定のモデルのまま使えるよう手入力にしておく
                HStack {
                    Text("モデル")
                    TextField("", text: $claudeModel, prompt: Text(RemoteTranslator.claudeDefaultModel))
                        .textFieldStyle(.roundedBorder)
                }
            } else if translationService != "apple" {
                Picker("モデル", selection: remoteModelBinding) {
                    Text("選択してください").tag("")
                    ForEach(remoteModelChoices, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }
            }
            if translationService != "apple" {
                HStack {
                    Button("モデル一覧を更新") { fetchRemoteModels() }
                    if loadingRemoteModels {
                        ProgressView().controlSize(.small)
                    }
                }
                if let error = remoteModelsError {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else if let note = remoteModelsNote {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            // 外部への送信は説明に隠さず常に見せる
            if translationService == "openai" || translationService == "claude" {
                Text("未確定文字列や選択テキストが外部サービスへ送信されます。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .onChange(of: translationService) { fetchRemoteModels() }
        .onAppear { loadKeysThenFetchModels() }
    }

    private var remoteModelBinding: Binding<String> {
        switch translationService {
        case "ollama": return $ollamaModel
        case "openai": return $openAIModel
        case "claude": return $claudeModel
        default: return $lmStudioModel
        }
    }

    /// 選択中のモデルが一覧に無い場合（サーバ側で削除された等）も選択肢として残す
    private var remoteModelChoices: [String] {
        let current = remoteModelBinding.wrappedValue
        if !current.isEmpty, !remoteModels.contains(current) {
            return [current] + remoteModels
        }
        return remoteModels
    }

    private var translationCaption: String {
        let common = "「AI変換」と「選択テキストのAI編集」はここで選んだサービスを使います。"
        switch translationService {
        case "openai":
            return common + "OpenAI互換API（\(RemoteTranslator.openAIEndpoint)）に接続します。"
                + "未確定文字列や選択テキストが外部サービスへ送信されるので注意してください。"
                + "APIキーはKeychainに保存されます。失敗時は通常の確定になります。"
        case "claude":
            return common + "AnthropicのClaude API（api.anthropic.com）に接続します。"
                + "未確定文字列や選択テキストが外部サービスへ送信されるので注意してください。"
                + "APIキーはKeychainに保存されます。APIキーは Claude Console（platform.claude.com）で作れます。"
                + "既定のモデルは Claude Haiku 5.5 です（短い文の書き換えに向いた、速くて安いモデル）。"
                + "応答を速くするため、モデルが考える量を少なめ（effort: low）にしています。"
                + "Claude が依頼を断ったときや失敗時は通常の確定になります。"
        case "ollama":
            return common + "ローカルのOllama（\(RemoteTranslator.ollamaEndpoint)）に接続します。"
                + "thinking（思考過程）は無効化されます。失敗時は通常の確定になります。"
        case "lmstudio":
            return common + "ローカルのLM Studio（\(RemoteTranslator.lmStudioEndpoint)）に接続します。"
                + "thinking（思考過程）は無効化されます。失敗時は通常の確定になります。"
        default:
            return common + (TranslationService.appleAvailable
                ? "オンデバイスAI（Apple Intelligence）で処理します。"
                : "Apple Intelligence（macOS 26以降で有効化）が必要です。"
                    + "利用できない間は通常の確定になります。")
        }
    }

    private var keyFieldPrompt: Text? {
        keysLoaded ? nil : Text("キーチェーンから読み込み中…")
    }

    /// APIキーを裏で読んでから、モデルの一覧を取る（一覧の取得に APIキーが要るサービスがある）
    private func loadKeysThenFetchModels() {
        guard !keysLoaded else {
            fetchRemoteModels()
            return
        }
        SecretStore.load([RemoteTranslator.openAIKeyAccount, RemoteTranslator.claudeKeyAccount]) { values in
            openAIKey = values[RemoteTranslator.openAIKeyAccount] ?? ""
            claudeKey = values[RemoteTranslator.claudeKeyAccount] ?? ""
            keysLoaded = true
            fetchRemoteModels()
        }
    }

    private func fetchRemoteModels() {
        guard translationService != "apple" else { return }
        let service: RemoteTranslator.Service
        switch translationService {
        case "ollama": service = .ollama
        case "openai": service = .openai
        case "claude": service = .claude
        default: service = .lmstudio
        }
        remoteModelsNote = nil
        // APIキーを読み終えたら `loadKeysThenFetchModels` がもう一度呼ぶ
        if service == .openai || service == .claude, !keysLoaded { return }
        if service == .claude, claudeKey.isEmpty {
            remoteModels = []
            remoteModelsError = nil
            remoteModelsNote = "APIキーを入れてReturnを押すと、モデルの一覧から選べます。"
            return
        }
        loadingRemoteModels = true
        remoteModelsError = nil
        Task {
            do {
                let models = try await RemoteTranslator.listModels(service: service)
                await MainActor.run {
                    loadingRemoteModels = false
                    remoteModels = models
                    if models.isEmpty {
                        remoteModelsError = "\(service.displayName)にモデルが見つかりません。"
                    } else if remoteModelBinding.wrappedValue.isEmpty {
                        // 未選択なら先頭を自動選択
                        remoteModelBinding.wrappedValue = models[0]
                    }
                }
            } catch {
                await MainActor.run {
                    loadingRemoteModels = false
                    remoteModels = []
                    remoteModelsError = service == .claude
                        ? "Claudeのモデル一覧を取得できません（\(error.localizedDescription)）。APIキーを確認してください。"
                        : "\(service.displayName)に接続できません。起動しているか確認してください。"
                }
            }
        }
    }
}

/// AI変換プリセット1つ分の編集欄（名前・ショートカット・プロンプト）。
/// 3つ並べても縦に収まるよう、プロンプトは折りたたんでおく
private struct AICommitPresetEditor: View {
    private let index: Int
    @AppStorage private var name: String
    @AppStorage private var prompt: String
    @AppStorage private var hotkey: String
    @State private var expanded = false

    init(index: Int) {
        self.index = index
        let defaults = AICommitSettings.defaults[index]
        _name = AppStorage(wrappedValue: defaults.name, AICommitSettings.nameKey(index))
        _prompt = AppStorage(wrappedValue: defaults.prompt, AICommitSettings.promptKey(index))
        _hotkey = AppStorage(wrappedValue: defaults.shortcut, AICommitSettings.hotkeyKey(index))
    }

    var body: some View {
        FormSubheader("\(index + 1). \(headerName)")
            HStack {
                // ラベルを別に置く（TextFieldのタイトルにすると値が右寄せになる）
                Text("名前")
                TextField("", text: $name)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                Spacer()
            }
            AICommitShortcutField(index: index, hotkey: $hotkey)

            DisclosureGroup(isExpanded: $expanded) {
                TextEditor(text: $prompt)
                    .font(.body)
                    .frame(height: 72)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(nsColor: .separatorColor)))
                HStack(alignment: .top) {
                    Spacer()
                    Button("既定に戻す") {
                        name = AICommitSettings.defaults[index].name
                        prompt = AICommitSettings.defaults[index].prompt
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .disabled(isDefault)
                }
            } label: {
                HStack(spacing: 6) {
                    HelpLabel(
                        title: "プロンプト",
                        help: "\(AICommitSettings.textPlaceholder) と書くとその位置に未確定文字列が"
                            + "入ります（無ければプロンプトに続けて渡されます）。")
                    if !expanded {
                        Text(prompt.replacingOccurrences(of: "\n", with: " "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
    }

    private var headerName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? AICommitSettings.defaults[index].name : trimmed
    }

    private var isDefault: Bool {
        name == AICommitSettings.defaults[index].name
            && prompt == AICommitSettings.defaults[index].prompt
    }
}


/// AI変換のショートカット入力欄（"Option+Return" 形式。形式のチェックと、重なり・⌃Return の注意つき）。
/// 同じキーがほかのプリセットにあれば番号の小さいほうが、選択テキストのショートカットと同じなら
/// そちら（どのアプリでも先に受け取るグローバルショートカット）が動く
/// プライベートモードで止めている機能の行に出す注意（設定は ON のまま止まっていることを示す）
private struct PrivateModePausedNote: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "eye.slash")
            .font(.caption)
            .foregroundStyle(.orange)
    }
}

/// プライベートモードを切り替えるショートカットの入力欄。入力中に IME に届いたキーと照らし合わせる
/// （AI変換と同じくグローバルには登録しない）
private struct PrivateModeShortcutField: View {
    @AppStorage(PrivateModeSettings.shortcutKey) private var hotkey = PrivateModeSettings.defaultShortcut

    var body: some View {
        HStack {
            HelpLabel(
                title: "ショートカット",
                help: "「Ctrl+Option+P」のように、修飾キー（Cmd・Ctrl・Option・Shift）とキーを + でつないで書きます。"
                    + "Cmd・Ctrl・Optionのどれかを含めてください。irohaで入力しているときに効きます"
                    + "（入力中かどうか、ひらがな・英数のどちらかによりません）。"
                    + "切り替えると、ON/OFFのどちらになったかをカーソルの下に表示します。空にすると割り当てなしになります。")
            TextField("", text: $hotkey, prompt: Text("例: \(PrivateModeSettings.defaultShortcut)"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
            Group {
                if shortcut.isEmpty {
                    Text("なし").font(.caption).foregroundStyle(.secondary)
                } else if !shortcut.isValid {
                    Text("認識できない形式です").font(.caption).foregroundStyle(.red)
                } else if !PrivateModeSettings.isUsable(shortcut) {
                    Text("Cmd・Ctrl・Optionのどれかを含めてください").font(.caption).foregroundStyle(.red)
                } else {
                    Image(systemName: "checkmark.circle").foregroundStyle(.green)
                }
            }
            Spacer()
        }
        if let warning {
            Text(warning).font(.caption).foregroundStyle(.orange)
        }
    }

    private var shortcut: AICommitShortcut { AICommitShortcut(rawValue: hotkey) }

    private var warning: String? {
        guard PrivateModeSettings.isUsable(shortcut) else { return nil }
        if let preset = AICommitSettings.presets.first(where: { $0.shortcut.isSameKey(as: shortcut) }) {
            return "AI変換「\(preset.displayName)」と同じキーです（プライベートモードの切り替えが動きます）"
        }
        if shortcut.isSameKey(as: AICommitShortcut(rawValue: "Ctrl+.")) {
            return "句読点スタイルの切り替え（⌃.）と同じキーです（プライベートモードの切り替えが動きます）"
        }
        return nil
    }
}

/// 原稿のフォルダを切り替えるショートカットの入力欄（`DocumentNotationSettings.profileShortcut`）。
/// 決め方と効き方はプライベートモードのショートカットと同じ
private struct DocumentProfileShortcutField: View {
    @AppStorage(DocumentNotationSettings.profileShortcutKey) private var hotkey = DocumentNotationSettings.defaultProfileShortcut

    var body: some View {
        HStack {
            HelpLabel(
                title: "切り替えのショートカット",
                help: "押すたびに「使わない → 1つ目のフォルダ → 2つ目 → … → 使わない」の順に切り替わり、"
                    + "どれになったかをカーソルの下に表示します。入力メニューからも選べます。"
                    + "「Ctrl+Option+D」のように、修飾キー（Cmd・Ctrl・Option・Shift）とキーを + でつないで書きます。"
                    + "Cmd・Ctrl・Optionのどれかを含めてください。irohaで入力しているときに効きます。"
                    + "空にすると割り当てなしになります。")
            TextField("", text: $hotkey, prompt: Text("例: \(DocumentNotationSettings.defaultProfileShortcut)"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
            Group {
                if shortcut.isEmpty {
                    Text("なし").font(.caption).foregroundStyle(.secondary)
                } else if !shortcut.isValid {
                    Text("認識できない形式です").font(.caption).foregroundStyle(.red)
                } else if !PrivateModeSettings.isUsable(shortcut) {
                    Text("Cmd・Ctrl・Optionのどれかを含めてください").font(.caption).foregroundStyle(.red)
                } else {
                    Image(systemName: "checkmark.circle").foregroundStyle(.green)
                }
            }
            Spacer()
        }
        if PrivateModeSettings.isUsable(shortcut),
           let privateShortcut = PrivateModeSettings.shortcut, privateShortcut.isSameKey(as: shortcut) {
            Text("プライベートモードの切り替えと同じキーです（プライベートモードの切り替えが動きます）")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    private var shortcut: AICommitShortcut { AICommitShortcut(rawValue: hotkey) }
}

private struct AICommitShortcutField: View {
    let index: Int
    @Binding var hotkey: String
    // ほかのプリセットの欄を書き換えたときも重なりの注意を出し直すため、3つとも見張る（値は使わない）
    @AppStorage(AICommitSettings.hotkeyKey(0)) private var watch0 = ""
    @AppStorage(AICommitSettings.hotkeyKey(1)) private var watch1 = ""
    @AppStorage(AICommitSettings.hotkeyKey(2)) private var watch2 = ""

    // 入力欄の行は Form の行として直接並べる（VStack で包むと指定した幅が効かず、中身の長さで幅が変わる）
    var body: some View {
        HStack {
            Text("ショートカット")
            // labelsHidden: Form の中では空の見出しが幅を取り、入力欄が中身の長さまで縮むため
            TextField("", text: $hotkey, prompt: Text("例: Option+Return"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
            Group {
                if shortcut.isEmpty {
                    Text("なし").font(.caption).foregroundStyle(.secondary)
                } else if shortcut.isValid {
                    Image(systemName: "checkmark.circle").foregroundStyle(.green)
                } else {
                    Text("認識できない形式です").font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
        }
        ForEach(warnings, id: \.self) { warning in
            Text(warning).font(.caption).foregroundStyle(.orange)
        }
    }

    private var shortcut: AICommitShortcut { AICommitShortcut(rawValue: hotkey) }

    private var warnings: [String] {
        guard shortcut.isValid else { return [] }
        var result: [String] = []
        if let other = AICommitSettings.presets.first(where: {
            $0.index != index && $0.shortcut.isSameKey(as: shortcut)
        }) {
            let first = min(other.index, index) + 1
            result.append("\(other.index + 1). \(other.displayName) と同じキーです（\(first) 番が動きます）")
        }
        if SelectionSettings.isEnabled {
            let selectionHotkeys = SelectionSettings.presets
                .filter { $0.enabled && !$0.hotkey.isEmpty }.map(\.hotkey)
                + [SelectionSettings.onDemandHotkey]
            if selectionHotkeys.contains(where: { AICommitShortcut(rawValue: $0).isSameKey(as: shortcut) }) {
                result.append("選択テキストのショートカットと同じキーです（選択テキストのほうが動きます）")
            }
        }
        if shortcut.isControlReturn {
            result.append("⌃Returnは、テキストエディットなど多くのアプリでmacOSが右クリックメニューに使うため効きません")
        }
        return result
    }
}

/// "Ctrl+1" 形式のグローバルショートカット入力欄（形式チェック付き）
private struct HotkeyField: View {
    let label: String
    @Binding var hotkey: String

    var body: some View {
        HStack {
            Text(label)
            TextField("", text: $hotkey, prompt: Text("例: Ctrl+1"))
                .textFieldStyle(.roundedBorder)
                .frame(width: 140)
            if hotkey.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("なし").font(.caption).foregroundStyle(.secondary)
            } else if GlobalShortcut.isValid(hotkey) {
                Image(systemName: "checkmark.circle").foregroundStyle(.green)
            } else {
                Text("認識できない形式です").font(.caption).foregroundStyle(.red)
            }
            Spacer()
        }
    }
}

/// 選択テキストプリセット1つ分の編集欄（有効・名前・ショートカット・プロンプト）
private struct SelectionPresetEditor: View {
    private let index: Int
    @AppStorage(SelectionSettings.enabledKey) private var groupEnabled = false
    @AppStorage private var enabled: Bool
    @AppStorage private var name: String
    @AppStorage private var prompt: String
    @AppStorage private var hotkey: String
    @State private var expanded = false

    init(index: Int) {
        self.index = index
        let defaults = SelectionSettings.defaults[index]
        _enabled = AppStorage(wrappedValue: defaults.enabled, SelectionSettings.enabledObjectKey(index))
        _name = AppStorage(wrappedValue: defaults.name, SelectionSettings.nameKey(index))
        _prompt = AppStorage(wrappedValue: defaults.prompt, SelectionSettings.promptKey(index))
        _hotkey = AppStorage(wrappedValue: defaults.hotkey, SelectionSettings.hotkeyKey(index))
    }

    var body: some View {
        // 機能全体がOFFのときは編集もまとめて無効にする
        Group {
            FormSubheader("プリセット\(index + 1). \(headerName)")
            HStack {
                Toggle("", isOn: $enabled)
                    .labelsHidden()
                Text("名前")
                TextField("", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                Spacer()
                HotkeyField(label: "", hotkey: $hotkey)
                    .frame(width: 260)
            }

            DisclosureGroup(isExpanded: $expanded) {
                TextEditor(text: $prompt)
                    .font(.body)
                    .frame(height: 72)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(nsColor: .separatorColor)))
            } label: {
                HStack(spacing: 6) {
                    HelpLabel(
                        title: "プロンプト",
                        help: "\(AICommitSettings.textPlaceholder) と書くとその位置に選択テキストが"
                            + "入ります（無ければプロンプトに続けて渡されます）。")
                    if !expanded {
                        Text(prompt.replacingOccurrences(of: "\n", with: " "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
        }
        .disabled(!groupEnabled)
    }

    private var headerName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? SelectionSettings.defaults[index].name : trimmed
    }
}

// MARK: - モデル（かな漢字変換モデル + AIサービス）

/// ファイルのパスの表示。書き換えはさせず「ファイルを選択...」で選ぶ（手で打つ必要がなく、打ち間違えると
/// 変換できなくなるため）。選んでコピーはできる。長いパスは折り返して全部見せる。空なら既定の説明を薄く出す
private struct PathDisplay: View {
    let path: String
    let placeholder: String

    var body: some View {
        Text(path.isEmpty ? placeholder : path)
            .foregroundStyle(path.isEmpty ? .secondary : .primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ModelSettingsTab: View {
    @AppStorage("modelPath") private var modelPath = ""
    @AppStorage(InferenceBackend.userDefaultsKey) private var backend = InferenceBackend.defaultBackend.rawValue
    @AppStorage(DeveloperModeSettings.enabledKey) private var developerMode = false
    @ObservedObject private var modelDownloader = ModelDownloader.shared

    /// 推論エンジンの状態の知らせ（選んだものと動いているものが違う理由）。無ければ nil
    private var backendNotice: (text: String, isWarning: Bool)? {
        let running = IrohaInputController.engineBackend
        let path = modelPath.isEmpty ? ZenzEngine.defaultModelPath : modelPath
        if backend == InferenceBackend.mlx.rawValue {
            if !InferenceBackend.isMLXSupportedHardware {
                return ("MLX は Apple Silicon の Mac でだけ使えます。llama.cpp で動きます。", true)
            }
            if FileManager.default.fileExists(atPath: path), !MLXConversionEngine.supports(modelPath: path) {
                // 既定のまま（MLX を自分で選んでいない）なら警告にしない
                return ("MLX は T5 のモデルにだけ対応しています。このモデルは llama.cpp で動きます。",
                        InferenceBackend.isExplicitlySelected)
            }
        }
        if InferenceBackend.resolve(modelPath: path) != running {
            return ("変更は iroha の再起動後に反映されます。", false)
        }
        return nil
    }

    var body: some View {
        Form {
            Section("かな漢字変換モデル") {
                switch modelDownloader.state {
                case .downloading(let progress):
                    LabeledContent("モデルをダウンロード中") {
                        Text("\(Int(progress * 100))%").foregroundStyle(.secondary)
                    }
                case .failed(let reason):
                    Text("モデルのダウンロードに失敗しました: \(reason)（次回起動時に再試行します）")
                        .font(.caption)
                        .foregroundStyle(.red)
                default:
                    EmptyView()
                }
                LabeledContent("使用中のモデル") {
                    Text(IrohaInputController.engineModelDisplayName)
                        .foregroundStyle(.secondary)
                }
                if developerMode {
                    Picker(selection: $backend) {
                        ForEach(InferenceBackend.allCases) { Text($0.displayName).tag($0.rawValue) }
                    } label: {
                        HelpLabel(
                            title: "推論エンジン",
                            help: "モデルを動かす仕組みです。既定は MLX です（Apple シリコンの Mac）。"
                                + "MLX は T5 のモデル（iroha-kkc など）にだけ対応していて、llama.cpp より 1 回の変換が 2 割ほど速くなります"
                                + "（変換の結果はほぼ同じです）。代わりに、iroha が使うメモリは llama.cpp より多くなります。"
                                + "zenz のモデルでは MLX を選んでも llama.cpp で動きます。"
                                + "変更は iroha の再起動後に反映されます。",
                            developer: true)
                    }
                    LabeledContent {
                        Text(IrohaInputController.engineBackend.displayName)
                            .foregroundStyle(.secondary)
                    } label: {
                        HStack(spacing: 4) {
                            Text("使用中の推論エンジン")
                            DeveloperBadge()
                        }
                    }
                    if let notice = backendNotice {
                        Text(notice.text)
                            .font(.caption)
                            .foregroundStyle(notice.isWarning ? .orange : .secondary)
                    }
                    // 長いパスが切れないよう、ラベルは上に置いてパスに幅を全部使わせる
                    VStack(alignment: .leading, spacing: 4) {
                        HelpLabel(title: "モデルファイル（GGUF）のパス", help: "モデルの変更はirohaの再起動後に反映されます。", developer: true)
                        PathDisplay(path: modelPath, placeholder: ZenzEngine.defaultModelPath)
                        // 消えたモデルを指したままだと変換が一切できなくなるので、パスの下で知らせる
                        if !modelPath.isEmpty, !FileManager.default.fileExists(atPath: modelPath) {
                            Text("このパスにファイルがありません。変換できないので、モデルを選び直すか「既定に戻す」を押してください。")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    HStack {
                        Button("モデルフォルダを開く") {
                            let dir = DataDirectory.modelsURL
                            try? FileManager.default.createDirectory(
                                at: dir, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(dir)
                        }
                        Button("ファイルを選択...") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = []
                            panel.allowsOtherFileTypes = true
                            panel.canChooseDirectories = false
                            panel.directoryURL = DataDirectory.modelsURL
                            if panel.runModal() == .OK, let url = panel.url {
                                modelPath = url.path
                            }
                        }
                        Button("既定に戻す") { modelPath = "" }
                            .disabled(modelPath.isEmpty)
                    }
                    HStack(spacing: 4) {
                        Button("irohaを再起動") {
                            // 終了処理の詳細（_exitを使う理由等）はAppRestarterのコメントを参照
                            AppRestarter.restartInstalledApp()
                        }
                        DeveloperBadge()
                    }
                } else if !modelPath.isEmpty, !FileManager.default.fileExists(atPath: modelPath) {
                    // 開発者モードで指定したモデルが消えていると変換が一切できなくなるので、
                    // 開発者モードでなくても知らせて既定に戻せるようにする
                    Text("指定したモデルファイルがありません。変換できないので、既定のモデルに戻して再起動してください。")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("既定のモデルに戻してirohaを再起動") {
                        modelPath = ""
                        AppRestarter.restartInstalledApp()
                    }
                }
            }

            if developerMode {
                TrainingSection()
                BenchmarkSection()
            }

            AIServiceSection()
        }
        .formStyle(.grouped)
    }
}

// MARK: - 追加学習

/// 「自分の入力で追加学習」: 変換記録（ConversionLog）から LoRA アダプタを学習し、使うアダプタを選ぶ。
/// 学習そのものは別プロセス iroha-train（TrainingCoordinator）
private struct TrainingSection: View {
    @ObservedObject private var coordinator = TrainingCoordinator.shared
    @AppStorage(TrainingSettings.adapterPathKey) private var adapterPath = ""
    @AppStorage(ConversionLogSettings.enabledKey) private var conversionLogEnabled = false
    @AppStorage(TrainingSettings.epochsKey) private var epochs = TrainingSettings.defaultEpochs
    @AppStorage(TrainingSettings.learningRateKey) private var learningRate = TrainingSettings.defaultLearningRate

    private var basePath: String { IrohaInputController.engineModelPath }

    var body: some View {
        Section {
            if !TrainingCoordinator.isSupportedHardware {
                Text("追加学習は Apple Silicon の Mac で使えます。").foregroundStyle(.secondary)
            } else if !TrainingCoordinator.isAvailable {
                Text("学習ヘルパー（iroha-train）がこのバンドルにありません。").foregroundStyle(.secondary)
            } else {
                recordsRow
                parameterRows
                trainingRow
            }
            adapterField
        } header: {
            HelpSectionHeader(
                title: "自分の入力で追加学習",
                help: "確定した変換の記録（辞書・学習タブの「変換記録」）で、使用中のモデルに自分の文章の癖を"
                    + "追加学習します。ベースのモデルは変えず、小さなアダプタファイルを models/adapters/ に作ります。"
                    + "手順は 4 つ: ① 記録を1件ずつ今のモデルで変換し直す ② 間違えたものと正しかったものの一部を"
                    + "評価用に取り分ける ③ 残りの記録すべてで学習する ④ 評価用の記録をアダプタなし／ありで変換して"
                    + "結果を並べる。使った記録は .train.tsv / .mistakes.tsv / .correct.tsv としてアダプタの隣に残ります。"
                    + "学習は数十秒〜数分かかり、その間 GPU を使います。アダプタの変更は再起動後に反映されます。", developer: true)
        }
        .onAppear { coordinator.refreshInfo(basePath: basePath) }
        .onReceive(NotificationCenter.default.publisher(for: ConversionLog.didChangeNotification)) { _ in
            coordinator.refreshInfo(basePath: basePath)
        }
    }

    @ViewBuilder private var recordsRow: some View {
        LabeledContent("記録") {
            if let info = coordinator.info {
                Text("\(info.usableEntries) 件").foregroundStyle(.secondary)
            } else if let error = coordinator.infoError {
                Text(error).foregroundStyle(.red).font(.caption)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        // 学習の質は記録の量で決まる。足りない・少ないときは「貯めましょう」を前に出す
        if let info = coordinator.info, info.usableEntries < info.minimumRecords {
            Text("学習には \(info.minimumRecords) 件以上の記録が必要です（あと \(info.minimumRecords - info.usableEntries) 件）。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("記録が増えるほど、自分の文章に合った学習ができます。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if !conversionLogEnabled {
            Text("変換記録が OFF です。辞書・学習タブの「確定した変換を記録する」を ON にすると記録が溜まります。")
                .font(.caption)
                .foregroundStyle(.orange)
        }
        if let info = coordinator.info, !info.supported {
            Text("使用中のモデル（\(info.architecture.isEmpty ? "不明" : info.architecture)）は追加学習に対応していません"
                + "（対応: gpt2 = zenz、t5 = iroha の自作モデル）。")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private var canStart: Bool {
        guard let info = coordinator.info else { return false }
        return info.supported && info.usableEntries >= info.minimumRecords
    }

    private var isIdle: Bool {
        if case .idle = coordinator.state { return true }
        return false
    }

    /// エポック数と学習率。常に見せる（折りたたみに隠すと見つからない）。学習中は変えられない
    /// エポック数・学習率の両方の説明に付ける共通の注意
    private var parameterCaution: String {
        "どちらも増やすほど強く覚えますが、元からできていた変換が崩れることもあります。"
            + "結果の「できていた変換」が減ったら弱めてください。既定はエポック \(TrainingSettings.defaultEpochs)・学習率 "
            + "\(TrainingSettings.format(learningRate: TrainingSettings.defaultLearningRate))。"
    }

    @ViewBuilder private var parameterRows: some View {
        LabeledContent {
            HStack(spacing: 4) {
                TextField("", value: $epochs, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 56)
                    .onChange(of: epochs) { _, value in
                        epochs = min(max(value, TrainingSettings.epochsRange.lowerBound), TrainingSettings.epochsRange.upperBound)
                    }
                Stepper("", value: $epochs, in: TrainingSettings.epochsRange).labelsHidden()
            }
            .disabled(!isIdle)
        } label: {
            HelpLabel(
                title: "エポック数",
                help: "記録全体を何周学習するか（\(TrainingSettings.epochsRange.lowerBound)〜"
                    + "\(TrainingSettings.epochsRange.upperBound)）。" + parameterCaution,
                isDisabled: !isIdle)
        }
        LabeledContent {
            HStack(spacing: 4) {
                LearningRateField(learningRate: $learningRate)
                Menu("プリセット") {
                    ForEach(TrainingSettings.learningRateChoices, id: \.value) { choice in
                        Button(choice.label) { learningRate = choice.value }
                    }
                }
                .frame(width: 110)
            }
            .disabled(!isIdle)
        } label: {
            HelpLabel(
                title: "学習率",
                help: "1e-4 や 0.0001 のように入力します"
                    + "（\(TrainingSettings.format(learningRate: TrainingSettings.learningRateRange.lowerBound))"
                    + "〜\(TrainingSettings.format(learningRate: TrainingSettings.learningRateRange.upperBound))）。"
                    + parameterCaution,
                isDisabled: !isIdle)
        }
    }

    @ViewBuilder private var trainingRow: some View {
        switch coordinator.state {
        case .idle:
            Button("学習を開始") { coordinator.start(basePath: basePath) }
                .disabled(!canStart)
        case .running(let stage, let step, let progress):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    if let step, step.steps > 0 {
                        ProgressView(value: Double(step.step), total: Double(step.steps))
                    } else if let progress, progress.total > 0 {
                        ProgressView(value: Double(progress.done), total: Double(progress.total))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Button("キャンセル") { coordinator.cancel() }
                }
                Text(Self.describe(stage: stage, step: step, progress: progress))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .done(let result):
            TrainingResultView(result: result, adapterPath: $adapterPath, onClose: { coordinator.reset() })
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Text("学習に失敗しました: \(message)").font(.caption).foregroundStyle(.red)
                Button("戻る") { coordinator.reset() }
            }
        case .cancelled:
            HStack {
                Text("学習を中止しました。").foregroundStyle(.secondary)
                Button("戻る") { coordinator.reset() }
            }
        }
    }

    private static func describe(stage: String, step: TrainingStep?,
                                 progress: TrainingCoordinator.Progress?) -> String {
        switch stage {
        case "start": return "準備中…"
        case "screen":
            guard let progress else { return "① 記録を今のモデルで変換し直しています…" }
            return "① 記録を今のモデルで変換し直しています… \(progress.done)/\(progress.total) 件"
        case "evaluate": return "④ 評価用の記録をアダプタなし／ありで変換しています…"
        case "quantize": return "ベースモデルを学習用に変換中…"
        case "load": return "モデルを読み込み中…"
        case "export": return "アダプタを書き出し中…"
        default:
            guard let step else { return "③ 学習中…" }
            var text = "③ 学習中 \(step.step)/\(step.steps)"
            if step.epochs > 0 { text += "（エポック \(step.epoch)/\(step.epochs)）" }
            text += String(format: "  損失 %.3f", step.loss)
            return text
        }
    }

    @ViewBuilder private var adapterField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("使用する LoRA アダプタ（GGUF）のパス")
            PathDisplay(path: adapterPath, placeholder: "なし（ベースモデルのまま）")
        }
        HStack {
            Button("アダプタフォルダを開く") {
                let dir = TrainingCoordinator.adaptersDirectory
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                NSWorkspace.shared.open(dir)
            }
            Button("ファイルを選択...") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = []
                panel.allowsOtherFileTypes = true
                panel.canChooseDirectories = false
                panel.directoryURL = TrainingCoordinator.adaptersDirectory
                if panel.runModal() == .OK, let url = panel.url {
                    adapterPath = url.path
                }
            }
            Button("使わない") { adapterPath = "" }
                .disabled(adapterPath.isEmpty)
        }
        if adapterPath != (IrohaInputController.engineAdapterPath ?? "") {
            HStack {
                Text("アダプタの変更はirohaの再起動後に反映されます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("irohaを再起動") { AppRestarter.restartInstalledApp() }
            }
        }
    }
}

/// 学習率の入力欄。"1e-4" のような指数表記で見せ、確定時に解釈できて範囲内なら保存、だめなら元の値に戻す
private struct LearningRateField: View {
    @Binding var learningRate: Double
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 80)
            .focused($focused)
            .onAppear { text = TrainingSettings.format(learningRate: learningRate) }
            .onChange(of: learningRate) { _, value in text = TrainingSettings.format(learningRate: value) }
            .onSubmit(commit)
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
    }

    private func commit() {
        if let value = TrainingSettings.parse(learningRate: text) {
            learningRate = value
        }
        text = TrainingSettings.format(learningRate: learningRate)
    }
}

/// 学習結果: 評価用の記録をアダプタなし／ありで変換した一致数を 2 群（間違えていた変換・できていた変換）で並べる。
/// 体感では悪化の方が目立つので、効果だけでなく副作用も必ず見せる
private struct TrainingResultView: View {
    let result: TrainingResult
    @Binding var adapterPath: String
    let onClose: () -> Void

    private var elapsedText: String {
        let seconds = Int(result.elapsed.rounded())
        return seconds >= 60 ? "\(seconds / 60)分\(seconds % 60)秒" : "\(seconds)秒"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("学習が終わりました（記録 \(result.data.records) 件・\(elapsedText)）").font(.headline)
            Text("記録のうち \(result.data.trainLines) 件で学習し、"
                + "\(result.data.heldOutMistakes + result.data.heldOutCorrect) 件は学習に使わず評価用に残しました。"
                + "その評価用の記録を、アダプタなし／ありで変換して記録と一致した数を並べています。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if result.after.mistakes.total > 0 {
                scoreRow(title: "今のモデルが間違えていた記録", before: result.before.mistakes, after: result.after.mistakes,
                         help: "アダプタなしでは記録と違う変換になっていた記録。増えていれば、間違いが直った数")
            } else {
                Text("今のモデルは記録をすべて正しく変換できていたので、「間違いが直ったか」は測れません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if result.after.correct.total > 0 {
                scoreRow(title: "今のモデルが正しく変換できていた記録", before: result.before.correct, after: result.after.correct,
                         help: "アダプタなしで記録どおりに変換できていた記録（新しい方から最大 \(TrainingDataBuilder.maxHeldOutCorrect) 件）。"
                            + "減っていれば、学習で崩れた数")
            }
            if result.after.mistakes.total > 0, result.after.mistakes.total < 10 {
                Text("評価に回せた間違いが \(result.after.mistakes.total) 件と少ないので、この数値はぶれます。"
                    + "記録が溜まるほど確かになります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(URL(fileURLWithPath: result.adapter).lastPathComponent)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("このアダプタを使う") { adapterPath = result.adapter }
                    .disabled(adapterPath == result.adapter)
                Button("閉じる", action: onClose)
            }
        }
    }

    /// 「N 件   アダプタなし a 件正解 → あり b 件正解（+2）」の 1 行
    @ViewBuilder private func scoreRow(title: String, before: TrainingScore, after: TrainingScore, help: String) -> some View {
        let delta = after.exact - before.exact
        LabeledContent("\(title) \(after.total) 件") {
            HStack(spacing: 6) {
                Text("アダプタなし \(before.exact) 件正解").foregroundStyle(.secondary)
                Text("→")
                Text("あり \(after.exact) 件正解")
                Text(delta == 0 ? "変化なし" : (delta > 0 ? "+\(delta)" : "\(delta)"))
                    .foregroundStyle(delta == 0 ? .secondary : (delta > 0 ? Color.green : Color.orange))
            }
            .font(.callout)
        }
        .help(help)
    }
}

// MARK: - 情報

/// ライセンス表示の1行（名称・作者・ライセンス名と、配布元へのリンク）
private struct LicenseRow: View {
    var name: String
    var holder: String
    var license: String
    var note: String? = nil
    var url: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name).fontWeight(.medium)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(license).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Text("© \(holder)")
                if let destination = URL(string: url) {
                    Link(url, destination: destination)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// 打ち間違い訂正モデルとその学習元のライセンス（入れているときだけ出す）。
///
/// 学習元はモデルごとに違うので、アプリに焼き込まずカタログ（入れたときの記録）から取る
private struct TypoNormalizerLicenseRows: View {
    @ObservedObject private var downloader = TypoNormalizerDownloader.shared

    var body: some View {
        Group { rows }
            // 学習元を記録する前に入れたモデルは、カタログから取る（入れていなければ通信しない）
            .onAppear {
                if let installed = downloader.installed, installed.sources == nil {
                    downloader.refreshCatalogIfNeeded()
                }
            }
    }

    @ViewBuilder
    private var rows: some View {
        if let installed = downloader.installedLicense {
            LicenseRow(
                name: "打ち間違い訂正モデル（\(installed.id)）", holder: "Tetsuaki Baba",
                license: installed.license ?? "",
                url: installed.page ?? "https://github.com/TetsuakiBaba/iroha")
            ForEach(installed.sources, id: \.name) { source in
                LicenseRow(
                    name: source.name, holder: source.holder, license: source.license,
                    note: "打ち間違い訂正モデルの学習元", url: source.url)
            }
            if !installed.sources.isEmpty {
                Text("学習元のデータは、文への分割・読みの付与など加工して学習に使っています。"
                    + "データそのものはアプリにもモデルにも含めていません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 入れている評価セット（変換のベンチマーク）の出典とライセンス（入れているときだけ出す）。入れたときの記録から取る
private struct BenchmarkLicenseRows: View {
    @ObservedObject private var coordinator = BenchmarkCoordinator.shared

    var body: some View {
        Group {
            ForEach(coordinator.installed) { record in
                LicenseRow(
                    name: record.name, holder: "Tetsuaki Baba", license: record.license,
                    note: "変換のベンチマークの評価セット", url: "https://github.com/TetsuakiBaba/iroha")
                ForEach(record.sources, id: \.self) { source in
                    LicenseRow(
                        name: source.name, holder: source.holder, license: source.license,
                        note: "\(record.name) の出典", url: source.url)
                }
            }
            if !coordinator.installed.isEmpty {
                Text("評価セットは、出典の文を文に分け、読みを付けるなど加工して作っています。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { coordinator.refresh() }
    }
}

/// 入れている専門辞書の出典とライセンス（入れているときだけ出す）。入れたときの記録から取る
private struct TermDictionaryLicenseRows: View {
    @ObservedObject private var downloader = TermDictionaryDownloader.shared

    var body: some View {
        let sources = downloader.installedSources
        ForEach(sources, id: \.source) { item in
            LicenseRow(
                name: item.source.name, holder: item.source.holder, license: item.source.license,
                note: "専門辞書（\(item.dictionaries.joined(separator: "・"))）", url: item.source.url)
            if let licenseURL = item.source.licenseURL, let destination = URL(string: licenseURL) {
                HStack(spacing: 4) {
                    Text("ライセンス文書:")
                    Link(licenseURL, destination: destination).lineLimit(1).truncationMode(.middle)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        if !sources.isEmpty {
            Text("専門辞書は、元データから読みをひらがなにそろえ、重複を除くなど加工して作っています。"
                + "加工した辞書も元データと同じライセンスで配布しています。内容の正確さは保証しません。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// データの保存場所（設定 > 情報）。iCloud Drive / Dropbox のフォルダを指定して他のMacと共有する
private struct DataDirectorySection: View {
    @State private var pendingURL: URL?
    @State private var errorMessage: String?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("フォルダ")
                Text(DataDirectorySettings.displayPath)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            HStack {
                Button("フォルダを変更...") { chooseFolder() }
                Button("既定の場所に戻す") { pendingURL = DataDirectory.defaultURL }
                    .disabled(DataDirectory.isDefault)
                Button("Finderで開く") {
                    try? FileManager.default.createDirectory(
                        at: DataDirectory.url, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(DataDirectory.url)
                }
            }
        } header: {
            HelpSectionHeader(
                title: "データの保存場所",
                help: "ユーザ辞書・変換ルール・学習・変換記録・変換モデル・設定をこのフォルダに保存します。"
                    + "iCloud DriveやDropboxのフォルダを指定すると、複数のMacで同じデータを共有できます。"
                    + "変更するとirohaが再起動します。")
        }
        .alert(
            "データの保存場所を変更しますか？",
            isPresented: Binding(get: { pendingURL != nil }, set: { if !$0 { pendingURL = nil } }),
            presenting: pendingURL
        ) { url in
            Button("今のデータをコピーして変更") { apply(url, copyExisting: true) }
            Button("コピーせずに変更") { apply(url, copyExisting: false) }
            Button("キャンセル", role: .cancel) {}
        } message: { url in
            let path = (url.path as NSString).abbreviatingWithTildeInPath
            if DataDirectorySettings.hasExistingData(at: url) {
                Text("\(path)\n\nこのフォルダには既にirohaのデータがあります。"
                     + "「コピーして変更」では、そこに無いファイルだけを今の場所からコピーします"
                     + "（既にあるファイルは上書きしません）。変更後にirohaを再起動します。")
            } else {
                Text("\(path)\n\n変更後にirohaを再起動します。")
            }
        }
        .alert("保存場所を変更できませんでした", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "このフォルダを使う"
        panel.message = "irohaのデータを保存するフォルダを選んでください（例: iCloud DriveやDropboxの中の「iroha」フォルダ）"
        panel.directoryURL = DataDirectory.url
        panel.level = .modalPanel
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.standardizedFileURL.path != DataDirectory.url.standardizedFileURL.path else { return }
        pendingURL = url
    }

    private func apply(_ url: URL, copyExisting: Bool) {
        do {
            try DataDirectorySettings.change(to: url, copyExisting: copyExisting)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        // 終了処理の詳細（_exitを使う理由等）はAppRestarterのコメントを参照
        AppRestarter.restartInstalledApp()
    }
}

private struct AboutSettingsTab: View {
    @AppStorage("autoUpdateCheck") private var autoUpdateCheck = true
    @AppStorage(DeveloperOverlaySettings.enabledKey) private var developerOverlay = false
    @AppStorage(AccelerometerSettings.enabledKey) private var accelerometer = false
    @AppStorage(DeveloperModeSettings.enabledKey) private var developerMode = false
    @State private var showingUninstallConfirm = false
    @ObservedObject private var virtualMic = IrohaVirtualMic.shared
    @State private var removesVirtualMic = true
    /// 仮想マイクを取り除けず、アンインストールを止めた
    @State private var uninstallStopped = false

    var body: some View {
        Form {
            Section("アップデート") {
                Toggle("自動でアップデートを確認", isOn: $autoUpdateCheck)
                HStack {
                    Button("今すぐ確認") {
                        Task { await UpdateChecker.shared.checkAndPresent() }
                    }
                    Spacer()
                    if let last = UserDefaults.standard.object(forKey: "lastUpdateCheckDate") as? Date {
                        Text("前回の確認: \(last.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("iroha") {
                LabeledContent("バージョン") {
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                }
            }

            DataDirectorySection()

            Section("ライセンス") {
                LicenseRow(
                    name: "iroha", holder: "Tetsuaki Baba", license: "MIT License",
                    url: "https://github.com/TetsuakiBaba/iroha")
                LicenseRow(
                    name: "iroha-kkc-v1", holder: "Tetsuaki Baba", license: "CC BY-SA 4.0",
                    note: "既定の変換モデル",
                    url: "https://github.com/TetsuakiBaba/iroha/releases/tag/iroha-kkc-v1")
                LicenseRow(
                    name: "zenz-v2.5-dataset", holder: "Keita Miwa", license: "CC BY-SA 4.0",
                    note: "既定の変換モデルの学習元",
                    url: "https://huggingface.co/datasets/Miwa-Keita/zenz-v2.5-dataset")
                LicenseRow(
                    name: "llama.cpp", holder: "ggml-org", license: "MIT License",
                    note: "変換モデルの推論エンジン",
                    url: "https://github.com/ggml-org/llama.cpp")
                LicenseRow(
                    name: "MLX Swift", holder: "ml-explore", license: "MIT License",
                    note: "変換モデルの推論エンジン（Apple シリコンの既定）",
                    url: "https://github.com/ml-explore/mlx-swift")
                LicenseRow(
                    name: "swift-numerics", holder: "Apple", license: "Apache License 2.0",
                    note: "MLX Swiftの依存",
                    url: "https://github.com/apple/swift-numerics")
                LicenseRow(
                    name: "AzooKeyKanaKanjiConverter", holder: "ensan (azooKey)", license: "MIT License",
                    note: "候補ウィンドウの辞書ラティス",
                    url: "https://github.com/azooKey/AzooKeyKanaKanjiConverter")
                LicenseRow(
                    name: "azooKey_dictionary_storage", holder: "azooKey", license: "Apache License 2.0",
                    note: "辞書データ",
                    url: "https://github.com/azooKey/azooKey_dictionary_storage")
                LicenseRow(
                    name: "Mozc", holder: "Google Inc.", license: "BSD 3-Clause License",
                    note: "記号・顔文字・絵文字のデータ",
                    url: "https://github.com/google/mozc")
                LicenseRow(
                    name: "swift-algorithms / swift-collections / swift-tokenizers",
                    holder: "Apple, ensan", license: "Apache License 2.0",
                    note: "AzooKeyKanaKanjiConverterの依存",
                    url: "https://github.com/apple/swift-collections")
                LicenseRow(
                    name: "Tsukimi Rounded", holder: "Takashi Funayama",
                    license: "SIL Open Font License 1.1",
                    note: "アプリアイコン・メニューバーアイコンの書体",
                    url: "https://fonts.google.com/specimen/Tsukimi+Rounded")
                TypoNormalizerLicenseRows()
                TermDictionaryLicenseRows()
                BenchmarkLicenseRows()
            }

            Section("開発者向け") {
                HelpToggle(
                    title: "開発者モード", isOn: $developerMode,
                    help: "ONにすると、細かな調整や開発者向けの項目を設定画面に表示します"
                        + "（入力: アプリの文章を文脈に使う・打ち間違いの訂正の訂正モデル／休止時間／最低文字数／確信の強さ・"
                        + "区切り記号で英字を入力・タップ入力（加速度センサを利用するとき）・AIで直す・「こえ」モードの認識結果を記録する・専用デバイス、"
                        + "辞書・学習: 自分の原稿に合わせる・記号・顔文字・絵文字を候補に出す、"
                        + "選択テキスト: 除外するアプリ、モデル: 推論エンジン・モデルファイルの指定・irohaを再起動・"
                        + "自分の入力で追加学習・変換のベンチマーク、情報: 推論の時間の表示・加速度センサを利用する）。"
                        + "開発者モードの項目には、項目名の右に紫色の「開発者」の印を付けています。"
                        + "見出しに印があるものは、その節全体が開発者モードの項目です。"
                        + "OFFにしても項目が見えなくなるだけで、変えた設定はそのまま効きます"
                        + "（推論の時間の表示だけは止まります）。この設定は他のMacと同期しません。")
                if developerMode {
                    HStack(spacing: 4) {
                        DeveloperBadge()
                        Text("の付いた項目と節は、開発者モードのときだけ表示します")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HelpToggle(
                        title: "推論にかかった時間と左文脈をカーソルの右下に表示する", isOn: $developerOverlay,
                        help: "開発者向けの表示です。入力を始めたときに、カーソルの左の文字をアプリから読めたか"
                            + "（読めなければその理由と、代わりに使う確定済みの文字列）を出します。"
                            + "あわせて、カーソルのある要素からテキストを何文字取れるか（文字数だけで、中身は出しません）と、"
                            + "入力の始めの処理にかかった時間を出します。"
                            + "かな漢字変換と打ち間違いの訂正を実行するたびに、かかった時間を出します。"
                            + "「全体」は変換を頼んでから結果が返るまで、「NN」はそのうちニューラルネットの計算だけの時間です"
                            + "（差は辞書・学習の処理と、先に走っている推論の待ち時間）。"
                            + "「取り消し」は、前の表示のあと次の入力で打ち切った変換の数です。この設定は他のMacと同期しません。",
                        developer: true)
                    // センサのない Mac では「（利用不可）」を付け、OFF のまま操作できなくする
                    let sensorPresent = KeystrokeAccelerometer.isSensorPresent
                    HelpToggle(
                        title: sensorPresent ? "加速度センサを利用する" : "加速度センサを利用する（利用不可）",
                        isOn: Binding(
                            get: { sensorPresent && accelerometer },
                            set: { accelerometer = $0 }),
                        help: "試験的な機能です。MacBook（M2 以降）に内蔵されている加速度センサの値を読みます。"
                            + "ONにすると、入力タブに「タップ入力」が出ます。"
                            + "上の推論の時間の表示もONなら、直近2秒ぶんの本体の揺れをその下にグラフで出します"
                            + "（縦軸は重力と本体の傾きを引いた揺れの大きさで、キーを押した時刻に赤い縦線を引きます。"
                            + "外付けのキーボードで打ったキーは本体が揺れないので出ません）。"
                            + "センサのない Mac では「（利用不可）」と出て、ONにできません。"
                            + "センサは Apple が公開していない方法で読むので、macOS の更新で使えなくなることがあります。"
                            + "ONの間はセンサを動かし続けます。この設定は他のMacと同期しません。",
                        isDisabled: !sensorPresent, developer: true)
                }
            }

            Section("アンインストール") {
                if virtualMic.installation != .none {
                    HelpToggle(
                        title: "仮想マイク「iroha mic」も取り除く", isOn: $removesVirtualMic,
                        help: "ほかのアプリのマイクとして使うために入れた仮想マイクも、irohaと一緒に取り除きます。"
                            + "管理者のパスワードが要り、鳴っている音・通話・録音が一度途切れます。"
                            + "OFFにすると、声の流れないマイクとして、ほかのアプリの一覧に残ります。")
                }
                HStack(spacing: 4) {
                    Button("irohaをアンインストール...", role: .destructive) {
                        showingUninstallConfirm = true
                    }
                    HelpButton("入力ソースの一覧からirohaを外し、アプリ本体を削除して終了します。")
                }
                .disabled(virtualMic.isChanging)
                if uninstallStopped, let message = virtualMic.errorMessage {
                    Text("仮想マイクを取り除けなかったので、アンインストールしていません。\(message)")
                        .font(.caption).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .alert("irohaをアンインストールしますか？", isPresented: $showingUninstallConfirm) {
            Button("アプリのみ削除", role: .destructive) {
                uninstall(purgeData: false)
            }
            Button("データも含めて削除", role: .destructive) {
                uninstall(purgeData: true)
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("入力ソースからirohaを外し、~/Library/Input Methods/iroha.app を削除して"
                + "終了します。「データも含めて削除」を選ぶと、ユーザ辞書・変換ルール・学習・"
                + "変換記録・変換モデル・設定・APIキーも削除します。"
                + (virtualMic.installation == .none ? ""
                    : removesVirtualMic
                        ? "\n\n先に仮想マイク「iroha mic」を取り除きます。管理者のパスワードが要ります。"
                        : "\n\n仮想マイク「iroha mic」は残ります。"))
        }
        .onAppear { virtualMic.refreshInstallation() }
    }

    /// 仮想マイクを取り除くのはアプリを消す前（消したあとは手段が無い）。パスワードのダイアログでキャンセルしたとき・
    /// 失敗したときは、何も消さずに止める
    private func uninstall(purgeData: Bool) {
        guard virtualMic.installation != .none, removesVirtualMic else {
            Uninstaller.run(purgeData: purgeData)
        }
        virtualMic.remove { removed in
            if removed { Uninstaller.run(purgeData: purgeData) }
            uninstallStopped = true
        }
    }
}
