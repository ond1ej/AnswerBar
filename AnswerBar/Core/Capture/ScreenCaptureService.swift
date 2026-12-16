import AnswerBarKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Screen Recording permission (TCC). AnswerBar never changes this setting itself.
nonisolated enum ScreenRecordingPermission {
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt the first time; afterwards macOS only reports the current state.
    @discardableResult
    static func request() -> Bool { CGRequestScreenCaptureAccess() }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
}

/// One captured display image, held only in memory.
nonisolated struct CapturedDisplay: @unchecked Sendable {
    // CGImage is immutable; it is created here and only read afterwards.
    let image: CGImage
    let displayID: CGDirectDisplayID
    let displayName: String
    /// Pixels per point of the captured image (2 on Retina displays).
    let scale: CGFloat
}

/// One-shot, user-initiated full-display capture with ScreenCaptureKit. No files are written.
nonisolated struct ScreenCaptureService: Sendable {
    @concurrent
    func capture(_ target: CaptureTarget) async throws -> CapturedDisplay {
        guard ScreenRecordingPermission.isGranted else {
            ScreenRecordingPermission.request()
            throw PipelineError.permissionRequired
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw Self.map(error)
        }
        guard let display = content.displays.first(where: { $0.displayID == target.displayID })
                ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
            throw PipelineError.displayUnavailable("The selected display is not available.")
        }
        let excluded = content.windows.filter { target.excludedWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)

        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        config.colorSpaceName = CGColorSpace.sRGB
        config.ignoreShadowsDisplay = true

        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let name = display.displayID == target.displayID ? target.displayName : "Main display"
            return CapturedDisplay(image: image, displayID: display.displayID, displayName: name, scale: scale)
        } catch {
            throw Self.map(error)
        }
    }

    private static func map(_ error: Error) -> Error {
        if error is CancellationError { return error }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.userDeclined.rawValue {
            return PipelineError.permissionRequired
        }
        if !ScreenRecordingPermission.isGranted { return PipelineError.permissionRequired }
        return PipelineError.captureFailed("Screen capture failed: \(nsError.localizedDescription)")
    }
}
