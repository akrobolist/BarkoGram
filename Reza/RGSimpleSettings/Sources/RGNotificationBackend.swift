// MARK: BarkoGram — custom notification transport settings and client.
import Foundation
import Security
import RGAppGroupIdentifier

public enum RGNotificationBackendError: LocalizedError {
    case invalidURL
    case notConfigured
    case http(Int, String)
    case barkRejected(String)
    case keychain(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "The URL must use http or https and include a host."
        case .notConfigured: return "Configure the notification backend and Bark Push URL first."
        case let .http(code, message): return "Server returned HTTP \(code): \(message)"
        case let .barkRejected(message): return "Bark rejected the notification: \(message)"
        case let .keychain(status): return "Unable to save the registration token (Keychain error \(status))."
        }
    }
}

public enum RGNotificationBackend {
    private static let backendURLKey = "BarkoGram.NotificationBackendURL"
    private static let barkEnabledKey = "BarkoGram.BarkEnabled"
    private static let barkPushURLKey = "BarkoGram.BarkPushURL"
    private static let syntheticTokenKey = "BarkoGram.BarkSyntheticDeviceToken"
    private static let lastDeviceTokenKey = "BarkoGram.LastDeviceToken"
    private static let keychainService = "BarkoGram.notification-backend"
    private static let keychainAccount = "registration-token"

    private static var defaults: UserDefaults { rgSharedUserDefaults() ?? .standard }

    public static var backendURL: String {
        get { defaults.string(forKey: backendURLKey) ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: backendURLKey) }
    }

    public static var barkEnabled: Bool {
        get { defaults.bool(forKey: barkEnabledKey) }
        set { defaults.set(newValue, forKey: barkEnabledKey) }
    }

    public static var barkPushURL: String {
        get { defaults.string(forKey: barkPushURLKey) ?? "" }
        set { defaults.set(normalizeURLString(newValue), forKey: barkPushURLKey) }
    }

    public static var registrationToken: String {
        get {
            var query = keychainQuery
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let data = result as? Data else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
        set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                SecItemDelete(keychainQuery as CFDictionary)
                return
            }
            let attributes: [String: Any] = [
                kSecValueData as String: Data(value.utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            var status = SecItemUpdate(keychainQuery as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                var query = keychainQuery
                attributes.forEach { query[$0.key] = $0.value }
                status = SecItemAdd(query as CFDictionary, nil)
            }
            if status != errSecSuccess { NSLog("BarkoGram: Keychain write failed: \(status)") }
        }
    }

    public static func normalizedURL(_ raw: String) -> URL? {
        let value = normalizeURLString(raw)
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"), url.host != nil else { return nil }
        return url
    }

    public static func isConfigured() -> Bool {
        return barkEnabled && normalizedURL(barkPushURL) != nil
    }

    public static func syntheticTokenHex() -> String {
        if let existing = defaults.string(forKey: syntheticTokenKey), existing.count == 64,
           existing.allSatisfy({ $0.isHexDigit }) { return existing.lowercased() }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let value = bytes.map { String(format: "%02x", $0) }.joined()
        defaults.set(value, forKey: syntheticTokenKey)
        return value
    }

    public static func syntheticTokenData() -> Data {
        let hex = syntheticTokenHex()
        var data = Data(capacity: 32)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            if let byte = UInt8(hex[index..<next], radix: 16) { data.append(byte) }
            index = next
        }
        return data
    }

    public static func deleteDevice(tokenHex: String, completion: ((Result<Void, Error>) -> Void)? = nil) {
        guard let backend = normalizedURL(backendURL) else {
            completionOnMain(completion, .failure(RGNotificationBackendError.notConfigured)); return
        }
        var request = URLRequest(url: backend.appendingPathComponent("v1/device/\(tokenHex)"), timeoutInterval: 10)
        request.httpMethod = "DELETE"
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { completionOnMain(completion, .failure(error)); return }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let message = data.flatMap { String(data: $0, encoding: .utf8) } ?? "Delete failed"
                completionOnMain(completion, .failure(RGNotificationBackendError.http(status, message))); return
            }
            completionOnMain(completion, .success(()))
        }.resume()
    }

    public static func setBarkEnabled(_ enabled: Bool) {
        barkEnabled = enabled
    }

    public static func isBarkReady() -> Bool {
        return isConfigured() && normalizedURL(backendURL) != nil
    }

    public static func syntheticDeviceTokenData() -> Data { syntheticTokenData() }

    public static func normalizedBackendURL() -> URL? { normalizedURL(backendURL) }

    public static func clearRegistrationToken() { registrationToken = "" }

    public static func hasRegistrationToken() -> Bool { !registrationToken.isEmpty }

    public static func registrationTokenPlaceholder() -> String { hasRegistrationToken() ? "••••••••" : "" }

    public static func backendConfigured() -> Bool { normalizedBackendURL() != nil }

    public static func barkConfigured() -> Bool { normalizedURL(barkPushURL) != nil }

    public static func currentBarkURL() -> URL? { normalizedURL(barkPushURL) }

    public static func currentBackendURL() -> URL? { normalizedBackendURL() }

    public static func registrationTokenValue() -> String { registrationToken }

    public static func setRegistrationToken(_ value: String) { registrationToken = value }

    public static func setBackendURL(_ value: String) { backendURL = value }

    public static func setBarkPushURL(_ value: String) { barkPushURL = value }

    public static func barkTransportEnabled() -> Bool { barkEnabled }

    public static func deviceTokenForBark() -> String { syntheticTokenHex() }

    public static func syncSyntheticDeviceForBark(sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        syncSyntheticDevice(sandbox: sandbox, completion: completion)
    }

    public static func notifyConfigurationChanged() {
        NotificationCenter.default.post(name: Notification.Name("BarkoGram.NotificationBackendChanged"), object: nil)
    }

    public static let configurationChanged = Notification.Name("BarkoGram.NotificationBackendChanged")

    public static func debugSummary() -> String {
        return "backend=\(backendConfigured()), bark=\(isConfigured())"
    }

    public static func appGroupDefaultsAvailable() -> Bool { rgSharedUserDefaults() != nil }

    public static func resetBarkConfiguration() {
        barkEnabled = false
        barkPushURL = ""
        backendURL = ""
        clearRegistrationToken()
    }


    public static func syncDevice(token: Data, sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        let tokenHex = token.map { String(format: "%02x", $0) }.joined()
        defaults.set(tokenHex, forKey: lastDeviceTokenKey)
        syncDevice(tokenHex: tokenHex, sandbox: sandbox, completion: completion)
    }

    public static func syncSyntheticDevice(sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        syncDevice(tokenHex: syntheticTokenHex(), sandbox: sandbox, completion: completion)
    }

    public static func syncCurrentDevice(sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        if let tokenHex = defaults.string(forKey: lastDeviceTokenKey), tokenHex.count == 64 {
            syncDevice(tokenHex: tokenHex, sandbox: sandbox, completion: completion)
        } else {
            syncSyntheticDevice(sandbox: sandbox, completion: completion)
        }
    }

    public static func disableBark(sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        if let tokenHex = defaults.string(forKey: lastDeviceTokenKey), tokenHex.count == 64 {
            syncAPNSTransport(tokenHex: tokenHex, sandbox: sandbox, completion: completion)
        } else {
            deleteDevice(tokenHex: syntheticTokenHex(), completion: completion)
        }
    }


    public static func syncDevice(tokenHex: String, sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        guard let backend = normalizedURL(backendURL) else {
            completionOnMain(completion, .failure(RGNotificationBackendError.notConfigured)); return
        }
        guard let bark = normalizedURL(barkPushURL), barkEnabled else {
            completionOnMain(completion, .failure(RGNotificationBackendError.notConfigured)); return
        }
        let endpoint = backend.appendingPathComponent("v1/device")
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("bark", forHTTPHeaderField: "X-Apollo-Transport")
        request.setValue(bark.absoluteString, forHTTPHeaderField: "X-Apollo-Transport-Endpoint")
        if !registrationToken.isEmpty { request.setValue(registrationToken, forHTTPHeaderField: "X-Registration-Token") }
        let body: [String: Any] = ["apnsToken": tokenHex, "sandbox": sandbox, "transport": "bark", "transport_endpoint": bark.absoluteString]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { completionOnMain(completion, .failure(error)); return }
            guard let http = response as? HTTPURLResponse else { completionOnMain(completion, .failure(RGNotificationBackendError.http(0, "No HTTP response"))); return }
            guard (200..<300).contains(http.statusCode) else {
                let message = data.flatMap { String(data: $0, encoding: .utf8) } ?? "Registration failed"
                completionOnMain(completion, .failure(RGNotificationBackendError.http(http.statusCode, message))); return
            }
            completionOnMain(completion, .success(()))
        }.resume()
    }

    private static func syncAPNSTransport(tokenHex: String, sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        guard let backend = normalizedURL(backendURL) else {
            completionOnMain(completion, .failure(RGNotificationBackendError.notConfigured)); return
        }
        var request = URLRequest(url: backend.appendingPathComponent("v1/device"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("apns", forHTTPHeaderField: "X-Apollo-Transport")
        if !registrationToken.isEmpty { request.setValue(registrationToken, forHTTPHeaderField: "X-Registration-Token") }
        let body: [String: Any] = ["apnsToken": tokenHex, "sandbox": sandbox, "transport": "apns"]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { completionOnMain(completion, .failure(error)); return }
            guard let http = response as? HTTPURLResponse else { completionOnMain(completion, .failure(RGNotificationBackendError.http(0, "No HTTP response"))); return }
            if (200..<300).contains(http.statusCode) {
                completionOnMain(completion, .success(()))
            } else {
                let message = data.flatMap { String(data: $0, encoding: .utf8) } ?? "Registration failed"
                completionOnMain(completion, .failure(RGNotificationBackendError.http(http.statusCode, message)))
            }
        }.resume()
    }
    public static func testBark(completion: @escaping (Result<Void, Error>) -> Void) {
        guard let url = normalizedURL(barkPushURL), barkEnabled else {
            completionOnMain(Optional(completion), .failure(RGNotificationBackendError.notConfigured)); return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "title": "BarkoGram", "body": "Bark delivery works.", "group": "barkogram",
            "url": "barkogram://settings/notifications", "level": "active"
        ])
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { completionOnMain(Optional(completion), .failure(error)); return }
            guard let http = response as? HTTPURLResponse else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.http(0, "No HTTP response"))); return }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            guard http.statusCode == 200 else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.http(http.statusCode, text))); return }
            if let object = (try? JSONSerialization.jsonObject(with: data ?? Data())) as? [String: Any],
               let code = object["code"] as? Int, code != 200 {
                completionOnMain(Optional(completion), .failure(RGNotificationBackendError.barkRejected(text)))
            } else { completionOnMain(Optional(completion), .success(())) }
        }.resume()
    }

    public static func testBackend(completion: @escaping (Result<String, Error>) -> Void) {
        guard let backend = normalizedURL(backendURL) else {
            completionOnMain(Optional(completion), .failure(RGNotificationBackendError.notConfigured)); return
        }
        let url = backend.appendingPathComponent("v1/health")
        URLSession.shared.dataTask(with: url) { data, response, error in
            if let error { completionOnMain(Optional(completion), .failure(error)); return }
            guard let http = response as? HTTPURLResponse else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.http(0, "No HTTP response"))); return }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if (200..<300).contains(http.statusCode) { completionOnMain(Optional(completion), .success(text)) }
            else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.http(http.statusCode, text))) }
        }.resume()
    }

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: keychainAccount, kSecAttrSynchronizable as String: false]
    }

    private static func normalizeURLString(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private static func completionOnMain<T>(_ completion: ((Result<T, Error>) -> Void)?, _ result: Result<T, Error>) {
        guard let completion else { return }
        DispatchQueue.main.async { completion(result) }
    }
}
