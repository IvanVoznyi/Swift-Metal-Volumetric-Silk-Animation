import SwiftUI
import MetalKit

#if os(macOS)
typealias ViewRepresentable = NSViewRepresentable
#else
typealias ViewRepresentable = UIViewRepresentable
#endif

struct WaveEnergyView: ViewRepresentable {
    var backgroundColor: Color = .black
    var frequencyRange: ClosedRange<Float> = 1.0...1.8
    var amplitudeRange: ClosedRange<Float> = 0.36...0.55
    var pinchRange: ClosedRange<Float> = 3.5...4.0
    var energyRange: ClosedRange<Float> = -0.9...0.9
    var radius: Float = 2.0
    
    func makeCoordinator() -> Coordinator { Coordinator() }
    
#if os(macOS)
    func makeNSView(context: Context) -> MTKView {
        setupMetalView(context: context)
    }
    func updateNSView(_ nsView: MTKView, context: Context) { updateRenderer(view: nsView, context: context)
    }
#else
    func makeUIView(context: Context) -> MTKView {
        setupMetalView(context: context)
    }
    func updateUIView(_ uiView: MTKView, context: Context) { updateRenderer(view: uiView, context: context)
    }
#endif
    
    private func setupMetalView(context: Context) -> MTKView {
        let mtkView = MTKView()
        guard let device = MTLCreateSystemDefaultDevice() else { return mtkView }
        mtkView.device = device
        
#if os(macOS)
        mtkView.layer?.isOpaque = false
#else
        mtkView.isOpaque = false
        mtkView.backgroundColor = .clear
#endif
        
        if let renderer = LineRenderer(metalView: mtkView) {
            context.coordinator.renderer = renderer
        }
        return mtkView
    }
    
    private func updateRenderer(view: MTKView, context: Context) {
        let bg = backgroundColor.rgba ?? (1.0, 1.0, 1.0, 1.0)
        view.clearColor = MTLClearColor(red: bg.red, green: bg.green, blue: bg.blue, alpha: bg.alpha)
        
        if let renderer = context.coordinator.renderer {
            renderer.frequency.bounds = frequencyRange
            renderer.amplitude.bounds = amplitudeRange
            renderer.pinch.bounds = pinchRange
            renderer.energy.bounds = energyRange
            renderer.radius = radius
        }
    }
    
    class Coordinator { var renderer: LineRenderer? }
}

extension Color {
    var rgba: (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat)? {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
#if os(macOS)
        guard let sRGBColor = NSColor(self).usingColorSpace(.sRGB) else {
            return nil
        }
        sRGBColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
#else
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return nil
        }
#endif
        return (red, green, blue, alpha)
    }
}

#Preview {
    ContentView()
}
