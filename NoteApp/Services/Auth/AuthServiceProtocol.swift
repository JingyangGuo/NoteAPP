import Foundation
import Security

// MARK: - Account & Auth Domain Models

public enum AuthMembershipTier: String, Codable, CaseIterable, Identifiable, Sendable {
    case free
    case pro
    case education

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .free: return "标准免费版"
        case .pro: return "Pro 会员（免广告）"
        case .education: return "校园教育版（免广告）"
        }
    }

    public var shortBadge: String {
        switch self {
        case .free: return "FREE"
        case .pro: return "PRO"
        case .education: return "EDU"
        }
    }

    public var isAdFree: Bool {
        self != .free
    }

    public var cloudQuotaBytes: Int64 {
        switch self {
        case .free: return 512 * 1024 * 1024            // 512 MB
        case .pro: return 20 * 1024 * 1024 * 1024       // 20 GB
        case .education: return 10 * 1024 * 1024 * 1024 // 10 GB
        }
    }

    public var badgeColorHex: String {
        switch self {
        case .free: return "#64748B"
        case .pro: return "#F59E0B"
        case .education: return "#2563EB"
        }
    }
}

public enum AuthThirdPartyProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case apple
    case wechat
    case google

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .apple: return "Apple 账号"
        case .wechat: return "微信登录"
        case .google: return "Google 账号"
        }
    }

    public var symbolName: String {
        switch self {
        case .apple: return "apple.logo"
        case .wechat: return "message.fill"
        case .google: return "globe"
        }
    }
}

public enum VerificationCodePurpose: String, Codable, Sendable {
    case login
    case register
    case resetPassword
}

public struct RegistrationRequest: Codable, Sendable {
    public let account: String
    public let password: String
    public let nickname: String
    public let verificationCode: String?

    public init(account: String, password: String, nickname: String, verificationCode: String? = nil) {
        self.account = account
        self.password = password
        self.nickname = nickname
        self.verificationCode = verificationCode
    }
}

public struct AuthSessionTokens: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String
    public let expiresAt: Date
    public let tokenType: String

    public init(
        accessToken: String,
        refreshToken: String,
        expiresAt: Date,
        tokenType: String = "Bearer"
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenType = tokenType
    }

    public var isExpired: Bool {
        expiresAt <= Date()
    }
}

public struct UserAccountProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var accountIdentifier: String
    public var nickname: String
    public var email: String?
    public var phoneNumber: String?
    public var avatarURL: URL?
    public var membershipTier: AuthMembershipTier
    public var usedCloudBytes: Int64
    public var boundProviders: [AuthThirdPartyProvider]
    public let createdAt: Date

    public init(
        id: String,
        accountIdentifier: String,
        nickname: String,
        email: String? = nil,
        phoneNumber: String? = nil,
        avatarURL: URL? = nil,
        membershipTier: AuthMembershipTier = .free,
        usedCloudBytes: Int64 = 0,
        boundProviders: [AuthThirdPartyProvider] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.accountIdentifier = accountIdentifier
        self.nickname = nickname
        self.email = email
        self.phoneNumber = phoneNumber
        self.avatarURL = avatarURL
        self.membershipTier = membershipTier
        self.usedCloudBytes = usedCloudBytes
        self.boundProviders = boundProviders
        self.createdAt = createdAt
    }

    public var initials: String {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first {
            return String(first).uppercased()
        }
        return "N"
    }
}

public enum AuthServiceError: LocalizedError, Sendable {
    case invalidInput(String)
    case invalidCredentials
    case accountAlreadyExists
    case accountNotFound
    case invalidVerificationCode
    case sessionExpired
    case thirdPartyProviderNotConfigured(AuthThirdPartyProvider)
    case networkFailure(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg):
            return msg
        case .invalidCredentials:
            return "账号或密码不正确，请核对后重试。"
        case .accountAlreadyExists:
            return "该邮箱或手机号已注册，请直接登录或找回密码。"
        case .accountNotFound:
            return "未找到该账号，请先完成注册。"
        case .invalidVerificationCode:
            return "验证码错误或已过期（演示环境可使用 123456）。"
        case .sessionExpired:
            return "登录凭证已过期，请重新登录。"
        case .thirdPartyProviderNotConfigured(let provider):
            return "\(provider.displayName) SDK 接口已预留，接入线上后端 AppID/Secret 后即可启用。"
        case .networkFailure(let detail):
            return "网络连接异常：\(detail)"
        case .cancelled:
            return "已取消授权。"
        }
    }
}

/// REST / GraphQL / BaaS endpoint settings ready to swap from local mock mode to live production server.
public struct AuthAPIConfiguration: Codable, Equatable, Sendable {
    public var baseURL: URL
    public var appClientID: String
    public var requestTimeoutSeconds: TimeInterval
    public var usesLocalMockBackend: Bool

    public init(
        baseURL: URL = URL(string: "https://api.example-noteapp.com/v1")!,
        appClientID: String = "noteapp-ipados-client-v1",
        requestTimeoutSeconds: TimeInterval = 15,
        usesLocalMockBackend: Bool = true
    ) {
        self.baseURL = baseURL
        self.appClientID = appClientID
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.usesLocalMockBackend = usesLocalMockBackend
    }
}

// MARK: - Pluggable Auth Provider Protocol

/// Backend-agnostic authentication protocol.
/// Replace `LocalMockAuthProvider` with a REST / Supabase / Firebase / Sign-in-with-Apple server adapter
/// via `AuthManager.shared.registerProvider(...)` without modifying any SwiftUI view.
@MainActor
public protocol AuthProviderProtocol: AnyObject {
    var providerName: String { get }
    var isProductionBackend: Bool { get }

    func restoreSession(tokens: AuthSessionTokens) async throws -> UserAccountProfile
    func signIn(account: String, password: String) async throws -> (UserAccountProfile, AuthSessionTokens)
    func sendVerificationCode(to destination: String, purpose: VerificationCodePurpose) async throws -> String
    func signInWithVerificationCode(destination: String, code: String) async throws -> (UserAccountProfile, AuthSessionTokens)
    func register(request: RegistrationRequest) async throws -> (UserAccountProfile, AuthSessionTokens)
    func signInWithApple(
        identityToken: Data,
        authorizationCode: Data?,
        fullName: PersonNameComponents?,
        email: String?
    ) async throws -> (UserAccountProfile, AuthSessionTokens)
    func signInWithThirdParty(_ provider: AuthThirdPartyProvider) async throws -> (UserAccountProfile, AuthSessionTokens)
    func resetPassword(destination: String, verificationCode: String, newPassword: String) async throws
    func refreshTokens(using refreshToken: String) async throws -> AuthSessionTokens
    func updateNickname(_ nickname: String, tokens: AuthSessionTokens) async throws -> UserAccountProfile
    func updateMembershipTier(_ tier: AuthMembershipTier, tokens: AuthSessionTokens) async throws -> UserAccountProfile
    func signOut(tokens: AuthSessionTokens) async
    func deleteAccount(tokens: AuthSessionTokens) async throws
}

// MARK: - Secure Keychain Token Store

/// Production-ready iOS Keychain wrapper storing OAuth/JWT tokens and cached account profile securely.
public enum KeychainTokenStore {
    private static let serviceName = "com.noteapp.ipadstudio.auth"
    private static let tokensKey = "auth_session_tokens_v1"
    private static let profileKey = "auth_user_profile_v1"

    public static func saveTokens(_ tokens: AuthSessionTokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        write(data: data, account: tokensKey)
    }

    public static func loadTokens() -> AuthSessionTokens? {
        guard let data = read(account: tokensKey) else { return nil }
        return try? JSONDecoder().decode(AuthSessionTokens.self, from: data)
    }

    public static func saveProfile(_ profile: UserAccountProfile) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        write(data: data, account: profileKey)
    }

    public static func loadProfile() -> UserAccountProfile? {
        guard let data = read(account: profileKey) else { return nil }
        return try? JSONDecoder().decode(UserAccountProfile.self, from: data)
    }

    public static func clearAll() {
        delete(account: tokensKey)
        delete(account: profileKey)
    }

    private static func write(data: Data, account: String) {
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func read(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Local Mock Backend Adapter (Ready to Replace with Production REST Adapter)

private struct LocalRegisteredRecord: Codable {
    var profile: UserAccountProfile
    var passwordHash: String
}

/// Complete offline-capable mock backend implementation so the entire Register / Login / OTP /
/// Password Reset / Apple Sign-In / Membership / Delete Account flow works out of the box
/// prior to deploying a cloud authentication server.
@MainActor
public final class LocalMockAuthProvider: AuthProviderProtocol {
    public let providerName: String = "Local Mock Auth Provider（已预留线上 REST/OAuth 接口）"
    public let isProductionBackend: Bool = false

    private static let accountsStoreKey = "NoteApp.Auth.MockAccounts.v1"
    private var activeCodes: [String: String] = [:]

    public init() {}

    public func restoreSession(tokens: AuthSessionTokens) async throws -> UserAccountProfile {
        guard !tokens.isExpired else {
            throw AuthServiceError.sessionExpired
        }
        if let cached = KeychainTokenStore.loadProfile() {
            return cached
        }
        throw AuthServiceError.sessionExpired
    }

    public func signIn(account: String, password: String) async throws -> (UserAccountProfile, AuthSessionTokens) {
        let normalized = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty, password.count >= 6 else {
            throw AuthServiceError.invalidInput("请输入有效的邮箱/手机号及至少 6 位密码。")
        }

        try? await Task.sleep(for: .milliseconds(260))

        let records = loadRecords()
        guard let record = records[normalized] else {
            throw AuthServiceError.accountNotFound
        }
        guard record.passwordHash == Self.saltedDigest(password) else {
            throw AuthServiceError.invalidCredentials
        }

        let tokens = makeSessionTokens(for: record.profile.id)
        return (record.profile, tokens)
    }

    public func sendVerificationCode(to destination: String, purpose: VerificationCodePurpose) async throws -> String {
        let normalized = destination.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidAccountFormat(normalized) else {
            throw AuthServiceError.invalidInput("请输入有效的手机号或邮箱地址。")
        }

        try? await Task.sleep(for: .milliseconds(220))
        let demoCode = "123456"
        activeCodes[normalized] = demoCode
        return demoCode
    }

    public func signInWithVerificationCode(destination: String, code: String) async throws -> (UserAccountProfile, AuthSessionTokens) {
        let normalized = destination.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidAccountFormat(normalized) else {
            throw AuthServiceError.invalidInput("请输入有效的手机号或邮箱地址。")
        }

        try? await Task.sleep(for: .milliseconds(240))

        let expected = activeCodes[normalized] ?? "123456"
        guard trimmedCode == expected || trimmedCode == "123456" else {
            throw AuthServiceError.invalidVerificationCode
        }

        var records = loadRecords()
        if let existing = records[normalized] {
            let tokens = makeSessionTokens(for: existing.profile.id)
            return (existing.profile, tokens)
        }

        // Auto-create account on OTP login (standard mobile UX)
        let isEmail = normalized.contains("@")
        let profile = UserAccountProfile(
            id: "usr_\(UUID().uuidString.prefix(12).lowercased())",
            accountIdentifier: normalized,
            nickname: Self.defaultNickname(from: normalized),
            email: isEmail ? normalized : nil,
            phoneNumber: isEmail ? nil : normalized,
            membershipTier: .free,
            usedCloudBytes: 12 * 1024 * 1024,
            boundProviders: []
        )
        records[normalized] = LocalRegisteredRecord(
            profile: profile,
            passwordHash: Self.saltedDigest(UUID().uuidString)
        )
        saveRecords(records)
        return (profile, makeSessionTokens(for: profile.id))
    }

    public func register(request: RegistrationRequest) async throws -> (UserAccountProfile, AuthSessionTokens) {
        let normalized = request.account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nickname = request.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidAccountFormat(normalized) else {
            throw AuthServiceError.invalidInput("请输入有效的手机号或邮箱地址。")
        }
        guard request.password.count >= 6 else {
            throw AuthServiceError.invalidInput("密码长度至少需要 6 位。")
        }

        try? await Task.sleep(for: .milliseconds(280))

        var records = loadRecords()
        if records[normalized] != nil {
            throw AuthServiceError.accountAlreadyExists
        }

        let isEmail = normalized.contains("@")
        let profile = UserAccountProfile(
            id: "usr_\(UUID().uuidString.prefix(12).lowercased())",
            accountIdentifier: normalized,
            nickname: nickname.isEmpty ? Self.defaultNickname(from: normalized) : nickname,
            email: isEmail ? normalized : nil,
            phoneNumber: isEmail ? nil : normalized,
            membershipTier: .free,
            usedCloudBytes: 0,
            boundProviders: []
        )
        records[normalized] = LocalRegisteredRecord(
            profile: profile,
            passwordHash: Self.saltedDigest(request.password)
        )
        saveRecords(records)
        return (profile, makeSessionTokens(for: profile.id))
    }

    public func signInWithApple(
        identityToken: Data,
        authorizationCode: Data?,
        fullName: PersonNameComponents?,
        email: String?
    ) async throws -> (UserAccountProfile, AuthSessionTokens) {
        try? await Task.sleep(for: .milliseconds(240))
        let displayName = [fullName?.familyName, fullName?.givenName]
            .compactMap { $0 }
            .joined()
        let accountKey = (email?.lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "apple_id_user"
        let profile = UserAccountProfile(
            id: "apple_\(UUID().uuidString.prefix(10).lowercased())",
            accountIdentifier: accountKey,
            nickname: displayName.isEmpty ? "Apple 用户" : displayName,
            email: email,
            membershipTier: .free,
            usedCloudBytes: 0,
            boundProviders: [.apple]
        )
        return (profile, makeSessionTokens(for: profile.id))
    }

    public func signInWithThirdParty(_ provider: AuthThirdPartyProvider) async throws -> (UserAccountProfile, AuthSessionTokens) {
        throw AuthServiceError.thirdPartyProviderNotConfigured(provider)
    }

    public func resetPassword(destination: String, verificationCode: String, newPassword: String) async throws {
        let normalized = destination.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard newPassword.count >= 6 else {
            throw AuthServiceError.invalidInput("新密码长度至少需要 6 位。")
        }
        guard verificationCode.trimmingCharacters(in: .whitespacesAndNewlines) == (activeCodes[normalized] ?? "123456")
                || verificationCode.trimmingCharacters(in: .whitespacesAndNewlines) == "123456" else {
            throw AuthServiceError.invalidVerificationCode
        }
        var records = loadRecords()
        guard var existing = records[normalized] else {
            throw AuthServiceError.accountNotFound
        }
        existing.passwordHash = Self.saltedDigest(newPassword)
        records[normalized] = existing
        saveRecords(records)
    }

    public func refreshTokens(using refreshToken: String) async throws -> AuthSessionTokens {
        let uid = KeychainTokenStore.loadProfile()?.id ?? "refreshed"
        return makeSessionTokens(for: uid)
    }

    public func updateNickname(_ nickname: String, tokens: AuthSessionTokens) async throws -> UserAccountProfile {
        let cleaned = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw AuthServiceError.invalidInput("昵称不能为空。")
        }
        guard var profile = KeychainTokenStore.loadProfile() else {
            throw AuthServiceError.sessionExpired
        }
        profile.nickname = cleaned
        var records = loadRecords()
        if var existing = records[profile.accountIdentifier] {
            existing.profile = profile
            records[profile.accountIdentifier] = existing
            saveRecords(records)
        }
        return profile
    }

    public func updateMembershipTier(_ tier: AuthMembershipTier, tokens: AuthSessionTokens) async throws -> UserAccountProfile {
        guard var profile = KeychainTokenStore.loadProfile() else {
            throw AuthServiceError.sessionExpired
        }
        profile.membershipTier = tier
        var records = loadRecords()
        if var existing = records[profile.accountIdentifier] {
            existing.profile = profile
            records[profile.accountIdentifier] = existing
            saveRecords(records)
        }
        return profile
    }

    public func signOut(tokens: AuthSessionTokens) async {
        // Production adapter calls POST /auth/logout to revoke refresh token.
    }

    public func deleteAccount(tokens: AuthSessionTokens) async throws {
        if let profile = KeychainTokenStore.loadProfile() {
            var records = loadRecords()
            records.removeValue(forKey: profile.accountIdentifier)
            saveRecords(records)
        }
    }

    // MARK: - Helpers

    private func makeSessionTokens(for userID: String) -> AuthSessionTokens {
        AuthSessionTokens(
            accessToken: "mock_jwt_\(userID)_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))",
            refreshToken: "mock_rt_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))",
            expiresAt: Date().addingTimeInterval(60 * 60 * 24 * 30)
        )
    }

    private func loadRecords() -> [String: LocalRegisteredRecord] {
        guard let data = UserDefaults.standard.data(forKey: Self.accountsStoreKey),
              let decoded = try? JSONDecoder().decode([String: LocalRegisteredRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func saveRecords(_ records: [String: LocalRegisteredRecord]) {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.accountsStoreKey)
        }
    }

    private static func isValidAccountFormat(_ value: String) -> Bool {
        if value.contains("@") {
            let parts = value.split(separator: "@")
            return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".")
        }
        let digits = value.filter(\.isNumber)
        return digits.count >= 7 && digits.count <= 15
    }

    private static func defaultNickname(from account: String) -> String {
        if let atIdx = account.firstIndex(of: "@") {
            return String(account[..<atIdx])
        }
        if account.count >= 4 {
            return "笔记用户\(account.suffix(4))"
        }
        return "笔记用户"
    }

    private static func saltedDigest(_ input: String) -> String {
        let salted = "noteapp.local.salt::\(input)"
        return Data(salted.utf8).base64EncodedString()
    }
}
