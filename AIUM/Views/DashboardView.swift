import SwiftUI

struct DashboardView: View {
    @StateObject private var viewModel = DashboardViewModel()
    @State private var presentedSheet: DashboardSheet? = ScreenshotLaunchConfiguration.showSettings ? .settings : nil
    @State private var displayDivision: ClosedRange<CGFloat>?
    @State private var hasReadDisplayDivision = false
    @AppStorage(AppSettings.githubAICreditsVisibleKey) private var showsGitHubAICredits = true
    @AppStorage(AppSettings.githubPremiumRequestsVisibleKey) private var showsGitHubPremiumRequests = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var minimumProviderColumnWidth: CGFloat = 320

    private let contentPadding: CGFloat = 16
    private let sectionSpacing: CGFloat = 16
    private let maximumContentWidth: CGFloat = 1120

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let columnCount = providerColumnCount(for: geometry.size.width)

                ScrollView {
                    VStack(spacing: sectionSpacing) {
                        if viewModel.isDemoMode {
                            demoBanner
                        }

                        DashboardColumnsLayout(
                            columnCount: columnCount,
                            spacing: sectionSpacing,
                            division: displayDivision,
                            minimumColumnWidth: minimumProviderColumnWidth
                        ) {
                            ForEach(Provider.allCases, id: \.self) { provider in
                                providerSection(provider)
                            }
                        }
                        .onGeometryChange(for: ClosedRange<CGFloat>?.self) { proxy in
                            DashboardColumnsLayout.verticalDivision(in: proxy)
                        } action: { division in
                            // Slide the columns to or from the fold as the display folds or
                            // flattens, but not into place when the dashboard first appears.
                            let animation: Animation? = hasReadDisplayDivision && !reduceMotion ? .smooth : nil
                            hasReadDisplayDivision = true
                            withAnimation(animation) {
                                displayDivision = division
                            }
                        }

                        if let error = viewModel.lastError {
                            errorBanner(message: error)
                        }
                    }
                    .frame(maxWidth: maximumContentWidth)
                    .padding(contentPadding)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("AIUM")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        presentedSheet = .settings
                    } label: {
                        Image(systemName: "gear")
                    }
                    .disabled(viewModel.isResettingCodexUsage)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        viewModel.refresh()
                    } label: {
                        if viewModel.isRefreshing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(viewModel.isRefreshing || viewModel.isResettingCodexUsage)
                }
            }
            .sheet(item: $presentedSheet) { destination in
                switch destination {
                case .settings:
                    SettingsView()
                case .codexReset(let confirmation):
                    CodexUsageResetSheet(confirmation: confirmation, viewModel: viewModel)
                }
            }
            .onChange(of: presentedSheet?.id) { oldID, _ in
                guard oldID == DashboardSheet.settings.id else { return }
                viewModel.reloadDemoMode()
                viewModel.reloadAccounts()
                viewModel.restartPeriodicRefresh()
                viewModel.refresh()
            }
            .task {
                viewModel.reloadDemoMode()
                viewModel.reloadAccounts()
                viewModel.refreshIfNeeded()
                viewModel.startPeriodicRefresh()
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIApplication.willEnterForegroundNotification
                )
            ) { _ in
                viewModel.reloadDemoMode()
                viewModel.reloadAccounts()
            }
            .refreshable {
                viewModel.refresh()
            }
        }
    }

    // MARK: - Helpers

    private func providerColumnCount(for availableWidth: CGFloat) -> Int {
        guard !dynamicTypeSize.isAccessibilitySize else { return 1 }
        let contentWidth = min(availableWidth - contentPadding * 2, maximumContentWidth)
        let fittingColumns = Int((contentWidth + sectionSpacing) / (minimumProviderColumnWidth + sectionSpacing))
        return min(max(fittingColumns, 1), Provider.allCases.count)
    }

    private func providerSection(_ provider: Provider) -> some View {
        let accounts = viewModel.accounts[provider] ?? []

        return VStack(alignment: .leading, spacing: sectionSpacing) {
            sectionHeader(provider: provider)
            if accounts.isEmpty {
                NotSignedInCardView(provider: provider)
            } else if provider == .githubCopilot, !showsGitHubAICredits, !showsGitHubPremiumRequests {
                hiddenUsageCard
            } else {
                ForEach(accounts) { account in
                    if accounts.count > 1 {
                        accountHeader(name: account.name)
                    }
                    accountUsage(account.key)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func accountUsage(_ account: AccountKey) -> some View {
        let snapshots = visibleSnapshots(for: account)
        if snapshots.isEmpty {
            placeholderCard
        } else {
            ForEach(snapshots) { snapshot in
                UsageCardView(snapshot: snapshot)
            }
        }
        if account.provider == .codex {
            codexResetCreditsCard(for: account)
        }
    }

    private func accountHeader(name: String) -> some View {
        Label(name, systemImage: "person.crop.circle")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func visibleSnapshots(for account: AccountKey) -> [UsageSnapshot] {
        viewModel.snapshots(for: account).filter { snapshot in
            switch snapshot.planKind {
            case .aiCredits:
                return showsGitHubAICredits
            case .premiumRequests:
                return showsGitHubPremiumRequests
            default:
                return true
            }
        }
    }

    @ViewBuilder
    private var demoBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.blue)
            Text("Demo Mode — sample data is shown. No account is required.")
                .font(.caption)
                .foregroundStyle(.blue)
            Spacer()
        }
        .padding()
        .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func sectionHeader(provider: Provider) -> some View {
        HStack {
            Label {
                Text(provider.displayName)
            } icon: {
                ProviderIconView(provider: provider, size: 22)
            }
                .font(.title3.bold())
            Spacer()
        }
    }

    private var placeholderCard: some View {
        VStack(spacing: 8) {
            ProgressView()
            Text("Loading…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var hiddenUsageCard: some View {
        Label("All Copilot usage displays are turned off", systemImage: "eye.slash")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func errorBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
            Spacer()
        }
        .padding()
        .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func codexResetCreditsCard(for account: AccountKey) -> some View {
        if let resetCredits = viewModel.codexResetCredits(for: account), resetCredits > 0 {
            CodexResetCreditsCard(
                remainingCount: resetCredits,
                isDisabled: viewModel.isRefreshing || viewModel.isResettingCodexUsage || viewModel.isDemoMode
            ) {
                Task {
                    if let confirmation = await viewModel.prepareCodexUsageReset(for: account) {
                        presentedSheet = .codexReset(confirmation)
                    }
                }
            }
        }
    }
}

private enum DashboardSheet: Identifiable {
    case settings
    case codexReset(CodexUsageResetConfirmation)

    var id: String {
        switch self {
        case .settings: return "settings"
        case .codexReset(let confirmation): return confirmation.id.uuidString
        }
    }
}

// MARK: - Preview

#Preview {
    DashboardView()
}
