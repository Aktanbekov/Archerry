import SwiftUI

/// Marks where an arrow landed: a red ring with a white rim, so it reads
/// over any picture — the same red the tracker's recap uses for a landing.
struct LandingMarker: View {
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            Circle().stroke(Color.white, lineWidth: 5)
            Circle().stroke(Color.red, lineWidth: 2.5)
            Circle().fill(Color.red).frame(width: 5, height: 5)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.5), radius: 3)
        .accessibilityHidden(true)
    }
}

#Preview {
    LandingMarker()
        .padding()
        .background(Color.gray)
}
