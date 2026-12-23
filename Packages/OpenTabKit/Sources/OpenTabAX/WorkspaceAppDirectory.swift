import AppKit
import OpenTabCore

/// `AppDirectory` over `NSWorkspace`. Our own pid is excluded, the ignore
/// list is matched by bundle id only, and only processes that own a layer-0
/// window in the window server are candidates. Most layer-0 rows are
/// shadows and toolbar fragments rather than windows, so the window server
/// is asked only whether a process owns one; it is never the window list.
public final class WorkspaceAppDirectory: AppDirectory, Sendable {
    private let ignoreRules: IgnoreRules
    private let cgTable = CGWindowTable()
    /// One periodic tick asks twice. Every process property is a synchronous
    /// LaunchServices call on the main thread, so the second answer is reused.
    private static let maxAge: Duration = .milliseconds(500)
    @MainActor private var latest: (apps: [AppInfo], at: ContinuousClock.Instant)?

    public init(ignoreRules: IgnoreRules = IgnoreRules()) {
        self.ignoreRules = ignoreRules
    }

    @MainActor
    public func runningApps() -> [AppInfo] {
        if let latest, ContinuousClock.now - latest.at < Self.maxAge { return latest.apps }
        let mine = getpid()
        // Starting from the window owners skips the processes that own no
        // window, which are most of them.
        let apps = cgTable.layerZeroOwnerPIDs().sorted().compactMap { pid -> AppInfo? in
            guard pid != mine, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                  app.activationPolicy == .regular || app.activationPolicy == .accessory
            else { return nil }
            let bundleID = app.bundleIdentifier ?? ""
            guard !ignoreRules.bundleIDs.contains(bundleID) else { return nil }
            return AppInfo(bundleID: bundleID, pid: pid, localizedName: app.localizedName ?? "")
        }
        latest = (apps, .now)
        return apps
    }

    @MainActor
    public func isHidden(_ app: AppInfo) -> Bool {
        NSRunningApplication(processIdentifier: app.pid)?.isHidden ?? false
    }

    @MainActor
    public func frontmostApp() -> AppInfo? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        return AppInfo(bundleID: app.bundleIdentifier ?? "", pid: app.processIdentifier,
                       localizedName: app.localizedName ?? "")
    }
}
