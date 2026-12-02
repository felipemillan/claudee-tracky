// KeychainStore.swift
// Read-only lookup of the Claude Code OAuth credentials from the macOS Keychain.
// Mirrors the service/account resolution used by the Tauri app's src-tauri/src/keychain.rs
// so both builds read the same Keychain item written by the Claude Code CLI.

import Foundation
import Security

// MARK: - Decoded payload

/// The `claudeAiOauth` object stored inside the Keychain password blob.
public struct ClaudeAiOauth: Sendable, Codable, Hashable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: UInt64?
    public var subscriptionType: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "accessToken"
        case refreshToken = "refreshToken"
        case expiresAt = "expiresAt"
        case subscriptionType = "subscriptionType"
    }
}

/// The full JSON object stored as the Keychain item's password data.
private struct KeychainPayload: Codable {
    var claudeAiOauth: ClaudeAiOauth?
}

// MARK: - Errors

/// Non-fatal outcomes of a Keychain lookup. `itemNotFound` is an expected,
/// normal outcome (e.g. Claude Code isn't installed / never signed in) and
/// should never be treated as a crash-worthy condition by callers.
public enum KeychainStoreError: Error, Sendable, Equatable {
    /// No matching Keychain item for the resolved account (and no "admin" fallback either).
    case itemNotFound
    /// The item exists but the query failed for another OSStatus reason.
    case queryFailed(OSStatus)
    /// The item was found but its data could not be read as UTF-8/Data.
    case invalidData
    /// The stored JSON has no `claudeAiOauth` section.
    case missingOAuthSection
    /// The stored `accessToken` is empty.
    case emptyAccessToken
    /// The stored JSON could not be decoded at all.
    case decodeFailed
}

// MARK: - KeychainStore

/// Read-only accessor for the "Claude Code-credentials" Keychain item.
///
/// Matches the lookup behavior of the Rust `keychain.rs`: resolve an account name from
/// `$USER` -> `$USERNAME` -> `"admin"`, query the generic-password item for that account,
/// and if not found (and the resolved account wasn't already "admin") retry once against
/// the literal account `"admin"`.
public enum KeychainStore {
    /// The exact Keychain service name written by the Claude Code CLI.
    public static let service = "Claude Code-credentials"

    /// Resolves the account name to try first: `$USER` -> `$USERNAME` -> `"admin"`.
    static func resolveAccountName() -> String {
        let env = ProcessInfo.processInfo.environment
        if let user = env["USER"], !user.isEmpty { return user }
        if let username = env["USERNAME"], !username.isEmpty { return username }
        return "admin"
    }

    /// Looks up the Claude Code OAuth credentials in the Keychain.
    ///
    /// Never logs, persists, or otherwise surfaces the token value itself; every thrown
    /// error carries only structural information (status codes, missing-field names).
    public static func loadOAuthCredentials() throws(KeychainStoreError) -> ClaudeAiOauth {
        let account = resolveAccountName()

        if let data = try? queryData(account: account) {
            return try decode(data)
        }

        // Fallback to the literal "admin" account, unless that's what we already tried.
        if account != "admin", let data = try? queryData(account: "admin") {
            return try decode(data)
        }

        throw .itemNotFound
    }

    /// Runs the SecItemCopyMatching query for one account name. Throws `.itemNotFound`
    /// for the normal "no such item" case and `.queryFailed` for any other OSStatus.
    private static func queryData(account: String) throws(KeychainStoreError) -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else {
            if status == errSecItemNotFound {
                throw .itemNotFound
            }
            throw .queryFailed(status)
        }

        guard let data = result as? Data else {
            throw .invalidData
        }
        return data
    }

    /// Decodes the Keychain payload JSON into `ClaudeAiOauth`, validating the access token.
    private static func decode(_ data: Data) throws(KeychainStoreError) -> ClaudeAiOauth {
        let payload: KeychainPayload
        do {
            payload = try JSONDecoder().decode(KeychainPayload.self, from: data)
        } catch {
            throw .decodeFailed
        }

        guard let oauth = payload.claudeAiOauth else {
            throw .missingOAuthSection
        }
        guard !oauth.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .emptyAccessToken
        }
        return oauth
    }
}
