// MARK: BarkoGram — custom notification transport settings and client.
import Foundation
import Security
import RGAppGroupIdentifier
import RGStrings

public enum RGNotificationBackendError: LocalizedError {
    case invalidURL
    case insecureURL
    case notConfigured
    case unavailableStorage
    case invalidToken
    case serialization
    case http(Int, String)
    case barkRejected(String)
    case keychain(OSStatus)

    public var errorDescription: String? { localizedDescription(language: "en") }

    public func localizedDescription(language: String) -> String {
        switch self {
        case .invalidURL: return rgFeatureI18n("Bark.Error.InvalidURL", language)
        case .insecureURL: return rgFeatureI18n("Bark.Error.InsecureURL", language)
        case .notConfigured: return rgFeatureI18n("Bark.Error.NotConfigured", language)
        case .unavailableStorage: return rgFeatureI18n("Bark.Error.UnavailableStorage", language)
        case .invalidToken: return rgFeatureI18n("Bark.Error.InvalidToken", language)
        case .serialization: return rgFeatureI18n("Bark.Error.Serialization", language)
        case let .http(code, message): return rgFeatureI18n("Bark.Error.HTTP", language, args: String(code), message)
        case let .barkRejected(message): return rgFeatureI18n("Bark.Error.BarkRejected", language, args: message)
        case let .keychain(status): return rgFeatureI18n("Bark.Error.Keychain", language, args: String(status))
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
    private static let registrationTokenAccount = "registration-token"
    private static let barkPushURLAccount = "bark-push-url"
    private static let stateLock = NSLock()
    private static var configurationRevision = 0
    private static let maxResponseMessageLength = 4096

    private static var defaults: UserDefaults? {
        if let shared = rgSharedUserDefaults() { return shared }
        #if DEBUG
        return .standard
        #else
        return nil
        #endif
    }
    public static var hasAppGroupDefaults: Bool { rgSharedUserDefaults() != nil }
    public private(set) static var lastStorageError: OSStatus?

    private static func markStorageError(_ status: OSStatus?) {
        stateLock.lock()
        lastStorageError = status
        stateLock.unlock()
    }

    public static var backendURL: String {
        get { defaults?.string(forKey: backendURLKey) ?? "" }
        set {
            defaults?.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: backendURLKey)
            markConfigurationChanged()
        }
    }

    public static var barkEnabled: Bool {
        get { defaults?.bool(forKey: barkEnabledKey) ?? false }
        set {
            guard !newValue || hasAppGroupDefaults else {
                defaults?.set(false, forKey: barkEnabledKey)
                markStorageError(errSecMissingEntitlement)
                return
            }
            defaults?.set(newValue, forKey: barkEnabledKey)
            markConfigurationChanged()
        }
    }

    public static var barkPushURL: String {
        get {
            if let value = keychainValue(account: barkPushURLAccount), !value.isEmpty { return value }
            // One-time migration from the old UserDefaults storage. Do not retain the secret there.
            let legacy = defaults?.string(forKey: barkPushURLKey) ?? ""
            if !legacy.isEmpty {
                let status = setKeychainValue(legacy, account: barkPushURLAccount)
                markStorageError(status == errSecSuccess ? nil : status)
                if status == errSecSuccess { defaults?.removeObject(forKey: barkPushURLKey) }
            }
            return legacy
        }
        set {
            let value = normalizeURLString(newValue)
            if value.isEmpty {
                deleteKeychainValue(account: barkPushURLAccount)
            } else {
                let status = setKeychainValue(value, account: barkPushURLAccount)
                markStorageError(status == errSecSuccess ? nil : status)
                guard status == errSecSuccess else { return }
            }
            defaults?.removeObject(forKey: barkPushURLKey)
            markConfigurationChanged()
        }
    }

    public static var registrationToken: String {
        get { keychainValue(account: registrationTokenAccount) ?? "" }
        set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                deleteKeychainValue(account: registrationTokenAccount)
            } else {
                let status = setKeychainValue(value, account: registrationTokenAccount)
                markStorageError(status == errSecSuccess ? nil : status)
            }
        }
    }

    public static func normalizedURL(_ raw: String) -> URL? {
        let value = normalizeURLString(raw)
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        if scheme == "https" { return url }
        guard scheme == "http", isLoopbackHost(host) else { return nil }
        return url
    }

    public static func isConfigured() -> Bool { barkEnabled && normalizedURL(barkPushURL) != nil }
    public static func isBarkReady() -> Bool { isConfigured() && normalizedBackendURL() != nil }
    public static func normalizedBackendURL() -> URL? { normalizedURL(backendURL) }
    public static func backendConfigured() -> Bool { normalizedBackendURL() != nil }
    public static func barkConfigured() -> Bool { normalizedURL(barkPushURL) != nil }
    public static func currentBarkURL() -> URL? { normalizedURL(barkPushURL) }
    public static func currentBackendURL() -> URL? { normalizedBackendURL() }
    public static func registrationTokenValue() -> String { registrationToken }
    public static func setRegistrationToken(_ value: String) { registrationToken = value }
    public static func setBackendURL(_ value: String) { backendURL = value }
    public static func setBarkPushURL(_ value: String) { barkPushURL = value }
    public static func setBarkEnabled(_ enabled: Bool) { barkEnabled = enabled }
    public static func barkTransportEnabled() -> Bool { barkEnabled }
    public static func appGroupDefaultsAvailable() -> Bool { hasAppGroupDefaults }
    public static func clearRegistrationToken() { registrationToken = "" }
    public static func hasRegistrationToken() -> Bool { !registrationToken.isEmpty }
    public static func registrationTokenPlaceholder() -> String { hasRegistrationToken() ? "••••••••" : "" }
    public static func notifyConfigurationChanged() { NotificationCenter.default.post(name: configurationChanged, object: nil) }
    public static let configurationChanged = Notification.Name("BarkoGram.NotificationBackendChanged")
    public static func debugSummary() -> String { "backend=\(backendConfigured()), bark=\(isConfigured()), storage=\(hasAppGroupDefaults)" }

    public static func syntheticTokenHex() -> String {
        if let existing = defaults?.string(forKey: syntheticTokenKey), isValidToken(existing) { return existing.lowercased() }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return ""
        }
        let value = bytes.map { String(format: "%02x", $0) }.joined()
        defaults?.set(value, forKey: syntheticTokenKey)
        return value
    }

    public static func syntheticTokenData() -> Data { Data(hex: syntheticTokenHex()) ?? Data() }
    public static func syntheticDeviceTokenData() -> Data { syntheticTokenData() }
    public static func deviceTokenForBark() -> String { syntheticTokenHex() }
    public static func syncSyntheticDeviceForBark(sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) { syncSyntheticDevice(sandbox: sandbox, completion: completion) }

    public static func deleteDevice(tokenHex: String, completion: ((Result<Void, Error>) -> Void)? = nil) {
        guard isValidToken(tokenHex) else { completionOnMain(completion, .failure(RGNotificationBackendError.invalidToken)); return }
        guard let backend = normalizedBackendURL() else { completionOnMain(completion, .failure(RGNotificationBackendError.notConfigured)); return }
        var request = URLRequest(url: backend.appendingPathComponent("v1/device").appendingPathComponent(tokenHex), timeoutInterval: 10)
        request.httpMethod = "DELETE"
        if let token = nonEmpty(registrationToken) { request.setValue(token, forHTTPHeaderField: "X-Registration-Token") }
        execute(request, attempts: 2) { data, response, error in
            if let error { completionOnMain(completion, .failure(error)); return }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                completionOnMain(completion, .failure(RGNotificationBackendError.http(status, safeMessage(data, fallback: rgFeatureI18n("Bark.Error.DeleteFailed", "en"))))); return
            }
            completionOnMain(completion, .success(()))
        }
    }

    public static func resetBarkConfiguration() {
        let oldToken = defaults?.string(forKey: lastDeviceTokenKey)
        if let oldToken, isValidToken(oldToken), normalizedBackendURL() != nil { deleteDevice(tokenHex: oldToken) }
        barkEnabled = false
        barkPushURL = ""
        backendURL = ""
        clearRegistrationToken()
    }

    public static func syncDevice(token: Data, sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        let tokenHex = token.map { String(format: "%02x", $0) }.joined()
        guard isValidToken(tokenHex) else { completionOnMain(completion, .failure(RGNotificationBackendError.invalidToken)); return }
        defaults?.set(tokenHex, forKey: lastDeviceTokenKey)
        syncDevice(tokenHex: tokenHex, sandbox: sandbox, completion: completion)
    }

    public static func syncSyntheticDevice(sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) { syncDevice(tokenHex: syntheticTokenHex(), sandbox: sandbox, completion: completion) }

    public static func syncCurrentDevice(sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        if let token = defaults?.string(forKey: lastDeviceTokenKey), isValidToken(token) { syncDevice(tokenHex: token, sandbox: sandbox, completion: completion) }
        else { syncSyntheticDevice(sandbox: sandbox, completion: completion) }
    }

    public static func disableBark(sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        if let token = defaults?.string(forKey: lastDeviceTokenKey), isValidToken(token) { syncAPNSTransport(tokenHex: token, sandbox: sandbox, completion: completion) }
        else { deleteDevice(tokenHex: syntheticTokenHex(), completion: completion) }
    }

    public static func syncDevice(tokenHex: String, sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        guard isValidToken(tokenHex) else { completionOnMain(completion, .failure(RGNotificationBackendError.invalidToken)); return }
        guard let backend = normalizedBackendURL(), let bark = normalizedURL(barkPushURL), barkEnabled else { completionOnMain(completion, .failure(RGNotificationBackendError.notConfigured)); return }
        var request = URLRequest(url: backend.appendingPathComponent("v1/device"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("bark", forHTTPHeaderField: "X-Apollo-Transport")
        request.setValue(bark.absoluteString, forHTTPHeaderField: "X-Apollo-Transport-Endpoint")
        if let token = nonEmpty(registrationToken) { request.setValue(token, forHTTPHeaderField: "X-Registration-Token") }
        let body: [String: Any] = ["apnsToken": tokenHex, "sandbox": sandbox, "transport": "bark", "transport_endpoint": bark.absoluteString]
        guard JSONSerialization.isValidJSONObject(body), let encoded = try? JSONSerialization.data(withJSONObject: body) else { completionOnMain(completion, .failure(RGNotificationBackendError.serialization)); return }
        request.httpBody = encoded
        let revision = currentRevision()
        execute(request, attempts: 3) { data, response, error in
            guard revision == currentRevision() else { return }
            if let error { completionOnMain(completion, .failure(error)); return }
            guard let http = response as? HTTPURLResponse else { completionOnMain(completion, .failure(RGNotificationBackendError.http(0, rgFeatureI18n("Bark.Error.NoHTTPResponse", "en")))); return }
            guard (200..<300).contains(http.statusCode) else { completionOnMain(completion, .failure(RGNotificationBackendError.http(http.statusCode, safeMessage(data, fallback: rgFeatureI18n("Bark.Error.RegistrationFailed", "en"))))); return }
            completionOnMain(completion, .success(()))
        }
    }

    private static func syncAPNSTransport(tokenHex: String, sandbox: Bool, completion: ((Result<Void, Error>) -> Void)? = nil) {
        guard isValidToken(tokenHex), let backend = normalizedBackendURL() else { completionOnMain(completion, .failure(RGNotificationBackendError.notConfigured)); return }
        var request = URLRequest(url: backend.appendingPathComponent("v1/device"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("apns", forHTTPHeaderField: "X-Apollo-Transport")
        if let token = nonEmpty(registrationToken) { request.setValue(token, forHTTPHeaderField: "X-Registration-Token") }
        let body: [String: Any] = ["apnsToken": tokenHex, "sandbox": sandbox, "transport": "apns"]
        guard let encoded = try? JSONSerialization.data(withJSONObject: body) else { completionOnMain(completion, .failure(RGNotificationBackendError.serialization)); return }
        request.httpBody = encoded
        execute(request, attempts: 3) { data, response, error in
            if let error { completionOnMain(completion, .failure(error)); return }
            guard let http = response as? HTTPURLResponse else { completionOnMain(completion, .failure(RGNotificationBackendError.http(0, rgFeatureI18n("Bark.Error.NoHTTPResponse", "en")))); return }
            if (200..<300).contains(http.statusCode) { completionOnMain(completion, .success(())) }
            else { completionOnMain(completion, .failure(RGNotificationBackendError.http(http.statusCode, safeMessage(data, fallback: rgFeatureI18n("Bark.Error.RegistrationFailed", "en"))))) }
        }
    }

    public static func testBark(completion: @escaping (Result<Void, Error>) -> Void) {
        guard let url = normalizedURL(barkPushURL), barkEnabled else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.notConfigured)); return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["title": "BarkoGram", "body": rgFeatureI18n("Bark.TestSuccess", Locale.current.language.languageCode?.identifier ?? "en"), "group": "barkogram", "url": "regram://settings", "level": "active"]
        guard let encoded = try? JSONSerialization.data(withJSONObject: body) else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.serialization)); return }
        request.httpBody = encoded
        execute(request, attempts: 2) { data, response, error in
            if let error { completionOnMain(Optional(completion), .failure(error)); return }
            guard let http = response as? HTTPURLResponse else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.http(0, rgFeatureI18n("Bark.Error.NoHTTPResponse", "en")))); return }
            let text = safeMessage(data, fallback: "")
            guard http.statusCode == 200 else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.http(http.statusCode, text))); return }
            if let object = (try? JSONSerialization.jsonObject(with: data ?? Data())) as? [String: Any], let code = object["code"] as? Int, code != 200 { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.barkRejected(text))) }
            else { completionOnMain(Optional(completion), .success(())) }
        }
    }

    public static func testBackend(completion: @escaping (Result<String, Error>) -> Void) {
        guard let backend = normalizedBackendURL() else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.notConfigured)); return }
        var request = URLRequest(url: backend.appendingPathComponent("v1/health"), timeoutInterval: 10)
        if let token = nonEmpty(registrationToken) { request.setValue(token, forHTTPHeaderField: "X-Registration-Token") }
        execute(request, attempts: 2) { data, response, error in
            if let error { completionOnMain(Optional(completion), .failure(error)); return }
            guard let http = response as? HTTPURLResponse else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.http(0, rgFeatureI18n("Bark.Error.NoHTTPResponse", "en")))); return }
            let text = safeMessage(data, fallback: "")
            if (200..<300).contains(http.statusCode) { completionOnMain(Optional(completion), .success(text)) }
            else { completionOnMain(Optional(completion), .failure(RGNotificationBackendError.http(http.statusCode, text))) }
        }
    }

    private static func keychainQuery(account: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false] }
    private static func keychainValue(account: String) -> String? {
        var query = keychainQuery(account: account); query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    @discardableResult private static func setKeychainValue(_ value: String, account: String) -> OSStatus {
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(keychainQuery(account: account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound { var query = keychainQuery(account: account); attributes.forEach { query[$0.key] = $0.value }; status = SecItemAdd(query as CFDictionary, nil) }
        return status
    }
    private static func deleteKeychainValue(account: String) { SecItemDelete(keychainQuery(account: account) as CFDictionary) }

    private static func execute(_ request: URLRequest, attempts: Int, completion: @escaping (Data?, URLResponse?, Error?) -> Void) {
        URLSession.shared.dataTask(with: request) { data, response, error in
            if error != nil && attempts > 1 { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) { execute(request, attempts: attempts - 1, completion: completion) } }
            else { completion(data, response, error) }
        }.resume()
    }
    private static func markConfigurationChanged() { stateLock.lock(); configurationRevision += 1; stateLock.unlock(); notifyConfigurationChanged() }
    private static func currentRevision() -> Int { stateLock.lock(); defer { stateLock.unlock() }; return configurationRevision }
    private static func isValidToken(_ token: String) -> Bool { token.count == 64 && token.allSatisfy { $0.isHexDigit } }
    private static func isLoopbackHost(_ host: String) -> Bool { let value = host.lowercased(); return value == "localhost" || value == "127.0.0.1" || value == "::1" }
    private static func normalizeURLString(_ raw: String) -> String { var value = raw.trimmingCharacters(in: .whitespacesAndNewlines); while value.hasSuffix("/") { value.removeLast() }; return value }
    private static func nonEmpty(_ value: String) -> String? { value.isEmpty ? nil : value }
    private static func safeMessage(_ data: Data?, fallback: String) -> String { let text = data.flatMap { String(data: $0.prefix(maxResponseMessageLength), encoding: .utf8) } ?? fallback; return text.isEmpty ? fallback : text }
    private static func completionOnMain<T>(_ completion: ((Result<T, Error>) -> Void)?, _ result: Result<T, Error>) { guard let completion else { return }; DispatchQueue.main.async { completion(result) } }
}

private extension Data {
    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var result = Data(capacity: hex.count / 2); var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            result.append(byte); index = next
        }
        self = result
    }
}
