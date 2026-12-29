#!/usr/bin/env python3
"""キーボードから届く音声を模した音声ファイルを作る（標準ライブラリだけ）。

読み上げ（say）の音声を 16kHz・16bit・モノラルにし、次の条件の WAV を作る:
  orig        say の出力そのまま（22.05kHz）
  pcm16       16kHz・16bit の PCM（キーボードで ADPCM にしない場合）
  adpcm       IMA ADPCM 4bit（20ms = 320 標本ごとに 1 パケット。パケットの先頭に予測値と段の番号の 4 バイト）
  adpcm_loss1/5/10  ADPCM のパケットを 1/5/10% 落とす（落ちた 20ms は無音）
  pcm16_noise20, adpcm_noise20   白色雑音を SN 比 20dB で足してから
  pcm16_quiet, adpcm_quiet       音量を -30dB にしてから（口から離れたマイク・利得が低いときを模す）

使い方: python3 make_audio.py <出力dir>
"""
import math
import os
import random
import struct
import subprocess
import sys
import wave
from array import array

HERE = os.path.dirname(os.path.abspath(__file__))
VOICES = ["Kyoko (Enhanced)", "Otoya (Enhanced)", "Kyoko", "Eddy (日本語（日本）)"]
VOICE_IDS = ["kyokoE", "otoyaE", "kyoko", "eddy"]
RATE = 16000
PACKET = 320  # 20ms

# IMA ADPCM の表
STEP = [7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88,
        97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660,
        4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818,
        18500, 20350, 22385, 24623, 27086, 29794, 32767]
INDEX = [-1, -1, -1, -1, 2, 4, 6, 8]


def clamp16(v):
    return -32768 if v < -32768 else 32767 if v > 32767 else v


def adpcm_encode_packet(samples, pred, idx):
    """1 パケットを符号化。先頭の予測値・段はパケットに書く（パケットが落ちても次から戻れる）"""
    header = (pred, idx)
    codes = []
    for s in samples:
        step = STEP[idx]
        diff = s - pred
        code = 0
        if diff < 0:
            code = 8
            diff = -diff
        delta = step >> 3
        if diff >= step:
            code |= 4; diff -= step; delta += step
        step >>= 1
        if diff >= step:
            code |= 2; diff -= step; delta += step
        step >>= 1
        if diff >= step:
            code |= 1; delta += step
        pred = clamp16(pred - delta if code & 8 else pred + delta)
        idx = min(88, max(0, idx + INDEX[code & 7]))
        codes.append(code)
    return header, codes, pred, idx


def adpcm_decode_packet(header, codes):
    pred, idx = header
    out = []
    for code in codes:
        step = STEP[idx]
        delta = step >> 3
        if code & 4: delta += step
        if code & 2: delta += step >> 1
        if code & 1: delta += step >> 2
        pred = clamp16(pred - delta if code & 8 else pred + delta)
        idx = min(88, max(0, idx + INDEX[code & 7]))
        out.append(pred)
    return out


def adpcm_roundtrip(samples, loss=0.0, rng=None):
    pred, idx = 0, 0
    out = []
    lost = 0
    for start in range(0, len(samples), PACKET):
        chunk = samples[start:start + PACKET]
        header, codes, pred, idx = adpcm_encode_packet(chunk, pred, idx)
        if loss and rng.random() < loss:
            out.extend([0] * len(chunk))
            lost += 1
        else:
            out.extend(adpcm_decode_packet(header, codes))
    return out, lost


def read_wav(path):
    with wave.open(path) as w:
        assert w.getnchannels() == 1 and w.getsampwidth() == 2 and w.getframerate() == RATE
        a = array("h")
        a.frombytes(w.readframes(w.getnframes()))
        return list(a)


def write_wav(path, samples):
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(array("h", [clamp16(int(round(s))) for s in samples]).tobytes())


def rms(samples):
    return math.sqrt(sum(s * s for s in samples) / max(1, len(samples)))


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    sentences = [l.strip() for l in open(os.path.join(HERE, "sentences.txt"), encoding="utf-8") if l.strip()]
    rng = random.Random(20261211)
    manifest = []
    for vi, (voice, vid) in enumerate(zip(VOICES, VOICE_IDS)):
        for si, text in enumerate(sentences):
            base = f"{vid}-{si:02d}"
            orig = os.path.join(out, f"{base}.orig.aiff")
            subprocess.run(["say", "-v", voice, "-o", orig, text], check=True)
            pcm_path = os.path.join(out, f"{base}.pcm16.wav")
            subprocess.run(["afconvert", "-f", "WAVE", "-d", f"LEI16@{RATE}", "-c", "1", orig, pcm_path], check=True)
            pcm = read_wav(pcm_path)
            level = rms(pcm)
            noise_rms = level / (10 ** (20 / 20))
            noisy = [s + rng.gauss(0, noise_rms) for s in pcm]
            quiet = [s * (10 ** (-30 / 20)) for s in pcm]
            quiet = [clamp16(int(round(s))) for s in quiet]
            noisy = [clamp16(int(round(s))) for s in noisy]
            conds = {
                "adpcm": adpcm_roundtrip(pcm)[0],
                "adpcm_loss1": adpcm_roundtrip(pcm, 0.01, rng)[0],
                "adpcm_loss5": adpcm_roundtrip(pcm, 0.05, rng)[0],
                "adpcm_loss10": adpcm_roundtrip(pcm, 0.10, rng)[0],
                "pcm16_noise20": noisy,
                "adpcm_noise20": adpcm_roundtrip(noisy)[0],
                "pcm16_quiet": quiet,
                "adpcm_quiet": adpcm_roundtrip(quiet)[0],
            }
            for name, samples in conds.items():
                write_wav(os.path.join(out, f"{base}.{name}.wav"), samples)
            # ADPCM の量子化の雑音の大きさ（元の PCM との SN 比）
            dec = conds["adpcm"]
            err = rms([a - b for a, b in zip(pcm, dec)])
            manifest.append((base, voice, si, text, len(pcm) / RATE, 20 * math.log10(level / max(err, 1e-9))))
            print(base, f"{len(pcm) / RATE:.2f}s", f"ADPCM SNR {manifest[-1][5]:.1f}dB", flush=True)
    with open(os.path.join(out, "manifest.tsv"), "w", encoding="utf-8") as f:
        f.write("id\tvoice\tsentence\ttext\tseconds\tadpcm_snr_db\n")
        for m in manifest:
            f.write("\t".join(str(x) for x in m) + "\n")


if __name__ == "__main__":
    main()
