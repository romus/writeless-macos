import SwiftUI
import WritelessCore

/// Callbacks the settings window needs from the coordinator.
struct SettingsActions {
    var windowOpened: () -> Void = {}
    var windowClosed: () -> Void = {}
    var shortcutChanged: () -> Void = {}
    var inputDeviceChanged: () -> Void = {}
    var modelChanged: () -> Void = {}
    var retryModelDownload: () -> Void = {}
    var refreshModelCacheSize: () -> Void = {}
    var clearModelCache: () -> Void = {}
    var hotkeyRecordingChanged: (Bool) -> Void = { _ in }
    var chooseTranscriptFolder: () -> Void = {}
}

struct SettingsView: View {
    @Bindable var preferences: Preferences
    let state: AppState
    let actions: SettingsActions

    @State private var shortcutHint: String?
    @State private var launchAtLogin = false
    @State private var launchAtLoginNeedsApproval = false

    var body: some View {
        VStack(spacing: 0) {
            SettingsRow(title: "Shortcut", subtitle: shortcutHint ?? state.hotkeyStatus.message) {
                ShortcutRecorderButton(
                    shortcut: $preferences.shortcut,
                    hint: $shortcutHint,
                    onRecordingChanged: actions.hotkeyRecordingChanged
                )
            }
            Divider()

            SettingsRow(title: "Microphone") {
                InputLevelMeter(state: state)
            } control: {
                Picker("", selection: inputSelection) {
                    Text(InputDeviceCatalog.systemDefaultName)
                        .tag(InputDeviceCatalog.systemDefaultUID)
                    Divider()
                    ForEach(inputEntries) { entry in
                        Text(entry.title).tag(entry.uid)
                    }
                }
                .labelsHidden()
                .lineLimit(1)
                // Unlike the other pickers this one cannot hug its content:
                // "MacBook Pro Microphone" would squeeze the label and the
                // meter out of a 420pt window.
                .frame(maxWidth: 208, alignment: .trailing)
            }
            Divider()

            SettingsRow(title: "Model", subtitle: state.modelStatus.settingsSubtitle) {
                HStack(spacing: 10) {
                    if let prompt = state.modelStatus.downloadPrompt {
                        Button(prompt.settingsTitle, action: actions.retryModelDownload)
                            .buttonStyle(.link)
                    }
                    Picker("", selection: $preferences.modelID) {
                        ForEach(SpeechModelCatalog.whisper) { model in
                            Text(model.displayName).tag(model.id)
                        }
                        // Set apart so it isn't mistaken for Whisper's Tiny.
                        Divider()
                        Text(SpeechModelCatalog.tinyASRName).tag(SpeechModelCatalog.tinyASRID)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            Divider()

            SettingsRow(
                title: "Language",
                subtitle: LanguageCatalog.detectionSubtitle(
                    forPreference: preferences.languageCode, modelID: preferences.modelID
                )
            ) {
                Picker("", selection: languageSelection) {
                    Text("Automatic").tag(LanguageCatalog.automaticCode)
                    Divider()
                    ForEach(LanguageCatalog.languages(forModelID: preferences.modelID)) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            Divider()

            if state.paragraphsAvailability.showsRow {
                SettingsRow(
                    title: "Paragraphs",
                    subtitle: state.paragraphsAvailability.subtitle(isOn: preferences.paragraphs)
                ) {
                    if let action = state.paragraphsAvailability.actionTitle {
                        Button(action, action: Permissions.openAppleIntelligenceSettings)
                            .buttonStyle(.link)
                    }
                } control: {
                    HStack(spacing: 14) {
                        ParagraphGlyph(isOn: preferences.paragraphs, availability: state.paragraphsAvailability)
                        Toggle("", isOn: $preferences.paragraphs)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!state.paragraphsAvailability.canToggle)
                            .opacity(state.paragraphsAvailability.canToggle ? 1 : 0.4)
                    }
                }
                Divider()
            }

            SettingsRow(
                title: "Save files to",
                subtitle: preferences.transcriptDestination.settingsSubtitle(home: home)
            ) {
                Picker("", selection: destinationSelection) {
                    Text(TranscriptDestination.nextToRecording.popupTitle).tag(DestinationTag.nextToRecording)
                    Text(TranscriptDestination.documents.popupTitle).tag(DestinationTag.documents)
                    if let folder = preferences.customTranscriptFolder {
                        Text(TranscriptDestination.custom(path: folder).popupTitle).tag(DestinationTag.custom)
                    }
                    Divider()
                    Text("Choose Folder…").tag(DestinationTag.choose)
                }
                .labelsHidden()
                .lineLimit(1)
                // Folder names can be long, like microphone names.
                .frame(maxWidth: 208, alignment: .trailing)
            }
            Divider()

            SettingsRow(title: "Sound on finish") {
                Toggle("", isOn: $preferences.soundOnFinish)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            Divider()

            SettingsRow(
                title: "Launch at login",
                subtitle: launchAtLoginNeedsApproval ? "Allow Write Less in System Settings" : nil
            ) {
                Toggle("", isOn: $launchAtLogin)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            Divider()

            SettingsRow(title: "Appearance") {
                Picker("", selection: $preferences.appearance) {
                    ForEach(AppearancePreference.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Divider()

            AdvancedSection(preferences: preferences, state: state, actions: actions)

            LegalFooter()
                .padding(.top, 14)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(width: 420)
        .onChange(of: preferences.shortcut) { _, _ in actions.shortcutChanged() }
        .onChange(of: preferences.model) { _, _ in actions.modelChanged() }
        .onChange(of: launchAtLogin) { _, newValue in setLaunchAtLogin(newValue) }
        .onAppear(perform: syncLaunchAtLogin)
    }

    private var inputEntries: [InputDeviceEntry] {
        InputDeviceCatalog.deviceEntries(selected: preferences.inputDevice, available: state.inputDevices)
    }

    /// The picker trades in uids; the preference stores the whole device, so
    /// the name survives the microphone being unplugged.
    private var inputSelection: Binding<String> {
        Binding(
            get: { preferences.inputDevice?.uid ?? InputDeviceCatalog.systemDefaultUID },
            set: { uid in
                preferences.inputDevice = InputDeviceCatalog.device(
                    forUID: uid,
                    available: state.inputDevices,
                    remembered: preferences.inputDevice
                )
                actions.inputDeviceChanged()
            }
        )
    }

    /// Reads as Automatic when the model doesn't have the stored language, but
    /// leaves the preference alone, so going back to a model that does have it
    /// brings it back.
    private var languageSelection: Binding<String> {
        Binding(
            get: { preferences.decodingLanguage ?? LanguageCatalog.automaticCode },
            set: { preferences.languageCode = $0 }
        )
    }

    private enum DestinationTag: Hashable {
        case nextToRecording, documents, custom, choose
    }

    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// "Choose Folder…" is an action in a popup's clothing: picking it opens
    /// the panel and stores nothing until the user confirms a folder. The
    /// coordinator re-assigns the preference on cancel, which snaps the popup
    /// back.
    private var destinationSelection: Binding<DestinationTag> {
        Binding(
            get: {
                switch preferences.transcriptDestination {
                case .nextToRecording: .nextToRecording
                case .documents: .documents
                case .custom: .custom
                }
            },
            set: { tag in
                switch tag {
                case .nextToRecording:
                    preferences.transcriptDestination = .nextToRecording
                case .documents:
                    preferences.transcriptDestination = .documents
                case .custom:
                    if let folder = preferences.customTranscriptFolder {
                        preferences.transcriptDestination = .custom(path: folder)
                    }
                case .choose:
                    actions.chooseTranscriptFolder()
                }
            }
        )
    }

    /// System Settings can change the login item behind our back, so it is
    /// re-read every time the window appears.
    private func syncLaunchAtLogin() {
        launchAtLogin = LaunchAtLogin.isEnabled
        launchAtLoginNeedsApproval = LaunchAtLogin.requiresApproval
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        guard enabled != LaunchAtLogin.isEnabled else { return }
        do {
            try LaunchAtLogin.setEnabled(enabled)
        } catch {
            Log.app.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
        }
        launchAtLogin = LaunchAtLogin.isEnabled
        launchAtLoginNeedsApproval = LaunchAtLogin.requiresApproval
        if launchAtLoginNeedsApproval {
            LaunchAtLogin.openLoginItemsSettings()
        }
    }
}

extension Bundle {
    var shortVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    var copyright: String {
        object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? ""
    }
}
