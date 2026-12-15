import Foundation

/// Los modelos de voz que la app sabe descargar y reconocer.
///
/// Existe porque el descargador estaba cableado a `large-v3`: era el único que se
/// podía traer desde la app, y el README mandaba a `brew` o a `curl` para
/// cualquier otro. Mientras solo hubiera un modelo global eso se sostenía. Deja
/// de sostenerse en cuanto el modelo se puede elegir por aplicación: quien dicta
/// comandos en la terminal quiere `small`, y sin esto no tendría de dónde
/// sacarlo.
///
/// **Por qué el modelo es la palanca de rendimiento que importa.** `whisper-cli`
/// se lanza como un proceso nuevo en cada dictado y recarga el modelo de disco
/// siempre; no hay nada caliente que reaprovechar. En un dictado corto esa carga
/// domina el tiempo total, así que bajar de 2,9 GB a 500 MB se nota más que
/// cualquier otro ajuste del pipeline. Y como no hay caché que invalidar,
/// alternar modelos entre perfiles no tiene penalización estructural.
///
/// Los tamaños son los reales que sirve Hugging Face, consultados con una
/// petición `HEAD`, no estimaciones redondeadas: se usan para la barra de
/// progreso cuando el servidor no informa el total.
struct VoiceModel: Identifiable, Equatable {

    let id: String
    let title: String
    let bytes: Int64
    /// Qué gana y qué pierde quien lo elige. Sin esto la elección es a ciegas.
    let note: String

    /// El nombre con el que whisper.cpp lo publica y con el que `Config` lo
    /// autodetecta. Los dos extremos tienen que coincidir o el modelo se descarga
    /// y luego no se encuentra.
    var filename: String { "ggml-\(id).bin" }

    var url: URL {
        URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(filename)")!
    }

    func path(in directory: URL) -> String {
        directory.appendingPathComponent(filename).path
    }

    // MARK: - Catálogo

    /// De más liviano a más pesado, que es el eje por el que se elige.
    static let catalogue: [VoiceModel] = [
        VoiceModel(id: "tiny", title: "Tiny", bytes: 77_691_713,
                   note: "Casi instantáneo y bastante impreciso. Sirve para probar que todo funciona."),
        VoiceModel(id: "base", title: "Base", bytes: 147_951_465,
                   note: "Muy rápido. Suficiente para comandos cortos y notas para ti."),
        VoiceModel(id: "small", title: "Small", bytes: 487_601_967,
                   note: "Transcribe español muy dignamente ocupando seis veces menos que large-v3. La mejor relación para dictado corto."),
        VoiceModel(id: "large-v3-turbo-q5_0", title: "Large v3 Turbo", bytes: 574_041_195,
                   note: "Casi la precisión de large-v3 en una fracción del tiempo y del espacio. No traduce. Es el de fábrica."),
        VoiceModel(id: "medium", title: "Medium", bytes: 1_533_763_059,
                   note: "Se acerca a large-v3 por la mitad de espacio y bastante menos espera."),
        VoiceModel(id: "large-v3", title: "Large v3", bytes: 3_095_033_483,
                   note: "La mayor precisión, y la mayor espera por dictado."),
    ]

    /// El que la app instala si nadie elige: el mismo que documenta el README.
    ///
    /// Es `large-v3-turbo` y no `large-v3`: comparte su codificador, pero el
    /// decodificador tiene 4 capas en vez de 32, y en un dictado se decodifica
    /// token a token.
    ///
    /// Y es la versión **cuantizada a 5 bits** (`q5_0`), no la completa, porque
    /// `whisper-cli` recarga el modelo de disco en cada dictado y esa carga era
    /// casi la mitad de la espera. Medido en un M5 sobre 7,5 s de voz real y
    /// cinco frases más, con el mismo texto palabra por palabra en todas:
    ///
    /// | | completo (f16) | `q5_0` |
    /// |---|---|---|
    /// | Tiempo por dictado | 1,1–1,4 s | 0,84 s |
    /// | RAM pico mientras transcribe | 1,9 GB | 0,83 GB |
    /// | Disco | 1,5 GB | 547 MB |
    ///
    /// La RAM es la razón de fondo: se ocupa en cada dictado, y en un MacBook
    /// Air de 8 GB 1,9 GB de golpe se nota. El completo no está en el catálogo
    /// porque `q5_0` lo domina en todo lo medido.
    ///
    /// Se busca por nombre y no con `last` porque no es el último del catálogo.
    static let `default` = named("large-v3-turbo-q5_0")!

    /// Con el que se traduce, que no es el de dictar.
    ///
    /// `large-v3-turbo` se entrenó sin datos de traducción: con `-tr` devuelve el
    /// texto en el idioma original, sin error y sin aviso. Si la traducción usara
    /// el modelo de fábrica, el atajo pegaría español donde el usuario esperaba
    /// inglés. Por eso tiene modelo propio, y la app lo descarga al activarla.
    ///
    /// Es `small` y no uno más grande por decisión de producto: la traducción se
    /// usa poco, y `small` ocupa 488 MB. Traduce correcto pero no fino —en la
    /// medición conjugó «Abre la rama» como «opens the branch»—. Si la función
    /// gana uso, `medium` es el siguiente paso, y cambiarlo es esta línea.
    static let translation = named("small")!

    static func named(_ id: String) -> VoiceModel? {
        catalogue.first { $0.id == id }
    }

    /// Qué modelo del catálogo es una ruta. La carpeta da igual — el usuario
    /// puede haberlo dejado donde quiera; lo que identifica al modelo es el
    /// nombre del archivo.
    static func matching(path: String) -> VoiceModel? {
        guard !path.isEmpty else { return nil }
        let nombre = (path as NSString).lastPathComponent
        return catalogue.first { $0.filename == nombre }
    }

    /// Los que están descargados en una carpeta, de más liviano a más pesado.
    ///
    /// Solo mira el nombre: validar el contenido exigiría leer gigabytes, y el
    /// caso que importa —el archivo no está— ya queda cubierto.
    static func installed(in directory: URL,
                          fileManager: FileManager = .default) -> [VoiceModel] {
        catalogue.filter { fileManager.fileExists(atPath: $0.path(in: directory)) }
    }
}
