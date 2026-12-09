import Foundation
import UIKit
import simd

// MARK: - Native CAD & BIM Exporters (DXF -> AutoCAD/DWG, IFC -> Revit/Archicad, SketchUp .RB -> SKP, PDF, SVG, CSV)

enum ArchitecturalExporter {

    // MARK: - 1. AutoCAD Layered .DXF (2D Plan + 3D Wall/Opening Solids + Dimensions -> Save as .DWG)

    static func exportDXF(
        plan: ArchitecturalPlanData?,
        mesh: ScannedMeshPayload?,
        measurements: [MeasurementRecord],
        scale: Float,
        baseName: String,
        directory: URL
    ) throws -> URL {
        let safeName = MeshAndPointCloudExporter.sanitizeFileName(baseName)
        let dxfURL = directory.appendingPathComponent("\(safeName).dxf")

        var out = String()
        out.reserveCapacity(120_000)

        func pair(_ code: Int, _ val: String) {
            out.append("\(code)\n\(val)\n")
        }

        // AC1009 Structured DXF with Standard AIA Layers (Opens natively in AutoCAD, Revit, SketchUp, Rhino)
        pair(0, "SECTION")
        pair(2, "HEADER")
        pair(9, "$ACADVER")
        pair(1, "AC1009")
        pair(9, "$INSUNITS")
        pair(70, "6") // 6 = Meters
        pair(0, "ENDSEC")

        let layers: [(String, Int)] = [
            ("0", 7),
            ("A-WALL", 7),
            ("A-WALL-3D", 8),
            ("A-DOOR", 30),
            ("A-GLAZ", 4),
            ("A-OPEN", 9),
            ("A-FLOR", 251),
            ("A-FURN", 252),
            ("A-DIMS", 3),
            ("A-MESH", 5)
        ]

        pair(0, "SECTION")
        pair(2, "TABLES")
        pair(0, "TABLE")
        pair(2, "LAYER")
        pair(70, "\(layers.count)")
        for (lname, color) in layers {
            pair(0, "LAYER")
            pair(2, lname)
            pair(70, "0")
            pair(62, "\(color)")
            pair(6, "CONTINUOUS")
        }
        pair(0, "ENDTAB")
        pair(0, "ENDSEC")

        pair(0, "SECTION")
        pair(2, "ENTITIES")

        func addLine2D(layer: String, p0: SIMD2<Float>, p1: SIMD2<Float>, zElev: Float = 0.0) {
            // ARKit (x, z) -> CAD XY (x, -z)
            pair(0, "LINE")
            pair(8, layer)
            pair(10, String(format: "%.5f", p0.x))
            pair(20, String(format: "%.5f", -p0.y))
            pair(30, String(format: "%.5f", zElev))
            pair(11, String(format: "%.5f", p1.x))
            pair(21, String(format: "%.5f", -p1.y))
            pair(31, String(format: "%.5f", zElev))
        }

        func addClosedFootprint2D(layer: String, corners: [SIMD2<Float>], zElev: Float = 0.0) {
            guard corners.count >= 3 else { return }
            for i in 0..<corners.count {
                addLine2D(layer: layer, p0: corners[i], p1: corners[(i + 1) % corners.count], zElev: zElev)
            }
        }

        func addText2D(layer: String, pos: SIMD2<Float>, height: Float, text: String) {
            pair(0, "TEXT")
            pair(8, layer)
            pair(10, String(format: "%.5f", pos.x))
            pair(20, String(format: "%.5f", -pos.y))
            pair(30, "0.0")
            pair(40, String(format: "%.3f", height))
            pair(1, text)
        }

        func addExtruded3DFaces(layer: String, corners2D: [SIMD2<Float>], zBottom: Float, zTop: Float) {
            guard corners2D.count == 4 else { return }
            for i in 0..<4 {
                let a = corners2D[i]
                let b = corners2D[(i + 1) % 4]
                pair(0, "3DFACE")
                pair(8, layer)
                pair(10, String(format: "%.5f", a.x)); pair(20, String(format: "%.5f", -a.y)); pair(30, String(format: "%.5f", zBottom))
                pair(11, String(format: "%.5f", b.x)); pair(21, String(format: "%.5f", -b.y)); pair(31, String(format: "%.5f", zBottom))
                pair(12, String(format: "%.5f", b.x)); pair(22, String(format: "%.5f", -b.y)); pair(32, String(format: "%.5f", zTop))
                pair(13, String(format: "%.5f", a.x)); pair(23, String(format: "%.5f", -a.y)); pair(33, String(format: "%.5f", zTop))
            }
        }

        if let plan = plan {
            for w in plan.walls {
                let corners = w.footprintCorners2D(scale: scale, defaultThickness: plan.defaultWallThicknessMeters)
                addClosedFootprint2D(layer: "A-WALL", corners: corners)

                let h = w.dimensions.y * scale
                let baseZ = (w.center3D.y * scale) - h * 0.5
                addExtruded3DFaces(layer: "A-WALL-3D", corners2D: corners, zBottom: baseZ, zTop: baseZ + h)

                let mid = SIMD2<Float>(w.center3D.x * scale, w.center3D.z * scale)
                addText2D(layer: "A-DIMS", pos: mid, height: 0.12, text: String(format: "%.2fm", w.dimensions.x * scale))
            }

            for d in plan.doors {
                let corners = d.footprintCorners2D(scale: scale, defaultThickness: 0.10)
                addClosedFootprint2D(layer: "A-DOOR", corners: corners)
                // Door swing leaf line
                let ep = d.endpoints2D(scale: scale)
                let width = d.dimensions.x * scale
                let normal2D = SIMD2<Float>(-(ep.end.y - ep.start.y), ep.end.x - ep.start.x)
                let nLen = simd_length(normal2D)
                if nLen > 1e-4 {
                    let swingTip = ep.start + (normal2D / nLen) * width
                    addLine2D(layer: "A-DOOR", p0: ep.start, p1: swingTip)
                }
            }

            for win in plan.windows {
                let corners = win.footprintCorners2D(scale: scale, defaultThickness: 0.08)
                addClosedFootprint2D(layer: "A-GLAZ", corners: corners)
                let ep = win.endpoints2D(scale: scale)
                addLine2D(layer: "A-GLAZ", p0: ep.start, p1: ep.end)
            }

            for op in plan.openings {
                let corners = op.footprintCorners2D(scale: scale, defaultThickness: 0.10)
                addClosedFootprint2D(layer: "A-OPEN", corners: corners)
            }

            for obj in plan.objects {
                let corners = obj.footprintCorners2D(scale: scale, defaultThickness: 0.30)
                addClosedFootprint2D(layer: "A-FURN", corners: corners)
                let c2 = SIMD2<Float>(obj.center3D.x * scale, obj.center3D.z * scale)
                addText2D(layer: "A-FURN", pos: c2, height: 0.09, text: obj.category.spanishName)
            }

            addText2D(
                layer: "A-DIMS",
                pos: SIMD2<Float>(0, 0),
                height: 0.18,
                text: String(format: "%@ - %.2f m2", plan.roomName, plan.estimatedFloorAreaSqM(scale: scale))
            )
        } else if let mesh = mesh, !mesh.isEmpty {
            // Export decimated 3DFACE mesh when no RoomPlan floorplan exists (e.g. pure LiDAR / Object scan)
            let maxDXFFaces = 15_000
            let strideStep = max(1, mesh.faces.count / maxDXFFaces)
            for idx in stride(from: 0, to: mesh.faces.count, by: strideStep) {
                let f = mesh.faces[idx]
                let i0 = Int(f.i0), i1 = Int(f.i1), i2 = Int(f.i2)
                guard i0 < mesh.vertices.count, i1 < mesh.vertices.count, i2 < mesh.vertices.count else { continue }
                let a = mesh.vertices[i0] * scale
                let b = mesh.vertices[i1] * scale
                let c = mesh.vertices[i2] * scale
                pair(0, "3DFACE")
                pair(8, "A-MESH")
                pair(10, String(format: "%.4f", a.x)); pair(20, String(format: "%.4f", -a.z)); pair(30, String(format: "%.4f", a.y))
                pair(11, String(format: "%.4f", b.x)); pair(21, String(format: "%.4f", -b.z)); pair(31, String(format: "%.4f", b.y))
                pair(12, String(format: "%.4f", c.x)); pair(22, String(format: "%.4f", -c.z)); pair(32, String(format: "%.4f", c.y))
                pair(13, String(format: "%.4f", c.x)); pair(23, String(format: "%.4f", -c.z)); pair(33, String(format: "%.4f", c.y))
            }
        }

        // Export user 3D ruler measurements onto A-DIMS
        for m in measurements {
            let s = m.startPoint.simd * scale
            let e = m.endPoint.simd * scale
            pair(0, "LINE")
            pair(8, "A-DIMS")
            pair(10, String(format: "%.5f", s.x)); pair(20, String(format: "%.5f", -s.z)); pair(30, String(format: "%.5f", s.y))
            pair(11, String(format: "%.5f", e.x)); pair(21, String(format: "%.5f", -e.z)); pair(31, String(format: "%.5f", e.y))
            let mid = (s + e) * 0.5
            addText2D(layer: "A-DIMS", pos: SIMD2<Float>(mid.x, mid.z), height: 0.10, text: "\(m.label): \(m.formattedMetric(scaleFactor: 1.0))")
        }

        pair(0, "ENDSEC")
        pair(0, "EOF")

        try out.write(to: dxfURL, atomically: true, encoding: .utf8)
        return dxfURL
    }

    // MARK: - 2. ISO-10303-21 .IFC (IFC2X3 Coordination View -> Direct Native Open in Autodesk Revit -> .RVT)

    static func exportIFC(
        plan: ArchitecturalPlanData,
        scale: Float,
        baseName: String,
        directory: URL
    ) throws -> URL {
        let safeName = MeshAndPointCloudExporter.sanitizeFileName(baseName)
        let ifcURL = directory.appendingPathComponent("\(safeName).ifc")

        var nextId = 1
        var lines: [String] = []

        func add(_ entity: String) -> Int {
            let id = nextId
            nextId += 1
            lines.append("#\(id)=\(entity);")
            return id
        }

        func ifcGuid() -> String {
            // Valid 22-character IFC base64 GlobalId
            let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$")
            var s = String(chars[Int.random(in: 0..<4)]) // First char restricted 0..3
            for _ in 0..<21 {
                s.append(chars[Int.random(in: 0..<64)])
            }
            return s
        }

        // Core OwnerHistory, Units (Meters) & Geometric Representation Context
        let person = add("IFCPERSON($,'Kubic3D','iOS',$,$,$,$,$)")
        let org = add("IFCORGANIZATION($,'Kubic 3D BIM',$,$,$)")
        let pAndO = add("IFCPERSONANDORGANIZATION(#\(person),#\(org),$)")
        let app = add("IFCAPPLICATION(#\(org),'1.0','Kubic 3D','KUBIC3D')")
        let timestamp = Int(Date().timeIntervalSince1970)
        let ownerHist = add("IFCOWNERHISTORY(#\(pAndO),#\(app),$,.ADDED.,$,$,$,\(timestamp))")

        let lenUnit = add("IFCSIUNIT(*,.LENGTHUNIT.,$,.METRE.)")
        let areaUnit = add("IFCSIUNIT(*,.AREAUNIT.,$,.SQUARE_METRE.)")
        let volUnit = add("IFCSIUNIT(*,.VOLUMEUNIT.,$,.CUBIC_METRE.)")
        let planeAngle = add("IFCSIUNIT(*,.PLANEANGLEUNIT.,$,.RADIAN.)")
        let unitAssign = add("IFCUNITASSIGNMENT((#\(lenUnit),#\(areaUnit),#\(volUnit),#\(planeAngle)))")

        let origin3D = add("IFCCARTESIANPOINT((0.,0.,0.))")
        let dirZ = add("IFCDIRECTION((0.,0.,1.))")
        let dirX = add("IFCDIRECTION((1.,0.,0.))")
        let worldAxis = add("IFCAXIS2PLACEMENT3D(#\(origin3D),#\(dirZ),#\(dirX))")
        let geomContext = add("IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.0E-5,#\(worldAxis),$)")
        let bodySubContext = add("IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Body','Model',*,*,*,*,#\(geomContext),$,.MODEL_VIEW.,$)")

        let project = add("IFCPROJECT('\(ifcGuid())',#\(ownerHist),'\(safeName)','RoomPlan BIM Capture',$,$,$,(#\(geomContext)),#\(unitAssign))")

        let sitePlacement = add("IFCLOCALPLACEMENT($,#\(worldAxis))")
        let site = add("IFCSITE('\(ifcGuid())',#\(ownerHist),'Site',$,$,#\(sitePlacement),$,$,.ELEMENT.,$,$,$,$,$)")

        let bldgPlacement = add("IFCLOCALPLACEMENT(#\(sitePlacement),#\(worldAxis))")
        let building = add("IFCBUILDING('\(ifcGuid())',#\(ownerHist),'Edificio Escaneado',$,$,#\(bldgPlacement),$,$,.ELEMENT.,$,$,$)")

        let storeyPlacement = add("IFCLOCALPLACEMENT(#\(bldgPlacement),#\(worldAxis))")
        let storey = add("IFCBUILDINGSTOREY('\(ifcGuid())',#\(ownerHist),'Nivel 01',$,$,#\(storeyPlacement),$,$,.ELEMENT.,0.)")

        _ = add("IFCRELAGGREGATES('\(ifcGuid())',#\(ownerHist),$,$,#\(project),(#\(site)))")
        _ = add("IFCRELAGGREGATES('\(ifcGuid())',#\(ownerHist),$,$,#\(site),(#\(building)))")
        _ = add("IFCRELAGGREGATES('\(ifcGuid())',#\(ownerHist),$,$,#\(building),(#\(storey)))")

        let origin2D = add("IFCCARTESIANPOINT((0.,0.))")
        let dir2DX = add("IFCDIRECTION((1.,0.))")
        let profileAxis2D = add("IFCAXIS2PLACEMENT2D(#\(origin2D),#\(dir2DX))")

        var storeyElementIds: [Int] = []

        /// Helper: places an extruded rectangular solid in IFC Z-up coordinates from RoomPlan item
        func createExtrudedElement(item: PlanSurfaceItem, defaultDepth: Float, ifcClass: String, extraArgs: String) -> Int {
            let c = item.center3D * scale
            let len = Double(max(0.05, item.dimensions.x * scale))
            let height = Double(max(0.05, item.dimensions.y * scale))
            let thick = Double(max(defaultDepth * scale, item.dimensions.z * scale))

            // Convert ARKit center (x, y_up, z) -> CAD/IFC Z-up bottom center (x, -z, y - height/2)
            let cadX = Double(c.x)
            let cadY = Double(-c.z)
            let cadBottomZ = Double(c.y) - height * 0.5

            // Local X axis in CAD XY plane: (axisX.x, -axisX.z, 0)
            let ax = item.axisX3D
            var dx = Double(ax.x)
            var dy = Double(-ax.z)
            let dLen = sqrt(dx * dx + dy * dy)
            if dLen > 1e-5 { dx /= dLen; dy /= dLen } else { dx = 1.0; dy = 0.0 }

            let locPt = add(String(format: "IFCCARTESIANPOINT((%.5f,%.5f,%.5f))", cadX, cadY, cadBottomZ))
            let refDir = add(String(format: "IFCDIRECTION((%.6f,%.6f,0.))", dx, dy))
            let axis3D = add("IFCAXIS2PLACEMENT3D(#\(locPt),#\(dirZ),#\(refDir))")
            let placement = add("IFCLOCALPLACEMENT(#\(storeyPlacement),#\(axis3D))")

            let rectProf = add(String(format: "IFCRECTANGLEPROFILEDEF(.AREA.,$,#\(profileAxis2D),%.5f,%.5f)", len, thick))
            let solidAxis = add("IFCAXIS2PLACEMENT3D(#\(origin3D),#\(dirZ),#\(dirX))")
            let solid = add(String(format: "IFCEXTRUDEDAREASOLID(#\(rectProf),#\(solidAxis),#\(dirZ),%.5f)", height))
            let shapeRep = add("IFCSHAPEREPRESENTATION(#\(bodySubContext),'Body','SweptSolid',(#\(solid)))")
            let prodShape = add("IFCPRODUCTDEFINITIONSHAPE($,$,(#\(shapeRep)))")

            let elemId = add("\(ifcClass)('\(ifcGuid())',#\(ownerHist),'\(item.label)',$,$,#\(placement),#\(prodShape),\(extraArgs))")
            storeyElementIds.append(elemId)
            return elemId
        }

        // Floor Slab
        if !plan.floors.isEmpty {
            for fl in plan.floors {
                var slabItem = fl
                if slabItem.dimensions.y > 0.25 && slabItem.dimensions.z < 0.1 {
                    slabItem.dimensions = SIMD3FloatCodable(fl.dimensions.x, 0.15, fl.dimensions.y)
                } else {
                    slabItem.dimensions.y = 0.15
                }
                _ = createExtrudedElement(item: slabItem, defaultDepth: 1.0, ifcClass: "IFCSLAB", extraArgs: "$,.FLOOR.")
            }
        }

        for w in plan.walls {
            _ = createExtrudedElement(item: w, defaultDepth: plan.defaultWallThicknessMeters, ifcClass: "IFCWALLSTANDARDCASE", extraArgs: "$")
        }

        for d in plan.doors {
            let wStr = String(format: "%.4f", d.dimensions.x * scale)
            let hStr = String(format: "%.4f", d.dimensions.y * scale)
            _ = createExtrudedElement(item: d, defaultDepth: 0.08, ifcClass: "IFCDOOR", extraArgs: "$,\(hStr),\(wStr)")
        }

        for win in plan.windows {
            let wStr = String(format: "%.4f", win.dimensions.x * scale)
            let hStr = String(format: "%.4f", win.dimensions.y * scale)
            _ = createExtrudedElement(item: win, defaultDepth: 0.06, ifcClass: "IFCWINDOW", extraArgs: "$,\(hStr),\(wStr)")
        }

        for obj in plan.objects {
            _ = createExtrudedElement(item: obj, defaultDepth: 0.40, ifcClass: "IFCFURNISHINGELEMENT", extraArgs: "$")
        }

        if !storeyElementIds.isEmpty {
            let listStr = storeyElementIds.map { "#\($0)" }.joined(separator: ",")
            _ = add("IFCRELCONTAINEDINSPATIALSTRUCTURE('\(ifcGuid())',#\(ownerHist),$,$,(\(listStr)),#\(storey))")
        }

        let isoNow = ISO8601DateFormatter().string(from: Date())
        let headerBlock = """
        ISO-10303-21;
        HEADER;
        FILE_DESCRIPTION(('ViewDefinition [CoordinationView_V2.0]'),'2;1');
        FILE_NAME('\(safeName).ifc','\(isoNow)',('Kubic 3D'),('Kubic 3D iOS'),'Kubic 3D BIM Exporter','Kubic 3D iOS','');
        FILE_SCHEMA(('IFC2X3'));
        ENDSEC;
        DATA;
        """

        let fullIFC = headerBlock + "\n" + lines.joined(separator: "\n") + "\nENDSEC;\nEND-ISO-10303-21;\n"
        try fullIFC.write(to: ifcURL, atomically: true, encoding: .utf8)
        return ifcURL
    }

    // MARK: - 3. SketchUp Native Ruby Script Generator (.RB -> Builds Grouped 3D .SKP Model)

    static func exportSketchUpRubyScript(
        plan: ArchitecturalPlanData,
        scale: Float,
        baseName: String,
        directory: URL
    ) throws -> URL {
        let safeName = MeshAndPointCloudExporter.sanitizeFileName(baseName)
        let rbURL = directory.appendingPathComponent("\(safeName)_sketchup.rb")

        var rb = """
        # Kubic 3D -> Generador Paramétrico Nativo para SketchUp (.SKP)
        # En SketchUp: Extensions > Developer > Ruby Console -> pega o ejecuta: load 'ruta/archivo.rb'
        model = Sketchup.active_model
        model.start_operation('Kubic 3D RoomPlan BIM', true)
        root_grp = model.active_entities.add_group
        root_grp.name = '\(safeName)'
        ents = root_grp.entities
        layers = model.layers
        mats = model.materials

        tag_wall = layers.add('A-WALL')
        tag_door = layers.add('A-DOOR')
        tag_win  = layers.add('A-GLAZ')
        tag_furn = layers.add('A-FURN')

        mat_wall = mats['Kubic_Muro'] || mats.add('Kubic_Muro')
        mat_wall.color = Sketchup::Color.new(228, 230, 235)
        mat_door = mats['Kubic_Puerta'] || mats.add('Kubic_Puerta')
        mat_door.color = Sketchup::Color.new(176, 124, 82)
        mat_win = mats['Kubic_Vidrio'] || mats.add('Kubic_Vidrio')
        mat_win.color = Sketchup::Color.new(125, 198, 245)
        mat_win.alpha = 0.45
        mat_furn = mats['Kubic_Mobiliario'] || mats.add('Kubic_Mobiliario')
        mat_furn.color = Sketchup::Color.new(150, 165, 185)

        def build_prism(ents, corners_xy_m, z_bot_m, height_m, tag, mat, name)
          m2in = 39.37007874015748
          grp = ents.add_group
          grp.name = name
          grp.layer = tag
          pts = corners_xy_m.map { |xy| Geom::Point3d.new(xy[0] * m2in, xy[1] * m2in, z_bot_m * m2in) }
          face = grp.entities.add_face(pts)
          if face
            face.reverse! if face.normal.z < 0
            face.material = mat
            face.back_material = mat
            face.pushpull(height_m * m2in)
          end
        end\n\n
        """

        func appendRubyItem(_ item: PlanSurfaceItem, defaultThick: Float, tagVar: String, matVar: String) {
            let corners = item.footprintCorners2D(scale: scale, defaultThickness: defaultThick)
            let coords = corners.map { String(format: "[%.4f, %.4f]", $0.x, -$0.y) }.joined(separator: ", ")
            let h = max(0.05, item.dimensions.y * scale)
            let zBot = (item.center3D.y * scale) - h * 0.5
            let cleanLabel = item.label.replacingOccurrences(of: "'", with: "")
            rb.append(String(format: "build_prism(ents, [%@], %.4f, %.4f, %@, %@, '%@')\n", coords, zBot, h, tagVar, matVar, cleanLabel))
        }

        for w in plan.walls { appendRubyItem(w, defaultThick: plan.defaultWallThicknessMeters, tagVar: "tag_wall", matVar: "mat_wall") }
        for d in plan.doors { appendRubyItem(d, defaultThick: 0.08, tagVar: "tag_door", matVar: "mat_door") }
        for win in plan.windows { appendRubyItem(win, defaultThick: 0.06, tagVar: "tag_win", matVar: "mat_win") }
        for obj in plan.objects { appendRubyItem(obj, defaultThick: 0.35, tagVar: "tag_furn", matVar: "mat_furn") }

        rb.append("\nmodel.commit_operation\nSketchup.active_model.active_view.zoom_extents\n")
        try rb.write(to: rbURL, atomically: true, encoding: .utf8)
        return rbURL
    }

    // MARK: - 4. 2D Vector .SVG Architectural Blueprint

    static func exportSVG(plan: ArchitecturalPlanData, scale: Float, baseName: String, directory: URL) throws -> URL {
        let safeName = MeshAndPointCloudExporter.sanitizeFileName(baseName)
        let svgURL = directory.appendingPathComponent("\(safeName)_plan2d.svg")

        var allPts: [SIMD2<Float>] = []
        for w in plan.walls { allPts.append(contentsOf: w.footprintCorners2D(scale: scale)) }
        for obj in plan.objects { allPts.append(contentsOf: obj.footprintCorners2D(scale: scale)) }
        if allPts.isEmpty {
            allPts = [SIMD2<Float>(-3, -3), SIMD2<Float>(3, 3)]
        }

        var minX = allPts[0].x, maxX = allPts[0].x
        var minZ = allPts[0].y, maxZ = allPts[0].y
        for p in allPts {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minZ = min(minZ, p.y); maxZ = max(maxZ, p.y)
        }

        let pad: Float = 1.0
        let spanX = max(1.0, (maxX - minX) + pad * 2)
        let spanZ = max(1.0, (maxZ - minZ) + pad * 2)
        let pxPerMeter: Float = 110.0
        let widthPx = Int(spanX * pxPerMeter)
        let heightPx = Int(spanZ * pxPerMeter)

        func toSVG(_ p: SIMD2<Float>) -> (Float, Float) {
            let sx = (p.x - minX + pad) * pxPerMeter
            let sy = (p.y - minZ + pad) * pxPerMeter
            return (sx, sy)
        }

        var svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(widthPx)" height="\(heightPx)" viewBox="0 0 \(widthPx) \(heightPx)">
          <rect width="100%" height="100%" fill="#0F1420"/>
          <text x="24" y="34" fill="#E8EEF7" font-family="Helvetica, Arial, sans-serif" font-size="18" font-weight="bold">\(plan.roomName)</text>
          <text x="24" y="56" fill="#67D4FF" font-family="Helvetica, Arial, sans-serif" font-size="13">Área: \(String(format: "%.2f m² (%.1f ft²)", plan.estimatedFloorAreaSqM(scale: scale), plan.estimatedFloorAreaSqFt(scale: scale))) · Perímetro: \(String(format: "%.2f m", plan.totalPerimeterMeters(scale: scale)))</text>
        """

        // Furniture polygons
        for obj in plan.objects {
            let pts = obj.footprintCorners2D(scale: scale).map { p -> String in
                let (x, y) = toSVG(p)
                return String(format: "%.1f,%.1f", x, y)
            }.joined(separator: " ")
            svg.append("\n  <polygon points=\"\(pts)\" fill=\"#1E2B40\" stroke=\"#4A658A\" stroke-width=\"1.5\"/>")
        }

        // Walls
        for w in plan.walls {
            let corners = w.footprintCorners2D(scale: scale, defaultThickness: plan.defaultWallThicknessMeters)
            let pts = corners.map { p -> String in
                let (x, y) = toSVG(p)
                return String(format: "%.1f,%.1f", x, y)
            }.joined(separator: " ")
            svg.append("\n  <polygon points=\"\(pts)\" fill=\"#E5EBF5\" stroke=\"#FFFFFF\" stroke-width=\"1.5\"/>")

            let mid = SIMD2<Float>(w.center3D.x * scale, w.center3D.z * scale)
            let (mx, my) = toSVG(mid)
            svg.append(String(format: "\n  <text x=\"%.1f\" y=\"%.1f\" fill=\"#4EE0FF\" font-family=\"Helvetica, monospace\" font-size=\"12\" text-anchor=\"middle\">%.2f m</text>", mx, my - 8, w.dimensions.x * scale))
        }

        // Windows & Doors
        for win in plan.windows {
            let corners = win.footprintCorners2D(scale: scale, defaultThickness: 0.16)
            let pts = corners.map { p -> String in
                let (x, y) = toSVG(p)
                return String(format: "%.1f,%.1f", x, y)
            }.joined(separator: " ")
            svg.append("\n  <polygon points=\"\(pts)\" fill=\"#38BDF8\" stroke=\"#BAE6FD\" stroke-width=\"1.5\"/>")
        }

        for d in plan.doors {
            let corners = d.footprintCorners2D(scale: scale, defaultThickness: 0.16)
            let pts = corners.map { p -> String in
                let (x, y) = toSVG(p)
                return String(format: "%.1f,%.1f", x, y)
            }.joined(separator: " ")
            svg.append("\n  <polygon points=\"\(pts)\" fill=\"#F59E0B\" stroke=\"#FDE68A\" stroke-width=\"1.5\"/>")
        }

        svg.append("\n</svg>\n")
        try svg.write(to: svgURL, atomically: true, encoding: .utf8)
        return svgURL
    }

    // MARK: - 5. Printable .PDF Blueprint + Spatial Report

    static func exportPDFReport(
        project: ScanProject,
        plan: ArchitecturalPlanData?,
        directory: URL
    ) throws -> URL {
        let safeName = MeshAndPointCloudExporter.sanitizeFileName(project.name)
        let pdfURL = directory.appendingPathComponent("\(safeName)_SpatialReport.pdf")

        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842) // A4
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let scale = project.scaleFactor

        let pdfData = renderer.pdfData { ctx in
            ctx.beginPage()
            let cg = ctx.cgContext

            // Header Banner
            cg.setFillColor(UIColor(red: 0.08, green: 0.11, blue: 0.18, alpha: 1.0).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: 595, height: 92))

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 22),
                .foregroundColor: UIColor.white
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: UIColor(red: 0.38, green: 0.84, blue: 1.0, alpha: 1.0)
            ]

            ("KUBIC 3D · REPORTE ESPACIAL Y PLANO" as NSString).draw(at: CGPoint(x: 36, y: 24), withAttributes: subAttrs)
            (project.name as NSString).draw(at: CGPoint(x: 36, y: 46), withAttributes: titleAttrs)

            var yCursor: CGFloat = 114
            let bodyFont = UIFont.systemFont(ofSize: 12)
            let boldFont = UIFont.boldSystemFont(ofSize: 13)

            func drawKeyVal(_ key: String, _ val: String, x: CGFloat, y: CGFloat) {
                (key as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: bodyFont, .foregroundColor: UIColor.darkGray])
                (val as NSString).draw(at: CGPoint(x: x + 145, y: y), withAttributes: [.font: boldFont, .foregroundColor: UIColor.black])
            }

            if let plan = plan {
                drawKeyVal("Área Útil Estimada:", String(format: "%.2f m² (%.1f ft²)", plan.estimatedFloorAreaSqM(scale: scale), plan.estimatedFloorAreaSqFt(scale: scale)), x: 36, y: yCursor)
                drawKeyVal("Altura Promedio:", String(format: "%.2f m", plan.averageCeilingHeightMeters(scale: scale)), x: 320, y: yCursor)
                yCursor += 22
                drawKeyVal("Perímetro Total:", String(format: "%.2f m", plan.totalPerimeterMeters(scale: scale)), x: 36, y: yCursor)
                drawKeyVal("Volumen Interior:", String(format: "%.2f m³", plan.estimatedVolumeCubicM(scale: scale)), x: 320, y: yCursor)
                yCursor += 22
                drawKeyVal("Sup. Neta de Muros:", String(format: "%.2f m²", plan.netWallAreaSqM(scale: scale)), x: 36, y: yCursor)
                drawKeyVal("Vanos (Puertas/Vent.):", "\(plan.doors.count) puertas / \(plan.windows.count) ventanas", x: 320, y: yCursor)
                yCursor += 34

                // 2D Floorplan Drawing Box
                let planBox = CGRect(x: 36, y: yCursor, width: 523, height: 390)
                cg.setFillColor(UIColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1.0).cgColor)
                cg.fill(planBox)
                cg.setStrokeColor(UIColor(white: 0.82, alpha: 1.0).cgColor)
                cg.stroke(planBox, width: 1.0)

                var allPts: [SIMD2<Float>] = []
                for w in plan.walls { allPts.append(contentsOf: w.footprintCorners2D(scale: scale)) }
                if !allPts.isEmpty {
                    var minX = allPts[0].x, maxX = allPts[0].x
                    var minZ = allPts[0].y, maxZ = allPts[0].y
                    for p in allPts {
                        minX = min(minX, p.x); maxX = max(maxX, p.x)
                        minZ = min(minZ, p.y); maxZ = max(maxZ, p.y)
                    }
                    let spanX = max(0.5, maxX - minX)
                    let spanZ = max(0.5, maxZ - minZ)
                    let fitScale = min((planBox.width - 70) / CGFloat(spanX), (planBox.height - 70) / CGFloat(spanZ))

                    func mapPt(_ p: SIMD2<Float>) -> CGPoint {
                        let px = planBox.midX + CGFloat(p.x - (minX + maxX) * 0.5) * fitScale
                        let py = planBox.midY + CGFloat(p.y - (minZ + maxZ) * 0.5) * fitScale
                        return CGPoint(x: px, y: py)
                    }

                    // Draw furniture
                    cg.setFillColor(UIColor(red: 0.85, green: 0.89, blue: 0.94, alpha: 0.85).cgColor)
                    for obj in plan.objects {
                        let cs = obj.footprintCorners2D(scale: scale)
                        guard cs.count == 4 else { continue }
                        cg.beginPath()
                        cg.move(to: mapPt(cs[0]))
                        for k in 1..<4 { cg.addLine(to: mapPt(cs[k])) }
                        cg.closePath()
                        cg.fillPath()
                    }

                    // Draw walls
                    for w in plan.walls {
                        let cs = w.footprintCorners2D(scale: scale, defaultThickness: plan.defaultWallThicknessMeters)
                        guard cs.count == 4 else { continue }
                        cg.setFillColor(UIColor(red: 0.16, green: 0.20, blue: 0.28, alpha: 1.0).cgColor)
                        cg.beginPath()
                        cg.move(to: mapPt(cs[0]))
                        for k in 1..<4 { cg.addLine(to: mapPt(cs[k])) }
                        cg.closePath()
                        cg.fillPath()

                        let mid = mapPt(SIMD2<Float>(w.center3D.x * scale, w.center3D.z * scale))
                        let dimStr = String(format: "%.2f m", w.dimensions.x * scale) as NSString
                        dimStr.draw(at: CGPoint(x: mid.x - 18, y: mid.y - 16), withAttributes: [
                            .font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold),
                            .foregroundColor: UIColor(red: 0.05, green: 0.35, blue: 0.65, alpha: 1.0)
                        ])
                    }
                }
                yCursor += 408
            } else {
                drawKeyVal("Modo de Captura:", project.mode.badgeTitle, x: 36, y: yCursor)
                drawKeyVal("Triángulos 3D:", "\(project.faceCount)", x: 320, y: yCursor)
                yCursor += 22
                drawKeyVal("Nube de Puntos:", "\(project.pointCloudCount)", x: 36, y: yCursor)
                yCursor += 30
            }

            // User Measurements Table
            if !project.measurements.isEmpty {
                ("COTAS Y MEDICIONES REGISTRADAS EN CAMPO" as NSString).draw(
                    at: CGPoint(x: 36, y: yCursor),
                    withAttributes: [.font: boldFont, .foregroundColor: UIColor.black]
                )
                yCursor += 22
                for m in project.measurements.prefix(10) {
                    let row = "• \(m.label): \(m.formattedMetric(scaleFactor: scale)) (\(m.formattedImperial(scaleFactor: scale)))"
                    (row as NSString).draw(at: CGPoint(x: 42, y: yCursor), withAttributes: [.font: bodyFont, .foregroundColor: UIColor.darkGray])
                    yCursor += 18
                }
            }
        }

        try pdfData.write(to: pdfURL, options: .atomic)
        return pdfURL
    }

    // MARK: - 6. .CSV Quantity Takeoff Schedule

    static func exportCSV(project: ScanProject, plan: ArchitecturalPlanData?, directory: URL) throws -> URL {
        let safeName = MeshAndPointCloudExporter.sanitizeFileName(project.name)
        let csvURL = directory.appendingPathComponent("\(safeName)_Takeoff.csv")
        let s = project.scaleFactor

        var csv = "Categoria,Etiqueta,Largo_m,Alto_m,Espesor_m,Area_m2,Capa_CAD\n"
        if let plan = plan {
            let all = plan.walls + plan.doors + plan.windows + plan.openings + plan.floors + plan.objects
            for item in all {
                let lx = item.dimensions.x * s
                let ly = item.dimensions.y * s
                let lz = item.dimensions.z * s
                let area = (item.category == .floor) ? (lx * max(ly, lz)) : (lx * ly)
                csv.append(String(
                    format: "%@,\"%@\",%.3f,%.3f,%.3f,%.3f,%@\n",
                    item.category.spanishName, item.label, lx, ly, lz, area, item.category.cadLayerName
                ))
            }
        }
        for m in project.measurements {
            csv.append(String(format: "Medicion,\"%@\",%.3f,0,0,0,A-DIMS\n", m.label, m.distanceMeters(scaleFactor: s)))
        }

        try csv.write(to: csvURL, atomically: true, encoding: .utf8)
        return csvURL
    }

    // MARK: - 7. .JSON Portable BIM Export

    static func exportJSON(plan: ArchitecturalPlanData, baseName: String, directory: URL) throws -> URL {
        let safeName = MeshAndPointCloudExporter.sanitizeFileName(baseName)
        let jsonURL = directory.appendingPathComponent("\(safeName)_roomplan_bim.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(plan)
        try data.write(to: jsonURL, options: .atomic)
        return jsonURL
    }
}
