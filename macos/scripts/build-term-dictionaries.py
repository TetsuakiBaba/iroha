#!/usr/bin/env python3
"""専門辞書（設定 > 辞書・学習 > 専門辞書 から入れる、読み → 語の一覧）を元データから作る。

    python3 -I macos/scripts/build-term-dictionaries.py fetch   # 元データを vendor/term-dictionary-sources/ に取る
    python3 -I macos/scripts/build-term-dictionaries.py build   # dist/term-dictionaries/ に辞書と catalog.json を書く

語の一覧が前の版（models/term-dictionaries.json）と同じ辞書は、書き出さずに前の版をそのまま使う（URL も変えない。
アプリも入れ直さない）。JMdict 以外の元データが取れなかったときも前の版を使う。毎月 GitHub Actions
（.github/workflows/term-dictionaries.yml）が fetch → build → 公開 を回す。

公開は macos/scripts/publish-term-dictionaries.sh（Release への載せ方とカタログの更新）。

元データとライセンス（再配布の条件を確かめたものだけを使う。2026-11-08 確認）:
  - JMdict（EDRDG、CC BY-SA 4.0）: 語義に付いた分野の印（&med; &comp; など）で分野ごとに分ける。
    料理・食材・魚と動植物の名前には印の無い語が多いので、英語の訳語の書き方（学名・料理を表す語）でも選ぶ
    （`JMDICT_FOOD` / `JMDICT_LIFE`。訳語は選ぶためだけに使い、辞書には入れない）。
    EDRDG のライセンスは**配る版を新しく保つこと**を求める（Section 4）。作り直して公開し直す
  - 百薬辞書（奈良先端科学技術大学院大学 ソーシャル・コンピューティング研究室、CC BY 4.0）
  - 郵便番号データ（日本郵便。郵便番号データについては著作権を主張せず、配布は自由と明記）
  - Wikidata（CC0）: かなの読み（P1814）を持つ項目。読みが付いているのは人名・駅・神社と寺院・地名などの
    固有名詞にほぼ限られる（病名・化合物にはほとんど付いていない）ので、固有名詞の辞書として作る
  - お守り辞書（iroha、CC0 1.0）: 縁起のよい当て字・言い換え（元氣・顔晴る・志事など）。元の一覧は
    macos/scripts/term-dictionaries/omamori.tsv（用例の出典つき）で、取得は要らない
使わないもの: 万病辞書・JMED-DICT mini・ComeJisyo（再配布の条件を確認できない）、SKK の専門辞書（GPL v2）、
Mozc の dictionary_oss（第三者のデータ）。

辞書の形式（アプリの `TermDictionary` が読む）: UTF-8 のテキストで、1 行が「読み<TAB>語」。読みはひらがな
（ー・ゔ を含む）。「#」で始まる行は注記（出典・ライセンス）で、読み込み時に飛ばす。
"""

from __future__ import annotations

import csv
import gzip
import hashlib
import io
import json
import re
import sys
import time
import unicodedata
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "vendor" / "term-dictionary-sources"
DIST = ROOT / "dist" / "term-dictionaries"
USER_AGENT = "iroha-term-dictionary-builder/1.0 (https://github.com/TetsuakiBaba/iroha)"

JMDICT_URL = "http://ftp.edrdg.org/pub/Nihongo/JMdict_e.gz"
KEN_ALL_URL = "https://www.post.japanpost.jp/service/search/zipcode/download/utf/zip/utf_ken_all.zip"
# 百薬辞書の配布ページはダウンロード用の URL を毎回作るので、ページから拾う
HYAKUYAKU_PAGE = "https://sociocom.naist.jp/download/hyakuyaku_202107/"
WIKIDATA_SPARQL = "https://query.wikidata.org/sparql"

# MARK: - 出典（カタログの sources と辞書の注記に使う）

# 各項目: name・holder・license・url（アプリの 設定 > 情報 に出す）、licenseURL（ライセンス文書。アプリにも出す）、
# notices（辞書ファイルの先頭と NOTICE.txt に書く注記）。条文は 2026-11-08 に読み直して合わせた:
#   - CC BY / BY-SA 4.0 の 3(a): 作成者・著作権表示・ライセンスへの言及と URI・無保証への言及・元データの URI・加工した旨
#   - CC BY-SA 4.0 の 3(b): 加工したものも CC BY-SA 4.0 で配る。追加の条件を付けない
#   - EDRDG: 出典を示す、ライセンス文書かその場所へのリンクを添える、データを新しい版へ定期的に更新する手順を持つ、
#     そのデータに著作権を主張しない、無保証（利用者が責任を負う）
SOURCE_JMDICT = {
    "name": "JMdict",
    "holder": "James William Breen and the Electronic Dictionary Research and Development Group",
    "license": "CC BY-SA 4.0",
    "url": "https://www.edrdg.org/wiki/JMdict-EDICT_Dictionary_Project.html",
    "licenseURL": "https://www.edrdg.org/edrdg/licence.html",
    "notices": [
        "This dictionary uses the JMdict dictionary files. These files are the property of the Electronic Dictionary"
        " Research and Development Group, and are used in conformance with the Group's licence"
        " (https://www.edrdg.org/edrdg/licence.html).",
        "Copyright: James William Breen and the Electronic Dictionary Research and Development Group",
        "ライセンス: CC BY-SA 4.0（https://creativecommons.org/licenses/by-sa/4.0/deed.ja）。この辞書も CC BY-SA 4.0 で配布する",
        "含めたのは日本語の見出し（keb）と読み（reb）だけで、英語などの訳語は含めていない（分野の印と訳語は語を選ぶためにだけ使った）",
        "無保証: EDRDG のライセンス（Section 5）のとおり、データは無保証で、利用者が責任を負う",
    ],
}
SOURCE_HYAKUYAKU = {
    "name": "百薬辞書（HYAKUYAKU_v20210706）",
    "holder": "奈良先端科学技術大学院大学 ソーシャル・コンピューティング研究室",
    "license": "CC BY 4.0",
    "url": "https://sociocom.naist.jp/hyakuyaku-dic/",
    "licenseURL": "https://creativecommons.org/licenses/by/4.0/deed.ja",
    "notices": [
        "著作権者: 奈良先端科学技術大学院大学 ソーシャル・コンピューティング研究室（© SOCIOCOM 2021）",
        "ライセンス: CC BY 4.0（https://creativecommons.org/licenses/by/4.0/deed.ja）。この辞書も CC BY 4.0 で配布する",
        "使ったのは「出現形」「出現形よみ」の列だけで、「一般名」（KEGG DRUG にもとづく）などは含めていない",
        "無保証: 元データの読みは自動で付けたもので誤りを含みうる。元データの提供者は、完全な信頼性を保証せず責任を負わないとしている",
    ],
}
SOURCE_KEN_ALL = {
    "name": "郵便番号データ",
    "holder": "日本郵便株式会社",
    "license": "著作権を主張しない（配布自由）",
    "url": "https://www.post.japanpost.jp/service/search/zipcode/download/readme.html",
    "licenseURL": "https://www.post.japanpost.jp/service/search/zipcode/download/utf-readme.html",
    "notices": [
        "利用条件: 日本郵便株式会社は郵便番号データについて著作権を主張せず、自由に配布してよいとしている"
        "（https://www.post.japanpost.jp/service/search/zipcode/download/utf-readme.html の「使用・再配布・移植・改良について」）",
        "使ったのは都道府県・市区町村・町域の名前と読みだけで、郵便番号は含めていない",
    ],
}
SOURCE_WIKIDATA = {
    "name": "Wikidata",
    "holder": "Wikidata の編集者",
    "license": "CC0 1.0",
    "url": "https://www.wikidata.org/wiki/Wikidata:Licensing",
    "licenseURL": "https://creativecommons.org/publicdomain/zero/1.0/deed.ja",
    "notices": [
        "ライセンス: Wikidata の構造化データ（項目のラベル・かなの読み P1814）は CC0 1.0"
        "（https://creativecommons.org/publicdomain/zero/1.0/deed.ja）。この辞書も CC0 1.0 で配布する",
    ],
}

SOURCE_OMAMORI = {
    "name": "お守り辞書",
    "holder": "iroha",
    "license": "CC0 1.0",
    "url": "https://github.com/TetsuakiBaba/iroha/blob/main/macos/scripts/term-dictionaries/omamori.tsv",
    "licenseURL": "https://creativecommons.org/publicdomain/zero/1.0/deed.ja",
    "notices": [
        "iroha が用例を確かめて集めた、縁起のよい当て字・言い換えの一覧（元の表記と用例の出典は上の URL の一覧にある）",
        "ライセンス: CC0 1.0（https://creativecommons.org/publicdomain/zero/1.0/deed.ja）",
    ],
}
OMAMORI_LIST = Path(__file__).resolve().parent / "term-dictionaries" / "omamori.tsv"

# 全部の辞書ファイルに書く注記
COMMON_NOTICES = [
    "加工: 元データから語を選び、読みをひらがなにそろえ、重複を除くなど加工して作成した"
    "（iroha、https://github.com/TetsuakiBaba/iroha、macos/scripts/build-term-dictionaries.py）",
    "この辞書は現状のまま提供し、内容の正確さを保証しない。元データのライセンスのほかに条件は付けない",
]

# MARK: - JMdict の分野のまとめ方

# 分野の印（JMdict の entity 名）→ 辞書。印の一覧は JMdict の DTD にある。ここは学術分野だけ
# （料理は下の JMDICT_FOOD。スポーツ・囲碁将棋などの印もあるが、専門辞書としては後回しにした）
JMDICT_GROUPS = [
    ("jmdict-medicine", "医学", ["med", "anat", "dent", "physiol", "pharm", "pathol", "surg", "embryo", "vet"]),
    ("jmdict-computing", "情報・コンピュータ", ["comp", "internet"]),
    ("jmdict-law", "法律・政治", ["law", "politics"]),
    ("jmdict-economics", "経済・金融", ["econ", "finc", "bus", "stockm"]),
    ("jmdict-mathematics", "数学・統計", ["math", "stat", "geom", "logic"]),
    ("jmdict-physics", "物理・天文", ["physics", "astron"]),
    ("jmdict-chemistry", "化学", ["chem", "cryst", "biochem"]),
    ("jmdict-engineering", "工学", ["engr", "elec", "electr", "mech", "civeng", "telec", "archit", "aviat", "met", "mining", "motor"]),
    ("jmdict-biology", "生物", ["biol", "bot", "zool", "ent", "ornith", "ecol", "genet", "fish", "agric", "gardn"]),
    ("jmdict-geoscience", "地学", ["geol", "min", "geogr", "paleo"]),
    ("jmdict-linguistics", "言語学", ["ling", "gramm"]),
    ("jmdict-religion", "宗教・哲学", ["Buddh", "Shinto", "Christn", "phil", "jpmyth"]),
    ("jmdict-psychology", "心理学", ["psy", "psych", "psyanal"]),
]

# MARK: - JMdict から選ぶ料理・食材・魚と、動植物の名前（2026-12-16、利用者の要望）

# 料理の印（&food;）が付いているのは料理の語の一部で、魚・野菜や「茶碗蒸し」「回鍋肉」には付いていない。
# そこで印の無い語は、英語の訳語で選ぶ:
#   - 動植物: 訳語に学名がある（「ice goby (Leucopsarion petersii)」「any fish of the family Gadidae」）
#   - 料理・食材: 訳語の中心の名詞が食べ物を表す（「pork miso soup」の soup）か、学名のある語のうち食べるもの（魚・貝・野菜など）
JMDICT_FOOD = ("jmdict-food", "料理・食材・魚", "料理の名前と、魚・貝・野菜・果物・きのこなどの食材の名前")
JMDICT_LIFE = ("jmdict-life", "動物・植物の名前", "魚・鳥・虫・けもの・草木などの名前")
JMDICT_FOOD_GROUP = "食べ物・生き物（JMdict）"

# 学名に見えて学名でない「大文字で始まる語 + 小文字の語」の、はじめの語（「(Japanese persimmon …)」など）
NOT_GENUS = set("""
Japanese Chinese Korean Edo Buddhist Heian Pacific Japan Meiji American French Indian Western Kamakura Greek Shinto Asian
Hindu Russian German Kyoto China Italian Zen Nara Brazilian Tang Internet African English Oriental Egyptian Nintendo States
Korea Roman Osaka Islamic European Imperial Atlantic Tokyo Kanto Buddha Vietnamese British Kansai World Kinki Christian Dutch
Taiwanese Spring Autumn Indonesian Spanish Hawaiian Ainu Moon Okinawan Australian Thai Taiwan Mexican Turkish Persian Arabic
Tibetan Mongolian Portuguese Swedish Norwegian Danish Finnish Polish Swiss Austrian Canadian Siberian Manchurian Himalayan
Eurasian Mediterranean Caribbean Ryukyu Okinawa Hokkaido Tohoku Kyushu Shikoku North South East West Northern Southern Eastern
Central New Old Great The Any Used One Also May Not For From With Esp Usu Incl Iranian Filipino Burmese Malaysian Cuban Peruvian
Argentinian Scandinavian Irish Scottish Welsh Hungarian Ukrainian Romanian Georgian Jewish Catholic Ancient Classical Sichuan
Szechuan Cantonese Shanghai Beijing Hong Nagoya Nagasaki Kagoshima Hiroshima Aomori Akita Homo
Doberman Pan God Galilean Tasmanian Fallopian Federation Pugwash Tai Iceland Arthurian Alaskan Nabeshima Koya Sufi Epinephrine Shonagon Chen
Dei Eine Krasnyi Institut Liaisons Organisation Myortvye Vespri Perry Sauvignon Pinot Grenache Terret Fossilia Venus
""".split())
# 食べるものになる動植物を表す語（訳語の中心の語に当てて、学名のある語から食材になるものを選ぶ）
EDIBLE_LIFE = re.compile(
    r"(?:(?!star|jelly|silver|self|unself)[a-z]*fish|sharks?|stingrays?|skates?|rays?|eels?|gob(?:y|ies)|bream|breams"
    r"|mackerels?|tuna|bonito|flounders?|soles?|halibuts?|turbot|salmon|trout|chars?|carps?|sardines?|anchov(?:y|ies)|herrings?|cods?"
    r"|gadid|pollocks?|haddock|wrasses?|groupers?|puffers?|sculpins?|yellowtails?|amberjacks?|barracudas?|saur(?:y|ies)|smelts?|whitings?"
    r"|perch|bass|basses|croakers?|congers?|pikes?|garfish|halfbeaks?|beltfish|stonefish|monkfish|goosefish|porg(?:y|ies)|needlefish|sandlance|shad|gizzard|seerfish|dace|bluefish|loach|loaches|minnows?|lampreys?|mullets?|snappers?|grunts?|jacks?|pompanos?|gurnards?|sturgeons?|greenlings?"
    r"|clams?|shells?|shellfish|oysters?|scallops?|abalones?|cockles?|mussels?|whelks?|conchs?|periwinkles?|crabs?|shrimps?|prawns?|lobsters?"
    r"|squids?|octopus(?:es)?|sea urchins?|sea cucumbers?|sea squirts?|seaweeds?|kelp|laver|nori|vegetables?|mushrooms?"
    r"|truffles?|fruits?|radish(?:es)?|daikon|beans?|peas?|citrus|herbs?|leeks?|onions?|garlic|ginger|yams?|potato(?:es)?|taros?|cabbages?"
    r"|lettuces?|spinach|melons?|watermelons?|gourds?|cucumbers?|eggplants?|aubergines?|pumpkins?|squash(?:es)?|chestnuts?|walnuts?|almonds?"
    r"|hazelnuts?|peanuts?|nuts?|plums?|apricots?|peach(?:es)?|pears?|apples?|grapes?|[a-z]*berr(?:y|ies)|persimmons?|mandarins?|tangerines?"
    r"|oranges?|lemons?|limes?|grapefruits?|pomelos?|yuzu|loquats?|figs?|pomegranates?|bananas?|pineapples?|mango(?:es)?|papayas?|kiwis?"
    r"|lychees?|burdocks?|carrots?|turnips?|beets?|lotus|bamboo shoots?|parsley|celery|peppers?|perilla|mustard|wasabi|horseradish|sesame"
    r"|rice|wheat|buckwheat|barley|millet|oats?|rye|maize|corn|sorghum|soybeans?|lentils?|basil|mint|thyme|sage|rosemary|coriander|cumin"
    r"|fennel|dill|cinnamon|cloves?|nutmeg|saffron|turmeric|cardamom|vanilla|olives?|avocado(?:es|s)?|tomato(?:es)?|okra|asparagus|artichokes?"
    r"|broccoli|cauliflower|kale|chard|chives?|shallots?|edible|chicken|bracken|fiddlehead|butterbur|seaperch|seabass|sillago|sculpin|alfonsino|filefish|horsetail"
    r"|udo|ginkgo|coconuts?|dates?|jujubes?|cacao|coffee|tea)"
)
# 上のうち、食べ物でない意味でも使う英語（ray = 光線、date = 日付、sage = 賢人）。学名の無い語では使わない
AMBIGUOUS_EDIBLE = set("""ray rays date dates sage jack jacks perch bass basses sole soles char chars mint nut nuts skate skates pike pikes smelt
whiting grunt grunts shell shells lime limes corn rye udo okra dace shad gizzard clove cloves fig figs edible horsetail pear pears""".split())
# 2 語で食べるものを表す語（中心の語だけでは決められないもの）
EDIBLE_PHRASES = re.compile(
    r"\b(?:sea squirts?|sea bass|sesame seeds?|boiled fish|candied|lotus roots?|bamboo shoots?|sand lances?|gizzard shad|royal fern|beef stroganoff|edible (?:seaweed|alga|mushroom|fungus|plant|fern)s?)\b")
# 食べる魚ではなく、観賞用などで知られる魚
ORNAMENTAL_LIFE = re.compile(
    r"\b(?:butterfly|damsel|angel|clown|surgeon|parrot|hawk|lion|rainbow|paradise|fighting|hatchet|pipe|lung|dragon|goat|rabbit|box|cow|trigger|lantern"
    r"|archer|arrow)fish\b|\b(?:pygmy|dwarf) gob(?:y|ies)\b|\bgoldfish\b|\bcichlids?\b")
# 食べ物を表す名詞（訳語の中心の語がこれなら料理・食材）
FOOD_HEADS = set("""
dish dishes cuisine soup soups stew stews broth noodle noodles pasta spaghetti ramen udon soba rice porridge gruel congee risotto
sushi sashimi tempura tofu miso natto pickle pickles kimchi cake cakes cupcake pancake pancakes cheesecake bread breads toast bun buns
roll rolls sandwich sandwiches burger hamburger pizza pie pies tart pastry pastries cookie cookies biscuit biscuits cracker crackers
candy candies confection confections confectionery sweet sweets chocolate dessert desserts pudding puddings custard jelly jam ice-cream
dumpling dumplings gyoza omelette omelet omelettes egg eggs salad salads sauce sauces dressing dip seasoning seasonings condiment
condiments spice spices vinegar salt sugar syrup honey flour starch mayonnaise ketchup meat meats beef pork chicken mutton lamb venison
ham hams sausage sausages bacon steak steaks cutlet cutlets roast barbecue liver tripe gizzard fillet fillets filet roe caviar milk cheese cheeses
butter cream yogurt yoghurt vegetable vegetables mushroom mushrooms fruit fruits nut nuts bean beans soybean soybeans sprouts sprout
seaweed kelp nori laver curry curries croquette croquettes fritter fritters fries snack snacks food foods foodstuff foodstuffs
delicacy delicacies appetizer appetizers tea teas coffee sake liquor liqueur wine wines beer beers juice juices cocktail cocktails
beverage beverages lemonade soda shochu whisky whiskey brandy fishcake fishcakes hotpot hotchpotch chowder sukiyaki yakitori
dashi konjac mochi manju yokan daifuku senbei tsukudani squid octopus shrimp shrimps prawn prawns crab crabs lobster oyster oysters
clam clams scallop scallops abalone eel eels tuna salmon mackerel sardine sardines bream cod herring trout bonito yellowtail fish
cabbage radish radishes onion onions leek leeks carrot carrots potato potatoes eggplant eggplants cucumber cucumbers pumpkin melon
melons persimmon persimmons chestnut chestnuts walnut walnuts plum plums apple apples orange oranges grape grapes peach pear strawberry
""".split())
# 食べ物の名詞が中心でも料理・食材ではない語義（器・道具・漁・店・作業・比喩など）
NOT_FOOD = re.compile(
    r"\b(?:plates?|trays?|saucers?|bowls?|cups?|pots?|knife|knives|chopsticks|tableware|container|vessel|shops?|stores?|stall|market|seller"
    r"|merchant|dealer|vendor|maker|factory|industry|farmer|farming|farm|fishing|fisher(?:y|ies|man)|boats?|nets?|counter for|ration|stipend"
    r"|salary|tax|tribute|offering|crest|pattern|colou?r|coloured|idiom|metaphor|slang|person|people|someone|woman|man|girl|boy|child|baby|head"
    r"|face|field|paddy|paddies|planting|harvest|harvesting|poison|poisoning|disease|blight|allergy|ceremony|ritual|festival|game|dance|song"
    r"|poem|story|myth|legend|god|deity|constellation|zodiac|school of|tank|bowl|pond|trap|hook|bait|lure|price|act of|way of|manner|oil paint"
    r"|feed|fodder|fertili[sz]er|soap|cosmetic|medicine|medicinal|drug|stone|fossil|leather|skin|bones?|scales?|fins?|gills?|hairstyle|chignon|dice|die|wages|earnings|grain of|eating|drinking|drinker|eater|drunk|sumo|bathwater|computer|internet|penis|vagina|breasts?|testicles?|buttocks|face cream|cold cream|cosmetics|glue|adhesive|cement|lens|bullet|bomb|gun|clothes|fabric|cloth|button|traffic|congestion|paper jam|cash on delivery|(?:forward|backward|barrel|western|belly) rolls?|(?:shaving|cuticle|nourishing|hygienic|vanishing|hair|hand|night|foot|cleansing|moisturi[sz]ing) cream|basic salt|acid salt|neutral salt|iron salt|lithium salt|rochelle salt|epsom salts?|molten salt|fused salt|caustic|scroll|screw|orange \\(colou?r\\)|methyl|cadmium|coupling|egg white of|selfish|love|hope|effort|lifestyle|meal for|sexual|erotic|window dressing|red herring|couch potato|lily|flower|blossom|hospital)\b", re.I)
# 語義の注記のうち、料理・食材として選ばないもの（俗な語・四字熟語・商品名・作品名など）
NOT_FOOD_MISC = {"vulg", "X", "derog", "yoji", "id", "proverb", "product", "company", "organization", "org", "work", "person", "char", "obs", "joc", "net-sl"}
# 上の規則で選ばれるが、料理・食材の名前ではない語（書き出した一覧を読んで見つけたもの）
JMDICT_FOOD_EXCLUDE = set("""
ちんちん なおこ カップリングシュガー ガーデンスモーカー キウイ クリーンライス グリル グルメ コロンブスの卵 シェービングフォーム シャーレ ペトリ皿 スクランブル
セッション ソフト ドリップ トロピカルフィッシュ パラボラ ファインフード ファッションフード ホット メイク メイン リバースロール レインボーフィッシュ ローター ロータス
ロール ワセリン 愛の結晶 為 胃液 育成栽培 一巻 横転 仮繃帯 可憐 河童 我儘 我が儘 芽 芽生え 介鱗 灰汁洗い 絵に描いた餅 掛け 官話 甘美 缶 軍籍 傾差 蛍雪の功 結果 結晶 血糖 賢人
戸板 糊 光り物 三枚 産物 子 子持ち 雌ねじ 自炊 実 収穫 渋滞 掌中の珠 上がり 心の糧 神主 刃 垂れ 生 生物 盛り 聖人 切り盛り 洗濯糊 体裁上 代金引換 地上げ屋 中手 鉄砲 天 当て 豆まき 奴 二十世紀
乳状液 熱帯魚 肺肝 莫大 麦搗き 箆 包丁 未通女 無欲 目覚まし 目玉 揚げ 冷 漿液 矮小 化粧 五色 面 包帯 洗い物 結実 蒸発皿 無私 滅私 身勝手 白壁 酒色 賜物 摘果 茶話 巻紙 髪油 兜蟹 豆粒 着尺地 真砂
塗り薬 茶飲み話 自儘 酒断ち 追い炊き 平皿 施米 肝胆 交通渋滞 紙巻き 種芋 尿糖 虫卵 受精卵 未受精卵 無精卵 有精卵 割れた卵 傷んだトマト 熟れた果実 血液中の糖 打ち物 鬱金色 押し目 気付け薬 恬淡 藻塩草 草本
選果 選炭 麦蒔き 掛け物 近海物 絹一匹 巻子本 流行の粋 梨の実 豆腐一丁 粗末なお菜 濃いスープ 旬の魚 コーヒーブラウン 観賞魚 飴と鞭 モザイク卵 ガス液 化学的酸素要求量 菓子皿 芽立ち 巻取り紙 お巡り 株主資本利益率
国連食糧農業機関 国際連合食糧農業機関 ＳＡＬＴ タロウ マイロ パンと見世物 半田フィレット サラ金 餌袋 快食快便 快食快眠 紅顔可憐 公正無私 辛酸甘苦 無欲無私 ごま塩頭 前転 後転 アイコ 馬鹿ップル ハンドクリーム 柑子色
地ビールレストラン イートイン 甲斐路 入刀 長熨斗 爪哇 テイスティング 深皿 盛り塩 ビッグアップル 刺し箸 アクリルシロップ 三水 子の日 子の日の遊び 小松引き 子忌み 書痴 非売知 膂宍 回転寿司 忍辱 一文字 ナイトロジェンマスタード
エージェントオレンジ 葦登 櫛水母 鹿 普通話 巨蟹宮 双魚宮 代引き キャッシュオンデリバリー ＣＯＤ 街金 種なし 掃除魚 チンカス 凝り 喉 紙づまり 装 生り 伏角 ＡＮＺＡＣ 潤滑ゼリー 植物性 カドミウムオレンジ メチルオレンジ パイパイ
カーきち 流しそうめん 提げ重 稲掛け 稲架 田んぼアート 虫魚 どぶ 汗の結晶 珍陀 薬石 醤油皿 レクイエムシャーク 籾摺り 洲走 精製塩 黒液 陪堂 お茶汲み 茶汲み グラタン皿 後ろ言 楝 雄町 放蕩者 食器洗い 生成り 腹の足し 黒玉 草摘み
磯遊び 当然の報い 恣心 四端 橙赤色 芽吹き 内助の功 一瓢 鷸蚌 掌の玉 手底の玉 揉捻 四畳半趣味 芝蘭 パイ型 贖罪の羊 努力の賜物 関路の鳥 リチウム塩 きんとと 鯰絵 横メシ サンドイッチファック 屈曲位 板ずり 配食 ライスワーク デザートコース
新メニュー 髻鬟 ホールフーズ 金の卵 縛帯 舂米 陪膳 哺 茗 クラブ 伏せ糊 マン汁 命の水 フットクリーム 保湿クリーム クレンジングミルク クリームクリーナー 落果 生活の糧 溶融塩 融解塩 玩菓 北方話 月夜の蟹 大渋滞 男飯 芋洗い 砂嚢 顔彩
辻占煎餅 泥饅頭 きちがい水 ラムネ菓子 クリーム剤 蝶ネジ 飯マズ ドドメ マン肉 バットフィッシュ ターンオーバー レッドヘリング ワンホール ヌン活 エプソムソルト カルルス泉塩 泉塩 ロッシェル塩 塩基性塩 酸性塩 中性塩 鉄塩 重炭酸ナトリウム
重炭酸ソーダ 苛性ソーダ 曹達 仕上塩 ソーダ石灰 髀肉 髷 好い目 頼みの綱 一条の光 ランデブー 追い焚き 現身 亜聖 トップガン オッパイ 州浜 火炎瓶 厚板 戸毎眼張 虫魚
一越ちりめん ちゃんこ屋 寿司桶 鮨桶 巻き取り紙 巻取紙 晩生 重炭酸曹達 セミビュッフェ 莫迦 馬鹿 所産 生活のかて 日日の糧 日々の糧 日日のかて 桃李 咬𠺕吧 サービスプレート 丸太 柊 千枚 早生 なまず絵 フライ返し 紐 飯切 怒りの葡萄 金瓶梅 時計じかけのオレンジ 手巻き 位置皿 製造日 満期日
""".split())


def jmdict_genera(root: ET.Element) -> set[str]:
    """訳語に出てくる学名の属名。「大文字で始まる語 + 小文字の語」のうち、小文字の語が英語の文に出てこないもの"""
    english: set[str] = set()
    pairs: set[tuple[str, str]] = set()
    for gloss in root.iter("gloss"):
        text = gloss.text or ""
        english.update(re.findall(r"\b[a-z]{3,}\b", re.sub(r"\([^()]*\)|\b[A-Z]\w+(?: [a-z]+){1,3}", " ", text)))
        pairs.update(re.findall(r"\b([A-Z][a-z]{2,}) ([a-z]{3,})\b", text))
    return {g for g, species in pairs if g not in NOT_GENUS and (species in ("spp", "japonica", "nameko") or species not in english)
            and (species in ("spp", "japonica", "nameko") or re.search(r"(?:us|a|um|is|e|i|ns|x|or|on|os|es|er|ops|yx|as|ys|ar|ex|al)$", species))}


def is_life_sense(gloss: str, genera: set[str]) -> bool:
    """訳語が動植物の名前か（学名・科や属の名前がある）。細菌・ウイルスと、植物などから作った物は除く"""
    if re.search(r"virus|bacteri|bacill|coccus|\bgerm\b|Salmonella|Listeria|Helicobacter|Vibrio|Pseudomonas|Serratia|Coxiella|Nosema|Fossilia"
                 r"|\bpaper (?:made|produced)|paper made|\bmat made|lacquer made|Paris (?:club|green)|infection", gloss):
        return False
    if "species of " in gloss or re.search(r"\b[A-Z][a-z]+(?:idae|aceae|iformes|oidea)\b", gloss):
        return True
    return any(g in genera for g, _ in re.findall(r"\b([A-Z][a-z]{2,}) ([a-z]{3,})\b", gloss))


# 訳語の中心の名詞のあとに来る語（ここより前だけを見る）
GLOSS_BREAK = re.compile(
    r"[,:/]| (?:with|in|of|made|from|on|used|served|for|that|which|eaten|stuffed|wrapped|topped|containing|to|at|by|filled|covered|dressed"
    r"|mixed|consisting|prepared|without|using|like|as|is|are|being|coated|preserved|garnished|caught|sold|sprinkled|before|after|when) ")
# 名詞の前にも後ろにも来る、調理の仕方を表す語（「twice cooked pork」「preserved food boiled in …」）。後ろに来る形も見る
GLOSS_COOKED = re.compile(r" (?:boiled|simmered|grilled|fried|deep-fried|stir-fried|cooked|pickled|steamed|marinated|seasoned|roasted|baked|dried|flavou?red) ")


def gloss_heads(gloss: str) -> set[str]:
    """訳語の中心の名詞の候補（「pork miso soup with vegetables」なら soup。「fish or meat」なら fish と meat）"""
    text = re.sub(r"\([^()]*\)", " ", gloss).strip()
    phrase = GLOSS_BREAK.split(text + " ")[0]
    heads = set()
    for part in re.split(r" (?:and|or) |&", phrase):
        for chunk in (part, GLOSS_COOKED.split(part + " ")[0]):
            words = re.findall(r"[A-Za-z-]+", chunk)
            if words:
                heads.add(words[-1].lower())
    return heads


def is_food_gloss(glosses: list[str]) -> bool:
    """訳語（はじめの 2 つ）の中心の名詞が、料理か食材を表すか"""
    if any(EDIBLE_PHRASES.search(re.sub(r"\([^()]*\)", " ", gloss)) for gloss in glosses[:2]):
        return True
    heads = {h for gloss in glosses[:2] for h in gloss_heads(gloss)}
    return any(h in FOOD_HEADS or (h not in AMBIGUOUS_EDIBLE and EDIBLE_LIFE.fullmatch(h)) for h in heads)


def is_edible_life(glosses: list[str]) -> bool:
    """動植物の名前の訳語が、食材になるものを表すか。「(species of rockfish)」のように括弧の中にあるものも見る"""
    if ORNAMENTAL_LIFE.search(" ".join(glosses)):
        return False
    kinds = [m for g in glosses for m in re.findall(r"(?:species|variety|type|kind|genus|family) of ([A-Za-z -]+)", g)]
    if EDIBLE_PHRASES.search(" ; ".join(glosses)):
        return True
    return any(EDIBLE_LIFE.fullmatch(h) for gloss in glosses + kinds for h in gloss_heads(gloss))


# 表記・読みの注記のうち、変換の候補に出さないもの（古い・不規則・検索用の表記）
JMDICT_SKIP_KANJI_INFO = {"iK", "oK", "rK", "sK"}
JMDICT_SKIP_READING_INFO = {"ik", "ok", "rk", "sk"}

# MARK: - Wikidata の辞書

WIKIDATA_GROUPS = [
    # (ID, 名前, 項目の条件, 読みの頭文字で分けて取るか, 語の種類)
    ("wikidata-people", "人名", "?item wdt:P31 wd:Q5 .", True, "person"),
    ("wikidata-stations", "駅", "?item wdt:P31/wdt:P279* wd:Q55488 .", False, "place"),
    ("wikidata-shrines-temples", "神社・寺院",
     "{ ?item wdt:P31/wdt:P279* wd:Q845945 . } UNION { ?item wdt:P31/wdt:P279* wd:Q5393308 . }", False, "properNoun"),
    ("wikidata-former-municipalities", "旧市区町村", "?item wdt:P31 wd:Q18663566 .", False, "place"),
]

# 人名は件数が多く 1 回の問い合わせでは打ち切られるので、読みの頭文字 1 文字ずつに分けて取る。
# Wikidata の問い合わせサービスは 60 秒で打ち切って途中までの応答を返し、しかもそれを同じ問い合わせに対して
# キャッシュする（2026-11-08、GitHub Actions で 5 文字ずつの分け方が毎回同じ位置で途切れた）。
# 1 文字ずつにして時間内に収め、正規表現より速い前方一致（STRSTARTS）を使う
KANA_INITIALS = [chr(c) for c in range(ord("ぁ"), ord("ゖ") + 1)] + [chr(c) for c in range(ord("ァ"), ord("ヺ") + 1)]


# MARK: - 正規化


def to_hiragana(text: str) -> str:
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)


def normalized_reading(text: str) -> str | None:
    """読みをひらがなにする。iroha の読みとして成り立たなければ None"""
    text = unicodedata.normalize("NFKC", text)  # 半角カナ・全角英数を寄せる
    text = re.sub(r"[\s・･=＝]", "", text)
    text = to_hiragana(text)
    if len(text) < 2:
        return None
    if not all(("ぁ" <= c <= "ゖ") or c in "ゝゞー" for c in text):
        return None
    return text


def normalized_word(text: str) -> str | None:
    text = text.strip()
    # 全角の英数字・記号は半角にする（かな・漢字は NFKC にかけない。異体字が寄ってしまう）
    text = "".join(chr(ord(c) - 0xFEE0) if "！" <= c <= "～" else c for c in text)
    if not text or len(text) > 40 or "\t" in text or "\n" in text:
        return None
    return text


class Pack:
    """1 つの辞書（読み・語の組を集めて重複を除く）"""

    def __init__(self, pack_id: str, name: str, group: str, summary: str, sources: list[dict], kind: str = "noun"):
        self.id = pack_id
        # 語の種類（アプリが辞書ラティスでの品詞に使う）: noun / person / place / properNoun
        self.kind = kind
        self.name = name
        self.group = group
        self.summary = summary
        self.sources = sources
        self.pairs: set[tuple[str, str]] = set()
        # 例として見せる語を選ぶときの優先度（大きいほど先。無い組は 0）
        self.priority: dict[tuple[str, str], int] = {}

    def add(self, reading: str, word: str, priority: int = 0) -> None:
        r = normalized_reading(reading)
        w = normalized_word(word)
        if r is None or w is None or w == r:
            return
        self.pairs.add((r, w))
        if priority > self.priority.get((r, w), 0):
            self.priority[(r, w)] = priority

    def samples(self, count: int = 8) -> list[dict]:
        """設定画面の「?」に出す、収録している語の例。

        漢字かカタカナを含む 2〜7 文字の語から、優先度の高い順に、同じ優先度の中では「読み・語」のハッシュの順に選ぶ。
        ハッシュで選ぶので、語の一覧が少し変わっても例はほとんど入れ替わらない
        """
        def order(pair: tuple[str, str]) -> tuple[int, str]:
            return (-self.priority.get(pair, 0), hashlib.sha256(f"{pair[0]}\t{pair[1]}".encode("utf-8")).hexdigest())

        chosen: list[dict] = []
        seen: set[str] = set()
        for reading, word in sorted(self.pairs, key=order):
            if not 2 <= len(word) <= 7 or "・" in word or not re.search(r"[\u3400-\u9fff\u30a1-\u30fa]", word):
                continue
            if word in seen:
                continue
            seen.add(word)
            chosen.append({"word": word, "reading": reading})
            if len(chosen) == count:
                break
        return chosen

    @property
    def license(self) -> str:
        licenses = sorted({s["license"] for s in self.sources})
        return " / ".join(licenses)


# MARK: - 取得


def http_get(url: str, timeout: int = 300) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return response.read()


def sparql(query: str) -> list[dict]:
    for attempt in range(4):
        # 取り直すときは問い合わせ文に注記を足して、キャッシュされた（途中で打ち切られた）応答を使わせない
        text = query if attempt == 0 else f"{query}\n# retry {attempt} {time.time()}"
        url = WIKIDATA_SPARQL + "?" + urllib.parse.urlencode({"query": text, "format": "json"})
        try:
            # 打ち切られた応答は JSON の途中で終わるので、ここで読めずに例外になる
            data = json.loads(http_get(url))
            return data["results"]["bindings"]
        except Exception as error:  # noqa: BLE001  打ち切り・混雑はしばらく待って取り直す
            print(f"    取り直し（{attempt + 1}回目）: {error}", file=sys.stderr)
            time.sleep(10 * (attempt + 1))
    raise RuntimeError("Wikidata から取得できませんでした")


def wikidata_query(pattern: str, kana_filter: str | None) -> str:
    filters = 'FILTER(LANG(?label) = "ja")'
    if kana_filter is not None:
        filters += f" {kana_filter}"
    return (
        "SELECT ?item ?kana ?label WHERE { "
        f"{pattern} ?item wdt:P1814 ?kana ; rdfs:label ?label . {filters} }}"
    )


def fetch_jmdict() -> None:
    (SOURCES / "JMdict_e.gz").write_bytes(http_get(JMDICT_URL))


def fetch_ken_all() -> None:
    (SOURCES / "utf_ken_all.zip").write_bytes(http_get(KEN_ALL_URL))


def fetch_hyakuyaku() -> None:
    page = http_get(HYAKUYAKU_PAGE).decode("utf-8", "replace")
    match = re.search(r'data-downloadurl="([^"]+)"', page)
    if match is None:
        raise RuntimeError("百薬辞書のダウンロード先がページに見つかりません")
    (SOURCES / "hyakuyaku.zip").write_bytes(http_get(match.group(1).replace("&#038;", "&")))


def fetch_wikidata() -> None:
    for pack_id, name, pattern, partitioned, _ in WIKIDATA_GROUPS:
        print(f"    {name}")
        rows: list[dict] = []
        if partitioned:
            filters = [f'FILTER(STRSTARTS(?kana, "{c}"))' for c in KANA_INITIALS]
            filters.append('FILTER(!REGEX(?kana, "^[ぁ-ゖァ-ヺ]"))')  # かな以外で始まる読み
            for kana_filter in filters:
                rows += sparql(wikidata_query(pattern, kana_filter))
                time.sleep(1)
        else:
            rows = sparql(wikidata_query(pattern, None))
        simplified = [
            {"item": r["item"]["value"].rsplit("/", 1)[-1], "kana": r["kana"]["value"], "label": r["label"]["value"]}
            for r in rows
        ]
        (SOURCES / f"{pack_id}.json").write_text(json.dumps(simplified, ensure_ascii=False))
        print(f"      {len(simplified)} 件")


# (名前, 取得する関数, 取れなかったら止めるか)。JMdict はライセンスが新しい版への更新を求めるので、取れなければ止める。
# ほかは取れなければ前の版（models/term-dictionaries.json に載っているもの）をそのまま使う
FETCHERS = [
    ("jmdict", fetch_jmdict, True),
    ("japanpost", fetch_ken_all, False),
    ("hyakuyaku", fetch_hyakuyaku, False),
    ("wikidata", fetch_wikidata, False),
]


def fetch() -> None:
    SOURCES.mkdir(parents=True, exist_ok=True)
    fetched = []
    for name, function, required in FETCHERS:
        print(f"==> {name}")
        try:
            function()
            fetched.append(name)
        except Exception as error:  # noqa: BLE001
            if required:
                raise
            print(f"    取得できませんでした（前の版を使います）: {error}", file=sys.stderr)
    (SOURCES / "fetched.json").write_text(json.dumps({"date": date.today().isoformat(), "sources": fetched}))


# MARK: - 作成


def build_jmdict() -> list[Pack]:
    raw = gzip.open(SOURCES / "JMdict_e.gz", "rt", encoding="utf-8").read()
    created = re.search(r"<!-- JMdict created: (\d{4}-\d{2}-\d{2}) -->", raw)
    body = raw[raw.index("<JMdict>"):]
    # 分野の印などは DTD の entity で書かれている。展開すると英語の説明文になるので、名前のまま残す
    body = re.sub(
        r"&([A-Za-z0-9_-]+);",
        lambda m: m.group(0) if m.group(1) in ("amp", "lt", "gt", "quot", "apos") else m.group(1),
        body,
    )
    root = ET.fromstring(body)
    version = created.group(1) if created else "不明"
    packs = []
    field_to_pack: dict[str, Pack] = {}
    for pack_id, name, fields in JMDICT_GROUPS:
        pack = Pack(pack_id, name, "分野別の用語（JMdict）", f"JMdict の分野の印から作成（JMdict {version} 版）", [SOURCE_JMDICT])
        packs.append(pack)
        for field in fields:
            field_to_pack[field] = pack

    for entry in root.iter("entry"):
        targets = {
            field_to_pack[f.text]
            for sense in entry.iter("sense")
            for f in sense.iter("field")
            if f.text in field_to_pack
        }
        if not targets:
            continue
        kanji = [
            k.findtext("keb")
            for k in entry.findall("k_ele")
            if not {i.text for i in k.findall("ke_inf")} & JMDICT_SKIP_KANJI_INFO
        ]
        for r in entry.findall("r_ele"):
            if {i.text for i in r.findall("re_inf")} & JMDICT_SKIP_READING_INFO:
                continue
            reading = r.findtext("reb") or ""
            restricted = [x.text for x in r.findall("re_restr")]
            if entry.find("k_ele") is None or r.find("re_nokanji") is not None:
                words = [reading]  # かなだけの語（カタカナ語など。ひらがなだけなら add が捨てる）
            else:
                words = [k for k in kanji if not restricted or k in restricted]
            for pack in targets:
                for word in words:
                    # カタカナ語は「スタイラス・ペン」のように中黒で区切って書かれていることが多い。
                    # 区切らずに書く人も多いので、中黒を除いた形を先に加える
                    if "・" in word and re.fullmatch(r"[ァ-ヺー・]+", word):
                        pack.add(reading, word.replace("・", ""))
                    pack.add(reading, word)
    return packs + build_jmdict_food_and_life(root, version)


def build_jmdict_food_and_life(root: ET.Element, version: str) -> list[Pack]:
    """料理・食材・魚の辞書と、動物・植物の名前の辞書（選び方は `JMDICT_FOOD` の説明）"""
    food, life = (
        Pack(pack_id, name, JMDICT_FOOD_GROUP, f"{summary}（JMdict {version} 版から選んだもの）", [SOURCE_JMDICT])
        for pack_id, name, summary in (JMDICT_FOOD, JMDICT_LIFE)
    )
    genera = jmdict_genera(root)
    for entry in root.iter("entry"):
        targets: set[Pack] = set()
        positions: set[str] = set()
        is_first = True
        for sense in entry.iter("sense"):
            # 品詞は、書いていない語義では前の語義と同じ
            positions = {p.text for p in sense.findall("pos")} or positions
            if "n" not in positions:
                continue
            # 印も学名も無い語は、1 つめの語義が食べ物のときだけ選ぶ（「奴」「渋滞」「聖人」のような、ほかの意味が主な語を入れない）
            can_use_gloss = is_first and not {m.text for m in sense.findall("misc")} & NOT_FOOD_MISC
            is_first = False
            fields = {f.text for f in sense.findall("field")}
            if fields <= {"food"} and {m.text for m in sense.findall("misc")} & {"vulg", "X", "derog"}:
                continue
            glosses = [g.text or "" for g in sense.findall("gloss") if g.get("g_type") not in ("lit", "fig")]
            gloss = " ; ".join(glosses)
            if "food" in fields:
                targets.add(food)
            if is_life_sense(gloss, genera) and not fields - {"food", "bot", "zool", "biol", "ent", "ornith", "fish", "agric", "gardn"}:
                targets.add(life)
                if is_edible_life(glosses):
                    targets.add(food)
            elif can_use_gloss and not fields and is_food_gloss(glosses) and not NOT_FOOD.search(gloss):
                targets.add(food)
        if not targets:
            continue
        # 魚の名前などは、まれな漢字・古い漢字（rK・oK。「魳」「鱩」）も候補に出せるようにする。不規則な表記（iK・sK）は入れない
        kanji = [k.findtext("keb") or "" for k in entry.findall("k_ele")
                 if not {i.text for i in k.findall("ke_inf")} & {"iK", "sK"}]
        common = {(r.findtext("reb"), k.findtext("keb")) for r in entry.findall("r_ele") if r.find("re_pri") is not None
                  for k in entry.findall("k_ele") if k.find("ke_pri") is not None}
        for r in entry.findall("r_ele"):
            info = {i.text for i in r.findall("re_inf")}
            if info & {"ik", "ok", "rk"}:
                continue
            reading = r.findtext("reb") or ""
            restricted = [x.text for x in r.findall("re_restr")]
            if entry.find("k_ele") is None or r.find("re_nokanji") is not None:
                # 検索用の読み（sk）は、かなの表記としては使わない
                words = [] if "sk" in info else [reading]
            else:
                # 「餃子」の「ぎょうざ」のように、よく打つ読みが検索用の読みになっていることがあるので、漢字の読みとしては使う
                words = [k for k in kanji if not restricted or k in restricted]
            for word in words:
                for pack in targets:
                    if pack is food and word.replace("・", "") in JMDICT_FOOD_EXCLUDE:
                        continue
                    if "・" in word and re.fullmatch(r"[ァ-ヺー・]+", word):
                        pack.add(reading, word.replace("・", ""))
                    # 例には、よく使う語の印（ke_pri・re_pri）が付いた見出しのうち、漢字のものを先に選ぶ
                    pack.add(reading, word, 1 if (reading, word) in common else 0)
    return [food, life]


def build_hyakuyaku() -> Pack:
    pack = Pack("hyakuyaku", "薬の名前", "医療（百薬辞書）",
                "医療文書から集めた医薬品名と読み（2021年7月版。読みは自動で付けたもので誤りを含むことがある）",
                [SOURCE_HYAKUYAKU])
    with zipfile.ZipFile(SOURCES / "hyakuyaku.zip") as archive:
        name = next(n for n in archive.namelist() if n.endswith(".csv") and "__MACOSX" not in n)
        text = archive.read(name).decode("utf-8-sig")
    for row in csv.DictReader(io.StringIO(text)):
        surface = row["出現形"]
        # 用量・規格つきの名前（「フリバス錠50mg」「ミダゾラム注射液10mg「テバ」」）は、読み（ごじゅうみりぐらむ）で
        # 打つことがないので入れない。数字と括弧のない名前（「ノボラピッド注イノレット」）だけを使う
        if re.search(r"[0-9０-９「」（）()％%]", surface):
            continue
        # 英語名（「Epalrestat」）はかなの読みから出す語ではないので入れない。略語（「ＰＳＬ」）は残す
        if re.search(r"[a-zａ-ｚ]", surface) or re.search(r"\s|　", surface):
            continue
        # 例には医療文書での出現頻度が高い名前を先に選ぶ（「頻度レベル」は「5-10%」「0-5%」「出現なし」など）
        level = re.match(r"(\d+)-", row["頻度レベル"])
        pack.add(row["出現形よみ"], surface, 2 if level and int(level.group(1)) >= 5 else 1 if level else 0)
    return pack


def build_omamori() -> Pack:
    pack = Pack("omamori", "お守り辞書", "表記の言い換え",
                "縁起のよい当て字・言い換え（元氣・顔晴る・志事・最幸など）を、元の表記の別の候補として加える",
                [SOURCE_OMAMORI])
    for line in OMAMORI_LIST.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        group, reading, _original, word, _word_reading, evidence = line.split("\t")
        # 例には用例のある見出しを先に選び（活用形を補った語は後ろ）、その中では「基本」の語を先にする
        has_example = evidence.startswith("http")
        pack.add(reading, word, (2 if group == "基本" else 1) if has_example else 0)
    return pack


def clean_town(kanji: str, kana: str) -> tuple[str, str] | None:
    """町域名から括弧書き（丁目・番地の範囲など）を除く。地名として使えなければ None"""
    kanji = re.sub(r"（.*", "", kanji)
    kana = re.sub(r"[（(].*", "", kana)
    if not kanji or kanji.endswith("一円") or "以下に掲載がない場合" in kanji or "番地" in kanji:
        return None
    if re.search(r"[0-9０-９、～〜「」]", kanji):
        return None
    return kanji, kana


def build_ken_all() -> Pack:
    pack = Pack("japanpost-places", "地名（市区町村・町域）", "地名・固有名詞",
                "日本郵便の郵便番号データの都道府県・市区町村・町域の名前", [SOURCE_KEN_ALL], "place")
    with zipfile.ZipFile(SOURCES / "utf_ken_all.zip") as archive:
        text = archive.read(archive.namelist()[0]).decode("utf-8")
    for row in csv.reader(io.StringIO(text)):
        pref_kana, city_kana, town_kana, pref, city, town = row[3:9]
        pack.add(pref_kana, pref)
        pack.add(city_kana, city)
        cleaned = clean_town(town, town_kana)
        if cleaned:
            pack.add(cleaned[1], cleaned[0])
    return pack


def build_wikidata() -> list[Pack]:
    packs = []
    for pack_id, name, _, _, kind in WIKIDATA_GROUPS:
        pack = Pack(pack_id, name, "地名・固有名詞", f"Wikidata でかなの読み（P1814）が付いている{name}の項目",
                    [SOURCE_WIKIDATA], kind)
        for row in json.loads((SOURCES / f"{pack_id}.json").read_text()):
            label = row["label"]
            # 曖昧さ回避の括弧書き（「山田太郎 (政治家)」）は語の一部ではない
            label = re.sub(r"\s*[（(][^）)]*[）)]$", "", label)
            pack.add(row["kana"], label)
            # 駅は「相生駅」の形で載っている。駅名だけ（「あいおい」→ 相生）でも出るように、「駅」を除いた形も加える
            kana = row["kana"].strip()
            if pack_id == "wikidata-stations" and label.endswith("駅") and kana.endswith(("えき", "エキ")):
                pack.add(kana[:-2], label[:-1])
        packs.append(pack)
    return packs


PREVIOUS_CATALOG = ROOT / "models" / "term-dictionaries.json"
RELEASE_URL = "https://github.com/TetsuakiBaba/iroha/releases/download/term-dictionaries-v1"
ALL_SOURCES = [SOURCE_JMDICT, SOURCE_HYAKUYAKU, SOURCE_KEN_ALL, SOURCE_WIKIDATA, SOURCE_OMAMORI]


def content_sha256(pack: Pack) -> str:
    """語の一覧（注記の行を除く）の SHA-256。前の版と同じなら載せ直さない"""
    body = "\n".join(f"{r}\t{w}" for r, w in sorted(pack.pairs))
    return hashlib.sha256(body.encode("utf-8")).hexdigest()


def write_pack(pack: Pack, version: str) -> dict:
    DIST.mkdir(parents=True, exist_ok=True)
    # 同じ日に作り直しても公開中のファイルを上書きしないよう、語の一覧のハッシュの先頭をファイル名に入れる
    file_name = f"{pack.id}-{version}-{content_sha256(pack)[:8]}.tsv"
    lines = [f"# iroha 専門辞書: {pack.name}（{pack.id}、{version}）。{pack.summary}"]
    for source in pack.sources:
        lines.append(f"# 出典: {source['name']}（{source['holder']}、{source['url']}）")
        lines += [f"# {notice}" for notice in source["notices"]]
    lines += [f"# {line}" for line in COMMON_NOTICES]
    lines.append("# 形式: 読み<TAB>語")
    lines += [f"{r}\t{w}" for r, w in sorted(pack.pairs)]
    data = ("\n".join(lines) + "\n").encode("utf-8")
    (DIST / file_name).write_bytes(data)
    return {
        "id": pack.id,
        "name": pack.name,
        "group": pack.group,
        "summary": pack.summary,
        "samples": pack.samples(),
        "entries": len(pack.pairs),
        "kind": pack.kind,
        "file": {
            "url": f"{RELEASE_URL}/{file_name}",
            "bytes": len(data),
            "sha256": hashlib.sha256(data).hexdigest(),
        },
        "license": pack.license,
        "sources": [{k: source[k] for k in ("name", "holder", "license", "url", "licenseURL")} for source in pack.sources],
        "version": version,
        "contentSha256": content_sha256(pack),
    }


def write_notice(entries: list[dict], version: str) -> None:
    """Release に一緒に載せる、出典とライセンスの一覧（ライセンス文書の場所と注記）"""
    lines = [
        f"iroha 専門辞書の出典とライセンス（{version} 更新）",
        "",
        "各辞書は元データのライセンスに従って配布する。辞書ファイルの先頭の「#」行にも同じ注記がある。",
        "",
    ]
    for source in ALL_SOURCES:
        files = [
            e["file"]["url"].rsplit("/", 1)[-1] for e in entries
            if any(s["name"] == source["name"] for s in e["sources"])
        ]
        if not files:
            continue
        lines.append(f"■ {source['name']}（{source['holder']}）")
        lines.append(f"  出典: {source['url']}")
        lines.append(f"  ライセンス文書: {source['licenseURL']}")
        lines += [f"  {notice}" for notice in source["notices"]]
        lines.append(f"  辞書: {', '.join(files)}")
        lines.append("")
    lines += COMMON_NOTICES
    (DIST / "NOTICE.txt").write_text("\n".join(lines) + "\n")


def build() -> None:
    fetched = json.loads((SOURCES / "fetched.json").read_text())
    version = fetched["date"].replace("-", "")
    available = set(fetched.get("sources", [name for name, _, _ in FETCHERS]))
    # リポジトリにある一覧から作る辞書（取得が要らない）
    available.add("omamori")
    previous = {}
    if PREVIOUS_CATALOG.exists():
        previous = {e["id"]: e for e in json.loads(PREVIOUS_CATALOG.read_text())["dictionaries"]}

    # 元データごとに作る。取れなかった元データの辞書は前の版を使う
    groups: list[tuple[str, list[str], object]] = [
        ("jmdict", [g[0] for g in JMDICT_GROUPS] + [JMDICT_FOOD[0], JMDICT_LIFE[0]], build_jmdict),
        ("hyakuyaku", ["hyakuyaku"], lambda: [build_hyakuyaku()]),
        ("japanpost", ["japanpost-places"], lambda: [build_ken_all()]),
        ("wikidata", [g[0] for g in WIKIDATA_GROUPS], build_wikidata),
        ("omamori", ["omamori"], lambda: [build_omamori()]),
    ]
    DIST.mkdir(parents=True, exist_ok=True)
    for old in DIST.glob("*.tsv"):
        old.unlink()
    entries = []
    changed = 0
    for source_name, ids, builder in groups:
        if source_name not in available:
            missing = [i for i in ids if i not in previous]
            if missing:
                raise RuntimeError(f"{source_name} を取得できず、前の版もありません: {missing}")
            for pack_id in ids:
                entries.append(previous[pack_id])
                print(f"{pack_id:34} 前の版のまま（元データを取得できなかった）")
            continue
        for pack in builder():
            old = previous.get(pack.id)
            if old is not None and old.get("contentSha256") == content_sha256(pack):
                # 例は語の一覧から決まるので、前の版のままでも作り直す（例の選び方を変えたときに反映するため）
                entries.append({**old, "samples": pack.samples()})
                print(f"{pack.id:34} {old['entries']:>8,} 語  変更なし（{old['version']} 版のまま）")
                continue
            entry = write_pack(pack, version)
            entries.append(entry)
            changed += 1
            print(f"{pack.id:34} {entry['entries']:>8,} 語  {entry['file']['bytes'] / 1e6:6.2f} MB  {pack.name}（新しい版）")
    write_notice(entries, version)
    catalog = {"formatVersion": 1, "dictionaries": entries}
    (DIST / "catalog.json").write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n")
    print(f"==> 新しい版 {changed} 個。{DIST / 'catalog.json'}")


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "fetch":
        fetch()
    elif command == "build":
        build()
    else:
        print(__doc__)
        sys.exit(1)
