// LanguageServerClient.swift
// Talks to the Antigravity (Gemini) language server over its local HTTPS RPC
// interface. Prefers an already-running server (spawned by the Antigravity
// IDE); only spawns a fallback server when discovery yields nothing, and
// always terminates a server this app itself spawned.
//
// Zero external dependencies: Foundation + URLSession only.

import Foundation

// MARK: - Public response models (mirrors Section 6 of the spec)

struct AntigravityModelQuota: Codable, Sendable {
    let label: String
    let modelId: String
    let remainingPercent: UInt32
    let usedPercent: UInt32
    let isExhausted: Bool
    let timeUntilReset: String?
}

struct AntigravityQuotaSnapshot: Codable, Sendable {
    let email: String
    let planLabel: String
    let models: [AntigravityModelQuota]
}

// MARK: - Wire response types

private struct CascadeModelConfigData: Codable {
    let clientModelConfigs: [ClientModelConfig]?
}

private struct ClientModelConfig: Codable {
    let label: String?
    let modelOrAlias: ModelOrAlias?
    let quotaInfo: RawQuotaInfo?
}

private struct ModelOrAlias: Codable {
    let model: String?
    let alias: String?
}

private struct RawQuotaInfo: Codable {
    let remainingFraction: Double?
    let resetTime: String?
}

private struct UserStatus: Codable {
    let cascadeModelConfigData: CascadeModelConfigData?
}

private struct GetUserStatusResponse: Codable {
    let userStatus: UserStatus?
    let cascadeModelConfigData: CascadeModelConfigData?
}

// MARK: - OAuth creds file (~/.gemini/oauth_creds.json)

private struct GoogleOAuthCreds: Codable {
    let accessToken: String
    let refreshToken: String
    let scope: String?
    let tokenType: String
    let idToken: String?
    let expiryDate: Int64 // milliseconds since epoch
}

// MARK: - Errors

enum LanguageServerError: Error, Sendable {
    case homeDirectoryUnavailable
    case credentialsNotFound
    case credentialsUnreadable(String)
    case binaryNotFound
    case noFreePort
    case spawnFailed(String)
    case statusNeverReady
    case saveOAuthFailed(String)
    case userStatusFailed(String)
    case missingQuotaConfig
}

// MARK: - LocalhostTrustDelegate

/// Accepts the language server's self-signed TLS certificate, but only for
/// requests to 127.0.0.1. Every other host is rejected — this must never
/// become a blanket "disable validation" delegate.
final class LocalhostTrustDelegate: NSObject, URLSessionDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.host == "127.0.0.1" else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        completionHandler(.useCredential, URLCredential(trust: serverTrust))
    }
}

// MARK: - Running server discovery

private struct RunningServer {
    let pid: String
    let csrfToken: String
    let ports: [Int]
}

// MARK: - LanguageServerClient

/// Discovers and queries the Antigravity language server, spawning a
/// fallback instance only when no running server responds with usable data.
actor LanguageServerClient {

    private let extensionPath = "/Applications/Antigravity IDE.app/Contents/Resources/app/extensions/antigravity"
    private let binaryPath = "/Applications/Antigravity IDE.app/Contents/Resources/app/extensions/antigravity/bin/language_server_macos_arm"

    /// True if the Antigravity IDE (and its bundled language server binary)
    /// is installed on this machine.
    func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: binaryPath)
    }

    /// Full orchestration: try running servers first, fall back to spawning
    /// one, and always return a parsed quota snapshot or throw.
    func fetchQuotaSnapshot() async throws -> AntigravityQuotaSnapshot {
        guard isInstalled() else { throw LanguageServerError.binaryNotFound }

        let creds = try loadCredentials()

        // 1. Discovery phase: query already-running servers.
        for server in getRunningServers() {
            for port in server.ports {
                if let response = await tryGetUserStatus(
                    port: port,
                    csrfToken: server.csrfToken,
                    accessToken: creds.creds.accessToken,
                    timeout: 0.8
                ), configHasModels(response) {
                    return parseUserStatus(response, email: creds.email)
                }
            }
        }

        // 2. Fallback: spawn our own language server instance.
        return try await spawnAndFetch(creds: creds)
    }

    // MARK: Discovery

    private func getRunningServers() -> [RunningServer] {
        guard let output = runProcess("/bin/ps", ["-ww", "-ax", "-o", "pid,command"]) else {
            return []
        }

        var servers: [RunningServer] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let lineStr = String(line)
            guard lineStr.contains("language_server_macos_arm"),
                  lineStr.contains("--csrf_token") else { continue }

            let parts = lineStr.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2 else { continue }
            let pid = parts[0]
            let cmdline = parts[1...].joined(separator: " ")

            guard let tokenRange = cmdline.range(of: "--csrf_token") else { continue }
            let after = cmdline[tokenRange.upperBound...]
            guard let token = after.split(separator: " ", omittingEmptySubsequences: true).first else { continue }

            let ports = getPorts(forPID: pid)
            servers.append(RunningServer(pid: pid, csrfToken: String(token), ports: ports))
        }
        return servers
    }

    private func getPorts(forPID pid: String) -> [Int] {
        guard let output = runProcess("/usr/sbin/lsof", ["-a", "-i", "-P", "-n", "-p", pid]) else {
            return []
        }

        var ports: [Int] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let lineStr = String(line)
            guard lineStr.contains("(LISTEN)"),
                  let range = lineStr.range(of: "127.0.0.1:") else { continue }
            let after = lineStr[range.upperBound...]
            guard let portToken = after.split(separator: " ", omittingEmptySubsequences: true).first,
                  let port = Int(portToken) else { continue }
            if !ports.contains(port) { ports.append(port) }
        }
        return ports
    }

    private func runProcess(_ launchPath: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    // MARK: Credentials

    private struct LoadedCredentials {
        let creds: GoogleOAuthCreds
        let email: String
    }

    private func loadCredentials() throws -> LoadedCredentials {
        let home = NSHomeDirectory()
        let credsPath = home + "/.gemini/oauth_creds.json"

        guard FileManager.default.fileExists(atPath: credsPath) else {
            throw LanguageServerError.credentialsNotFound
        }

        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: credsPath))
        } catch {
            throw LanguageServerError.credentialsUnreadable(error.localizedDescription)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let creds: GoogleOAuthCreds
        do {
            creds = try decoder.decode(GoogleOAuthCreds.self, from: data)
        } catch {
            throw LanguageServerError.credentialsUnreadable(error.localizedDescription)
        }

        var email = "Gemini Account"
        let accountsPath = home + "/.gemini/google_accounts.json"
        if let accountsData = try? Data(contentsOf: URL(fileURLWithPath: accountsPath)),
           let json = try? JSONSerialization.jsonObject(with: accountsData) as? [String: Any],
           let active = json["active"] as? String {
            email = active
        }

        return LoadedCredentials(creds: creds, email: email)
    }

    // MARK: RPC helpers

    private func makeSession(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        return URLSession(configuration: config, delegate: LocalhostTrustDelegate(), delegateQueue: nil)
    }

    private func post(
        session: URLSession,
        port: Int,
        method: String,
        csrfToken: String,
        body: [String: Any]
    ) async -> (Data, HTTPURLResponse)? {
        guard let url = URL(string: "https://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/\(method)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            return (data, http)
        } catch {
            return nil
        }
    }

    private func tryGetUserStatus(
        port: Int,
        csrfToken: String,
        accessToken: String,
        timeout: TimeInterval
    ) async -> GetUserStatusResponse? {
        let session = makeSession(timeout: timeout)
        let payload: [String: Any] = [
            "metadata": [
                "ideName": "antigravity",
                "apiKey": accessToken,
                "locale": "en-US",
                "os": "macOS",
                "ideVersion": "0.0.0",
                "extensionName": "google.antigravity",
                "extensionPath": extensionPath,
                "deviceFingerprint": "usagewatcher",
                "triggerId": "menubar"
            ]
        ]

        guard let (data, http) = await post(session: session, port: port, method: "GetUserStatus", csrfToken: csrfToken, body: payload),
              (200...299).contains(http.statusCode) else {
            return nil
        }

        return try? JSONDecoder().decode(GetUserStatusResponse.self, from: data)
    }

    private func configHasModels(_ response: GetUserStatusResponse) -> Bool {
        let config = response.cascadeModelConfigData ?? response.userStatus?.cascadeModelConfigData
        return config?.clientModelConfigs != nil
    }

    // MARK: Fallback spawn

    private func findFreePort() -> Int? {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let sockFD = socket(AF_INET, SOCK_STREAM, 0)
        guard sockFD >= 0 else { return nil }
        defer { close(sockFD) }

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(sockFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }

        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let getResult = withUnsafeMutablePointer(to: &actual) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(sockFD, sa, &len)
            }
        }
        guard getResult == 0 else { return nil }
        return Int(UInt16(bigEndian: actual.sin_port))
    }

    private func encodeVarint(_ value: UInt64) -> [UInt8] {
        var v = value
        var buf: [UInt8] = []
        while v >= 0x80 {
            buf.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        buf.append(UInt8(v & 0x7F))
        return buf
    }

    private func encodeStringField(_ fieldNumber: UInt32, _ value: String) -> [UInt8] {
        let key = (fieldNumber << 3) | 2
        var buf = encodeVarint(UInt64(key))
        let bytes = Array(value.utf8)
        buf.append(contentsOf: encodeVarint(UInt64(bytes.count)))
        buf.append(contentsOf: bytes)
        return buf
    }

    private func buildHandshakeMetadata(accessToken: String) -> Data {
        var out: [UInt8] = []
        out.append(contentsOf: encodeStringField(1, "antigravity"))
        out.append(contentsOf: encodeStringField(3, accessToken))
        out.append(contentsOf: encodeStringField(4, "en-US"))
        out.append(contentsOf: encodeStringField(5, "macOS"))
        out.append(contentsOf: encodeStringField(7, "0.0.0"))
        out.append(contentsOf: encodeStringField(12, "google.antigravity"))
        out.append(contentsOf: encodeStringField(17, extensionPath))
        out.append(contentsOf: encodeStringField(24, "usagewatcher"))
        out.append(contentsOf: encodeStringField(25, "menubar"))
        return Data(out)
    }

    private func rfc3339(fromMillis millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private func spawnAndFetch(creds: LoadedCredentials) async throws -> AntigravityQuotaSnapshot {
        guard let port = findFreePort() else { throw LanguageServerError.noFreePort }
        let csrfToken = String(UInt64(DispatchTime.now().uptimeNanoseconds), radix: 16)
        let home = NSHomeDirectory()
        let geminiDir = home + "/.gemini"

        let logPath = geminiDir + "/antigravity_ls.log"
        FileManager.default.createFile(atPath: logPath, contents: nil)
        guard let logHandle = FileHandle(forWritingAtPath: logPath) else {
            throw LanguageServerError.spawnFailed("Could not open log file at \(logPath)")
        }
        defer { try? logHandle.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = [
            "-https_server_port", String(port),
            "-enable_lsp=false",
            "-csrf_token", csrfToken,
            "-cloud_code_endpoint", "https://daily-cloudcode-pa.googleapis.com",
            "-gemini_dir", geminiDir,
            "-app_data_dir", "antigravity-ide"
        ]

        let stdinPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = logHandle
        process.standardError = logHandle

        do {
            try process.run()
        } catch {
            throw LanguageServerError.spawnFailed(error.localizedDescription)
        }

        // Ensure we always terminate a server we spawned.
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        // Write handshake metadata to stdin, then close it.
        let metadata = buildHandshakeMetadata(accessToken: creds.creds.accessToken)
        stdinPipe.fileHandleForWriting.write(metadata)
        try? stdinPipe.fileHandleForWriting.close()

        // Poll GetStatus until ready.
        let pollSession = makeSession(timeout: 0.5)
        var ready = false
        for _ in 0..<15 {
            if let (_, http) = await post(session: pollSession, port: port, method: "GetStatus", csrfToken: csrfToken, body: [:]),
               (200...299).contains(http.statusCode) {
                ready = true
                break
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        guard ready else { throw LanguageServerError.statusNeverReady }

        // SaveOAuthTokenInfo.
        let savePayload: [String: Any] = [
            "tokenInfo": [
                "accessToken": creds.creds.accessToken,
                "tokenType": creds.creds.tokenType,
                "refreshToken": creds.creds.refreshToken,
                "expiry": rfc3339(fromMillis: creds.creds.expiryDate)
            ]
        ]
        guard let (_, saveHTTP) = await post(session: pollSession, port: port, method: "SaveOAuthTokenInfo", csrfToken: csrfToken, body: savePayload),
              (200...299).contains(saveHTTP.statusCode) else {
            throw LanguageServerError.saveOAuthFailed("SaveOAuthTokenInfo did not return 2xx")
        }

        // GetUserStatus retry loop.
        var statusResponse: GetUserStatusResponse?
        for _ in 0..<20 {
            if let response = await tryGetUserStatus(
                port: port,
                csrfToken: csrfToken,
                accessToken: creds.creds.accessToken,
                timeout: 0.8
            ), configHasModels(response) {
                statusResponse = response
                break
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }

        guard let finalResponse = statusResponse else {
            throw LanguageServerError.userStatusFailed("GetUserStatus never returned a usable cascadeModelConfigData")
        }

        return parseUserStatus(finalResponse, email: creds.email)
    }

    // MARK: Parsing (Section 6)

    private func parseUserStatus(_ response: GetUserStatusResponse, email: String) -> AntigravityQuotaSnapshot {
        let config = response.cascadeModelConfigData ?? response.userStatus?.cascadeModelConfigData

        var models: [AntigravityModelQuota] = []
        for config in config?.clientModelConfigs ?? [] {
            let label = config.label ?? "Unknown Gemini Model"
            let modelId = config.modelOrAlias?.model ?? config.modelOrAlias?.alias ?? "gemini-model"

            let remainingFraction = config.quotaInfo?.remainingFraction ?? 1.0
            let remainingPercent = UInt32(min(max((remainingFraction * 100).rounded(), 0), 100))
            let usedPercent = min(100 - remainingPercent, 100)
            let isExhausted = remainingPercent == 0
            let timeUntilReset = config.quotaInfo?.resetTime.flatMap(formatResetTime)

            models.append(AntigravityModelQuota(
                label: label,
                modelId: modelId,
                remainingPercent: remainingPercent,
                usedPercent: usedPercent,
                isExhausted: isExhausted,
                timeUntilReset: timeUntilReset
            ))
        }

        return AntigravityQuotaSnapshot(email: email, planLabel: "Gemini Pro / Max", models: models)
    }

    private func formatResetTime(_ rfc3339String: String) -> String? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var resetDate = formatter.date(from: rfc3339String)
        if resetDate == nil {
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            resetDate = formatter.date(from: rfc3339String)
        }
        guard let resetDate else { return nil }

        let now = Date()
        guard resetDate > now else { return "now" }
        return Formatting.duration(resetDate.timeIntervalSince(now))
    }
}
