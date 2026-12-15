import Foundation

/// Traduce lo que dictas al inglés, con whisper.
///
/// **Solo al inglés, y no es una limitación de Gluffi:** whisper trae `-tr`, que
/// traduce hacia inglés y nada más. No existe la dirección contraria.
///
/// Hubo una segunda vía que pasaba la transcripción por un modelo de lenguaje
/// para llegar a otros idiomas. Se quitó: obligaba a descargar un gigabyte para
/// una traducción de calidad incierta, cuando quien necesita traducir a otro
/// idioma tiene herramientas mejores a un atajo de distancia.
///
/// Dos caminos, en este orden:
///
/// 1. **macOS 26:** transcribe con el modelo de dictar, el diccionario pone los
///    términos del usuario en su forma, y `SystemTranslation` traduce el texto.
///    Es el que traduce bien; ver las mediciones allí.
/// 2. **Respaldo** —macOS anterior, faltan los idiomas, o el traductor falló—:
///    `whisper -tr` con `VoiceModel.translation`. **Nunca con el modelo de
///    dictar:** el de fábrica, `large-v3-turbo`, no sabe traducir y con `-tr`
///    devuelve el idioma original sin avisar.
///
/// Si ninguno de los dos se puede usar, falla con un error que dice qué hacer.
/// Nunca se pega el texto sin traducir: quien pulsó el atajo de traducir espera
/// inglés, y pegar español en un correo en inglés es el fallo visible.
class TranslationProcessor {

    private let timeout: TimeInterval = 60

    enum TranslationError: LocalizedError {
        case invalidConfig
        case modelMissing
        case timeout
        case emptyOutput

        var errorDescription: String? {
            switch self {
            case .invalidConfig: return "Falta el motor de voz (whisper-cli)."
            case .modelMissing:
                if SystemTranslation.isSupported {
                    return "Faltan los idiomas de traducción de macOS. Desactiva y vuelve a "
                         + "activar la traducción en Configuración → Idiomas para descargarlos."
                }
                return "Falta el modelo de traducción (\(VoiceModel.translation.title)). "
                     + "Desactiva y vuelve a activar la traducción en Configuración → Idiomas "
                     + "para descargarlo."
            case .timeout:       return "La traducción tardó demasiado (>60s)."
            case .emptyOutput:   return "No se entendió nada del audio."
            }
        }
    }

    /// Traduce el audio al inglés.
    ///
    /// `transcriber` es el de quien llama para que cancelar con Esc corte también
    /// la transcripción del camino de macOS 26. `prompt` sesga el reconocimiento
    /// con el diccionario, igual que al dictar.
    func translate(audioURL: URL,
                   session: DictationSession = .global(),
                   transcriber: Transcriber = Transcriber(),
                   prompt: String? = nil) -> Result<String, Error> {
        if SystemTranslation.isSupported,
           let fuente = SystemTranslation.sourceLanguage(configured: session.language),
           fuente == SystemTranslation.target || SystemTranslation.isReady(source: fuente) {
            switch transcriber.transcribe(url: audioURL, prompt: prompt, session: session) {
            case .success(let texto):
                let entradas = session.dictionary ? CustomDictionary.shared.activeEntries : []
                let canonico = DictionaryProcessor.apply(to: texto, entries: entradas)
                let origen = SystemTranslation.sourceLanguage(configured: session.language,
                                                              text: canonico) ?? fuente
                if let traducido = SystemTranslation.translate(canonico, source: origen) {
                    return .success(traducido)
                }
                // El traductor falló con los idiomas instalados: se intenta el
                // respaldo antes que rendirse.
            case .failure(let error):
                // Cancelado o whisper falló: el respaldo usaría el mismo audio y
                // el mismo motor, así que fallaría igual o desharía la cancelación.
                return .failure(error)
            }
        }
        return transcribeWithTranslation(url: audioURL, session: session)
    }

    /// La ruta del modelo de traducción, o nil si no está descargado.
    ///
    /// No cae al modelo de dictar si falta: el de fábrica no traduce, y pegar
    /// español en silencio es peor que un aviso que dice qué hacer.
    static func modelPath(in directory: URL = ModelDownloader.destinationDirectory,
                          fileManager: FileManager = .default) -> String? {
        let ruta = VoiceModel.translation.path(in: directory)
        return fileManager.fileExists(atPath: ruta) ? ruta : nil
    }

    /// Invoca whisper-cli con -tr para traducción directa a inglés.
    private func transcribeWithTranslation(url: URL,
                                           session: DictationSession) -> Result<String, Error> {
        guard FileManager.default.isExecutableFile(atPath: session.whisperCliPath) else {
            return .failure(TranslationError.invalidConfig)
        }
        guard let modelo = Self.modelPath() else {
            return .failure(TranslationError.modelMissing)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: session.whisperCliPath)
        proc.arguments = [
            "-m", modelo,
            "-l", session.language,
            "--no-timestamps",
            "-tr",
            "-f", url.path,
        ]

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError  = Pipe()

        do { try proc.run() } catch { return .failure(error) }

        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { proc.waitUntilExit(); sem.signal() }

        if sem.wait(timeout: .now() + timeout) == .timedOut {
            proc.terminate()
            return .failure(TranslationError.timeout)
        }

        let raw = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(),
                         encoding: .utf8) ?? ""
        let text = raw
            .components(separatedBy: .newlines)
            .map    { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("[") }
            .joined(separator: " ")

        return text.isEmpty ? .failure(TranslationError.emptyOutput) : .success(text)
    }

}
