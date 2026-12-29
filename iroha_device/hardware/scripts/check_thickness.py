# ケースの各面から内側へ光線を打ち、反対の面までの距離（肉の厚さ）が閾値より小さい所を挙げる
import sys, os, runpy, math
from OCP.BRepAdaptor import BRepAdaptor_Surface
from OCP.BRepLProp import BRepLProp_SLProps
from OCP.BRepClass import BRepClass_FaceClassifier
from OCP.BRepIntCurveSurface import BRepIntCurveSurface_Inter
from OCP.gp import gp_Lin, gp_Pnt, gp_Dir, gp_Pnt2d
from OCP.TopAbs import TopAbs_IN, TopAbs_ON, TopAbs_REVERSED
HW = sys.argv[1]; LIMIT = float(sys.argv[2]) if len(sys.argv) > 2 else 1.0
sys.path.insert(0, os.path.join(HW, "scripts"))
import contextlib, io
with contextlib.redirect_stdout(io.StringIO()):
    g = runpy.run_path(os.path.join(HW, "scripts", "make_mic_case.py"))
STEP = 0.4
for name in ("top", "bottom"):
    solid = g[name].val().wrapped
    hits = []
    for f in g[name].val().Faces():
        fw = f.wrapped
        ad = BRepAdaptor_Surface(fw)
        u0, u1, v0, v1 = ad.FirstUParameter(), ad.LastUParameter(), ad.FirstVParameter(), ad.LastVParameter()
        # 大きさに応じて刻む
        p00 = ad.Value(u0, v0); pu = ad.Value(u1, v0); pv = ad.Value(u0, v1)
        nu = max(2, min(200, int(p00.Distance(pu) / STEP) + 2)); nv = max(2, min(200, int(p00.Distance(pv) / STEP) + 2))
        for i in range(nu):
            for j in range(nv):
                u = u0 + (u1 - u0) * (i + 0.5) / nu; v = v0 + (v1 - v0) * (j + 0.5) / nv
                cls = BRepClass_FaceClassifier(fw, gp_Pnt2d(u, v), 1e-6)
                if cls.State() != TopAbs_IN:
                    continue
                pr = BRepLProp_SLProps(ad, u, v, 1, 1e-6)
                if not pr.IsNormalDefined():
                    continue
                n = pr.Normal(); p = pr.Value()
                if fw.Orientation() == TopAbs_REVERSED:
                    n.Reverse()
                d = gp_Dir(-n.X(), -n.Y(), -n.Z())
                start = gp_Pnt(p.X() + d.X() * 1e-3, p.Y() + d.Y() * 1e-3, p.Z() + d.Z() * 1e-3)
                it = BRepIntCurveSurface_Inter(); it.Init(solid, gp_Lin(start, d), 1e-6)
                best = None
                while it.More():
                    w = it.W()
                    if w > 1e-3 and (best is None or w < best):
                        best = w
                    it.Next()
                if best is not None and best < LIMIT:
                    # 基板の座標に戻す（CadQuery の y は −y）
                    hits.append((round(best, 2), round(p.X(), 1), round(-p.Y(), 1), round(p.Z(), 1)))
    hits.sort()
    print(f"== {name}: {LIMIT} mm より薄い点 {len(hits)}")
    # 5 mm の格子でまとめる
    groups = {}
    for t, x, y, z in hits:
        k = (round(x / 3) * 3, round(y / 3) * 3, round(z / 3) * 3)
        if k not in groups or t < groups[k][0]:
            groups[k] = (t, x, y, z)
        groups.setdefault(("n",) + k, 0)
    for k, v in sorted(((k, v) for k, v in groups.items() if k[0] != "n"), key=lambda kv: kv[1][0]):
        print(f"  最も薄い {v[0]:.2f} mm  x={v[1]} y={v[2]} z={v[3]}")
