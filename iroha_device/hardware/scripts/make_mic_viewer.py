"""iroha mic のケースと中身を、ブラウザで回して見られる 1 枚の HTML にする（確かめ用）。
    ~/iroha-keyboard-build/cad-venv/bin/python scripts/make_mic_viewer.py
make_mic_case.py を実行して形を受け取り、部品ごとに STL にして HTML に埋め込む。
表示には three.js（MIT）を使い、このマシンにある three 0.168 を HTML に埋め込む（ネットにつながっていなくても開ける）。
"""
import base64
import json
import os
import runpy
import tempfile

import cadquery as cq

HERE = os.path.dirname(os.path.abspath(__file__))
g = runpy.run_path(os.path.join(HERE, "make_mic_case.py"))
OUT = os.path.join(HERE, "..", "iroha-mic", "case", "iroha-mic-3d.html")
THREE = os.environ.get("THREE_DIR", os.path.expanduser("~/iroha-keyboard-build/three"))  # three.js 0.168 の 3 つのファイル（README の「作り方」）
three_src = {
    "three": open(os.path.join(THREE, "build", "three.module.min.js")).read(),
    "orbit": open(os.path.join(THREE, "examples", "jsm", "controls", "OrbitControls.js")).read(),
    "stl": open(os.path.join(THREE, "examples", "jsm", "loaders", "STLLoader.js")).read(),
}

parts = g["parts"]
# parts の並び: 基板・XIAO・USB-C・電池、そのあとキーごとに（板より上の本体・キーキャップ・ソケット）を声・Enter の順
items = [
    ("top", "上のケース", g["top"], "#f2efe6", 1, "top"),
    ("bottom", "下のケース", g["bottom"], "#9a9a96", 1, "bottom"),
    ("pcb", "基板", parts[0], "#2f7d46", 1, "mid"),
    ("xiao", "XIAO", parts[1], "#1d3f7a", 1, "mid"),
    ("usb", "USB-C", parts[2], "#c8c8cc", 1, "mid"),
    ("battery", "電池", parts[3], "#b9c4cf", 1, "bottom"),
    ("sw1", "声のキーのスイッチ", parts[4], "#333338", 1, "keys"),
    ("cap1", "声のキーのキーキャップ", parts[5], "#e07a2f", 1, "keys"),
    ("sock1", "ソケット", parts[6], "#d9c9a0", 1, "mid"),
    ("sw2", "Enter のスイッチ", parts[7], "#333338", 1, "keys"),
    ("cap2", "Enter のキーキャップ", parts[8], "#dedbd2", 1, "keys"),
    ("sock2", "ソケット", parts[9], "#d9c9a0", 1, "mid"),
]

meshes = []
with tempfile.TemporaryDirectory() as tmp:
    for key, name, shape, color, _, group in items:
        path = os.path.join(tmp, key + ".stl")
        cq.exporters.export(shape, path, tolerance=0.02, angularTolerance=0.1)
        with open(path, "rb") as f:
            data = base64.b64encode(f.read()).decode()
        meshes.append({"key": key, "name": name, "color": color, "group": group, "stl": data})

info = {
    "size": f"{g['OUT_W']:.1f} x {g['OUT_H']:.1f} x {g['TOP']:.1f} mm",
}

html = """<!DOCTYPE html>
<html lang="ja"><head><meta charset="utf-8"><title>iroha mic の 3D モデル（試作 v0.1）</title>
<style>
html,body{margin:0;height:100%;font-family:"Hiragino Sans",sans-serif;background:#f4f4f2;color:#222}
#ui{position:absolute;top:12px;left:12px;background:rgba(255,255,255,.92);padding:12px 14px;border-radius:8px;
 box-shadow:0 1px 4px rgba(0,0,0,.15);font-size:13px;line-height:1.7;max-width:300px}
#ui h1{font-size:15px;margin:0 0 4px}
#ui label{display:block;cursor:pointer}
#ui .sw{display:inline-block;width:10px;height:10px;border-radius:2px;margin-right:6px;vertical-align:middle;border:1px solid #888}
#ui .row{margin-top:8px}
#ui button{font:inherit;margin:2px 4px 2px 0}
#note{color:#666;font-size:12px}
</style>
</head><body>
<div id="ui">
<h1>iroha mic（試作 v0.1）</h1>
<div id="note">外形 __SIZE__。ドラッグで回す・ホイールで拡大・右ドラッグで動かす</div>
<div class="row" id="list"></div>
<div class="row">上のケースの透け具合 <input id="op" type="range" min="0" max="100" value="100"></div>
<div class="row">分解 <input id="ex" type="range" min="0" max="100" value="0"></div>
<div class="row"><button data-v="iso">斜め</button><button data-v="top">上</button><button data-v="bottom">下</button>
<button data-v="usb">USB-C の側（上の端）</button><button data-v="side">横</button></div>
<div id="note">キーキャップ・XIAO・電池は推定の寸法の箱。ソケットは大まかな形</div>
</div>
<script type="module">
// three.js（MIT、Copyright 2010-2024 three.js authors）を埋め込んだ文字列から読む
const SRC = __THREE__;
const url = t => URL.createObjectURL(new Blob([t], {type:"text/javascript"}));
const threeUrl = url(SRC.three);
const fix = t => t.replace(/from\s+['"]three['"]/g, `from "${threeUrl}"`);
const THREE = await import(threeUrl);
const {OrbitControls} = await import(url(fix(SRC.orbit)));
const {STLLoader} = await import(url(fix(SRC.stl)));
const MESHES = __MESHES__;
const scene = new THREE.Scene(); scene.background = new THREE.Color(0xf4f4f2);
const camera = new THREE.PerspectiveCamera(30, innerWidth/innerHeight, 1, 2000);
camera.up.set(0,0,1);
const renderer = new THREE.WebGLRenderer({antialias:true, preserveDrawingBuffer:true});
renderer.setPixelRatio(devicePixelRatio); renderer.setSize(innerWidth, innerHeight);
document.body.appendChild(renderer.domElement);
scene.add(new THREE.HemisphereLight(0xffffff, 0x888888, 1.6));
const d1 = new THREE.DirectionalLight(0xffffff, 1.6); d1.position.set(60,-80,120); scene.add(d1);
const d2 = new THREE.DirectionalLight(0xffffff, 0.6); d2.position.set(-80,60,-40); scene.add(d2);
const loader = new STLLoader(); const root = new THREE.Group(); scene.add(root);
const objs = {};
for (const m of MESHES) {
  const bin = Uint8Array.from(atob(m.stl), c => c.charCodeAt(0));
  const geo = loader.parse(bin.buffer); geo.computeVertexNormals();
  const mat = new THREE.MeshStandardMaterial({color:m.color, roughness:.65, metalness:m.key==="usb"?.6:0,
    transparent:m.key==="top", side:THREE.DoubleSide});
  const mesh = new THREE.Mesh(geo, mat); mesh.userData = m; root.add(mesh); objs[m.key] = mesh;
  const edges = new THREE.LineSegments(new THREE.EdgesGeometry(geo, 30), new THREE.LineBasicMaterial({color:0x000000, transparent:true, opacity:.25}));
  mesh.add(edges);
}
const box = new THREE.Box3().setFromObject(root); const c = box.getCenter(new THREE.Vector3());
root.position.sub(c);
const controls = new OrbitControls(camera, renderer.domElement);
const views = {iso:[70,-110,90], top:[0,0,190], bottom:[0,0,-190], usb:[40,170,70], side:[190,0,20]};
function view(v){ const k = Math.max(1, 1.3 / camera.aspect); const p = views[v].map(x => x * k); camera.position.set(...p); camera.up.set(0,0,1);
  if (v==="top"||v==="bottom") camera.up.set(0,1,0); controls.target.set(0,0,0); controls.update(); }
view("iso");
document.querySelectorAll("button[data-v]").forEach(b => b.onclick = () => view(b.dataset.v));
const list = document.getElementById("list"); const seen = new Set();
for (const m of MESHES) {
  const label = m.name; if (seen.has(label)) continue; seen.add(label);
  const el = document.createElement("label");
  el.innerHTML = `<input type="checkbox" checked> <span class="sw" style="background:${m.color}"></span>${label}`;
  el.querySelector("input").onchange = e => { for (const k in objs) if (objs[k].userData.name===label) objs[k].visible = e.target.checked; };
  list.appendChild(el);
}
const op = document.getElementById("op"), ex = document.getElementById("ex");
function apply(){ objs.top.material.opacity = op.value/100; objs.top.material.depthWrite = op.value>=99;
  const e = ex.value/100*25;
  for (const k in objs){ const g = objs[k].userData.group;
    objs[k].position.z = g==="top"? e*1.6 : g==="keys"? e*2.6 : g==="bottom"? -e : 0; } }
op.oninput = apply; ex.oninput = apply; apply();
addEventListener("resize", () => { camera.aspect = innerWidth/innerHeight; camera.updateProjectionMatrix(); renderer.setSize(innerWidth, innerHeight); });
(function loop(){ requestAnimationFrame(loop); renderer.render(scene, camera); })();
window.irohaView = (v, o, e) => { if (o!==undefined) op.value = o; if (e!==undefined) ex.value = e; apply(); view(v); };
</script></body></html>
"""
html = html.replace("__THREE__", json.dumps(three_src).replace("</", "<\\/")).replace("__MESHES__", json.dumps(meshes)).replace("__SIZE__", info["size"])
with open(OUT, "w") as f:
    f.write(html)
print(OUT, f"{os.path.getsize(OUT) / 1e6:.1f} MB")
