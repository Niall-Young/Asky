import AppKit
import Carbon
import Contracts
import ScriptingBridge

@objc protocol BrowserApplication {
    @objc optional var windows: SBElementArray { get }
}

extension SBApplication: BrowserApplication {}

extension SearchBrowser {
    private var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { !$0.isTerminated })?.processIdentifier
    }

    /// Only an explicit action in Settings may request consent.
    @concurrent public func automationPermission(request: Bool = false) async -> PermissionState {
        guard let pid else { return .notDetermined }
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        let wildcard = AEEventClass(typeWildCard)
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, wildcard, wildcard, request)
        switch status {
        case noErr: return .authorized
        case OSStatus(errAEEventWouldRequireUserConsent), OSStatus(procNotFound): return .notDetermined
        default: return .denied
        }
    }

    func scriptingApplication() throws -> SBApplication {
        try Task.checkCancellation()
        guard let pid, let app = SBApplication(processIdentifier: pid) else {
            throw ToolError(.unavailable, CoreLocalization.text("目标应用未运行"))
        }
        app.sendMode |= AESendMode(kAEDoNotPromptForUserConsent | kAEDontReconnect)
        app.timeout = 60 // Apple event ticks (one second)
        return app
    }
}
