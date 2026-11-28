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

    private let displayServicesHandle: UnsafeMutableRawPointer?
    private let coreDisplayHandle: UnsafeMutableRawPointer?

    init() {
        displayServicesHandle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        coreDisplayHandle = [
            "/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay",
            "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay"
        ].lazy.compactMap { path in
            path.withCString { dlopen($0, RTLD_LAZY) }
        }.first
    }

    func canChangeBrightness(displayID: CGDirectDisplayID) -> Bool {
        if let canChange: DisplayServicesCanChange = symbol("DisplayServicesCanChangeBrightness", from: displayServicesHandle),
           canChange(displayID) {
            return true
        }
        return brightness(displayID: displayID) != nil
    }

    func brightness(displayID: CGDirectDisplayID) -> Double? {
        if let getBrightness: DisplayServicesGet = symbol("DisplayServicesGetBrightness", from: displayServicesHandle) {
            var value: Float = 0
            if getBrightness(displayID, &value) == 0, value.isFinite, value >= 0, value <= 1 {
                return Double(value)
            }
        }

        if let getBrightness: CoreDisplayGet = symbol("CoreDisplay_Display_GetUserBrightness", from: coreDisplayHandle) {
            let value = getBrightness(displayID)
            if value.isFinite, value >= 0, value <= 1 {
                return value
            }
        }
        return nil
    }

    @discardableResult
    func setBrightness(displayID: CGDirectDisplayID, level: Double) -> Bool {
        let bounded = min(1, max(0, level))
        if let setBrightness: DisplayServicesSet = symbol("DisplayServicesSetBrightness", from: displayServicesHandle),
           setBrightness(displayID, Float(bounded)) == 0 {
            return true
        }
        if let setBrightness: CoreDisplaySet = symbol("CoreDisplay_Display_SetUserBrightness", from: coreDisplayHandle) {
            setBrightness(displayID, bounded)
            return true
        }
        return false
    }

    private func symbol<T>(_ name: String, from handle: UnsafeMutableRawPointer?) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}
#endif
