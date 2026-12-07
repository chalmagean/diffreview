import Foundation

/// The Claude account that chats and the guide run as, from `claude auth status` (JSON by
/// default; exits 1 when signed out, still printing it). Each config directory
/// (`CLAUDE_CONFIG_DIR`) has its own sign-in, so which account that is depends on the
/// environment diffreview was started in.
public struct ClaudeAccount: Equatable, Sendable {
    public var loggedIn: Bool
    /// "claude.ai", "api_key", "oauth_token", …
    public var authMethod: String?
    public var email: String?
    public var orgName: String?
    /// "Pro", "Max", …
    public var plan: String?
    public var configDirectory: String?
    /// When the stored sign-in is expected to end.
    public var loginExpiresAt: Date?

    public init(loggedIn: Bool, authMethod: String? = nil, email: String? = nil, orgName: String? = nil,
                plan: String? = nil, configDirectory: String? = nil, loginExpiresAt: Date? = nil) {
        self.loggedIn = loggedIn
        self.authMethod = authMethod
        self.email = email
        self.orgName = orgName
        self.plan = plan
        self.configDirectory = configDirectory
        self.loginExpiresAt = loginExpiresAt
    }

    /// The command's arguments.
    public static let statusArguments = ["auth", "status"]

    /// Reads `claude auth status`'s output; nil when it isn't that JSON.
    public static func parse(_ data: Data) -> ClaudeAccount? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loggedIn = object["loggedIn"] as? Bool else { return nil }
        func text(_ key: String) -> String? {
            (object[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expiry = text("loginExpiresAt").flatMap { formatter.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
        return ClaudeAccount(loggedIn: loggedIn, authMethod: text("authMethod"), email: text("email"),
                             orgName: text("orgName"),
                             plan: (text("subscriptionType") ?? text("planTier"))?.capitalized,
                             configDirectory: text("configDirectory"), loginExpiresAt: expiry)
    }

    /// Who it is: the email, else the organization, else how it signs in.
    public var name: String {
        guard loggedIn else { return "Not signed in" }
        if let email { return email }
        if let orgName { return orgName }
        switch authMethod {
        case "api_key": return "API key"
        case "api_key_helper": return "API key helper"
        case "oauth_token": return "OAuth token"
        case "third_party": return "Third-party provider"
        case let method?: return method
        case nil: return "Signed in"
        }
    }

    /// The config directory, with `~` for the home folder.
    public func folder(home: String) -> String? {
        guard let configDirectory else { return nil }
        let prefix = home.hasSuffix("/") ? home : home + "/"
        return configDirectory.hasPrefix(prefix) ? "~/" + configDirectory.dropFirst(prefix.count) : configDirectory
    }

    /// Why chats and the guide may fail: signed out, or the sign-in has ended or ends
    /// within three days. nil when all is well.
    public func warning(now: Date = Date()) -> String? {
        guard loggedIn else { return "Not signed in" }
        guard let loginExpiresAt else { return nil }
        let left = loginExpiresAt.timeIntervalSince(now)
        if left <= 0 { return "Sign-in has ended" }
        let days = Int(left / 86_400)
        guard days < 3 else { return nil }
        return days == 0 ? "Sign-in ends today" : "Sign-in ends in \(days) day\(days == 1 ? "" : "s")"
    }

    /// What to run to sign in again, as this account (its config directory).
    public func signInCommand(home: String) -> String {
        guard let folder = folder(home: home) else { return "claude auth login" }
        return "CLAUDE_CONFIG_DIR=\(folder) claude auth login"
    }
}
