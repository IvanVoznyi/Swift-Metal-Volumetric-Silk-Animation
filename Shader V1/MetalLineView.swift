import SwiftUI
import MetalKit

#if os(macOS)
typealias ViewRepresentable = NSViewRepresentable
#else
typealias ViewRepresentable = UIViewRepresentable
#endif

struct MetalWaveView: ViewRepresentable {
    var frequency: Float = 1.0
    var amplitude: Float = 0.36
    var pinch: Float = 5.0
    var radius: Float = 2.0
    
    func makeCoordinator() -> Coordinator { Coordinator() }
    
    #if os(macOS)
    func makeNSView(context: Context) -> MTKView { setupMetalView(context: context) }
    func updateNSView(_ nsView: MTKView, context: Context) { updateRenderer(context: context) }
    #else
    func makeUIView(context: Context) -> MTKView { setupMetalView(context: context) }
    func updateUIView(_ uiView: MTKView, context: Context) { updateRenderer(context: context) }
    #endif
    
    private func setupMetalView(context: Context) -> MTKView {
        let mtkView = MTKView()
        guard let device = MTLCreateSystemDefaultDevice() else { return mtkView }
        mtkView.device = device
        mtkView.clearColor = MTLClearColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1.0)
        
        if let renderer = LineRenderer(metalView: mtkView) {
            context.coordinator.renderer = renderer
        }
        return mtkView
    }
    
    private func updateRenderer(context: Context) {
        if let renderer = context.coordinator.renderer {
            renderer.frequency = frequency
            renderer.amplitude = amplitude
            renderer.pinch = pinch
            renderer.radius = radius
        }
    }
    
    class Coordinator { var renderer: LineRenderer? }
}
