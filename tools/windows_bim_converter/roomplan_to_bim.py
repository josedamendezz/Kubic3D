#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Kubic 3D — Conversor Arquitectónico Windows (RoomPlan JSON -> IFC / DXF / SketchUp .RB / Revit pyRevit .PY)
Funciona con Python 3 estándar.

Uso en Windows PowerShell:
    python tools/windows_bim_converter/roomplan_to_bim.py ruta_al_archivo_roomplan_bim.json
    python tools/windows_bim_converter/roomplan_to_bim.py --demo
"""

from __future__ import annotations
import argparse
import datetime
import json
import math
import pathlib
import random
import uuid
from typing import Any, Dict, List, Tuple

METERS_TO_FEET = 3.280839895013123
METERS_TO_INCHES = 39.37007874015748


def parse_surface_list(raw_items: List[Dict[str, Any]], fallback_category: str) -> List[Dict[str, Any]]:
    parsed: List[Dict[str, Any]] = []
    for idx, item in enumerate(raw_items):
        # Supports both Kubic3D portable schema (dimensions={x,y,z}, transformColumns=[16])
        # and native Apple CapturedRoom JSON (dimensions=[w,h,l], transform=[[4],[4],[4],[4]] or [16])
        dims = item.get("dimensions", {})
        if isinstance(dims, dict):
            dx = float(dims.get("x", 1.0))
            dy = float(dims.get("y", 2.6))
            dz = float(dims.get("z", 0.15))
        elif isinstance(dims, list) and len(dims) >= 3:
            dx, dy, dz = float(dims[0]), float(dims[1]), float(dims[2])
        else:
            dx, dy, dz = 1.0, 2.6, 0.15

        cols = item.get("transformColumns")
        if not cols:
            raw_tf = item.get("transform", [])
            if isinstance(raw_tf, list) and len(raw_tf) == 4 and isinstance(raw_tf[0], list):
                cols = [float(v) for col in raw_tf for v in col]
            elif isinstance(raw_tf, list) and len(raw_tf) == 16:
                cols = [float(v) for v in raw_tf]
            else:
                cols = [1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  0, 0, 0, 1]

        cat = item.get("category", fallback_category)
        if isinstance(cat, dict):
            cat = next(iter(cat.keys()), fallback_category)

        label = item.get("label") or f"{str(cat).capitalize()}_{idx + 1}"
        parsed.append({
            "id": str(item.get("id") or item.get("identifier") or uuid.uuid4()),
            "category": str(cat),
            "label": str(label),
            "dx": max(0.05, dx),
            "dy": max(0.05, dy),
            "dz": max(0.05, dz),
            "cols": [float(c) for c in cols],
        })
    return parsed


def load_plan(json_path: pathlib.Path) -> Dict[str, Any]:
    data = json.loads(json_path.read_text(encoding="utf-8"))
    return {
        "roomName": data.get("roomName", json_path.stem),
        "wallThickness": float(data.get("defaultWallThicknessMeters", 0.15)),
        "walls": parse_surface_list(data.get("walls", []), "wall"),
        "doors": parse_surface_list(data.get("doors", []), "door"),
        "windows": parse_surface_list(data.get("windows", []), "window"),
        "openings": parse_surface_list(data.get("openings", []), "opening"),
        "floors": parse_surface_list(data.get("floors", []), "floor"),
        "objects": parse_surface_list(data.get("objects", []), "other"),
    }


def extract_cad_pose(item: Dict[str, Any], default_thick: float) -> Dict[str, Any]:
    """Converts ARKit/RoomPlan Y-up column-major 4x4 matrix into CAD/BIM Z-up (X_cad = X, Y_cad = -Z, Z_cad = Y)."""
    c = item["cols"]
    # Column 0 = local X axis, Column 2 = local Z axis, Column 3 = translation
    ax_x, ax_z = c[0], c[2]
    az_x, az_z = c[8], c[10]
    tx, ty, tz = c[12], c[13], c[14]

    len_m = item["dx"]
    height_m = item["dy"]
    thick_m = max(default_thick, item["dz"])

    # Normalize horizontal axes
    al = math.hypot(ax_x, ax_z)
    if al > 1e-6:
        ax_x /= al
        ax_z /= al
    else:
        ax_x, ax_z = 1.0, 0.0

    zl = math.hypot(az_x, az_z)
    if zl > 1e-6:
        az_x /= zl
        az_z /= zl
    else:
        az_x, az_z = -ax_z, ax_x

    hx = len_m * 0.5
    hz = thick_m * 0.5

    # Endpoints in CAD XY (X, -Z)
    p0_xy = (tx - ax_x * hx, -(tz - ax_z * hx))
    p1_xy = (tx + ax_x * hx, -(tz + ax_z * hx))

    corners_arkit = [
        (tx - ax_x * hx - az_x * hz, tz - ax_z * hx - az_z * hz),
        (tx + ax_x * hx - az_x * hz, tz + ax_z * hx - az_z * hz),
        (tx + ax_x * hx + az_x * hz, tz + ax_z * hx + az_z * hz),
        (tx - ax_x * hx + az_x * hz, tz - ax_z * hx + az_z * hz),
    ]
    corners_cad_xy = [(x, -z) for (x, z) in corners_arkit]

    z_bottom = ty - height_m * 0.5
    cad_dir_x = ax_x
    cad_dir_y = -ax_z
    dl = math.hypot(cad_dir_x, cad_dir_y)
    if dl > 1e-6:
        cad_dir_x /= dl
        cad_dir_y /= dl
    else:
        cad_dir_x, cad_dir_y = 1.0, 0.0

    return {
        "center_cad": (tx, -tz, ty),
        "z_bottom": z_bottom,
        "z_top": z_bottom + height_m,
        "len_m": len_m,
        "height_m": height_m,
        "thick_m": thick_m,
        "p0_xy": p0_xy,
        "p1_xy": p1_xy,
        "corners_xy": corners_cad_xy,
        "dir_xy": (cad_dir_x, cad_dir_y),
    }


# ---------------------------------------------------------------------------
# 1. Exportador .DXF por Capas (AutoCAD -> Guardar como .DWG)
# ---------------------------------------------------------------------------
def write_dxf(plan: Dict[str, Any], out_path: pathlib.Path) -> None:
    lines: List[str] = []

    def pair(code: int, val: Any) -> None:
        lines.append(f"{code}\n{val}")

    pair(0, "SECTION"); pair(2, "HEADER")
    pair(9, "$ACADVER"); pair(1, "AC1009")
    pair(9, "$INSUNITS"); pair(70, 6)  # Meters
    pair(0, "ENDSEC")

    layers = [("0", 7), ("A-WALL", 7), ("A-WALL-3D", 8), ("A-DOOR", 30), ("A-GLAZ", 4), ("A-FURN", 252), ("A-DIMS", 3)]
    pair(0, "SECTION"); pair(2, "TABLES")
    pair(0, "TABLE"); pair(2, "LAYER"); pair(70, len(layers))
    for name, col in layers:
        pair(0, "LAYER"); pair(2, name); pair(70, 0); pair(62, col); pair(6, "CONTINUOUS")
    pair(0, "ENDTAB"); pair(0, "ENDSEC")

    pair(0, "SECTION"); pair(2, "ENTITIES")

    def add_poly2d(layer: str, pts: List[Tuple[float, float]]) -> None:
        for i in range(len(pts)):
            a, b = pts[i], pts[(i + 1) % len(pts)]
            pair(0, "LINE"); pair(8, layer)
            pair(10, f"{a[0]:.5f}"); pair(20, f"{a[1]:.5f}"); pair(30, "0.0")
            pair(11, f"{b[0]:.5f}"); pair(21, f"{b[1]:.5f}"); pair(31, "0.0")

    def add_3dfaces(layer: str, pts: List[Tuple[float, float]], zb: float, zt: float) -> None:
        for i in range(len(pts)):
            a, b = pts[i], pts[(i + 1) % len(pts)]
            pair(0, "3DFACE"); pair(8, layer)
            pair(10, f"{a[0]:.5f}"); pair(20, f"{a[1]:.5f}"); pair(30, f"{zb:.5f}")
            pair(11, f"{b[0]:.5f}"); pair(21, f"{b[1]:.5f}"); pair(31, f"{zb:.5f}")
            pair(12, f"{b[0]:.5f}"); pair(22, f"{b[1]:.5f}"); pair(32, f"{zt:.5f}")
            pair(13, f"{a[0]:.5f}"); pair(23, f"{a[1]:.5f}"); pair(33, f"{zt:.5f}")

    wt = plan["wallThickness"]
    for w in plan["walls"]:
        pose = extract_cad_pose(w, wt)
        add_poly2d("A-WALL", pose["corners_xy"])
        add_3dfaces("A-WALL-3D", pose["corners_xy"], pose["z_bottom"], pose["z_top"])
        cx, cy, _ = pose["center_cad"]
        pair(0, "TEXT"); pair(8, "A-DIMS")
        pair(10, f"{cx:.5f}"); pair(20, f"{cy:.5f}"); pair(30, "0.0")
        pair(40, "0.12"); pair(1, f"{pose['len_m']:.2f}m")

    for d in plan["doors"]:
        pose = extract_cad_pose(d, 0.08)
        add_poly2d("A-DOOR", pose["corners_xy"])

    for win in plan["windows"]:
        pose = extract_cad_pose(win, 0.06)
        add_poly2d("A-GLAZ", pose["corners_xy"])

    for obj in plan["objects"]:
        pose = extract_cad_pose(obj, 0.35)
        add_poly2d("A-FURN", pose["corners_xy"])

    pair(0, "ENDSEC"); pair(0, "EOF")
    out_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


# ---------------------------------------------------------------------------
# 2. Exportador .IFC (IFC2X3 openBIM -> Abrir directo en Revit / Archicad)
# ---------------------------------------------------------------------------
def write_ifc(plan: Dict[str, Any], out_path: pathlib.Path) -> None:
    rng = random.Random(42)
    chars = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$"

    def guid() -> str:
        return chars[rng.randint(0, 3)] + "".join(chars[rng.randint(0, 63)] for _ in range(21))

    entities: List[str] = []

    def add(expr: str) -> int:
        entities.append(f"#{len(entities) + 1}={expr};")
        return len(entities)

    p = add("IFCPERSON($,'Kubic3D','WindowsBIM',$,$,$,$,$)")
    o = add("IFCORGANIZATION($,'Kubic 3D',$,$,$)")
    po = add(f"IFCPERSONANDORGANIZATION(#{p},#{o},$)")
    app = add(f"IFCAPPLICATION(#{o},'1.0','Kubic 3D Windows BIM','KUBIC_WIN')")
    ts = int(datetime.datetime.now(datetime.timezone.utc).timestamp())
    oh = add(f"IFCOWNERHISTORY(#{po},#{app},$,.ADDED.,$,$,$,{ts})")

    u_len = add("IFCSIUNIT(*,.LENGTHUNIT.,$,.METRE.)")
    u_area = add("IFCSIUNIT(*,.AREAUNIT.,$,.SQUARE_METRE.)")
    u_vol = add("IFCSIUNIT(*,.VOLUMEUNIT.,$,.CUBIC_METRE.)")
    u_ang = add("IFCSIUNIT(*,.PLANEANGLEUNIT.,$,.RADIAN.)")
    units = add(f"IFCUNITASSIGNMENT((#{u_len},#{u_area},#{u_vol},#{u_ang}))")

    pt0 = add("IFCCARTESIANPOINT((0.,0.,0.))")
    dz = add("IFCDIRECTION((0.,0.,1.))")
    dx = add("IFCDIRECTION((1.,0.,0.))")
    w_axis = add(f"IFCAXIS2PLACEMENT3D(#{pt0},#{dz},#{dx})")
    ctx = add(f"IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.0E-5,#{w_axis},$)")
    subctx = add(f"IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Body','Model',*,*,*,*,#{ctx},$,.MODEL_VIEW.,$)")

    room_name = plan["roomName"].replace("'", "")
    proj = add(f"IFCPROJECT('{guid()}',#{oh},'{room_name}','RoomPlan to BIM',$,$,$,(#{ctx}),#{units})")

    lp_site = add(f"IFCLOCALPLACEMENT($,#{w_axis})")
    site = add(f"IFCSITE('{guid()}',#{oh},'Terreno',$,$,#{lp_site},$,$,.ELEMENT.,$,$,$,$,$)")
    lp_bldg = add(f"IFCLOCALPLACEMENT(#{lp_site},#{w_axis})")
    bldg = add(f"IFCBUILDING('{guid()}',#{oh},'Edificio',$,$,#{lp_bldg},$,$,.ELEMENT.,$,$,$)")
    lp_st = add(f"IFCLOCALPLACEMENT(#{lp_bldg},#{w_axis})")
    storey = add(f"IFCBUILDINGSTOREY('{guid()}',#{oh},'Nivel 01',$,$,#{lp_st},$,$,.ELEMENT.,0.)")

    add(f"IFCRELAGGREGATES('{guid()}',#{oh},$,$,#{proj},(#{site}))")
    add(f"IFCRELAGGREGATES('{guid()}',#{oh},$,$,#{site},(#{bldg}))")
    add(f"IFCRELAGGREGATES('{guid()}',#{oh},$,$,#{bldg},(#{storey}))")

    pt2d = add("IFCCARTESIANPOINT((0.,0.))")
    dx2d = add("IFCDIRECTION((1.,0.))")
    ax2d = add(f"IFCAXIS2PLACEMENT2D(#{pt2d},#{dx2d})")

    contained: List[int] = []

    def emit_box(item: Dict[str, Any], def_thick: float, ifc_cls: str, tail: str) -> None:
        pose = extract_cad_pose(item, def_thick)
        cx, cy, _ = pose["center_cad"]
        zb = pose["z_bottom"]
        dir_x, dir_y = pose["dir_xy"]

        p_loc = add(f"IFCCARTESIANPOINT(({cx:.5f},{cy:.5f},{zb:.5f}))")
        d_ref = add(f"IFCDIRECTION(({dir_x:.6f},{dir_y:.6f},0.))")
        a3d = add(f"IFCAXIS2PLACEMENT3D(#{p_loc},#{dz},#{d_ref})")
        lp = add(f"IFCLOCALPLACEMENT(#{lp_st},#{a3d})")

        prof = add(f"IFCRECTANGLEPROFILEDEF(.AREA.,$,#{ax2d},{pose['len_m']:.5f},{pose['thick_m']:.5f})")
        solid = add(f"IFCEXTRUDEDAREASOLID(#{prof},#{w_axis},#{dz},{pose['height_m']:.5f})")
        srep = add(f"IFCSHAPEREPRESENTATION(#{subctx},'Body','SweptSolid',(#{solid}))")
        pdef = add(f"IFCPRODUCTDEFINITIONSHAPE($,$,(#{srep}))")
        lbl = item["label"].replace("'", "")
        eid = add(f"{ifc_cls}('{guid()}',#{oh},'{lbl}',$,$,#{lp},#{pdef},{tail})")
        contained.append(eid)

    for w in plan["walls"]:
        emit_box(w, plan["wallThickness"], "IFCWALLSTANDARDCASE", "$")
    for d in plan["doors"]:
        emit_box(d, 0.08, "IFCDOOR", f"$,{d['dy']:.4f},{d['dx']:.4f}")
    for win in plan["windows"]:
        emit_box(win, 0.06, "IFCWINDOW", f"$,{win['dy']:.4f},{win['dx']:.4f}")
    for obj in plan["objects"]:
        emit_box(obj, 0.35, "IFCFURNISHINGELEMENT", "$")

    if contained:
        refs = ",".join(f"#{i}" for i in contained)
        add(f"IFCRELCONTAINEDINSPATIALSTRUCTURE('{guid()}',#{oh},$,$,({refs}),#{storey})")

    iso_now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    header = (
        "ISO-10303-21;\nHEADER;\n"
        "FILE_DESCRIPTION(('ViewDefinition [CoordinationView_V2.0]'),'2;1');\n"
        f"FILE_NAME('{out_path.name}','{iso_now}',('Kubic 3D'),('Kubic 3D'),'Kubic BIM','Kubic','');\n"
        "FILE_SCHEMA(('IFC2X3'));\nENDSEC;\nDATA;\n"
    )
    out_path.write_text(header + "\n".join(entities) + "\nENDSEC;\nEND-ISO-10303-21;\n", encoding="utf-8")


# ---------------------------------------------------------------------------
# 3. Exportador SketchUp Ruby (.RB -> Construye Modelo .SKP Nativo por Capas)
# ---------------------------------------------------------------------------
def write_sketchup_rb(plan: Dict[str, Any], out_path: pathlib.Path) -> None:
    safe_title = plan["roomName"].replace("'", "")
    rb_lines = [
        "# Kubic 3D -> Generador Nativo para SketchUp (.SKP)",
        "# En SketchUp: Extensions > Developer > Ruby Console -> load '" + out_path.as_posix() + "'",
        "model = Sketchup.active_model",
        f"model.start_operation('Importar {safe_title}', true)",
        "root = model.active_entities.add_group",
        f"root.name = '{safe_title}'",
        "ents = root.entities",
        "layers = model.layers",
        "mats = model.materials",
        "t_wall = layers.add('A-WALL')",
        "t_door = layers.add('A-DOOR')",
        "t_win  = layers.add('A-GLAZ')",
        "t_furn = layers.add('A-FURN')",
        "m_wall = mats['KB_Muro'] || mats.add('KB_Muro'); m_wall.color = [230, 233, 238]",
        "m_door = mats['KB_Puerta'] || mats.add('KB_Puerta'); m_door.color = [176, 124, 82]",
        "m_win  = mats['KB_Vidrio'] || mats.add('KB_Vidrio'); m_win.color = [120, 198, 250]; m_win.alpha = 0.45",
        "m_furn = mats['KB_Mueble'] || mats.add('KB_Mueble'); m_furn.color = [150, 165, 185]",
        "",
        "def add_kb_box(ents, corners_m, z_bot_m, h_m, tag, mat, label)",
        f"  k = {METERS_TO_INCHES:.8f}",
        "  g = ents.add_group; g.name = label; g.layer = tag",
        "  pts = corners_m.map { |p| Geom::Point3d.new(p[0]*k, p[1]*k, z_bot_m*k) }",
        "  f = g.entities.add_face(pts)",
        "  if f",
        "    f.reverse! if f.normal.z < 0",
        "    f.material = mat; f.back_material = mat",
        "    f.pushpull(h_m * k)",
        "  end",
        "end",
        "",
    ]

    def emit_rb(items: List[Dict[str, Any]], thick: float, tag_v: str, mat_v: str) -> None:
        for it in items:
            pose = extract_cad_pose(it, thick)
            c_str = ", ".join(f"[{x:.4f}, {y:.4f}]" for (x, y) in pose["corners_xy"])
            lbl = it["label"].replace("'", "")
            rb_lines.append(
                f"add_kb_box(ents, [{c_str}], {pose['z_bottom']:.4f}, {pose['height_m']:.4f}, {tag_v}, {mat_v}, '{lbl}')"
            )

    emit_rb(plan["walls"], plan["wallThickness"], "t_wall", "m_wall")
    emit_rb(plan["doors"], 0.08, "t_door", "m_door")
    emit_rb(plan["windows"], 0.06, "t_win", "m_win")
    emit_rb(plan["objects"], 0.35, "t_furn", "m_furn")

    rb_lines.append("model.commit_operation")
    rb_lines.append("model.active_view.zoom_extents")
    out_path.write_text("\n".join(rb_lines) + "\n", encoding="utf-8")


# ---------------------------------------------------------------------------
# 4. Exportador Revit API Script (_revit_builder.py para pyRevit / RevitPythonShell -> .RVT Nativo)
# ---------------------------------------------------------------------------
def write_revit_script(plan: Dict[str, Any], out_path: pathlib.Path) -> None:
    lines = [
        "# -*- coding: utf-8 -*-",
        "# Kubic 3D -> Generador de Muros Nativos en Autodesk Revit (.RVT)",
        "# Ejecutar dentro de Revit con pyRevit o RevitPythonShell.",
        "from Autodesk.Revit.DB import FilteredElementCollector, Level, Wall, WallType, Line, XYZ, Transaction",
        "",
        "doc = __revit__.ActiveUIDocument.Document",
        "levels = list(FilteredElementCollector(doc).OfClass(Level))",
        "levels.sort(key=lambda lv: lv.Elevation)",
        "base_level = levels[0]",
        "wall_type = FilteredElementCollector(doc).OfClass(WallType).FirstElement()",
        "",
        "WALL_SPECS_FT = [",
    ]

    for w in plan["walls"]:
        pose = extract_cad_pose(w, plan["wallThickness"])
        x0, y0 = pose["p0_xy"]
        x1, y1 = pose["p1_xy"]
        zb = pose["z_bottom"]
        h = pose["height_m"]
        if math.hypot(x1 - x0, y1 - y0) < 0.05:
            continue
        lines.append(
            f"    ({x0 * METERS_TO_FEET:.5f}, {y0 * METERS_TO_FEET:.5f}, "
            f"{x1 * METERS_TO_FEET:.5f}, {y1 * METERS_TO_FEET:.5f}, "
            f"{zb * METERS_TO_FEET:.5f}, {h * METERS_TO_FEET:.5f}, '{w['label']}'),"
        )

    lines.extend([
        "]",
        "",
        "t = Transaction(doc, 'Kubic 3D - Crear Muros RoomPlan')",
        "t.Start()",
        "created_count = 0",
        "for (x0, y0, x1, y1, z_off, h_ft, label) in WALL_SPECS_FT:",
        "    line = Line.CreateBound(XYZ(x0, y0, 0.0), XYZ(x1, y1, 0.0))",
        "    w = Wall.Create(doc, line, wall_type.Id, base_level.Id, h_ft, z_off, False, False)",
        "    created_count += 1",
        "t.Commit()",
        "print('Muros nativos creados en Revit:', created_count)",
    ])
    out_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def create_demo_json(dest: pathlib.Path) -> pathlib.Path:
    demo = {
        "schemaVersion": 1,
        "roomName": "Apartamento_Demo_Kubic",
        "defaultWallThicknessMeters": 0.15,
        "walls": [
            {"label": "Muro Norte", "category": "wall", "dimensions": {"x": 5.4, "y": 2.7, "z": 0.15}, "transformColumns": [1,0,0,0, 0,1,0,0, 0,0,1,0, 0.0,1.35,-2.1,1]},
            {"label": "Muro Sur",   "category": "wall", "dimensions": {"x": 5.4, "y": 2.7, "z": 0.15}, "transformColumns": [1,0,0,0, 0,1,0,0, 0,0,1,0, 0.0,1.35, 2.1,1]},
            {"label": "Muro Oeste", "category": "wall", "dimensions": {"x": 4.2, "y": 2.7, "z": 0.15}, "transformColumns": [0,0,1,0, 0,1,0,0, -1,0,0,0, -2.7,1.35,0.0,1]},
            {"label": "Muro Este",  "category": "wall", "dimensions": {"x": 4.2, "y": 2.7, "z": 0.15}, "transformColumns": [0,0,1,0, 0,1,0,0, -1,0,0,0,  2.7,1.35,0.0,1]},
        ],
        "doors": [
            {"label": "Puerta Principal", "category": "door", "dimensions": {"x": 0.90, "y": 2.10, "z": 0.08}, "transformColumns": [1,0,0,0, 0,1,0,0, 0,0,1,0, -1.5,1.05,2.1,1]}
        ],
        "windows": [
            {"label": "Ventanal Norte", "category": "window", "dimensions": {"x": 2.00, "y": 1.35, "z": 0.06}, "transformColumns": [1,0,0,0, 0,1,0,0, 0,0,1,0, 0.4,1.50,-2.1,1]}
        ],
        "openings": [],
        "floors": [],
        "objects": [
            {"label": "Mesa Comedor", "category": "table", "dimensions": {"x": 1.60, "y": 0.75, "z": 0.90}, "transformColumns": [1,0,0,0, 0,1,0,0, 0,0,1,0, 0.5,0.375,-0.3,1]}
        ],
    }
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(json.dumps(demo, indent=2, ensure_ascii=False), encoding="utf-8")
    return dest


def main() -> None:
    parser = argparse.ArgumentParser(description="Convierte RoomPlan JSON de Kubic 3D a IFC (Revit), DXF (AutoCAD), SketchUp (.rb) y pyRevit (.py).")
    parser.add_argument("input_json", nargs="?", help="Ruta al archivo *_roomplan_bim.json exportado desde el iPhone")
    parser.add_argument("-o", "--outdir", default="output_bim", help="Carpeta de salida (por defecto: output_bim)")
    parser.add_argument("--demo", action="store_true", help="Genera y convierte un levantamiento arquitectónico de prueba")
    args = parser.parse_args()

    out_dir = pathlib.Path(args.outdir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    if args.demo or not args.input_json:
        json_path = create_demo_json(out_dir / "demo_roomplan_bim.json")
        print(f"[Demo] JSON de prueba generado en: {json_path}")
    else:
        json_path = pathlib.Path(args.input_json).resolve()

    plan = load_plan(json_path)
    stem = json_path.stem.replace("_roomplan_bim", "")

    ifc_path = out_dir / f"{stem}.ifc"
    dxf_path = out_dir / f"{stem}.dxf"
    rb_path = out_dir / f"{stem}_sketchup.rb"
    rvt_py_path = out_dir / f"{stem}_revit_builder.py"

    write_ifc(plan, ifc_path)
    write_dxf(plan, dxf_path)
    write_sketchup_rb(plan, rb_path)
    write_revit_script(plan, rvt_py_path)

    print("Conversión completada con éxito:")
    print(f"  • Revit / Archicad (openBIM IFC): {ifc_path}")
    print(f"  • AutoCAD / CAD 2D+3D (DXF->DWG): {dxf_path}")
    print(f"  • SketchUp Nativo (Ruby -> SKP) : {rb_path}")
    print(f"  • Revit Nativo (pyRevit -> RVT) : {rvt_py_path}")


if __name__ == "__main__":
    main()
