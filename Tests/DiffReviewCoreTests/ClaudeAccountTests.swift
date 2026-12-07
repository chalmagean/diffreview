import Foundation
import Testing
@testable import DiffReviewCore

/// The shape `claude auth status` prints (fields as the real command gives them; values made up).
private let signedIn = """
    {
      "loggedIn": true,
      "authMethod": "claude.ai",
      "apiProvider": "firstParty",
      "configDirectory": "/Users/someone/.claude-personal",
      "loginExpiresAt": "2027-01-05T02:27:29.446Z",
      "email": "someone@example.com",
      "orgId": "00000000-0000-0000-0000-000000000000",
      "orgName": "someone@example.com's Organization",
      "subscriptionType": "pro",
      "planTier": "pro"
    }
    """

private func date(_ iso: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: iso)!
}

@Suite("Claude account")
struct ClaudeAccountTests {
    @Test("the signed-in account is read from claude auth status")
    func parse() throws {
        let account = try #require(ClaudeAccount.parse(Data(signedIn.utf8)))
        #expect(account.loggedIn)
        #expect(account.email == "someone@example.com")
        #expect(account.plan == "Pro")
        #expect(account.authMethod == "claude.ai")
        #expect(account.configDirectory == "/Users/someone/.claude-personal")
        #expect(account.loginExpiresAt == date("2027-01-05T02:27:29.446Z"))
    }

    @Test("signed out, and fields left out, still read")
    func signedOut() throws {
        let account = try #require(ClaudeAccount.parse(Data(#"{"loggedIn": false, "authMethod": "none"}"#.utf8)))
        #expect(!account.loggedIn)
        #expect(account.email == nil && account.plan == nil && account.loginExpiresAt == nil)
    }

    @Test("output that isn't its JSON gives nothing")
    func garbage() {
        #expect(ClaudeAccount.parse(Data("error: unknown command".utf8)) == nil)
    }

    @Test("named by email, else organization, else how it signs in")
    func name() {
        var account = ClaudeAccount(loggedIn: true, authMethod: "claude.ai", email: "a@example.com", orgName: "Acme")
        #expect(account.name == "a@example.com")
        account.email = nil
        #expect(account.name == "Acme")
        account.orgName = nil
        #expect(account.name == "claude.ai")
        account.authMethod = "api_key"
        #expect(account.name == "API key")
        #expect(ClaudeAccount(loggedIn: false).name == "Not signed in")
    }

    @Test("the config folder is shown with ~ for the home folder")
    func folder() {
        let account = ClaudeAccount(loggedIn: true, configDirectory: "/Users/someone/.claude-personal")
        #expect(account.folder(home: "/Users/someone") == "~/.claude-personal")
        #expect(account.folder(home: "/Users/other") == "/Users/someone/.claude-personal")
        #expect(ClaudeAccount(loggedIn: true).folder(home: "/Users/someone") == nil)
    }

    @Test("a warning when signed out, when the sign-in has ended, or ends within three days")
    func warning() {
        let now = date("2027-01-01T00:00:00.000Z")
        let day: TimeInterval = 86_400
        #expect(ClaudeAccount(loggedIn: false).warning(now: now) == "Not signed in")
        #expect(ClaudeAccount(loggedIn: true, loginExpiresAt: now - 60).warning(now: now) == "Sign-in has ended")
        #expect(ClaudeAccount(loggedIn: true, loginExpiresAt: now + 2 * day + 60).warning(now: now) == "Sign-in ends in 2 days")
        #expect(ClaudeAccount(loggedIn: true, loginExpiresAt: now + 3600).warning(now: now) == "Sign-in ends today")
        #expect(ClaudeAccount(loggedIn: true, loginExpiresAt: now + 10 * day).warning(now: now) == nil)
        #expect(ClaudeAccount(loggedIn: true).warning(now: now) == nil)
    }

    @Test("the command to sign in again uses the same config folder")
    func signInCommand() {
        #expect(ClaudeAccount(loggedIn: false, configDirectory: "/Users/someone/.claude-personal")
            .signInCommand(home: "/Users/someone") == "CLAUDE_CONFIG_DIR=~/.claude-personal claude auth login")
        #expect(ClaudeAccount(loggedIn: false).signInCommand(home: "/Users/someone") == "claude auth login")
    }
}
