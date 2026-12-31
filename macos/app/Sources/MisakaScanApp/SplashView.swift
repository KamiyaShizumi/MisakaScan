import MisakaScannerKit
import SwiftUI

struct SplashOverlayView: View {
    let flower: FlowerThemeInfo
    let zhCN: Bool
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

            StartupSplashView(flower: flower, zhCN: zhCN)
                .shadow(color: Color.black.opacity(reduceMotion ? 0 : 0.28), radius: reduceMotion ? 0 : 12, x: 0, y: 4)
                .onTapGesture { onDismiss() }
        }
        .preferredColorScheme(.light)
    }
}
