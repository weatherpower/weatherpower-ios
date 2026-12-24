import SwiftUI
import MapLibre

/// Every map in the app is MapLibre on the WeatherPower basemap (weatherpower.app/maps/weatherpower/style.json),
/// the same style the website and the Android app use. Apple Maps is not used anywhere.
enum WPMapStyle {
    static let url = URL(string: "https://weatherpower.app/maps/weatherpower/style.json")!
    private static var cached: URL?

    /// The website style sizes town names for a big screen, which crowds a phone map, so every label size
    /// (including the zoom-based ones) is scaled to 60%, the same as Android. Falls back to the plain style.
    static func phone() async -> URL {
        if let c = cached { return c }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              var j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var layers = j["layers"] as? [[String: Any]] else { return url }
        for i in layers.indices {
            var layout = layers[i]["layout"] as? [String: Any] ?? [:]
            if let size = layout["text-size"] { layout["text-size"] = scale(size) }
            // City names sit on the coordinate, so the location pin was covering them ("Chi go"). Drop the label below the pin.
            if let id = layers[i]["id"] as? String, id.hasPrefix("settlement") {
                layout["text-anchor"] = "top"
                layout["text-offset"] = [0.0, 0.9]
            }
            if !layout.isEmpty { layers[i]["layout"] = layout }
        }
        j["layers"] = layers
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("wp-style.json")
        guard let out = try? JSONSerialization.data(withJSONObject: j), (try? out.write(to: file)) != nil else { return url }
        cached = file
        return file
    }

    private static func scale(_ v: Any) -> Any {
        if let n = v as? NSNumber { return n.doubleValue * 0.6 }
        if var o = v as? [String: Any], var stops = o["stops"] as? [[Any]] {
            for k in stops.indices where stops[k].count > 1 { stops[k][1] = scale(stops[k][1]) }
            o["stops"] = stops; return o
        }
        guard var a = v as? [Any], let op = a.first as? String else { return v }
        var outs: [Int] = []
        switch op {
        case "interpolate", "interpolate-hcl", "interpolate-lab": outs = Array(stride(from: 4, to: a.count, by: 2))
        case "step": outs = [2] + Array(stride(from: 4, to: a.count, by: 2))
        case "match": outs = Array(stride(from: 3, to: a.count - 1, by: 2)) + [a.count - 1]
        case "case": outs = Array(stride(from: 2, to: a.count, by: 2)) + [a.count - 1]
        default: return v
        }
        for i in outs where a.indices.contains(i) { a[i] = scale(a[i]) }
        return a
    }

    /// The first label layer, so radar and warnings draw under town names.
    static func firstLabel(_ s: MLNStyle) -> MLNStyleLayer? { s.layers.first { $0 is MLNSymbolStyleLayer } }

    static func addBelowLabels(_ layer: MLNStyleLayer, _ s: MLNStyle) {
        if let l = firstLabel(s) { s.insertLayer(layer, below: l) } else { s.addLayer(layer) }
    }
}

extension UIColor {
    /// "#RRGGBB" for map feature colors.
    var hex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(max(0, min(1, r)) * 255), Int(max(0, min(1, g)) * 255), Int(max(0, min(1, b)) * 255))
    }
}

extension NSExpression {
    /// A color read from a feature's "color" property.
    static var featureColor: NSExpression { NSExpression(mglJSONObject: ["to-color", ["get", "color"]]) }
    static func number(_ key: String, _ fallback: Double) -> NSExpression { NSExpression(mglJSONObject: ["coalesce", ["get", key], fallback]) }
}

/// Zoom level that shows about `meters` across a map `width` points wide at this latitude.
func zoomFor(meters: Double, lat: Double, width: Double = 390) -> Double {
    let mpp = meters / max(width, 100)
    return max(1, min(18, log2(156_543.034 * cos(lat * .pi / 180) / mpp)))
}

/// The small, still map on the Today radar card. It follows the selected place.
struct MiniMap: UIViewRepresentable {
    let lat: Double
    let lon: Double

    func makeCoordinator() -> Coord { Coord() }
    func makeUIView(context: Context) -> MLNMapView {
        let m = MLNMapView(frame: .zero)
        m.isUserInteractionEnabled = false
        m.attributionButton.isHidden = true
        m.logoView.isHidden = true
        m.compassView.isHidden = true
        m.delegate = context.coordinator
        m.setCenter(CLLocationCoordinate2D(latitude: lat, longitude: lon), zoomLevel: 5.6, animated: false)
        Task { m.styleURL = await WPMapStyle.phone() }
        return m
    }
    func updateUIView(_ m: MLNMapView, context: Context) {
        let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        context.coordinator.at = c
        if abs(m.centerCoordinate.latitude - lat) + abs(m.centerCoordinate.longitude - lon) > 0.01 { m.setCenter(c, zoomLevel: 5.6, animated: false) }
        context.coordinator.drawDot(m)
    }

    final class Coord: NSObject, MLNMapViewDelegate {
        var at: CLLocationCoordinate2D?
        func mapView(_ m: MLNMapView, didFinishLoading style: MLNStyle) { drawDot(m) }
        func drawDot(_ m: MLNMapView) {
            guard let s = m.style, let c = at else { return }
            let point = MLNPointFeature(); point.coordinate = c
            if let src = s.source(withIdentifier: "wp-me") as? MLNShapeSource { src.shape = point; return }
            let src = MLNShapeSource(identifier: "wp-me", shape: point, options: nil)
            s.addSource(src)
            let halo = MLNCircleStyleLayer(identifier: "wp-me-halo", source: src)
            halo.circleRadius = NSExpression(forConstantValue: 9); halo.circleColor = NSExpression(forConstantValue: UIColor.white)
            let dot = MLNCircleStyleLayer(identifier: "wp-me-dot", source: src)
            dot.circleRadius = NSExpression(forConstantValue: 7); dot.circleColor = NSExpression(forConstantValue: UIColor(Wp.accent))
            s.addLayer(halo); s.addLayer(dot)
        }
    }
}
