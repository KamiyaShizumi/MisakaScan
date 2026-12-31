import AppKit
import MisakaScannerKit
import SwiftUI

/// Loads unmodified, pre-approved Windows `480x200` `splash-115.png` bitmaps
/// strictly from the optional private-local `OriginalSplash/` resource directory.
/// Public vendor-free builds omit `OriginalSplash/` and never include these files.
enum OriginalSplashAssetLoader {
    struct LoadedSplash {
        let image: NSImage
        let filename: String
        let sha256Hex: String
    }

    static let aspectRatio: CGFloat = 480.0 / 200.0
    static let canonicalWidth: CGFloat = 480.0
    static let canonicalHeight: CGFloat = 200.0

    static func resourceFilename(for slug: String) -> String {
        "\(slug)-splash-115.png"
    }

    static func load(slug: String) -> LoadedSplash? {
        let baseName = "\(slug)-splash-115"
        let url = Bundle.main.url(forResource: baseName, withExtension: "png", subdirectory: "OriginalSplash")
            ?? Bundle.main.url(forResource: baseName, withExtension: "png")
        guard let url, let img = NSImage(contentsOf: url) else {
            return nil
        }
        // Preserve raw PNG pixels verbatim and lock logical size to 480x200 pt (2.4:1).
        img.size = NSSize(width: canonicalWidth, height: canonicalHeight)
        let digest = CoreBridge.sha256File(url: url) ?? ""
        return LoadedSplash(
            image: img,
            filename: resourceFilename(for: slug),
            sha256Hex: digest
        )
    }
}

/// Startup-only splash view (NOT shared with `AboutSheet`, which keeps `MisakaSplashGraphicView`).
/// Displays the unmodified original `480x200` `splash-115.png` with strict 2.4:1 proportional fit
/// when staged in a private-local build; falls back to `MisakaSplashGraphicView` when absent.
struct StartupSplashView: View {
    let flower: FlowerThemeInfo
    let zhCN: Bool

    var body: some View {
        let label = zhCN ? flower.nameZh : flower.nameEn
        if let loaded = OriginalSplashAssetLoader.load(slug: flower.slug) {
            Image(nsImage: loaded.image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(OriginalSplashAssetLoader.aspectRatio, contentMode: .fit)
                .frame(maxWidth: OriginalSplashAssetLoader.canonicalWidth, maxHeight: OriginalSplashAssetLoader.canonicalHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(MisakaConstants.productName) - \(label)"))
        } else {
            MisakaSplashGraphicView(flower: flower, zhCN: zhCN)
        }
    }
}
