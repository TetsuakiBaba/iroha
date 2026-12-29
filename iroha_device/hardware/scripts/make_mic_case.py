"""iroha mic のケース（上と下の 2 つ）を作る（CadQuery）。

    ~/iroha-keyboard-build/cad-venv/bin/python scripts/make_mic_case.py

基板の座標（mic_layout.py。左上が原点で下が +y）をそのまま使い、CadQuery では Y = -y にする。高さ z はケースの底面が 0。

重なり（下から）:
  床 1.4 / 電池の空き 5.6/ ホットスワップのソケット（基板の下に 1.85）/ 基板 1.6 / 基板の上 1.0 の隙間 /
  キーの板（Choc の推奨 1.2。上面が基板の上 2.2）/ キーの周りの穴 / 上面
XIAO の上は空洞にして、マイクの穴・LED の穴・USB-C の口（上の短い辺の壁）を開ける。
上下は M2 のねじ 3 本で、下から下のケース → 基板 → 上のケースの下穴に締める（基板を挟む）。
上のケースの壁は底まで伸び、下のケース（底の蓋）の壁の外側に重なる（2026-12-29、利用者の提案。寸法は LAP_*）。

確かめていない寸法（実物で測って直す値）は CHECK の印を付けた。
"""
import os
import sys

import cadquery as cq

sys.path.insert(0, os.path.dirname(__file__))
import mic_layout as L  # noqa: E402

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "iroha-mic", "case")
os.makedirs(OUT, exist_ok=True)

# --- 寸法 ---
GAP = 0.2  # 基板とケースの隙間
WALL = 1.8
FLOOR = 1.4
# 四隅は、直線から少しずつ曲がり始める曲線（円弧とのつなぎ目が見えない形）にする。CORNER_A は曲がり始めの位置。
# 7.5 で半径 5.8 の円弧と同じだけ角が落ちる。基板の角（半径 2）との間に 1.0 mm の壁を残せる上限
CORNER_A = 7.5
EDGE_FILLET = 1.6  # 上面の縁の丸み。大きくすると USB-C の口の上の橋が 1.0 mm を割る
EDGE_FILLET_BOTTOM = 0.4  # 上のケースの下端の外側の丸み（四隅の壁は 1.05 しかないので小さく）

BATTERY = (20.5, 31.0, 5.3)  # EEMB LP502030 の資料の寸法（幅・長さ・厚さ）。電池を変えるときは資料の値に直す
# 電池を囲う壁の内側に足す余裕（幅・長さ）。ナイロン（SLS）の公差 ±0.3 で縮んでも電池が入る大きさ。
# 2026-12-29 までは名前から決めた 20 x 30 に 0.6 を足した 20.6 x 30.6 で、31 mm の電池が入らず壁を切る必要があった
BATTERY_CLEAR = 1.0
BATTERY_SPACE = 5.6  # 電池の高さの空き。ここを変えるとケースの厚さが変わる
BATTERY_CENTER = (15.0, 55.0)
SOCKET_T = 1.85  # Kailh CPG135001S30 の厚さ（データシート）

PCB_BOTTOM = FLOOR + BATTERY_SPACE + SOCKET_T + 0.25
PCB_TOP = PCB_BOTTOM + L.PCB_T
# 上下の重なり。基板の横は壁が 1.8 しかなく 2 枚に分けられない（ナイロンの最小の壁 1.0）ので、基板の下面より下で重ねる。
#   外側 = 上のケースの壁 1.5 / 横の隙間 0.3 / 内側 = 下のケースの壁 1.2（上の端が基板を載せる棚になる）
# 側面に合わせ目を出さないように、上のケースの壁を底まで伸ばし、下のケースを底の蓋にする
SEAM_GAP = 0.4  # 机に当たるのは下のケース。上のケースの下端はこの分だけ浮かせる
LAP_GAP = 0.3  # 横の隙間（ナイロンの公差 ±0.3 の分）。CHECK: 印刷してはめ合いを見る
LAP_OUTER = 1.5  # 上のケースの壁の厚さ
LAP_INNER = 1.2  # 下のケースの壁の厚さ
SKIRT_BOTTOM = SEAM_GAP  # 上のケースの下端
LAP = PCB_BOTTOM - SKIRT_BOTTOM
# Choc v1（Kailh PG1350、CPG135001D01）の寸法はデータシートの外形図（2020-09-21 版）による:
#   上のハウジングのつば 15.00 角・厚さ 0.80、下のハウジング 13.80 角、つばの下面から底面まで 2.20、
#   底面からつめの先まで 1.30、軸の上端からつばの下面まで 5.80、足 3.00・中心の軸 2.65（底面から）
# スイッチは板では留めず、ソケットだけで留める（2026-12-25、利用者の判断）。スイッチを先にソケットに挿し、
# 上のケースを上から被せるので、板の穴はつば（15.00）が通る大きさにする。つばの下面は板の上面にそろう。
# 板で留める形（穴 13.80、外側から挿してから被せる）は、先にソケットに挿すと被せられなかった（README の「組み立てで起きたこと」）
PLATE_TOP = PCB_TOP + 2.2  # Choc v1 の板の上面（基板の上 2.2 = つばの下面から底面まで）
PLATE_T = 1.2
XIAO_TOP = PCB_TOP + L.HEADER_GAP + L.XIAO_PCB_T  # CHECK: ピンヘッダと XIAO の厚さ
CEILING = XIAO_TOP + L.USB_H + 0.4  # XIAO の上の空洞の天井
TOP = CEILING + 2.0  # ケースの上面（全体で同じ高さ）

KEY_WELL = (18.5, 17.5)  # キーの周りの穴（キーキャップ 17.5 x 16.5 に 0.5 ずつの隙間）。CHECK: キーキャップ
WELL_RIM = 0.5  # 穴の縁の丸み
PLATE_CUT = 15.6  # つば 15.00 が通る穴。ナイロン（SLS）は穴が縮み ±0.3 ずれるので 0.3 ずつ広げた（v2 の 14.0 から）

USB_OPEN = (12.0, 5.6)  # USB-C の口（ケーブルの根元の樹脂が入る大きさ）。高さは口の上の橋を 1.0 mm 以上にするため 5.6（2026-12-18、JLC3DP の指摘）
USB_RECESS = 0.8
# マイクの穴は横長のスリット 1 本。上面の左右の中央に置き、右の端の半円の中心をマイクの真上にする
# （全体を抜く。一部だけ溝にすると、真上から見て色が分かれた。長さは、小部屋の壁が両脇のピンヘッダの先に当たらない上限）
MIC_SLIT_W = 1.5  # ナイロンの最小の穴
MIC_BOX_WALL = 1.0  # スリットの下の小部屋の壁（ナイロンの最小の壁 1.0 mm）
MIC_TUBE_GAP = 0.8  # 音の筒の下端とマイクの上面の隙間。CHECK
MIC_H = 1.0  # マイクの高さ（XIAO の上面から）
# LED は穴を開けず、内側から薄くした所を透かして光らせる。光が足りなければ、内側のくぼみに合わせて φ2.2 の穴を開ければよい
LED_POCKET = 2.6  # 薄くする所の径
LED_SKIN = 1.0  # 残す厚さ（ナイロンの最小の壁）

SCREW_HOLE = 2.3
SCREW_HEAD = (4.2, 2.0)  # 下から入れる M2 の頭の穴（径・深さ）
PILOT = 1.6  # 上のケースの下穴（M2 をねじ込む）
BOSS_D = 6.4  # 下のケースの M2 の頭の穴（φ4.2）の周りを 1.1 mm にする（5.0 では 0.4 mm。2026-12-18、JLC3DP の指摘）

OUT_W = L.PCB_W + 2 * (GAP + WALL)
OUT_H = L.PCB_H + 2 * (GAP + WALL)
CX, CY = L.PCB_W / 2, L.PCB_H / 2


def XY(x, y):
    return (x, -y)


def box(x1, y1, x2, y2, z1, z2, r=0.0):
    """基板の座標の矩形（x1..x2, y1..y2）を z1..z2 の高さに伸ばす"""
    w, h = abs(x2 - x1), abs(y2 - y1)
    s = cq.Workplane("XY").workplane(offset=z1).center((x1 + x2) / 2, -(y1 + y2) / 2).rect(w, h)
    s = s.extrude(z2 - z1)
    if r > 0:
        s = s.edges("|Z").fillet(min(r, w / 2 - 0.01, h / 2 - 0.01))
    return s


def cyl(x, y, d, z1, z2):
    return cq.Workplane("XY").workplane(offset=z1).center(*XY(x, y)).circle(d / 2).extrude(z2 - z1)


def outline(z1, z2, inset=0.0):
    """外形を inset だけ内側に寄せた形。角は端の曲率が 0 の 5 次のベジエ曲線"""
    x1, y1 = -GAP - WALL + inset, -GAP - WALL + inset
    x2, y2 = L.PCB_W + GAP + WALL - inset, L.PCB_H + GAP + WALL - inset
    a = CORNER_A - 1.293 * inset  # 角の斜めの向きでも、壁の厚さが inset の差になる
    V = lambda x, y: cq.Vector(x, -y, z1)
    edges, start, prev = [], None, None
    for (cx, cy), (ux, uy), (vx, vy) in (((x2, y1), (-1, 0), (0, 1)), ((x2, y2), (0, -1), (-1, 0)),
                                         ((x1, y2), (1, 0), (0, -1)), ((x1, y1), (0, 1), (1, 0))):
        pts = [V(cx + ux * a * k, cy + uy * a * k) for k in (1, 0.65, 0.3)] + \
              [V(cx + vx * a * k, cy + vy * a * k) for k in (0.3, 0.65, 1)]
        if prev is None:
            start = pts[0]
        else:
            edges.append(cq.Edge.makeLine(prev, pts[0]))
        edges.append(cq.Edge.makeBezier(pts))
        prev = pts[-1]
    edges.append(cq.Edge.makeLine(prev, start))
    wire = cq.Wire.assembleEdges(edges)
    return cq.Workplane(obj=cq.Solid.extrudeLinear(wire, [], cq.Vector(0, 0, z2 - z1)))


# ========== 下のケース ==========
bottom = outline(0, PCB_BOTTOM, inset=LAP_OUTER + LAP_GAP)
# 上の端の外側は被せやすいように斜めに落とし、底の縁は机に当たる角を落とす
bottom = bottom.faces(">Z").edges().chamfer(0.3).faces("<Z").edges().chamfer(0.3)
# その内側の空間（壁の上の端に基板の縁を載せる）
shelf = LAP_OUTER + LAP_GAP + LAP_INNER - GAP - WALL  # 基板の縁から内側へ載る幅
bottom = bottom.cut(outline(FLOOR, PCB_BOTTOM + 0.01, inset=GAP + WALL + shelf))
# 電池を囲う低い壁
bx, by = BATTERY_CENTER
bw, bl = BATTERY[0] + BATTERY_CLEAR, BATTERY[1] + BATTERY_CLEAR
rib = box(bx - bw / 2 - 1.0, by - bl / 2 - 1.0, bx + bw / 2 + 1.0, by + bl / 2 + 1.0, FLOOR, FLOOR + 2.0).cut(
    box(bx - bw / 2, by - bl / 2, bx + bw / 2, by + bl / 2, FLOOR, FLOOR + 2.0))
# 電池の線を通す切れ目（パッドのある下側）
rib = rib.cut(box(bx - 3.0, by + bl / 2 - 0.5, bx + 3.0, by + bl / 2 + 1.5, FLOOR, FLOOR + 2.0))
bottom = bottom.union(rib)
# ねじの柱
for (x, y) in L.MOUNT_HOLES:
    bottom = bottom.union(cyl(x, y, BOSS_D, FLOOR - 0.01, PCB_BOTTOM))
    bottom = bottom.cut(cyl(x, y, SCREW_HOLE, 0, PCB_BOTTOM + 0.01))
    bottom = bottom.cut(cyl(x, y, SCREW_HEAD[0], 0, SCREW_HEAD[1]))

# ========== 上のケース ==========
top = outline(SKIRT_BOTTOM, TOP)
top = top.faces(">Z").edges().fillet(EDGE_FILLET)
top = top.faces("<Z").edges().fillet(EDGE_FILLET_BOTTOM)
# 下のケースの壁が入る所（基板の下面の少し上まで）
top = top.cut(outline(SKIRT_BOTTOM - 0.01, PCB_BOTTOM + 0.3, inset=LAP_OUTER))
# かぶせるときに基板の角が通る所（四隅は外形の丸みが大きく、壁の内側が基板の角より内に来る）
top = top.cut(box(-GAP, -GAP, L.PCB_W + GAP, L.PCB_H + GAP, SKIRT_BOTTOM - 0.01, PCB_BOTTOM + 0.3, r=L.PCB_R + GAP))
# 基板が入る所（横の隙間 GAP）と、基板の上 1.0 の隙間（ソケットのはんだ・Choc の下の部分）
top = top.cut(box(-GAP, -GAP, L.PCB_W + GAP, L.PCB_H + GAP, PCB_BOTTOM, PLATE_TOP - PLATE_T, r=L.PCB_R + GAP))
# XIAO の上の空洞（ピンヘッダ・XIAO・USB-C）
xiao_x1 = L.XIAO_X - L.XIAO_W / 2 - 1.0
xiao_x2 = L.XIAO_X + L.XIAO_W / 2 + 1.0
xiao_y2 = L.XIAO_Y + L.XIAO_L / 2 + 0.8
top = top.cut(box(xiao_x1, -GAP, xiao_x2, xiao_y2, PCB_TOP - 0.01, CEILING, r=1.0))
# キーの板の穴とキーの周りの穴
for (kx, ky) in (L.VOICE_KEY, L.ENTER_KEY):
    top = top.cut(box(kx - PLATE_CUT / 2, ky - PLATE_CUT / 2, kx + PLATE_CUT / 2, ky + PLATE_CUT / 2,
                      PCB_TOP, TOP + 1))
    top = top.cut(box(kx - KEY_WELL[0] / 2, ky - KEY_WELL[1] / 2, kx + KEY_WELL[0] / 2, ky + KEY_WELL[1] / 2,
                      PLATE_TOP, TOP + 1, r=1.5))
    rim_edges = [e for e in top.faces(">Z").edges().vals()
                 if abs(e.Center().x - kx) < KEY_WELL[0] / 2 + 0.1 and abs(-e.Center().y - ky) < KEY_WELL[1] / 2 + 0.1]
    top = top.newObject(rim_edges).fillet(WELL_RIM)
# 電池の線のはんだの逃げ
top = top.cut(box(L.BAT_PADS[0] - 3.0, L.BAT_PADS[1] - 2.0, L.BAT_PADS[0] + 3.0, L.BAT_PADS[1] + 2.0,
                  PCB_TOP - 0.01, PCB_TOP + 2.5, r=0.8))
# ねじの下穴（基板の上の隙間を埋める柱から上へ）
for (x, y) in L.MOUNT_HOLES:
    top = top.union(cyl(x, y, BOSS_D, PCB_TOP, PLATE_TOP - PLATE_T + 0.01))
    top = top.cut(cyl(x, y, PILOT, PCB_TOP - 0.01, TOP - 2.0))
# LED の穴（赤・緑・青の LED の上）
lx, ly = L.xiao_at(L.XIAO_RGB_LED)
# マイク: 上面のスリットの下に、マイクのすぐ上まで壁を下ろした小部屋を作る（ケースの中の響きを拾わないように）
mx, my = L.xiao_at(L.XIAO_MIC)
slit_x2 = mx + MIC_SLIT_W / 2
slit_x1 = 2 * CX - slit_x2
tube_bottom = XIAO_TOP + MIC_H + MIC_TUBE_GAP
hw = MIC_SLIT_W / 2
# スリットの下の小部屋（下が開いた筒）
inner = (slit_x1 - 0.3, my - 1.6, slit_x2 + 0.3, my + 1.6)
top = top.union(box(inner[0] - MIC_BOX_WALL, inner[1] - MIC_BOX_WALL, inner[2] + MIC_BOX_WALL, inner[3] + MIC_BOX_WALL,
                    tube_bottom, CEILING + 0.01, r=1.0))
top = top.cut(box(*inner, tube_bottom - 0.01, CEILING - 0.01 + 0.01, r=0.6))
slit = (cq.Workplane("XY").workplane(offset=CEILING).center(*XY((slit_x1 + slit_x2) / 2, my))
        .slot2D(slit_x2 - slit_x1, MIC_SLIT_W, 0).extrude(TOP - CEILING + 1.0))
top = top.cut(slit)
top = top.newObject([e for e in top.faces(">Z").edges().vals() if abs(-e.Center().y - my) < 1.0
                     and slit_x1 - 0.1 < e.Center().x < slit_x2 + 0.1]).fillet(0.3)
# LED: 薄くした所の下に、横へ光が漏れないように壁を下ろす。左は USB-C の受け口があるので開けておく（受け口の金属が壁になる）
usb_right = L.XIAO_X + L.USB_W / 2 + 0.4
led_bottom = XIAO_TOP + 1.5  # CHECK: XIAO の上の部品に当たらない高さ
guard = box(usb_right, ly - LED_POCKET / 2 - 1.0, lx + LED_POCKET / 2 + 1.0, ly + LED_POCKET / 2 + 1.0, led_bottom, CEILING + 0.01)
guard = guard.cut(box(usb_right - 1.0, ly - LED_POCKET / 2, lx + LED_POCKET / 2, ly + LED_POCKET / 2, led_bottom - 0.01, CEILING))
top = top.union(guard)
top = top.cut(cyl(lx, ly, LED_POCKET, CEILING - 0.01, TOP - LED_SKIN))
# USB-C の口（上の短い辺の壁。基板の y=0 の側で、CadQuery では +Y の側）。
# XZ の作業面は法線が −Y なので、壁の外（+Y）に置いて内へ押し出す
usb_z = XIAO_TOP + L.USB_H / 2
outside = GAP + WALL + 2.0
usb = (cq.Workplane("XZ").workplane(offset=-outside).center(L.XIAO_X, usb_z)
       .slot2D(USB_OPEN[0], USB_OPEN[1], 0).extrude(outside + 1.0))
top = top.cut(usb)
# 口の周りの外側を 0.8 削り、USB-C の口の面から外面までを 1.2 にする（差し込みが浅いケーブルのため）。
# 削る所は、口と同じ中心の半円を下にした U の字。上は、上面の縁の丸みの途中で自然に消える（上面には届かない）
rim = USB_OPEN[1] / 2 + 1.1
recess_low = usb_z - rim - 3.0
half = USB_OPEN[0] / 2 + 1.1
ry = -GAP - WALL + USB_RECESS
# 周りは外へ広がる斜めの面にし、外側の角を丸めて、上面の縁の丸みとなじませる
SLOPE = 50  # 斜めの面の傾き（度。口の向きから測る）
arc = half - rim
usb_recess = (cq.Workplane("XZ").workplane(offset=ry).center(L.XIAO_X, usb_z)
              .moveTo(-half, 6.0).lineTo(-half, 0).radiusArc((-arc, -rim), -rim).lineTo(arc, -rim)
              .radiusArc((half, 0), -rim).lineTo(half, 6.0).close().extrude(-3.0, taper=-SLOPE))
before = top
top = top.cut(usb_recess)
# 斜めの面と外の面の境目
rims = [e for e in top.val().Edges() if e.Center().y > GAP + WALL - 0.7 and e.Center().z > recess_low
        and all(abs(e.Center().sub(o.Center()).Length) > 1e-3 for o in before.val().Edges())
        and any(abs(e.positionAt(t).y - (GAP + WALL)) < 1e-3 for t in (0.0, 0.5, 1.0))]
RIM_FILLET = 0.8
top = top.newObject(rims).fillet(RIM_FILLET) if rims else top
# ========== 確かめ用の中身（印刷しない） ==========
pcb = box(0, 0, L.PCB_W, L.PCB_H, PCB_BOTTOM, PCB_TOP, r=L.PCB_R)
xiao = box(L.XIAO_X - L.XIAO_W / 2, L.XIAO_Y - L.XIAO_L / 2, L.XIAO_X + L.XIAO_W / 2, L.XIAO_Y + L.XIAO_L / 2,
           PCB_TOP + L.HEADER_GAP, XIAO_TOP, r=1.5)
usb_end_y = L.XIAO_Y - L.XIAO_USB_END  # USB-C の口の面（基板の上の縁にそろう）
usb_body = box(L.XIAO_X - L.USB_W / 2, usb_end_y, L.XIAO_X + L.USB_W / 2, usb_end_y + 7.4,
               XIAO_TOP, XIAO_TOP + L.USB_H, r=1.0)
battery = box(bx - BATTERY[0] / 2, by - BATTERY[1] / 2, bx + BATTERY[0] / 2, by + BATTERY[1] / 2,
              FLOOR, FLOOR + BATTERY[2], r=1.0)
parts = [pcb, xiao, usb_body, battery]
for (kx, ky) in (L.VOICE_KEY, L.ENTER_KEY):
    parts.append(box(kx - 7.5, ky - 7.5, kx + 7.5, ky + 7.5, PLATE_TOP, PLATE_TOP + 3.0))  # 板より上の本体
    parts.append(box(kx - 8.75, ky - 8.25, kx + 8.75, ky + 8.25, PLATE_TOP + 4.5, PLATE_TOP + 7.0, r=1.0))  # キーキャップ（推定）
    parts.append(box(kx - 4.8, ky - 9.4, kx + 4.8, ky - 2.55, PCB_BOTTOM - SOCKET_T, PCB_BOTTOM))  # ソケット（大まか）

cq.exporters.export(top, os.path.join(OUT, "iroha-mic-top.stl"))
cq.exporters.export(bottom, os.path.join(OUT, "iroha-mic-bottom.stl"))
cq.exporters.export(top, os.path.join(OUT, "iroha-mic-top.step"))
cq.exporters.export(bottom, os.path.join(OUT, "iroha-mic-bottom.step"))

assy = cq.Assembly()
assy.add(bottom, name="bottom", color=cq.Color(0.85, 0.85, 0.82, 1))
assy.add(top, name="top", color=cq.Color(0.95, 0.95, 0.92, 0.6))
for i, p in enumerate(parts):
    assy.add(p, name=f"part{i}", color=cq.Color(0.2, 0.5, 0.3, 1) if i == 0 else cq.Color(0.3, 0.3, 0.35, 1))
assy.save(os.path.join(OUT, "iroha-mic-assembly.step"))

# 確かめ用の値と、中身がケースに当たっていないか
print(f"外形 {OUT_W:.1f} x {OUT_H:.1f} x {TOP:.1f} mm")
print(f"基板の下面 z={PCB_BOTTOM:.2f} 上面 z={PCB_TOP:.2f} 板の上面 z={PLATE_TOP:.2f} XIAO の上面 z={XIAO_TOP:.2f} 天井 z={CEILING:.2f}")
print(f"キーキャップの上面（推定）z={PLATE_TOP + 7.0:.2f}  上面との差 {PLATE_TOP + 7.0 - TOP:+.2f}")
print(f"USB-C の口の面からケースの外面まで {GAP + WALL - USB_RECESS - (0.0 - usb_end_y):.2f} mm")
for n in (7, 8):
    px, py = L._pin(n)
    v = top.intersect(cyl(px, py, 1.6, XIAO_TOP, CEILING)).solids().vals()
    print(f"ピンヘッダ {n} 番の真上の空き: {'天井まで' if not v else '小部屋の壁がある'}")
names = ["基板", "XIAO", "USB-C", "電池"]
for i, p in enumerate(parts[:4]):
    for nm, shell in (("上", top), ("下", bottom)):
        v = p.intersect(shell).val().Volume() if p.intersect(shell).vals() else 0.0
        if v > 0.01:
            print(f"  当たり: {names[i]} と{nm}のケース {v:.2f} mm3")
print(f"マイクのスリット x {slit_x1:.2f}〜{slit_x2:.2f}・y {my - hw:.2f}〜{my + hw:.2f}（LED x={lx:.2f}、マイク x={mx:.2f}）")
print(f"上のケースの下端 z={SKIRT_BOTTOM:.2f}、重なり {LAP:.1f} mm、上と下のケースの当たり "
      f"{sum(v.Volume() for v in top.intersect(bottom).solids().vals()):.3f} mm3")
print(f"電池を囲う壁の内側 {bw:.1f} x {bl:.1f} mm、電池の上からソケットの下まで {PCB_BOTTOM - SOCKET_T - FLOOR - BATTERY[2]:.2f} mm")
print(f"体積 上 {top.val().Volume() / 1000:.1f} cm3、下 {bottom.val().Volume() / 1000:.1f} cm3")

# 確かめ用の画像（断面）。各部品を平面で切った線を色分けして描く
import matplotlib  # noqa: E402
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from OCP.BRepAlgoAPI import BRepAlgoAPI_Section  # noqa: E402
from OCP.gp import gp_Pln, gp_Pnt, gp_Dir  # noqa: E402


def section_lines(shape, origin, normal):
    sec = BRepAlgoAPI_Section(shape.val().wrapped, gp_Pln(gp_Pnt(*origin), gp_Dir(*normal)))
    sec.Build()
    out = []
    for e in cq.Shape.cast(sec.Shape()).Edges():
        pts = [e.positionAt(t) for t in [i / 12 for i in range(13)]]
        out.append(pts)
    return out


bodies = [("上のケース", top, "#888888"), ("下のケース", bottom, "#555555"), ("基板", pcb, "#2a7a3a"),
          ("XIAO", xiao, "#1f5fbf"), ("USB-C", usb_body, "#1f5fbf"), ("電池", battery, "#c0392b")] + \
         [("キー", p, "#8e44ad") for p in parts[4:]]
plt.rcParams["font.family"] = "Hiragino Sans"
fig, axes = plt.subplots(2, 1, figsize=(14, 7), gridspec_kw={"height_ratios": [1, 1]})
for ax, (title, origin, normal, h) in zip(axes, [
        ("基板の x=15（XIAO の中心）で縦に切った断面（左が上端の USB-C の側、右が下端）", (L.XIAO_X, 0, 0), (1, 0, 0), lambda p: (-p.y, p.z)),
        (f"XIAO の中心（y={L.XIAO_Y:.2f}）で横に切った断面（左が左側、右が右側）", (0, -L.XIAO_Y, 0), (0, 1, 0), lambda p: (p.x, p.z))]):
    for name, shp, col in bodies:
        for pts in section_lines(shp, origin, normal):
            xs, ys = zip(*[h(p) for p in pts])
            ax.plot(xs, ys, color=col, lw=1.0)
    ax.set_aspect("equal")
    ax.set_title(title)
    ax.grid(True, lw=0.3)
fig.tight_layout()
fig.savefig(os.path.join(OUT, "preview-sections.png"), dpi=130)
