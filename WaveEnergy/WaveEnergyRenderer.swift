import SwiftUI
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

struct SpringAnimation {
    var bounds: ClosedRange<Float>
    
    private(set) var target: Float
    private(set) var current: Float
    
    private(set) var velocity: Float = 0.0
    
    var updateInterval: Double?
    private var lastChangeTime: Double = 0
    
    init(bounds: ClosedRange<Float>, initialValue: Float, updateInterval: Double? = nil) {
        self.bounds = bounds
        self.target = initialValue
        self.current = initialValue
        self.updateInterval = updateInterval
    }
    
    mutating func randomize() { target = Float.random(in: bounds) }
    mutating func setTarget(_ exactValue: Float) { target = exactValue }
    
    mutating func update(currentTime: Double, deltaTime: Float, tension: Float, friction: Float) {
        
        if let interval = updateInterval, currentTime - lastChangeTime > interval {
            randomize()
            lastChangeTime = currentTime
        }
        
        // --- THE REAL PHYSICS ENGINE (Hooke's Law) ---
        //
        // Example Scenario (Frame 1):
        // We are at 0.5, trying to get to 1.0. We are currently standing still.
        // tension = 40.0, friction = 12.6, deltaTime = 0.016 (1/60th of a second)
        //
        // Measure exactly how much empty space is between us and our destination.
        // THE MATH: 1.0 (target) - 0.5 (current) = 0.5 gap
        let distanceToTarget = target - current
        
        // The pull: Multiply distance by tension.
        // THE MATH: 0.5 (gap) * 40.0 (tension) = 20.0 units of pulling force
        let springForce = distanceToTarget * tension
        
        // The brakes: Multiply our speed by friction to simulate thick liquid.
        // THE MATH: 0.0 (speed) * 12.6 (friction) = 0.0 (No brakes yet, we aren't moving!)
        let dampingForce = velocity * friction
        
        // The tug-of-war: (Spring Pulling Forward) minus (Liquid Pushing Backward).
        // THE MATH: 20.0 (pull) - 0.0 (brakes) = 20.0 acceleration
        let acceleration = springForce - dampingForce
        
        // Apply this frame's tiny slice of acceleration to our current speed.
        // THE MATH: 0.0 (old speed) + (20.0 * 0.016) = 0.32 new speed!
        velocity += acceleration * deltaTime
        
        // Finally, move our actual position forward based on our newly updated speed.
        // THE MATH: 0.5 (old pos) + (0.32 * 0.016) = 0.505 new position!
        current += velocity * deltaTime
    }
}

class LineRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    var pipelineState: MTLRenderPipelineState?
    
    var frequency = SpringAnimation(bounds: 1.0...1.8, initialValue: 1.0, updateInterval: 0.8)
    var amplitude = SpringAnimation(bounds: 0.36...0.55, initialValue: 0.36, updateInterval: 1.2)
    var pinch     = SpringAnimation(bounds: 3.5...4.0, initialValue: 3.5, updateInterval: 1.5)
    var energy    = SpringAnimation(bounds: -0.9...0.9, initialValue: 0.0, updateInterval: 2.0)
    var radius: Float = 2.0
    
    var accumulatedTime: Float = 0
    private var lastFrameTime: Double = 0
    
    private var cameraMatrix: simd_float4x4 = matrix_identity_float4x4
    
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
              let vertexFunc = library.makeFunction(name: "vertexWaveEnergy"),
              let fragmentFunc = library.makeFunction(name: "fragmentWaveEnergy") else { return }
        
        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunc
        pipelineDescriptor.fragmentFunction = fragmentFunc
        pipelineDescriptor.colorAttachments[0].pixelFormat = pixelFormat
        pipelineDescriptor.colorAttachments[0].isBlendingEnabled = true
        
        // 1. RGB Blending
        pipelineDescriptor.colorAttachments[0].rgbBlendOperation = .add
        pipelineDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        pipelineDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        
        // 2. ALPHA Blending
        pipelineDescriptor.colorAttachments[0].alphaBlendOperation = .add
        pipelineDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        pipelineDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        
        pipelineState = try? device.makeRenderPipelineState(descriptor: pipelineDescriptor)
    }
    
    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let pipelineState = pipelineState,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        
        let currentTime = CACurrentMediaTime()
        if lastFrameTime == 0 { lastFrameTime = currentTime }
        let deltaTime = Float(currentTime - lastFrameTime)
        lastFrameTime = currentTime
        
        accumulatedTime += deltaTime
        
        // --- CRITICALLY DAMPED SPRING SETTINGS ---
        
        // Frequency: Snappy & Smooth
        frequency.update(currentTime: currentTime, deltaTime: deltaTime, tension: 80.0, friction: 17.8)
        
        // Amplitude: A tiny bit bouncy! (Friction is lower than 2*sqrt(40))
        amplitude.update(currentTime: currentTime, deltaTime: deltaTime, tension: 40.0, friction: 8.0)
        
        // Pinch: Slow and fluid
        pinch.update(currentTime: currentTime, deltaTime: deltaTime, tension: 10.0, friction: 6.3)
        
        // Energy: Very slow drift
        energy.update(currentTime: currentTime, deltaTime: deltaTime, tension: 3.0, friction: 3.4)
        
        var uniforms = Uniforms(
            mvpMatrix: self.cameraMatrix,
            columns: 800,
            segments: 1000,
            time: accumulatedTime,
            baseFrequency: frequency.current,
            waveAmplitude: amplitude.current,
            pinchSharpness: pinch.current,
            energyBalance: energy.current,
            sCurveSpeed: 1.7,
            rippleSpeed: 1.9,
            radius: self.radius
        )
        
        renderEncoder.setRenderPipelineState(pipelineState)
        renderEncoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Int(uniforms.segments * 2), instanceCount: Int(uniforms.columns))

        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
    
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard size.height > 0 else { return }
        let aspect = Float(size.width / size.height)
        
        let projectionMatrix = simd_float4x4.perspective(fov: Float.pi / 3, aspect: aspect, near: 0.1, far: 100.0)
        
        let viewMatrix = simd_float4x4.translation(x: 0, y: 0, z: -8.0)
        
        self.cameraMatrix = projectionMatrix * viewMatrix
    }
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

#Preview {
    ContentView()
}
