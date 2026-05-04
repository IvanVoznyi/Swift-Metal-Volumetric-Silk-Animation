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
                .frame(width: proxy.size.width , height: proxy.size.height)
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
