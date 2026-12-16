import SwiftUI
#if canImport(FoundationModels) && canImport(Translation)
import Translation
#endif

/// Sección «Idiomas».
///
/// Solo traduce al inglés, y no es una decisión de producto: whisper trae `-tr`,
/// que traduce **hacia** inglés y nada más. La dirección contraria no existe.
///
/// Antes había un selector de idioma destino que, para cualquier cosa que no
/// fuera inglés, exigía descargar un modelo de lenguaje de un gigabyte y pasaba
/// la transcripción por él. Se quitó: mucho costo para una traducción de calidad
/// incierta, cuando quien la necesita tiene mejores herramientas a un atajo.
///
/// **Activarla trae lo que hace falta para traducir**, y el interruptor no queda
/// encendido hasta tenerlo: encendido sin eso sería un atajo que solo sabe decir
/// «falta». Qué se trae depende del Mac (ver `TranslationProcessor`):
///
/// - **macOS 26:** los idiomas del traductor de macOS. Los descarga el sistema,
///   con su propio diálogo («Download Languages to Translate»): origen *y*
///   destino, dos filas. La app no baja nada.
/// - **Anterior:** `VoiceModel.translation` (`small`), con el descargador de la
///   app, porque el modelo de fábrica no traduce.
struct TranslationTab: View {

    @State private var enabled: Bool
    @State private var modifiers: String
    @State private var installed: Bool
    @StateObject private var downloader = ModelDownloader()

    /// macOS 26: se le están pidiendo los idiomas al sistema. Mientras es true,
    /// `PideIdiomas` muestra el diálogo de macOS.
    @State private var pidiendoIdiomas = false
    /// macOS 26: los idiomas están instalados. nil = aún no se sabe.
    @State private var idiomasListos: Bool?

    private let modelo = VoiceModel.translation
    private let sistema = SystemTranslation.isSupported

    /// El idioma desde el que se traduce, para pedirle a macOS el paquete justo.
    private var origen: String {
        SystemTranslation.sourceLanguage(configured: Config.shared.language) ?? "es"
    }

    init() {
        _enabled = State(initialValue: Config.shared.translationEnabled)
        _modifiers = State(initialValue: HotkeyBinding.glyphs(
            for: Config.shared.hotkeyModifiers(for: .translate)))
        _installed = State(initialValue: TranslationProcessor.modelPath() != nil)
    }

    /// Encendido también mientras descarga: el usuario lo acaba de pedir, y
    /// apagarlo en su cara haría pensar que el clic no entró.
    private var toggle: Binding<Bool> {
        Binding(
            get: { enabled || downloader.state.isBusy || pidiendoIdiomas },
            set: { pedido in
                if !pedido {
                    if downloader.state.isBusy { downloader.cancel() }
                    pidiendoIdiomas = false
                    apply(false)
                } else if sistema {
                    activarConSistema()
                } else if TranslationProcessor.modelPath() != nil {
                    installed = true
                    apply(true)
                } else {
                    // Solo se trae el modelo: el de dictar no cambia.
                    downloader.start(modelo, adoptAsDefault: false)
                }
            })
    }

    /// macOS 26: si los idiomas ya están, se activa; si no, se le piden a macOS.
    /// La consulta va fuera del hilo principal porque espera una tarea asíncrona.
    private func activarConSistema() {
        let fuente = origen
        DispatchQueue.global(qos: .userInitiated).async {
            let listos = fuente == SystemTranslation.target
                || SystemTranslation.isReady(source: fuente)
            DispatchQueue.main.async {
                idiomasListos = listos
                if listos { apply(true) } else { pidiendoIdiomas = true }
            }
        }
    }

    /// Volvió el diálogo de macOS. Se comprueba de nuevo en vez de fiarse de que
    /// terminó bien: el usuario puede pulsar «Done» sin descargar nada.
    private func idiomasPedidos() {
        let fuente = origen
        DispatchQueue.global(qos: .userInitiated).async {
            let listos = SystemTranslation.isReady(source: fuente)
            DispatchQueue.main.async {
                pidiendoIdiomas = false
                idiomasListos = listos
                if listos { apply(true) }
            }
        }
    }

    private func apply(_ valor: Bool) {
        enabled = valor
        Config.shared.translationEnabled = valor
        // El atajo de traducir solo se registra con la traducción activada.
        NotificationCenter.default.post(name: .gluffiHotkeysChanged, object: nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Toggle("Traducir al inglés al dictar", isOn: toggle)
                    .font(.system(size: 13))
                Text(sistema
                     ? "Hablas en tu idioma y se pega en inglés. Traduce el traductor de macOS, el mismo de Safari: al activarla, macOS te pide descargar los dos idiomas."
                     : "Hablas en tu idioma y se pega en inglés. Usa su propio modelo de voz, \(modelo.title) (\(ModelDownloader.humanSize(modelo.bytes))), porque el de dictar no traduce. Se descarga al activarla.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420, alignment: .leading)
                modelStatus
            }

            HStack(spacing: 8) {
                Text("Atajo").font(.system(size: 13))
                Text(modifiers)
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.09)))
                Text("se cambia en Atajos")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .opacity(enabled ? 1 : 0.4)

            // Se dice para que nadie lo busque: la limitación es del motor.
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Text("Solo al inglés. El motor de voz traduce hacia el inglés y no admite la dirección contraria.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 420, alignment: .leading)

            Spacer(minLength: 0)
        }
        .padding(20)
        .modifier(PideIdiomas(activo: pidiendoIdiomas, origen: origen,
                              alTerminar: idiomasPedidos))
        .onAppear {
            // Quien ya la tenía activada: ¿siguen los idiomas? Pueden haberse
            // borrado desde Ajustes del Sistema.
            guard sistema, enabled else { return }
            let fuente = origen
            DispatchQueue.global(qos: .utility).async {
                let listos = fuente == SystemTranslation.target
                    || SystemTranslation.isReady(source: fuente)
                DispatchQueue.main.async { idiomasListos = listos }
            }
        }
        .onChange(of: downloader.state) { state in
            if case .finished = state {
                installed = true
                apply(true)
            }
        }
    }

    /// La descarga en curso, su fallo, o el modelo que falta en una traducción
    /// que ya estaba activada —quien la tenía encendida antes de que existiera
    /// este modelo propio, o lo borró a mano—.
    @ViewBuilder
    private var modelStatus: some View {
        if sistema {
            systemStatus
        } else {
            smallStatus
        }
    }

    /// macOS 26: el diálogo está abierto, el usuario lo cerró sin descargar, o
    /// los idiomas desaparecieron con la traducción activada.
    @ViewBuilder
    private var systemStatus: some View {
        if pidiendoIdiomas {
            Text("macOS te está pidiendo descargar los idiomas. Pulsa «Download» en los dos.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        } else if idiomasListos == false {
            VStack(alignment: .leading, spacing: 4) {
                Text(enabled
                     ? "Faltan los idiomas de traducción de macOS: mientras falten, se traduce con \(modelo.title) si está descargado, o el atajo avisa."
                     : "macOS no descargó los idiomas, y sin ellos no se puede traducir.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Descargar idiomas") { pidiendoIdiomas = true }
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private var smallStatus: some View {
        switch downloader.state {
        case .downloading(let received, let total):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(received), total: Double(max(total, 1)))
                    .frame(width: 260)
                HStack(spacing: 8) {
                    Text("Descargando \(modelo.title): \(ModelDownloader.humanSize(received)) de \(ModelDownloader.humanSize(total))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.tertiary)
                    Button("Cancelar") { downloader.cancel() }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                }
            }
            .padding(.top, 4)
        case .failed(let detail):
            VStack(alignment: .leading, spacing: 4) {
                Text("No se pudo descargar el modelo de traducción: \(detail)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Reintentar") { downloader.start(modelo, adoptAsDefault: false) }
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.top, 4)
        default:
            if enabled && !installed {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Falta el modelo de traducción: el atajo avisará en vez de traducir.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warn)
                    Button("Descargar (\(ModelDownloader.humanSize(modelo.bytes)))") {
                        downloader.start(modelo, adoptAsDefault: false)
                    }
                }
                .padding(.top, 4)
            }
        }
    }
}

/// Muestra el diálogo de macOS para descargar los idiomas de traducción.
///
/// Solo una vista puede pedirlos: `prepareTranslation()` necesita una sesión de
/// `.translationTask`, y es esa llamada la que hace aparecer el diálogo del
/// sistema. Fuera de macOS 26, o en una compilación sin el SDK, no hace nada.
private struct PideIdiomas: ViewModifier {
    let activo: Bool
    let origen: String
    let alTerminar: () -> Void

    func body(content: Content) -> some View {
        #if canImport(FoundationModels) && canImport(Translation)
        if #available(macOS 26.0, *) {
            content.translationTask(activo
                ? TranslationSession.Configuration(
                    source: Locale.Language(identifier: origen),
                    target: Locale.Language(identifier: SystemTranslation.target))
                : nil) { sesion in
                // Lanza si el usuario cierra sin descargar; se decide después,
                // mirando si los idiomas quedaron instalados.
                try? await sesion.prepareTranslation()
                await MainActor.run { alTerminar() }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
