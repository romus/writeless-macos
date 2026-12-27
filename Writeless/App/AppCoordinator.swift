import AppKit
import WritelessCore

/// Wires the pieces together and owns the record → transcribe → copy
/// lifecycle. The transitions themselves live in `PhaseMachine`, which is
/// pure and unit-tested; this class performs their side effects.
final class AppCoordinator {
    private let state = AppState()
    private let preferences = Preferences()
    private let store = ModelStore()
    private let engine: TranscriptionEngine
    private let fileTranscriber: FileTranscriber
    private let recorder = AudioRecorder()
    /// A second capture, kept alive only while Settings is open, so the
    /// microphone row can show whether the chosen input is hearing anything.
    private let monitor = AudioRecorder(mode: .monitor)
    private let hotkey = GlobalHotkey()
    private let statusItem: StatusItemController
    private let pill: PillController
    private var settings: SettingsWindowController?

    private var tickTimer: Timer?
    private var engineTask: Task<Void, Never>?
    private var cacheSizeTask: Task<Void, Never>?
    private var transcriptionTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var transcriptionStartedAt: Date?
    private var noticeTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var activity: NSObjectProtocol?
    private var startRequestedAt: Date?
    private var lastToggleAt: Date?
    private var modelChangePending = false
    private var monitorTask: Task<Void, Never>?
    private var availabilityTask: Task<Void, Never>?
    private var deviceListener: AudioDevices.Listener?
    private var isSettingsOpen = false
    private var isMonitoring = false
    /// The file job in flight, and the files waiting behind it. Independent of
    /// the dictation phase: both can run at once.
    private var fileTask: Task<Void, Never>?
    private var fileQueue: [URL] = []

    init() {
        engine = TranscriptionEngine(store: store)
        fileTranscriber = FileTranscriber(engine: engine)
        statusItem = StatusItemController(state: state)
        pill = PillController(state: state)
    }

    // MARK: - Lifecycle

    func start() {
        preferences.appearance.apply()
        state.shortcut = preferences.shortcut
        state.microphone = Permissions.microphone
        refreshParagraphsAvailability()

        settings = SettingsWindowController(
            preferences: preferences,
            state: state,
            actions: SettingsActions(
                windowOpened: { [weak self] in self?.settingsWindowChanged(isOpen: true) },
                windowClosed: { [weak self] in
                    self?.setHotkeySuspended(false)
                    self?.settingsWindowChanged(isOpen: false)
                },
                shortcutChanged: { [weak self] in self?.registerHotkey() },
                inputDeviceChanged: { [weak self] in self?.inputDeviceChanged() },
                modelChanged: { [weak self] in self?.prepareModel() },
                retryModelDownload: { [weak self] in self?.prepareModel() },
                refreshModelCacheSize: { [weak self] in self?.refreshModelCacheSize() },
                clearModelCache: { [weak self] in self?.clearModelCache() },
                hotkeyRecordingChanged: { [weak self] isRecording in self?.setHotkeySuspended(isRecording) },
                chooseTranscriptFolder: { [weak self] in self?.chooseTranscriptFolder() }
            )
        )

        wireStatusItem()
        wireRecorder()
        observeModelStatus()
        observeSystemEvents()
        observeInputDevices()

        statusItem.install()
        registerHotkey(isInitial: true)
        prepareModel()
        requestPermissionsIfNeeded()
        startTicking()
        refreshUI()
        Log.app.info("Write Less started")
    }

    func showSettings() {
        settings?.show()
    }

    func transcribeFiles(_ urls: [URL]) {
        enqueueFiles(urls)
    }

    func shutDown() {
        tickTimer?.invalidate()
        engineTask?.cancel()
        cacheSizeTask?.cancel()
        transcriptionTask?.cancel()
        startTask?.cancel()
        noticeTask?.cancel()
        monitorTask?.cancel()
        availabilityTask?.cancel()
        fileQueue.removeAll()
        fileTask?.cancel()
        if let deviceListener {
            AudioDevices.removeListener(deviceListener)
            self.deviceListener = nil
        }
        hotkey.unregister()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers.removeAll()
        endActivity()
        pill.close()
        statusItem.remove()
        // Quitting never waits on audio teardown; the process going away
        // releases the device anyway.
        Task { await recorder.cancel() }
        Task { await monitor.cancel() }
    }

    // MARK: - Wiring

    private func wireStatusItem() {
        statusItem.onToggle = { [weak self] in self?.handle(.toggleRequested) }
        statusItem.onCancel = { [weak self] in self?.handle(.cancelRequested) }
        statusItem.onRetryDownload = { [weak self] in self?.prepareModel() }
        statusItem.onOpenSettings = { [weak self] in self?.settings?.show() }
        statusItem.onOpenMicrophoneSettings = { Permissions.openMicrophoneSettings() }
        statusItem.onTranscribeFile = { [weak self] in self?.chooseFiles() }
        statusItem.onCancelFile = { [weak self] in self?.cancelFileJob() }
    }

    private func wireRecorder() {
        // Both callbacks arrive off the main thread.
        recorder.onFirstBuffer = { [weak self] in
            Task { @MainActor in self?.handle(.audioStarted) }
        }
        recorder.onInterrupted = { [weak self] in
            Task { @MainActor in self?.handle(.audioInterrupted) }
        }
    }

    private func observeModelStatus() {
        let statuses = engine.statuses
        engineTask = Task { [weak self] in
            for await status in statuses {
                guard let self else { return }
                state.modelStatus = status
                // The size on disk only moves when a download does, and only
                // matters once the Advanced section has asked for a value.
                if status == .ready, state.modelCacheBytes != nil { refreshModelCacheSize() }
                refreshUI()
            }
        }
    }

    private func observeSystemEvents() {
        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handle(.audioInterrupted) }
            }
        )
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.pill.reattach() }
            }
        )
        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.pill.reattach() }
            }
        )
    }

    /// Devices come and go — AirPods connect, a display is unplugged, the
    /// system input changes under us — and the picker has to keep up.
    private func observeInputDevices() {
        deviceListener = AudioDevices.addListener(queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.refreshInputDevices() }
        }
        refreshInputDevices()
    }

    private func refreshInputDevices() {
        // An input that vanishes mid-recording is not handled here: the
        // recorder hears about it from the engine first and re-binds itself.
        let devices = InputDeviceCatalog.deduplicated(AudioDevices.inputs())
        if devices.map(\.uid) != state.inputDevices.map(\.uid) {
            let names = devices.map(\.name).joined(separator: ", ")
            Log.audio.info("Inputs: \(names.isEmpty ? "none" : names, privacy: .public)")
        }
        state.inputDevices = devices
    }

    // MARK: - State machine

    private func handle(_ event: PhaseEvent) {
        let decision = PhaseMachine.decide(phase: state.phase, event: event, blocker: currentBlocker())
        if decision.action != .none {
            Log.app.info("\(String(describing: event), privacy: .public) in \(String(describing: self.state.phase), privacy: .public) → \(String(describing: decision.action), privacy: .public)")
        }
        state.phase = decision.phase
        perform(decision.action)
        refreshUI()
    }

    private func currentBlocker() -> RecordingBlocker? {
        if state.microphone == .denied { return .microphoneDenied }
        return state.modelStatus.recordingBlocker
    }

    private func perform(_ action: PhaseAction) {
        switch action {
        case .none:
            break

        case .startRecording:
            startRecording()

        case .markRecording:
            state.recordingStartedAt = Date()
            state.elapsedSeconds = 0

        case .stopAndTranscribe:
            startTask?.cancel()
            startTask = nil
            stopAndTranscribe()

        case .abortRecording(let notice):
            startTask?.cancel()
            startTask = nil
            Task { await recorder.cancel() }
            endRecordingSession()
            show(notice)

        case .rejectRecording(let blocker):
            switch blocker {
            case .microphoneDenied:
                showMicrophoneAlert()
            case .modelUnavailable:
                // Nothing downloads a model on its own any more, so the first
                // dictation after a cleared cache is what starts it.
                prepareModel()
                show(.modelDownloading(percent: 0))
            case .modelDownloading, .modelPreparing:
                show(blocker.notice)
            }

        case .cancelTranscription:
            transcriptionTask?.cancel()
            transcriptionTask = nil
            endRecordingSession()
            applyPendingModelChange()

        case .finish:
            endRecordingSession()
            applyPendingModelChange()

        case .beep:
            Sounds.beep()
        }
    }

    // MARK: - Recording

    private func startRecording() {
        state.levels.reset()
        state.recordingStartedAt = nil
        state.elapsedSeconds = 0
        setInputLevel(0)
        startRequestedAt = Date()

        // The dictation wants the device to itself: two clients of one
        // Bluetooth input is a good way to be handed a format nobody asked for.
        setMonitoring(false)
        let monitorStopped = monitorTask
        let device = preferences.inputDevice

        startTask = Task { [weak self] in
            guard let self else { return }
            if Permissions.microphone == .undetermined {
                // This can sit on the permission dialog for as long as the user
                // takes to read it, by which point the watchdog may have given up.
                _ = await Permissions.requestMicrophone()
                guard !Task.isCancelled, state.phase == .starting else { return }
                state.microphone = Permissions.microphone
            }
            guard Permissions.microphone == .granted else {
                handle(.startFailed)
                return
            }
            await monitorStopped?.value
            guard !Task.isCancelled else { return }
            do {
                try await recorder.start(device: device)
                // `.recording` counts as fine: the first buffer, and the phase
                // change with it, can land before `start()` gets back here.
                guard !Task.isCancelled, state.phase == .starting || state.phase == .recording else {
                    // The recording was abandoned while the engine was starting.
                    await recorder.cancel()
                    return
                }
            } catch {
                Log.audio.error("Could not start recording: \(error.localizedDescription, privacy: .public)")
                guard !Task.isCancelled else { return }
                handle(.startFailed)
            }
        }
    }

    private func stopAndTranscribe() {
        let model = preferences.model
        let language = preferences.decodingLanguage
        let paragraphs = preferences.paragraphs

        transcriptionStartedAt = Date()
        transcriptionTask = Task { [weak self] in
            guard let self else { return }
            let samples = await recorder.stop()

            do {
                try Task.checkCancellation()

                // WhisperKit's own no-speech check is a stub in 1.1.0, so
                // silence is filtered here instead of being turned into
                // invented text. A quarter of an hour of audio is a lot of
                // arithmetic and a big copy, so it happens off the main actor.
                let (gate, speech) = await Task.detached(priority: .userInitiated) {
                    let gate = SpeechGate.analyze(samples: samples)
                    return (gate, gate.hasSpeech ? Array(samples[gate.range]) : [])
                }.value
                try Task.checkCancellation()
                Log.audio.info("Captured \(samples.count, privacy: .public) samples, \(gate.speechSeconds, privacy: .public) s of speech")

                guard gate.hasSpeech else {
                    finishTranscription(notice: .noSpeechDetected)
                    return
                }

                let raw = try await engine.transcribe(
                    samples: speech,
                    model: model,
                    language: language
                )
                try Task.checkCancellation()

                let cleaned = TranscriptCleaner.clean(raw, speechSeconds: gate.speechSeconds)
                guard !cleaned.isEmpty else {
                    finishTranscription(notice: .noSpeechDetected)
                    return
                }

                let text = await paragraphed(cleaned, enabled: paragraphs)
                try Task.checkCancellation()

                Clipboard.copy(text)
                let paragraphCount = text.components(separatedBy: "\n\n").count
                Log.app.info("Copied \(text.count, privacy: .public) characters in \(paragraphCount, privacy: .public) paragraph(s) to the clipboard")
                if preferences.soundOnFinish { Sounds.playFinished() }
                finishTranscription(notice: .copiedToClipboard)
            } catch is CancellationError {
                Log.app.debug("Transcription cancelled")
            } catch {
                Log.app.error("Transcription failed: \(error.localizedDescription, privacy: .public)")
                finishTranscription(notice: .transcriptionFailed)
            }
        }
    }

    /// Optional in every sense: off by default, skipped when Apple Intelligence
    /// is not available or the text is too short, and abandoned on any error.
    /// Whatever happens, the words are the speech model's; only the blank lines are new.
    private func paragraphed(_ text: String, enabled: Bool) async -> String {
        guard enabled, ParagraphFormatter.availability == .available else { return text }
        let (sentences, starts) = await Task.detached(priority: .userInitiated) { () -> ([String], [Int]?) in
            let sentences = SentenceSplitter.split(text)
            guard ParagraphLayout.isWorthSplitting(sentences) else {
                Log.structure.info("Paragraphs skipped: \(sentences.count, privacy: .public) sentences, \(ParagraphLayout.wordCount(sentences), privacy: .public) words")
                return (sentences, nil)
            }
            return (sentences, await ParagraphFormatter.paragraphStarts(for: sentences))
        }.value
        guard let starts else { return text }
        return ParagraphLayout.apply(starts: starts, to: sentences)
    }

    private func finishTranscription(notice: Notice) {
        // Every transcription ends here, so the notice doubles as the one-line
        // record of how it went.
        Log.app.info("Transcription finished: \(String(describing: notice), privacy: .public)")
        show(notice)
        handle(.transcriptionFinished)
    }

    private func endRecordingSession() {
        transcriptionStartedAt = nil
        state.recordingStartedAt = nil
        state.elapsedSeconds = 0
        state.levels.reset()
        state.inputLevel = 0
        startRequestedAt = nil
    }

    // MARK: - Files

    /// The open panel and `open -a` both end up here. A job already running
    /// keeps going; the new files wait their turn.
    private func enqueueFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        fileQueue += urls
        Log.files.info("Queued \(urls.count, privacy: .public) file(s) for transcription")
        startNextFile()
    }

    private func chooseFiles() {
        FilePanels.chooseAudioFiles { [weak self] urls in
            guard let self else { return }
            enqueueFiles(urls)
            // Same rule as closing Settings: give focus back, or the user's
            // next ⌘V lands nowhere.
            if !isSettingsOpen { NSApp.hide(nil) }
        }
    }

    private func chooseTranscriptFolder() {
        let current = preferences.customTranscriptFolder.map { URL(filePath: $0, directoryHint: .isDirectory) }
        FilePanels.chooseFolder(current: current, sheetOn: settings?.visibleWindow) { [weak self] url in
            guard let self else { return }
            if let url {
                let path = url.path(percentEncoded: false)
                preferences.customTranscriptFolder = path
                preferences.transcriptDestination = .custom(path: path)
                Log.files.info("Transcripts go to \(path, privacy: .public)")
            } else {
                // Observation counts an equal value as a change, which is what
                // snaps the popup back from "Choose Folder…".
                preferences.transcriptDestination = preferences.transcriptDestination
            }
        }
    }

    private func startNextFile() {
        guard fileTask == nil, !fileQueue.isEmpty else { return }
        let url = fileQueue.removeFirst()
        let model = preferences.model
        let language = preferences.decodingLanguage
        let paragraphs = preferences.paragraphs
        let destination = preferences.transcriptDestination

        state.fileJob = FileTranscriptionProgress(fileName: url.lastPathComponent)
        refreshUI()

        fileTask = Task { [weak self] in
            guard let self else { return }
            do {
                let output = try await fileTranscriber.transcribe(
                    file: url, model: model, language: language
                ) { [weak self] event in
                    Task { @MainActor in self?.fileJobAdvanced(event) }
                }
                try Task.checkCancellation()

                let cleaned = TranscriptCleaner.clean(output.text, speechSeconds: output.speechSeconds)
                guard !cleaned.isEmpty else {
                    finishFile(url, notice: .noSpeechDetected)
                    return
                }

                state.fileJob?.isFormatting = true
                refreshUI()
                let text = await paragraphed(cleaned, enabled: paragraphs)
                try Task.checkCancellation()

                // Off the main actor: the first write into Documents or
                // Downloads brings up the system's consent prompt.
                let saved = try await Task.detached(priority: .userInitiated) {
                    try TranscriptWriter.save(text, for: url, destination: destination)
                }.value
                let paragraphCount = text.components(separatedBy: "\n\n").count
                let folder = saved.deletingLastPathComponent().path(percentEncoded: false)
                Log.files.info("Saved \(saved.lastPathComponent, privacy: .public) (\(text.count, privacy: .public) characters, \(paragraphCount, privacy: .public) paragraph(s)) to \(folder, privacy: .public)")
                if preferences.soundOnFinish { Sounds.playFinished() }
                finishFile(url, notice: .transcriptSaved(saved.lastPathComponent))
            } catch is CancellationError {
                Log.files.info("File transcription cancelled: \(url.lastPathComponent, privacy: .public)")
                finishFile(url, notice: nil)
            } catch let error as AudioFileReader.ReadError {
                Log.files.error("Could not read \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                finishFile(url, notice: .fileUnreadable)
            } catch let error as TranscriptWriter.WriteError {
                Log.files.error("\(error.localizedDescription, privacy: .public)")
                finishFile(url, notice: .transcriptNotSaved)
            } catch {
                Log.files.error("File transcription failed: \(error.localizedDescription, privacy: .public)")
                finishFile(url, notice: .transcriptionFailed)
            }
        }
    }

    private func fileJobAdvanced(_ event: FileTranscriber.Event) {
        switch event {
        case .opened(let totalSeconds): state.fileJob?.totalSeconds = totalSeconds
        case .started: state.fileJob?.startedAt = Date()
        case .advanced(let doneSeconds): state.fileJob?.doneSeconds = doneSeconds
        }
        // With the menu closed nothing else repaints the icon's progress line.
        refreshUI()
    }

    private func finishFile(_ url: URL, notice: Notice?) {
        fileTask = nil
        state.fileJob = nil
        if let notice { show(notice) }
        applyPendingModelChange()
        refreshUI()
        startNextFile()
    }

    /// Stops the current file and forgets the ones waiting. The engine notices
    /// at the end of the piece it is on, so the block can linger a few seconds.
    private func cancelFileJob() {
        fileQueue.removeAll()
        fileTask?.cancel()
    }

    // MARK: - Microphone

    /// Applies to whatever is running: an in-flight dictation moves to the new
    /// microphone without losing what it has, and an idle recorder simply
    /// remembers the choice for next time.
    private func inputDeviceChanged() {
        let device = preferences.inputDevice
        Log.audio.info("Microphone set to \(device?.name ?? "the system input", privacy: .public)")
        Task { [weak self] in
            guard let self else { return }
            await recorder.switchInput(to: device)
            await monitor.switchInput(to: device)
        }
    }

    private func settingsWindowChanged(isOpen: Bool) {
        isSettingsOpen = isOpen
        updateMonitoring()
        updateAvailabilityPolling()
    }

    // MARK: - Paragraphs

    /// Apple Intelligence can be switched on in System Settings while our
    /// window is open, and its model takes a while to arrive after that. The
    /// row catches up by re-reading availability every couple of seconds for
    /// as long as Settings is showing it; nothing runs otherwise.
    private func updateAvailabilityPolling() {
        availabilityTask?.cancel()
        availabilityTask = nil
        refreshParagraphsAvailability()
        guard isSettingsOpen else { return }
        availabilityTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                refreshParagraphsAvailability()
            }
        }
    }

    private func refreshParagraphsAvailability() {
        let availability = ParagraphFormatter.availability
        guard availability != state.paragraphsAvailability else { return }
        Log.structure.info("Paragraphs availability: \(String(describing: availability), privacy: .public)")
        state.paragraphsAvailability = availability
    }

    private func updateMonitoring() {
        setMonitoring(isSettingsOpen && state.phase == .idle && state.microphone == .granted)
    }

    /// Starts and stops are chained rather than fired in parallel: they share
    /// one engine, and a stop that overtakes its start leaves the device open.
    private func setMonitoring(_ enabled: Bool) {
        guard enabled != isMonitoring else { return }
        isMonitoring = enabled

        let device = preferences.inputDevice
        let previous = monitorTask
        monitorTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if enabled {
                do {
                    try await monitor.start(device: device)
                } catch {
                    Log.audio.error("Could not watch the input level: \(error.localizedDescription, privacy: .public)")
                }
            } else {
                await monitor.cancel()
                setInputLevel(0)
            }
        }
    }

    // MARK: - Model

    private func prepareModel() {
        guard state.phase == .idle, state.fileJob == nil else {
            // Swapping the pipeline mid-transcription would kill it, and
            // swapping it mid-recording would make the stop wait for a fresh
            // download before it could transcribe anything. A file job holds
            // it for the same reason, piece after piece.
            modelChangePending = true
            return
        }
        let model = preferences.model
        Task { await engine.prepare(model) }
    }

    /// The walk is metadata only, but it is still filesystem work, and
    /// `ModelStore` is nonisolated — from a plain `Task` it would run right
    /// here, on the main actor.
    private func refreshModelCacheSize() {
        cacheSizeTask?.cancel()
        let store = self.store
        cacheSizeTask = Task { [weak self] in
            let bytes = await Task.detached(priority: .utility) { store.totalBytesOnDisk() }.value
            guard !Task.isCancelled, let self else { return }
            state.modelCacheBytes = bytes
        }
    }

    /// Refused rather than deferred, unlike a model change: a wipe that fires
    /// minutes later, long after the user confirmed it, is a bug. Settings
    /// disables the button off-idle too.
    private func clearModelCache() {
        guard state.phase == .idle, state.fileJob == nil else { return }
        Task { [weak self] in
            await self?.engine.clearCache()
            self?.refreshModelCacheSize()
        }
    }

    private func applyPendingModelChange() {
        guard modelChangePending else { return }
        modelChangePending = false
        prepareModel()
    }

    // MARK: - Hotkey

    private func registerHotkey(isInitial: Bool = false) {
        hotkey.onFire = { [weak self] in self?.hotkeyFired() }
        let status = hotkey.register(preferences.shortcut)
        state.shortcut = preferences.shortcut
        state.hotkeyStatus = status
        Log.hotkey.info("Registered \(self.preferences.shortcut.displayString, privacy: .public): \(String(describing: status), privacy: .public)")
        if isInitial, status == .takenBySystem { showSystemConflictAlert() }
        refreshUI()
    }

    private func setHotkeySuspended(_ suspended: Bool) {
        if suspended {
            hotkey.suspend()
        } else {
            state.hotkeyStatus = hotkey.resume()
            refreshUI()
        }
    }

    private func hotkeyFired() {
        let now = Date()
        // Carbon can deliver a burst if the key repeats.
        if let lastToggleAt, now.timeIntervalSince(lastToggleAt) < 0.2 { return }
        lastToggleAt = now
        handle(.toggleRequested)
    }

    // MARK: - Permissions

    private func requestPermissionsIfNeeded() {
        Task { [weak self] in
            guard let self else { return }
            if Permissions.microphone == .undetermined {
                _ = await Permissions.requestMicrophone()
            }
            state.microphone = Permissions.microphone
            refreshUI()
        }
    }

    private func showMicrophoneAlert() {
        // Never run a modal inside the Carbon hot key callback.
        Task { @MainActor in self.runMicrophoneAlert() }
    }

    private func runMicrophoneAlert() {
        let alert = NSAlert()
        alert.messageText = "Write Less needs access to the microphone"
        alert.informativeText = "Turn on Microphone for Write Less in System Settings → Privacy & Security."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            Permissions.openMicrophoneSettings()
        }
    }

    private func showSystemConflictAlert() {
        Task { @MainActor in self.runSystemConflictAlert() }
    }

    private func runSystemConflictAlert() {
        let alert = NSAlert()
        alert.messageText = "\(preferences.shortcut.displayString) is already used by macOS"
        alert.informativeText = """
            macOS handles this shortcut first, so Write Less never sees it. \
            Choose another shortcut, or turn the system one off in Keyboard Settings.
            """
        alert.addButton(withTitle: "Choose Shortcut…")
        alert.addButton(withTitle: "Open Keyboard Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: settings?.show()
        case .alertSecondButtonReturn: Permissions.openKeyboardShortcutSettings()
        default: break
        }
    }

    // MARK: - Ticking

    private func startTicking() {
        // .common mode, or the timer stops while the menu is open.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func tick() {
        // `takeLevel` resets the peak, so it is read once per tick and shared:
        // a second reader would see the silence the first one left behind.
        if state.isRecording {
            let level = LevelMeter.normalized(rms: recorder.takeLevel())
            state.levels.push(level)
            setInputLevel(level)
            if let startedAt = state.recordingStartedAt {
                state.elapsedSeconds = Date().timeIntervalSince(startedAt)
            }
            refreshUI()
        } else {
            if isMonitoring {
                setInputLevel(LevelMeter.normalized(rms: monitor.takeLevel()))
            }
            if statusItem.isMenuOpen { statusItem.refresh() }
        }
        checkWatchdogs()
    }

    /// Observation counts an equal value as a change, and a silent room would
    /// otherwise redraw the meter twenty times a second for nothing.
    private func setInputLevel(_ level: Float) {
        if level != state.inputLevel { state.inputLevel = level }
    }

    private func checkWatchdogs() {
        let now = Date()
        switch state.phase {
        case .starting:
            if let startRequestedAt, now.timeIntervalSince(startRequestedAt) > 10 {
                handle(.startTimedOut)
            }
        case .recording:
            if let last = recorder.lastBufferAt, now.timeIntervalSince(last) > 5 {
                Log.audio.error("No audio for 5 seconds; stopping")
                handle(.audioStalled)
            } else if let startedAt = state.recordingStartedAt, now.timeIntervalSince(startedAt) > 15 * 60 {
                handle(.maxDurationReached)
            }
        case .transcribing:
            // Transcription waits on the model, which can be loading; a
            // ceiling keeps a wedged load from parking the app here forever.
            if let transcriptionStartedAt, now.timeIntervalSince(transcriptionStartedAt) > 300 {
                Log.app.error("Transcription exceeded five minutes; cancelling")
                show(.transcriptionFailed)
                handle(.cancelRequested)
            }

        case .idle:
            break
        }
    }

    // MARK: - UI

    private func refreshUI() {
        statusItem.refresh()
        pill.refresh()
        updateActivity()
        updateMonitoring()
    }

    private func show(_ notice: Notice?) {
        noticeTask?.cancel()
        state.notice = notice
        guard notice != nil else { return }

        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled, let self else { return }
            state.notice = nil
            refreshUI()
        }
    }

    /// Keeps timers and downloads running at full speed while there is work.
    private func updateActivity() {
        let isModelBusy: Bool
        switch state.modelStatus {
        case .downloading, .preparing: isModelBusy = true
        default: isModelBusy = false
        }

        if state.phase != .idle || isModelBusy || state.fileJob != nil {
            guard activity == nil else { return }
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated], reason: "Recording and transcribing"
            )
        } else {
            endActivity()
        }
    }

    private func endActivity() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
    }
}
