# ライセンス

## 評価セット全体

iroha-bench-v1.1 は Creative Commons Attribution-ShareAlike 4.0 International（CC BY-SA 4.0）で配布します。
https://creativecommons.org/licenses/by-sa/4.0/

各項目は元の出典のライセンスにも従います。項目ごとのライセンスと出典の表記は `iroha-bench-v1.1.jsonl` の
`license` と `attribution` にあります。

## 出典ごとのライセンスと表記

### LLM-jp Corpus v4（`llmjp_kaken` / `llmjp_egov` / `llmjp_patent` / `llmjp_aozora`）

CC BY 4.0（https://creativecommons.org/licenses/by/4.0/）

出典: LLM-jp Corpus v4（https://gitlab.llm-jp.nii.ac.jp/datasets/llm-jp-corpus-v4）ja/ja_kaken・ja/ja_e-gov・
ja/ja_patent・ja/ja_aozorabunko、LLM-jp コーパス構築 WG、CC BY 4.0。文への分割・読みの付与など加工して作成。
e-Gov の項目には法令番号を、青空文庫の項目には作品名と著者名を、各項目の `attribution` に記しています。

科研費の研究概要は KAKEN（科学研究費助成事業データベース、国立情報学研究所、https://kaken.nii.ac.jp/）に由来します。
この評価セットは国立情報学研究所が作成したものではありません。

### RealPersonaChat（`realpersonachat`）

CC BY-SA 4.0。出典: RealPersonaChat（nu-dialogue、https://github.com/nu-dialogue/real-persona-chat）。
発話の本文だけを取り出し加工して作成。

### Multi-Relational Multi-Party Chat Corpus（`mrmp`）

CC BY-SA 4.0。出典: Multi-Relational Multi-Party Chat Corpus（nu-dialogue、
https://github.com/nu-dialogue/multi-relational-multi-party-chat-corpus）。発話の本文だけを取り出し加工して作成。

### JMRD（`jmrd`）

CC BY-SA 4.0。出典: JMRD（京都大学 黒橋・褚・村脇研究室、https://github.com/ku-nlp/JMRD）。
発話の本文だけを取り出し加工して作成。

### J-CRe3（`jcre3`）

CC BY-SA 4.0。出典: J-CRe3（理化学研究所 ほか、https://github.com/riken-grp/J-CRe3）。
書き起こしの表層だけを取り出し加工して作成。

### 感想付きニュース雑談対話コーパス（`newschat`）

MIT License。出典: 感想付きニュース雑談対話コーパス（https://github.com/fukanarita/newschat-with-impression）。
ユーザ役の発話の本文だけを取り出し加工して作成。

```
MIT License

Copyright (c) 2023 Fuka Narita

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
