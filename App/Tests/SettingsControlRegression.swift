import AppKit

/// Locate the actual DSButton's debug marker in an unordered hosting hierarchy.
@MainActor enum SettingsControlRegression {
    static func find(_ id: String, in root: NSView) -> DSDialogActionView? {
        precondition(id == "settings-dialog-submit" || id == "settings-dialog-close")
        if let control = root as? DSDialogActionView, control.submit == (id == "settings-dialog-submit") {
            return control
        }
        for child in root.subviews {
            if let match = find(id, in: child) { return match }
        }
        return nil
    }

    static func enabled(_ id: String, in root: NSView) -> Bool {
        guard let node = find(id, in: root) else { preconditionFailure("Missing control " + id) }
        return node.action != nil
    }

    static func frame(_ id: String, in root: NSView) -> CGRect {
        guard let node = find(id, in: root) else { preconditionFailure("Missing frame for " + id) }
        return node.convert(node.bounds, to: root)
    }

    static func press(_ id: String, in root: NSView) {
        guard let action = find(id, in: root)?.action else { preconditionFailure("Missing enabled action " + id) }
        action()
    }
}
