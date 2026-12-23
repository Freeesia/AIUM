import SwiftUI
import UIKit

private struct BrowserDestination: Identifiable {
    let url: URL

    var id: String {
        url.absoluteString
    }
}

struct SettingsView: View {
    @StateObject private var viewModel = SettingsViewModel()
    @Environment(\.dismiss) private var dismiss
    @State private var browserDestination: BrowserDestination?
    @AppStorage(AppSettings.githubAICreditsVisibleKey) private var showsGitHubAICredits = true
    @AppStorage(AppSettings.githubPremiumRequestsVisibleKey) private var showsGitHubPremiumRequests = true

    var body: some View {
        NavigationStack {
            Form {
                // GitHub section
                Section {
                    Toggle("Show AI Credits", isOn: $showsGitHubAICredits)
                    Toggle("Show Premium Requests", isOn: $showsGitHubPremiumRequests)
                    if viewModel.isDemoMode {
                        demoModeAuthMessage
                    } else {
                        if !viewModel.isGitHubClientIdConfigured {
                            clientIdWarning
                        }
                        ForEach(viewModel.accounts(for: .githubCopilot)) { account in
                            accountRow(account)
                            if account.isActive {
                                limitRow(label: "AI Credit Limit", value: limit(.aiCredits, for: account.key),
                                         placeholder: "e.g. 1000")
                                limitRow(label: "Premium Request Limit", value: limit(.premiumRequests, for: account.key),
                                         placeholder: "e.g. 300")
                            }
                        }
                        githubSignInRow
                    }
                } header: {
                    Text("GitHub Copilot")
                } footer: {
                    if !viewModel.isDemoMode {
                        githubFooter
                    }
                }

                // Codex section
                Section {
                    if viewModel.isDemoMode {
                        demoModeAuthMessage
                    } else {
                        if !viewModel.isCodexClientIdConfigured {
                            codexClientIdWarning
                        }
                        ForEach(viewModel.accounts(for: .codex)) { account in
                            accountRow(account)
                        }
                        codexSignInRow
                    }
                } header: {
                    Text("OpenAI Codex")
                } footer: {
                    if !viewModel.isDemoMode, viewModel.hasActiveAccount(for: .codex) {
                        switchAccountHint
                    }
                }

                // Claude Code section
                Section {
                    if viewModel.isDemoMode {
                        demoModeAuthMessage
                    } else {
                        if !viewModel.isClaudeCodeClientIdConfigured {
                            claudeCodeClientIdWarning
                        }
                        ForEach(viewModel.accounts(for: .claudeCode)) { account in
                            accountRow(account)
                        }
                        claudeCodeSignInRow
                    }
                } header: {
                    Text("Claude Code")
                } footer: {
                    if !viewModel.isDemoMode {
                        Text("Sign in with your Claude Pro or Max account. AIUM requests only profile access to read your Claude Code usage limits.")
                    }
                }

                // Refresh interval
                Section {
                    Picker("Interval", selection: $viewModel.refreshSetting) {
                        ForEach(UsageRefreshSetting.allCases) { setting in
                            Text(setting.displayName).tag(setting)
                        }
                    }
                } header: {
                    Text("Refresh")
                }

                Section("About") {
                    externalLinkRow(
                        title: "Privacy Policy",
                        systemImage: "hand.raised",
                        url: AppLinks.privacyPolicy
                    )
                    externalLinkRow(
                        title: "Support",
                        systemImage: "questionmark.circle",
                        url: AppLinks.support
                    )
                }

            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                viewModel.checkAuthStatus()
            }
            .sheet(item: $browserDestination) { destination in
                SafariBrowserView(url: destination.url)
                    .ignoresSafeArea()
            }
            .onChange(of: viewModel.isAuthenticatingGitHub) { _, isAuthenticating in
                if !isAuthenticating {
                    browserDestination = nil
                }
            }
            .onChange(of: viewModel.isAuthenticatingCodex) { _, isAuthenticating in
                if !isAuthenticating {
                    browserDestination = nil
                }
            }
            .alert("Account Already Added", isPresented: .init(
                get: { viewModel.alreadyAddedAccountName != nil },
                set: { if !$0 { viewModel.alreadyAddedAccountName = nil } }
            ), presenting: viewModel.alreadyAddedAccountName) { _ in
                Button("OK") { viewModel.alreadyAddedAccountName = nil }
            } message: { name in
                Text("You signed in to \(name) again. To add another account, switch accounts in the browser before authorizing AIUM.")
            }
            .alert("Auth Error", isPresented: .init(
                get: { viewModel.authError != nil },
                set: { if !$0 { viewModel.authError = nil } }
            )) {
                Button("OK") { viewModel.authError = nil }
            } message: {
                Text(viewModel.authError ?? "")
            }
        }
    }

    // MARK: - Demo mode message

    private var demoModeAuthMessage: some View {
        Text("Demo Mode is active. Sign-in is disabled while sample data is shown.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    // MARK: - Account rows

    private func accountRow(_ account: SettingsAccount) -> some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.name)
                    if !account.isActive {
                        Text("Session expired. Sign in again.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: account.isActive ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(account.isActive ? .green : .orange)
            }
            Spacer()
            Button(role: .destructive) {
                viewModel.signOut(account.key)
            } label: {
                account.isActive ? Text("Sign Out") : Text("Remove")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func signInButton(
        _ title: LocalizedStringKey,
        provider: Provider,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(
                viewModel.hasActiveAccount(for: provider) ? "Add Account" : title,
                systemImage: "person.badge.plus"
            )
        }
        .disabled(!isEnabled)
    }

    private var switchAccountHint: some View {
        Text("To add another account, switch accounts in the browser before authorizing AIUM.")
    }

    private func limit(_ kind: GitHubUsageLimits.Kind, for account: AccountKey) -> Binding<String> {
        Binding(
            get: { viewModel.limitText(kind, for: account) },
            set: { viewModel.setLimitText($0, kind: kind, for: account) }
        )
    }

    // MARK: - GitHub sign-in row

    @ViewBuilder
    private var githubSignInRow: some View {
        if viewModel.isAuthenticatingGitHub {
            if let code = viewModel.githubUserCode {
                deviceCodePrompt(userCode: code, url: viewModel.githubVerificationURL ?? "")
            } else {
                ProgressView("Connecting to GitHub…")
            }
        } else {
            signInButton(
                "Sign in with GitHub",
                provider: .githubCopilot,
                isEnabled: viewModel.isGitHubClientIdConfigured,
                action: viewModel.startGitHubLogin
            )
        }
    }

    private var clientIdWarning: some View {
        Label {
            Text("Set GITHUB_OAUTH_CLIENT_ID in the AIUM target build settings before signing in.")
                .font(.caption)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private var githubFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Choose which usage cards appear on the dashboard.")
            Text("GitHub opens with the device code copied. The configured GitHub App requests read-only access to your billing plan. Set monthly limits manually because the usage report does not return your plan allowance.")
            if viewModel.hasActiveAccount(for: .githubCopilot) {
                switchAccountHint
            }
        }
    }

    // MARK: - Codex sign-in row

    @ViewBuilder
    private var codexSignInRow: some View {
        if viewModel.isAuthenticatingCodex {
            if let code = viewModel.codexUserCode {
                deviceCodePrompt(userCode: code, url: viewModel.codexVerificationURL ?? "")
            } else {
                ProgressView("Connecting to Codex…")
            }
        } else {
            signInButton(
                "Sign in with Codex",
                provider: .codex,
                isEnabled: viewModel.isCodexClientIdConfigured,
                action: viewModel.startCodexLogin
            )
        }
    }

    private var codexClientIdWarning: some View {
        Label {
            Text("Set CODEX_OAUTH_CLIENT_ID in the AIUM target build settings before signing in.")
                .font(.caption)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    // MARK: - Claude Code sign-in row

    @ViewBuilder
    private var claudeCodeSignInRow: some View {
        if viewModel.isAuthenticatingClaudeCode {
            ProgressView("Connecting to Claude Code…")
        } else {
            signInButton(
                "Sign in with Claude Code",
                provider: .claudeCode,
                isEnabled: viewModel.isClaudeCodeClientIdConfigured,
                action: viewModel.startClaudeCodeLogin
            )
        }
    }

    private var claudeCodeClientIdWarning: some View {
        Label {
            Text("Set CLAUDE_CODE_OAUTH_CLIENT_ID in the AIUM target build settings before signing in.")
                .font(.caption)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    // MARK: - Device code prompt

    @ViewBuilder
    private func deviceCodePrompt(userCode: String, url: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(
                String(
                    format: String(localized: "Open %@ in your browser and enter:"),
                    url
                )
            )
                .font(.caption)
            Text(userCode)
                .font(.title2.monospaced().bold())
                .textSelection(.enabled)
            if let verificationURL = URL(string: url) {
                Button {
                    UIPasteboard.general.string = userCode
                    browserDestination = BrowserDestination(url: verificationURL)
                } label: {
                    Label("Copy Code and Open Browser", systemImage: "safari")
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            ProgressView("Waiting for authorization…")
                .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Limit input row

    @ViewBuilder
    private func limitRow(
        label: LocalizedStringKey,
        value: Binding<String>,
        placeholder: LocalizedStringKey
    ) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(placeholder, text: value)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 100)
        }
    }

    private func externalLinkRow(title: String, systemImage: String, url: URL) -> some View {
        Button {
            browserDestination = BrowserDestination(url: url)
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens in the in-app browser")
    }

}

// MARK: - Preview

#Preview {
    SettingsView()
}
