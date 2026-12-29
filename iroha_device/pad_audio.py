#!/usr/bin/env python3
"""音声の終わりに無音 0.4 秒を足した複製を作る（IME の `VoiceSession` が認識器に渡すときと同じ。
iroha-cli voice のファイルの認識は足さないので、DictationTranscriber が最後の 1 拍を落とす）。

使い方: python3 pad_audio.py <音声dir> <出力dir>
        python3 pad_audio.py --one <音声.wav> <出力.wav>
"""
import os
import shutil
import subprocess
import sys
import tempfile
import wave

PAD = 0.4


def pad_wav(src, dst):
    with wave.open(src) as w:
        params = w.getparams()
        frames = w.readframes(w.getnframes())
    silence = b"\x00" * (int(params.framerate * PAD) * params.sampwidth * params.nchannels)
    with wave.open(dst, "wb") as w:
        w.setparams(params)
        w.writeframes(frames + silence)


def main():
    if sys.argv[1] == "--one":
        return pad_wav(sys.argv[2], sys.argv[3])
    src, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)
    shutil.copy(os.path.join(src, "manifest.tsv"), out)
    tmp = tempfile.mkdtemp()
    for name in sorted(os.listdir(src)):
        path = os.path.join(src, name)
        if name.endswith(".wav"):
            pad_wav(path, os.path.join(out, name))
        elif name.endswith(".aiff"):
            a = os.path.join(tmp, "a.wav")
            b = os.path.join(tmp, "b.wav")
            subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", path, a], check=True)
            pad_wav(a, b)
            subprocess.run(["afconvert", "-f", "AIFF", "-d", "BEI16", b, os.path.join(out, name)], check=True)


if __name__ == "__main__":
    main()
