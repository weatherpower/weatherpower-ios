import SwiftUI
import MapLibre
import CoreLocation

/// weatherpower://radar?lat=..&lon=..&z=.. moves the radar camera.
enum RadarJump {
    static var pending: (CLLocationCoordinate2D, Double)?
    static func from(_ url: URL) {
        guard url.host == "radar", let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let lat = q.first(where: { $0.name == "lat" })?.value.flatMap(Double.init), let lon = q.first(where: { $0.name == "lon" })?.value.flatMap(Double.init) else { return }
        pending = (CLLocationCoordinate2D(latitude: lat, longitude: lon), q.first(where: { $0.name == "z" })?.value.flatMap(Double.init) ?? 8)
        NotificationCenter.default.post(name: .radarJump, object: nil)
    }
}
extension Notification.Name { static let radarJump = Notification.Name("wp.radarJump") }

enum MapItem: Identifiable { case warn(MapAlert), md(Mcd)
    var id: String { switch self { case .warn(let a): "w" + a.id; case .md(let m): "m" + m.num } }
}
struct MapPick { let at: CLLocationCoordinate2D; let items: [MapItem] }

/// Shapes the radar tools hand to the map (outlook areas, watches, the route, report pins).
struct ToolPolygon { var ring: Ring; var color: UIColor }
struct ToolLine { var coords: [CLLocationCoordinate2D]; var color: UIColor }
struct MapPin { var coord: CLLocationCoordinate2D; var title: String; var subtitle: String = "" }

/// Everything drawn on the map, handed to the map view in one value.
struct MapContent {
    var frames: [Frame] = []
    var frameIndex = 0
    var opacity = 0.75
    var alerts: [MapAlert] = []
    var selected: String?
    var mcds: [Mcd] = []
    var focus: MapAlert?
    var toolPolys: [ToolPolygon] = []
    var toolLines: [ToolLine] = []
    var pins: [MapPin] = []
    var toolVersion = 0
    var picture: PictureOverlay?
    var lightning = false
    /// Storm markers (rotation, tornado signature, hail) with their 30-minute paths.
    var cells: [Storms.Cell] = []
    /// 10, 20 and 30 mile rings around this point.
    var rings: CLLocationCoordinate2D?
    /// Chase mode: where you've driven.
    var trail: [CLLocationCoordinate2D] = []
    /// Raster overlays by name ("satellite", "hail", "rotation") -> tile URL.
    var overlays: [String: String] = [:]
}

/// The radar map: MapLibre on the WeatherPower basemap, radar tiles, every alert type, MDs, focus mode and tool layers.
///
/// The old Apple Maps version froze the app: it built a tile overlay per frame and the frame timer redrew the map
/// several times a second. Here every frame is a MapLibre raster layer that is added once, and playing the loop only
/// changes two layer opacities per step (the frame going out and the frame coming in). Alerts, MDs and tool shapes
/// are one GeoJSON source each, replaced only when their contents change.
struct RadarMap: UIViewRepresentable {
    var content: MapContent
    var center: CLLocationCoordinate2D?
    var onTap: (CLLocationCoordinate2D, [String], [String]) -> Void
    var onCamera: () -> Void
    @Binding var proxy: MLNMapView?
    /// Split view's lower map follows the top one and takes no touches.
    var interactive = true
    var onStorm: (String) -> Void = { _ in }

    func makeCoordinator() -> Coord { Coord(self) }
    func makeUIView(context: Context) -> MLNMapView {
        let m = MLNMapView(frame: .zero)
        m.delegate = context.coordinator
        m.showsUserLocation = true
        m.attributionButtonPosition = .bottomLeft
        m.logoView.isHidden = true
        m.compassViewPosition = .topLeft
        m.maximumZoomLevel = 16
        m.minimumZoomLevel = 2
        if !interactive { m.isUserInteractionEnabled = false; m.compassView.isHidden = true }
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coord.tap(_:)))
        // let the map's own double-tap zoom win over a single tap
        for g in m.gestureRecognizers ?? [] where (g as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 { tap.require(toFail: g) }
        m.addGestureRecognizer(tap)
        let c = center ?? CLLocationCoordinate2D(latitude: 39, longitude: -96)
        m.setCenter(c, zoomLevel: center == nil ? 3.4 : zoomFor(meters: 350_000, lat: c.latitude), animated: false)
        Task { @MainActor in m.styleURL = await WPMapStyle.phone() }
        DispatchQueue.main.async { proxy = m }
        return m
    }
    func updateUIView(_ m: MLNMapView, context: Context) { context.coordinator.parent = self; context.coordinator.apply(m) }

    final class Coord: NSObject, MLNMapViewDelegate {
        var parent: RadarMap
        private var ready = false
        private var frameLayers: [String: String] = [:]      // frame key -> layer id
        private var shownFrame: String?
        private var shownOpacity = -1.0
        private var drawnAlerts = ""
        private var drawnSelected: String? = "-"
        private var drawnTools = -1
        private var drawnPicture: ObjectIdentifier?
        private var drawnLightning: Bool?
        private var pinAnnotations: [MLNPointAnnotation] = []
        private var drawnCells = "-", drawnRings = "-", drawnTrail = -1
        private var drawnOverlays: [String: String] = [:]
        init(_ p: RadarMap) { parent = p }

        func mapView(_ m: MLNMapView, didFinishLoading style: MLNStyle) {
            // a fresh style has none of our layers
            ready = true; frameLayers = [:]; shownFrame = nil; shownOpacity = -1; drawnAlerts = ""; drawnSelected = "-"
            drawnTools = -1; drawnPicture = nil; drawnLightning = nil
            drawnCells = "-"; drawnRings = "-"; drawnTrail = -1; drawnOverlays = [:]
            setUpLayers(style)
            apply(m)
        }

        // MARK: layers made once per style
        private func setUpLayers(_ s: MLNStyle) {
            let warn = MLNShapeSource(identifier: "wp-warn", shape: nil, options: nil)
            s.addSource(warn)
            let fill = MLNFillStyleLayer(identifier: "wp-warn-fill", source: warn)
            fill.fillColor = NSExpression.featureColor
            fill.fillOpacity = NSExpression.number("fill", 0.12)
            WPMapStyle.addBelowLabels(fill, s)
            let line = MLNLineStyleLayer(identifier: "wp-warn-line", source: warn)
            line.lineColor = NSExpression.featureColor
            line.lineWidth = NSExpression.number("width", 2)
            line.lineJoin = NSExpression(forConstantValue: "round")
            s.addLayer(line)
            let sel = MLNLineStyleLayer(identifier: "wp-warn-sel", source: warn)
            sel.lineColor = NSExpression(forConstantValue: UIColor.white)
            sel.lineWidth = NSExpression(mglJSONObject: ["+", ["coalesce", ["get", "width"], 2], 1.5])
            sel.predicate = NSPredicate(format: "id == %@", "-")
            s.addLayer(sel)

            let mdLabels = MLNShapeSource(identifier: "wp-md-labels", shape: nil, options: nil)
            s.addSource(mdLabels)
            let mdText = MLNSymbolStyleLayer(identifier: "wp-md-text", source: mdLabels)
            mdText.text = NSExpression(forKeyPath: "label")
            mdText.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
            mdText.textFontSize = NSExpression(forConstantValue: 12)
            mdText.textColor = NSExpression(forConstantValue: UIColor(css: "#cfe0ff"))
            mdText.textHaloColor = NSExpression(forConstantValue: UIColor(css: "#0b1a3a"))
            mdText.textHaloWidth = NSExpression(forConstantValue: 1.2)
            mdText.textAllowsOverlap = NSExpression(forConstantValue: true)
            s.addLayer(mdText)

            let mask = MLNShapeSource(identifier: "wp-mask", shape: nil, options: nil)
            s.addSource(mask)
            let maskFill = MLNFillStyleLayer(identifier: "wp-mask-fill", source: mask)
            maskFill.fillColor = NSExpression(forConstantValue: UIColor.black)
            maskFill.fillOpacity = NSExpression(forConstantValue: 0.55)
            s.addLayer(maskFill)

            let tools = MLNShapeSource(identifier: "wp-tool-poly", shape: nil, options: nil)
            s.addSource(tools)
            let tFill = MLNFillStyleLayer(identifier: "wp-tool-fill", source: tools)
            tFill.fillColor = NSExpression.featureColor; tFill.fillOpacity = NSExpression(forConstantValue: 0.28)
            s.insertLayer(tFill, below: fill)
            let tLine = MLNLineStyleLayer(identifier: "wp-tool-outline", source: tools)
            tLine.lineColor = NSExpression.featureColor; tLine.lineWidth = NSExpression(forConstantValue: 1.2)
            s.insertLayer(tLine, below: fill)

            let route = MLNShapeSource(identifier: "wp-tool-line", shape: nil, options: nil)
            s.addSource(route)
            let rLine = MLNLineStyleLayer(identifier: "wp-tool-route", source: route)
            rLine.lineColor = NSExpression.featureColor; rLine.lineWidth = NSExpression(forConstantValue: 5)
            rLine.lineCap = NSExpression(forConstantValue: "round"); rLine.lineJoin = NSExpression(forConstantValue: "round")
            s.addLayer(rLine)

            // chaser layers on top: rings, trail, storm paths and markers
            let rings = MLNShapeSource(identifier: "wp-rings", shape: nil, options: nil)
            s.addSource(rings)
            let ringLine = MLNLineStyleLayer(identifier: "wp-rings", source: rings)
            ringLine.predicate = NSPredicate(format: "k == 'ring'")
            ringLine.lineColor = NSExpression(forConstantValue: UIColor(css: "#C4CBD3")); ringLine.lineOpacity = NSExpression(forConstantValue: 0.55)
            ringLine.lineWidth = NSExpression(forConstantValue: 1.2); ringLine.lineDashPattern = NSExpression(forConstantValue: [3, 3])
            s.addLayer(ringLine)
            let ringText = MLNSymbolStyleLayer(identifier: "wp-rings-label", source: rings)
            ringText.predicate = NSPredicate(format: "k == 'label'")
            ringText.text = NSExpression(forKeyPath: "t")
            ringText.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"]); ringText.textFontSize = NSExpression(forConstantValue: 11)
            ringText.textColor = NSExpression(forConstantValue: UIColor(css: "#E6E9ED")); ringText.textHaloColor = NSExpression(forConstantValue: UIColor(css: "#0F1318"))
            ringText.textHaloWidth = NSExpression(forConstantValue: 1.5); ringText.textAllowsOverlap = NSExpression(forConstantValue: true)
            s.addLayer(ringText)

            let trail = MLNShapeSource(identifier: "wp-trail", shape: nil, options: nil)
            s.addSource(trail)
            let trailLine = MLNLineStyleLayer(identifier: "wp-trail", source: trail)
            trailLine.lineColor = NSExpression(forConstantValue: UIColor(css: "#7CC4F5")); trailLine.lineWidth = NSExpression(forConstantValue: 3)
            trailLine.lineDashPattern = NSExpression(forConstantValue: [0.5, 2]); trailLine.lineCap = NSExpression(forConstantValue: "round")
            s.addLayer(trailLine)

            let storms = MLNShapeSource(identifier: "wp-storms", shape: nil, options: nil)
            s.addSource(storms)
            let path = MLNLineStyleLayer(identifier: "wp-storm-path", source: storms)
            path.predicate = NSPredicate(format: "k == 'path'")
            path.lineColor = NSExpression(forConstantValue: UIColor(css: "#E6E9ED")); path.lineWidth = NSExpression(forConstantValue: 2)
            path.lineDashPattern = NSExpression(forConstantValue: [1.5, 2]); path.lineOpacity = NSExpression(forConstantValue: 0.9)
            s.addLayer(path)
            let end = MLNCircleStyleLayer(identifier: "wp-storm-end", source: storms)
            end.predicate = NSPredicate(format: "k == 'end'")
            end.circleRadius = NSExpression(forConstantValue: 3); end.circleColor = NSExpression(forConstantValue: UIColor(css: "#E6E9ED"))
            s.addLayer(end)
            let dot = MLNCircleStyleLayer(identifier: "wp-storm-dot", source: storms)
            dot.predicate = NSPredicate(format: "k == 'cell'")
            dot.circleRadius = NSExpression(mglJSONObject: ["case", ["==", ["get", "kind"], "cell"], 5, 10])
            dot.circleColor = NSExpression(mglJSONObject: ["to-color", ["match", ["get", "kind"], "tvs", "#E040FB", "meso", "#E5484D", "hail", "#F2B33D", "#C4CBD3"]])
            dot.circleStrokeColor = NSExpression(forConstantValue: UIColor(css: "#0F1318")); dot.circleStrokeWidth = NSExpression(forConstantValue: 2)
            s.addLayer(dot)
            let letter = MLNSymbolStyleLayer(identifier: "wp-storm-letter", source: storms)
            letter.predicate = NSPredicate(format: "k == 'cell'")
            letter.text = NSExpression(forKeyPath: "letter")
            letter.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"]); letter.textFontSize = NSExpression(forConstantValue: 11)
            letter.textColor = NSExpression(forConstantValue: UIColor(css: "#0F1318"))
            letter.textAllowsOverlap = NSExpression(forConstantValue: true); letter.textIgnoresPlacement = NSExpression(forConstantValue: true)
            s.addLayer(letter)
        }

        /// Storm markers, rings and the chase trail. Each source is replaced only when its contents change.
        private func applyChase(_ c: MapContent, _ s: MLNStyle) {
            let cs = c.cells.map { "\($0.id)\($0.lat)\($0.lon)\($0.kind)" }.joined()
            if cs != drawnCells {
                drawnCells = cs
                var feats: [MLNShape] = []
                for cell in c.cells {
                    let at = CLLocationCoordinate2D(latitude: cell.lat, longitude: cell.lon)
                    if let to = cell.ahead(30) {
                        var line = [at, to]
                        let l = MLNPolylineFeature(coordinates: &line, count: 2); l.attributes = ["k": "path"]; feats.append(l)
                        let e = MLNPointFeature(); e.coordinate = to; e.attributes = ["k": "end"]; feats.append(e)
                    }
                    let p = MLNPointFeature(); p.coordinate = at
                    p.attributes = ["k": "cell", "id": cell.id, "kind": cell.kind, "letter": cell.kind == "tvs" ? "T" : cell.kind == "meso" ? "R" : cell.kind == "hail" ? "H" : ""]
                    feats.append(p)
                }
                (s.source(withIdentifier: "wp-storms") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: feats)
            }
            let rs = c.rings.map { "\($0.latitude),\($0.longitude)" } ?? ""
            if rs != drawnRings {
                drawnRings = rs
                var feats: [MLNShape] = []
                if let ctr = c.rings {
                    for mi in [10.0, 20, 30] {
                        var ring = (0...72).map { Geo.move(ctr.latitude, ctr.longitude, Double($0) * 5, mi) }
                        let l = MLNPolylineFeature(coordinates: &ring, count: UInt(ring.count)); l.attributes = ["k": "ring"]; feats.append(l)
                        let t = MLNPointFeature(); t.coordinate = Geo.move(ctr.latitude, ctr.longitude, 0, mi); t.attributes = ["k": "label", "t": "\(Int(mi)) mi"]; feats.append(t)
                    }
                }
                (s.source(withIdentifier: "wp-rings") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: feats)
            }
            if c.trail.count != drawnTrail {
                drawnTrail = c.trail.count
                var pts = c.trail
                (s.source(withIdentifier: "wp-trail") as? MLNShapeSource)?.shape = pts.count < 2 ? nil : MLNPolylineFeature(coordinates: &pts, count: UInt(pts.count))
            }
        }

        /// Satellite goes under the radar; hail and rotation tracks go over it, under the warnings.
        private func applyOverlays(_ c: MapContent, _ s: MLNStyle) {
            guard c.overlays != drawnOverlays else { return }
            for name in ["satellite", "hail", "rotation"] where drawnOverlays[name] != c.overlays[name] {
                let id = "wp-ov-\(name)"
                if let l = s.layer(withIdentifier: id) { s.removeLayer(l) }
                if let src = s.source(withIdentifier: id) { s.removeSource(src) }
                guard let url = c.overlays[name] else { continue }
                let src = MLNRasterTileSource(identifier: id, tileURLTemplates: [url], options: [.tileSize: 256, .maximumZoomLevel: name == "satellite" ? 8 : 12])
                s.addSource(src)
                let l = MLNRasterStyleLayer(identifier: id, source: src)
                l.rasterOpacity = NSExpression(forConstantValue: name == "satellite" ? 0.75 : name == "hail" ? 0.75 : 0.8)
                l.rasterFadeDuration = NSExpression(forConstantValue: 0)
                if name == "satellite" {
                    if let lowest = s.layers.first(where: { $0.identifier.hasPrefix("wp-frame-") }) ?? s.layer(withIdentifier: "wp-tool-fill") { s.insertLayer(l, below: lowest) }
                    else { WPMapStyle.addBelowLabels(l, s) }
                } else if let a = s.layer(withIdentifier: "wp-tool-fill") { s.insertLayer(l, below: a) } else { WPMapStyle.addBelowLabels(l, s) }
            }
            drawnOverlays = c.overlays
        }

        /// Only what changed is touched, so nothing flashes and the frame timer stays cheap.
        func apply(_ m: MLNMapView) {
            guard ready, let s = m.style else { return }
            let c = parent.content
            applyFrames(c, s)
            applyLightning(c, s)
            applyPicture(c, s)
            applyAlerts(c, s)
            if drawnSelected != c.selected {
                (s.layer(withIdentifier: "wp-warn-sel") as? MLNLineStyleLayer)?.predicate = NSPredicate(format: "id == %@", c.selected ?? "-")
                drawnSelected = c.selected
            }
            if drawnTools != c.toolVersion { drawnTools = c.toolVersion; applyTools(c, s, m) }
            applyOverlays(c, s)
            applyChase(c, s)
        }

        private func applyFrames(_ c: MapContent, _ s: MLNStyle) {
            let want = Set(c.frames.map(\.key))
            if want != Set(frameLayers.keys) {
                for (k, id) in frameLayers where !want.contains(k) {
                    if let l = s.layer(withIdentifier: id) { s.removeLayer(l) }
                    if let src = s.source(withIdentifier: id) { s.removeSource(src) }
                    frameLayers[k] = nil
                    if shownFrame == k { shownFrame = nil }
                }
                let anchor = s.layer(withIdentifier: "wp-ov-hail") ?? s.layer(withIdentifier: "wp-ov-rotation") ?? s.layer(withIdentifier: "wp-tool-fill") ?? s.layer(withIdentifier: "wp-warn-fill")
                for f in c.frames where frameLayers[f.key] == nil {
                    let id = "wp-frame-\(UInt(bitPattern: f.key.hashValue))"
                    if s.source(withIdentifier: id) == nil {
                        let src = MLNRasterTileSource(identifier: id, tileURLTemplates: [f.template],
                                                      options: [.tileSize: 256, .maximumZoomLevel: f.maxZoom, .minimumZoomLevel: 0])
                        s.addSource(src)
                        let l = MLNRasterStyleLayer(identifier: id, source: src)
                        l.rasterOpacity = NSExpression(forConstantValue: 0)
                        l.rasterFadeDuration = NSExpression(forConstantValue: 0)
                        l.rasterResamplingMode = NSExpression(forConstantValue: "nearest")
                        l.rasterOpacityTransition = MLNTransition(duration: 0, delay: 0)
                        if let a = anchor { s.insertLayer(l, below: a) } else { WPMapStyle.addBelowLabels(l, s) }
                    }
                    frameLayers[f.key] = id
                }
            }
            let cur = c.frames.indices.contains(c.frameIndex) ? c.frames[c.frameIndex].key : nil
            guard cur != shownFrame || c.opacity != shownOpacity else { return }
            if let old = shownFrame, old != cur, let id = frameLayers[old] {
                (s.layer(withIdentifier: id) as? MLNRasterStyleLayer)?.rasterOpacity = NSExpression(forConstantValue: 0)
            }
            if let k = cur, let id = frameLayers[k] {
                (s.layer(withIdentifier: id) as? MLNRasterStyleLayer)?.rasterOpacity = NSExpression(forConstantValue: c.opacity)
            }
            shownFrame = cur; shownOpacity = c.opacity
        }

        /// NOAA nowCOAST lightning strike density, a new set of tiles every 5 minutes.
        private func applyLightning(_ c: MapContent, _ s: MLNStyle) {
            let slot = Int(Date().timeIntervalSince1970 / 300)
            let key = c.lightning
            if drawnLightning == key && (!key || s.source(withIdentifier: "wp-lightning-\(slot)") != nil) { return }
            drawnLightning = key
            for l in s.layers where l.identifier.hasPrefix("wp-lightning-") { s.removeLayer(l) }
            for src in s.sources where src.identifier.hasPrefix("wp-lightning-") { s.removeSource(src) }
            guard key else { return }
            let id = "wp-lightning-\(slot)"
            let src = MLNRasterTileSource(identifier: id, tileURLTemplates: [Lightning.tiles(slot: slot)], options: [.tileSize: 256])
            s.addSource(src)
            let l = MLNRasterStyleLayer(identifier: id, source: src)
            l.rasterOpacity = NSExpression(forConstantValue: 0.9)
            l.rasterFadeDuration = NSExpression(forConstantValue: 0)
            if let a = s.layer(withIdentifier: "wp-warn-fill") { s.insertLayer(l, below: a) } else { WPMapStyle.addBelowLabels(l, s) }
        }

        private func applyPicture(_ c: MapContent, _ s: MLNStyle) {
            let key = c.picture.map { ObjectIdentifier($0) }
            guard key != drawnPicture else { return }
            drawnPicture = key
            guard let p = c.picture else {
                if let l = s.layer(withIdentifier: "wp-model") { s.removeLayer(l) }
                if let src = s.source(withIdentifier: "wp-model") { s.removeSource(src) }
                return
            }
            let quad = MLNCoordinateQuad(topLeft: CLLocationCoordinate2D(latitude: p.north, longitude: p.west),
                                         bottomLeft: CLLocationCoordinate2D(latitude: p.south, longitude: p.west),
                                         bottomRight: CLLocationCoordinate2D(latitude: p.south, longitude: p.east),
                                         topRight: CLLocationCoordinate2D(latitude: p.north, longitude: p.east))
            if let src = s.source(withIdentifier: "wp-model") as? MLNImageSource { src.coordinates = quad; src.image = p.image; return }
            let src = MLNImageSource(identifier: "wp-model", coordinateQuad: quad, image: p.image)
            s.addSource(src)
            let l = MLNRasterStyleLayer(identifier: "wp-model", source: src)
            l.rasterOpacity = NSExpression(forConstantValue: 0.78)
            l.rasterFadeDuration = NSExpression(forConstantValue: 0)
            if let a = s.layer(withIdentifier: "wp-warn-fill") { s.insertLayer(l, below: a) } else { WPMapStyle.addBelowLabels(l, s) }
        }

        private func applyAlerts(_ c: MapContent, _ s: MLNStyle) {
            var sig = ""
            for a in c.alerts { sig += a.id; sig += ":"; sig += String(a.shape?.count ?? 0); sig += "," }
            sig += "|"; sig += c.mcds.map(\.num).joined(separator: ","); sig += "|"; sig += c.focus?.id ?? ""
            guard sig != drawnAlerts else { return }
            drawnAlerts = sig

            var features: [MLNPolygonFeature] = []
            for a in c.alerts.sorted(by: { $0.rank < $1.rank }) {
                let color = UIColor(css: a.color).hex
                let fill = a.isWatch ? 0.05 : a.isAdvisory ? 0.07 : 0.14
                let width = a.flags.emergency || a.flags.pds ? 3.2 : a.isAdvisory ? 1.4 : 2.2
                for poly in a.shape ?? [] where !(poly.first ?? []).isEmpty {
                    features.append(polygon(poly, ["id": a.id, "color": color, "fill": fill, "width": width]))
                }
            }
            var labels: [MLNPointFeature] = []
            for md in c.mcds {
                for poly in md.shape where !(poly.first ?? []).isEmpty {
                    features.append(polygon([poly[0]], ["id": "md:" + md.num, "color": "#EF343D", "fill": 0.035, "width": 2.5]))
                }
                let p = MLNPointFeature(); p.coordinate = md.center; p.attributes = ["label": "MD \(md.number)"]; labels.append(p)
            }
            (s.source(withIdentifier: "wp-warn") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: features)
            (s.source(withIdentifier: "wp-md-labels") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: labels)

            var mask: MLNShape?
            if let f = c.focus, let shape = f.shape {
                var world = [CLLocationCoordinate2D(latitude: -85, longitude: -180), CLLocationCoordinate2D(latitude: 85, longitude: -180),
                             CLLocationCoordinate2D(latitude: 85, longitude: 180), CLLocationCoordinate2D(latitude: -85, longitude: 180)]
                let holes = shape.compactMap { $0.first }.filter { !$0.isEmpty }.map { r -> MLNPolygon in var r = r; return MLNPolygon(coordinates: &r, count: UInt(r.count)) }
                mask = MLNPolygonFeature(coordinates: &world, count: 4, interiorPolygons: holes)
            }
            (s.source(withIdentifier: "wp-mask") as? MLNShapeSource)?.shape = mask
        }

        private func polygon(_ poly: Poly, _ attrs: [String: Any]) -> MLNPolygonFeature {
            var outer = poly[0]
            let holes = poly.dropFirst().filter { !$0.isEmpty }.map { r -> MLNPolygon in var r = r; return MLNPolygon(coordinates: &r, count: UInt(r.count)) }
            let f = MLNPolygonFeature(coordinates: &outer, count: UInt(outer.count), interiorPolygons: holes)
            f.attributes = attrs
            return f
        }

        private func applyTools(_ c: MapContent, _ s: MLNStyle, _ m: MLNMapView) {
            let polys = c.toolPolys.filter { !$0.ring.isEmpty }.map { t -> MLNPolygonFeature in
                var r = t.ring; let f = MLNPolygonFeature(coordinates: &r, count: UInt(r.count)); f.attributes = ["color": t.color.hex]; return f
            }
            let lines = c.toolLines.filter { $0.coords.count > 1 }.map { t -> MLNPolylineFeature in
                var r = t.coords; let f = MLNPolylineFeature(coordinates: &r, count: UInt(r.count)); f.attributes = ["color": t.color.hex]; return f
            }
            (s.source(withIdentifier: "wp-tool-poly") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: polys)
            (s.source(withIdentifier: "wp-tool-line") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: lines)
            if !pinAnnotations.isEmpty { m.removeAnnotations(pinAnnotations) }
            pinAnnotations = c.pins.map { p in let a = MLNPointAnnotation(); a.coordinate = p.coord; a.title = p.title; a.subtitle = p.subtitle; return a }
            if !pinAnnotations.isEmpty { m.addAnnotations(pinAnnotations) }
        }

        func mapView(_ m: MLNMapView, annotationCanShowCallout a: MLNAnnotation) -> Bool { !(a is MLNUserLocation) }

        func mapViewRegionIsChanging(_ m: MLNMapView) { parent.onCamera() }
        func mapView(_ m: MLNMapView, regionDidChangeAnimated animated: Bool) { parent.onCamera() }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let m = g.view as? MLNMapView, ready else { return }
            let pt = g.location(in: m), coord = m.convert(pt, toCoordinateFrom: m)
            let near = CGRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28)
            if let id = m.visibleFeatures(in: near, styleLayerIdentifiers: ["wp-storm-dot"]).compactMap({ $0.attribute(forKey: "id") as? String }).first {
                parent.onStorm(id); return
            }
            var warn: [String] = [], md: [String] = []
            let hits = m.visibleFeatures(at: pt, styleLayerIdentifiers: ["wp-warn-fill"])
            for f in hits {
                guard let id = f.attribute(forKey: "id") as? String else { continue }
                if id.hasPrefix("md:") { let n = String(id.dropFirst(3)); if !md.contains(n) { md.append(n) } }
                else if !warn.contains(id) { warn.append(id) }
            }
            parent.onTap(coord, warn, md)
        }
    }
}

// MARK: - the radar screen

struct RadarView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var modelLayer = ModelLayer.shared
    @State private var map: MLNMapView?
    @State private var frames: [Frame] = []
    @State private var index = 0
    @State private var playing = true
    @State private var note: String?
    @State private var product = RadarProduct(rawValue: Prefs.shared.radarProduct) ?? .reflectivity
    @State private var source = RadarSource(rawValue: Prefs.shared.radarSource) ?? .composite
    @State private var site = Prefs.shared.radarSite
    @State private var opacity = Prefs.shared.radarOpacity
    @State private var alerts: [MapAlert] = []
    @State private var mcds: [Mcd] = []
    @State private var pick: MapPick?
    @State private var pickIndex = 0
    @State private var camTick = 0
    @State private var focus: MapAlert?
    @State private var detail: MapAlert?
    @State private var detailMd: Mcd?
    @State private var layers = false
    @State private var tools = false
    @State private var tool: RadarTool?
    @State private var toolPolys: [ToolPolygon] = []
    @State private var toolLines: [ToolLine] = []
    @State private var pins: [MapPin] = []
    @State private var toolVersion = 0
    @State private var towers: [Tower] = []
    @State private var lightning = Prefs.shared.flag("radarLightning", false)
    // tilts, split view, chase mode and the chaser layers (Android RadarScreen / ChaseUi / ChaseLayers)
    @State private var tilt = min(max(Prefs.shared.d.integer(forKey: "radarTilt"), 0), 3)
    @State private var angles: [Double] = []
    @State private var loopAngle: Double?
    @State private var split = false
    @State private var map2: MLNMapView?
    @State private var frames2: [Frame] = []
    @State private var chase = false
    @State private var me: CLLocationCoordinate2D?
    @State private var trail: [CLLocationCoordinate2D] = []
    @State private var cells: [Storms.Cell] = []
    @State private var stormPick: Storms.Cell?
    @State private var followId: String?
    @State private var overlays: [String: String] = [:]
    @State private var stormsOn = Prefs.shared.flag("radarStorms", true)
    @State private var ringsOn = Prefs.shared.flag("radarRings", false)
    @State private var satOn = Prefs.shared.flag("radarSatellite", false)
    @State private var hailOn = Prefs.shared.flag("radarHail", false)
    @State private var rotOn = Prefs.shared.flag("radarRotation", false)
    struct Show: Equatable { var warn, watch, adv, canada, mcd: Bool }
    @State private var show = Show(warn: Prefs.shared.flag("radarWarnings"), watch: Prefs.shared.flag("alertWatch"), adv: Prefs.shared.flag("alertAdv", false),
                                   canada: Prefs.shared.flag("alertCanada", false), mcd: Prefs.shared.flag("alertMcd"))

    private var shown: [MapAlert] {
        let now = Date()
        return alerts.filter { a in a.ends > now && (a.isWatch ? show.watch : a.isAdvisory ? show.adv : show.warn) && (a.country != "CA" || show.canada) }
    }
    private var selectedId: String? {
        if let p = pick, p.items.indices.contains(pickIndex), case .warn(let a) = p.items[pickIndex] { return a.id }
        return focus?.id
    }
    private var content: MapContent {
        MapContent(frames: frames, frameIndex: index, opacity: opacity, alerts: shown, selected: selectedId,
                   mcds: show.mcd ? mcds.filter { ($0.expires ?? .distantFuture) > Date() } : [],
                   focus: focus, toolPolys: toolPolys, toolLines: toolLines, pins: pins, toolVersion: toolVersion,
                   picture: modelLayer.picture, lightning: lightning,
                   cells: stormsOn || chase ? cells : [], rings: ringsOn ? me : nil, trail: chase ? trail : [], overlays: overlays)
    }
    /// Split view: the other product from the same radar and tilt.
    private var other: RadarProduct { product == .reflectivity ? .velocity : .reflectivity }
    private var content2: MapContent {
        MapContent(frames: frames2, frameIndex: frames2.isEmpty ? 0 : (frames.count > 1 && frames2.count > 1 ? min(index, frames2.count - 1) : frames2.count - 1),
                   opacity: opacity, alerts: shown, mcds: [], cells: stormsOn || chase ? cells : [], rings: ringsOn ? me : nil, trail: chase ? trail : [])
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                RadarMap(content: content, center: model.place.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
                         onTap: tapped, onCamera: { if pick != nil { camTick &+= 1 }; followSplit() }, proxy: $map,
                         onStorm: { id in stormPick = cells.first { $0.id == id }; pick = nil })
                    .overlay(alignment: .bottomLeading) { if split { splitLabel(product.short + (tilt > 0 ? " · tilt \(tilt + 1)" : "")) } }
                if split {
                    RadarMap(content: content2, center: map?.centerCoordinate, onTap: { _, _, _ in }, onCamera: {}, proxy: $map2, interactive: false)
                        .overlay(alignment: .topLeading) { splitLabel(other.short) }
                        .overlay(Rectangle().fill(Color.black).frame(height: 2), alignment: .top)
                        .onAppear { followSplit() }
                }
            }
            .ignoresSafeArea(edges: .top)
            if let p = pick, let m = map {
                MapPopup(map: m, pick: p, tick: camTick, index: $pickIndex, open: { item in
                    switch item { case .warn(let a): detail = a; case .md(let d): detailMd = d }
                }).id("\(p.at.latitude)\(p.at.longitude)")
            }
            VStack {
                HStack(alignment: .top) {
                    if let f = focus {
                        Button { focus = nil } label: {
                            Label("Focus: \(f.event)", systemImage: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 12).padding(.vertical, 7).background(Color(hex: 0x181B21), in: Capsule())
                        }
                    }
                    if chase, let p = me, let w = nearestWarning(shown, p.latitude, p.longitude) {
                        Button { detail = w.a } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(w.inside ? "YOU'RE IN A \(w.a.event.uppercased())" : w.a.event.uppercased()).font(.caption.weight(.bold)).foregroundStyle(.white)
                                Text(w.inside ? "Until \(Fmt.time(w.a.ends, zone: model.zone))" : "\(Storms.miles(w.miles)) \(w.dir) of you · until \(Fmt.time(w.a.ends, zone: model.zone))").font(.caption2).foregroundStyle(.white.opacity(0.9))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Color(UIColor(css: w.a.color)).opacity(w.inside ? 0.95 : 0.8), in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                    VStack(spacing: 10) {
                        mapButton(chase ? "car.fill" : "car") { setChase(!chase) }
                        mapButton("square.3.layers.3d") { layers = true }
                        mapButton("wrench.and.screwdriver") { tools = true }
                        mapButton("location") {
                            if let g = model.gps { map?.setCenter(CLLocationCoordinate2D(latitude: g.lat, longitude: g.lon), zoomLevel: zoomFor(meters: 250_000, lat: g.lat), animated: true) }
                        }
                    }
                }.padding(.horizontal, 14).padding(.top, 8)
                Spacer()
                if let c = stormPick {
                    StormCard(c: c, me: me ?? model.gps.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }, following: followId == c.id,
                              follow: { followId = followId == c.id ? nil : c.id; if followId != nil { centerOn(c) } },
                              close: { stormPick = nil; followId = nil })
                        .padding(.horizontal, 12).padding(.bottom, 8)
                }
                if chase {
                    HStack(spacing: 10) {
                        bigButton(split ? "Single map" : "Split", split) { setSplit(!split) }
                        bigButton("Exit chase", false) { setChase(false) }
                    }.padding(.horizontal, 14).padding(.bottom, 6)
                }
                player.padding(.horizontal, 14).padding(.bottom, 18)
            }
        }
        .background(Wp.ground)
        .task { await loadFrames(); await loadAlerts() }
        .task(id: playing) {
            while playing && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 550_000_000)
                guard frames.count > 1 else { continue }
                index = index >= frames.count - 1 ? 0 : index + 1
                if index == frames.count - 1 { try? await Task.sleep(nanoseconds: 900_000_000) }
            }
        }
        .task { while !Task.isCancelled { try? await Task.sleep(nanoseconds: 60_000_000_000); await loadAlerts(); if source == .composite { await loadFrames(keepPlace: true) } } }
        // storm markers every minute; following a storm keeps it centered; "heading your way" in chase mode
        .task(id: stormsOn || chase) {
            guard stormsOn || chase else { cells = []; return }
            while !Task.isCancelled {
                if let list = try? await Storms.cells() {
                    cells = list
                    if let id = followId, let c = list.first(where: { $0.id == id }) { centerOn(c); if stormPick != nil { stormPick = c } }
                    if let p = me ?? model.gps.map({ CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }), chase || Prefs.shared.stormNotices {
                        StormNotifier.check(list, p.latitude, p.longitude)
                    }
                }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        // your live position: the trail in chase mode, rings, storm arrival times
        .task(id: chase) {
            while !Task.isCancelled {
                if let l = map?.userLocation?.location, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 200, Date().timeIntervalSince(l.timestamp) < 60 {
                    let c = l.coordinate
                    me = c
                    if chase, trail.last.map({ Geo.distanceBearing($0.latitude, $0.longitude, c.latitude, c.longitude).0 > 0.02 }) ?? true {
                        trail.append(c); if trail.count > 2000 { trail.removeFirst(trail.count - 2000) }
                    }
                } else if me == nil, let g = model.gps { me = CLLocationCoordinate2D(latitude: g.lat, longitude: g.lon) }
                try? await Task.sleep(nanoseconds: chase ? 5_000_000_000 : 30_000_000_000)
            }
        }
        .task(id: "\(satOn)\(hailOn)\(rotOn)") {
            while !Task.isCancelled {
                var o: [String: String] = [:]
                if satOn { o["satellite"] = Satellite.tiles() }
                if hailOn, let t = try? await Mrms.tiles("hail") { o["hail"] = t }
                if rotOn, let t = try? await Mrms.tiles("rotation") { o["rotation"] = t }
                overlays = o
                try? await Task.sleep(nanoseconds: 600_000_000_000)
            }
        }
        .task(id: site ?? "") { if let s = site { angles = await RadarService.tiltAngles(s) } }
        .toolbar(chase ? .hidden : .visible, for: .tabBar)
        .onDisappear { if chase { setChase(false) } }
        .onReceive(NotificationCenter.default.publisher(for: .radarJump)) { _ in jump() }
        .onChange(of: map) { _, _ in jump() }
        .sheet(isPresented: $layers) { layersSheet.presentationDetents([.medium, .large]).presentationBackground(Color(hex: 0x12161C)) }
        .sheet(isPresented: $tools) { toolsSheet.presentationDetents([.medium]).presentationBackground(Color(hex: 0x12161C)) }
        .sheet(item: $tool) { t in
            RadarToolView(tool: t, map: map, polys: $toolPolys, lines: $toolLines, pins: $pins, redraw: { toolVersion += 1 })
                .presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .fullScreenCover(item: $detail) { a in
            AlertDetails(a: a, zoom: { zoom(a); detail = nil }, focus: { focus = a; pick = nil; zoom(a); detail = nil }, close: { detail = nil }).presentationBackground(.clear)
        }
        .fullScreenCover(item: $detailMd) { m in McdDetails(m: m, close: { detailMd = nil }).presentationBackground(.clear) }
    }

    private func mapButton(_ icon: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 17, weight: .medium)).foregroundStyle(Wp.text).frame(width: 44, height: 44).glass(14) }
    }

    private func bigButton(_ title: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title).font(.body.weight(.semibold)).foregroundStyle(on ? Wp.onAccentContainer : Wp.text)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(on ? Wp.accentContainer : Color.clear, in: RoundedRectangle(cornerRadius: 16))
                .glass(16)
        }.buttonStyle(.plain)
    }

    private func splitLabel(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 4).background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6)).padding(10)
    }

    /// Chase mode: the radar goes big, the tab bar hides, the screen stays on, and the trail starts.
    private func setChase(_ on: Bool) {
        chase = on
        UIApplication.shared.isIdleTimerDisabled = on
        if on {
            trail = []
            if let p = map?.userLocation?.location?.coordinate ?? me ?? model.gps.map({ CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }) {
                map?.setCenter(p, zoomLevel: 8.6, animated: true)
            }
        }
    }

    /// Split needs one radar site: the composite has no velocity.
    private func setSplit(_ on: Bool) {
        if on && source != .site {
            source = .site
            if site == nil, let g = model.place { Task { towers = await RadarService.towers(); site = RadarService.nearest(towers, g.lat, g.lon)?.id; save() } }
            else { save() }
        }
        split = on
        if on { Task { await loadFrames2() } } else { frames2 = [] }
    }

    private func followSplit() {
        guard split, let a = map, let b = map2 else { return }
        b.setCenter(a.centerCoordinate, zoomLevel: a.zoomLevel, direction: a.direction, animated: false)
    }

    private func centerOn(_ c: Storms.Cell) {
        guard let m = map else { return }
        m.setCenter(CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon), zoomLevel: max(m.zoomLevel, 8), animated: true)
    }

    private func loadFrames2() async {
        guard split, let s = site, let l = try? await RadarService.site(s, other, tilt: tilt) else { frames2 = []; return }
        frames2 = l.frames
    }

    private var player: some View {
        HStack(spacing: 12) {
            Button { playing.toggle() } label: { Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 30) }
            if frames.count > 1 {
                Slider(value: Binding(get: { Double(index) }, set: { playing = false; index = Int($0.rounded()) }), in: 0...Double(frames.count - 1))
            } else { Spacer() }
            VStack(alignment: .trailing, spacing: 1) {
                Text(frames.indices.contains(index) ? frames[index].time.map { Fmt.time($0, zone: model.zone) } ?? "Latest" : "--").font(.caption.monospacedDigit().weight(.semibold))
                Text(source == .composite ? "US composite" : (site ?? "") + (loopAngle ?? (tilt == 0 ? nil : angles.indices.contains(tilt) && !angles[tilt].isNaN ? angles[tilt] : nil)).map { String(format: " · %.1f°", $0) }.unwrap(or: ""))
                    .font(.caption2).foregroundStyle(Wp.text2)
            }
        }
        .foregroundStyle(Wp.text).padding(.horizontal, 14).padding(.vertical, 10).glass(18)
        .overlay(alignment: .top) { if let n = note { Text(n).font(.caption2).foregroundStyle(Wp.text2).offset(y: -18) } }
    }

    // MARK: data
    private func loadFrames(keepPlace: Bool = false) async {
        let wasLatest = index >= frames.count - 1
        if source == .site, let s = site, let l = try? await RadarService.site(s, product, tilt: tilt) { frames = l.frames; note = l.note; loopAngle = l.angle }
        else { let l = await RadarService.composite(); frames = l.frames; loopAngle = nil; note = product == .reflectivity || source == .composite ? l.note : "Velocity and CC need a single radar site." }
        if split { await loadFrames2() }
        if !keepPlace || wasLatest || index >= frames.count { index = max(0, frames.count - 1) }
    }

    private func loadAlerts() async {
        await MapAlerts.shared.refresh()
        if show.canada { await MapAlerts.shared.refreshCanada() }
        alerts = await allAlerts()
        if await MapAlerts.shared.fillZones(shown) { alerts = await allAlerts() }
        if show.mcd { await Mcds.shared.refresh(); mcds = await Mcds.shared.list }
        // drop expired items from an open popup
        if let p = pick {
            let items = p.items.filter { i in switch i { case .warn(let a): a.ends > Date(); case .md(let m): (m.expires ?? .distantFuture) > Date() } }
            pick = items.isEmpty ? nil : MapPick(at: p.at, items: items); pickIndex = min(pickIndex, max(0, items.count - 1))
        }
    }

    private func allAlerts() async -> [MapAlert] {
        let us = await MapAlerts.shared.us
        guard show.canada else { return us }
        return us + (await MapAlerts.shared.canada)
    }

    private func tapped(_ c: CLLocationCoordinate2D, _ warn: [String], _ md: [String]) {
        let items: [MapItem] = shown.filter { warn.contains($0.id) }.sorted { $0.rank > $1.rank }.map { .warn($0) } + mcds.filter { md.contains($0.num) }.map { .md($0) }
        pick = items.isEmpty ? nil : MapPick(at: c, items: items); pickIndex = 0
        for case .warn(let a) in items where a.isWatch && a.watch == nil { Task { a.watch = await MapAlerts.shared.watchInfo(a); camTick &+= 1 } }
    }

    private func zoom(_ a: MapAlert) {
        guard let m = map, let shape = a.shape else { return }
        let pts = shape.flatMap { $0.first ?? [] }
        guard let b = Bounds(pts) else { return }
        m.setVisibleCoordinateBounds(b.mln, edgePadding: UIEdgeInsets(top: 120, left: 40, bottom: 220, right: 40), animated: true, completionHandler: nil)
    }

    private func jump() {
        guard let m = map, let j = RadarJump.pending else { return }
        let (c, z) = j
        RadarJump.pending = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { m.setCenter(c, zoomLevel: z, animated: true) }
    }

    // MARK: sheets
    private var layersSheet: some View {
        NavigationStack {
            Form {
                Section("Radar") {
                    Picker("Source", selection: $source) { Text("US composite").tag(RadarSource.composite); Text("Single site").tag(RadarSource.site) }.pickerStyle(.segmented)
                    if source == .site {
                        Picker("Product", selection: $product) { ForEach(RadarProduct.allCases) { Text($0.short).tag($0) } }.pickerStyle(.segmented)
                        Picker("Site", selection: Binding(get: { site ?? "" }, set: { site = $0 })) { ForEach(towers) { Text("\($0.id) · \($0.name)").tag($0.id) } }
                        Picker("Tilt", selection: $tilt) {
                            ForEach(0..<4, id: \.self) { i in
                                Text(angles.indices.contains(i) && !angles[i].isNaN ? String(format: "%.1f°", angles[i]) : "Tilt \(i + 1)").tag(i)
                            }
                        }.pickerStyle(.segmented)
                        Text("Higher tilts look further up into the storm. Above the lowest tilt, and for CC, you see the newest scan without a loop.").font(.caption).foregroundStyle(Wp.text2)
                    }
                    VStack(alignment: .leading) { Text("Opacity \(Int(opacity * 100))%").font(.subheadline); Slider(value: $opacity, in: 0.2...1) }
                }
                Section("On the map") {
                    Toggle("Lightning", isOn: $lightning)
                    if lightning { Text("NOAA lightning strike density, updated about every 15 minutes.").font(.caption).foregroundStyle(Wp.text2) }
                    Toggle("Storm markers", isOn: $stormsOn)
                    if stormsOn { Text("T tornado signature, R rotation, H hail, with where each storm will be in 30 minutes. Tap one for details.").font(.caption).foregroundStyle(Wp.text2) }
                    Toggle("Range rings (10, 20, 30 mi)", isOn: $ringsOn)
                    Toggle("Satellite under radar", isOn: $satOn)
                    Toggle("Hail tracks (last 4 hours)", isOn: $hailOn)
                    Toggle("Rotation tracks (last 4 hours)", isOn: $rotOn)
                }
                Section("Alerts on the map") {
                    Toggle("Warnings", isOn: $show.warn)
                    Toggle("Watches", isOn: $show.watch)
                    Toggle("Advisories and statements", isOn: $show.adv)
                    Toggle("Mesoscale discussions", isOn: $show.mcd)
                    Toggle("Canada", isOn: $show.canada)
                    if show.mcd { Text(mcds.isEmpty ? "No active SPC mesoscale discussions." : "Active: " + mcds.map { "MD \($0.number)" }.joined(separator: ", ")).font(.caption).foregroundStyle(Wp.text2) }
                }
                Section { HStack(spacing: 2) { ForEach(Array(RadarService.dbz.enumerated()), id: \.offset) { _, s in Rectangle().fill(Color(hex: s.1)).frame(height: 8) } }
                    Text("Reflectivity (dBZ): light rain to hail").font(.caption).foregroundStyle(Wp.text2) }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Layers").navigationBarTitleDisplayMode(.inline)
            .task { towers = await RadarService.towers(); if site == nil, let g = model.place { site = RadarService.nearest(towers, g.lat, g.lon)?.id } }
            .onChange(of: source) { save() }.onChange(of: product) { save() }.onChange(of: site) { save() }
            .onChange(of: opacity) { Prefs.shared.radarOpacity = opacity; AccountSync.changed() }
            .onChange(of: lightning) { Prefs.shared.setFlag("radarLightning", lightning); AccountSync.changed() }
            .onChange(of: tilt) { Prefs.shared.d.set(tilt, forKey: "radarTilt"); Task { await loadFrames() } }
            .onChange(of: stormsOn) { Prefs.shared.setFlag("radarStorms", stormsOn) }
            .onChange(of: ringsOn) { Prefs.shared.setFlag("radarRings", ringsOn) }
            .onChange(of: satOn) { Prefs.shared.setFlag("radarSatellite", satOn) }
            .onChange(of: hailOn) { Prefs.shared.setFlag("radarHail", hailOn) }
            .onChange(of: rotOn) { Prefs.shared.setFlag("radarRotation", rotOn) }
            .onChange(of: show.warn) { saveShow() }.onChange(of: show.watch) { saveShow() }.onChange(of: show.adv) { saveShow() }.onChange(of: show.mcd) { saveShow() }.onChange(of: show.canada) { saveShow() }
        }
    }
    private func save() { let p = Prefs.shared; p.radarSource = source.rawValue; p.radarProduct = product.rawValue; p.radarSite = site; Task { await loadFrames() } }
    private func saveShow() {
        let p = Prefs.shared; p.setFlag("radarWarnings", show.warn); p.setFlag("alertWatch", show.watch); p.setFlag("alertAdv", show.adv); p.setFlag("alertMcd", show.mcd); p.setFlag("alertCanada", show.canada)
        AccountSync.changed()
        Task { await loadAlerts() }
    }

    private var toolsSheet: some View {
        NavigationStack {
            List {
                Button { tools = false; setChase(!chase) } label: {
                    Label { VStack(alignment: .leading) { Text(chase ? "Exit chase mode" : "Chase mode").foregroundStyle(Wp.text); Text("Big radar, your trail, the nearest warning, storm arrival alerts. Keeps the screen on.").font(.caption).foregroundStyle(Wp.text2) } } icon: { Image(systemName: "car.fill").foregroundStyle(Wp.accent) }
                }
                Button { tools = false; setSplit(!split) } label: {
                    Label { VStack(alignment: .leading) { Text(split ? "Close split view" : "Split view").foregroundStyle(Wp.text); Text("Reflectivity and velocity from the same radar, one above the other.").font(.caption).foregroundStyle(Wp.text2) } } icon: { Image(systemName: "rectangle.split.1x2").foregroundStyle(Wp.accent) }
                }
                ForEach(RadarTool.allCases) { t in
                    Button { tools = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { tool = t } } label: {
                        Label { VStack(alignment: .leading) { Text(t.title).foregroundStyle(Wp.text); Text(t.detail).font(.caption).foregroundStyle(Wp.text2) } } icon: { Image(systemName: t.icon).foregroundStyle(Wp.accent) }
                    }
                }
            }
            .scrollContentBackground(.hidden).navigationTitle("Radar tools").navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The box around a set of points, for fitting the camera.
struct Bounds {
    var south, west, north, east: Double
    init?(_ pts: [CLLocationCoordinate2D]) {
        guard let f = pts.first else { return nil }
        south = f.latitude; north = f.latitude; west = f.longitude; east = f.longitude
        for p in pts { south = min(south, p.latitude); north = max(north, p.latitude); west = min(west, p.longitude); east = max(east, p.longitude) }
    }
    var mln: MLNCoordinateBounds {
        MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: south, longitude: west), ne: CLLocationCoordinate2D(latitude: north, longitude: east))
    }
}

private extension Optional where Wrapped == String {
    func unwrap(or fallback: String) -> String { self ?? fallback }
}

/// Card for a tapped storm marker: when it reaches you, how far and which way, and what the radar sees in it.
struct StormCard: View {
    let c: Storms.Cell
    let me: CLLocationCoordinate2D?
    let following: Bool
    let follow: () -> Void
    let close: () -> Void
    var body: some View {
        let a = me.map { Storms.approach(c, $0.latitude, $0.longitude) }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(Color(UIColor(css: c.kind == "tvs" ? "#E040FB" : c.kind == "meso" ? "#E5484D" : c.kind == "hail" ? "#F2B33D" : "#C4CBD3"))).frame(width: 10, height: 10)
                Text("\(c.title) · \(c.radar) radar").font(.footnote.weight(.medium)).foregroundStyle(Wp.text)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").foregroundStyle(Wp.text2) }.accessibilityLabel("Close")
            }
            if let a {
                Text(Storms.approachLine(a)).font(.title3.weight(.semibold)).foregroundStyle(Wp.text)
                Text((a.etaMin.map { "\($0) min · " } ?? "") + "\(Storms.miles(a.miles)) \(a.from) of you" +
                     (c.toward.map { " · moving \(Geo.compass16($0)) at \(Int(c.mph.rounded())) mph" } ?? " · barely moving"))
                    .font(.footnote).foregroundStyle(Wp.text2)
            } else {
                Text(c.toward.map { "Moving \(Geo.compass16($0)) at \(Int(c.mph.rounded())) mph" } ?? "Barely moving").font(.footnote).foregroundStyle(Wp.text2)
            }
            HStack(spacing: 8) {
                stat(c.hail > 0 ? String(format: "%.2f\"", c.hail).replacingOccurrences(of: ".00", with: "") : "None", "Hail up to")
                stat(c.tvs ? "TVS" : c.meso > 0 ? "Rank \(c.meso)" : "None", "Rotation")
                stat(c.topKft > 0 ? "\(Int(c.topKft.rounded()))k ft" : "--", "Storm top")
            }
            HStack(spacing: 8) {
                Button(action: follow) {
                    Text(following ? "Following" : "Follow storm").font(.footnote.weight(.medium)).foregroundStyle(following ? Wp.ground : Wp.onAccentContainer)
                        .padding(.horizontal, 14).padding(.vertical, 9).background(following ? Wp.accent : Wp.accentContainer, in: Capsule())
                }.buttonStyle(.plain)
                ShareLink(item: shareText) { Text("Share").font(.footnote.weight(.medium)).foregroundStyle(Wp.accentText).padding(.horizontal, 14).padding(.vertical, 9) }
            }
            Text("From the NWS radar's storm tracking. Paths assume the storm keeps its current speed and direction.").font(.caption2).foregroundStyle(Wp.text3)
        }
        .padding(16).glass(20)
    }

    private var shareText: String {
        var t = "\(c.title) near \(String(format: "%.3f, %.3f", c.lat, c.lon))"
        if let d = c.toward { t += ", moving \(Geo.compass16(d)) at \(Int(c.mph.rounded())) mph" }
        if c.hail > 0 { t += ", hail up to \(c.hail)\"" }
        return t + ". From WeatherPower radar."
    }

    private func stat(_ v: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).font(.subheadline.weight(.medium)).foregroundStyle(Wp.text).lineLimit(1)
            Text(label).font(.caption2).foregroundStyle(Wp.text2)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8).background(Wp.surface2, in: RoundedRectangle(cornerRadius: 12))
    }
}
