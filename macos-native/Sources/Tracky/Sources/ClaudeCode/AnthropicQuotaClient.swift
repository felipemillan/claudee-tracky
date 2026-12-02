// AnthropicQuotaClient.swift
// Live Claude Code quota fetch against the OAuth usage endpoint, mirroring the
// Tauri app's src-tauri/src/network.rs. Returns `[QuotaWindow]` for direct use
// in `ProviderUsage.quotas`.

import Foundation

// MARK: - Wire types (private — internal to this file only)

private struct OAuthUsageResponse: Decodable {
    var five_hour: UsagePeriod?
    var seven_day: UsagePeriod?
    var seven_day_sonnet: UsagePeriod?
    var spend: SpendData?
}

private struct UsagePeriod: Decodable {
    var utilization: Double
    var resets_at: String
}

private struct SpendDetails: Decodable {
    var amount_minor: UInt64
    var currency: String
    var exponent: UInt32
}

private struct SpendData: Decodable {
    var used: SpendDetails
    var limit: UInt64?
    var percent: Double
    var cap: UInt64?
}

// MARK: - Errors

/// Typed failure surface for a quota fetch. Never carries the token value.
public enum AnthropicQuotaError: Error, Sendable, Equatable {
    /// No usable OAuth credentials in the Keychain (includes "not installed / not signed in").
    case unauthenticated
    /// Server responded 401/403 — the stored token is expired or invalid.
    case authExpired(status: Int)
    /// Server responded 429.
    case rateLimited
    /// Any other non-2xx HTTP status.
    case httpError(status: Int)
    /// Transport-level failure (offline, DNS, timeout, etc).
    case networkError
    /// 2xx response but the body didn't decode as the expected schema.
    case decodeFailed
}

// MARK: - AnthropicQuotaClient

/// Fetches live Claude Code quota windows from `api.anthropic.com/api/oauth/usage`.
///
/// Usage (from `ClaudeCodeSource` or any other caller):
/// ```swift
/// let windows = try await AnthropicQuotaClient().fetchQuotaWindows()
/// ```
public struct AnthropicQuotaClient: Sendable {
    private let session: URLSession
    private let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Fetches the current quota windows: 5-hour, 7-day, and 7-day-Sonnet (when present).
    ///
    /// Resolves the OAuth token from the Keychain, makes a single GET with a 10s timeout,
    /// and maps the response into `[QuotaWindow]`. Every failure path — missing/invalid
    /// credentials, non-200 status, transport error, or malformed body — surfaces as a
    /// thrown `AnthropicQuotaError`, never a crash, and never logs or includes the token.
    public func fetchQuotaWindows() async throws -> [QuotaWindow] {
        let oauth: ClaudeAiOauth
        do {
            oauth = try KeychainStore.loadOAuthCredentials()
        } catch {
            throw AnthropicQuotaError.unauthenticated
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 10.0
        request.setValue("Bearer \(oauth.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("Claude Code", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AnthropicQuotaError.networkError
        }

        guard let http = response as? HTTPURLResponse else {
            throw AnthropicQuotaError.networkError
        }

        switch http.statusCode {
        case 200...299:
            break
        case 401, 403:
            throw AnthropicQuotaError.authExpired(status: http.statusCode)
        case 429:
            throw AnthropicQuotaError.rateLimited
        default:
            throw AnthropicQuotaError.httpError(status: http.statusCode)
        }

        let decoded: OAuthUsageResponse
        do {
            decoded = try JSONDecoder().decode(OAuthUsageResponse.self, from: data)
        } catch {
            throw AnthropicQuotaError.decodeFailed
        }

        return Self.quotaWindows(from: decoded)
    }

    // MARK: - Mapping

    private static func resetDate(_ isoString: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: isoString) {
            return date
        }
        return ISO8601DateFormatter().date(from: isoString)
    }

    private static func quotaWindows(from response: OAuthUsageResponse) -> [QuotaWindow] {
        var windows: [QuotaWindow] = []

        // NOTE: `utilization` in the OAuth usage response is already a
        // percentage (e.g. `10.0` means 10%), not a 0...1 fraction — verified
        // against a live response on-machine and against the Rust reference
        // (src-tauri/src/polling.rs casts `utilization as u32` directly and
        // the frontend appends "%" with no further scaling). Do NOT multiply
        // by 100 here; an earlier version of this file did and over-reported
        // usage by 100x.
        if let fiveHour = response.five_hour {
            windows.append(QuotaWindow(
                label: "5-hour",
                usedPercent: fiveHour.utilization,
                resetsAt: resetDate(fiveHour.resets_at)
            ))
        }
        if let sevenDay = response.seven_day {
            windows.append(QuotaWindow(
                label: "7-day",
                usedPercent: sevenDay.utilization,
                resetsAt: resetDate(sevenDay.resets_at)
            ))
        }
        if let sevenDaySonnet = response.seven_day_sonnet {
            windows.append(QuotaWindow(
                label: "7-day (Sonnet)",
                usedPercent: sevenDaySonnet.utilization,
                resetsAt: resetDate(sevenDaySonnet.resets_at)
            ))
        }

        return windows
    }
}
