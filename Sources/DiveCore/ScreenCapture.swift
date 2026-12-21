import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// A screenshot together with the geometry needed to map the model's coordinates back to the screen.
/// Keep the two together: the geometry is only valid for these exact image bytes.
public struct Screenshot: @unchecked Sendable {
    public let image: CGImage
    public let geometry: ScreenGeometry

    /// Encodes as lossless PNG so small UI text stays legible.
    public func pngData() -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}

public enum ScreenCaptureError: Error, CustomStringConvertible {
    case noMainDisplay

    public var description: String { "the main display is not available for capture" }
}

public enum ScreenCapture {
    /// Captures the main display at `width` pixels wide (height follows the aspect ratio),
    /// leaving out every window of apps with `excludedBundleID` (by default our own), so the
    /// overlay never shows up in the model's view.
    ///
    /// ScreenCaptureKit does the downscaling, so we never handle the full Retina framebuffer.
    /// The cursor is hidden: it can cover the very text the model needs to read.
    public static func captureMainDisplay(width: Int,
                                          excludedBundleID: String? = Bundle.main.bundleIdentifier) async throws -> Screenshot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displayID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureError.noMainDisplay
        }
        // By bundle id rather than process id, so a second instance (e.g. `--task`) hides the menu-bar app's windows too.
        let excluded = content.applications.filter { excludedBundleID != nil && $0.bundleIdentifier == excludedBundleID }
        let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])

        let frame = CGDisplayBounds(displayID)
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = Int((Double(width) * frame.height / frame.width).rounded())
        configuration.showsCursor = false

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        // Use the size we actually got, not the size we asked for.
        let geometry = ScreenGeometry(displayFrame: frame, imageSize: CGSize(width: image.width, height: image.height))
        return Screenshot(image: image, geometry: geometry)
    }
}
