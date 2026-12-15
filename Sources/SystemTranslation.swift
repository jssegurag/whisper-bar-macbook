import Foundation
import NaturalLanguage
#if canImport(FoundationModels) && canImport(Translation)
import Translation
#endif

/// Traducción con el traductor **que ya trae macOS** (framework `Translation`).
///
/// Existe porque el modelo de voz de fábrica, `large-v3-turbo`, no traduce, y la
/// alternativa de whisper —`small -tr`— traduce mal. Medido el 15-12-2026 sobre
/// cinco dictados reales:
///
/// | | `small -tr` | turbo + Apple |
/// |---|---|---|
/// | «Abre la rama…» | «**opens** the branch and **runs**», «**a email**» | «Open the branch and run the tests», «an email» |
/// | «…equipo de Oriuno…» | «the **Oriano** team» | «Oriuno's team» |
/// | «…tablero de Trycore…» | «the **trigger** board» | conserva el término |
/// | Tiempo de traducir | (va dentro de whisper) | 0,02–0,06 s; ~0,9 s la primera vez |
///
/// Traduce **texto**, no audio: primero se transcribe con el modelo de dictar
/// —el mejor que tenga el usuario— y el diccionario pone sus términos en forma
/// canónica *antes* de traducir, así el traductor los recibe bien escritos.
///
/// **Necesita macOS 26.** El framework existe desde macOS 15, pero hasta 26 una
/// sesión solo se obtiene dentro de una vista SwiftUI, y el atajo traduce sin
/// ventana. En macOS anterior, o si faltan los paquetes de idioma, quien llama
/// cae a `small -tr`: la app da soporte desde macOS 13.
///
/// Los paquetes de idioma **los descarga macOS, no la app**, con su propio
/// diálogo y con consentimiento del usuario. Se comparten con Safari y con la
/// app Traducir. Ver `TranslationTab`.
///
/// **Nunca desde el hilo principal.** `isReady` y `translate` esperan a una tarea
/// asíncrona, y el framework necesita el hilo principal para responder:
/// bloquearlo esperando es un interbloqueo que solo se rompe por el tiempo de
/// espera, y devuelve «no está listo» con los idiomas instalados. Medido: 3 s
/// colgado y `false`, contra 0,007 s y `true` desde otro hilo. Por eso lo
/// comprueba un `dispatchPrecondition`, en vez de fallar en silencio.
///
/// **CI no compila la implementación**, igual que `SystemPolish`: el SDK del
/// runner es anterior a macOS 26, y el `#if` la excluye entera. Se usa
/// `canImport(FoundationModels)` como señal de «SDK de macOS 26», porque
/// `TranslationSession(installedSource:target:)` solo existe desde ahí y Swift no
/// tiene forma de preguntar por la versión del SDK.
enum SystemTranslation {

    /// El idioma al que se traduce. Solo inglés, porque el camino de respaldo
    /// (`whisper -tr`) no sabe ir a otro: ofrecer otros destinos solo en macOS 26
    /// haría que la misma preferencia funcionara o no según el Mac.
    static let target = "en"

    /// Cuánto se espera antes de rendirse y caer al respaldo. La primera
    /// traducción tras arrancar tarda ~0,9 s en cargar el modelo; las siguientes,
    /// centésimas.
    static let timeout: TimeInterval = 8

    /// Si este Mac y esta compilación pueden traducir sin ventana. No dice nada
    /// de los paquetes de idioma: eso es `isReady`.
    static var isSupported: Bool {
        #if canImport(FoundationModels) && canImport(Translation)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    /// El código de idioma de origen para el traductor.
    ///
    /// La app guarda el de whisper (`es`, `en`, `auto`…). Con `auto` no hay un
    /// idioma configurado, así que se deduce del propio texto; si no hay texto,
    /// del idioma del sistema. Devuelve nil si no se puede saber.
    static func sourceLanguage(configured: String, text: String? = nil) -> String? {
        let limpio = configured.trimmingCharacters(in: .whitespaces).lowercased()
        if !limpio.isEmpty, limpio != "auto" { return limpio }
        if let text, !text.isEmpty {
            let reconocedor = NLLanguageRecognizer()
            reconocedor.processString(text)
            if let idioma = reconocedor.dominantLanguage, idioma != .undetermined {
                return idioma.rawValue
            }
        }
        return Locale.current.language.languageCode?.identifier
    }

    /// Si los paquetes de `source` → inglés están instalados. Bloquea hasta saberlo.
    static func isReady(source: String) -> Bool {
        #if canImport(FoundationModels) && canImport(Translation)
        if #available(macOS 26.0, *) {
            dispatchPrecondition(condition: .notOnQueue(.main))
            let resultado = Box(false)
            let listo = DispatchSemaphore(value: 0)
            Task {
                let estado = await LanguageAvailability().status(
                    from: Locale.Language(identifier: source),
                    to: Locale.Language(identifier: target))
                resultado.value = (estado == .installed)
                listo.signal()
            }
            guard listo.wait(timeout: .now() + 3) == .success else { return false }
            return resultado.value
        }
        #endif
        return false
    }

    /// Traduce el texto al inglés. Devuelve `nil` ante cualquier problema
    /// —macOS anterior, faltan los idiomas, tiempo agotado— y quien llama cae al
    /// respaldo.
    ///
    /// Si el texto ya está en inglés lo devuelve tal cual: traducir de inglés a
    /// inglés no es un error, pero tampoco hace falta el traductor.
    static func translate(_ text: String, source: String) -> String? {
        let texto = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !texto.isEmpty else { return nil }
        if source == target { return texto }

        #if canImport(FoundationModels) && canImport(Translation)
        if #available(macOS 26.0, *) {
            dispatchPrecondition(condition: .notOnQueue(.main))
            let resultado = Box<String?>(nil)
            let listo = DispatchSemaphore(value: 0)
            Task {
                do {
                    let sesion = TranslationSession(
                        installedSource: Locale.Language(identifier: source),
                        target: Locale.Language(identifier: target))
                    let respuesta = try await sesion.translate(texto)
                    let traducido = respuesta.targetText
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    resultado.value = traducido.isEmpty ? nil : traducido
                } catch {
                    resultado.value = nil
                }
                listo.signal()
            }
            guard listo.wait(timeout: .now() + timeout) == .success else { return nil }
            return resultado.value
        }
        #endif
        return nil
    }
}

/// Caja para sacar el resultado de la tarea asíncrona.
private final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}
