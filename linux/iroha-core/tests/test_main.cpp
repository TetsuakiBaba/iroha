// iroha-coreの単体テスト。
// 移植元: macos/Tests/IrohaCoreTests/（テストケースは1対1で対応させること）
#include <cstdio>
#include <filesystem>
#include <unistd.h>
#include <string>
#include <utility>
#include <vector>

#include "iroha/config.h"
#include "iroha/kana.h"
#include "iroha/kana_type_keys.h"
#include "iroha/reading_aligner.h"
#include "iroha/reading_constraint.h"
#include "iroha/romaji_composer.h"
#include "iroha/unicode.h"

namespace {

int g_failures = 0;
int g_checks = 0;

void ExpectEq(const std::u32string& actual, const std::u32string& expected,
              const char* file, int line) {
    ++g_checks;
    if (actual != expected) {
        ++g_failures;
        std::printf("FAIL %s:%d\n  expected: %s\n  actual:   %s\n", file, line,
                    iroha::Utf32ToUtf8(expected).c_str(),
                    iroha::Utf32ToUtf8(actual).c_str());
    }
}

void ExpectTrue(bool condition, const char* expr, const char* file, int line) {
    ++g_checks;
    if (!condition) {
        ++g_failures;
        std::printf("FAIL %s:%d\n  expected true: %s\n", file, line, expr);
    }
}

#define EXPECT_EQ(actual, expected) ExpectEq((actual), (expected), __FILE__, __LINE__)
#define EXPECT_TRUE(cond) ExpectTrue((cond), #cond, __FILE__, __LINE__)

std::u32string Compose(const std::u32string& input, bool flush = false) {
    iroha::RomajiComposer composer;
    composer.Input(input);
    if (flush) composer.Flush();
    return composer.Display();
}

void TestBasicGojuon() {
    EXPECT_EQ(Compose(U"aiueo"), U"あいうえお");
    EXPECT_EQ(Compose(U"kakikukeko"), U"かきくけこ");
    EXPECT_EQ(Compose(U"sashisuseso"), U"さしすせそ");
    EXPECT_EQ(Compose(U"tachitsuteto"), U"たちつてと");
    EXPECT_EQ(Compose(U"naninuneno"), U"なにぬねの");
    EXPECT_EQ(Compose(U"hahifuheho"), U"はひふへほ");
    EXPECT_EQ(Compose(U"mamimumemo"), U"まみむめも");
    EXPECT_EQ(Compose(U"yayuyo"), U"やゆよ");
    EXPECT_EQ(Compose(U"rarirurero"), U"らりるれろ");
    EXPECT_EQ(Compose(U"wawo"), U"わを");
}

void TestDakutenHandakuten() {
    EXPECT_EQ(Compose(U"gagigugego"), U"がぎぐげご");
    EXPECT_EQ(Compose(U"zajizuzezo"), U"ざじずぜぞ");
    EXPECT_EQ(Compose(U"dadedo"), U"だでど");
    EXPECT_EQ(Compose(U"babibubebo"), U"ばびぶべぼ");
    EXPECT_EQ(Compose(U"papipupepo"), U"ぱぴぷぺぽ");
}

void TestYouon() {
    EXPECT_EQ(Compose(U"kyakyukyo"), U"きゃきゅきょ");
    EXPECT_EQ(Compose(U"shashusho"), U"しゃしゅしょ");
    EXPECT_EQ(Compose(U"chachucho"), U"ちゃちゅちょ");
    EXPECT_EQ(Compose(U"cyacyucyo"), U"ちゃちゅちょ");
    EXPECT_EQ(Compose(U"jajujo"), U"じゃじゅじょ");
    EXPECT_EQ(Compose(U"ryaryuryo"), U"りゃりゅりょ");
}

// Google日本語入力（Mozc の romanji-hiragana.tsv）にあって iroha に無かった綴り（2026-11-24 に照合して足した。macOS版 40e2c45）
void TestGoogleJapaneseInputSpellings() {
    const std::vector<std::pair<std::u32string, std::u32string>> expected = {
        {U"cya", U"ちゃ"},
        {U"cyi", U"ちぃ"},
        {U"cyu", U"ちゅ"},
        {U"cye", U"ちぇ"},
        {U"cyo", U"ちょ"},
        {U"xn", U"ん"},
        {U"lyi", U"ぃ"},
        {U"xyi", U"ぃ"},
        {U"lye", U"ぇ"},
        {U"xye", U"ぇ"},
        {U"lka", U"ヵ"},
        {U"lke", U"ヶ"},
        {U"xtsu", U"っ"},
        {U"vya", U"ゔゃ"},
        {U"vyi", U"ゔぃ"},
        {U"vyu", U"ゔゅ"},
        {U"vye", U"ゔぇ"},
        {U"vyo", U"ゔょ"},
        {U"hwa", U"ふぁ"},
        {U"hwi", U"ふぃ"},
        {U"hwe", U"ふぇ"},
        {U"hwo", U"ふぉ"},
        {U"hwyu", U"ふゅ"},
        {U"gyi", U"ぎぃ"},
        {U"gye", U"ぎぇ"},
        {U"dyi", U"ぢぃ"},
        {U"dye", U"ぢぇ"},
        {U"hyi", U"ひぃ"},
        {U"hye", U"ひぇ"},
        {U"byi", U"びぃ"},
        {U"bye", U"びぇ"},
        {U"pyi", U"ぴぃ"},
        {U"pye", U"ぴぇ"},
        {U"myi", U"みぃ"},
        {U"mye", U"みぇ"},
        {U"ryi", U"りぃ"},
        {U"rye", U"りぇ"},
        {U"jyi", U"じぃ"},
        {U"jye", U"じぇ"},
        {U"twa", U"とぁ"},
        {U"twi", U"とぃ"},
        {U"twe", U"とぇ"},
        {U"two", U"とぉ"},
        {U"dwa", U"どぁ"},
        {U"dwi", U"どぃ"},
        {U"dwe", U"どぇ"},
        {U"dwo", U"どぉ"},
        {U"kwa", U"くぁ"},
        {U"kwi", U"くぃ"},
        {U"kwu", U"くぅ"},
        {U"kwe", U"くぇ"},
        {U"kwo", U"くぉ"},
        {U"gwa", U"ぐぁ"},
        {U"gwi", U"ぐぃ"},
        {U"gwu", U"ぐぅ"},
        {U"gwe", U"ぐぇ"},
        {U"gwo", U"ぐぉ"},
        {U"swa", U"すぁ"},
        {U"swi", U"すぃ"},
        {U"swu", U"すぅ"},
        {U"swe", U"すぇ"},
        {U"swo", U"すぉ"},
        {U"zwa", U"ずぁ"},
        {U"zwi", U"ずぃ"},
        {U"zwu", U"ずぅ"},
        {U"zwe", U"ずぇ"},
        {U"zwo", U"ずぉ"},
        {U"t'i", U"てぃ"},
        {U"t'yu", U"てゅ"},
        {U"d'i", U"でぃ"},
        {U"d'yu", U"でゅ"},
        {U"t'u", U"とぅ"},
        {U"d'u", U"どぅ"},
        {U"wyi", U"ゐ"},
        {U"wye", U"ゑ"},
        {U"whu", U"う"},
    };
    EXPECT_TRUE(expected.size() == 76);
    for (const auto& [romaji, kana] : expected) {
        EXPECT_EQ(Compose(romaji), kana);
    }
}

// 足した綴りの頭だけを打ったときは、足す前と同じ結果になる
void TestPartialNewSpellingsKeepPreviousResult() {
    EXPECT_EQ(Compose(U"t'a"), U"t'あ");
    EXPECT_EQ(Compose(U"d'a"), U"d'あ");
    EXPECT_EQ(Compose(U"kwyo"), U"kwよ");
    EXPECT_EQ(Compose(U"hwya"), U"hwや");
    EXPECT_EQ(Compose(U"xnn"), U"んn");
    EXPECT_EQ(Compose(U"kkwa"), U"っくぁ");
}

// 打ち間違いで英字のまま出た子音は、Backspace のあとに打った母音とつながる（issue #4。macOS版 testLiteralConsonantRejoinsAfterBackspace）
void TestLiteralConsonantRejoinsAfterBackspace() {
    iroha::RomajiComposer composer;
    composer.Input(U"test");
    EXPECT_EQ(composer.Display(), U"てst");
    composer.DeleteBackward();
    EXPECT_EQ(composer.Display(), U"てs");
    composer.Input(U"uto");
    EXPECT_EQ(composer.Display(), U"てすと");

    // 母音を打ってから気づき、かなを消して打ち直したときも同じ
    iroha::RomajiComposer late;
    late.Input(U"testo");
    EXPECT_EQ(late.Display(), U"てsと");
    late.DeleteBackward();
    late.Input(U"uto");
    EXPECT_EQ(late.Display(), U"てすと");

    // つなげた先がまだローマ字の途中なら、次の打鍵を待つ（「sh」→「し」）
    iroha::RomajiComposer prefix;
    prefix.Input(U"test");
    prefix.DeleteBackward();
    prefix.Input(U"hi");
    EXPECT_EQ(prefix.Display(), U"てし");

    // 英字のまま出した文字を Backspace で消せる
    iroha::RomajiComposer erase;
    erase.Input(U"test");
    erase.DeleteBackward();
    erase.DeleteBackward();
    EXPECT_EQ(erase.Display(), U"て");
}

// つなげてもローマ字にならないとき・Backspace を挟まないときは、これまでどおり英字のまま
// （macOS版 testLiteralConsonantStaysWhenItCannotJoin）
void TestLiteralConsonantStaysWhenItCannotJoin() {
    EXPECT_EQ(Compose(U"kgba"), U"kgば");
    iroha::RomajiComposer composer;
    composer.Input(U"test");
    composer.DeleteBackward();
    composer.Input(U"1");
    EXPECT_EQ(composer.Display(), U"てs1");
    // 確定（Flush）したあとはつなげ直さない
    iroha::RomajiComposer flushed;
    flushed.Input(U"tes");
    flushed.Flush();
    flushed.Input(U"u");
    EXPECT_EQ(flushed.Display(), U"てsう");
    // 先頭に戻したかな（PrependText）・置き換えた読み（ReplaceText）の英字はつなげない
    iroha::RomajiComposer prepended;
    prepended.PrependText(U"abs");
    prepended.Input(U"u");
    EXPECT_EQ(prepended.Display(), U"absう");
}

void TestSokuon() {
    EXPECT_EQ(Compose(U"katta"), U"かった");
    EXPECT_EQ(Compose(U"kippu"), U"きっぷ");
    EXPECT_EQ(Compose(U"zasshi"), U"ざっし");
    EXPECT_EQ(Compose(U"matcha"), U"まっちゃ");
    EXPECT_EQ(Compose(U"maccya"), U"まっちゃ");
    EXPECT_EQ(Compose(U"ltu"), U"っ");
    EXPECT_EQ(Compose(U"xtu"), U"っ");
}

void TestHatsuon() {
    // nn は「ん」（両方消費）
    EXPECT_EQ(Compose(U"kanni"), U"かんい");
    // n + 子音 → ん
    EXPECT_EQ(Compose(U"kanji"), U"かんじ");
    EXPECT_EQ(Compose(U"sinbun"), U"しんぶn");
    EXPECT_EQ(Compose(U"sinbun", true), U"しんぶん");
    // n' → ん
    EXPECT_EQ(Compose(U"kin'en", true), U"きんえん");
    // 単独 n は次入力待ち、flushで確定
    EXPECT_EQ(Compose(U"n"), U"n");
    EXPECT_EQ(Compose(U"n", true), U"ん");
    // n + 母音は な行
    EXPECT_EQ(Compose(U"nano"), U"なの");
}

void TestSmallVowels() {
    EXPECT_EQ(Compose(U"la"), U"ぁ");
    EXPECT_EQ(Compose(U"xyaxyuxyo"), U"ゃゅょ");
    EXPECT_EQ(Compose(U"fasi"), U"ふぁし");
    EXPECT_EQ(Compose(U"thi"), U"てぃ");
    EXPECT_EQ(Compose(U"dhi"), U"でぃ");
    EXPECT_EQ(Compose(U"vaiorin"), U"ゔぁいおりn");
}

// 文字の種類を変える Control のキーの系列（macOS版 KanaTypeKeysTests）
void TestKanaTypeKeys() {
    using iroha::KanaTypeConversion;
    using iroha::KanaTypeConversionForControlKey;
    using iroha::KanaTypeKeyStyle;
    const auto is = [](KanaTypeKeyStyle style, char32_t key, KanaTypeConversion expected) {
        const auto conversion = KanaTypeConversionForControlKey(style, key);
        return conversion && *conversion == expected;
    };
    const auto none = [](KanaTypeKeyStyle style, char32_t key) {
        return !KanaTypeConversionForControlKey(style, key).has_value();
    };
    // Windows
    EXPECT_TRUE(is(KanaTypeKeyStyle::Windows, U'u', KanaTypeConversion::Hiragana));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Windows, U'i', KanaTypeConversion::Katakana));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Windows, U'o', KanaTypeConversion::HalfWidthKatakana));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Windows, U'p', KanaTypeConversion::FullWidthAlphanumeric));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Windows, U't', KanaTypeConversion::HalfWidthAlphanumeric));
    EXPECT_TRUE(none(KanaTypeKeyStyle::Windows, U'k'));
    // macOS 標準（ことえり）
    EXPECT_TRUE(is(KanaTypeKeyStyle::Kotoeri, U'j', KanaTypeConversion::Hiragana));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Kotoeri, U'k', KanaTypeConversion::Katakana));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Kotoeri, U';', KanaTypeConversion::HalfWidthKatakana));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Kotoeri, U'l', KanaTypeConversion::FullWidthAlphanumeric));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Kotoeri, U':', KanaTypeConversion::HalfWidthAlphanumeric));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Kotoeri, U'\'', KanaTypeConversion::HalfWidthAlphanumeric));
    EXPECT_TRUE(none(KanaTypeKeyStyle::Kotoeri, U'u'));
    EXPECT_TRUE(none(KanaTypeKeyStyle::Kotoeri, U'i'));
    // ATOK
    EXPECT_TRUE(is(KanaTypeKeyStyle::Atok, U'u', KanaTypeConversion::Hiragana));
    EXPECT_TRUE(is(KanaTypeKeyStyle::Atok, U'@', KanaTypeConversion::HalfWidthAlphanumeric));
    EXPECT_TRUE(none(KanaTypeKeyStyle::Atok, U't'));
    // どの系列も 5 種類の変換をすべて持つ
    const std::u32string keys = U"abcdefghijklmnopqrstuvwxyz;:'@";
    for (const KanaTypeKeyStyle style : {KanaTypeKeyStyle::Windows, KanaTypeKeyStyle::Kotoeri, KanaTypeKeyStyle::Atok}) {
        bool covered[5] = {false, false, false, false, false};
        for (const char32_t key : keys) {
            if (const auto conversion = KanaTypeConversionForControlKey(style, key)) {
                covered[static_cast<int>(*conversion)] = true;
            }
        }
        EXPECT_TRUE(covered[0] && covered[1] && covered[2] && covered[3] && covered[4]);
    }
    // 設定の値（知らない値・空なら windows）
    EXPECT_TRUE(iroha::ParseKanaTypeKeyStyle("kotoeri") == KanaTypeKeyStyle::Kotoeri);
    EXPECT_TRUE(iroha::ParseKanaTypeKeyStyle("atok") == KanaTypeKeyStyle::Atok);
    EXPECT_TRUE(iroha::ParseKanaTypeKeyStyle("windows") == KanaTypeKeyStyle::Windows);
    EXPECT_TRUE(iroha::ParseKanaTypeKeyStyle("") == KanaTypeKeyStyle::Windows);
    EXPECT_TRUE(iroha::ParseKanaTypeKeyStyle("emacs") == KanaTypeKeyStyle::Windows);
    for (const KanaTypeKeyStyle style : {KanaTypeKeyStyle::Windows, KanaTypeKeyStyle::Kotoeri, KanaTypeKeyStyle::Atok}) {
        EXPECT_TRUE(iroha::ParseKanaTypeKeyStyle(iroha::KanaTypeKeyStyleName(style)) == style);
    }
    // config.json に書いて読み戻せる（既定は windows）
    EXPECT_TRUE(iroha::Config{}.kanaTypeKeyStyle == "windows");
    const std::filesystem::path path =
        std::filesystem::temp_directory_path() / ("iroha-kana-type-keys-" + std::to_string(::getpid()) + ".json");
    iroha::Config config;
    config.kanaTypeKeyStyle = "kotoeri";
    EXPECT_TRUE(iroha::SaveConfig(path, config));
    EXPECT_TRUE(iroha::LoadConfig(path).kanaTypeKeyStyle == "kotoeri");
    std::filesystem::remove(path);
}

void TestSymbols() {
    EXPECT_EQ(Compose(U"ko-hi-"), U"こーひー");
    EXPECT_EQ(Compose(U"a,b."), U"あ、b。");
    EXPECT_EQ(Compose(U"!?"), U"！？");
    EXPECT_EQ(Compose(U"[a]"), U"「あ」");
}

void TestPendingDisplay() {
    EXPECT_EQ(Compose(U"k"), U"k");
    EXPECT_EQ(Compose(U"ky"), U"ky");
    EXPECT_EQ(Compose(U"kya"), U"きゃ");
    EXPECT_EQ(Compose(U"sh"), U"sh");
}

void TestDeleteBackward() {
    iroha::RomajiComposer composer;
    composer.Input(std::u32string(U"kak"));
    EXPECT_EQ(composer.Display(), U"かk");
    composer.DeleteBackward();
    EXPECT_EQ(composer.Display(), U"か");
    composer.DeleteBackward();
    EXPECT_EQ(composer.Display(), U"");
    EXPECT_TRUE(composer.Empty());
    // 拗音は表示単位で1文字ずつ消える
    composer.Input(std::u32string(U"kya"));
    EXPECT_EQ(composer.Display(), U"きゃ");
    composer.DeleteBackward();
    EXPECT_EQ(composer.Display(), U"き");
}

void TestPassthroughUnknown() {
    // 数字はそのまま通す。"b2" は b が解決不能になった時点で文字として出力される
    EXPECT_EQ(Compose(U"a1b2", true), U"あ1b2");
}

void TestRealWords() {
    EXPECT_EQ(Compose(U"kyouhaiitenki"), U"きょうはいいてんき");
    EXPECT_EQ(Compose(U"konnnichiha"), U"こんにちは");
    EXPECT_EQ(Compose(U"gakkou"), U"がっこう");
    EXPECT_EQ(Compose(U"nihongonyuuryoku"), U"にほんごにゅうりょく");
}

void TestPunctuationStyle() {
    iroha::RomajiComposer composer(U"，", U"．");
    composer.Input(std::u32string(U"a,b."));
    composer.Flush();
    EXPECT_EQ(composer.Display(), U"あ，b．");
    // デフォルトは「、。」
    EXPECT_EQ(Compose(U"a,b.", true), U"あ、b。");
}

void TestZSymbols() {
    // Google日本語入力（Mozc）と同じもの
    EXPECT_EQ(Compose(U"zhzjzkzl"), U"←↓↑→");
    EXPECT_EQ(Compose(U"z.z,z/z-z[z]"), U"…‥・〜『』");
    // SKK にだけあるもの
    EXPECT_EQ(Compose(U"z*z0z@z:z;"), U"※○◎゜゛");
    EXPECT_EQ(Compose(U"z{z}z(z)zn"), U"【】（）ー");
    EXPECT_EQ(Compose(U"az b"), U"あ\u3000b");
    // 句読点の設定は「z,」「z.」に効かない
    iroha::RomajiComposer composer(U"，", U"．");
    composer.Input(std::u32string(U"z,z."));
    EXPECT_EQ(composer.Display(), U"‥…");
    // 前後のかな・「ん」・促音とつながる
    EXPECT_EQ(Compose(U"yajirushiz.zl"), U"やじるし…→");
    EXPECT_EQ(Compose(U"nzh"), U"ん←");
    EXPECT_EQ(Compose(U"zza"), U"っざ");
    EXPECT_EQ(Compose(U"zaza"), U"ざざ");
    // 「z」だけで確定すれば z のまま
    EXPECT_EQ(Compose(U"az", true), U"あz");
    // F9/F10 の英数変換用の打鍵列は残る
    iroha::RomajiComposer raw;
    raw.Input(std::u32string(U"zh"));
    EXPECT_EQ(raw.Raw(), U"zh");
    EXPECT_TRUE(raw.RawIsReliable());
}

void TestZCaseSensitiveKey() {
    iroha::RomajiComposer composer;
    composer.Input(U'a');
    // 「z」がなければ Shift+L はどのキーも完成させない（InputSession は英字入力を始める）
    EXPECT_TRUE(!composer.CompletesKey(U'L'));
    composer.Input(U'z');
    EXPECT_TRUE(composer.CompletesKey(U'L'));
    EXPECT_TRUE(composer.CompletesKey(U' '));
    EXPECT_TRUE(composer.CompletesKey(U'h'));
    // 大文字は大文字を区別するキーだけ（「z」+ Shift+H は ← にしない）
    EXPECT_TRUE(!composer.CompletesKey(U'H'));
    composer.Input(U'L');
    EXPECT_EQ(composer.Display(), U"あ⇒");
    EXPECT_EQ(composer.Raw(), U"azL");
    // スペースは「z」のあとだけ
    EXPECT_TRUE(!composer.CompletesKey(U' '));
}

void TestHiraganaToKatakana() {
    EXPECT_EQ(iroha::HiraganaToKatakana(U"にゅうりょく"), U"ニュウリョク");
    EXPECT_EQ(iroha::HiraganaToKatakana(U"こーひー"), U"コーヒー");
    EXPECT_EQ(iroha::HiraganaToKatakana(U"ゔぁ"), U"ヴァ");
}

// ---- ReadingConstraint（移植元: ReadingConstraintTests.swift） ----

// 出力が読みと辻褄が合うか（生成を最後まで走らせたときと同じ判定）
bool Accepts(const std::u32string& reading, const std::u32string& output) {
    const auto constraint = iroha::ReadingConstraint::Create(reading);
    if (!constraint) return true;
    const uint64_t mask = constraint->Advance(constraint->InitialMask(), output);
    return mask != 0 && constraint->IsComplete(mask);
}

void TestAcceptsPlainConversion() {
    EXPECT_TRUE(Accepts(U"こんにちはあかちゃん", U"こんにちは赤ちゃん"));
    EXPECT_TRUE(Accepts(U"きょうはいいてんきですね", U"今日はいい天気ですね"));
    EXPECT_TRUE(Accepts(U"うけたまわりました", U"承りました"));
}

// 読みにない句読点の挿入を弾く（zenzが「こんにちは。赤ちゃん」を出す問題）
void TestRejectsInsertedPunctuation() {
    EXPECT_TRUE(!Accepts(U"こんにちはあかちゃん", U"こんにちは。赤ちゃん"));
    EXPECT_TRUE(Accepts(U"こんにちは、あかちゃん", U"こんにちは、赤ちゃん"));
}

void TestRejectsMismatchedKana() {
    EXPECT_TRUE(!Accepts(U"さかなをたべる", U"魚が食べる"));
}

// 読みを使い切らない・使い切りすぎる出力を弾く
void TestRejectsIncompleteConsumption() {
    EXPECT_TRUE(!Accepts(U"あかちゃんがわらった", U"赤ちゃんが"));
    EXPECT_TRUE(!Accepts(U"あかちゃん", U"赤ちゃんが笑った"));
}

// カタカナ・英数字は読みと字数が合わないことがあるので許す
void TestAllowsLooseKatakanaAndAlphabet() {
    EXPECT_TRUE(Accepts(U"こんぴゅーた", U"コンピューター"));
    EXPECT_TRUE(Accepts(U"わうわうをみる", U"WOWOWを見る"));
    EXPECT_TRUE(Accepts(U"にせんにじゅうごねん", U"2025年"));
}

// 空白は読みになければ消費なしで通す（SentencePiece語彙の語頭マーカー「▁」がスペースになって出る）
void TestAllowsWordBoundarySpaces() {
    EXPECT_TRUE(Accepts(U"ぐるーぷにわかれて", U" グループに分かれて"));
    EXPECT_TRUE(Accepts(U"ぐるーぷにわかれて", U" グループに 分かれて"));
    EXPECT_TRUE(Accepts(U"ぐるーぷにわかれて", U"▁グループに分かれて"));
    // 読みに空白があればその位置で消費できる
    EXPECT_TRUE(Accepts(U"こんにちは せかい", U"こんにちは 世界"));
    // 空白を通しても他の制約は緩まない
    EXPECT_TRUE(!Accepts(U"ぐるーぷにわかれて", U" グループに。分かれて"));
}

// 読みにラテン文字がないとき、出力の英字を禁じる設定
void TestRestrictsLatinToReading() {
    const auto acceptsStrict = [](const std::u32string& reading, const std::u32string& output) {
        const auto constraint = iroha::ReadingConstraint::Create(reading, true);
        if (!constraint) return true;
        const uint64_t mask = constraint->Advance(constraint->InitialMask(), output);
        return mask != 0 && constraint->IsComplete(mask);
    };
    EXPECT_TRUE(!acceptsStrict(U"グループニワカレテ", U"groupに分かれて"));
    EXPECT_TRUE(acceptsStrict(U"グループニワカレテ", U"グループに分かれて"));
    EXPECT_TRUE(!acceptsStrict(U"わうわうをみる", U"WOWOWを見る")); // 代償として弾かれる
    EXPECT_TRUE(acceptsStrict(U"USBめもり", U"USBメモリ"));        // 読みに英字があれば許す
    EXPECT_TRUE(acceptsStrict(U"にせんにじゅうごねん", U"2025年")); // 数字は対象外
    EXPECT_TRUE(Accepts(U"わうわうをみる", U"WOWOWを見る"));        // 既定は従来どおり
}

// 追跡できない読み（長すぎる・空）では制約をかけない
void TestNoConstraintForUntrackableReading() {
    EXPECT_TRUE(!iroha::ReadingConstraint::Create(U"").has_value());
    EXPECT_TRUE(!iroha::ReadingConstraint::Create(std::u32string(63, U'あ')).has_value());
    EXPECT_TRUE(iroha::ReadingConstraint::Create(std::u32string(62, U'あ')).has_value());
}

void TestSpanClassification() {
    using RC = iroha::ReadingConstraint;
    EXPECT_TRUE(RC::SpanOf(U'あ') == RC::Span::Literal);
    EXPECT_TRUE(RC::SpanOf(U'。') == RC::Span::Literal);
    EXPECT_TRUE(RC::SpanOf(U'!') == RC::Span::Literal);
    EXPECT_TRUE(RC::SpanOf(U'漢') == RC::Span::OneOrMore);
    EXPECT_TRUE(RC::SpanOf(U'々') == RC::Span::OneOrMore);
    EXPECT_TRUE(RC::SpanOf(U'ア') == RC::Span::ZeroOrMore);
    EXPECT_TRUE(RC::SpanOf(U'ー') == RC::Span::ZeroOrMore);
    EXPECT_TRUE(RC::SpanOf(U'7') == RC::Span::ZeroOrMore);
}

// ---- ReadingAligner（移植元: ReadingAlignerTests.swift） ----

std::u32string JoinReadings(const std::vector<iroha::ReadingAligner::Segment>& segments,
                            bool conversion) {
    std::u32string out;
    for (size_t i = 0; i < segments.size(); ++i) {
        if (i > 0) out += U"|";
        out += conversion ? segments[i].conversion : segments[i].reading;
    }
    return out;
}

void TestBasicTwoSegments() {
    const auto result =
        iroha::ReadingAligner::SegmentReading(U"きょうはいいてんきですね", U"今日はいい天気ですね");
    EXPECT_EQ(JoinReadings(result, false), U"きょうはいい|てんきですね");
    EXPECT_EQ(JoinReadings(result, true), U"今日はいい|天気ですね");
}

void TestParticleAnchors() {
    const auto result = iroha::ReadingAligner::SegmentReading(U"さかなをたべる", U"魚を食べる");
    EXPECT_EQ(JoinReadings(result, false), U"さかなを|たべる");
    EXPECT_EQ(JoinReadings(result, true), U"魚を|食べる");
}

void TestAllKanaIsSingleSegment() {
    const auto result = iroha::ReadingAligner::SegmentReading(
        U"すもももももももものうち", U"すもももももももものうち");
    EXPECT_TRUE(result.size() == 1);
}

void TestAllKanjiIsSingleSegment() {
    const auto result = iroha::ReadingAligner::SegmentReading(U"かんじへんかん", U"漢字変換");
    EXPECT_TRUE(result.size() == 1);
    EXPECT_EQ(result[0].reading, U"かんじへんかん");
}

void TestKatakanaInConversion() {
    // カタカナ部分は読みのひらがなと対応付けられる
    const auto result =
        iroha::ReadingAligner::SegmentReading(U"こーひーをのむ", U"コーヒーを飲む");
    EXPECT_EQ(JoinReadings(result, true), U"コーヒーを|飲む");
    EXPECT_EQ(JoinReadings(result, false), U"こーひーを|のむ");
}

void TestLeadingKana() {
    const auto result = iroha::ReadingAligner::SegmentReading(U"これはほんです", U"これは本です");
    EXPECT_EQ(JoinReadings(result, true), U"これは|本です");
}

void TestMismatchFallsBackToWholeSegment() {
    // 変換結果のかなが読みに現れない場合は分割を諦めて全体を返す
    const auto result = iroha::ReadingAligner::SegmentReading(U"きょうは", U"明日も");
    EXPECT_TRUE(result.size() == 1);
    EXPECT_EQ(result[0].reading, U"きょうは");
}

void TestReadingRoundTrip() {
    // 分割結果の読みを連結すると元の読みに一致する
    const std::u32string reading = U"わたしはがっこうへいきます";
    const auto segments =
        iroha::ReadingAligner::SegmentReading(reading, U"私は学校へ行きます");
    std::u32string joinedReading, joinedConversion;
    for (const auto& segment : segments) {
        joinedReading += segment.reading;
        joinedConversion += segment.conversion;
    }
    EXPECT_EQ(joinedReading, reading);
    EXPECT_EQ(joinedConversion, U"私は学校へ行きます");
}

void TestKatakanaToHiragana() {
    EXPECT_EQ(iroha::KatakanaToHiragana(U"コーヒー"), U"こーひー");
    EXPECT_EQ(iroha::KatakanaToHiragana(U"ヴァイオリン"), U"ゔぁいおりん");
}

void TestUnicodeRoundTrip() {
    const std::u32string sample = U"にほんご、ABC！𠮷野家"; // サロゲートペア含む
    EXPECT_EQ(iroha::Utf16ToUtf32(iroha::Utf32ToUtf16(sample)), sample);
    EXPECT_EQ(iroha::Utf8ToUtf32(iroha::Utf32ToUtf8(sample)), sample);
}

} // namespace

// 学習・ユーザ辞書のテスト（EXPECTマクロを共有するためここで取り込む）
#include "test_dictionaries.h"
// 辞書ラティスのテスト
#include "test_lattice.h"
// 異体字・長い読みの分割のテスト
#include "test_engines.h"
// 学習のテスト
#include "test_learning.h"
// 入力セッションのテスト
#include "test_session.h"
#include "test_session_manager.h"
#include "test_symbols.h"
#include "test_terms.h"
#include "test_rewrite.h"
#include "test_history.h"
#include "test_conversion_log.h"
#include "test_typo.h"
#include "test_linux.h"
#include "test_ai.h"
#include "test_candidate_grid.h"
#include "test_character_count.h"
#include "test_benchmark.h"
#include "test_update.h"

int main() {
    TestBasicGojuon();
    TestDakutenHandakuten();
    TestYouon();
    TestGoogleJapaneseInputSpellings();
    TestPartialNewSpellingsKeepPreviousResult();
    TestLiteralConsonantRejoinsAfterBackspace();
    TestLiteralConsonantStaysWhenItCannotJoin();
    TestSokuon();
    TestHatsuon();
    TestSmallVowels();
    TestKanaTypeKeys();
    TestSymbols();
    TestPendingDisplay();
    TestDeleteBackward();
    TestPassthroughUnknown();
    TestRealWords();
    TestPunctuationStyle();
    TestZSymbols();
    TestZCaseSensitiveKey();
    TestHiraganaToKatakana();
    TestUnicodeRoundTrip();

    TestAcceptsPlainConversion();
    TestRejectsInsertedPunctuation();
    TestRejectsMismatchedKana();
    TestRejectsIncompleteConsumption();
    TestAllowsLooseKatakanaAndAlphabet();
    TestAllowsWordBoundarySpaces();
    TestRestrictsLatinToReading();
    TestNoConstraintForUntrackableReading();
    TestSpanClassification();

    TestBasicTwoSegments();
    TestParticleAnchors();
    TestAllKanaIsSingleSegment();
    TestAllKanjiIsSingleSegment();
    TestKatakanaInConversion();
    TestLeadingKana();
    TestMismatchFallsBackToWholeSegment();
    TestReadingRoundTrip();
    TestKatakanaToHiragana();

    RunDictionaryTests();
    RunLatticeTests();
    RunEngineTests();
    RunLearningTests();
    RunSessionTests();
    RunLinuxTests();
    RunSessionManagerTests();
    RunSymbolTests();
    RunTermTests();
    RunRewriteTests();
    RunHistoryTests();
    RunConversionLogTests();
    RunTypoTests();
    RunAITests();
    RunCandidateGridTests();
    RunCharacterCountTests();
    RunBenchmarkTests();
    RunUpdateTests();

    std::printf("%d checks, %d failures\n", g_checks, g_failures);
    return g_failures == 0 ? 0 : 1;
}
