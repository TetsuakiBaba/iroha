# testdata

**このディレクトリの役割: 評価セット（Git で追跡する）。** 学習データを作るのは `../dataset/iroha-typo-normalizer/`、
学習は `../training/`（どちらも作ったデータは追跡しない）。全体の構成はルートの README.md の「ディレクトリ構成」節。

| パス | 中身 | Git |
|---|---|---|
| `eval.tsv` | かな漢字変換の独自評価セット（読み → 期待する変換、40 文） | 追跡 |
| `speed/` | 変換速度の計測の手順（macOS・Windows・Linux 共通）と集計スクリプト `summarize.py`、計測の記録 | 追跡 |
| `iroha/typo/` | 打ち間違いの訂正の書き下ろしベンチ（200 件。説明は同ディレクトリの README.md） | 追跡 |
| `ajimee/` | AJIMEE-Bench（`evaluation_items.json`、CC BY-SA 3.0）。取得して置く | 追跡しない |
| `iroha-bench-v1/` | かな漢字変換モデルの評価セット iroha-bench-v1（3,253 項目、AJIMEE-Bench と同じ形式）。LLM-jp Corpus v4 を含むので国外へ再配布しない。作り方は `../dataset/iroha-typo-normalizer/README.md`、測り方と結果は `../experiments/iroha-bench/README.md` | `release/`（公開用）だけ追跡 |
| `iroha-bench-v1.1/` | iroha-bench-v1 の読みの誤り 148 項目を直した版（2026-11-28。項目・正解は v1 と同じ。論文の数字は v1）。直した一覧 `release/reading-fixes.tsv` は、読みの誤りを自動で見つける方法（LLM など）の評価の正解にも使う | `release/`（公開用）だけ追跡 |
