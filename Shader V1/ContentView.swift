//
//  ContentView.swift
//  Shader V1
//
//  Created by Ivan Voznyi on 5/1/26.
//

import SwiftUI

// MARK: - Main UI
struct ContentView: View {
    // Live State Variables
    @State private var waveFreq: Float = 1.0
    @State private var waveAmp: Float = 0.36
    @State private var pinchSharp: Float = 5.0
    
    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.08).ignoresSafeArea()
            
            // The Metal View takes the live bindings
            MetalWaveView(
                frequency: waveFreq,
                amplitude: waveAmp,
                pinch: pinchSharp,
                radius: 2.0
            )
                .ignoresSafeArea()
        }
    }
}


#Preview {
    ContentView()
}
