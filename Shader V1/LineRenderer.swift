import MetalKit
import simd

struct Uniforms {
    var mvpMatrix: simd_float4x4
    var columns: UInt32
    var segments: UInt32
    var time: Float
    
    var baseFrequency: Float
    var waveAmplitude: Float
    var pinchSharpness: Float
    var energyBalance: Float
    
    var sCurveSpeed: Float
    var rippleSpeed: Float
    
    var radius: Float
}

class LineRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    var pipelineState: MTLRenderPipelineState?
    
    // --- CURRENT VALUES ---
    var frequency: Float = 1.0
    var amplitude: Float = 0.36
    var pinch: Float = 3.5
    var energyBalance: Float = 0.0
    var radius: Float = 2.0
    
    // --- TARGET VALUES ---
    var targetFrequency: Float = 1.0
    var targetAmplitude: Float = 0.5
    var targetPinch: Float = 3.5
    var targetEnergyBalance: Float = 0.0
    
    // --- TIMING (The CACurrentMediaTime fix) ---
    var accumulatedTime: Float = 0
    private var lastFrameTime: Double = 0
    var lastChangeTime: Double = 0
    let changeInterval: Double = 2.0
    
    init?(metalView: MTKView) {
        guard let device = metalView.device,
              let commandQueue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commandQueue = commandQueue
        super.init()
        setupPipeline(pixelFormat: metalView.colorPixelFormat)
        metalView.delegate = self
    }
    
    func setupPipeline(pixelFormat: MTLPixelFormat) {
        guard let library = device.makeDefaultLibrary(),
              let vertexFunc = library.makeFunction(name: "vertex_polar_bottom_wave"),
              let fragmentFunc = library.makeFunction(name: "fragment_polar_bottom_wave") else { return }
        
        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunc
        pipelineDescriptor.fragmentFunction = fragmentFunc
        pipelineDescriptor.colorAttachments[0].pixelFormat = pixelFormat
        pipelineDescriptor.colorAttachments[0].isBlendingEnabled = true
        pipelineDescriptor.colorAttachments[0].rgbBlendOperation = .add
        pipelineDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        pipelineDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        
        pipelineState = try? device.makeRenderPipelineState(descriptor: pipelineDescriptor)
    }
    
    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let pipelineState = pipelineState,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        
        // Safe Delta Time Calculation
        let currentTime = CACurrentMediaTime()
        if lastFrameTime == 0 { lastFrameTime = currentTime }
        let deltaTime = Float(currentTime - lastFrameTime)
        lastFrameTime = currentTime
        
        accumulatedTime += deltaTime
        
        // Randomizer Engine
        if currentTime - lastChangeTime > changeInterval {
            targetFrequency = Float.random(in: 0.8...1.5)
            targetAmplitude = Float.random(in: 0.3...0.6)
            targetPinch = Float.random(in: 3.0...4.5)
            targetEnergyBalance = Float.random(in: -1.0...1.0)
            
            lastChangeTime = currentTime
        }
        
        // Smoothly glide toward the targets
        let smoothFactor: Float = 0.010
        frequency += (targetFrequency - frequency) * smoothFactor
        amplitude += (targetAmplitude - amplitude) * smoothFactor
        pinch += (targetPinch - pinch) * smoothFactor
        energyBalance += (targetEnergyBalance - energyBalance) * smoothFactor
        
        let aspect = Float(view.drawableSize.width / view.drawableSize.height)
        let projectionMatrix = simd_float4x4.perspective(fov: Float.pi / 3, aspect: aspect, near: 0.1, far: 100.0)
        
        // CHANGE 5: Moved the camera back from -8.0 to -14.0
        // This prevents the screen edge from cutting off the wave if it gets too large!
        let viewMatrix = simd_float4x4.translation(x: 0, y: 0, z: -8.0)
        
        var uniforms = Uniforms(
            mvpMatrix: projectionMatrix * viewMatrix,
            columns: 800,
            segments: 1000,
            time: accumulatedTime, // Pass the safe accumulated time
            baseFrequency: self.frequency,
            waveAmplitude: self.amplitude,
            pinchSharpness: self.pinch,
            energyBalance: self.energyBalance,
            sCurveSpeed: 1.7,
            rippleSpeed: 1.9,
            radius: self.radius
        )
        
        renderEncoder.setRenderPipelineState(pipelineState)
        renderEncoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        renderEncoder.drawPrimitives(type: .lineStrip, vertexStart: 0, vertexCount: Int(uniforms.segments), instanceCount: Int(uniforms.columns))
        
        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
    
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
}


extension simd_float4x4 {
    static func perspective(fov: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fov * 0.5)
        let x = y / aspect
        let z = far / (near - far)
        let w = (z * near)
        return simd_float4x4(
            SIMD4<Float>(x, 0, 0, 0),
            SIMD4<Float>(0, y, 0, 0),
            SIMD4<Float>(0, 0, z, -1),
            SIMD4<Float>(0, 0, w, 0)
        )
    }
    
    static func translation(x: Float, y: Float, z: Float) -> simd_float4x4 {
        return simd_float4x4(
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(x, y, z, 1)
        )
    }
}
