#!/usr/bin/env python3
"""XIAO BLE Sense とスイッチ 3 個の試験用の回路図（左）とブレッドボードの配線図（右）を SVG で書き出す。"""
import os
o = []
BLK, GRY = '#222', '#8a8a8a'
COL = ['#d98a00', '#2a8f3c', '#2468c8']
def line(pts, c=BLK, w=2.5, dash='none'):
    p = ' '.join(f'{x},{y}' for x, y in pts)
    o.append(f'<polyline points="{p}" fill="none" stroke="{c}" stroke-width="{w}" stroke-linejoin="round" stroke-linecap="round" stroke-dasharray="{dash}"/>')
def text(x, y, s, size=17, a='start', c=BLK, b=False):
    w = 'bold' if b else 'normal'
    o.append(f'<text x="{x}" y="{y}" font-size="{size}" text-anchor="{a}" fill="{c}" font-weight="{w}">{s}</text>')
def rect(x, y, w, h, fill='none', st=BLK, sw=2.5, r=6, extra=''):
    o.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{fill}" stroke="{st}" stroke-width="{sw}" {extra}/>')
def dot(x, y, r=5, c=BLK, fill=None): o.append(f'<circle cx="{x}" cy="{y}" r="{r}" fill="{fill or c}" stroke="{c}" stroke-width="2"/>')
def gnd(x, y, c=BLK):
    for i, w in enumerate((18, 11, 4)): line([(x-w, y+i*7), (x+w, y+i*7)], c)
def nc(x, y): line([(x-6, y-6), (x+6, y+6)], GRY, 2); line([(x-6, y+6), (x+6, y-6)], GRY, 2)

L = ['D0', 'D1', 'D2', 'D3', 'D4', 'D5', 'D6']; R = ['5V', 'GND', '3V3', 'D10', 'D9', 'D8', 'D7']
KEY = ['F13（声）', 'F16', 'F17']

# ---- 回路図 ----
text(40, 50, '回路図', 24, b=True)
X0, X1, Y0, P = 380, 600, 190, 58
rect(X0, 140, X1-X0, 450, '#f7f7f2'); rect(455, 122, 70, 36, '#ddd'); text(490, 146, 'USB-C', 15, 'middle')
text(490, 345, 'XIAO BLE', 19, 'middle', b=True); text(490, 370, 'Sense', 19, 'middle', b=True); text(490, 394, 'nRF52840', 14, 'middle', GRY)
BUS = 130
for i in range(7):
    y = Y0 + i*P
    text(X0+10, y+6, L[i], 17, b=i < 3); text(X1-10, y+6, R[i], 17, 'end', b=R[i] == 'GND')
    if i < 3:
        line([(X0, y), (290, y)], COL[i]); line([(200, y), (BUS, y)])
        dot(290, y, 5, BLK, '#fff'); dot(200, y, 5, BLK, '#fff'); line([(204, y-4), (284, y-24)])
        text(245, y-32, f'SW{i+1}  {KEY[i]}', 15, 'middle'); dot(BUS, y)
    else: line([(X0, y), (350, y)], GRY, 2); nc(350, y)
    if R[i] == 'GND': line([(X1, y), (700, y), (700, y+14)]); gnd(700, y+14); text(725, y+26, 'GND', 15)
    else:
        line([(X1, y), (630, y)], GRY, 2); nc(630, y)
        if i in (0, 2): text(645, y+6, 'つながない', 15, c='#c02020', b=True)
line([(BUS, Y0), (BUS, Y0+2*P+60)]); gnd(BUS, Y0+2*P+60); text(BUS+27, Y0+2*P+72, 'GND', 15)
# RST（なくてもよい）
line([(490, 590), (490, 640)], GRY, 2, '7 6'); dot(490, 645, 5, GRY, '#fff'); dot(490, 705, 5, GRY, '#fff'); line([(486, 649), (466, 700)], GRY, 2)
line([(490, 710), (490, 735)], GRY, 2, '7 6'); gnd(490, 735, GRY); text(490, 580, 'RST（裏の端子）', 14, 'middle', GRY)
text(512, 672, 'なくてもよい。素早く 2 回', 15, c=GRY); text(512, 693, 'つなぐと書き込み状態になる', 15, c=GRY)

# ---- 配線図 ----
text(800, 50, 'ブレッドボードの配線（部品面が上、USB が上）', 24, b=True)
p, y0, bx = 26, 190, 1060
cx = {c: bx + p*i for i, c in enumerate('abcde')} | {c: bx + p*(7+i) for i, c in enumerate('fghij')}
RM, RP = 970, 996
rect(950, 100, 510, 420, '#fbfaf5', '#bbb', 2, 10)
for x, s, c in ((RM, '−', '#2468c8'), (RP, '＋', '#c02020'), (1410, '＋', '#c02020'), (1436, '−', '#2468c8')):
    text(x, 128, s, 18, 'middle', c, True)
    for r in range(12): dot(x, y0+r*p, 3, '#bbb')
for r in range(12):
    text(1033, y0+r*p+5, r+1, 13, 'middle', GRY)
    for c in cx: dot(cx[c], y0+r*p, 3, '#bbb')
for c in cx: text(cx[c], 148, c, 13, 'middle', GRY)
cxm = (cx['c']+cx['g'])/2
rect(cxm-91, 161, 182, 215, '#2d3436', BLK, 2, 10, 'fill-opacity="0.94"'); rect(cxm-32, 150, 64, 46, '#ccc', '#888', 2, 5); text(cxm, 178, 'USB', 14, 'middle')
for i in range(7):
    y = y0+i*p
    for c, n, dx, a in (('c', L[i], 11, 'start'), ('g', R[i], -11, 'end')):
        dot(cx[c], y, 5, '#e6c35c'); text(cx[c]+dx, y+5, n, 14, a, '#fff' if i > 2 and c == 'c' or n not in ('5V', '3V3', 'GND', 'D0', 'D1', 'D2') else '#ffd75e', True)
text(cxm, 300, 'XIAO', 15, 'middle', '#fff', True)
# スイッチ
SY = [190, 280, 370]; CH = [None, 932, 946]
for i, sy in enumerate(SY):
    rect(838, sy-28, 66, 56, '#e9eef5', BLK, 2); text(871, sy-3, f'SW{i+1}', 16, 'middle', b=True); text(871, sy+17, ['F13 声', 'F16', 'F17'][i], 13, 'middle')
    ty = y0+i*p
    line([(904, sy), (cx['a'], ty)] if i == 0 else [(904, sy), (CH[i], sy), (CH[i], ty), (cx['a'], ty)], COL[i], 4)
    dot(cx['a'], ty, 5, COL[i]); line([(838, sy), (815, sy)], BLK, 4); dot(815, sy, 4)
line([(815, 190), (815, y0+10*p), (RM, y0+10*p)], BLK, 4); dot(RM, y0+10*p, 5)
line([(cx['j'], y0+p), (1380, y0+p), (1380, y0+9*p), (RM, y0+9*p)], BLK, 4); dot(cx['j'], y0+p, 5); dot(RM, y0+9*p, 5)

for r in (0, 1, 2, 9):  # 線に隠れた行番号を描き直す
    rect(1022, y0+r*p-10, 22, 20, '#fbfaf5', 'none', 0, 4); text(1033, y0+r*p+5, r+1, 13, 'middle', GRY)

ny = 566
for s in ('1. USB ケーブルを抜いてから配線する。',
          '2. XIAO は左の列を c、右の列を g に挿す（1〜7 行目）。',
          '3. a1 = D0、a2 = D1、a3 = D2 をスイッチの片方の足へ。',
          '4. j2 = GND を左の「−」の列へ。スイッチのもう片方の足も「−」へ。',
          '5. 1 行目の右（5V）と 3 行目の右（3V3）には何も挿さない。',
          '6. まず SW1 だけでよい。抵抗・ダイオードは不要。スイッチに向きはない。'):
    text(815, ny, s, 17); ny += 30
open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'test-circuit.svg'), 'w', encoding='utf-8').write(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1500 780" width="1500" height="780" font-family="Hiragino Sans, sans-serif"><rect width="1500" height="780" fill="#fff"/>'
    '<line x1="775" y1="30" x2="775" y2="750" stroke="#ddd" stroke-width="2"/>' + '\n'.join(o) + '</svg>')
