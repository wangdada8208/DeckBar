#if os(macOS)
import Darwin

/// Shared dlopen/dlsym plumbing for private-framework controllers.
///
/// Handles are intentionally never dlclosed: these frameworks live for the
/// process lifetime, and resolving each symbol once at controller init keeps
/// hot paths free of repeated dlsym lookups.
enum PrivateFramework {
    static func openOnce(_ paths: [String]) -> UnsafeMutableRawPointer? {
        paths.lazy.compactMap { path in
            path.withCString { dlopen($0, RTLD_LAZY) }
        }.first
    }

    static func symbol<T>(_ name: String, from handle: UnsafeMutableRawPointer?) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}
#endif
