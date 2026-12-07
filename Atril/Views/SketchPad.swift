import ImageIO
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

/// Bloc de dibujo de una escena: el croquis del sitio que los jugadores van explorando, para el
/// máster o para enseñárselo. En el iPad, con el Apple Pencil o el dedo y las herramientas de
/// PencilKit (regla incluida); en el Mac, con el ratón.
struct SketchPad: View {
    @Bindable var adventure: Adventure
    let sceneID: String
    let sceneTitle: String
    @Environment(\.dismiss) private var dismiss
    @State private var drawing = PKDrawing()
    @State private var loaded = false
    @State private var presented: Handout?
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            canvas
                .background(Color.white)
                .overlay(alignment: .center) {
                    if drawing.strokes.isEmpty {
                        Text("Dibuja aquí el croquis de «\(sceneTitle)»: salas, caminos, dónde está cada cosa.")
                            .font(.callout)
                            .foregroundStyle(Color.black.opacity(0.35))
                            .multilineTextAlignment(.center)
                            .padding(40)
                            .allowsHitTesting(false)
                    }
                }
                .navigationTitle("Croquis · \(sceneTitle)")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { toolbar }
        }
        #if os(macOS)
        .frame(minWidth: 900, minHeight: 640)
        #endif
        .onAppear(perform: load)
        .onChange(of: drawing) { save() }
        .confirmationDialog("¿Borrar el croquis?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Borrar el croquis", role: .destructive) { drawing = PKDrawing() }
        }
        .handoutPresenter($presented)
    }

    @ViewBuilder
    private var canvas: some View {
        #if os(iOS)
        PencilCanvas(drawing: $drawing)
        #else
        MouseCanvas(drawing: $drawing)
        #endif
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Listo") { dismiss() }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Deshacer trazo", systemImage: "arrow.uturn.backward") {
                if !drawing.strokes.isEmpty { drawing.strokes.removeLast() }
            }
            .disabled(drawing.strokes.isEmpty)
            Button("Borrar", systemImage: "trash") { confirmClear = true }
                .disabled(drawing.strokes.isEmpty)
            Button("Enseñar a los jugadores", systemImage: "rectangle.on.rectangle.angled") {
                if let image = SketchArt.png(drawing) {
                    presented = Handout(title: sceneTitle, body: "", style: .sketch, imageData: image)
                }
            }
            .disabled(drawing.strokes.isEmpty)
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let data = adventure.sketch(for: sceneID), let stored = try? PKDrawing(data: data) { drawing = stored }
    }

    private func save() {
        guard loaded else { return }
        adventure.setSketch(drawing.strokes.isEmpty ? nil : drawing.dataRepresentation(), for: sceneID, sceneTitle: sceneTitle)
    }
}

#if os(iOS)
/// Lienzo de PencilKit con su paleta: lápiz, rotulador, goma, lazo y regla.
private struct PencilCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing

    func makeCoordinator() -> Coordinator { Coordinator(drawing: $drawing) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawing = drawing
        // Con el dedo también: no todo el mundo tiene un Apple Pencil a mano en mesa.
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .white
        canvas.isOpaque = true
        // Papel blanco y tinta oscura también en modo oscuro.
        canvas.overrideUserInterfaceStyle = .light
        canvas.tool = PKInkingTool(.pen, color: .black, width: 4)
        canvas.delegate = context.coordinator
        let picker = context.coordinator.toolPicker
        picker.overrideUserInterfaceStyle = .light
        picker.setVisible(true, forFirstResponder: canvas)
        picker.addObserver(canvas)
        DispatchQueue.main.async { canvas.becomeFirstResponder() }
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        if canvas.drawing != drawing { canvas.drawing = drawing }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let toolPicker = PKToolPicker()
        private let drawing: Binding<PKDrawing>

        init(drawing: Binding<PKDrawing>) {
            self.drawing = drawing
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            if drawing.wrappedValue != canvasView.drawing { drawing.wrappedValue = canvasView.drawing }
        }
    }
}
#else
/// En el Mac no hay lienzo de PencilKit: se dibuja con el ratón y los trazos se guardan igual,
/// así que el croquis se abre en el iPad y al revés.
private struct MouseCanvas: View {
    @Binding var drawing: PKDrawing
    @State private var points: [CGPoint] = []
    @State private var rendered: CGImage?
    @State private var color: InkColor = .black

    enum InkColor: String, CaseIterable, Identifiable {
        case black = "Negro", red = "Rojo", blue = "Azul"
        var id: String { rawValue }
        var color: Color {
            switch self {
            case .black: .black
            case .red: Color(red: 0.75, green: 0.12, blue: 0.10)
            case .blue: Color(red: 0.12, green: 0.30, blue: 0.70)
            }
        }
    }

    var body: some View {
        Canvas { context, size in
            if let rendered {
                context.draw(Image(decorative: rendered, scale: 2), in: CGRect(origin: .zero, size: CGSize(width: CGFloat(rendered.width) / 2, height: CGFloat(rendered.height) / 2)))
            }
            var path = Path()
            path.addLines(points)
            context.stroke(path, with: .color(color.color), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { points.append($0.location) }
                .onEnded { _ in commit() }
        )
        .overlay(alignment: .bottomLeading) {
            Picker("Tinta", selection: $color) {
                ForEach(InkColor.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .padding(16)
        }
        .onAppear(perform: render)
        .onChange(of: drawing) { render() }
    }

    private func commit() {
        defer { points = [] }
        guard points.count > 1 else { return }
        drawing.strokes.append(SketchArt.stroke(points, color: color.color))
    }

    /// El dibujo guardado se pinta una vez por cambio, no en cada movimiento del ratón.
    private func render() {
        guard !drawing.strokes.isEmpty else {
            rendered = nil
            return
        }
        let area = CGRect(x: 0, y: 0, width: max(drawing.bounds.maxX, 1), height: max(drawing.bounds.maxY, 1))
        rendered = SketchArt.cgImage(drawing, area: area, scale: 2, background: nil)
    }
}
#endif

/// Utilidades para pasar croquis a imágenes y crear trazos.
enum SketchArt {
    /// Un trazo de tinta con los puntos dados (en el Mac, o para el croquis de ejemplo).
    static func stroke(_ points: [CGPoint], color: Color, width: CGFloat = 3) -> PKStroke {
        let controlPoints = points.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: TimeInterval(index) * 0.01, size: CGSize(width: width, height: width),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        #if os(iOS)
        let ink = PKInk(.pen, color: UIColor(color))
        #else
        let ink = PKInk(.pen, color: NSColor(color))
        #endif
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: controlPoints, creationDate: Date()))
    }

    /// El croquis como PNG sobre papel blanco, recortado a lo dibujado con un margen.
    static func png(_ drawing: PKDrawing) -> Data? {
        guard !drawing.strokes.isEmpty else { return nil }
        guard let image = cgImage(drawing, area: drawing.bounds.insetBy(dx: -40, dy: -40), scale: 2, background: CGColor(gray: 1, alpha: 1)) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static let thumbnails = BoundedCache<Data, CGImage>(limit: 24)

    /// Miniatura del croquis guardado, pintada una sola vez.
    static func thumbnail(_ data: Data) -> CGImage? {
        if let hit = thumbnails[data] { return hit }
        guard let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty,
              let image = cgImage(drawing, area: drawing.bounds.insetBy(dx: -20, dy: -20), scale: 1, background: CGColor(gray: 1, alpha: 1)) else { return nil }
        thumbnails.insert(image, for: data)
        return image
    }

    /// Pinta el dibujo siempre como en modo claro (tinta oscura): en modo oscuro PencilKit la aclara.
    static func cgImage(_ drawing: PKDrawing, area: CGRect, scale: CGFloat, background: CGColor?) -> CGImage? {
        guard area.width > 0, area.height > 0 else { return nil }
        var ink: CGImage?
        #if os(iOS)
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            ink = drawing.image(from: area, scale: scale).cgImage
        }
        #else
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            let image = drawing.image(from: area, scale: scale)
            ink = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        #endif
        guard let ink else { return nil }
        let width = Int((area.width * scale).rounded()), height = Int((area.height * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if let background {
            context.setFillColor(background)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        context.draw(ink, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Puntos seguidos a lo largo de una línea quebrada, repitiendo las esquinas: PencilKit suaviza
    /// el trazo entre puntos de control y, con solo las esquinas, un rectángulo sale redondeado.
    static func polyline(_ corners: [CGPoint], step: CGFloat = 4) -> [CGPoint] {
        guard var previous = corners.first else { return [] }
        var points = [previous, previous]
        for corner in corners.dropFirst() {
            let length = hypot(corner.x - previous.x, corner.y - previous.y)
            let count = max(Int(length / step), 1)
            for index in 1...count {
                let t = CGFloat(index) / CGFloat(count)
                points.append(CGPoint(x: previous.x + (corner.x - previous.x) * t, y: previous.y + (corner.y - previous.y) * t))
            }
            points.append(corner)
            previous = corner
        }
        return points
    }

    #if DEBUG
    /// Croquis de ejemplo para las capturas: dos salas, un pasillo y una cruz donde está la piedra.
    static func example() -> PKDrawing {
        let ink = Color.black, red = Color(red: 0.75, green: 0.12, blue: 0.10)
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> [CGPoint] {
            polyline([CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + h), CGPoint(x: x, y: y + h), CGPoint(x: x, y: y)])
        }
        return PKDrawing(strokes: [
            stroke(rect(120, 140, 260, 180), color: ink, width: 4),
            stroke(rect(560, 220, 220, 260), color: ink, width: 4),
            stroke(polyline([CGPoint(x: 380, y: 210), CGPoint(x: 560, y: 280)]), color: ink),
            stroke(polyline([CGPoint(x: 380, y: 250), CGPoint(x: 560, y: 320)]), color: ink),
            stroke(polyline([CGPoint(x: 640, y: 320), CGPoint(x: 700, y: 380)]), color: red, width: 6),
            stroke(polyline([CGPoint(x: 700, y: 320), CGPoint(x: 640, y: 380)]), color: red, width: 6),
        ])
    }
    #endif
}
