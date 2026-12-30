import AppKit

/// What is known about a process that has the keyboard, to tell another app
/// from a part of the one in front.
///
/// The focused element of a web page often belongs to a helper: Safari, Mail
/// and every app with a web view have com.apple.WebKit.WebContent, Chrome and
/// Electron apps have helpers of their own. Refusing a paste there would hurt
/// many times a day, a text that lands in a panel hardly ever happens. So only
/// a process that is surely another app counts as one.
struct AppFace: Equatable {
    var processID: pid_t
    var bundleID: String?
    /// Regular or accessory: it can have windows.
    var hasWindows = false
    /// The .app, .xpc or .appex it runs from.
    var path: String?
    var parentID: pid_t?

    init(processID: pid_t, bundleID: String? = nil, hasWindows: Bool = false, path: String? = nil, parentID: pid_t? = nil) {
        (self.processID, self.bundleID, self.hasWindows, self.path, self.parentID) = (processID, bundleID, hasWindows, path, parentID)
    }

    /// Nil when macOS knows no such app, as for most helpers.
    init?(_ pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        self.init(
            processID: pid, bundleID: app.bundleIdentifier, hasWindows: app.activationPolicy != .prohibited, path: app.bundleURL?.path, parentID: Self.parent(of: pid))
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : nil
    }

    /// Surely another app than `front`, with windows of its own. False whenever
    /// something about it is not known.
    func isSurelyAnother(than front: AppFace?) -> Bool {
        guard let front, processID != front.processID, hasWindows, let bundleID, let path, let id = front.bundleID, !isHelper else { return false }
        guard !isSameApp(as: front), parentID != front.processID else { return false }
        // Inside the app in front, such as its own updater or helper.
        if let own = front.path, path.hasPrefix(own + "/") { return false }
        return !bundleID.isEmpty && !id.isEmpty
    }

    /// The same app: started again, one of its parts, or a web app of the browser.
    func isSameApp(as other: AppFace) -> Bool {
        guard let a = bundleID?.lowercased(), let b = other.bundleID?.lowercased() else { return processID == other.processID }
        return a == b || a.hasPrefix(b + ".") || b.hasPrefix(a + ".")
    }

    private var isHelper: Bool {
        guard let path, path.hasSuffix(".app") else { return true }
        let id = (bundleID ?? "").lowercased()
        // Parts of macOS and of browsers that draw something inside another app's window.
        return ["com.apple.webkit", "helper", "webcontent", "renderer", "service", "agent", "inputmethod", "extension"].contains(where: id.contains)
    }
}
