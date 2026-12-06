import SwiftUI

/// Dynamic emotional/activity states for the 奶蛙 mascot sticker.
enum NaiwaMood: String, CaseIterable {
    case thinking = "NaiwaThinking"

    var assetName: String { rawValue }
}

/// Floating die-cut 奶蛙 mascot sticker with gentle breathing bob animation.
struct NaiwaMascotSticker: View {
    var mood: NaiwaMood = .thinking
    var size: CGFloat = 92
    var tilt: Double = -4
    @State private var bobbing = false

    var body: some View {
        Image(mood.assetName)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .shadow(color: StickerTheme.ink.opacity(0.18), radius: 14, x: 0, y: 9)
            .rotationEffect(.degrees(bobbing ? tilt + 2.2 : tilt - 1.8))
            .offset(y: bobbing ? -5 : 2)
            .animation(.spring(response: 0.35, dampingFraction: 0.72), value: mood)
            .onAppear {
                withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) {
                    bobbing = true
                }
            }
    }
}
