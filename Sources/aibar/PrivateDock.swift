import Foundation
import CoreGraphics

/// Read-only private Dock getters from HIServices, resolved at runtime with dlsym so a missing
/// symbol on a future macOS just returns nil (never a crash). No permissions needed.
/// Verified on macOS 27.2.1: rect is top-left based, gives the Dock's extent even while hidden
/// (zero thickness at the screen edge); tile size is 0…1 where pixels = 16 + v * 112.
enum PrivateDock {
    private typealias RectFn = @convention(c) (UnsafeMutablePointer<CGRect>) -> Void
    private typealias FloatFn = @convention(c) () -> Float
    private typealias BoolFn = @convention(c) () -> DarwinBoolean

    private static let handle = dlopen(nil, RTLD_NOW)
    private static func sym<T>(_ name: String, _: T.Type) -> T? {
        guard let p = dlsym(handle, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    private static let getRect = sym("CoreDockGetRect", RectFn.self)
    private static let getTile = sym("CoreDockGetTileSize", FloatFn.self)
    private static let getAutoHide = sym("CoreDockGetAutoHideEnabled", BoolFn.self)

    static var isAvailable: Bool { getRect != nil }

    /// Dock extent in AX/CG (top-left) coordinates, or nil if unavailable.
    static var rect: CGRect? {
        guard let f = getRect else { return nil }
        var r = CGRect.zero
        f(&r)
        return r.width > 0 || r.height > 0 ? r : nil
    }

    static var tileSize: CGFloat? {
        guard let f = getTile else { return nil }
        let v = CGFloat(f())
        return v > 0 ? 16 + v * 112 : nil
    }

    static var autoHide: Bool? { getAutoHide.map { $0().boolValue } }
}
