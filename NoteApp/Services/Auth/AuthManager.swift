import Foundation
import Observation

/// Central observable account & session manager bridging `AuthProviderProtocol`,
/// Keychain token persistence, SwiftUI views, and `AdManager` VIP ad-free synchronization.
@MainActor
@Observable
public final class AuthManager {
    public static let shared = AuthManager()

    public private(set) var provider: AuthProviderProtocol
    public private(set) var apiConfiguration: AuthAPIConfiguration
    public private(set) var currentUser: UserAccountProfile?
    public private(set) var sessionTokens: AuthSessionTokens?
    public private(set) var isBusy: Bool = false
    public var lastErrorMessage: String?
    public var lastStatusBanner: String?

    public var isSignedIn: Bool {
        currentUser != nil && sessionTokens != nil
    }

    private init() {
        self.provider = LocalMockAuthProvider()
        self.apiConfiguration = AuthAPIConfiguration()
        self.currentUser = KeychainTokenStore.loadProfile()
        self.sessionTokens = KeychainTokenStore.loadTokens()
        syncAdFreeMembershipState()
    }

    // MARK: - Provider Configuration

    /// Swap in a production cloud backend provider (REST / Supabase / Firebase) during `NoteStudioApp.init()`.
    public func registerProvider(
        _ newProvider: AuthProviderProtocol,
        configuration: AuthAPIConfiguration
    ) {
        self.provider = newProvider
        self.apiConfiguration = configuration
    }

    /// Attempts to silently validate or refresh the saved Keychain session on launch.
    public func restoreSessionOnLaunch() async {
        guard let savedTokens = KeychainTokenStore.loadTokens() else {
            syncAdFreeMembershipState()
            return
        }

        do {
            var activeTokens = savedTokens
            if activeTokens.isExpired {
                activeTokens = try await provider.refreshTokens(using: activeTokens.refreshToken)
                KeychainTokenStore.saveTokens(activeTokens)
            }
            let profile = try await provider.restoreSession(tokens: activeTokens)
            applySignedInState(profile: profile, tokens: activeTokens)
        } catch {
            // Keep graceful signed-out state if token can no longer be refreshed
            clearLocalSession()
        }
    }

    // MARK: - Auth Actions

    public func signIn(account: String, password: String) async -> Bool {
        await runAuthOperation {
            let (profile, tokens) = try await self.provider.signIn(account: account, password: password)
            self.applySignedInState(profile: profile, tokens: tokens)
            self.lastStatusBanner = "欢迎回来，\(profile.nickname)"
        }
    }

    public func sendVerificationCode(to destination: String, purpose: VerificationCodePurpose) async -> String? {
        isBusy = true
        lastErrorMessage = nil
        defer { isBusy = false }
        do {
            let codeHint = try await provider.sendVerificationCode(to: destination, purpose: purpose)
            lastStatusBanner = provider.isProductionBackend
                ? "验证码已发送，请查收。"
                : "验证码已发送（本地联调演示码：\(codeHint)）"
            return codeHint
        } catch {
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }

    public func signInWithVerificationCode(destination: String, code: String) async -> Bool {
        await runAuthOperation {
            let (profile, tokens) = try await self.provider.signInWithVerificationCode(
                destination: destination,
                code: code
            )
            self.applySignedInState(profile: profile, tokens: tokens)
            self.lastStatusBanner = "已通过验证码登录：\(profile.nickname)"
        }
    }

    public func register(account: String, password: String, nickname: String, verificationCode: String?) async -> Bool {
        await runAuthOperation {
            let req = RegistrationRequest(
                account: account,
                password: password,
                nickname: nickname,
                verificationCode: verificationCode
            )
            let (profile, tokens) = try await self.provider.register(request: req)
            self.applySignedInState(profile: profile, tokens: tokens)
            self.lastStatusBanner = "注册成功，已自动登录"
        }
    }

    public func signInWithApple(
        identityToken: Data,
        authorizationCode: Data?,
        fullName: PersonNameComponents?,
        email: String?
    ) async -> Bool {
        await runAuthOperation {
            let (profile, tokens) = try await self.provider.signInWithApple(
                identityToken: identityToken,
                authorizationCode: authorizationCode,
                fullName: fullName,
                email: email
            )
            self.applySignedInState(profile: profile, tokens: tokens)
            self.lastStatusBanner = "已通过 Apple 账号登录"
        }
    }

    public func signInWithThirdParty(_ thirdParty: AuthThirdPartyProvider) async -> Bool {
        await runAuthOperation {
            let (profile, tokens) = try await self.provider.signInWithThirdParty(thirdParty)
            self.applySignedInState(profile: profile, tokens: tokens)
            self.lastStatusBanner = "已通过 \(thirdParty.displayName) 登录"
        }
    }

    public func resetPassword(destination: String, verificationCode: String, newPassword: String) async -> Bool {
        await runAuthOperation {
            try await self.provider.resetPassword(
                destination: destination,
                verificationCode: verificationCode,
                newPassword: newPassword
            )
            self.lastStatusBanner = "密码已重置，请使用新密码登录"
        }
    }

    public func updateNickname(_ nickname: String) async -> Bool {
        guard let tokens = sessionTokens else { return false }
        return await runAuthOperation {
            let updated = try await self.provider.updateNickname(nickname, tokens: tokens)
            self.applySignedInState(profile: updated, tokens: tokens)
            self.lastStatusBanner = "已更新昵称"
        }
    }

    public func updateMembershipTier(_ tier: AuthMembershipTier) async -> Bool {
        guard let tokens = sessionTokens else { return false }
        return await runAuthOperation {
            let updated = try await self.provider.updateMembershipTier(tier, tokens: tokens)
            self.applySignedInState(profile: updated, tokens: tokens)
            self.lastStatusBanner = "已切换为\(tier.displayName)"
        }
    }

    public func signOut() async {
        isBusy = true
        if let tokens = sessionTokens {
            await provider.signOut(tokens: tokens)
        }
        clearLocalSession()
        lastStatusBanner = "已安全退出登录"
        isBusy = false
    }

    public func deleteAccount() async -> Bool {
        guard let tokens = sessionTokens else { return false }
        return await runAuthOperation {
            try await self.provider.deleteAccount(tokens: tokens)
            self.clearLocalSession()
            self.lastStatusBanner = "账号已注销，本地登录凭证已清除"
        }
    }

    // MARK: - Internal State Helpers

    private func runAuthOperation(_ operation: @MainActor () async throws -> Void) async -> Bool {
        isBusy = true
        lastErrorMessage = nil
        defer { isBusy = false }
        do {
            try await operation()
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    private func applySignedInState(profile: UserAccountProfile, tokens: AuthSessionTokens) {
        currentUser = profile
        sessionTokens = tokens
        KeychainTokenStore.saveProfile(profile)
        KeychainTokenStore.saveTokens(tokens)
        syncAdFreeMembershipState()
    }

    private func clearLocalSession() {
        currentUser = nil
        sessionTokens = nil
        KeychainTokenStore.clearAll()
        syncAdFreeMembershipState()
    }

    private func syncAdFreeMembershipState() {
        AdManager.shared.isAdFreeUser = currentUser?.membershipTier.isAdFree ?? false
    }
}
