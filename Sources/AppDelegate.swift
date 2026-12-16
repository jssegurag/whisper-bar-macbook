import Cocoa
import AVFoundation
import CoreGraphics
import UserNotifications

/// Coordina todos los módulos y gestiona la barra de menú.
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    // MARK: - Dependencias

    private let config        = Config.shared
    private let recorder      = AudioRecorder()
    private let transcriber   = Transcriber()
    private let hotkey        = HotkeyManager()
    private let audioFeedback = AudioFeedback()
    private let translator      = TranslationProcessor()
    private let history       = TranscriptionHistory.shared

    /// Modo de grabación actual (transcripción o traducción)
    private var recordingMode: RecordingMode = .transcribe
    private enum RecordingMode { case transcribe, translate, agent }

    private var statusItem: NSStatusItem!

    /// App destino del paste, capturada al iniciar grabación.
    /// Necesaria porque al hacer click en el pill, aunque el panel sea nonactivating,
    /// la app destino puede perder foco efectivo y Cmd+V no llegaría al editor.
    private var pasteTargetApp: NSRunningApplication?

    /// Recuerda la última app externa activa. Nuestras ventanas roban el foco, así
    /// que sin esto el destino del paste se pierde en cuanto el usuario abre
    /// Preferencias, el Historial o los Snippets.
    private let pasteTracker = PasteTargetTracker.shared

    /// Ajustes del dictado en curso, resueltos al presionar el atajo.
    ///
    /// Se resuelve una sola vez y viaja: ninguna etapa vuelve a consultar Config.
    /// Si lo hiciera, cambiar de aplicación mientras corre una transcripción
    /// larga aplicaría medio perfil de una app y medio de otra.
    private var session: DictationSession = .global()

    /// Bandera de cancelación: impide el paste si el usuario canceló durante transcripción.
    private var isCancelled = false

    /// Monitor global del teclado activo sólo mientras se graba o transcribe.
    private var escKeyMonitor: Any?

    /// Evita mostrar el diálogo de Accesibilidad más de una vez por sesión.
    private var hasPromptedForAccessibility = false

    // MARK: - Animación de grabación

    private var iconTimer: Timer?
    private var iconPhase: CGFloat = 0

    // MARK: - Ciclo de vida

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMenuBar()
        setupNotifications()

        // Permisos encadenados: cada uno espera al anterior para no solapar diálogos.
        // Si el permiso ya fue concedido, el callback se llama de inmediato (sin diálogo)
        // y la cadena avanza sin mostrar nada al usuario.
        AudioRecorder.requestPermission { [weak self] _ in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.checkAccessibilityPermission()
                }
            }
        }

        // Callback para actualizar menú cuando la ventana flotante cambia de estado
        FloatingTranscriptionWindowController.shared.onWindowStateChanged = { [weak self] in
            DispatchQueue.main.async { self?.rebuildMenu() }
        }

        // Pill flotante de micrófono (toggle de grabación)
        PillWindowController.shared.onPillTapped = { [weak self] in
            DispatchQueue.main.async { self?.handlePillTap() }
        }
        PillWindowController.shared.onPillCancelTapped = { [weak self] in
            DispatchQueue.main.async { self?.cancelRecording() }
        }
        PillWindowController.shared.onIntentToggled = { [weak self] in
            self?.toggleIntent()
        }
        refreshAgentAvailability()
        PillWindowController.shared.onPillHiddenByUser = { [weak self] in
            DispatchQueue.main.async { self?.rebuildMenu() }
        }
        if config.floatingPillEnabled {
            PillWindowController.shared.showPill()
        }

        // Transcripción: ⌘⌥
        registerHotkeys()
        NotificationCenter.default.addObserver(
            forName: .gluffiHotkeysChanged, object: nil, queue: .main) { [weak self] _ in
                self?.registerHotkeys()
                self?.refreshAgentAvailability()
                self?.rebuildMenu()
        }

        if !config.isValid {
            Notifier.shared.post(AppNotification.setupIncomplete(SetupStatus.current(config)))
        }

        // Verificar actualizaciones de Homebrew en segundo plano (sin bloquear el inicio).
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 8) {
            UpdateChecker.shared.checkForUpdates { hasUpdate in
                guard hasUpdate else { return }
                self.postUpdateNotification()
            }
        }

    }

    private func checkAccessibilityPermission() {
        guard !AXIsProcessTrusted(), !hasPromptedForAccessibility else { return }
        hasPromptedForAccessibility = true

        // AXIsProcessTrustedWithOptions con prompt=true muestra el diálogo nativo
        // del sistema ("Gluffi quiere controlar esta computadora") y abre
        // Configuración del Sistema → Accesibilidad cuando el usuario lo acepta.
        // Activar la app primero garantiza que el diálogo aparezca en primer plano.
        NSApp.activate(ignoringOtherApps: true)
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)

        // El diálogo del sistema dice «concede el permiso en Ajustes», y ahí es
        // donde el usuario se atasca: tras recompilar, Gluffi YA aparece marcada
        // en la lista y el permiso sigue denegado, porque la entrada se ató al
        // binario anterior. Volver a marcarla no arregla nada; hay que quitarla y
        // añadirla otra vez. Sin este aviso, el síntoma es que se dicta y no se
        // pega nada, sin explicación.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard !AXIsProcessTrusted() else { return }
            self?.notifyAccessibilityStale()
        }
    }

    private func notifyAccessibilityStale() {
        Notifier.shared.post(AppNotification.Content(
            title: "Gluffi no puede pegar el texto",
            body: "Falta el permiso de Accesibilidad. Si ya aparece marcada en Ajustes, "
                + "quítala de la lista con «−», vuelve a añadirla y reinicia Gluffi: "
                + "el permiso se ató a la versión anterior de la app.",
            actions: [.configure, .dismiss],
            identifier: "accessibility"))
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkey.tearDown()
        stopIconAnimation()
        FloatingTranscriptionWindowController.shared.hideWindow()
        PillWindowController.shared.hidePill()
    }

    // MARK: - Barra de menú

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIconState(.idle)
        // Rastrea qué app externa está activa para saber dónde pegar después.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self?.pasteTracker.record(app)
        }
        pasteTracker.record(NSWorkspace.shared.frontmostApplication)

        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.minimumWidth = Theme.menuWidth
        menu.delegate = self

        // Tres accesos rápidos arriba. Reemplazan las cuatro filas que solo
        // recordaban atajos: ahora el atajo se lee al lado de su propia acción.
        let tilesItem = NSMenuItem()
        tilesItem.view = MenuTilesView(tiles: [
            MenuTilesView.Tile(symbol: "mic",
                               label: recordTileLabel,
                               isActive: recorder.isRecording,
                               action: #selector(recordTileTapped),
                               showsWave: recorder.isRecording),
            MenuTilesView.Tile(symbol: "waveform",
                               label: "En vivo",
                               isActive: FloatingTranscriptionWindowController.shared.isVisible,
                               action: #selector(toggleFloatingAction)),
            MenuTilesView.Tile(symbol: "capsule",
                               label: "Píldora",
                               isActive: config.floatingPillEnabled,
                               action: #selector(togglePillAction)),
        ], target: self)
        menu.addItem(tilesItem)

        // Única fila que queda del diagnóstico: nombra qué falta, y lleva a
        // resolverlo. Las otras seis se fueron a la ventana de Configuración.
        let status = SetupStatus.current(config)
        let statusColor = status.needsAttention ? Theme.warnNS : Theme.brandNS
        menu.addItem(row(leading: .symbol("gearshape", tint: statusColor),
                         title: status.menuRowTitle,
                         action: #selector(openSetup),
                         showsChevron: true,
                         trailingDot: statusColor))

        menu.addItem(.separator())

        let activeSnippets = SnippetStore.shared.activeSnippets
        if !activeSnippets.isEmpty {
            let insertItem = row(leading: .symbol("text.badge.plus", tint: nil),
                                 title: "Insertar snippet",
                                 action: nil,
                                 showsChevron: true)
            let submenu = NSMenu()
            submenu.minimumWidth = 210
            for snippet in activeSnippets {
                let item = NSMenuItem(title: snippet.name,
                                      action: #selector(insertSnippet(_:)),
                                      keyEquivalent: "")
                item.target = self
                item.representedObject = snippet.id.uuidString
                // Los sensibles se marcan: insertarlos no pide autenticación, así
                // que conviene saber qué se está pegando antes de pulsar.
                if snippet.isSensitive {
                    item.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "sensible")
                }
                submenu.addItem(item)
            }
            insertItem.submenu = submenu
            menu.addItem(insertItem)
            menu.addItem(.separator())
        }

        // También en el menú: la píldora se puede ocultar, y sin esto quien la
        // esconde se queda sin forma de cambiar de modo.
        if config.agentModeEnabled, config.isLlmValid {
            let modo = PillWindowController.shared.intent
            menu.addItem(row(leading: .symbol(modo.symbol,
                                              tint: modo == .agent ? Theme.warnNS : nil),
                             title: modo == .agent
                                    ? "Modo: redactar lo que pides"
                                    : "Modo: transcribir lo que dices",
                             action: #selector(handleToggleIntent)))
            menu.addItem(.separator())
        }

        menu.addItem(row(leading: .symbol("clock", tint: nil), title: "Historial…",
                         action: #selector(openHistory), keyEquivalent: "h"))
        menu.addItem(row(leading: .symbol("character.book.closed", tint: nil), title: "Diccionario…",
                         action: #selector(openDictionary), keyEquivalent: "d"))
        menu.addItem(row(leading: .symbol("text.alignleft", tint: nil), title: "Snippets…",
                         action: #selector(openSnippets), keyEquivalent: "s"))
        menu.addItem(row(leading: .symbol("slider.horizontal.3", tint: nil), title: "Preferencias…",
                         action: #selector(openPreferences), keyEquivalent: ","))

        menu.addItem(.separator())
        menu.addItem(row(leading: .none, title: "Salir de Gluffi",
                         action: #selector(quit), keyEquivalent: "q"))

        statusItem.menu = menu
    }

    /// Etiqueta del tile de grabar según el estado.
    private var recordTileLabel: String {
        if recorder.isRecording { return "Grabando" }
        return iconState == .idle ? "Grabar" : "Procesando"
    }

    /// Fila con vista propia. El resaltado verde del handoff no se puede lograr
    /// con filas nativas: `NSMenu` usa el color de acento del sistema.
    private func row(leading: MenuRowView.Leading,
                     title: String,
                     action: Selector?,
                     keyEquivalent: String = "",
                     showsChevron: Bool = false,
                     trailingDot: NSColor? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        let glyph = keyEquivalent.isEmpty ? nil : "⌘" + keyEquivalent.uppercased()
        item.view = MenuRowView(leading: leading, title: title,
                                shortcut: glyph, showsChevron: showsChevron,
                                trailingDot: trailingDot)
        return item
    }


    func menuWillOpen(_ menu: NSMenu) {
        // Siempre se refresca: el menú puede abrirse muchas veces antes de que el
        // usuario haga algo, y cada vez la app de destino puede ser otra.
        pasteTargetApp = currentPasteTarget()
    }

    // MARK: - Icono de la barra

    /// Estado que se está mostrando. Los seis estados de la app se comunican con
    /// tres tratamientos del logo (ver MenuBarIcon), no con seis emoji.
    private var iconState: MenuBarIcon.AppState = .idle

    private func setIconState(_ state: MenuBarIcon.AppState) {
        DispatchQueue.main.async {
            self.iconState = state
            self.iconTimer?.invalidate()
            self.iconTimer = nil
            self.iconPhase = 0
            self.renderIcon()

            let treatment = MenuBarIcon.treatment(for: state)
            guard MenuBarIcon.isAnimated(treatment) else { return }
            // 30 fps: suficiente para la onda y el anillo, y no calienta la CPU
            // por un icono de 16 px.
            self.iconTimer = Timer.scheduledTimer(withTimeInterval: 1 / 30.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.iconPhase += treatment == .recording ? 0.22 : 0.34
                self.renderIcon()
                // La onda de la píldora sigue el volumen real: se aprovecha el
                // mismo tic para no montar un segundo temporizador.
                if treatment == .recording {
                    PillWindowController.shared.setMicLevel(self.recorder.currentLevel())
                }
            }
        }
    }

    private func renderIcon() {
        let image = MenuBarIcon.image(treatment: MenuBarIcon.treatment(for: iconState),
                                     phase: iconPhase,
                                     needsSetup: SetupStatus.current(config).needsAttention)
        statusItem.button?.image = image
        statusItem.button?.title = ""
    }

    private func stopIconAnimation() {
        iconTimer?.invalidate()
        iconTimer = nil
    }


    // MARK: - Grabación

    private func startRecording() {
        // Se captura SIEMPRE, no solo si está vacío.
        //
        // Antes se conservaba el valor anterior si existía, y eso convivía con un
        // paste() que ignoraba el destino capturado. Al arreglar paste() para que
        // active la app de destino, un valor rancio dejó de ser inofensivo: abrir
        // el menú deja capturada la app de ese momento, y si luego el usuario
        // cambia de ventana y dicta, el texto se pegaba en la anterior.
        //
        // PasteTargetTracker ya resuelve el caso que motivó el guard original: si
        // el frontmost es una ventana nuestra, devuelve la última app externa.
        pasteTargetApp = currentPasteTarget()
        // El perfil sale de la app a la que se va a pegar, y se congela aquí.
        session = resolvedSession()
        PillWindowController.shared.setProfileName(session.profileName)
        isCancelled = false
        registerEscMonitor()
        do {
            try recorder.start()
            setIconState(.recording)
            PillWindowController.shared.setState(.recording)
        } catch {
            Notifier.shared.post(AppNotification.recordingFailed(
                permission: AVCaptureDevice.authorizationStatus(for: .audio),
                hasInputDevice: AVCaptureDevice.default(for: .audio) != nil,
                systemMessage: error.localizedDescription))
            removeEscMonitor()
            PillWindowController.shared.setState(.idle)
            pasteTargetApp = nil
        }
    }

    /// El perfil que aplica a este dictado, resuelto sobre la app destino.
    private func resolvedSession() -> DictationSession {
        let bundleID = pasteTargetApp?.bundleIdentifier
        let perfil = ProfileResolver.resolve(bundleID: bundleID,
                                             among: ProfileStore.shared.profiles)
        return DictationSession.make(profile: perfil, bundleID: bundleID,
                                     appName: pasteTargetApp?.localizedName,
                                     intent: PillWindowController.shared.intent)
    }

    /// ¿Hay una operación (grabación o transcripción) que se pueda cancelar?
    ///
    /// La señal es el monitor de Escape, no el estado del grabador ni el del
    /// sonido, porque su vida es exactamente la de la operación: se registra en
    /// `startRecording()` y se quita al fallar el arranque, al cancelar y en
    /// `resetIdleUI()`.
    ///
    /// Las dos señales que se usaban antes —`recorder.isRecording ||
    /// audioFeedback.isPlaying`— no cubren la fase de transcripción:
    /// `stopAndTranscribe()` ya llamó a `recorder.stop()`, así que `isRecording`
    /// es `false` mientras whisper corre, y el guard quedaba colgando solo de
    /// `audioFeedback.isPlaying` — que es `false` con el sonido apagado, porque
    /// `AudioFeedback.start()` sale temprano sin tocar `isPlaying`. Con
    /// `audioFeedbackEnabled = false` no había manera de cancelar una
    /// transcripción: ni Escape ni el botón de la píldora hacían nada, en
    /// silencio y sin aviso.
    ///
    /// Está aparte y es estática para poder probarla: instanciar `AppDelegate`
    /// en un test arrastra la barra de menús y los atajos globales.
    static func canCancel(alreadyCancelled: Bool, escMonitor: Any?) -> Bool {
        !alreadyCancelled && escMonitor != nil
    }

    /// Cancela la grabación o transcripción en curso sin pegar nada.
    func cancelRecording() {
        guard AppDelegate.canCancel(alreadyCancelled: isCancelled,
                                    escMonitor: escKeyMonitor) else { return }
        isCancelled = true
        if recorder.isRecording {
            recorder.stop()
        }
        transcriber.cancel()
        audioFeedback.stop()
        stopIconAnimation()
        removeEscMonitor()
        resetIdleUI()
    }

    // MARK: - Reescritura del texto transcrito

    /// Aplica limpieza, diccionario, ortografía y snippets en ese orden
    /// (ver RewritePipeline).
    /// Devuelve el texto intacto si ambos están apagados o vacíos.
    /// Términos del diccionario para sesgar el reconocimiento, o nil si está
    /// apagado o no hay ninguno.
    private func recognitionPrompt(_ session: DictationSession) -> String? {
        guard session.recognitionBias, session.dictionary else { return nil }
        return WhisperPrompt.build(from: CustomDictionary.shared.activeEntries)
    }

    // MARK: - Modo agente

    /// El usuario cambió de modo, desde la píldora o desde el menú.
    ///
    /// Aquí se despierta el modelo, no al terminar de dictar. Son 24,9 s en frío
    /// contra ~1,5 s caliente: quien elige «Orden» va a pedir algo en los
    /// próximos segundos, así que el arranque se solapa con lo que tarde en
    /// pulsar el atajo y hablar.
    func setIntent(_ intent: DictationIntent) {
        PillWindowController.shared.setIntent(intent)
        rebuildMenu()
        guard intent == .agent else { return }

        guard config.isLlmValid else {
            PillWindowController.shared.setModelState(.unavailable(LocalLLM.availability.message))
            return
        }
        PillWindowController.shared.setModelState(.waking)
        DispatchQueue.global(qos: .userInitiated).async {
            let listo = LocalLLM.warmUp()
            DispatchQueue.main.async {
                PillWindowController.shared.setModelState(
                    listo ? .ready : .unavailable("No pude despertar el modelo"))
            }
        }
    }

    func toggleIntent() {
        setIntent(PillWindowController.shared.intent.toggled)
    }

    /// Si el modo agente se puede ofrecer siquiera.
    private func refreshAgentAvailability() {
        PillWindowController.shared.setAgentAvailable(
            config.agentModeEnabled && config.isLlmValid)
    }

    /// Convierte la orden dictada en el texto que el usuario quería.
    /// Devuelve nil si no se puede: en modo agente **no se pega la orden**.
    private func composeFromOrder(_ order: String, session: DictationSession) -> String? {
        DispatchQueue.main.async {
            self.setIconState(.transcribing)
            PillWindowController.shared.setProcessingLabel("Creando")
        }
        let reglas = session.snippets ? SnippetStore.shared.rules() : []
        let resultado = AgentComposer.compose(
            order: order,
            style: config.agentStyleProfile,
            snippetRules: reglas,
            ask: { sistema, usuario in
                LocalLLM.askReporting(system: sistema, user: usuario,
                                      maxTokens: AgentComposer.maxTokens)
            })
        switch resultado {
        case .success(let texto):
            return texto
        case .failure(let fallo):
            DispatchQueue.main.async {
                if let aviso = AppNotification.agentFailed(fallo) {
                    Notifier.shared.post(aviso)
                }
            }
            return nil
        }
    }

    private func applyRewrites(_ text: String, session: DictationSession) -> String {
        let entries = session.dictionary ? CustomDictionary.shared.activeEntries : []
        let rules   = session.snippets ? SnippetStore.shared.rules() : []
        // Los términos del usuario y las frases de sus snippets no se corrigen:
        // el corrector no los conoce y los «arreglaría».
        let protegidas = Set(entries.flatMap(\.allForms)
                             + SnippetStore.shared.activeSnippets.flatMap(\.triggers))
        let spellFix: ((String) -> String)? = session.spellFix
            ? { SpellFixer.fix($0, language: session.language, protected: protegidas) }
            : nil
        // La limpieza se protege con el diccionario COMPLETO, no solo con el
        // activo: una entrada desactivada sigue siendo vocabulario del usuario, y
        // borrársela sería el falso positivo que la regla de seguridad prohíbe.
        let nivel = session.cleanupLevel
        let guardas = Cleaner.Guard.from(
            dictionary: CustomDictionary.shared.entries,
            snippetRules: SnippetStore.shared.rules())
        let cleanup: ((String) -> String)? = nivel == .desactivado ? nil : {
            Cleaner.clean($0, level: nivel, rules: CleanupRules.current(),
                          protected: guardas)
        }
        // El acabado solo se monta si hay algo que hacer: con los dos ajustes en
        // su valor por defecto la etapa es inerte y sale del pipeline entera.
        let mayuscula = session.initialCapital
        let punto = session.trailingPeriod
        let finish: ((String) -> String)? = (mayuscula && punto) ? nil : {
            TextFinish.apply($0, initialCapital: mayuscula,
                             trailingPeriod: punto, protected: guardas)
        }
        let result = RewritePipeline.applyReporting(to: text, cleanup: cleanup,
                                                  dictionary: entries,
                                                  snippetRules: rules,
                                                  spellFix: spellFix,
                                                  finish: finish)
        // Solo cuenta lo que corrigió un dictado real: el campo de prueba de la
        // ventana del diccionario no debe inflar el contador.
        CustomDictionary.shared.recordUsage(of: result.dictionaryUsed)
        return result.text
    }

    // MARK: - Monitor de tecla Escape

    private func registerEscMonitor() {
        guard escKeyMonitor == nil else { return }
        escKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }  // 53 = Escape
            DispatchQueue.main.async { self?.cancelRecording() }
        }
    }

    private func removeEscMonitor() {
        if let monitor = escKeyMonitor {
            NSEvent.removeMonitor(monitor)
            escKeyMonitor = nil
        }
    }

    /// App frontmost actual, ignorando WhisperBar mismo (por si el pill robara foco).
    /// Destino del paste: el frontmost si es de otra app, y si el frontmost somos
    /// nosotros —porque el usuario tiene abierta una de nuestras ventanas—, la
    /// última app externa que usó.
    private func currentPasteTarget() -> NSRunningApplication? {
        pasteTracker.target(frontmost: NSWorkspace.shared.frontmostApplication)
            as? NSRunningApplication
    }

    /// Restaura UI a estado idle (icono menubar + pill) y limpia destino del paste.
    /// Vuelta a reposo. `afterDictation` distingue el final de un dictado de un
    /// simple reinicio de UI: la palabra de la píldora solo puede rotar en el
    /// primer caso.
    private func resetIdleUI(afterDictation: Bool = false) {
        if afterDictation {
            PillWindowController.shared.rotateIdleWordAfterDictation()
        }
        resetIdleUIInternal()
    }

    private func resetIdleUIInternal() {
        removeEscMonitor()
        setIconState(.idle)
        PillWindowController.shared.setState(.idle)
        // El modo NO se reinicia aquí: lo eligió el usuario y dura hasta que lo
        // cambie. Lo que sí se suelta es el estado del modelo, que pertenece a
        // la petición y no al modo.
        // El perfil pertenece al dictado, no a la píldora: en reposo no hay
        // ninguno aplicándose y enseñar el último sería mentir.
        PillWindowController.shared.setProfileName(nil)
        pasteTargetApp = nil
    }

    private func stopAndTranscribe() {
        guard recorder.isRecording else { return }
        stopIconAnimation()

        let duration = recorder.stop()

        guard duration >= config.minRecordingDuration else {
            resetIdleUI()
            return
        }

        setIconState(.transcribing)
        PillWindowController.shared.setProcessingLabel("Transcribiendo")
        PillWindowController.shared.setState(.transcribing)
        audioFeedback.start()

        let audioURL = recorder.outputURL
        // Copia local: si se leyera de self, empezar otro dictado a mitad de
        // este cambiaría el perfil bajo los pies del que está corriendo.
        let session = self.session

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            switch self.transcriber.transcribe(url: audioURL,
                                               prompt: self.recognitionPrompt(session),
                                               session: session) {
            case .success(let text) where !text.isEmpty:
                guard !self.isCancelled else {
                    DispatchQueue.main.async { self.audioFeedback.stop() }
                    return
                }
                DispatchQueue.main.async { self.audioFeedback.stop() }

                guard !self.isCancelled else { return }

                // Diccionario, ortografía y snippets. Antes aquí pasaba también un
                // modelo de lenguaje corrigiendo el texto; se quitó porque hacía el
                // mismo trabajo que el corrector del sistema, tardaba segundos y
                // reescribía los términos propios del usuario.
                // El repaso con el modelo del sistema va ANTES del diccionario: un
                // modelo de lenguaje tiende a «corregir» los términos propios hacia
                // el español estándar, y el diccionario los devuelve después a su
                // forma correcta. Si falla o tarda, se sigue con el texto original.
                var textoBase = text
                if session.systemPolish {
                    self.setIconState(.transcribing)
                    PillWindowController.shared.setProcessingLabel("Repasando")
                    if let repasado = SystemPolish.polish(text) { textoBase = repasado }
                }
                // Modo agente: lo dictado es una orden. Los snippets se resuelven
                // antes de que el modelo lea nada, y el diccionario después de
                // que escriba —el modelo reescribe los términos del usuario por
                // su cuenta, está medido en HU-004—.
                var esAgente = false
                if session.intent == .agent {
                    esAgente = true
                    guard let redactado = self.composeFromOrder(text, session: session) else {
                        // No se pega la orden. Queda en el historial para no
                        // perder lo dictado y poder repetirla.
                        self.history.add(TranscriptionEntry(
                            text: "", duration: duration, sourceApp: session.appName,
                            profileID: session.profileID, kind: .agent, order: text))
                        self.resetIdleUI()
                        return
                    }
                    textoBase = redactado
                }
                guard !self.isCancelled else { self.resetIdleUI(); return }
                let correctedText = self.applyRewrites(textoBase, session: session)

                // La app sale de la sesión, capturada al presionar el atajo.
                // Leerla del frontmost aquí atribuía el dictado a donde estuviera
                // el usuario cuando whisper terminaba, que no es donde se pegó.
                let entry = TranscriptionEntry(text: correctedText, duration: duration,
                                               sourceApp: session.appName,
                                               profileID: session.profileID,
                                               kind: esAgente ? .agent : .dictation,
                                               order: esAgente ? text : nil)
                self.history.add(entry)
                self.paste(text: correctedText)

            case .failure(let error):
                DispatchQueue.main.async { self.audioFeedback.stop() }
                guard !self.isCancelled else { return }
                if let content = AppNotification.transcriptionFailed(error) {
                    Notifier.shared.post(content)
                }
                self.resetIdleUI()
            default:
                DispatchQueue.main.async { self.audioFeedback.stop() }
                guard !self.isCancelled else { return }
                self.resetIdleUI()
            }
        }
    }

    // MARK: - Traducción

    private func stopAndTranslate() {
        guard recorder.isRecording else { return }
        stopIconAnimation()

        let duration = recorder.stop()

        guard duration >= config.minRecordingDuration else {
            resetIdleUI()
            return
        }

        setIconState(.translating)
        PillWindowController.shared.setState(.transcribing)
        audioFeedback.start()

        let audioURL = recorder.outputURL
        let session = self.session

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            switch self.translator.translate(audioURL: audioURL, session: session,
                                             transcriber: self.transcriber,
                                             prompt: self.recognitionPrompt(session)) {
            case .success(let text) where !text.isEmpty:
                DispatchQueue.main.async { self.audioFeedback.stop() }
                guard !self.isCancelled else { return }
                let correctedText = self.applyRewrites(text, session: session)
                // La app sale de la sesión, capturada al presionar el atajo.
                // Leerla del frontmost aquí atribuía el dictado a donde estuviera
                // el usuario cuando whisper terminaba, que no es donde se pegó.
                let entry = TranscriptionEntry(text: correctedText, duration: duration,
                                               sourceApp: session.appName,
                                               profileID: session.profileID)
                self.history.add(entry)
                self.paste(text: correctedText)
            case .failure(let error):
                DispatchQueue.main.async { self.audioFeedback.stop() }
                guard !self.isCancelled else { return }
                Notifier.shared.post(AppNotification.translationFailed(error.localizedDescription))
                self.resetIdleUI()
            default:
                DispatchQueue.main.async { self.audioFeedback.stop() }
                guard !self.isCancelled else { return }
                self.resetIdleUI()
            }
        }
    }

    // MARK: - Transcripción flotante

    private func toggleFloatingTranscription() {
        DispatchQueue.main.async { [weak self] in
            FloatingTranscriptionWindowController.shared.toggleWindow()
            self?.rebuildMenu()
        }
    }

    @objc private func toggleFloatingAction() {
        toggleFloatingTranscription()
    }

    // MARK: - Pill flotante

    /// Acción del menú: alterna visibilidad del pill flotante.
    @objc private func togglePillAction() {
        let wasEnabled = config.floatingPillEnabled
        if wasEnabled, recorder.isRecording {
            // Si el usuario apaga el pill mientras graba, terminamos la grabación
            // limpiamente para que no quede audio huérfano.
            stopAndTranscribe()
        }
        config.floatingPillEnabled = !wasEnabled
        if config.floatingPillEnabled {
            PillWindowController.shared.showPill()
        } else {
            PillWindowController.shared.hidePill()
        }
        rebuildMenu()
    }

    /// Click en el pill: dispatcher único entre iniciar y detener grabación.
    private func handlePillTap() {
        if recorder.isRecording {
            stopAndTranscribe()
        } else {
            // Capturamos aquí (antes de que el click haya tenido tiempo de afectar el foco)
            // para asegurar que el paste posterior llegue al editor del usuario.
            pasteTargetApp = currentPasteTarget()
            recordingMode = .transcribe
            startRecording()
        }
    }

    // MARK: - Paste (preserva el clipboard del usuario)

    private func paste(text: String) {
        // Activar la app destino antes de postear ⌘V. Antes este método ignoraba
        // `pasteTargetApp` por completo y posteaba a lo que estuviera al frente:
        // si el usuario tenía abierta una ventana nuestra, el texto se perdía.
        let target = pasteTargetApp ?? currentPasteTarget()
        if let target, !target.isActive {
            // Con opciones vacías, macOS moderno puede ignorar la petición de
            // activación de una app en segundo plano. Pedirla explícitamente es
            // lo que hace que el foco llegue de verdad.
            target.activate(options: [.activateIgnoringOtherApps])
            // 0.12 s no siempre alcanza para que la app destino termine de tomar
            // el foco; si ⌘V llega antes, se pierde.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.postPaste(text: text)
            }
            return
        }
        postPaste(text: text)
    }

    private func postPaste(text: String) {
        let previous = NSPasteboard.general.string(forType: .string)

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)

        let src  = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: true)
        let up   = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: false)
        down?.flags = .maskCommand
        up?.flags   = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        // 0.6 s en vez de 0.3: si la app destino todavía no leyó el portapapeles
        // cuando se restaura el contenido anterior, el usuario ve pegado el texto
        // viejo, o nada.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            if let previous {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(previous, forType: .string)
            }
            // Único punto donde se vuelve a reposo habiendo dictado de verdad.
            self?.resetIdleUI(afterDictation: true)
            self?.rebuildMenu()
        }
    }

    // MARK: - Notificaciones

    /// Registra los tres atajos desde Config. Se vuelve a llamar cuando el usuario
    /// los cambia en Preferencias, sin reiniciar la app.
    private func registerHotkeys() {
        hotkey.tearDown()
        hotkey.unregisterAll()
        for binding in config.activeHotkeyBindings {
            switch binding.action {
            case .transcribe:
                hotkey.register(id: "transcribe", modifiers: binding.modifiers, mode: binding.mode,
                                onKeyDown: { [weak self] in
                                    self?.recordingMode = .transcribe
                                    self?.startRecording()
                                },
                                onKeyUp: { [weak self] in self?.stopAndTranscribe() })
            case .translate:

                hotkey.register(id: "translate", modifiers: binding.modifiers, mode: binding.mode,
                                onKeyDown: { [weak self] in
                                    self?.recordingMode = .translate
                                    self?.startRecording()
                                },
                                onKeyUp: { [weak self] in self?.stopAndTranslate() })
            case .floating:
                // Abrir y cerrar es una sola pulsación: aquí no hay «mantener».
                hotkey.register(id: "floating", modifiers: binding.modifiers, mode: .hold,
                                onKeyDown: { [weak self] in self?.toggleFloatingTranscription() },
                                onKeyUp: {})
            }
        }
        hotkey.setupWhenReady()
    }

    /// Conecta los botones de las notificaciones. Se llama al arrancar.
    private func setupNotifications() {
        Notifier.shared.start()
        Notifier.shared.onConfigure = { [weak self] in
            DispatchQueue.main.async { self?.openSetup() }
        }
        Notifier.shared.onRetryRecording = { [weak self] in
            DispatchQueue.main.async { self?.handlePillTap() }
        }
        Notifier.shared.onUpdate = {
            UpdateChecker.shared.upgradeWhisper()
        }
    }

    /// Nombra el paquete con actualización, en vez de mandar a revisar dos
    /// pestañas.
    private func postUpdateNotification() {
        let checker = UpdateChecker.shared
        if case .available(let version) = checker.whisperState {
            Notifier.shared.post(AppNotification.updateAvailable(package: "el motor de voz",
                                                                version: version))
        }
    }

    /// Notificación informativa sin botones. Para todo lo demás hay un caso en
    /// AppNotification con su acción.
    private func notify(_ msg: String) {
        let content = UNMutableNotificationContent()
        content.title = "Gluffi"
        content.body  = msg
        let request = UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    @objc private func openPreferences() {
        PreferencesWindowController.shared.showWindow()
    }

    @objc private func handleToggleIntent() { toggleIntent() }

    @objc private func openHistory() {
        HistoryWindowController.shared.showWindow()
    }

    @objc private func openDictionary() {
        DictionaryWindowController.shared.showWindow()
    }

    /// Tile «Grabar» del menú: mismo flujo que el clic en la píldora.
    @objc private func recordTileTapped() {
        handlePillTap()
    }

    /// Ventana de Configuración: la abre la fila de estado del menú, y más
    /// adelante también las notificaciones y el sidebar de Preferencias.
    @objc private func openSetup() {
        SetupWindowController.shared.showWindow()
    }

    @objc private func openSnippets() {
        SnippetsWindowController.shared.showWindow()
    }

    /// Pega un snippet sin dictar. Insertar no exige autenticación aunque sea
    /// sensible: la puerta protege *ver* el valor, no usarlo.
    @objc private func insertSnippet(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let id = UUID(uuidString: idString),
              let snippet = SnippetStore.shared.snippets.first(where: { $0.id == id }) else { return }
        do {
            let body = try SnippetStore.shared.body(of: snippet)
            paste(text: body)
        } catch {
            Notifier.shared.post(AppNotification.snippetUnreadable(name: snippet.name))
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
