import SwiftUI

struct GeneralSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(MainAppLink.self) private var mainApp
    @Environment(AppSettings.self) private var settings
    @State private var confirmingRankingReset = false
    @State private var inputSources: [InputSourceSwitcher.Option] = []
    @State private var installedFonts = InstalledFontCatalog.Snapshot.empty

    var body: some View {
        @Bindable var settings = settings
        return Form {
            Section {
                SettingsRow(title: "Show Launcher", anchor: .generalGlobalShortcuts) {
                    ShortcutRecorder(action: .togglePalette)
                }
            } header: {
                SettingsSectionHeader(.generalGlobalShortcuts)
            }

            Section {
                Picker(selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(verbatim: language.title).tag(language)
                    }
                } label: {
                    SettingsRowTitle(.generalGeneral, "Language")
                }
                Toggle(isOn: $settings.launchAtLogin) {
                    SettingsRowTitle(.generalGeneral, "Launch at login")
                }
                Toggle(isOn: $settings.showInMenuBar) {
                    SettingsRowTitle(.generalGeneral, "Show in menu bar")
                    Text("Shortcuts still work when the menu bar icon is hidden.")
                }
                Toggle(isOn: $settings.automaticallyCheckForUpdates) {
                    SettingsRowTitle(.generalGeneral, "Automatically check for updates")
                    Text("You can still check for updates manually.")
                }
                Picker(selection: $settings.popToRootTimeout) {
                    ForEach(PopToRootTimeout.allCases) { timeout in
                        Text(timeout.title).tag(timeout)
                    }
                } label: {
                    SettingsRowTitle(.generalGeneral, "Pop to Root Search")
                    Text("After the launcher closes.")
                }
                Picker(selection: $settings.escapeKeyBehavior) {
                    ForEach(EscapeKeyBehavior.allCases) { behavior in
                        Text(behavior.title).tag(behavior)
                    }
                } label: {
                    SettingsRowTitle(.generalGeneral, "Escape Key Behavior")
                    Text("When the search field is empty.")
                }
                // Empty only when TIS fails; one layout still lists, so the row stays put.
                if !inputSources.isEmpty {
                    Picker(selection: $settings.autoSwitchInputSourceID) {
                        Text("None").tag(nil as String?)
                        ForEach(inputSources) { source in
                            Text(source.title).tag(Optional(source.id))
                        }
                    } label: {
                        SettingsRowTitle(.generalGeneral, "Auto-switch input source")
                        Text("While the launcher is open.")
                    }
                }
                LabeledContent {
                    Button("Show Again") { mainApp.send(.showOnboarding) }
                } label: {
                    SettingsRowTitle(.generalGeneral, "Welcome guide")
                    Text("The steps Tinycast showed on first launch.")
                }
            } header: {
                SettingsSectionHeader(.generalGeneral)
            }

            Section {
                Picker(selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                } label: {
                    SettingsRowTitle(.generalAppearance, "Appearance")
                }
                Picker(selection: $settings.iconStyle) {
                    ForEach(IconStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                } label: {
                    SettingsRowTitle(.generalAppearance, "Icon style")
                }
                Toggle(isOn: $settings.animationsEnabled) {
                    SettingsRowTitle(.generalAppearance, "Show animations")
                }
                InterfaceSizeRow()
                fontPicker(
                    selection: $settings.primaryFont,
                    options: InstalledFontCatalog.options(
                        from: installedFonts.primary, selecting: settings.primaryFont)
                ) {
                    SettingsRowTitle(.generalAppearance, "Primary font")
                    Text("Used for English, numbers, and interface text.")
                }
                fontPicker(
                    selection: $settings.chineseFont,
                    options: InstalledFontCatalog.options(
                        from: installedFonts.chinese, selecting: settings.chineseFont)
                ) {
                    SettingsRowTitle(.generalAppearance, "Chinese font")
                    Text("Used for Chinese text alongside the primary font.")
                }
                fontPicker(
                    selection: $settings.monospaceFont,
                    options: InstalledFontCatalog.options(
                        from: installedFonts.monospace, selecting: settings.monospaceFont)
                ) {
                    SettingsRowTitle(.generalAppearance, "Monospace font")
                    Text("Used for code blocks, scripts, and terminal output.")
                }
                FontPreviewRow()
                WindowModeRow()
                    .background {
                        if !settings.compactMode {
                            Color.clear.settingsAnchor(.generalCompactShortcuts)
                        }
                    }
                Toggle(isOn: $settings.openOnCursorScreen) {
                    SettingsRowTitle(.generalAppearance, "Follow the cursor across displays")
                }
                Toggle(isOn: $settings.paletteDraggable) {
                    SettingsRowTitle(.generalAppearance, "Drag to move the launcher")
                    Text("Move the launcher by dragging the search bar.")
                }
            } header: {
                SettingsSectionHeader(.generalAppearance)
            }

            if settings.compactMode { CompactShortcutsSection() }

            HyperKeySettingsSection()

            Section {
                Picker(selection: $settings.calcNumberStyle) {
                    ForEach(CalcNumberStyle.allCases) { style in
                        let sample = core.regionNumberFormat.format(for: style).localized("1,234,567.89")
                        Text(verbatim: "\(style.title) (\(sample))").tag(style)
                    }
                } label: {
                    SettingsRowTitle(.generalCalculator, "Number format")
                    Text("With a decimal comma, use ; to separate arguments.")
                }
            } header: {
                SettingsSectionHeader(.generalCalculator)
            }

            Section {
                Toggle(isOn: $settings.launcherShowsSuggestions) {
                    SettingsRowTitle(.generalSearch, "Show suggestions")
                    Text("Shows your most-used items when the search field is empty.")
                }
                Picker(selection: $settings.rootSearchSensitivity) {
                    ForEach(SearchSensitivity.allCases) { sensitivity in
                        Text(sensitivity.title).tag(sensitivity)
                    }
                } label: {
                    SettingsRowTitle(.generalSearch, "Search sensitivity")
                    Text("A lower value allows less exact matches.")
                }
                LabeledContent {
                    Button("Reset…", role: .destructive) {
                        confirmingRankingReset = true
                    }
                    .disabled(mainApp.status.launcherRankingIsEmpty)
                } label: {
                    SettingsRowTitle(.generalSearch, "Learned ranking")
                    Text("Learned privately from the results you pick.")
                }
            } header: {
                SettingsSectionHeader(.generalSearch)
            }

            AllowedDeepLinksSection()
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.general)
        .confirmationDialog(
            "Reset learned launcher ranking?",
            isPresented: $confirmingRankingReset,
            titleVisibility: .visible
        ) {
            Button("Reset Ranking", role: .destructive) {
                mainApp.send(.resetLauncherRanking)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tinycast will relearn your preferred results as you use the launcher.")
        }
        .onAppear(perform: refreshInputSources)
        .task {
            let snapshot = await Task.detached(priority: .userInitiated) {
                InstalledFontCatalog.load()
            }.value
            guard !Task.isCancelled else { return }
            installedFonts = snapshot
        }
        .onReceive(
            DistributedNotificationCenter.default().publisher(
                for: InputSourceSwitcher.sourcesDidChange)
        ) { _ in
            refreshInputSources()
        }
    }

    private func refreshInputSources() {
        inputSources = core.inputSourceSwitcher.options(selecting: settings.autoSwitchInputSourceID)
    }

    private func fontPicker<Label: View>(
        selection: Binding<String?>,
        options: [InstalledFontCatalog.Option],
        @ViewBuilder label: () -> Label
    ) -> some View {
        Picker(selection: selection) {
            Text("System Default").tag(nil as String?)
            if !options.isEmpty {
                Divider()
                ForEach(options) { option in
                    Text(verbatim: fontOptionLabel(option)).tag(Optional(option.family))
                }
            }
        } label: {
            label()
        }
    }

    private func fontOptionLabel(_ option: InstalledFontCatalog.Option) -> String {
        guard option.isMissing else { return option.title }
        let suffix = String(localized: "Not Installed")
        return "\(option.title) (\(suffix))"
    }
}

private struct FontPreviewRow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.metrics) private var metrics

    var body: some View {
        LabeledContent {
            Button("Reset") {
                settings.primaryFont = nil
                settings.chineseFont = nil
                settings.monospaceFont = nil
            }
            .disabled(settings.fontSelection.isSystem)
        } label: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(verbatim: "Tinycast 启动器 · Quick Search 12345")
                    .font(metrics.typography.rowTitle)
                    .lineLimit(1)
                Text(verbatim: "let speed = \"快\" // 0123456789")
                    .font(metrics.typography.code)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.vertical, Theme.Spacing.xxs)
        }
    }
}

private struct WindowModeRow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.metrics) private var metrics

    private static let preview = CGSize(width: 135, height: 80)

    var body: some View {
        SettingsRow(
            title: "Window mode",
            subtitle: String(localized: "Choose how the launcher opens."),
            subtitleLineLimit: 2, alignment: .top, anchor: .generalAppearance
        ) {
            HStack(spacing: Theme.Spacing.md) {
                option(String(localized: "Compact"), image: "WindowModeCompact", compact: true)
                option(String(localized: "Expanded"), image: "WindowModeExpanded", compact: false)
            }
        }
    }

    private func option(_ title: String, image: String, compact: Bool) -> some View {
        let selected = settings.compactMode == compact
        return Button {
            settings.compactMode = compact
        } label: {
            VStack(spacing: Theme.Spacing.xs) {
                Image(image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.preview.width, height: Self.preview.height)
                    .clipShape(
                        RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
                    )
                    .saturation(selected ? 1 : 0)
                Text(title)
                    .font(metrics.typography.textStyle(.caption1, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(WindowModeButtonStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct WindowModeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressedLabel(configuration: configuration)
    }

    private struct PressedLabel: View {
        let configuration: ButtonStyle.Configuration
        @State private var showsPressed = false

        var body: some View {
            configuration.label
                .opacity(showsPressed ? 0.7 : 1)
                .task(id: configuration.isPressed) {
                    if configuration.isPressed {
                        try? await Task.sleep(for: .milliseconds(20))
                        guard !Task.isCancelled else { return }
                        showsPressed = true
                    } else {
                        showsPressed = false
                    }
                }
        }
    }
}

/// Three glyph steps read as a legend; a true-to-scale "Aa" would look identical at 1.1.
private struct InterfaceSizeRow: View {
    @Environment(AppSettings.self) private var settings

    private static let glyph: [InterfaceSize: CGFloat] = [
        .standard: 11, .large: 14, .larger: 17
    ]

    var body: some View {
        SettingsRow(
            title: "Interface size",
            subtitle: String(localized: "Resizes the launcher and its panels, but not Settings."),
            anchor: .generalAppearance
        ) {
            HStack(spacing: Theme.Spacing.xs) {
                ForEach(InterfaceSize.allCases) { size in
                    segment(size)
                }
            }
        }
    }

    private func segment(_ size: InterfaceSize) -> some View {
        let selected = settings.interfaceSize == size
        return Button {
            settings.interfaceSize = size
        } label: {
            Text(verbatim: "Aa")
                .font(.system(size: Self.glyph[size] ?? 13, weight: .medium))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .settingsOptionSegment(isSelected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(size.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(size.title)
    }
}
