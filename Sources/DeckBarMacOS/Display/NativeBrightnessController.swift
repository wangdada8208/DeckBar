#if os(macOS)
import CoreGraphics
import Darwin
import Foundation

final class NativeBrightnessController: @unchecked Sendable {
    private typealias DisplayServicesGet = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DisplayServicesSet = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias DisplayServicesCanChange = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias CoreDisplayGet = @convention(c) (CGDirectDisplayID) -> Double
    private typealias CoreDisplaySet = @convention(c) (CGDirectDisplayID, Double) -> Void

    private let displayServicesGet: DisplayServicesGet?
    private let displayServicesSet: DisplayServicesSet?
    private let displayServicesCanChange: DisplayServicesCanChange?
    private let coreDisplayGet: CoreDisplayGet?
    private let coreDisplaySet: CoreDisplaySet?

    init() {
        let displayServicesHandle = PrivateFramework.openOnce([
            "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        ])
        let coreDisplayHandle = PrivateFramework.openOnce([
            "/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay",
            "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay"
        ])
        displayServicesGet = PrivateFramework.symbol("DisplayServicesGetBrightness", from: displayServicesHandle)
        displayServicesSet = PrivateFramework.symbol("DisplayServicesSetBrightness", from: displayServicesHandle)
        displayServicesCanChange = PrivateFramework.symbol(
            "DisplayServicesCanChangeBrightness", from: displayServicesHandle)
        coreDisplayGet = PrivateFramework.symbol("CoreDisplay_Display_GetUserBrightness", from: coreDisplayHandle)
        coreDisplaySet = PrivateFramework.symbol("CoreDisplay_Display_SetUserBrightness", from: coreDisplayHandle)
    }

    func canChangeBrightness(displayID: CGDirectDisplayID) -> Bool {
        if let displayServicesCanChange, displayServicesCanChange(displayID) {
            return true
        }
        return brightness(displayID: displayID) != nil
    }

    func brightness(displayID: CGDirectDisplayID) -> Double? {
        if let displayServicesGet {
            var value: Float = 0
            if displayServicesGet(displayID, &value) == 0, value.isFinite, value >= 0, value <= 1 {
                return Double(value)
            }
        }

        if let coreDisplayGet {
            let value = coreDisplayGet(displayID)
            if value.isFinite, value >= 0, value <= 1 {
                return value
            }
        }
        return nil
    }

    @discardableResult
    func setBrightness(displayID: CGDirectDisplayID, level: Double) -> Bool {
        guard level.isFinite else { return false }
        let bounded = min(1, max(0, level))
        if let displayServicesSet, displayServicesSet(displayID, Float(bounded)) == 0 {
            return true
        }
        if let coreDisplaySet {
            coreDisplaySet(displayID, bounded)
            // CoreDisplay's setter returns Void; verify by reading back so a
            // silent failure is not reported as success.
            if let readback = brightness(displayID: displayID) {
                return abs(readback - bounded) <= 0.02
            }
            return true
        }
        return false
    }
}
#endif
