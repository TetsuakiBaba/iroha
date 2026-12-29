import AppKit
import Carbon
import Foundation
import IrohaCore

/// アプリ内アンインストール（設定 > 情報 のボタンから呼ぶ）。
/// 入力ソースの選択を英数キーボードへ移してからirohaを入力ソース一覧から無効化し、
/// ~/Library/Input Methods/iroha.app を削除してプロセスを終了する。
/// アクセシビリティ権限の項目だけはAPIで消せないため、案内にとどめる。
enum Uninstaller {

    /// 実行して戻らない（完了・失敗いずれも案内を出してプロセスを終了する）
    static func run(purgeData: Bool) -> Never {
        // 終了の記録（データを消す前に書く。消す場合はログも一緒に消える）
        LaunchLogger.recordExit(reason: "uninstall")

        // 1. 選択中の入力ソースがirohaのままだとシステムが再起動を試みるので、
        //    先にABCキーボードへ切り替えて選択を外す
        selectABCKeyboard()

        // 2. 入力ソース一覧（システム設定で「+」した項目）からirohaを外す
        disableIrohaInputSources()

        // 3. データの削除（任意）: モデル・ユーザ辞書・学習・設定・APIキー。
        //    保存場所をiCloud/Dropbox等に変えている場合、そのフォルダは他のMacと共有中
        //    なので消さない（既定の場所だけ消す）
        let sharedDataPath = DataDirectory.isDefault ? nil : DataDirectory.url.path
        // 専門辞書を辞書ラティス用に書き出したもの（キャッシュ。入れた辞書から作り直せる）は常に消す
        try? FileManager.default.removeItem(at: TermDictionaryStore.defaultCacheURL)
        if purgeData {
            try? FileManager.default.removeItem(at: DataDirectory.defaultURL)
            SecretStore.set("", for: RemoteTranslator.openAIKeyAccount)
            SecretStore.set("", for: RemoteTranslator.claudeKeyAccount)
            SecretStore.waitForWrites()
            if let bundleId = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: bundleId)
            }
        }

        // 4. 本体の削除（実行中でもバンドルは削除できる。ロード済みのコードはそのまま動く）
        var removeError: Error?
        do {
            try FileManager.default.removeItem(at: SelfInstaller.installedURL)
        } catch {
            removeError = error
        }

        // 5. 案内を出して終了。exit()でなく_exit()なのはAppRestarterと同じ理由
        //    （ggmlのC++静的デストラクタがMetal解放でabortすることがある）
        let alert = NSAlert()
        if let removeError {
            alert.alertStyle = .warning
            alert.messageText = "アンインストールに失敗しました"
            alert.informativeText = "\(removeError.localizedDescription)\n\n手動で"
                + " ~/Library/Input Methods/iroha.app を削除してください。"
        } else {
            alert.messageText = "irohaをアンインストールしました"
            let dataPath = (DataDirectory.url.path as NSString).abbreviatingWithTildeInPath
            var dataNote: String
            if purgeData {
                dataNote = "アプリとデータ（ユーザ辞書・学習・変換モデル・設定）を削除しました。"
                if sharedDataPath != nil {
                    dataNote += "\n共有フォルダ \(dataPath) のデータは他のMacで使われている可能性があるため残しています。"
                }
            } else {
                dataNote = "アプリを削除しました。ユーザ辞書・学習・変換モデル・設定は \(dataPath) に残っています。"
            }
            alert.informativeText = dataNote
                + "\n\n「システム設定 > プライバシーとセキュリティ > アクセシビリティ」の"
                + " iroha の項目は、必要に応じて手動で削除してください。"
                + (IrohaVirtualMic.isInstalled
                    ? "\n\n仮想マイク「iroha mic」は残っています。不要になったら \(IrohaVirtualMic.installedPath) を"
                        + "削除して、Macを再起動してください。" : "")
        }
        alert.window.level = .modalPanel  // LSBackgroundOnlyでも前面に出す
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        _exit(0)
    }

    /// ABC（英数）キーボードを選択して、irohaが選択中でない状態にする
    private static func selectABCKeyboard() {
        let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.ABC"]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, true)?
            .takeRetainedValue() as? [TISInputSource],
            let abc = list.first else { return }
        TISEnableInputSource(abc)  // 無効化されていた場合に備える
        TISSelectInputSource(abc)
    }

    /// irohaの入力ソース（日本語・英字）をすべて無効化する。
    /// システム設定 > キーボード > 入力ソース から「−」で外すのと同じ効果
    private static func disableIrohaInputSources() {
        guard let bundleId = Bundle.main.bundleIdentifier else { return }
        let filter = [kTISPropertyBundleID as String: bundleId]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, true)?
            .takeRetainedValue() as? [TISInputSource] else { return }
        for source in list {
            TISDisableInputSource(source)
        }
    }
}
