import Defaults
import SwiftUI

/// Settings view for translation providers — unified light-theme left-right split layout.
struct ServiceSettingsView: View {
    let registry: TranslationProviderRegistry
    let discoveryCoordinator: ACPDiscoveryCoordinator
    let autoDiscoverOnAppear: Bool

    @Default(.enabledProviders) private var enabledProviders
    @Default(.onDemandProviderIDs) private var onDemandProviderIDs
    @Default(.acpDiscoveryRevision) private var acpDiscoveryRevision
    @State private var selectedProviderID: String?
    @State private var showingAddSheet = false
    @State private var providerToDelete: (any TranslationProvider)?

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init(
        registry: TranslationProviderRegistry,
        discoveryCoordinator: ACPDiscoveryCoordinator = .shared,
        autoDiscoverOnAppear: Bool? = nil
    ) {
        self.registry = registry
        self.discoveryCoordinator = discoveryCoordinator
        self.autoDiscoverOnAppear = autoDiscoverOnAppear ?? !Self.isRunningUnitTests
    }

    var body: some View {
        HSplitView {
            // Left: Provider list
            providerList
                .frame(minWidth: 190, idealWidth: 220, maxWidth: 280)
                .frame(maxHeight: .infinity)

            // Right: Selected provider settings
            providerDetail
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LightThemeTokens.subtleSurface)
        .onAppear {
            if selectedProviderID == nil {
                selectedProviderID = registry.providers.first?.id
            }
            if autoDiscoverOnAppear {
                discoveryCoordinator.triggerBackgroundDiscoveryIfNeeded()
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            AddCustomProviderSheet(registry: registry, selectedProviderID: $selectedProviderID)
        }
        .alert(
            "Delete Provider",
            isPresented: Binding(
                get: { providerToDelete != nil },
                set: { if !$0 { providerToDelete = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { providerToDelete = nil }
            Button("Delete", role: .destructive) { deleteProvider() }
        } message: {
            if let provider = providerToDelete {
                Text("Are you sure you want to delete \"\(provider.displayName)\"? This will remove all its settings.")
            }
        }
    }

    // MARK: - Provider List

    @ViewBuilder
    private var providerList: some View {
        let _ = acpDiscoveryRevision
        let _ = discoveryCoordinator.discoveryRevision
        VStack(alignment: .leading, spacing: 0) {
            Text("Providers")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 8)

            List(selection: $selectedProviderID) {
                ForEach(registry.groupedProviders, id: \.category) { group in
                    Section {
                        ForEach(group.providers, id: \.id) { provider in
                            providerRow(provider)
                        }
                    } header: {
                        Text(group.category.displayName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(LightThemeTokens.subtleSurface)

            SettingsLightDivider()

            HStack(spacing: 8) {
                Button {
                    showingAddSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                        Text("添加自定义 LLM")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .background(LightThemeTokens.activePillBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help(String(localized: "添加自定义 OpenAI 兼容 LLM 服务"))

                Button {
                    if let id = selectedProviderID,
                       let provider = registry.provider(withID: id),
                       provider.isDeletable
                    {
                        providerToDelete = provider
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isSelectedProviderDeletable ? LightThemeTokens.errorText : LightThemeTokens.textTertiary)
                        .frame(width: 26, height: 26)
                        .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!isSelectedProviderDeletable)
                .help(String(localized: "删除选中的自定义服务并清理密钥"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(LightThemeTokens.cardBackground)
        }
        .background(LightThemeTokens.subtleSurface)
    }

    @ViewBuilder
    private func providerRow(_ provider: any TranslationProvider) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: providerEnabledBinding(for: provider.id))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()

            ProviderIconView(provider: provider, size: 16)

            Text(provider.displayName)
                .font(.system(size: 12.5))
                .foregroundStyle(LightThemeTokens.textPrimary)

            Spacer()
        }
        .tag(provider.id)
        .contentShape(Rectangle())
        .contextMenu {
            if provider.isDeletable {
                Button("Delete", role: .destructive) {
                    providerToDelete = provider
                }
            }
        }
    }

    // MARK: - Provider Detail

    @ViewBuilder
    private var providerDetail: some View {
        if let id = selectedProviderID,
           let provider = registry.provider(withID: id)
        {
            VStack(spacing: 0) {
                SettingsLightCard(spacing: 0, padding: 14, cornerRadius: 10) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Translate automatically")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Text("Starts this provider automatically for every new request. Turn it off to translate only from the result card.")
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer()

                        Toggle("Translate automatically", isOn: providerAutoTranslateBinding(for: id))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 4)

                provider.makeSettingsView()
                    .id(id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(LightThemeTokens.subtleSurface)
        } else {
            VStack {
                ContentUnavailableView(
                    "Select a provider",
                    systemImage: "globe",
                    description: Text("Choose a provider from the list to configure it.")
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LightThemeTokens.subtleSurface)
        }
    }

    // MARK: - Helpers

    private var isSelectedProviderDeletable: Bool {
        guard let id = selectedProviderID,
              let provider = registry.provider(withID: id)
        else { return false }
        return provider.isDeletable
    }

    private func providerEnabledBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { enabledProviders.contains(id) },
            set: { isEnabled in
                if isEnabled {
                    enabledProviders.insert(id)
                    // Append to order list so newly enabled providers appear at the end
                    if !Defaults[.providerOrder].contains(id) {
                        Defaults[.providerOrder].append(id)
                    }
                } else {
                    enabledProviders.remove(id)
                    Defaults[.providerOrder].removeAll { $0 == id }
                }
            }
        )
    }

    private func providerAutoTranslateBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { !onDemandProviderIDs.contains(id) },
            set: { translatesAutomatically in
                if translatesAutomatically {
                    onDemandProviderIDs.remove(id)
                } else {
                    onDemandProviderIDs.insert(id)
                }
            }
        )
    }

    private func deleteProvider() {
        guard let provider = providerToDelete else { return }
        let deletedID = provider.id
        providerToDelete = nil
        if selectedProviderID == deletedID {
            selectedProviderID = registry.providers.first { $0.id != deletedID }?.id
        }
        registry.removeCustomProvider(id: deletedID)
    }
}
