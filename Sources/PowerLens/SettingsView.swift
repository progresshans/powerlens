import SwiftUI

struct SettingsView: View {
    let store: PowerLensStore
    let softwareUpdateController: SoftwareUpdateController
    let launchAtLoginController: LaunchAtLoginController
    @AppStorage(TelemetryEnginePreference.storageKey) private var telemetryEnginePreference = TelemetryEnginePreference.auto.rawValue
    @AppStorage(UpdateChannelPreference.storageKey) private var updateChannel = UpdateChannelPreference.defaultValue
    @AppStorage(RawHistoryWindow.storageKey) private var rawHistoryWindow = RawHistoryWindow.defaultValue
    @AppStorage(LongTermResolution.storageKey) private var longTermResolution = LongTermResolution.defaultValue
    @SceneStorage("settings.selectedPane") private var selectedPaneRaw = SettingsPane.general.rawValue
    @State private var isConfirmingLongTermHistoryDiscard = false

    var body: some View {
        // Keep preference changes and pending confirmation alive when the form is off screen.
        VisibleWindowContent {
            SettingsForm(
                store: store,
                softwareUpdateController: softwareUpdateController,
                launchAtLoginController: launchAtLoginController,
                selectedPaneRaw: $selectedPaneRaw,
                telemetryEnginePreference: $telemetryEnginePreference,
                updateChannel: $updateChannel,
                rawHistoryWindow: $rawHistoryWindow,
                longTermResolution: longTermResolutionBinding
            )
        }
        .frame(minWidth: 720, minHeight: 480)
        .onChange(of: telemetryEnginePreference) {
            store.refreshNow()
        }
        .onChange(of: updateChannel) {
            softwareUpdateController.updateChannelPreferenceChanged()
        }
        .onChange(of: rawHistoryWindow) {
            store.historyRetentionPreferencesChanged()
        }
        .onChange(of: longTermResolution) {
            store.historyRetentionPreferencesChanged()
        }
        .alert(
            L10n.text("history.longTerm.off.confirm.title"),
            isPresented: $isConfirmingLongTermHistoryDiscard
        ) {
            Button(L10n.text("common.cancel"), role: .cancel) {}
            Button(
                L10n.text("history.longTerm.off.confirm.action"),
                role: .destructive
            ) {
                longTermResolution = LongTermResolution.off.rawValue
            }
        } message: {
            Text(longTermHistoryDiscardMessage)
        }
    }

    private var longTermResolutionBinding: Binding<String> {
        Binding(
            get: { longTermResolution },
            set: { proposedRawValue in
                guard let proposed = LongTermResolution(rawValue: proposedRawValue) else {
                    return
                }
                let current = LongTermResolution(rawValue: longTermResolution) ?? .daily

                if LongTermResolution.requiresDestructiveConfirmation(
                    from: current,
                    to: proposed
                ) {
                    isConfirmingLongTermHistoryDiscard = true
                    return
                }

                longTermResolution = proposed.rawValue
            }
        )
    }

    private var longTermHistoryDiscardMessage: String {
        let window = RawHistoryWindow(rawValue: rawHistoryWindow) ?? .days90
        return L10n.tr("history.longTerm.off.confirm.message", window.title)
    }
}

private struct SettingsForm: View {
    @ObservedObject var store: PowerLensStore
    @ObservedObject var softwareUpdateController: SoftwareUpdateController
    @ObservedObject var launchAtLoginController: LaunchAtLoginController
    @Binding var selectedPaneRaw: String
    @Binding var telemetryEnginePreference: String
    @Binding var updateChannel: String
    @Binding var rawHistoryWindow: String
    @Binding var longTermResolution: String
    @AppStorage(AppLanguage.storageKey) private var appLanguage = AppLanguage.system.rawValue
    @AppStorage(AppearancePreference.storageKey) private var appearance = AppearancePreference.defaultValue
    @AppStorage(DockIconPreference.storageKey) private var showDockIcon = DockIconPreference.defaultValue
    @AppStorage(MenuBarDisplayStylePreference.storageKey) private var menuBarDisplayStyle = MenuBarDisplayStylePreference.defaultValue
    @AppStorage(NotificationPreference.storageKey) private var notificationsEnabled = NotificationPreference.defaultValue

    private var selectedPane: SettingsPane {
        SettingsPane(storedRawValue: selectedPaneRaw)
    }

    private var paneSelection: Binding<String?> {
        Binding(
            get: { selectedPane.rawValue },
            set: { selectedPaneRaw = $0 ?? SettingsPane.general.rawValue }
        )
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .onAppear { launchAtLoginController.refresh() }
    }

    private var sidebar: some View {
        List(selection: paneSelection) {
            ForEach(SettingsPane.allCases) { pane in
                Label(pane.title, systemImage: pane.systemImage)
                    .tag(Optional(pane.rawValue))
            }
        }
        .navigationSplitViewColumnWidth(min: 188, ideal: 200, max: 240)
    }

    private var detail: some View {
        Form {
            switch selectedPane {
            case .general:
                generalSection
            case .data:
                dataSection
            case .updates:
                updatesSection
            }
        }
        .formStyle(.grouped)
        .navigationTitle(selectedPane.title)
    }

    // MARK: - General

    @ViewBuilder
    private var generalSection: some View {
        Section {
            LabeledContent {
                Picker(L10n.text("language.title"), selection: $appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.displayName).tag(language.rawValue)
                    }
                }
                .labelsHidden()
            } label: {
                rowLabel(L10n.text("language.title"))
            }

            LabeledContent {
                Picker(L10n.text("appearance.title"), selection: $appearance) {
                    ForEach(AppearancePreference.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .labelsHidden()
            } label: {
                rowLabel(L10n.text("appearance.title"), L10n.text("appearance.detail"))
            }
        }

        Section {
            VStack(alignment: .leading, spacing: 10) {
                rowLabel(
                    L10n.text("menuBarStyle.title"),
                    (MenuBarDisplayStylePreference(rawValue: menuBarDisplayStyle) ?? .powerLens).detail
                )
                MenuBarStylePicker(selection: $menuBarDisplayStyle)
            }
            .padding(.vertical, 2)

            Toggle(isOn: $showDockIcon) {
                rowLabel(
                    L10n.text("dockIcon.toggle"),
                    showDockIcon
                        ? L10n.text("dockIcon.description.visible")
                        : L10n.text("dockIcon.description.hidden")
                )
            }
        } header: {
            Text(L10n.text("settings.section.menuBarAndDock"))
        }

        Section {
            Toggle(isOn: launchAtLoginBinding) {
                rowLabel(L10n.text("launchAtLogin.toggle"))
            }

            Toggle(isOn: $notificationsEnabled) {
                rowLabel(L10n.text("notifications.toggle"), L10n.text("notifications.description"))
            }
        } header: {
            Text(L10n.text("settings.section.system"))
        }
    }

    // MARK: - Data

    @ViewBuilder
    private var dataSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    LiveDot(color: telemetryStatusColor)
                    StatusChip(text: telemetryStatusChipText)
                }
            } label: {
                rowLabel(L10n.text("settings.row.status"), store.telemetryStatusText)
            }

            Picker(selection: $telemetryEnginePreference) {
                ForEach(TelemetryEnginePreference.allCases) { preference in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preference.displayName)
                        Text(preference.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                    .tag(preference.rawValue)
                }
            } label: {
                rowLabel(L10n.text("telemetry.label.preference"), L10n.text("telemetry.label.preference.detail"))
            }
            .pickerStyle(.radioGroup)
        } header: {
            Text(L10n.text("settings.section.telemetry"))
        } footer: {
            Text(L10n.text("settings.section.telemetry.footer"))
        }

        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    LiveDot(color: historyStatusColor)
                    StatusChip(text: historyStatusChipText)
                }
            } label: {
                rowLabel(
                    L10n.text("settings.row.status"),
                    historyStatusDetailText
                )
            }

            LabeledContent {
                Picker(L10n.text("history.rawWindow.title"), selection: $rawHistoryWindow) {
                    ForEach(RawHistoryWindow.allCases) { window in
                        Text(window.title).tag(window.rawValue)
                    }
                }
                .labelsHidden()
            } label: {
                rowLabel(L10n.text("history.rawWindow.title"), L10n.text("history.rawWindow.detail"))
            }

            LabeledContent {
                Picker(L10n.text("history.longTerm.title"), selection: $longTermResolution) {
                    ForEach(LongTermResolution.allCases) { resolution in
                        Text(resolution.title).tag(resolution.rawValue)
                    }
                }
                .labelsHidden()
                .disabled(rawHistoryWindow == RawHistoryWindow.forever.rawValue)
            } label: {
                rowLabel(
                    L10n.text("history.longTerm.title"),
                    longTermHistoryDetail
                )
            }
        } header: {
            Text(L10n.text("settings.section.history"))
        }
    }

    // MARK: - Updates

    @ViewBuilder
    private var updatesSection: some View {
        Section {
            LabeledContent {
                Picker(L10n.text("updates.channel"), selection: $updateChannel) {
                    ForEach(UpdateChannelPreference.allCases) { channel in
                        Text(channel.title).tag(channel.rawValue)
                    }
                }
                .labelsHidden()
                .disabled(!softwareUpdateController.isConfigured)
            } label: {
                rowLabel(
                    L10n.text("updates.channel"),
                    (UpdateChannelPreference(rawValue: updateChannel) ?? .stable).detail
                )
            }

            LabeledContent {
                Button(L10n.text("updates.check.button")) {
                    softwareUpdateController.checkForUpdates()
                }
                .disabled(
                    !softwareUpdateController.isConfigured
                        || !softwareUpdateController.canCheckForUpdates
                )
            } label: {
                rowLabel(
                    L10n.text("updates.check"),
                    L10n.text("updates.check.description")
                )
            }

            Toggle(isOn: automaticUpdatesBinding) {
                rowLabel(
                    L10n.text("updates.automatic"),
                    L10n.text("updates.automatic.description")
                )
            }
            .disabled(!softwareUpdateController.isConfigured)
        } footer: {
            if !softwareUpdateController.isConfigured {
                Text(L10n.text("updates.notConfigured"))
            }
        }
    }

    // MARK: - Helpers

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLoginController.isEnabled },
            set: { launchAtLoginController.setEnabled($0) }
        )
    }

    private var automaticUpdatesBinding: Binding<Bool> {
        Binding(
            get: { softwareUpdateController.automaticallyChecksForUpdates },
            set: { softwareUpdateController.automaticallyChecksForUpdates = $0 }
        )
    }

    private var telemetryStatusChipText: String {
        switch store.telemetryHealth {
        case .waiting:
            L10n.text("telemetry.live.waiting")
        case .live:
            store.activeTelemetryEngine.displayName
        case .delayed:
            L10n.text("telemetry.delayed")
        case .unavailable:
            L10n.text("telemetry.unavailable")
        }
    }

    private var telemetryStatusColor: Color {
        switch store.telemetryHealth {
        case .waiting:
            .gray
        case .live:
            .green
        case .delayed:
            .orange
        case .unavailable:
            .red
        }
    }

    private var historyStatusChipText: String {
        switch store.historyHealth {
        case .checking:
            L10n.text("history.status.checking")
        case .available:
            L10n.text("history.status.available")
        case .degraded:
            L10n.text("history.status.degraded")
        }
    }

    private var historyStatusDetailText: String {
        switch store.historyHealth {
        case .checking:
            L10n.text("history.status.checking.detail")
        case .available:
            L10n.text("history.status.available.detail")
        case .degraded:
            L10n.text("history.status.degraded.detail")
        }
    }

    private var historyStatusColor: Color {
        switch store.historyHealth {
        case .checking:
            .gray
        case .available:
            .green
        case .degraded:
            .red
        }
    }

    private var longTermHistoryDetail: String {
        if longTermResolution == LongTermResolution.off.rawValue {
            return L10n.text("history.longTerm.off.detail")
        }
        return L10n.text("history.longTerm.detail")
    }

    @ViewBuilder
    private func rowLabel(_ title: String, _ detail: String? = nil) -> some View {
        if let detail, !detail.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(title)
        }
    }
}
