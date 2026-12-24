import Foundation

extension ToolService {
    /// Asks a locally signed-in GitHub CLI whether the user has starred the Asky repository.
    /// Returns nil when `gh` is missing, signed out or offline, so the caller can fall back.
    public static func appRepositoryStarred() async -> Bool? {
        guard let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        let command = SystemCommandSpec(executablePath: gh,
                                        arguments: ["api", "user/starred/\(AppUpdate.repository)", "--silent"],
                                        timeout: 10)
        guard let result = try? await SystemActionCommandRunner.execute(command) else { return nil }
        if result.exitCode == 0 { return true }
        return result.stderr.contains("HTTP 404") ? false : nil
    }
}
