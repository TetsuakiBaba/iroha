"""iroha mic の部品の位置（基板とケースのスクリプトが共有する）。

座標は基板の左上を (0, 0) とした mm（右が +x、下が +y、上から見た向き）。
XIAO の中の位置は Seeed の外形図（XIAO-nRF52840-Sense-DXF、v1.1）から読んだ。部品の中心からの値で、
USB-C が右（+x）を向いた向きで書いてある。基板の上では XIAO を 90° 回し、USB-C を上（−y、基板の上の短い辺）に向ける
（2026-12-18、利用者の指定。正面から見て上の端に充電の口）。回したあとの位置は xiao_at() で求める。
"""

PCB_W = 30.0
PCB_H = 88.0
PCB_R = 2.0  # 角の丸み
PCB_T = 1.6

XIAO_L = 21.0  # USB-C を除いた長さ（USB-C の向き）
XIAO_W = 17.8
XIAO_USB_END = 12.05  # 中心から USB-C の口の面まで
XIAO_PCB_T = 1.2  # XIAO の基板の厚さ（未確認。ノギスで測る）
HEADER_GAP = 2.5  # ピンヘッダの樹脂の高さ（基板の上面から XIAO の下面まで）
USB_H = 3.3  # USB-C の受け口の高さ（XIAO の上面から）
USB_W = 9.0

# XIAO の中心。USB-C が上（−y）を向き、USB-C の口の面が基板の上の縁にそろう位置
XIAO_ROT = 90  # KiCad の向き（度、画面で左回り）
XIAO_X = PCB_W / 2
XIAO_Y = XIAO_USB_END


def xiao_at(d):
    """XIAO の中の位置（USB-C が +x の向きでの中心からの値）を基板の座標にする。USB-C を −y に向けるので (dx, dy) → (dy, −dx)"""
    dx, dy = d
    return (XIAO_X + dy, XIAO_Y - dx)


# XIAO の上の部品（中心からの相対位置、USB-C が +x の向き。外形図から読んだ。ケースの穴の位置に使う）
XIAO_MIC = (-9.0, 4.55)  # マイク（MSM261D3526H1CPM）
XIAO_ANTENNA = (-9.4, -1.8)  # チップアンテナ
XIAO_RGB_LED = (7.7, 5.7)  # 赤・緑・青の LED
XIAO_CHG_LED = (9.7, 5.6)  # 充電中に赤く点く LED（XIAO が自分で点ける）
XIAO_BAT_PLUS = (0.29, -4.4)  # 裏の BAT+ のパッド

VBAT_HOLE = xiao_at(XIAO_BAT_PLUS)

VOICE_KEY = (15.0, 45.0)
ENTER_KEY = (15.0, 70.0)
KEY_PITCH = ENTER_KEY[1] - VOICE_KEY[1]

BAT_PADS = (15.0, 84.0)  # 電池の線を付ける 2 つのパッドの中心（− が左、+ が右）
MOUNT_HOLES = [(15.0, 30.0), (5.0, 84.0), (25.0, 84.0)]  # M2

# アンテナの下には銅を置かない（XIAO の USB-C と反対の端。下の列のピンの手前から XIAO の端の先まで、XIAO の幅より少し広く）
ANTENNA_KEEPOUT = (3.6, xiao_at((-7.62, 0))[1] + 1.1, 26.4, XIAO_Y + XIAO_L / 2 + 3.5)


def _pin(n):
    """XIAO の n 番のピンの位置（1〜7 = D0〜D6、8〜14 = D7〜D10・3V3・GND・5V）。
    USB-C が +x の向きで 1〜7 が上の列（1 が USB-C の側）、8〜14 が下の列（14 が USB-C の側）。
    回したあとは 1〜7 が左の列、8〜14 が右の列になり、どちらも上（USB-C の側）から 1 番・14 番が並ぶ"""
    if n <= 7:
        return xiao_at((7.62 - 2.54 * (n - 1), -7.62))
    return xiao_at((-7.62 + 2.54 * (n - 8), 7.62))


D0 = _pin(1)
D1 = _pin(2)
_GAP_12_13 = (_pin(12)[1] + _pin(13)[1]) / 2  # 右の列の 12 番（3V3）と 13 番（GND）の間
_GAP_4_5 = (_pin(4)[1] + _pin(5)[1]) / 2  # 左の列の 4 番（D3）と 5 番（D4）の間

LEFT_RAIL = 2.2  # 左の縁に沿う線の x
RIGHT_RAIL = PCB_W - 2.2  # 右の縁に沿う線の x

# 配線（名前、点の並び、幅、層）。F = 表、B = 裏
TRACKS = [
    # D0 → 声のキーのソケットの 1 番（左の縁に沿って下ろす）
    ("VOICE", [D0, (LEFT_RAIL + 2.0, D0[1]), (LEFT_RAIL, D0[1] + 2.0), (LEFT_RAIL, VOICE_KEY[1] - 5.95 - 2.0),
               (LEFT_RAIL + 2.0, VOICE_KEY[1] - 5.95), (VOICE_KEY[0] - 3.275, VOICE_KEY[1] - 5.95)], 0.25, "B"),
    # D1 → Enter のキーのソケットの 2 番（XIAO の下をくぐり、右の列の 12 番と 13 番の間を抜けて右の縁に沿って下ろす）
    ("ENTER", [D1, (D1[0] + 1.27, _GAP_12_13), (RIGHT_RAIL - 1.5, _GAP_12_13), (RIGHT_RAIL, _GAP_12_13 + 1.5),
               (RIGHT_RAIL, ENTER_KEY[1] - 3.75), (ENTER_KEY[0] + 8.275, ENTER_KEY[1] - 3.75)], 0.25, "B"),
    # BAT+ の穴 → 電池の + のパッド（左の列の 4 番と 5 番の間を抜けて左の縁に沿って下ろす。表）
    ("VBAT", [VBAT_HOLE, (VBAT_HOLE[0] - (_GAP_4_5 - VBAT_HOLE[1]), _GAP_4_5), (LEFT_RAIL + 1.5, _GAP_4_5),
              (LEFT_RAIL, _GAP_4_5 + 1.5), (LEFT_RAIL, 78.0), (LEFT_RAIL + 2.8, 80.8), (BAT_PADS[0] - 1.0, 80.8),
              (BAT_PADS[0] + 1.0, 82.8), (BAT_PADS[0] + 1.0, BAT_PADS[1])], 0.3, "F"),
]
