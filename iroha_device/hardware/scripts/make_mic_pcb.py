"""iroha mic の基板を作る（KiCad 10 の pcbnew。KiCad に付いている Python で実行する）。

    /Applications/KiCad/KiCad.app/Contents/Frameworks/Python.framework/Versions/3.9/bin/python3 \
        scripts/make_mic_pcb.py

座標は基板の左上を (0, 0) とした mm（右が +x、下が +y）。ケースのスクリプト（make_mic_case.py）も同じ値を使うので、
動かしたら両方を合わせる（値は mic_layout.py にまとめてある）。

回路（全部で 4 本）:
  D0（XIAO の 1 番）— 声のキー（ソケットの 1 番）— GND
  D1（XIAO の 2 番）— Enter のキー（ソケットの 2 番）— GND
XIAO は USB-C を基板の上の短い辺に向けて置く（mic_layout.XIAO_ROT）
  電池 + — 基板の BAT+ の穴 —（短い線）— XIAO の裏の BAT+ のパッド
  電池 − — GND（XIAO の 13 番）
"""
import os
import sys

import pcbnew

sys.path.insert(0, os.path.dirname(__file__))
import mic_layout as L  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "iroha-mic", "pcb")
SEEED = os.path.join(HERE, "..", "third_party", "seeed-footprints", "New_XIAO_Series_Footprints")
KICAD_FP = "/Applications/KiCad/KiCad.app/Contents/SharedSupport/footprints"
ORIGIN = (100.0, 100.0)  # KiCad の画面上で基板を置く位置


def P(x, y):
    return pcbnew.VECTOR2I(pcbnew.FromMM(ORIGIN[0] + x), pcbnew.FromMM(ORIGIN[1] + y))


def R(x, y):  # 部品の中の相対座標
    return pcbnew.VECTOR2I(pcbnew.FromMM(x), pcbnew.FromMM(y))


def S(w, h=None):
    return pcbnew.VECTOR2I(pcbnew.FromMM(w), pcbnew.FromMM(h if h is not None else w))


board = pcbnew.NewBoard(os.path.join(OUT, "iroha-mic.kicad_pcb"))
ds = board.GetDesignSettings()
ds.SetBoardThickness(pcbnew.FromMM(1.6))

nets = {}
for name in ["GND", "VOICE", "ENTER", "VBAT"]:
    n = pcbnew.NETINFO_ITEM(board, name)
    board.Add(n)
    nets[name] = n

# --- 外形 ---
def edge(x1, y1, x2, y2):
    s = pcbnew.PCB_SHAPE(board)
    s.SetShape(pcbnew.SHAPE_T_SEGMENT)
    s.SetStart(P(x1, y1))
    s.SetEnd(P(x2, y2))
    s.SetLayer(pcbnew.Edge_Cuts)
    s.SetWidth(pcbnew.FromMM(0.1))
    board.Add(s)


def edge_arc(cx, cy, sx, sy, angle):
    s = pcbnew.PCB_SHAPE(board)
    s.SetShape(pcbnew.SHAPE_T_ARC)
    s.SetCenter(P(cx, cy))
    s.SetStart(P(sx, sy))
    s.SetArcAngleAndEnd(pcbnew.EDA_ANGLE(angle, pcbnew.DEGREES_T), True)
    s.SetLayer(pcbnew.Edge_Cuts)
    s.SetWidth(pcbnew.FromMM(0.1))
    board.Add(s)


W, H, r = L.PCB_W, L.PCB_H, L.PCB_R
edge(r, 0, W - r, 0)
edge(W, r, W, H - r)
edge(W - r, H, r, H)
edge(0, H - r, 0, r)
edge_arc(W - r, r, W - r, 0, 90)
edge_arc(W - r, H - r, W, H - r, 90)
edge_arc(r, H - r, r, H, 90)
edge_arc(r, r, 0, r, 90)


def add(fp, ref, x, y, rot=0, value=""):
    fp.SetReference(ref)
    if value:
        fp.SetValue(value)
    fp.SetPosition(P(x, y))
    if rot:
        fp.SetOrientationDegrees(rot)
    board.Add(fp)
    return fp


# --- XIAO（ピンヘッダで挿す。Seeed の DIP の部品からスルーホールだけを使う） ---
xiao = pcbnew.FootprintLoad(SEEED, "XIAO-nRF52840-DIP")
# 端子は 1 回の巡回で扱う（Remove のあとの Pads() は Python から回せない。KiCad 10.0.9）
pin_net = {1: "VOICE", 2: "ENTER", 13: "GND"}
for pad in list(xiao.Pads()):
    if pad.GetAttribute() == pcbnew.PAD_ATTRIB_SMD:
        xiao.Remove(pad)
        continue
    # Seeed の部品の穴は φ0.889。ふつうのピンヘッダ（0.64 角、対角 0.9）には狭いので φ1.0 にする
    pad.SetDrillSize(S(1.0))
    pad.SetSize(S(1.7))
    n = int(pad.GetNumber())
    if n in pin_net:
        pad.SetNet(nets[pin_net[n]])
add(xiao, "U1", L.XIAO_X, L.XIAO_Y, rot=L.XIAO_ROT, value="XIAO nRF52840 Sense")


def single_pad_fp(ref, x, y, net, drill, size, value):
    fp = pcbnew.FOOTPRINT(board)
    pad = pcbnew.PAD(fp)
    pad.SetAttribute(pcbnew.PAD_ATTRIB_PTH)
    pad.SetShape(pcbnew.PAD_SHAPE_CIRCLE)
    pad.SetSize(S(size))
    pad.SetDrillSize(S(drill))
    pad.SetLayerSet(pcbnew.PAD.PTHMask())
    pad.SetNumber("1")
    pad.SetNet(nets[net])
    fp.Add(pad)
    add(fp, ref, x, y, value=value)
    return fp


# XIAO の裏の BAT+ のパッドの真下に穴を開け、短い線でつなぐ
single_pad_fp("TP1", L.VBAT_HOLE[0], L.VBAT_HOLE[1], "VBAT", 1.0, 1.8, "BAT+ to XIAO")


# --- 電池の線を付けるパッド（2.0mm 間隔。JST PH の縦型も挿せる） ---
bat = pcbnew.FOOTPRINT(board)
for i, (num, dx) in enumerate([("1", -1.0), ("2", 1.0)]):
    pad = pcbnew.PAD(bat)
    pad.SetAttribute(pcbnew.PAD_ATTRIB_PTH)
    pad.SetShape(pcbnew.PAD_SHAPE_RECTANGLE if num == "1" else pcbnew.PAD_SHAPE_CIRCLE)
    pad.SetSize(S(1.7))
    pad.SetDrillSize(S(1.0))
    pad.SetLayerSet(pcbnew.PAD.PTHMask())
    pad.SetNumber(num)
    pad.SetFPRelativePosition(R(dx, 0))
    pad.SetNet(nets["GND" if num == "1" else "VBAT"])
    bat.Add(pad)
add(bat, "J1", L.BAT_PADS[0], L.BAT_PADS[1], value="LiPo 3.7V")


# --- Kailh Choc v1（PG1350）とホットスワップのソケット（CPG135001S30、裏） ---
def choc(ref, x, y, sig_pad, sig_net):
    fp = pcbnew.FOOTPRINT(board)

    def npth(px, py, d):
        pad = pcbnew.PAD(fp)
        pad.SetAttribute(pcbnew.PAD_ATTRIB_NPTH)
        pad.SetShape(pcbnew.PAD_SHAPE_CIRCLE)
        pad.SetSize(S(d))
        pad.SetDrillSize(S(d))
        pad.SetLayerSet(pcbnew.PAD.UnplatedHoleMask())
        pad.SetFPRelativePosition(R(px, py))
        fp.Add(pad)

    npth(0, 0, 3.4)  # 中央の軸（Kailh の推奨 φ3.40）
    npth(-5.5, 0, 1.9)  # 両脇の足（φ1.90、間隔 11.00）
    npth(5.5, 0, 1.9)
    npth(0, -5.95, 3.0)  # ソケットの筒（φ3.00）
    npth(5.0, -3.75, 3.0)
    for num, (px, py) in [("1", (-3.275, -5.95)), ("2", (8.275, -3.75))]:
        pad = pcbnew.PAD(fp)
        pad.SetAttribute(pcbnew.PAD_ATTRIB_SMD)
        pad.SetShape(pcbnew.PAD_SHAPE_RECTANGLE)
        pad.SetSize(S(2.6))
        ls = pcbnew.LSET()
        ls.AddLayer(pcbnew.B_Cu)
        ls.AddLayer(pcbnew.B_Mask)
        ls.AddLayer(pcbnew.B_Paste)
        pad.SetLayerSet(ls)
        pad.SetNumber(num)
        pad.SetFPRelativePosition(R(px, py))
        pad.SetNet(nets[sig_net if num == sig_pad else "GND"])
        fp.Add(pad)
    # キーの外形（表の印刷。ソケットの穴に掛からない大きさ）
    for (x1, y1, x2, y2) in [(-7.6, -7.6, 7.6, -7.6), (7.6, -7.6, 7.6, 7.6), (7.6, 7.6, -7.6, 7.6), (-7.6, 7.6, -7.6, -7.6)]:
        s = pcbnew.PCB_SHAPE(fp)
        s.SetShape(pcbnew.SHAPE_T_SEGMENT)
        s.SetStart(R(x1, y1))
        s.SetEnd(R(x2, y2))
        s.SetLayer(pcbnew.F_SilkS)
        s.SetWidth(pcbnew.FromMM(0.12))
        fp.Add(s)
    add(fp, ref, x, y, value="Kailh Choc v1 + hotswap")
    return fp


choc("SW1", L.VOICE_KEY[0], L.VOICE_KEY[1], "1", "VOICE")  # 声は左の縁から来るので 1 番（左）
choc("SW2", L.ENTER_KEY[0], L.ENTER_KEY[1], "2", "ENTER")  # Enter は右の縁から来るので 2 番（右）

# M2 のねじの穴（穴だけ。FootprintLoad を 2 回呼ぶと 2 回目が失敗するので自分で作る。KiCad 10.0.9）
for i, (x, y) in enumerate(L.MOUNT_HOLES):
    fp = pcbnew.FOOTPRINT(board)
    pad = pcbnew.PAD(fp)
    pad.SetAttribute(pcbnew.PAD_ATTRIB_NPTH)
    pad.SetShape(pcbnew.PAD_SHAPE_CIRCLE)
    pad.SetSize(S(2.2))
    pad.SetDrillSize(S(2.2))
    pad.SetLayerSet(pcbnew.PAD.UnplatedHoleMask())
    fp.Add(pad)
    add(fp, f"H{i + 1}", x, y, value="M2")


# --- 配線 ---
def track(points, net, width, layer):
    for (x1, y1), (x2, y2) in zip(points, points[1:]):
        t = pcbnew.PCB_TRACK(board)
        t.SetStart(P(x1, y1))
        t.SetEnd(P(x2, y2))
        t.SetWidth(pcbnew.FromMM(width))
        t.SetLayer(layer)
        t.SetNet(nets[net])
        board.Add(t)


for name, pts, width, layer in L.TRACKS:
    track(pts, name, width, pcbnew.F_Cu if layer == "F" else pcbnew.B_Cu)


# --- 銅の面（GND）とアンテナの下の禁止区域 ---
def rect_zone(x1, y1, x2, y2, layer, net=None, keepout=False):
    z = pcbnew.ZONE(board)
    z.SetLayer(layer)
    o = pcbnew.SHAPE_POLY_SET()  # z.Outline() は Python から使えない（KiCad 10.0.9）
    o.NewOutline()
    for (x, y) in [(x1, y1), (x2, y1), (x2, y2), (x1, y2)]:
        o.Append(P(x, y))
    z.SetOutline(o)
    if keepout:
        z.SetIsRuleArea(True)
        ls = pcbnew.LSET()
        ls.AddLayer(pcbnew.F_Cu)
        ls.AddLayer(pcbnew.B_Cu)
        z.SetLayerSet(ls)
        z.SetDoNotAllowTracks(True)
        z.SetDoNotAllowVias(True)
        z.SetDoNotAllowZoneFills(True)
        z.SetDoNotAllowPads(False)
        z.SetDoNotAllowFootprints(False)
        z.SetZoneName("antenna keepout")
    else:
        z.SetNet(net)
        z.SetLocalClearance(pcbnew.FromMM(0.3))
        z.SetMinThickness(pcbnew.FromMM(0.25))
        z.SetPadConnection(pcbnew.ZONE_CONNECTION_THERMAL)
    board.Add(z)
    return z


for layer in (pcbnew.F_Cu, pcbnew.B_Cu):
    rect_zone(0, 0, W, H, layer, nets["GND"])
rect_zone(*L.ANTENNA_KEEPOUT, pcbnew.F_Cu, keepout=True)


# --- 印刷 ---
def text(s, x, y, size=1.0, layer=pcbnew.F_SilkS, mirror=False):
    t = pcbnew.PCB_TEXT(board)
    t.SetText(s)
    t.SetPosition(P(x, y))
    t.SetLayer(layer)
    t.SetTextSize(S(size))
    t.SetTextThickness(pcbnew.FromMM(size * 0.15))
    if mirror:
        t.SetMirrored(True)
    board.Add(t)


text("iroha mic v0.1", W / 2, H - 1.6, 1.0)
text("iroha mic v0.1  2026-12-18", W / 2, H - 1.6, 0.9, pcbnew.B_SilkS, mirror=True)
text("-", L.BAT_PADS[0] - 1.0, L.BAT_PADS[1] - 2.0, 1.2)
text("+", L.BAT_PADS[0] + 1.0, L.BAT_PADS[1] - 2.0, 1.2)
text("BAT+", L.VBAT_HOLE[0] + 2.5, L.VBAT_HOLE[1] + 3.0, 0.8, pcbnew.B_SilkS, mirror=True)
text("VOICE", L.VOICE_KEY[0], L.VOICE_KEY[1] + 8.2, 0.9, pcbnew.B_SilkS, mirror=True)
text("ENTER", L.ENTER_KEY[0], L.ENTER_KEY[1] + 8.2, 0.9, pcbnew.B_SilkS, mirror=True)

filler = pcbnew.ZONE_FILLER(board)
filler.Fill(board.Zones())
path = os.path.join(OUT, "iroha-mic.kicad_pcb")
pcbnew.SaveBoard(path, board)

# 部品の名前と値は印刷しない（穴の上に重なる）。Python から文字の表示を切り替えられないので、保存した文書に hide を足す
import re  # noqa: E402

src = open(path).read()
src = re.sub(r'(\(property "(?:Reference|Value)" "[^"]*"\n\t+\(at [^)]*\)\n\t+\(layer "[^"]*"\)\n)(\t+)',
             r'\1\2(hide yes)\n\2', src)
open(path, "w").write(src)
print("saved")
