import Foundation

/// Which app has the keyboard. Usually the app in front, but a panel can take the keyboard while
/// another app stays in front (Spotlight, a clipboard manager), and that app gets the keys.
enum KeyboardFocus {
    /// The app that has the keyboard; nil when macOS doesn't say.
    static var ownerPID: pid_t? {
        guard let pid = typingFocusProcess?(), pid > 0 else { return nil }
        return pid
    }

    /// The app keystrokes go to, as far as peek can tell: the keyboard's owner, else the app
    /// in front.
    static func receiver() async -> ElementOwner? {
        if let ownerPID { return ElementOwner(pid: ownerPID) }
        return await InteractionManager.frontmostApp()
    }

    /// Whether keystrokes go to `pid`; see `receiver`. Cheaper, for checks made repeatedly.
    static func isReceiver(_ pid: pid_t) async -> Bool {
        if let ownerPID { return ownerPID == pid }
        return await InteractionManager.frontmostApp()?.pid == pid
    }

    /// Private API: accessibility's own answer (AXFocusedApplication on the system-wide
    /// element) fails on macOS 27. Looked up at run time, so peek still works, by `receiver`'s
    /// fallback, if a macOS update removes it. It returns 0 until the process has a connection
    /// to the window server, which asking for the connection's ID opens.
    private static let typingFocusProcess: (@convention(c) () -> pid_t)? = {
        typealias Function = @convention(c) () -> Int32
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connect = dlsym(library, "SLSMainConnectionID"),
              let focus = dlsym(library, "SLPSGetTypingFocusProcess") else { return nil }
        _ = unsafeBitCast(connect, to: Function.self)()
        return unsafeBitCast(focus, to: Function.self)
    }()
}
