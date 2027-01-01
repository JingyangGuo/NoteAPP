import SwiftUI
import AuthenticationServices

private enum AuthFormMode: String, CaseIterable, Identifiable {
    case passwordLogin = "密码登录"
    case otpLogin = "验证码登录"
    case register = "注册账号"
    case resetPassword = "找回密码"

    var id: String { rawValue }
}

/// Complete Account, Registration, Login, Membership & Developer SDK Integration sheet.
/// Connects directly to `AuthManager.shared` and `AdManager.shared`.
public struct AccountAuthSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptiveMetrics) private var metrics

    @State private var auth = AuthManager.shared
    @State private var adManager = AdManager.shared

    @State private var formMode: AuthFormMode = .passwordLogin
    @State private var accountInput: String = ""
    @State private var passwordInput: String = ""
    @State private var confirmPasswordInput: String = ""
    @State private var nicknameInput: String = ""
    @State private var verificationCodeInput: String = ""
    @State private var agreedToTerms: Bool = true
    @State private var codeCountdownSeconds: Int = 0
    @State private var countdownTask: Task<Void, Never>?

    @State private var editingNickname: String = ""
    @State private var showDeleteConfirm: Bool = false

    public init() {}

    public var body: some View {
        NavigationStack {
            Group {
                if let user = auth.currentUser, auth.isSignedIn {
                    signedInAccountView(user: user)
                } else {
                    signedOutAuthView
                }
            }
            .navigationTitle(auth.isSignedIn ? "账户与会员中心" : "账号登录 / 注册")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onDisappear {
                countdownTask?.cancel()
            }
            .alert("永久注销账号？", isPresented: $showDeleteConfirm) {
                Button("取消", role: .cancel) {}
                Button("确认注销", role: .destructive) {
                    Task {
                        _ = await auth.deleteAccount()
                    }
                }
            } message: {
                Text("将清除云端账号绑定与本机登录凭证，本地离线笔记本数据仍保留在您的 iPad 中。")
            }
        }
        .frame(
            minWidth: metrics.safeSheetMinWidth(ideal: 520),
            minHeight: metrics.safeSheetMinHeight(ideal: 580)
        )
    }

    // MARK: - Signed-Out Login / Register Flow

    private var signedOutAuthView: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .font(.system(size: 46))
                        .foregroundStyle(Color.accentColor.gradient)

                    Text("NoteApp 云端账号体系（已预留后端接口）")
                        .font(.headline)

                    Text("支持手机号 / 邮箱注册登录、验证码登录、Sign in with Apple 及多设备 Pro 会员免广告同步。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }

            Section {
                Picker("操作类型", selection: $formMode) {
                    ForEach(AuthFormMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: formMode) { _, _ in
                    auth.lastErrorMessage = nil
                }

                TextField("手机号或邮箱地址", text: $accountInput)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                if formMode == .register {
                    TextField("昵称（选填）", text: $nicknameInput)
                        .textContentType(.nickname)
                }

                if formMode == .otpLogin || formMode == .register || formMode == .resetPassword {
                    HStack(spacing: 10) {
                        TextField("6 位验证码（联调码 123456）", text: $verificationCodeInput)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)

                        Button {
                            sendOTP()
                        } label: {
                            Text(codeCountdownSeconds > 0 ? "\(codeCountdownSeconds)s 后重发" : "获取验证码")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(codeCountdownSeconds > 0 || auth.isBusy || accountInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                if formMode == .passwordLogin || formMode == .register || formMode == .resetPassword {
                    SecureField(formMode == .resetPassword ? "设置新密码（至少 6 位）" : "密码（至少 6 位）", text: $passwordInput)
                        .textContentType(formMode == .passwordLogin ? .password : .newPassword)
                }

                if formMode == .register || formMode == .resetPassword {
                    SecureField("再次确认密码", text: $confirmPasswordInput)
                        .textContentType(.newPassword)
                }

                if formMode == .register {
                    Toggle(isOn: $agreedToTerms) {
                        Text("我已阅读并同意《用户协议》与《隐私政策》")
                            .font(.caption)
                    }
                }

                Button {
                    submitPrimaryForm()
                } label: {
                    HStack {
                        Spacer()
                        if auth.isBusy {
                            ProgressView().padding(.trailing, 6)
                        }
                        Text(primaryButtonTitle)
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(auth.isBusy || !isPrimaryFormValid)
            }

            if let errorMsg = auth.lastErrorMessage {
                Section {
                    Label(errorMsg, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } else if let banner = auth.lastStatusBanner {
                Section {
                    Label(banner, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            Section("第三方快捷登录（已预留接口）") {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.fullName, .email]
                } onCompletion: { result in
                    handleAppleAuthorization(result)
                }
                .signInWithAppleButtonStyle(.black)
                .frame(height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack(spacing: 12) {
                    Button {
                        Task { _ = await auth.signInWithThirdParty(.wechat) }
                    } label: {
                        Label("微信登录", systemImage: "message.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.green)

                    Button {
                        Task { _ = await auth.signInWithThirdParty(.google) }
                    } label: {
                        Label("Google", systemImage: "globe")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }

            developerIntegrationSection
        }
    }

    // MARK: - Signed-In Account Dashboard

    private func signedInAccountView(user: UserAccountProfile) -> some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color(hex: user.membershipTier.badgeColorHex).gradient)
                            .frame(width: 56, height: 56)
                        Text(user.initials)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(user.nickname)
                                .font(.headline)
                            Text(user.membershipTier.shortBadge)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color(hex: user.membershipTier.badgeColorHex), in: Capsule())
                        }
                        Text(user.accountIdentifier)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("UID: \(user.id)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("个人资料与会员等级") {
                HStack {
                    TextField("修改昵称", text: $editingNickname)
                    Button("保存") {
                        Task { _ = await auth.updateNickname(editingNickname) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(editingNickname.trimmingCharacters(in: .whitespaces).isEmpty || editingNickname == user.nickname)
                }
                .onAppear {
                    editingNickname = user.nickname
                }
                .onChange(of: user.id) { _, _ in
                    editingNickname = user.nickname
                }

                // Allows testing VIP ad-free switching directly in local mock mode
                Picker("会员身份（联调切换）", selection: Binding(
                    get: { user.membershipTier },
                    set: { newTier in
                        Task { _ = await auth.updateMembershipTier(newTier) }
                    }
                )) {
                    ForEach(AuthMembershipTier.allCases) { tier in
                        Text(tier.displayName).tag(tier)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    let usedMB = Double(user.usedCloudBytes) / (1024 * 1024)
                    let totalMB = max(1, Double(user.membershipTier.cloudQuotaBytes) / (1024 * 1024))
                    HStack {
                        Text("云同步配额")
                            .font(.subheadline)
                        Spacer()
                        Text(String(format: "%.1f MB / %.0f MB", usedMB, totalMB))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: min(1.0, usedMB / totalMB))
                        .tint(Color(hex: user.membershipTier.badgeColorHex))
                }
                .padding(.vertical, 2)
            }

            if let banner = auth.lastStatusBanner {
                Section {
                    Label(banner, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            developerIntegrationSection

            Section("安全与账号管理") {
                Button {
                    Task { await auth.signOut() }
                } label: {
                    Label("退出当前账号", systemImage: "rectangle.portrait.and.arrow.right")
                }

                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("永久注销账号", systemImage: "person.crop.circle.badge.xmark")
                }
            }
        }
    }

    // MARK: - Developer SDK Integration Diagnostics (Auth + Ads + Hardware Profile)

    private var developerIntegrationSection: some View {
        Section("预留接口与设备适配状态") {
            LabeledContent("认证适配器", value: auth.provider.isProductionBackend ? "生产后端" : "本地 Mock")
            LabeledContent("API Base URL", value: auth.apiConfiguration.baseURL.absoluteString)
                .font(.caption)
            LabeledContent("广告适配器", value: adManager.provider.isLiveNetworkProvider ? adManager.provider.providerName : "预留 Stub 层")
            LabeledContent("广告状态", value: adManager.isAdFreeUser ? "VIP 已免广告" : (adManager.configuration.isProductionAdsEnabled ? "线上广告已启用" : "预留静音"))
            LabeledContent("当前窗口层级", value: "\(metrics.tier.displayName) (\(Int(metrics.width))×\(Int(metrics.height)))")

            Toggle("预览预留广告位占位布局（开发调试）", isOn: $adManager.showsPlaceholderAdSlots)
                .disabled(adManager.isAdFreeUser)

            Text(adManager.lastEventSummary)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Actions & Validation

    private var primaryButtonTitle: String {
        switch formMode {
        case .passwordLogin: return "立即登录"
        case .otpLogin: return "验证码登录 / 自动注册"
        case .register: return "创建账号并登录"
        case .resetPassword: return "重置密码"
        }
    }

    private var isPrimaryFormValid: Bool {
        let acct = accountInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !acct.isEmpty else { return false }
        switch formMode {
        case .passwordLogin:
            return passwordInput.count >= 6
        case .otpLogin:
            return verificationCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4
        case .register:
            return agreedToTerms
                && passwordInput.count >= 6
                && passwordInput == confirmPasswordInput
        case .resetPassword:
            return verificationCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4
                && passwordInput.count >= 6
                && passwordInput == confirmPasswordInput
        }
    }

    private func sendOTP() {
        let purpose: VerificationCodePurpose = {
            switch formMode {
            case .register: return .register
            case .resetPassword: return .resetPassword
            default: return .login
            }
        }()
        Task {
            if let _ = await auth.sendVerificationCode(to: accountInput, purpose: purpose) {
                startCountdown()
            }
        }
    }

    private func startCountdown() {
        countdownTask?.cancel()
        codeCountdownSeconds = 60
        countdownTask = Task {
            while codeCountdownSeconds > 0 && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled {
                    codeCountdownSeconds = max(0, codeCountdownSeconds - 1)
                }
            }
        }
    }

    private func submitPrimaryForm() {
        Task {
            switch formMode {
            case .passwordLogin:
                _ = await auth.signIn(account: accountInput, password: passwordInput)
            case .otpLogin:
                _ = await auth.signInWithVerificationCode(destination: accountInput, code: verificationCodeInput)
            case .register:
                _ = await auth.register(
                    account: accountInput,
                    password: passwordInput,
                    nickname: nicknameInput,
                    verificationCode: verificationCodeInput
                )
            case .resetPassword:
                let ok = await auth.resetPassword(
                    destination: accountInput,
                    verificationCode: verificationCodeInput,
                    newPassword: passwordInput
                )
                if ok {
                    formMode = .passwordLogin
                    passwordInput = ""
                    confirmPasswordInput = ""
                }
            }
        }
    }

    private func handleAppleAuthorization(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken else {
                auth.lastErrorMessage = "未获取到 Apple Identity Token。"
                return
            }
            Task {
                _ = await auth.signInWithApple(
                    identityToken: tokenData,
                    authorizationCode: credential.authorizationCode,
                    fullName: credential.fullName,
                    email: credential.email
                )
            }

        case .failure(let error):
            if let authErr = error as? ASAuthorizationError, authErr.code == .canceled {
                return
            }
            auth.lastErrorMessage = "Apple 登录接口已就绪（当前为未签名/个人签名构建，需在正式 Apple Developer 证书中启用 Sign in with Apple 能力后方可使用；您可先使用上方账号/验证码登录测试）。"
        }
    }
}
