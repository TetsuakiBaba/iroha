#pragma once
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace iroha {

// ローマ字入力を逐次ひらがなに変換する合成器。
// 移植元: macos/Sources/IrohaCore/RomajiComposer.swift（挙動互換を維持すること）
// MS-IME/mozc互換の規則:
//   - 「nn」「n'」→「ん」、「n」+子音 →「ん」+子音
//   - 同一子音の連続 →「っ」（tch も「っ」+ ch）
//   - 対応しない文字はそのまま通す
class RomajiComposer {
public:
    // comma/period: 「,」「.」キーで入力する文字（既定は「、」「。」）
    explicit RomajiComposer(std::u32string comma = U"、", std::u32string period = U"。");

    void Input(char32_t character);
    void Input(const std::u32string& text);

    // 未解決のローマ字にこの文字を足すと、通常の入力では合成器に渡らない文字で終わるキー
    // （「z」+ スペース、「z」+ Shift+L）がちょうど完成するか。
    // 大文字は大文字を区別する表だけを見る（「z」+ Shift+H を「zh」とみなして ← にしない）
    bool CompletesKey(char32_t character) const;

    // 表示上の末尾1文字を削除する
    void DeleteBackward();

    // 未解決の末尾を確定する（"n" → "ん"、それ以外はそのまま残す）
    void Flush();

    void Clear();

    // 確定済みかなの先頭に文字列を挿入する（固定表示を解除して読みに戻すときに使う）。
    // 挿入したかなは打鍵列と対応しないので Raw は使えなくなる
    void PrependText(const std::u32string& kana);
    // 確定済みかなを丸ごと置き換える（文節の打ち直しを終えたときなど）。Raw は使えなくなる
    void ReplaceText(const std::u32string& kana);

    // 画面表示用の未確定文字列（かな + 未解決ローマ字）
    std::u32string Display() const { return text_ + pending_; }
    bool Empty() const { return text_.empty() && pending_.empty(); }

    // 確定済みのかな文字列
    const std::u32string& Text() const { return text_; }
    // 未解決のローマ字（例: "ky" の状態）
    const std::u32string& Pending() const { return pending_; }
    // 打鍵されたままの文字列（F9/F10の英数変換用）
    const std::u32string& Raw() const { return raw_; }
    // rawが表示内容と対応しているか（かな部分を削除するとずれるためfalseになる）
    bool RawIsReliable() const { return rawIsReliable_; }

private:
    void Resolve();
    void ForceResolveHead();
    // text_ の末尾に足し、足した文字の印を付ける
    void AppendText(const std::u32string& string, bool literal = false);
    // 未解決のローマ字が無いところへ character を打ったとき、text_ の末尾にある英字のまま出した文字と
    // つなげるとローマ字（の途中）になるなら、その文字を未解決のローマ字に戻す。
    // 「tes」+「t」で「s」が英字のまま出たあと、Backspace で「t」を消して「u」を打つと「す」になる。
    // 「てsと」から「と」を消して「u」を打ったときも同じ（issue #4）
    void RejoinLiteralTail(char32_t character);

    std::u32string text_;
    // text_ の 1 文字ごとに、どのローマ字にもならず英字のまま出した文字か（text_ と同じ長さ）。
    // あとの打鍵（Backspace のあとの母音）とつなげ直す対象を見分ける（issue #4、2026-12-01）
    std::vector<bool> literalMarks_;
    std::u32string pending_;
    std::u32string raw_;
    bool rawIsReliable_ = true;

    // 変換テーブル（句読点スタイルを反映したもの）
    std::unordered_map<std::u32string, std::u32string> table_;
};

} // namespace iroha
