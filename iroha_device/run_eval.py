#!/usr/bin/env python3
"""make_audio.py の音声を iroha-cli voice で認識し、条件ごとの文字誤り率を出す。

文字誤り率（CER）は 2 通り:
  対原文  読み上げた文との比較（句読点・空白を除き NFKC で正規化）
  対orig  同じ文を say の出力そのまま（orig）で認識した結果との比較（送り方による劣化だけを見る）
「iroha」は認識結果をいろはの読みに戻して変換し直した結果（「こえ」モードで実際に入る文字列）。

使い方: python3 run_eval.py <音声dir> <結果dir> [speech|dictation ...]
"""
import os
import re
import subprocess
import sys
import unicodedata
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
CLI = os.path.join(HERE, "../../macos/.build/release/iroha-cli")
CONDS = ["orig", "pcm16", "adpcm", "adpcm_loss1", "adpcm_loss5", "adpcm_loss10",
         "pcm16_noise20", "adpcm_noise20", "pcm16_quiet", "adpcm_quiet"]
PUNCT = re.compile(r"[\s、。,.!?！？「」・]")


def norm(s):
    return PUNCT.sub("", unicodedata.normalize("NFKC", s))


def edit_distance(a, b):
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]


def recognize(files, kind):
    proc = subprocess.run([CLI, "voice", "--recognizer", kind, *files], capture_output=True,
                          encoding="utf-8", errors="replace")
    results, cur = {}, None
    for line in proc.stdout.splitlines():
        if line.startswith("== "):
            cur = line[3:]
            results[cur] = {"ms": None, "text": "", "iroha": ""}
        elif cur and line.startswith("認識（"):
            m = re.search(r"・(\d+)ms", line)
            results[cur]["ms"] = int(m.group(1)) if m else None
        elif cur and line.startswith("  認識  : "):
            results[cur]["text"] = line[len("  認識  : "):]
        elif cur and line.startswith("  iroha : "):
            results[cur]["iroha"] = line[len("  iroha : "):]
    return results, proc.stderr


def main():
    audio, out = sys.argv[1], sys.argv[2]
    kinds = sys.argv[3:] or ["speech", "dictation"]
    os.makedirs(out, exist_ok=True)
    rows = [l.rstrip("\n").split("\t") for l in open(os.path.join(audio, "manifest.tsv"), encoding="utf-8")][1:]
    for kind in kinds:
        by = {}
        for cond in CONDS:
            ext = "aiff" if cond == "orig" else "wav"
            files = [os.path.join(audio, f"{r[0]}.{cond}.{ext}") for r in rows]
            res, err = recognize(files, kind)
            if err.strip():
                print(f"[{kind}/{cond}] stderr: {err.strip()[:300]}", flush=True)
            by[cond] = {r[0]: res.get(f, {"ms": None, "text": "", "iroha": ""}) for r, f in zip(rows, files)}
            print(f"{kind}/{cond} done", flush=True)
        with open(os.path.join(out, f"results-{kind}.tsv"), "w", encoding="utf-8") as f:
            f.write("id\tcondition\ttext\trecognized\tiroha\tms\n")
            for r in rows:
                for cond in CONDS:
                    x = by[cond][r[0]]
                    f.write(f"{r[0]}\t{cond}\t{r[3]}\t{x['text']}\t{x['iroha']}\t{x['ms']}\n")
        # 集計
        lines = [f"## {kind}（{len(rows)} 発話）", "",
                 "| 条件 | CER 対原文（認識） | CER 対原文（iroha） | CER 対orig（認識） | orig と完全一致 | 空の結果 | 認識の時間の中央値 |",
                 "|---|---|---|---|---|---|---|"]
        for cond in CONDS:
            e_ref = n_ref = e_ir = e_orig = n_orig = same = empty = 0
            ms = []
            for r in rows:
                ref = norm(r[3])
                x = by[cond][r[0]]
                o = norm(by["orig"][r[0]]["text"])
                h = norm(x["text"])
                e_ref += edit_distance(ref, h); n_ref += len(ref)
                e_ir += edit_distance(ref, norm(x["iroha"]))
                e_orig += edit_distance(o, h); n_orig += max(1, len(o))
                same += h == o
                empty += h == ""
                if x["ms"] is not None:
                    ms.append(x["ms"])
            ms.sort()
            med = ms[len(ms) // 2] if ms else "-"
            lines.append(f"| {cond} | {100 * e_ref / n_ref:.2f}% | {100 * e_ir / n_ref:.2f}% | "
                         f"{100 * e_orig / n_orig:.2f}% | {same}/{len(rows)} | {empty} | {med}ms |")
        text = "\n".join(lines) + "\n"
        print(text, flush=True)
        with open(os.path.join(out, f"summary-{kind}.md"), "w", encoding="utf-8") as f:
            f.write(text)


if __name__ == "__main__":
    main()
