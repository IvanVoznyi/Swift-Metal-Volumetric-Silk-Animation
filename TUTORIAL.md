# Building a Volumetric Silk Wave Animation with SwiftUI + Metal

*A complete, line-by-line tutorial for junior iOS/macOS developers.*

By the end of this tutorial you will have built — and, more importantly, **understood** — a GPU-driven animation of 800 translucent silk-like threads arranged in a ring, rippling with organic wave energy, glowing electric cyan at the front edge, and tied together at a fixed "knot" in the bottom-left corner.

You will write exactly **five files**:

| File | Role | Runs on |
|---|---|---|
| `WaveEnergyApp.swift` | App entry point | CPU |
| `ContentView.swift` | SwiftUI layout that hosts the animation | CPU |
| `WaveEnergyView.swift` | Bridge between SwiftUI and Metal | CPU |
| `WaveEnergyRenderer.swift` | The render loop + spring physics engine | CPU |
| `Shader.metal` | The actual animation math (vertex + fragment shaders) | **GPU** |

---

## How to Read This Tutorial

Every code block you're meant to type is introduced by a **location banner** like this:

> 📍 **File** `Shader.metal` · **Where** inside `vertexWaveEnergy`, right after `float currentTime = uniforms.time;` · **Annotated source** L236–318

- **Where** — the anchor: the existing line you place the new code directly after. Anchors are given as code, not line numbers, because line numbers shift while you're still building the file.
- **Annotated source** — real line numbers into the *finished project files in this repository*, which carry exhaustive inline comments. The tutorial and the annotated `Shader.metal` share the same section names (`── 1. HERO LINE SELECTION ──` etc.), so you can jump between the two at any time. Use the tutorial to understand, the annotated source to go deeper.
- Code blocks in the build steps carry an **Xcode-style line-number gutter**, exactly like the editor:

  ```
   138 │ uint realSegmentID = vertexID / 2;
   139 │ uint edgeSide = vertexID % 2;
  ```

  The number is the line's **real position in the finished project file**. Two things to know:
  - **Gaps in the numbering** (e.g. `139` jumping to `168`) mean the annotated source file has commentary between those lines — the code itself is consecutive.
  - **Empty gutters** (`     │`) mark tutorial-only comments, blank lines, or wrapped long lines that don't map to a numbered line of their own.

  Because of the gutter, **don't copy code from the step blocks** — the clean, copy-paste-ready listings of every file live in Part 6.
- When a step **replaces** existing code instead of adding new code, it is shown as a `diff` block: lines starting with `-` get deleted, lines starting with `+` get added (most Markdown viewers shade these red/green). Don't copy the `+`/`-` signs — the clean version is always in Part 6.
- Blocks marked **✅ Checkpoint** tell you what the project should do at that moment — including when it *intentionally doesn't compile yet*.

---

## Table of Contents

- [How to Read This Tutorial](#how-to-read-this-tutorial)
- [Part 0 — The Mental Model](#part-0--the-mental-model)
- [Part 1 — Project Setup](#part-1--project-setup)
- [Part 2 — The App Skeleton](#part-2--the-app-skeleton)
- [Part 3 — The SwiftUI ↔ Metal Bridge](#part-3--the-swiftui--metal-bridge)
- [Part 4 — The CPU Engine: Renderer & Spring Physics](#part-4--the-cpu-engine-renderer--spring-physics)
- [Part 5 — The GPU Deep Dive: Shader.metal](#part-5--the-gpu-deep-dive-shadermetal)
- [Part 6 — The Complete Project](#part-6--the-complete-project)
- [Part 7 — Experiments & Troubleshooting](#part-7--experiments--troubleshooting)

---

# Part 0 — The Mental Model

Before writing a single line, you need the big picture. Almost every "Metal is hard" moment comes from not knowing *which processor* runs *which code* and *when*.

## 0.1 The division of labor

```
┌─────────────────────────── CPU (Swift) ───────────────────────────┐
│                                                                   │
│  ContentView ──▶ WaveEnergyView ──▶ MTKView ──▶ LineRenderer      │
│  (SwiftUI)      (the bridge)       (the canvas)  (60–120×/sec):   │
│                                                  • measures time  │
│                                                  • runs springs   │
│                                                  • fills Uniforms │
│                                                  • says "draw!"   │
└───────────────────────────────┬───────────────────────────────────┘
                                │  Uniforms struct (one tiny copy per frame)
                                ▼
┌─────────────────────────── GPU (Metal) ───────────────────────────┐
│                                                                   │
│  vertexWaveEnergy   runs 1,600,000× per frame (once per vertex)   │
│       │             computes position + color of every point      │
│       ▼                                                           │
│  Rasterizer         turns triangles into pixels (automatic)       │
│       │                                                           │
│       ▼                                                           │
│  fragmentWaveEnergy runs once per pixel — soft edge fade          │
└───────────────────────────────────────────────────────────────────┘
```

The key insight of this whole project: **we send the GPU no geometry at all.** No vertex buffer, no model file, no mesh. The CPU only sends a small `Uniforms` struct (a matrix and a handful of floats) and the instruction *"draw 2,000 vertices, 800 times."* The GPU then *computes* where every vertex should be, from nothing but its own vertex number. This is called **procedural geometry**, and it is why the animation is nearly free on the CPU side.

## 0.2 The shape we are building

Imagine one circle drawn as a thin ribbon. Now stack **800 copies** of that circle (we call them *columns* or *instances*), each at a slightly different radius, each slightly more transparent toward the back, each with slightly shifted wave phase. Together they read as one **volumetric, silky 3D tube** even though every single vertex lives at `z = 0`. The depth is an illusion built from:

1. **Radius separation** — each layer sits at a slightly different distance from center.
2. **Alpha gradient** — back layers are ghostly, front layers are vivid.
3. **Color gradient** — deep blue at the back → electric cyan at the front.
4. **Phase twist** — each layer's wave is rotated slightly, so crests spiral.

Each circle is drawn as a **triangle strip** of 1,000 segments × 2 vertices = 2,000 vertices, giving the line real physical thickness (modern Metal only draws 1-pixel-wide `.line` primitives, which look terrible).

**Total per frame: 2,000 vertices × 800 instances = 1.6 million vertex-shader runs.** A modern Apple GPU laughs at this.

## 0.3 Five concepts you must know

**Vertex shader** — a tiny function that runs once *per vertex*. Input: "you are vertex #737 of instance #412." Output: "then you belong at screen position (x, y) with color c." It cannot see other vertices; each run is independent (that's why GPUs are fast — they run thousands in parallel).

**Fragment shader** — runs once *per pixel* the triangles cover. It receives values the rasterizer smoothly interpolated between the three vertices of the triangle the pixel sits in.

**Uniforms** — a struct of values that is the *same for every vertex in a frame* (hence "uniform"). It's the only channel through which the CPU talks to the shader: time, amplitude, matrix, etc.

**Instanced rendering** — `drawPrimitives(... instanceCount: 800)` tells the GPU "run the same draw 800 times, and tell the shader which repetition it's in via `instance_id`." One draw call, 800 rings.

**Masks** — the workhorse pattern of this shader. A *mask* is just a float between 0.0 and 1.0 used as a multiplier. Want an effect only at the bottom of the circle? Compute a value that is 1.0 at the bottom and 0.0 elsewhere, then multiply your effect by it. No `if` statements needed — and GPUs strongly prefer multiplication over branching.

## 0.4 The polar coordinate trick

Everything in this shader is computed in **polar coordinates** (angle + radius), then converted to Cartesian (x, y) at the very last moment:

```
x = cos(angle) * radius
y = sin(angle) * radius
```

Why? Because a circle deformed by waves is trivial in polar space — *the wave just modulates the radius* — and would be a nightmare in Cartesian space. The whole vertex shader is really one question: **"for this angle, at this depth layer, at this time — what is the radius?"**

---

# Part 1 — Project Setup

1. Open Xcode → **File → New → Project** → choose **App** (Multiplatform or iOS/macOS — the code supports both).
2. Product name: `WaveEnergy`. Interface: **SwiftUI**. Language: **Swift**.
3. Delete nothing yet — we'll replace `ContentView.swift` content later.
4. Add a Metal file: **File → New → File → Metal File**, name it `Shader.metal`.
5. Create two empty Swift files: `WaveEnergyView.swift` and `WaveEnergyRenderer.swift`.

That's it. No frameworks to link manually — importing `MetalKit` in code is enough; Xcode links it automatically. Every `.metal` file in the target is compiled into a single **default library** we'll load at runtime by function name.

---

# Part 2 — The App Skeleton

## Step 2.1 — The entry point

Open `WaveEnergyApp.swift` and make it exactly this:

> 📍 **File** `WaveEnergyApp.swift` · **Where** the whole file · **Annotated source** L1–10

```swift
   1 │ import SwiftUI
   2 │
   3 │ @main
   4 │ struct Shader_V1App: App {
   5 │     var body: some Scene {
   6 │         WindowGroup {
   7 │             ContentView()
   8 │         }
   9 │     }
  10 │ }
```

Line by line:

- `import SwiftUI` — pulls in the SwiftUI framework.
- `@main` — tells Swift "this struct is where the program starts." Exactly one type in your app may have this attribute.
- `struct Shader_V1App: App` — conforming to the `App` protocol requires one property: `body`.
- `WindowGroup { ContentView() }` — declares "my app is one (or more) windows, each showing a `ContentView`."

Nothing Metal-related lives here. Keeping the entry point dumb is deliberate — it's a wiring diagram, not logic.

## Step 2.2 — A placeholder ContentView

So the project compiles while we build the rest, put this in `ContentView.swift` for now (we'll upgrade it in Step 5.16):

> 📍 **File** `ContentView.swift` · **Where** the whole file (temporary — replaced in Step 5.16, so it has no gutter numbers)

```swift
import SwiftUI

struct ContentView: View {
    var body: some View {
        Text("Metal coming soon…")
    }
}
```

> **✅ Checkpoint** — the project compiles and runs, showing "Metal coming soon…" in a window.

---

# Part 3 — The SwiftUI ↔ Metal Bridge

**Problem:** SwiftUI has no native Metal canvas. Metal renders into an `MTKView`, which is an old-school AppKit (`NSView`) / UIKit (`UIView`) class. SwiftUI's escape hatch for hosting such views is the `NSViewRepresentable` / `UIViewRepresentable` protocol.

Open `WaveEnergyView.swift`. We build it in six small steps.

## Step 3.1 — One typealias to rule both platforms

> 📍 **File** `WaveEnergyView.swift` · **Where** top of the file · **Annotated source** L1–8

```swift
   1 │ import SwiftUI
   2 │ import MetalKit
   3 │
   4 │ #if os(macOS)
   5 │ typealias ViewRepresentable = NSViewRepresentable
   6 │ #else
   7 │ typealias ViewRepresentable = UIViewRepresentable
   8 │ #endif
```

- `import MetalKit` — gives us `MTKView` and `MTLCreateSystemDefaultDevice`.
- `#if os(macOS)` is a **compile-time** switch: on Mac the compiler literally only sees the `NSViewRepresentable` line; on iOS only the other. This lets the rest of the file be written once against the name `ViewRepresentable`.

## Step 3.2 — Declare the view and its knobs

> 📍 **File** `WaveEnergyView.swift` · **Where** below the typealias · **Annotated source** L10–16

```swift
  10 │ struct WaveEnergyView: ViewRepresentable {
  11 │     var backgroundColor: Color = .black
  12 │     var frequencyRange: ClosedRange<Float> = 1.0...1.8
  13 │     var amplitudeRange: ClosedRange<Float> = 0.36...0.55
  14 │     var pinchRange: ClosedRange<Float> = 3.5...4.0
  15 │     var energyRange: ClosedRange<Float> = -0.9...0.9
  16 │     var radius: Float = 2.0
```

Each property is a **tuning knob** exposed to SwiftUI callers. Note they are *ranges*, not single values: the animation continuously picks random targets *within* these ranges (Part 4's spring system), so the caller defines the personality of the motion, not a frozen pose. Defaults mean `WaveEnergyView()` with no arguments just works.

## Step 3.3 — The Coordinator: giving a struct a memory

> 📍 **File** `WaveEnergyView.swift` · **Where** inside `WaveEnergyView`, below the properties (the `Coordinator` class goes at the bottom of the struct) · **Annotated source** L18 and L65

```swift
  18 │     func makeCoordinator() -> Coordinator { Coordinator() }
     │
     │     // ...at the bottom of the struct:
  65 │     class Coordinator { var renderer: LineRenderer? }
```

This is the single most misunderstood part of Representable views, so slow down here.

SwiftUI **structs are throwaway**: SwiftUI may recreate `WaveEnergyView` dozens of times per second as state changes. If the renderer (which owns GPU resources and accumulates time) lived in the struct, it would be destroyed and rebuilt constantly — the animation would stutter and reset.

The `Coordinator` is a **class** (a reference type) that SwiftUI creates **once** per view lifetime and hands back to you in every subsequent call via `context.coordinator`. It's the designated place for anything that must *persist*. Ours holds exactly one thing: the renderer.

## Step 3.4 — Creating the MTKView (once)

> 📍 **File** `WaveEnergyView.swift` · **Where** inside `WaveEnergyView`, after `makeCoordinator()` · **Annotated source** L20–50

```swift
  20 │ #if os(macOS)
  21 │     func makeNSView(context: Context) -> MTKView {
  22 │         setupMetalView(context: context)
  23 │     }
  24 │     func updateNSView(_ nsView: MTKView, context: Context) {
     │         updateRenderer(view: nsView, context: context)
  25 │     }
  26 │ #else
  27 │     func makeUIView(context: Context) -> MTKView {
  28 │         setupMetalView(context: context)
  29 │     }
  30 │     func updateUIView(_ uiView: MTKView, context: Context) {
     │         updateRenderer(view: uiView, context: context)
  31 │     }
  32 │ #endif
```

The Representable protocol has two lifecycle methods, and the platform split forces us to write both spellings — but each just forwards to a shared helper:

- `make…View` — called **once** when the view first appears. Build everything here.
- `update…View` — called **every time SwiftUI state changes**. Push new parameter values here. Never rebuild the Metal stack in update — that's the classic mistake that tanks performance.

```swift
  34 │     private func setupMetalView(context: Context) -> MTKView {
  35 │         let mtkView = MTKView()
  36 │         guard let device = MTLCreateSystemDefaultDevice() else { return mtkView }
  37 │         mtkView.device = device
  38 │
  39 │ #if os(macOS)
  40 │         mtkView.layer?.isOpaque = false
  41 │ #else
  42 │         mtkView.isOpaque = false
  43 │         mtkView.backgroundColor = .clear
  44 │ #endif
  45 │
  46 │         if let renderer = LineRenderer(metalView: mtkView) {
  47 │             context.coordinator.renderer = renderer
  48 │         }
  49 │         return mtkView
  50 │     }
```

Line by line:

- `MTLCreateSystemDefaultDevice()` — asks the OS for the GPU. Returns `nil` only on very exotic configurations (some Simulators, old Macs); the `guard` returns a dead-but-valid view instead of crashing.
- `mtkView.device = device` — the view must know which GPU will feed it.
- The **opacity block** makes the Metal layer transparent so SwiftUI content can sit *behind* the animation (remember our `ZStack` will have text layered with it). macOS and iOS expose this through different properties — hence the second `#if`.
- `LineRenderer(metalView: mtkView)` — constructs our renderer (Part 4), which registers itself as the view's *delegate* (the object MTKView calls every frame). We stash it in the coordinator so it survives.

## Step 3.5 — Pushing live updates

> 📍 **File** `WaveEnergyView.swift` · **Where** inside `WaveEnergyView`, after `setupMetalView` · **Annotated source** L52–63

```swift
  52 │     private func updateRenderer(view: MTKView, context: Context) {
  53 │         let bg = backgroundColor.rgba ?? (1.0, 1.0, 1.0, 1.0)
  54 │         view.clearColor = MTLClearColor(red: bg.red, green: bg.green, blue: bg.blue, alpha: bg.alpha)
  55 │
  56 │         if let renderer = context.coordinator.renderer {
  57 │             renderer.frequency.bounds = frequencyRange
  58 │             renderer.amplitude.bounds = amplitudeRange
  59 │             renderer.pinch.bounds = pinchRange
  60 │             renderer.energy.bounds = energyRange
  61 │             renderer.radius = radius
  62 │         }
  63 │     }
```

- `clearColor` is the color Metal wipes the canvas to at the start of every frame — effectively the background.
- The rest simply copies the SwiftUI knobs into the *live* renderer's spring bounds. Because we only touch `bounds` (not current values), a SwiftUI state change **retunes the animation smoothly** rather than snapping it.

## Step 3.6 — Teaching `Color` to reveal its components

SwiftUI's `Color` is an opaque description; Metal needs raw red/green/blue/alpha doubles. This extension does the conversion, again per-platform:

> 📍 **File** `WaveEnergyView.swift` · **Where** bottom of the file, *outside* the struct · **Annotated source** L68–86

```swift
  68 │ extension Color {
  69 │     var rgba: (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat)? {
  70 │         var red: CGFloat = 0
  71 │         var green: CGFloat = 0
  72 │         var blue: CGFloat = 0
  73 │         var alpha: CGFloat = 0
  74 │ #if os(macOS)
  75 │         guard let sRGBColor = NSColor(self).usingColorSpace(.sRGB) else {
  76 │             return nil
  77 │         }
  78 │         sRGBColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
  79 │ #else
  80 │         guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
  81 │             return nil
  82 │         }
  83 │ #endif
  84 │         return (red, green, blue, alpha)
  85 │     }
  86 │ }
```

The macOS branch has one subtlety: `NSColor` can live in *catalog* color spaces that can't produce components directly, so we first force a conversion to sRGB. On iOS, `UIColor.getRed` handles that internally and just returns `false` on failure.

> **✅ Checkpoint** — the project **does not compile yet**, and that's expected: `WaveEnergyView` references `LineRenderer`, which doesn't exist until Part 4. If Xcode shows "cannot find 'LineRenderer' in scope", you're exactly on track.

---

# Part 4 — The CPU Engine: Renderer & Spring Physics

Open `WaveEnergyRenderer.swift`. This file has three residents: the `Uniforms` struct (the CPU↔GPU contract), the `SpringAnimation` physics engine, and the `LineRenderer` class that drives every frame.

```swift
   1 │ import SwiftUI
   2 │ import MetalKit
   3 │ import simd
```

`simd` is Apple's vector math library — it gives us `simd_float4x4` (a 4×4 matrix) with hardware-accelerated operations.

## Step 4.1 — The Uniforms struct: a binding contract

> 📍 **File** `WaveEnergyRenderer.swift` · **Where** below the imports · **Annotated source** L5–20

```swift
   5 │ struct Uniforms {
   6 │     var mvpMatrix: simd_float4x4
   7 │     var columns: UInt32
   8 │     var segments: UInt32
   9 │     var time: Float
  10 │
  11 │     var baseFrequency: Float
  12 │     var waveAmplitude: Float
  13 │     var pinchSharpness: Float
  14 │     var energyBalance: Float
  15 │
  16 │     var sCurveSpeed: Float
  17 │     var rippleSpeed: Float
  18 │
  19 │     var radius: Float
  20 │ }
```

This struct will be **byte-copied** to the GPU every frame, where a Metal struct with the *same layout* reads it. Rules you must never break:

1. **Field order must match** the Metal `Uniforms` struct exactly. The GPU doesn't see names — only byte offsets. Swap two fields on one side only and `time` silently arrives in `waveAmplitude`. No error, just insanity on screen.
2. **Types must match in size**: Swift `Float` ↔ Metal `float` (4 bytes), Swift `UInt32` ↔ Metal `uint` (4 bytes), `simd_float4x4` ↔ `float4x4` (64 bytes). Never use Swift `Int` (8 bytes) for a Metal `uint`.
3. The matrix goes **first** — it has the largest alignment requirement (16 bytes), so leading with it avoids invisible padding disagreements between compilers.

What each field means (the shader is the consumer):

| Field | Meaning |
|---|---|
| `mvpMatrix` | Model-View-Projection matrix — turns model space into screen space |
| `columns` | How many ring instances (depth layers): 800 |
| `segments` | How many points around each ring: 1000 |
| `time` | Seconds elapsed — the animation heartbeat |
| `baseFrequency` | Reserved wave-frequency knob (animated by a spring) |
| `waveAmplitude` | Master "volume" of the wave displacement |
| `pinchSharpness` | How tightly the wave zones are focused (higher = narrower V) |
| `energyBalance` | The seesaw: −1 = energy at top-left, +1 = energy at bottom |
| `sCurveSpeed`, `rippleSpeed` | Travel speeds of the two wave layers |
| `radius` | Base radius of the still circle |

## Step 4.2 — SpringAnimation: motion that feels alive

Naive animations lerp linearly toward targets and look robotic. This project animates every parameter with a **damped spring** — the same math Apple uses in SwiftUI's `spring()` animations. Add this struct:

> 📍 **File** `WaveEnergyRenderer.swift` · **Where** below the `Uniforms` struct · **Annotated source** L22–80

```swift
  22 │ struct SpringAnimation {
  23 │     var bounds: ClosedRange<Float>
  24 │
  25 │     private(set) var target: Float
  26 │     private(set) var current: Float
  27 │
  28 │     private(set) var velocity: Float = 0.0
  29 │
  30 │     var updateInterval: Double?
  31 │     private var lastChangeTime: Double = 0
  32 │
  33 │     init(bounds: ClosedRange<Float>, initialValue: Float, updateInterval: Double? = nil) {
  34 │         self.bounds = bounds
  35 │         self.target = initialValue
  36 │         self.current = initialValue
  37 │         self.updateInterval = updateInterval
  38 │     }
  39 │
  40 │     mutating func randomize() { target = Float.random(in: bounds) }
  41 │     mutating func setTarget(_ exactValue: Float) { target = exactValue }
```

State explained:

- `bounds` — the allowed playground for random targets (this is what SwiftUI retunes live).
- `target` — where the spring *wants* to be. `current` — where it *is* right now.
- `velocity` — how fast `current` is moving. This is what separates a spring from a lerp: springs have *momentum*, so they can overshoot and settle, like real objects.
- `updateInterval` — if set, the spring automatically picks a new random target every N seconds. This is the "randomizer" that keeps the animation from ever repeating.
- `private(set)` — outside code may *read* these but only the physics may write them. Small API, fewer bugs.

Now the physics step. This is genuine Hooke's Law — read the worked example in the comments slowly:

```swift
  43 │     mutating func update(currentTime: Double, deltaTime: Float, tension: Float, friction: Float) {
     │
  45 │         if let interval = updateInterval, currentTime - lastChangeTime > interval {
  46 │             randomize()
  47 │             lastChangeTime = currentTime
  48 │         }
     │
     │         // Example scenario (frame 1):
     │         // current = 0.5, target = 1.0, velocity = 0
     │         // tension = 40.0, friction = 12.6, deltaTime = 0.016 (1/60 s)
     │
     │         // How far do we still have to go?           1.0 - 0.5 = 0.5
  58 │         let distanceToTarget = target - current
     │
     │         // The pull: farther away = stronger pull.   0.5 * 40 = 20.0
  62 │         let springForce = distanceToTarget * tension
     │
     │         // The brakes: faster = more resistance.     0 * 12.6 = 0 (not moving yet)
  66 │         let dampingForce = velocity * friction
     │
     │         // Net force = pull minus brakes.            20 - 0 = 20
  70 │         let acceleration = springForce - dampingForce
     │
     │         // Integrate: acceleration → velocity …      0 + 20*0.016 = 0.32
  74 │         velocity += acceleration * deltaTime
     │
     │         // … and velocity → position.                0.5 + 0.32*0.016 = 0.505
  78 │         current += velocity * deltaTime
  79 │     }
  80 │ }
```

Two knobs shape the personality:

- **tension** — stiffness of the spring. High = snappy, urgent motion.
- **friction** — thickness of the fluid it moves through. Low friction relative to tension = bouncy overshoot; high = slow ooze.

The magic threshold: a spring is **critically damped** (fastest possible approach with *zero* overshoot) when `friction = 2 * sqrt(tension)`. Keep that formula in your pocket — you'll see the renderer deliberately tune each parameter around it.

> Why multiply by `deltaTime` twice? This is *Euler integration*: physics is defined in continuous time, but we simulate in discrete frames. Scaling by the actual elapsed seconds makes the motion identical at 60 fps and 120 fps.

## Step 4.3 — LineRenderer: skeleton and state

> 📍 **File** `WaveEnergyRenderer.swift` · **Where** below `SpringAnimation` · **Annotated source** L82–107

```swift
  82 │ class LineRenderer: NSObject, MTKViewDelegate {
  83 │     let device: MTLDevice
  84 │     let commandQueue: MTLCommandQueue
  85 │     var pipelineState: MTLRenderPipelineState?
  86 │
  87 │     var frequency = SpringAnimation(bounds: 1.0...1.8, initialValue: 1.0, updateInterval: 0.8)
  88 │     var amplitude = SpringAnimation(bounds: 0.36...0.55, initialValue: 0.36, updateInterval: 1.2)
  89 │     var pinch     = SpringAnimation(bounds: 3.5...4.0, initialValue: 3.5, updateInterval: 1.5)
  90 │     var energy    = SpringAnimation(bounds: -0.9...0.9, initialValue: 0.0, updateInterval: 2.0)
  91 │     var radius: Float = 2.0
  92 │
  93 │     var accumulatedTime: Float = 0
  94 │     private var lastFrameTime: Double = 0
  95 │
  96 │     private var cameraMatrix: simd_float4x4 = matrix_identity_float4x4
```

- `MTKViewDelegate` — the protocol MTKView uses to call us back: `draw(in:)` every frame, and a resize callback. It requires `NSObject` inheritance (it's an Objective-C protocol).
- `MTLDevice` — the GPU handle. `MTLCommandQueue` — the ordered mailbox through which we submit work to it. Both are created once and reused forever; creating them per-frame is a classic performance bug.
- `MTLRenderPipelineState` — the *compiled* combination of our vertex + fragment shader plus blending config. Compiling it is expensive, so it's built once in init.
- Four springs, one per animated parameter. Notice each has a **different updateInterval** (0.8s, 1.2s, 1.5s, 2.0s). Deliberate: if all parameters changed targets in lockstep the motion would pulse mechanically. Desynchronized randomization is what makes the result feel organic.
- `accumulatedTime` — total seconds since start; this becomes `uniforms.time`.
- `cameraMatrix` — cached MVP matrix, rebuilt only on resize (not per frame — it doesn't change otherwise).

```swift
  98 │     init?(metalView: MTKView) {
  99 │         guard let device = metalView.device,
 100 │               let commandQueue = device.makeCommandQueue() else { return nil }
 101 │         self.device = device
 102 │         self.commandQueue = commandQueue
 103 │         super.init()
 104 │
 105 │         setupPipeline(pixelFormat: metalView.colorPixelFormat)
 106 │         metalView.delegate = self
 107 │     }
```

A **failable initializer** (`init?`): if the GPU or queue can't be created, we return `nil` and the bridge simply shows nothing rather than crashing. The last line — `metalView.delegate = self` — is the moment the engine turns on: from now on, MTKView calls our `draw(in:)` at the display's refresh rate.

## Step 4.4 — Building the pipeline (and understanding blending)

> 📍 **File** `WaveEnergyRenderer.swift` · **Where** inside `LineRenderer`, after `init?` · **Annotated source** L109–131

```swift
 109 │     func setupPipeline(pixelFormat: MTLPixelFormat) {
 110 │         guard let library = device.makeDefaultLibrary(),
 111 │               let vertexFunc = library.makeFunction(name: "vertexWaveEnergy"),
 112 │               let fragmentFunc = library.makeFunction(name: "fragmentWaveEnergy") else { return }
 113 │
 114 │         let pipelineDescriptor = MTLRenderPipelineDescriptor()
 115 │         pipelineDescriptor.vertexFunction = vertexFunc
 116 │         pipelineDescriptor.fragmentFunction = fragmentFunc
 117 │         pipelineDescriptor.colorAttachments[0].pixelFormat = pixelFormat
 118 │         pipelineDescriptor.colorAttachments[0].isBlendingEnabled = true
 119 │
 120 │         // 1. RGB Blending
 121 │         pipelineDescriptor.colorAttachments[0].rgbBlendOperation = .add
 122 │         pipelineDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
 123 │         pipelineDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
 124 │
 125 │         // 2. ALPHA Blending
 126 │         pipelineDescriptor.colorAttachments[0].alphaBlendOperation = .add
 127 │         pipelineDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
 128 │         pipelineDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
 129 │
 130 │         pipelineState = try? device.makeRenderPipelineState(descriptor: pipelineDescriptor)
 131 │     }
```

- `makeDefaultLibrary()` — loads the compiled bundle of *all* `.metal` files in your target. `makeFunction(name:)` fishes out our two shaders **by string name** — if you typo `"vertexWaveEnergy"`, you get `nil` and a black screen, so keep these strings in sync with the shader.
- The descriptor is a form you fill out; `makeRenderPipelineState` "bakes" it into an immutable, validated, GPU-ready object.

**Blending deserves a full stop.** Our threads are translucent — 800 overlapping layers of ~5–35% alpha. Without blending, each new triangle would *replace* the pixels beneath it and the volume illusion dies. With blending enabled, every fragment is combined with what's already on screen:

```
finalRGB = newRGB × newAlpha + existingRGB × (1 − newAlpha)
```

That formula (source-alpha / one-minus-source-alpha, added) is classic **"over" compositing** — exactly how Photoshop layers work. The separate alpha equation (`one` / `oneMinusSourceAlpha`) controls what alpha value gets *written* to the (transparent!) view, so the whole animation composites correctly over the SwiftUI content behind it.

## Step 4.5 — The frame loop: draw(in:)

This runs up to 120 times per second. Structure: guard resources → measure time → advance physics → fill uniforms → encode one draw call → submit.

> 📍 **File** `WaveEnergyRenderer.swift` · **Where** inside `LineRenderer`, after `setupPipeline` (the next five blocks are one continuous function) · **Annotated source** L133–182

```swift
 133 │     func draw(in view: MTKView) {
 134 │         guard let drawable = view.currentDrawable,
 135 │               let descriptor = view.currentRenderPassDescriptor,
 136 │               let pipelineState = pipelineState,
 137 │               let commandBuffer = commandQueue.makeCommandBuffer(),
 138 │               let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
```

Five things we need every frame, any of which can transiently fail (e.g. the window is occluded): the **drawable** (the actual texture we'll draw into), the **render pass descriptor** (describes the canvas: clear color, target texture), our pipeline, a **command buffer** (a to-do list for the GPU), and a **render encoder** (the tool that writes draw commands into that list).

```swift
 140 │         let currentTime = CACurrentMediaTime()
 141 │         if lastFrameTime == 0 { lastFrameTime = currentTime }
 142 │         let deltaTime = Float(currentTime - lastFrameTime)
 143 │         lastFrameTime = currentTime
 144 │
 145 │         accumulatedTime += deltaTime
```

`CACurrentMediaTime()` is a monotonic clock (never jumps backward, unaffected by the user changing the wall clock). We compute **deltaTime** — real seconds since the last frame — so all physics is frame-rate independent. The `if lastFrameTime == 0` line prevents an enormous first-frame delta.

```swift
 147 │         // --- CRITICALLY DAMPED SPRING SETTINGS ---
     │
 149 │         // Frequency: snappy & smooth
 150 │         frequency.update(currentTime: currentTime, deltaTime: deltaTime, tension: 80.0, friction: 17.8)
     │
 152 │         // Amplitude: a tiny bit bouncy! (friction lower than 2*sqrt(40) ≈ 12.6)
 153 │         amplitude.update(currentTime: currentTime, deltaTime: deltaTime, tension: 40.0, friction: 8.0)
     │
 155 │         // Pinch: slow and fluid
 156 │         pinch.update(currentTime: currentTime, deltaTime: deltaTime, tension: 10.0, friction: 6.3)
     │
 158 │         // Energy: very slow drift
 159 │         energy.update(currentTime: currentTime, deltaTime: deltaTime, tension: 3.0, friction: 3.4)
```

Check these against `friction = 2√tension`: frequency (2√80 ≈ 17.9 → critically damped, no bounce), amplitude (2√40 ≈ 12.6 but friction is 8 → **underdamped**, deliberately bouncy so wave size pulses playfully), pinch (2√10 ≈ 6.3 → critical, oozes), energy (2√3 ≈ 3.46 → critical, glacial drift). Each parameter has a hand-picked *character*.

```swift
 161 │         var uniforms = Uniforms(
 162 │             mvpMatrix: self.cameraMatrix,
 163 │             columns: 800,
 164 │             segments: 1000,
 165 │             time: accumulatedTime,
 166 │             baseFrequency: frequency.current,
 167 │             waveAmplitude: amplitude.current,
 168 │             pinchSharpness: pinch.current,
 169 │             energyBalance: energy.current,
 170 │             sCurveSpeed: 1.7,
 171 │             rippleSpeed: 1.9,
 172 │             radius: self.radius
 173 │         )
```

Note we ship `spring.current` — the smoothly-moving value — never `target`. The GPU sees only butter.

```swift
 175 │         renderEncoder.setRenderPipelineState(pipelineState)
 176 │         renderEncoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
 177 │         renderEncoder.drawPrimitives(type: .triangleStrip,
     │                                      vertexStart: 0,
     │                                      vertexCount: Int(uniforms.segments * 2),
     │                                      instanceCount: Int(uniforms.columns))
     │
 179 │         renderEncoder.endEncoding()
 180 │         commandBuffer.present(drawable)
 181 │         commandBuffer.commit()
 182 │     }
```

- `setVertexBytes(..., index: 1)` — copies our struct straight into the GPU's constant memory. It's the fast path for data under 4 KB (no buffer management needed). The `index: 1` must match `[[buffer(1)]]` in the shader signature.
- `drawPrimitives` — **the entire scene in one draw call.** `.triangleStrip` means each vertex after the first two forms a new triangle with the previous two — so 2,000 vertices yield 1,998 slim triangles per ring, a continuous ribbon. `vertexCount: segments * 2` because every step along the circle needs an inner and an outer vertex (that's the ribbon's thickness). `instanceCount: 800` replays the whole strip 800 times, with `instance_id` = 0…799 telling the shader which depth layer it's drawing.
- `endEncoding` closes the to-do list, `present(drawable)` says "show this texture when done," `commit()` mails everything to the GPU. The CPU doesn't wait — it's already free to prepare the next frame.

## Step 4.6 — The camera: resize + matrix math

> 📍 **File** `WaveEnergyRenderer.swift` · **Where** inside `LineRenderer`, after `draw(in:)`; the matrix extension goes at the bottom of the file, outside the class · **Annotated source** L184–219

```swift
 184 │     func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
 185 │         guard size.height > 0 else { return }
 186 │         let aspect = Float(size.width / size.height)
     │
 188 │         let projectionMatrix = simd_float4x4.perspective(fov: Float.pi / 3, aspect: aspect, near: 0.1, far: 100.0)
     │
 190 │         let viewMatrix = simd_float4x4.translation(x: 0, y: 0, z: -8.0)
     │
 192 │         self.cameraMatrix = projectionMatrix * viewMatrix
 193 │     }
 194 │ }
```

Called once at startup and on every window resize. We build the classic **MVP** stack:

- **View matrix** — where the camera is. `translation(z: -8)` moves the *world* 8 units away from the camera (equivalently: places the camera at z = +8 looking at the origin).
- **Projection matrix** — perspective with a 60° vertical field of view (`π/3`), matching the window's aspect ratio so circles stay circular. `near`/`far` define the visible depth range.
- Multiplication order matters and reads **right to left**: vertices are first moved by the view matrix, *then* projected.

The two matrix builders as an extension:

```swift
 197 │ extension simd_float4x4 {
 198 │     static func perspective(fov: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
 199 │         let y = 1 / tan(fov * 0.5)
 200 │         let x = y / aspect
 201 │         let z = far / (near - far)
 202 │         let w = (z * near)
 203 │         return simd_float4x4(
 204 │             SIMD4<Float>(x, 0, 0, 0),
 205 │             SIMD4<Float>(0, y, 0, 0),
 206 │             SIMD4<Float>(0, 0, z, -1),
 207 │             SIMD4<Float>(0, 0, w, 0)
 208 │         )
 209 │     }
 210 │
 211 │     static func translation(x: Float, y: Float, z: Float) -> simd_float4x4 {
 212 │         return simd_float4x4(
 213 │             SIMD4<Float>(1, 0, 0, 0),
 214 │             SIMD4<Float>(0, 1, 0, 0),
 215 │             SIMD4<Float>(0, 0, 1, 0),
 216 │             SIMD4<Float>(x, y, z, 1)
 217 │         )
 218 │     }
 219 │ }
```

You don't need to derive the perspective matrix to use it, but the intuition: `1/tan(fov/2)` scales x/y so that objects at the edge of your field of view land at the edge of the screen; the `-1` in the third column copies `-z` into `w`, and the GPU later divides x and y by `w` — **that division is perspective**: farther things (bigger `w`) shrink. The translation matrix is an identity with the offset in the 4th column — `simd` matrices are **column-major**, each `SIMD4` here is a *column*.

> **✅ Checkpoint** — the project compiles and runs again, showing a **black screen**. That's correct: `makeFunction(name: "vertexWaveEnergy")` returns `nil` because the shader functions don't exist yet, so nothing is drawn. Time for the main event.

---

# Part 5 — The GPU Deep Dive: Shader.metal

This is where the animation actually lives. We'll build the vertex shader in **twelve stages**, each adding a few lines and explaining exactly why they exist. Remember the framing question from Part 0: *"for this angle, at this depth layer, at this time — what is the radius, and what color?"*

## Step 5.1 — Header and the two structs

Start `Shader.metal` with:

> 📍 **File** `Shader.metal` · **Where** top of the file · **Annotated source** L1–25

```metal
   1 │ #include <metal_stdlib>
   2 │ using namespace metal;
   3 │
   4 │ struct VertexOut {
   5 │     float4 position [[position]];
   6 │     float4 color;
   7 │     float  edgeDistance;
   8 │ };
   9 │
  10 │ struct Uniforms {
  11 │     float4x4 mvpMatrix;
  12 │     uint     columns;
  13 │     uint     segments;
  14 │     float    time;
  15 │
  16 │     float    baseFrequency;
  17 │     float    waveAmplitude;
  18 │     float    pinchSharpness;
  19 │     float    energyBalance;
  20 │
  21 │     float    sCurveSpeed;
  22 │     float    rippleSpeed;
  23 │
  24 │     float    radius;
  25 │ };
```

- Metal Shading Language is **C++14 with GPU extensions**. `metal_stdlib` gives us `sin`, `mix`, `smoothstep`, etc.
- `VertexOut` is what our vertex shader returns per vertex. The `[[position]]` attribute is mandatory — it tells the GPU *"this field is the clip-space position, use it to place the vertex on screen."* The other fields (`color`, `edgeDistance`) are custom cargo: the rasterizer will **smoothly interpolate** them across each triangle's surface and deliver the interpolated value to the fragment shader per pixel. This interpolation is free and is the mechanism behind our anti-aliasing trick later.
- `Uniforms` must **byte-match the Swift struct** from Step 4.1 — same fields, same order, same sizes. This is the contract; compare them side by side whenever something looks scrambled on screen.

## Step 5.2 — The vertex function signature

> 📍 **File** `Shader.metal` · **Where** below the structs (the function stays open until Step 5.13 closes it) · **Annotated source** L27–32

```metal
  27 │ vertex VertexOut vertexWaveEnergy(
  28 │                                   uint vertexID   [[vertex_id]],
  29 │                                   uint instanceID [[instance_id]],
  30 │                                   constant Uniforms &uniforms [[buffer(1)]])
  31 │ {
  32 │     VertexOut out;
```

- `vertex` — keyword marking this as a vertex shader. The function name `vertexWaveEnergy` is the exact string Swift looked up in Step 4.4.
- `uint vertexID [[vertex_id]]` — the GPU injects the vertex's number (0…1999). We passed no vertex buffer, so **this single integer is the only geometric input we get** — everything else is computed from it.
- `uint instanceID [[instance_id]]` — which of the 800 instance replays we're in (0…799). This is the depth layer.
- `constant Uniforms &uniforms [[buffer(1)]]` — our CPU struct, in the `constant` address space (read-only, cached, ideal for data every thread reads). `buffer(1)` matches `setVertexBytes(index: 1)`.

## Step 5.3 — The tuning constants

Immediately inside the function, the shader declares a block of `constexpr` constants — every magic number in one place. Here it is in full (we'll meet each one in context, so skim it now and refer back later):

> 📍 **File** `Shader.metal` · **Where** first thing inside the function body, after `VertexOut out;` · **Annotated source** L34–116

```metal
  34 │     // ── CONFIGURATION & CONSTANTS ────────────────────────────────
     │
  36 │     // Hero line positions along the ribbon (0.0 = back, 1.0 = front)
  37 │     constexpr float HERO_MID75_NORM          = 0.75;
  38 │     constexpr float HERO_MID50_NORM          = 0.50;
     │
  40 │     // Pinch masks
  41 │     constexpr float HERO_PINCH_REDUCTION     = 1.5;
  42 │     constexpr float HERO_PINCH_MIN           = 1.5;
  43 │     constexpr float BOTTOM_MASK_ANGLE        = M_PI_F * 1.5; // 270° — straight down
  44 │     constexpr float TOP_LEFT_MASK_ANGLE      = 2.35619;      // ~135° — top-left
     │
  46 │     // Energy seesaw
  47 │     constexpr float SEESAW_SWING             = 0.6;
  48 │     constexpr float SEESAW_BIAS              = 0.5;
     │
  50 │     // Wave shape
  51 │     constexpr float EDGE_TWIST_POWER         = 2.0;
  52 │     constexpr float EDGE_TWIST_STRENGTH      = 3.5;
  53 │     constexpr float SCURVE_FREQUENCY         = 2.0;
  54 │     constexpr float RIPPLE_FREQUENCY         = 2.5;
  55 │     constexpr float RIPPLE_TWIST_SCALE       = 1.2;
  56 │     constexpr float SCURVE_BLEND             = 0.7;
  57 │     constexpr float RIPPLE_BLEND             = 0.3;
  58 │     constexpr float WAVE_REST_OFFSET         = 0.9;
     │
  60 │     // Hero dynamic boost
  61 │     constexpr float HERO_KINETIC_BOOST       = 0.6;
  62 │     constexpr float CREST_DETECT_LOW         = 0.0;
  63 │     constexpr float CREST_DETECT_HIGH        = 0.5;
     │
  65 │     // Corner lock (where all lines converge on the left)
  66 │     constexpr float CORNER_LOCK_ANGLE        = 3.4;   // radians, ~195° — bottom-left
  67 │     constexpr float CORNER_LOCK_SHARPNESS    = 18.0;
  68 │     constexpr float PHASE_OFFSET_STRENGTH    = 0.4;
     │
  70 │     // Volumetric core
  71 │     constexpr float LAYER_DEPTH_POWER        = 0.7;
  72 │     constexpr float CORE_EXPANSION_STRENGTH  = 0.20;
     │
  74 │     // Silk separation
  75 │     constexpr float SILK_SEPARATION_SCALE    = 0.02;
  76 │     constexpr float BASE_THICKNESS           = 0.015;
  77 │     constexpr float THREAD_THICKNESS         = 0.0055;
  78 │     // Shadow
  79 │     constexpr float SHADOW_STRENGTH_SCALE    = 0.8;
  80 │     constexpr float SHADOW_DEPTH_POWER       = 1.5;
  81 │     constexpr float UNDERBEND_SHADOW_SCALE   = 0.4;
  82 │     constexpr float SHADOW_BASE_RADIUS_MIN   = 0.05;
     │
  84 │     // Fiber decimation
  85 │     constexpr float FIBER_HASH_SEED          = 78.233;
  86 │     constexpr float FIBER_HASH_SCALE         = 43758.5453;
  87 │     constexpr float FIBER_CULL_THRESHOLD     = 0.75;  // 75% of threads survive the cull gate
     │
  89 │     // Alpha & negative space
  90 │     constexpr float ALPHA_BACK_MIN           = 0.05;
  91 │     constexpr float ALPHA_FRONT_MAX          = 0.35;
  92 │     constexpr float ALPHA_SPREAD_BOOST       = 0.15;
  93 │     constexpr float ALPHA_GATE_FADE_POWER    = 4.0;
  94 │     constexpr float ALPHA_GATE_SPREAD_SCALE  = 0.5;
     │
  96 │     // Back-clip (fades top-rear of ribbon for depth illusion)
  97 │     constexpr float BACKCLIP_DEPTH_LOW       = 0.0;
  98 │     constexpr float BACKCLIP_DEPTH_HIGH      = 0.5;
  99 │     constexpr float BACKCLIP_SIDE_LOW        = -0.2;
 100 │     constexpr float BACKCLIP_SIDE_HIGH       = 0.2;
     │
 102 │     // Colors
 103 │     constexpr float3 COLOR_PURPLE            = float3(0.45, 0.00, 0.80);
 104 │     constexpr float3 COLOR_DEEP_BLUE         = float3(0.00, 0.10, 0.60);
 105 │     constexpr float3 COLOR_ELECTRIC_CYAN     = float3(0.00, 0.95, 1.00);
 106 │     constexpr float3 COLOR_SHADOW_NAVY       = float3(0.00, 0.02, 0.10);
 107 │     constexpr float  COLOR_CYAN_POWER        = 2.0;
 108 │     constexpr float  PURPLE_BLEND_STRENGTH   = 0.8;
 109 │     constexpr float  SHADOW_RETAIN_BLEND     = 0.3;
     │
 111 │     // Glow
 112 │     constexpr float KINETIC_GLOW_SCALE       = 0.4;
 113 │     constexpr float HERO_GLOW_BOOST          = 0.8;
     │
 115 │     // Minimum safe radius
 116 │     constexpr float MIN_RADIUS               = 0.05;
```

Why `constexpr` instead of uniforms? These are *art direction*, not animation — they never change at runtime, so baking them in lets the compiler fold them into the math for free. Anything you want to animate later, promote to the `Uniforms` struct.

## Step 5.4 — Decoding the vertex ID into geometry

Five lines that convert "I am vertex #737 of instance #412" into usable coordinates. This is the most important step in the file.

> 📍 **File** `Shader.metal` · **Where** after the constants block · **Annotated source** L119–234 (the six code lines are L138, L139, L168, L184, L209, L234 — everything between is commentary)

```metal
 119 │     // ── Basics ──────────────────────────────────────────────────
 138 │     uint realSegmentID = vertexID / 2;
 139 │     uint edgeSide = vertexID % 2;
```

**The triangle-strip decoder.** Because we draw a strip, the CPU sends *two* vertices per mathematical step along the circle (an inner and an outer edge — that's the ribbon's thickness).

- `vertexID / 2` (integer division) collapses each pair: hardware IDs 0,1,2,3,4,5 → segment IDs 0,0,1,1,2,2. Both edge vertices of a slice therefore compute *identical* wave math.
- `vertexID % 2` labels which side of the pair we are: 0,1,0,1,… — a boolean switch (0 = inner edge, 1 = outer edge) used at the very end to push the two edges apart.

```metal
 168 │     float vertexRatio = float(realSegmentID) / max(1.0, float(uniforms.segments - 1));
```

**Normalization.** Converts the raw segment ID into a clean percentage: 0.0 = start of the circle, 0.5 = halfway, 1.0 = end. All the wave math works in this resolution-independent space, so changing `segments` from 1000 to 200 changes smoothness, not shape. Two traps hide in this one line:

- **The fencepost (`- 1`)**: 1000 segments have IDs 0…999. Dividing by 1000 would make the last vertex land at 0.999 — the ring would never quite close, leaving a visible gap. Dividing by 999 makes the last vertex land at exactly 1.0, sealing the loop.
- **The NaN guard (`max(1.0, …)`)**: if Swift ever passed `segments = 0` or `1`, the divisor would be 0. GPUs don't crash on division by zero — they silently produce `NaN`, which infects every downstream calculation and gives you an unexplained black screen. `max(1.0, …)` makes that impossible. Defensive floors like this appear throughout the shader; adopt the habit.

```metal
 184 │     float angle = vertexRatio * (2.0 * M_PI_F);
```

**Into polar space.** A full circle is 2π radians; multiplying the 0–1 ratio by 2π distributes our 1000 segments evenly around 360°. From here on, "where on the circle" is expressed as this angle.

```metal
 209 │     float depthProgress = float(instanceID) / max(1.0, float(uniforms.columns - 1));
```

**The depth axis.** Same normalization pattern applied to the *instance* dimension: 0.0 = back-most of the 800 rings, 1.0 = front-most. The same fencepost `- 1` guarantees the front line lands exactly on 1.0 (important — several "front edge" effects key off that exact value), and the same `max` guards against NaN.

```metal
 234 │     float currentTime = uniforms.time;
```

**The heartbeat.** Real elapsed seconds, shipped from Swift each frame. Because it's wall-clock time rather than a frame counter, the wave moves at identical physical speed at 60 fps or 120 fps. Inside `sin(...)` expressions below, this ever-growing number is what pushes wave phases forward — i.e., what makes anything *move* at all.

> **Checkpoint intuition:** at this point every one of the 1.6 M shader runs knows: its angle around the circle, its depth in the stack (0–1), which edge of the ribbon it is, and what time it is. Everything below is pure math on those four values.

## Step 5.5 — Hero line selection

Three of the 800 threads get VIP treatment — brighter, bolder, and physically detached from the crowd. First, find them:

> 📍 **File** `Shader.metal` · **Where** after `float currentTime = uniforms.time;` · **Annotated source** L236–318

```metal
 236 │     // ── 1. HERO LINE SELECTION ───────────────────────────────────
 252 │     uint heroLineIndex = uniforms.columns - 1;
 271 │     uint midLine75 = uint(float(uniforms.columns - 1) * HERO_MID75_NORM);
 291 │     uint midLine50 = uint(float(uniforms.columns - 1) * HERO_MID50_NORM);
```

- `columns - 1` = 799 = the front-most ring (zero-based indexing).
- The other two sit at 75% and 50% depth: `799 × 0.75 = 599.25`, and since instance 599.25 doesn't exist, the `uint()` cast truncates to 599. Same for 399 at the midpoint.

```metal
 316 │     float heroMask = ((instanceID == heroLineIndex) ||
 317 │                       (instanceID == midLine75) ||
 318 │                       (instanceID == midLine50)) ? 1.0 : 0.0;
```

**Your first mask.** A boolean question ("am I one of the three?") converted to a float: 1.0 for the three hero lines, 0.0 for the other 797. Downstream, effects are written like `glow += heroMask * HERO_GLOW_BOOST` — for regular lines that multiplies by zero and vanishes; for heroes it applies at full strength. One mask, zero branches, applied everywhere. Learn this pattern; the entire shader is built from it.

## Step 5.6 — Directional masks: aiming the waves

The waves must not deform the whole circle — only the bottom, and a second zone at the top-left. We build two "spotlights."

> 📍 **File** `Shader.metal` · **Where** after the `heroMask` line · **Annotated source** L320–402

```metal
 320 │     // ── 2. ASYMMETRICAL MASKS ────────────────────────────────────
 344 │     float heroPinch = max(HERO_PINCH_MIN, uniforms.pinchSharpness - (heroMask * HERO_PINCH_REDUCTION));
```

`pinchSharpness` (animated by a spring between 3.5 and 4.0) controls how narrow the wave zones are. Hero lines get a *softer* pinch — subtracting 1.5 turns their sharp "V" bends into fluid "U" curves. The `max(1.5, …)` floor protects against the randomizer driving the global value so low that heroes' pinch approaches zero (a pinch near zero degenerates the mask into a formless blob).

```metal
 375 │     float bottomMask = pow(max(0.0, cos(angle - BOTTOM_MASK_ANGLE)), heroPinch);
 402 │     float topLeftMask = pow(max(0.0, cos(angle - TOP_LEFT_MASK_ANGLE)), heroPinch);
```

This `pow(max(0, cos(angle − target)), sharpness)` expression is **the single most reusable trick in this tutorial**. Unpack it inside-out:

1. `cos(angle - target)` — cosine peaks at exactly 1.0 when its argument is 0. Subtracting a target angle *rotates that peak* to point wherever we want: `BOTTOM_MASK_ANGLE` = 1.5π = 270° (straight down); `TOP_LEFT_MASK_ANGLE` ≈ 135°. Result: a smooth bump that is 1.0 exactly at the target direction and falls off as you move away.
2. `max(0.0, …)` — on the far side of the circle the cosine goes *negative*. A negative mask would flip the wave inside-out over there (geometry inverting through the center — very ugly). Clamping to 0 confines the effect to one hemisphere.
3. `pow(…, heroPinch)` — the raw clamped cosine is a wide 180° bulge. Raising a 0–1 value to a power > 1 crushes the mid-values while leaving the 1.0 peak untouched: `0.5^3.5 ≈ 0.09`. The wide bulge becomes a tight, focused lobe. Higher exponent = narrower spotlight.

Plot it mentally: around the circle, `bottomMask` is a narrow bump centered at the bottom, `topLeftMask` a narrow bump at the upper-left, and both are exactly 0 elsewhere. The right side of the ring will never move — by construction.

## Step 5.7 — The energy seesaw

Both wave zones running at full power at once looks chaotic. Instead, energy *flows* between them like a seesaw, driven by the slow `energy` spring on the CPU (drifting between −0.9 and +0.9 every ~2 s).

> 📍 **File** `Shader.metal` · **Where** after the `topLeftMask` line · **Annotated source** L404–478

```metal
 404 │     // ── 3. ENERGY SEESAW ─────────────────────────────────────────
 426 │     float energyShift = uniforms.energyBalance;
 452 │     float bottomEnergyPulse = max(0.0, energyShift * SEESAW_SWING + SEESAW_BIAS);
 478 │     float topLeftEnergyPulse = max(0.0, -energyShift * SEESAW_SWING + SEESAW_BIAS);
```

Read the two channel formulas as mirror images (note the minus sign in the second):

| `energyShift` | bottom: `x·0.6 + 0.5` | top-left: `−x·0.6 + 0.5` |
|---|---|---|
| +1.0 | 1.1 (surging) | −0.1 → clamped to **0** (asleep) |
| 0.0 | 0.5 (idle) | 0.5 (idle) |
| −1.0 | −0.1 → **0** (asleep) | 1.1 (surging) |

- `SEESAW_BIAS = 0.5` sets the resting point: at equilibrium *both* waves ripple gently at half power instead of the screen going dead.
- `SEESAW_SWING = 0.6` is how violently the balance tips.
- The `max(0.0, …)` clamps are circuit breakers: without them a negative multiplier would invert a wave (pushing geometry outward in jagged spikes) instead of just switching it off.

## Step 5.8 — Wave generation and the corner lock

Now the actual waves. Four ingredients first:

> 📍 **File** `Shader.metal` · **Where** after the `topLeftEnergyPulse` line (all blocks in this step are consecutive) · **Annotated source** L480–758

```metal
 480 │     // ── 4. WAVE GENERATION & CORNER LOCK ────────────────────────
 509 │     float topEdgeTwist = pow(depthProgress, EDGE_TWIST_POWER) * EDGE_TWIST_STRENGTH;
```

**The 3D twist.** A phase offset that grows with depth — but non-linearly. `pow(depth, 2)` keeps the back layers nearly untwisted (0.3² = 0.09) while the front layers accelerate hard toward the full 3.5 radians. When added *inside* a sine below, each successive layer's wave crest is rotated slightly further around the ring — crests **spiral** through the volume like a tornado instead of stacking flatly. This one line is most of the "3D-ness."

```metal
 537 │     float cornerLockMask = pow(max(0.0, cos(angle - CORNER_LOCK_ANGLE)), CORNER_LOCK_SHARPNESS);
 558 │     float phaseOffset = PHASE_OFFSET_STRENGTH * (1.0 - cornerLockMask);
```

**The knot.** Same spotlight pattern as Step 5.6, but aimed at ~195° (bottom-left) with a brutal exponent of **18** — that crushes the lobe into a razor-thin point. Then we *invert* it: `1 − mask` is 0.0 exactly at the corner and 1.0 everywhere else. Everything movable gets multiplied by inversions of this mask later, so at that one spot all motion cancels and the 800 threads appear physically **tied to a post** while the rest of the string blows freely. The `phaseOffset` here applies that same idea to wave *phase*: full 0.4 phase shift everywhere, tapering to zero at the knot.

Now the two oscillators:

```metal
 586 │     float sCurve = sin(angle * SCURVE_FREQUENCY - currentTime * uniforms.sCurveSpeed + topEdgeTwist + phaseOffset);
 616 │     float fluidRipple = cos(angle * RIPPLE_FREQUENCY + currentTime * uniforms.rippleSpeed - topEdgeTwist * RIPPLE_TWIST_SCALE - phaseOffset);
```

**The S-curve** is the big structural wave. Dissect its phase term by term:

- `angle * 2.0` — two full peaks and valleys fit around the circle (the "S").
- `- currentTime * sCurveSpeed` — *subtracting* growing time slides the wave forward along the ring. This is the standard traveling-wave form: `sin(kx − ωt)`.
- `+ topEdgeTwist` — the per-layer spiral from above.
- `+ phaseOffset` — the corner-lock pin.

**The fluid ripple** is the texture layer, and every sign is deliberately opposed to the S-curve: higher spatial frequency (2.5), **`+ time`** so it travels *backward* against the main current (churning, turbulent feel), **`− twist`** so it spirals the *opposite* way through depth (a criss-cross woven look), and `− phaseOffset` so it still respects the knot. Using `cos` vs `sin` adds a further 90° offset between the layers.

```metal
 644 │     float rawOscillation = sCurve * SCURVE_BLEND + fluidRipple * RIPPLE_BLEND;
```

**Superposition** — physics' word for "just add the waves." Where both peak together you get dramatic crests; where they oppose, they cancel. This interference is why the motion never visibly repeats. The blend weights are a mixing console: 70% structure, 30% texture. (Try 0.3/0.7 once — pure boiling chaos — then come back.)

```metal
 671 │     float crestIsolationMask = smoothstep(CREST_DETECT_LOW, CREST_DETECT_HIGH, rawOscillation);
```

**Meet `smoothstep`, the most-used function in shader work.** `smoothstep(lo, hi, x)` returns 0 below `lo`, 1 above `hi`, and a perfectly smooth S-curve in between (no harsh edges, ever). Here it converts the raw wave (−1…1) into a mask that is 1.0 only near wave *crests* and 0.0 in the valleys — so later effects (hero pop, glow) can target "the top of the wave" specifically.

```metal
 704 │     float heroKineticBoost = 1.0 + (heroMask * HERO_KINETIC_BOOST * (1.0 - cornerLockMask) * crestIsolationMask);
```

**Chained masks — read it as a series of gates.** Start from a neutral 1.0 (no change), then add a boost only if: it's a hero line (`heroMask`) AND we're away from the knot (`1 − cornerLockMask`, otherwise the boost would tear the thread off its anchor) AND we're at a crest (`crestIsolationMask`). All conditions met → multiplier becomes 1.6, and hero crests visibly *leap* out of the wave body.

```metal
 729 │     float structuralDisplacement = (rawOscillation * heroKineticBoost) + WAVE_REST_OFFSET;
 758 │     float totalDisplacement = structuralDisplacement * uniforms.waveAmplitude;
```

- `WAVE_REST_OFFSET = 0.9` — a sine oscillates around zero, so half the wave would pinch *inward* past the base circle. Adding a DC offset keeps the whole wave "inflated," like tire pressure, so the ribbon never collapses at the troughs.
- `* waveAmplitude` — the master volume slider, spring-animated on the CPU between 0.36 and 0.55 (and slightly bouncy, remember). At this point we have our answer-in-progress: a scalar "how far should this point be displaced" — still direction-agnostic, not yet aimed at any part of the circle.

## Step 5.9 — Distributing the wave through the volume

> 📍 **File** `Shader.metal` · **Where** after the `totalDisplacement` line · **Annotated source** L760–934

```metal
 760 │     // ── 5. UNIFIED CORE / HOLLOW ─────────────────────────────────
 784 │     float layerDepth = pow(depthProgress, LAYER_DEPTH_POWER);
```

A depth curve with power **0.7** — note, *less than 1*, the opposite bend from the twist curve: it *lifts* mid-depth values (0.5^0.7 ≈ 0.62). Used as an amplitude multiplier it makes wave motion ramp in quickly from the back and stay strong through the front, rather than only the front layers moving.

```metal
 806 │     float bottomDisplacement = totalDisplacement * bottomMask * bottomEnergyPulse * layerDepth;
 827 │     float topLeftDisplacement = totalDisplacement * topLeftMask * topLeftEnergyPulse * layerDepth;
```

Everything converges. Each displacement channel = raw wave **×** where (directional mask) **×** how much right now (seesaw) **×** depth scaling. Four independent systems, composed by multiplication — this is the mask architecture paying off.

```metal
 853 │     float activeEnergySpread = bottomMask * bottomEnergyPulse + topLeftMask * topLeftEnergyPulse;
```

A combined "activity map": how energetic is this angular region right now, regardless of which wave is responsible. It drives many downstream effects (separation, alpha, the core cutout) so light and detail always follow the action.

```metal
 878 │     float volumetricCoreExpansion = sin(depthProgress * M_PI_F) * CORE_EXPANSION_STRENGTH * activeEnergySpread;
 900 │     float movementElasticity = 1.0 - cornerLockMask;
```

- `sin(depth * π)` maps depth to a **half-sine arch**: 0 at the back layer, 1 at the middle, 0 at the front. Multiplied into the radius, the *middle* of the stack inflates outward — the volume develops a hollow belly, like a breathing tube. Gated by `activeEnergySpread` so it only breathes where waves are active.
- `movementElasticity` is our knot inversion (0 at the anchor, 1 elsewhere), named for its role: it multiplies *every* movement term in the next line.

```metal
 931 │     float rawRadius = uniforms.radius
 932 │     - (bottomDisplacement  * movementElasticity)
 933 │     - (topLeftDisplacement * movementElasticity)
 934 │     - (volumetricCoreExpansion * movementElasticity);
```

**Grand Central Station.** The final polar answer: start from the perfect base circle (`radius` = 2.0), then *subtract* each displacement channel — the waves pinch the ribbon inward from the base ring. Every channel is multiplied by `movementElasticity`, so at the knot all three subtractions are ×0 and the radius is exactly the base value: pinned. Note the shader keeps a commented-out variant with `max(0.0, structuralDisplacement)` back in Step 5.8 — a stricter clamp that truncates outward-pushing waves; the shipped version allows them.

## Step 5.10 — Fake lighting: shadows from geometry

There are no lights in this scene. The "lighting" is derived entirely from *how deformed* the geometry is — a cheap, convincing trick.

> 📍 **File** `Shader.metal` · **Where** after the `rawRadius` calculation · **Annotated source** L936–1064

```metal
 936 │     // ── 6. SHADOW ────────────────────────────────────────────────
 965 │     float pinchIntensity = clamp((uniforms.radius - rawRadius) / uniforms.radius, 0.0, 1.0);
```

How far has this point been pulled inward from the rest circle, as a 0–1 percentage? Dividing by the base radius makes it resolution-independent; `clamp` ignores outward bulges (negative values) and caps at 1.

```metal
 988 │     float shadowStrength = pow(pinchIntensity, SHADOW_DEPTH_POWER) * SHADOW_STRENGTH_SCALE;
```

Pseudo-ambient-occlusion: deep pinches get dark. The power of 1.5 keeps gentle undulations shadow-free and reserves darkness for the deepest dents; ×0.8 caps the maximum darkness.

```metal
1012 │     float y_pre = sin(angle) * max(SHADOW_BASE_RADIUS_MIN, rawRadius);
1040 │     float bottomWeightShade = clamp(-y_pre * pinchIntensity * UNDERBEND_SHADOW_SCALE, 0.0, 1.0);
1064 │     float totalShadow = shadowStrength + bottomWeightShade;
```

- `y_pre` — a *preview* of the vertex's vertical position (the real one comes later), with a `max` floor so a collapsed radius can't produce garbage.
- `bottomWeightShade` — gravity shading: `-y_pre` is positive only in the *bottom half* of the ring, and multiplying by `pinchIntensity` ties the darkness to active deformation. Undersides of folds get heavier, exactly like real fabric. The clamp kills the negative (top-half) values.
- Add both shadow sources; where a pinch happens on an underside, they stack for extra contrast.

## Step 5.11 — Fiber decimation: randomness without randomness

A solid mass of 800 threads looks heavy. We want visible *gaps* — individual fibers. But shaders have no `random()`; worse, any randomness must give the *same* answer for the same thread every frame, or the image would boil with flicker. Solution: a **hash function**.

> 📍 **File** `Shader.metal` · **Where** after the `totalShadow` line · **Annotated source** L1066–1117

```metal
1066 │     // ── 7. VOID THREADS ──────────────────────────────────────────
1094 │     float fiberSeed = fract(sin(float(instanceID) * FIBER_HASH_SEED) * FIBER_HASH_SCALE);
1117 │     float fiberRenderGate = step(FIBER_CULL_THRESHOLD, fiberSeed);
```

- The classic one-liner shader hash: take the instance ID, run it through `sin` with a big awkward seed (78.233), multiply by a huge constant (43758.5453), and keep only the fractional part with `fract`. The result *looks* random and uniform in 0–1, but is **deterministic** — thread #412 gets the same seed on every frame, forever. No flicker.
- `step(edge, x)` returns 0.0 if `x < edge`, else 1.0 — a hard binary gate. Note the direction carefully: threads whose gate is **1.0 get culled** at the very end of the shader (Step 5.13 sets their alpha to 0 when `fiberRenderGate > 0.5`). With the threshold at 0.75, only seeds ≥ 0.75 trigger the gate — so ~25% of threads become invisible "void" fibers and ~75% survive as rendered silk. In general, the culled fraction is `1 − threshold`. Those scattered gaps are what make the volume read as individual fibers instead of a solid mass.

## Step 5.12 — Positioning: from radius to screen

> 📍 **File** `Shader.metal` · **Where** after the `fiberRenderGate` line · **Annotated source** L1119–1292

```metal
1119 │     // ── 8. POSITIONING ───────────────────────────────────────────
1147 │     float currentRadius = max(MIN_RADIUS, rawRadius);
1169 │     float effectiveSpread = max(BASE_THICKNESS, activeEnergySpread);
1198 │     currentRadius -= (depthProgress - 0.5) * SILK_SEPARATION_SCALE * effectiveSpread;
```

- First safety clamp: the wave math may (rarely) drive `rawRadius` to zero or negative; a vertex would then teleport through the center and appear mirrored on the far side, flickering. `max(MIN_RADIUS, …)` installs a hard floor.
- **Silk separation** — spread the 800 layers apart radially so they read as distinct threads. `(depthProgress − 0.5)` centers the spread: back layers get −0.5 (pushed outward, since we subtract), front layers +0.5 (pulled inward), middle stays on the true path. Scaled by activity so quiet zones converge into a tight band and active zones burst apart — but with a floor (`BASE_THICKNESS`): if separation collapsed fully to zero in quiet zones, all 800 rings would compute identical radii and the volume would degenerate into one aliased 1-pixel line.

```metal
1219 │     float thicknessOffset = (edgeSide == 0) ? -THREAD_THICKNESS : THREAD_THICKNESS;
1220 │     // Apply the offset to the final radius
1221 │     currentRadius += thicknessOffset;
```

**The `edgeSide` bit from Step 5.4 finally pays off.** Inner-edge vertices step slightly inward, outer-edge slightly outward — extruding the infinitely thin mathematical curve into a band 0.011 units wide. This is why we draw triangle strips instead of lines: real thickness, and (soon) real anti-aliasing.

```metal
1244 │     float x = cos(angle) * currentRadius;
1264 │     float y = sin(angle) * currentRadius;
1292 │     out.position = uniforms.mvpMatrix * float4(x, y, 0.0, 1.0);
```

Polar → Cartesian, the payoff of the whole architecture: two multiplications. Then promote to a 4D **homogeneous coordinate** — `z = 0` (all "depth" in this project is procedural: radius offsets, alpha, color — no actual z displacement), `w = 1` (required for the matrix's translation column to apply) — and multiply by the camera matrix from Part 4. The result is clip-space; the GPU takes it from here.

## Step 5.13 — Color, alpha, and the final composite

The longest stage, but every line reuses machinery you already know.

> 📍 **File** `Shader.metal` · **Where** after `out.position = …;` — these blocks run to the end of the vertex function, closing it with `return out; }` · **Annotated source** L1294–1769

```metal
1294 │     // ── 9. COLOR & ALPHA ─────────────────────────────────────────
1318 │     float centerFade = sin(depthProgress * M_PI_F);
1348 │     float coreAlphaGate = max(0.0, 1.0 - (pow(centerFade, ALPHA_GATE_FADE_POWER) * (activeEnergySpread * ALPHA_GATE_SPREAD_SCALE)));
```

The half-sine arch again (peaks mid-stack). Raised to the 4th power it becomes a sharp bump isolating the innermost layers; scaled by activity and *subtracted from 1*, it produces a gate that **hollows out the middle of the volume during energetic moments** — the ribbon dissolves at its core exactly when it moves hardest, keeping it airy instead of massive.

```metal
1374 │     float3 baseColor = mix(COLOR_DEEP_BLUE, COLOR_ELECTRIC_CYAN, pow(depthProgress, COLOR_CYAN_POWER));
1398 │     baseColor = mix(baseColor, COLOR_PURPLE, bottomMask * bottomEnergyPulse * PURPLE_BLEND_STRENGTH);
```

- `mix(a, b, t)` is linear interpolation — the color workhorse. Blending on `pow(depth, 2)` instead of raw depth keeps most of the volume in deep blue and lets electric cyan *pop* only on the front-most layers, mimicking light attenuating through a dense material.
- Second `mix` injects purple, gated by the bottom mask × bottom energy: the base of the ring blushes purple **only while the bottom wave is surging**. Color follows energy.

```metal
1431 │     float3 litColor = mix(baseColor - totalShadow * COLOR_SHADOW_NAVY, baseColor, SHADOW_RETAIN_BLEND);
```

Apply the shadows — but never with black, which deadens color. We subtract a *navy-tinted* amount (shadows stay in the blue family, like real ambient occlusion), then `mix` back 30% of the unshadowed color as a safety valve so even the deepest folds keep visible hue.

```metal
1460 │     float glow = (max(0.0, bottomDisplacement) + max(0.0, topLeftDisplacement)) * KINETIC_GLOW_SCALE;
1488 │     glow += heroMask * HERO_GLOW_BOOST;
```

Emission comes from *motion*: harvest the positive (outward) part of each displacement channel — light flares exactly where the wave physically peaks. Then heroes get a constant +0.8 so they stay luminous even in quiet moments.

```metal
1518 │     float totalVolumeAlpha = mix(ALPHA_BACK_MIN, ALPHA_FRONT_MAX, depthProgress) + (activeEnergySpread * ALPHA_SPREAD_BOOST);
1547 │     float finalAlpha = totalVolumeAlpha * coreAlphaGate;
```

The base transparency gradient: ghostly 0.05 at the back → 0.35 at the front, plus an activity bonus (excited zones turn more solid). Multiplying by the core gate applies the hollow-out. These low alphas are deliberate — the volume look comes from *many faint layers* accumulating through the blending we configured in Step 4.4.

```metal
1576 │     float depthMask = smoothstep(BACKCLIP_DEPTH_LOW, BACKCLIP_DEPTH_HIGH, depthProgress);
1603 │     float sideMask = smoothstep(BACKCLIP_SIDE_LOW, BACKCLIP_SIDE_HIGH, y);
1636 │     float backClip = mix(1.0, depthMask, sideMask);
1659 │     finalAlpha *= mix(backClip, 1.0, heroMask);
```

The **back-clip vignette** — remove this block and the rear circle stays fully visible at all times, flattening the depth illusion. `depthMask` fades out the back half of the stack; `sideMask` measures vertical position. The `mix(1.0, depthMask, sideMask)` composition is subtle and elegant: near the vertical center (`sideMask` = 0) the result is locked to 1.0 — no clipping, the heart of the image stays sharp; toward the top edge (`sideMask` = 1) the depth fade takes full effect. The result is a curved, lens-like visibility volume instead of a flat cutting plane. Heroes override it entirely (`mix(backClip, 1.0, heroMask)`) — the focal threads must never be swallowed by the vignette.

```metal
1686 │     finalAlpha = mix(finalAlpha, 1.0, heroMask);
1713 │     if (fiberRenderGate > 0.5) { finalAlpha = 0.0; }
```

- Heroes are forced fully opaque — regardless of depth fades, hollow cores, or anything else. Note the pattern: *late-stage overrides via `mix(value, override, mask)`* let you add exceptions without touching the complex logic above.
- The fiber cull from Step 5.11 executes: gated threads have their alpha killed. Why `alpha = 0` instead of `discard_fragment()`? Discard creates harsh aliased edges on translucent geometry; zero alpha lets the blender fade the thread out cleanly. (And why is this near the end? All the math still ran — but GPUs execute both sides of most branches anyway; clarity beats micro-optimization here.)

```metal
1736 │     out.edgeDistance = (edgeSide == 0) ? -1.0 : 1.0;
1767 │     out.color = float4(litColor * (1.0 + glow), max(0.0, finalAlpha));
1768 │     return out;
1769 │ }
```

- `edgeDistance` — tag inner-edge vertices −1, outer +1. We do nothing else with it *here*; the magic happens in the rasterizer: as it fills each triangle, it interpolates this value, so a pixel on the ribbon's center spine automatically receives 0.0 and pixels approach ±1 at the edges. We just built a free 1-D **signed distance field** for the fragment shader.
- Final color: multiplying by `(1.0 + glow)` scales quiet threads by 1.0 (untouched) and active ones above 1.0 — and, critically, the *material's own hue* dictates the glow color (cyan threads flare cyan). The `max(0.0, finalAlpha)` is one last seatbelt — negative alpha reaching the compositor causes serious artifacts.

## Step 5.14 — The fragment shader: 4 lines of anti-aliasing

> 📍 **File** `Shader.metal` · **Where** bottom of the file, after the vertex function's closing `}` · **Annotated source** L1771–1786

```metal
1771 │ fragment float4 fragmentWaveEnergy(VertexOut in [[stage_in]]) {
     │     // -1.0 (inner) and 1.0 (outer) both become 1.0; the center spine is 0.0
1775 │     float distanceFromCenter = abs(in.edgeDistance);
     │
     │     // Fade opacity to 0 as the pixel approaches the ribbon's edge.
     │     // Raise 0.5 (e.g. 0.8) for sharp glassy edges; lower it for misty neon.
1782 │     float softEdgeFade = 1.0 - smoothstep(0.5, 1.0, distanceFromCenter);
     │
1785 │     return float4(in.color.rgb, in.color.a * softEdgeFade);
1786 │ }
```

- `[[stage_in]]` — receive the rasterizer-interpolated `VertexOut`. All the heavy lifting happened per-vertex; per-pixel we do almost nothing (this is the right way around — there are far more pixels than vertices).
- `abs(edgeDistance)` folds the −1…+1 tag into "0 at spine, 1 at edge."
- The `smoothstep` fade keeps the inner 50% of the ribbon fully opaque and rolls opacity smoothly off to zero at the edges. Result: mathematically perfect edge feathering that completely hides the hard polygon edges of the triangle strip — anti-aliasing without MSAA, and the source of the "silk" softness.

> **✅ Checkpoint** — the shader is done. Build and run: you should see the full silk animation over the placeholder `ContentView`. If you see black, jump to Part 7.2.

## Step 5.15 — The shader at a glance (quick reference)

Bookmark this section. When you come back to this project in six months, start here.

**Data flow through the vertex shader:**

```
vertexID, instanceID, uniforms.time
      │  (5.4 decode)
      ▼
angle · depthProgress · edgeSide · currentTime
      │
      ├─ 5.5  heroMask ────────────────────────────────┐
      ├─ 5.6  bottomMask, topLeftMask ──────────┐      │
      ├─ 5.7  bottom/topLeftEnergyPulse ────────┤      │
      └─ 5.8  sCurve + fluidRipple              │      │
              → rawOscillation                  │      │
              → totalDisplacement ──────────────┤      │
                                                ▼      │
      5.9   bottomDisplacement, topLeftDisplacement,   │
            activeEnergySpread, volumetricCoreExpansion│
                    │                                  │
                    ▼                                  │
            rawRadius  (base radius − displacements)   │
                    │                                  │
      ┌─────────────┼──────────────────┐               │
      ▼             ▼                  ▼               │
 5.10 shadows   5.12 currentRadius   5.13 color/alpha ◀┘
 (totalShadow)  (+silk separation,   (gradient, purple,
                 +thickness)          glow, gates, clips)
                    │                      │
                    ▼                      ▼
              out.position            out.color
                       └──── rasterizer ────┘
                               │
                  5.14 fragment: edge feather → screen
```

**Variable glossary** (in order of appearance):

| Variable | Step | Meaning |
|---|---|---|
| `angle` | 5.4 | Position around the circle, radians 0–2π |
| `depthProgress` | 5.4 | Layer depth: 0.0 = back ring, 1.0 = front ring |
| `edgeSide` | 5.4 | 0 = inner edge of ribbon, 1 = outer edge |
| `heroMask` | 5.5 | 1.0 on the three VIP threads, else 0.0 |
| `heroPinch` | 5.6 | Mask sharpness, softened for hero lines |
| `bottomMask`, `topLeftMask` | 5.6 | Directional spotlights confining the two waves |
| `bottomEnergyPulse`, `topLeftEnergyPulse` | 5.7 | Current seesaw power of each wave zone (0…~1.1) |
| `topEdgeTwist` | 5.8 | Per-layer phase spiral (the "3D-ness") |
| `cornerLockMask` | 5.8 | 1.0 at the bottom-left knot, else 0.0 |
| `phaseOffset` | 5.8 | Phase shift that freezes wave flow at the knot |
| `sCurve`, `fluidRipple` | 5.8 | The structural wave and the counter-flowing texture wave |
| `rawOscillation` | 5.8 | Their 70/30 superposition, ≈ −1…1 |
| `crestIsolationMask` | 5.8 | 1.0 near wave crests, 0.0 in valleys |
| `heroKineticBoost` | 5.8 | 1.0 normally; up to 1.6 on hero crests |
| `totalDisplacement` | 5.8 | Scalar wave height after amplitude scaling |
| `layerDepth` | 5.9 | Depth-based amplitude curve (`pow(depth, 0.7)`) |
| `bottomDisplacement`, `topLeftDisplacement` | 5.9 | Final per-zone displacement (wave × mask × seesaw × depth) |
| `activeEnergySpread` | 5.9 | Combined "how active is this region" map |
| `volumetricCoreExpansion` | 5.9 | Mid-stack breathing inflation |
| `movementElasticity` | 5.9 | `1 − cornerLockMask`: 0 at the knot, 1 elsewhere |
| `rawRadius` | 5.9 | Final polar radius before safety clamps |
| `pinchIntensity` | 5.10 | 0–1: how far pulled in from the rest circle |
| `shadowStrength`, `bottomWeightShade`, `totalShadow` | 5.10 | Fake ambient occlusion + gravity shading |
| `fiberSeed` | 5.11 | Deterministic per-thread pseudo-random 0–1 |
| `fiberRenderGate` | 5.11 | 1.0 = this thread gets culled (~25% of threads) |
| `currentRadius` | 5.12 | Safe radius + silk separation + thickness extrusion |
| `x`, `y`, `out.position` | 5.12 | Cartesian coords → clip space via MVP |
| `centerFade` | 5.13 | Half-sine arch peaking mid-stack |
| `coreAlphaGate` | 5.13 | Hollow-core cutout during high energy |
| `baseColor`, `litColor` | 5.13 | Blue→cyan gradient (+purple); then shadowed |
| `glow` | 5.13 | Motion-driven emission + hero boost |
| `totalVolumeAlpha`, `finalAlpha` | 5.13 | Depth-graded opacity through all gates/overrides |
| `out.edgeDistance` | 5.13 | ±1 edge tag → interpolates to an SDF for AA |
| `softEdgeFade` | 5.14 | Fragment-side edge feathering |

## Step 5.16 — Final wiring: the real ContentView

One last edit and the project is complete. Replace the placeholder from Part 2. Shown as a diff so the change is obvious (deleted lines `-`, added lines `+` — most viewers shade them red/green; the clean copyable version is in Part 6.2):

> 📍 **File** `ContentView.swift` · **Where** replace the entire body of the struct · **Annotated source** L1–33

```diff
 import SwiftUI

 struct ContentView: View {
-    var body: some View {
-        Text("Metal coming soon…")
-    }
-}
+    @State private var waveFreq: ClosedRange<Float> = 1.0...1.8
+    @State private var waveAmp: ClosedRange<Float> = 0.36...0.55
+    @State private var pinchSharp: ClosedRange<Float> = 3.5...4.0
+    @State private var energy: ClosedRange<Float> = -0.9...0.9
+
+    var body: some View {
+        ZStack {
+            GeometryReader { proxy in
+                return WaveEnergyView(
+                    frequencyRange: waveFreq,
+                    amplitudeRange: waveAmp,
+                    pinchRange: pinchSharp,
+                    energyRange: energy,
+                    radius: 2.0
+                )
+                .frame(width: proxy.size.width, height: proxy.size.height)
+            }
+
+            Text("Hello World!")
+                .font(.system(size: 50, weight: .bold, design: .rounded))
+                .foregroundStyle(Color.white)
+        }.ignoresSafeArea()
+    }
+}
```

The resulting file, exactly as it looks in Xcode:

```swift
   1 │ import SwiftUI
   2 │
   3 │ struct ContentView: View {
   4 │     @State private var waveFreq: ClosedRange<Float> = 1.0...1.8
   5 │     @State private var waveAmp: ClosedRange<Float> = 0.36...0.55
   6 │     @State private var pinchSharp: ClosedRange<Float> = 3.5...4.0
   7 │     @State private var energy: ClosedRange<Float> = -0.9...0.9
   8 │
   9 │     var body: some View {
  10 │         ZStack {
  11 │             GeometryReader { proxy in
  12 │                 return WaveEnergyView(
  13 │                     frequencyRange: waveFreq,
  14 │                     amplitudeRange: waveAmp,
  15 │                     pinchRange: pinchSharp,
  16 │                     energyRange: energy,
  17 │                     radius: 2.0
  18 │                 )
  19 │                 .frame(width: proxy.size.width , height: proxy.size.height)
  20 │             }
  21 │
  22 │             Text("Hello World!")
  23 │                 .font(.system(size: 50, weight: .bold, design: .rounded))
  24 │                 .foregroundStyle(Color.white)
  25 │         }.ignoresSafeArea()
  26 │     }
  27 │ }
     │
  30 │ #Preview {
  31 │     ContentView()
  32 │ }
```

- The four `@State` ranges are the live tuning knobs. Because `updateRenderer` (Step 3.5) only rewrites spring *bounds*, changing any of these at runtime (say, from a settings panel) glides the animation to its new personality — no snap, no restart.
- `GeometryReader` + `.frame` sizes the Metal view to fill all available space; `.ignoresSafeArea()` lets it bleed under notches and window chrome.
- The `Text` in the `ZStack` is the proof of the transparency plumbing from Step 3.4: ordinary SwiftUI content composites *with* the Metal layer. Put the text before the `GeometryReader` and it renders behind the silk instead.

> **✅ Checkpoint** — the finished product: rippling silk threads with "Hello World!" composited on top. Congratulations — everything from here on is reference material.

---

# Part 6 — The Complete Project

The full, final source of every file — **clean and copy-paste ready** (no gutter numbers). The shader listing below is the compact reference version — the annotated build-up is Part 5.

## 6.1 WaveEnergyApp.swift

```swift
import SwiftUI

@main
struct Shader_V1App: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
```

## 6.2 ContentView.swift

```swift
import SwiftUI

struct ContentView: View {
    @State private var waveFreq: ClosedRange<Float> = 1.0...1.8
    @State private var waveAmp: ClosedRange<Float> = 0.36...0.55
    @State private var pinchSharp: ClosedRange<Float> = 3.5...4.0
    @State private var energy: ClosedRange<Float> = -0.9...0.9

    var body: some View {
        ZStack {
            GeometryReader { proxy in
                return WaveEnergyView(
                    frequencyRange: waveFreq,
                    amplitudeRange: waveAmp,
                    pinchRange: pinchSharp,
                    energyRange: energy,
                    radius: 2.0
                )
                .frame(width: proxy.size.width, height: proxy.size.height)
            }

            Text("Hello World!")
                .font(.system(size: 50, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white)
        }.ignoresSafeArea()
    }
}

#Preview {
    ContentView()
}
```

## 6.3 WaveEnergyView.swift

```swift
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
    func updateNSView(_ nsView: MTKView, context: Context) {
        updateRenderer(view: nsView, context: context)
    }
#else
    func makeUIView(context: Context) -> MTKView {
        setupMetalView(context: context)
    }
    func updateUIView(_ uiView: MTKView, context: Context) {
        updateRenderer(view: uiView, context: context)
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
```

## 6.4 WaveEnergyRenderer.swift

```swift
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

        // Hooke's Law spring physics (see Part 4.2 for the worked example)
        let distanceToTarget = target - current
        let springForce = distanceToTarget * tension
        let dampingForce = velocity * friction
        let acceleration = springForce - dampingForce
        velocity += acceleration * deltaTime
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
        frequency.update(currentTime: currentTime, deltaTime: deltaTime, tension: 80.0, friction: 17.8)
        amplitude.update(currentTime: currentTime, deltaTime: deltaTime, tension: 40.0, friction: 8.0)
        pinch.update(currentTime: currentTime, deltaTime: deltaTime, tension: 10.0, friction: 6.3)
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
        renderEncoder.drawPrimitives(type: .triangleStrip,
                                     vertexStart: 0,
                                     vertexCount: Int(uniforms.segments * 2),
                                     instanceCount: Int(uniforms.columns))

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
```

## 6.5 Shader.metal (compact reference)

```metal
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float4 color;
    float  edgeDistance;
};

struct Uniforms {
    float4x4 mvpMatrix;
    uint     columns;
    uint     segments;
    float    time;

    float    baseFrequency;
    float    waveAmplitude;
    float    pinchSharpness;
    float    energyBalance;

    float    sCurveSpeed;
    float    rippleSpeed;

    float    radius;
};

vertex VertexOut vertexWaveEnergy(
                                  uint vertexID   [[vertex_id]],
                                  uint instanceID [[instance_id]],
                                  constant Uniforms &uniforms [[buffer(1)]])
{
    VertexOut out;

    // ── CONFIGURATION & CONSTANTS ────────────────────────────────
    constexpr float HERO_MID75_NORM          = 0.75;
    constexpr float HERO_MID50_NORM          = 0.50;
    constexpr float HERO_PINCH_REDUCTION     = 1.5;
    constexpr float HERO_PINCH_MIN           = 1.5;
    constexpr float BOTTOM_MASK_ANGLE        = M_PI_F * 1.5;
    constexpr float TOP_LEFT_MASK_ANGLE      = 2.35619;
    constexpr float SEESAW_SWING             = 0.6;
    constexpr float SEESAW_BIAS              = 0.5;
    constexpr float EDGE_TWIST_POWER         = 2.0;
    constexpr float EDGE_TWIST_STRENGTH      = 3.5;
    constexpr float SCURVE_FREQUENCY         = 2.0;
    constexpr float RIPPLE_FREQUENCY         = 2.5;
    constexpr float RIPPLE_TWIST_SCALE       = 1.2;
    constexpr float SCURVE_BLEND             = 0.7;
    constexpr float RIPPLE_BLEND             = 0.3;
    constexpr float WAVE_REST_OFFSET         = 0.9;
    constexpr float HERO_KINETIC_BOOST       = 0.6;
    constexpr float CREST_DETECT_LOW         = 0.0;
    constexpr float CREST_DETECT_HIGH        = 0.5;
    constexpr float CORNER_LOCK_ANGLE        = 3.4;
    constexpr float CORNER_LOCK_SHARPNESS    = 18.0;
    constexpr float PHASE_OFFSET_STRENGTH    = 0.4;
    constexpr float LAYER_DEPTH_POWER        = 0.7;
    constexpr float CORE_EXPANSION_STRENGTH  = 0.20;
    constexpr float SILK_SEPARATION_SCALE    = 0.02;
    constexpr float BASE_THICKNESS           = 0.015;
    constexpr float THREAD_THICKNESS         = 0.0055;
    constexpr float SHADOW_STRENGTH_SCALE    = 0.8;
    constexpr float SHADOW_DEPTH_POWER       = 1.5;
    constexpr float UNDERBEND_SHADOW_SCALE   = 0.4;
    constexpr float SHADOW_BASE_RADIUS_MIN   = 0.05;
    constexpr float FIBER_HASH_SEED          = 78.233;
    constexpr float FIBER_HASH_SCALE         = 43758.5453;
    constexpr float FIBER_CULL_THRESHOLD     = 0.75;
    constexpr float ALPHA_BACK_MIN           = 0.05;
    constexpr float ALPHA_FRONT_MAX          = 0.35;
    constexpr float ALPHA_SPREAD_BOOST       = 0.15;
    constexpr float ALPHA_GATE_FADE_POWER    = 4.0;
    constexpr float ALPHA_GATE_SPREAD_SCALE  = 0.5;
    constexpr float BACKCLIP_DEPTH_LOW       = 0.0;
    constexpr float BACKCLIP_DEPTH_HIGH      = 0.5;
    constexpr float BACKCLIP_SIDE_LOW        = -0.2;
    constexpr float BACKCLIP_SIDE_HIGH       = 0.2;
    constexpr float3 COLOR_PURPLE            = float3(0.45, 0.00, 0.80);
    constexpr float3 COLOR_DEEP_BLUE         = float3(0.00, 0.10, 0.60);
    constexpr float3 COLOR_ELECTRIC_CYAN     = float3(0.00, 0.95, 1.00);
    constexpr float3 COLOR_SHADOW_NAVY       = float3(0.00, 0.02, 0.10);
    constexpr float  COLOR_CYAN_POWER        = 2.0;
    constexpr float  PURPLE_BLEND_STRENGTH   = 0.8;
    constexpr float  SHADOW_RETAIN_BLEND     = 0.3;
    constexpr float KINETIC_GLOW_SCALE       = 0.4;
    constexpr float HERO_GLOW_BOOST          = 0.8;
    constexpr float MIN_RADIUS               = 0.05;

    // ── Basics ──────────────────────────────────────────────────
    uint realSegmentID = vertexID / 2;
    uint edgeSide = vertexID % 2;
    float vertexRatio = float(realSegmentID) / max(1.0, float(uniforms.segments - 1));
    float angle = vertexRatio * (2.0 * M_PI_F);
    float depthProgress = float(instanceID) / max(1.0, float(uniforms.columns - 1));
    float currentTime = uniforms.time;

    // ── 1. HERO LINE SELECTION ───────────────────────────────────
    uint heroLineIndex = uniforms.columns - 1;
    uint midLine75 = uint(float(uniforms.columns - 1) * HERO_MID75_NORM);
    uint midLine50 = uint(float(uniforms.columns - 1) * HERO_MID50_NORM);
    float heroMask = ((instanceID == heroLineIndex) ||
                      (instanceID == midLine75) ||
                      (instanceID == midLine50)) ? 1.0 : 0.0;

    // ── 2. ASYMMETRICAL MASKS ────────────────────────────────────
    float heroPinch = max(HERO_PINCH_MIN, uniforms.pinchSharpness - (heroMask * HERO_PINCH_REDUCTION));
    float bottomMask = pow(max(0.0, cos(angle - BOTTOM_MASK_ANGLE)), heroPinch);
    float topLeftMask = pow(max(0.0, cos(angle - TOP_LEFT_MASK_ANGLE)), heroPinch);

    // ── 3. ENERGY SEESAW ─────────────────────────────────────────
    float energyShift = uniforms.energyBalance;
    float bottomEnergyPulse = max(0.0, energyShift * SEESAW_SWING + SEESAW_BIAS);
    float topLeftEnergyPulse = max(0.0, -energyShift * SEESAW_SWING + SEESAW_BIAS);

    // ── 4. WAVE GENERATION & CORNER LOCK ────────────────────────
    float topEdgeTwist = pow(depthProgress, EDGE_TWIST_POWER) * EDGE_TWIST_STRENGTH;
    float cornerLockMask = pow(max(0.0, cos(angle - CORNER_LOCK_ANGLE)), CORNER_LOCK_SHARPNESS);
    float phaseOffset = PHASE_OFFSET_STRENGTH * (1.0 - cornerLockMask);
    float sCurve = sin(angle * SCURVE_FREQUENCY - currentTime * uniforms.sCurveSpeed + topEdgeTwist + phaseOffset);
    float fluidRipple = cos(angle * RIPPLE_FREQUENCY + currentTime * uniforms.rippleSpeed - topEdgeTwist * RIPPLE_TWIST_SCALE - phaseOffset);
    float rawOscillation = sCurve * SCURVE_BLEND + fluidRipple * RIPPLE_BLEND;
    float crestIsolationMask = smoothstep(CREST_DETECT_LOW, CREST_DETECT_HIGH, rawOscillation);
    float heroKineticBoost = 1.0 + (heroMask * HERO_KINETIC_BOOST * (1.0 - cornerLockMask) * crestIsolationMask);
    float structuralDisplacement = (rawOscillation * heroKineticBoost) + WAVE_REST_OFFSET;
    float totalDisplacement = structuralDisplacement * uniforms.waveAmplitude;

    // ── 5. UNIFIED CORE / HOLLOW ─────────────────────────────────
    float layerDepth = pow(depthProgress, LAYER_DEPTH_POWER);
    float bottomDisplacement = totalDisplacement * bottomMask * bottomEnergyPulse * layerDepth;
    float topLeftDisplacement = totalDisplacement * topLeftMask * topLeftEnergyPulse * layerDepth;
    float activeEnergySpread = bottomMask * bottomEnergyPulse + topLeftMask * topLeftEnergyPulse;
    float volumetricCoreExpansion = sin(depthProgress * M_PI_F) * CORE_EXPANSION_STRENGTH * activeEnergySpread;
    float movementElasticity = 1.0 - cornerLockMask;
    float rawRadius = uniforms.radius
    - (bottomDisplacement  * movementElasticity)
    - (topLeftDisplacement * movementElasticity)
    - (volumetricCoreExpansion * movementElasticity);

    // ── 6. SHADOW ────────────────────────────────────────────────
    float pinchIntensity = clamp((uniforms.radius - rawRadius) / uniforms.radius, 0.0, 1.0);
    float shadowStrength = pow(pinchIntensity, SHADOW_DEPTH_POWER) * SHADOW_STRENGTH_SCALE;
    float y_pre = sin(angle) * max(SHADOW_BASE_RADIUS_MIN, rawRadius);
    float bottomWeightShade = clamp(-y_pre * pinchIntensity * UNDERBEND_SHADOW_SCALE, 0.0, 1.0);
    float totalShadow = shadowStrength + bottomWeightShade;

    // ── 7. VOID THREADS ──────────────────────────────────────────
    float fiberSeed = fract(sin(float(instanceID) * FIBER_HASH_SEED) * FIBER_HASH_SCALE);
    float fiberRenderGate = step(FIBER_CULL_THRESHOLD, fiberSeed);

    // ── 8. POSITIONING ───────────────────────────────────────────
    float currentRadius = max(MIN_RADIUS, rawRadius);
    float effectiveSpread = max(BASE_THICKNESS, activeEnergySpread);
    currentRadius -= (depthProgress - 0.5) * SILK_SEPARATION_SCALE * effectiveSpread;

    float thicknessOffset = (edgeSide == 0) ? -THREAD_THICKNESS : THREAD_THICKNESS;
    currentRadius += thicknessOffset;

    float x = cos(angle) * currentRadius;
    float y = sin(angle) * currentRadius;
    out.position = uniforms.mvpMatrix * float4(x, y, 0.0, 1.0);

    // ── 9. COLOR & ALPHA ─────────────────────────────────────────
    float centerFade = sin(depthProgress * M_PI_F);
    float coreAlphaGate = max(0.0, 1.0 - (pow(centerFade, ALPHA_GATE_FADE_POWER) * (activeEnergySpread * ALPHA_GATE_SPREAD_SCALE)));

    float3 baseColor = mix(COLOR_DEEP_BLUE, COLOR_ELECTRIC_CYAN, pow(depthProgress, COLOR_CYAN_POWER));
    baseColor = mix(baseColor, COLOR_PURPLE, bottomMask * bottomEnergyPulse * PURPLE_BLEND_STRENGTH);

    float3 litColor = mix(baseColor - totalShadow * COLOR_SHADOW_NAVY, baseColor, SHADOW_RETAIN_BLEND);

    float glow = (max(0.0, bottomDisplacement) + max(0.0, topLeftDisplacement)) * KINETIC_GLOW_SCALE;
    glow += heroMask * HERO_GLOW_BOOST;

    float totalVolumeAlpha = mix(ALPHA_BACK_MIN, ALPHA_FRONT_MAX, depthProgress) + (activeEnergySpread * ALPHA_SPREAD_BOOST);
    float finalAlpha = totalVolumeAlpha * coreAlphaGate;

    float depthMask = smoothstep(BACKCLIP_DEPTH_LOW, BACKCLIP_DEPTH_HIGH, depthProgress);
    float sideMask = smoothstep(BACKCLIP_SIDE_LOW, BACKCLIP_SIDE_HIGH, y);
    float backClip = mix(1.0, depthMask, sideMask);
    finalAlpha *= mix(backClip, 1.0, heroMask);

    finalAlpha = mix(finalAlpha, 1.0, heroMask);

    if (fiberRenderGate > 0.5) { finalAlpha = 0.0; }

    out.edgeDistance = (edgeSide == 0) ? -1.0 : 1.0;
    out.color = float4(litColor * (1.0 + glow), max(0.0, finalAlpha));
    return out;
}

fragment float4 fragmentWaveEnergy(VertexOut in [[stage_in]]) {
    float distanceFromCenter = abs(in.edgeDistance);
    float softEdgeFade = 1.0 - smoothstep(0.5, 1.0, distanceFromCenter);
    return float4(in.color.rgb, in.color.a * softEdgeFade);
}
```

---

# Part 7 — Experiments & Troubleshooting

## 7.1 Experiments (in rough order of fun)

Learning a shader means *breaking* it. Change one constant, predict the result, run, compare:

1. **`FIBER_CULL_THRESHOLD` 0.75 → 0.2** — culled fraction is `1 − threshold`, so this voids 80% of threads: a sparse, skeletal look. Try 0.99 for a dense solid mass.
2. **`THREAD_THICKNESS` 0.0055 → 0.02** — chunky ropes instead of silk.
3. **Swap `SCURVE_BLEND`/`RIPPLE_BLEND` to 0.3/0.7** — texture dominates structure: boiling chaos.
4. **`CORNER_LOCK_SHARPNESS` 18 → 2** — the knot smears into a broad calm zone; the "tied string" illusion dissolves.
5. **`EDGE_TWIST_STRENGTH` 3.5 → 0** — kill the spiral. Notice how flat everything suddenly reads: this is how much work one line was doing.
6. **Colors** — try `COLOR_DEEP_BLUE = float3(0.4, 0.0, 0.1)` and `COLOR_ELECTRIC_CYAN = float3(1.0, 0.6, 0.0)` for fire.
7. **Amplitude spring friction 8.0 → 20.0** in the renderer — the bounce disappears; feel how the motion goes dull.
8. **`columns: 800 → 100`** in `draw(in:)` — watch the volume thin out; also a good perf experiment.
9. **Add a fourth hero line** — declare `midLine25`, add it to the `heroMask` OR-chain.
10. **Animate a constant** — promote e.g. `EDGE_TWIST_STRENGTH` into `Uniforms` (both sides!) and drive it with a fifth `SpringAnimation`.

## 7.2 Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Black screen, no errors | Shader function name typo | Strings in `makeFunction(name:)` must exactly match `vertexWaveEnergy` / `fragmentWaveEnergy` |
| Black screen or vanishing geometry | `NaN` from division by zero | Check every division has a `max()` guard; check `columns`/`segments` ≥ 2 |
| Colors/values look scrambled or animation "explodes" | Swift & Metal `Uniforms` structs out of sync | Compare field-by-field: same order, same types, matrix first |
| Everything opaque, no volume | Blending not enabled | Verify the six blend-factor lines in `setupPipeline` |
| Solid dark background instead of SwiftUI content behind | Opacity flags | `isOpaque = false` (+ `backgroundColor = .clear` on iOS) in `setupMetalView` |
| Ring has a 1-px gap at one point | Fencepost bug | Divide by `segments - 1`, not `segments` |
| Animation speed varies with frame rate | Physics not scaled by time | Every integration step must multiply by `deltaTime` |
| Stutters when SwiftUI state changes | Rebuilding Metal stack in `update…View` | Build once in `make…View`; only push values in update |
| Jagged edges on threads | Edge feathering broken | `edgeDistance` must be ±1 in the vertex shader and faded via `smoothstep` in the fragment shader |

## 7.3 Where to go next

- **Move the waves**: change `BOTTOM_MASK_ANGLE` / `TOP_LEFT_MASK_ANGLE` — everything else adapts automatically. That's the payoff of mask architecture.
- **True 3D**: give vertices a real `z` based on `depthProgress` and add rotation matrices to the camera — the spiral becomes physically real.
- **Interactivity**: pipe touch/mouse position into a uniform and use it as a third directional mask target — the silk will chase the cursor.
- **Bloom**: render to an offscreen texture, extract pixels with brightness > 1 (our glow pushes colors above 1.0 precisely for this), blur, composite.

You now have a complete reference for the three pillars this project stands on: **procedural geometry** (vertex ID → shape), **mask composition** (0–1 multipliers instead of branches), and **spring-driven parameters** (physics instead of keyframes). Nearly every impressive real-time visual you've seen is some remix of these three ideas.



