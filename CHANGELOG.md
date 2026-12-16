# Registro de cambios

Formato basado en [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/).
Las versiones siguen [SemVer](https://semver.org/lang/es/).

> **Sobre el relleno hacia atrás.** Este archivo nace con la versión 0.5.0, y las
> entradas anteriores se reconstruyeron a partir de los pull requests ya
> mezclados. No había etiquetas ni versiones publicadas hasta aquí, así que los
> números de las versiones previas se asignaron ahora, agrupando por lo que cada
> tanda le cambió al usuario. Empezar el archivo en la versión actual habría
> dejado un documento que oculta cincuenta cambios anteriores.
>
> Solo llevan fecha las versiones cuyo cierre queda fijado por un merge concreto.
> Las anteriores agrupan trabajo de varias semanas sin un corte identificable, y
> ponerles una fecha sería inventar una precisión que no existe.

## [Sin publicar]

### Cambiado

- **El modelo de voz de fábrica es `large-v3-turbo-q5_0`**, en vez de `large-v3`.
  Medido en un M5: 0,84 s por dictado frente a ~3 s, 0,83 GB de RAM mientras
  transcribe frente a más del doble, y 547 MB en disco frente a 2,9 GB, con el
  mismo texto palabra por palabra. Quien ya tenía un modelo configurado lo
  conserva.
- **La traducción al inglés usa el traductor de macOS** en macOS 26: transcribe
  con tu modelo, tu diccionario corrige los términos y macOS traduce. Al activarla,
  macOS pide descargar los idiomas. En macOS anteriores la app descarga `small`
  (488 MB) y traduce con whisper, porque el modelo de fábrica no sabe traducir.
- **El atajo de traducir solo funciona con la traducción activada.** Antes el
  interruptor de Idiomas solo encendía un punto verde y ⌘⌥⇧ traducía siempre;
  quien lo usaba con el interruptor apagado tiene que activarlo una vez.
- **Deducir tu estilo pide dos textos, no cinco.** Al usarlo de verdad, cinco
  correos propios resultaron difíciles de reunir —hay que buscarlos, y buena
  parte de lo que uno escribe al día son respuestas de dos líneas—, y con dos el
  perfil ya sale bien (#66).

### Corregido

- **Cancelar una transcripción no funcionaba si tenías el sonido apagado.**
  Con «Sonido durante la transcripción» desactivado en Preferencias → Audio, ni
  Escape ni el botón `✕` de la píldora cancelaban una vez que whisper había
  empezado a trabajar: no pasaba nada, sin aviso, y el texto se pegaba igual al
  terminar. Cancelar mientras grabas sí funcionaba; era la fase de «pensando» la
  que no. La condición que decidía si había algo que cancelar miraba el grabador
  y el sonido, y en esa fase el grabador ya está detenido y el sonido no suena.
  Ahora mira si la operación está en curso, que es lo que importa, y cancelar no
  depende de un ajuste cosmético.

## [0.6.0] — 2026-09-14

### Añadido

- **Modo agente.** Un interruptor en la píldora cambia entre transcribir lo que
  dices y **redactar lo que pides**. Dictas «redacta un correo para Juan diciendo
  que este es mi correo y que lo envíe antes de las 8» y sale el correo escrito,
  con tu dirección ya puesta —los snippets se resuelven antes de que el modelo
  lea la orden—. El atajo es el mismo: el modo se elige antes de hablar (#63).
- La píldora entera se vuelve cian en modo orden, y Gluffi dice en qué va:
  «Dame un segundo» mientras despierta el modelo, «Creando» mientras escribe. El
  modo se ve siempre, porque pega algo que tú no dijiste (#63).
- El historial distingue lo que redactó el agente de lo que transcribiste, y
  guarda también la orden (#63).

### Cambiado

- La lógica de los atajos de teclado sale a un tipo propio y queda cubierta por
  pruebas. Sin cambio visible: los atajos siguen funcionando igual, pero ahora
  hay diecinueve comprobaciones sobre lo único de la app que no se podía
  verificar sin pulsar teclas a mano (#62).

## [0.5.1] — 2026-09-09

### Corregido

- **Whisper dejaba pegar lo que inventa sobre el silencio.** Los dictados
  terminaban en «¡Gracias por ver el video!» o en la firma de Amara.org: son
  frases que el modelo aprendió de subtítulos de YouTube y produce cuando el
  audio calla, y aparecían en 9 de cada 100 dictados. El filtro existía, pero
  solo se aplicaba en la ventana flotante. **No era el modelo:** su checksum
  coincide con el oficial y la app no envía nada a ninguna parte (#58).
- La ventana flotante borraba frases legítimas que empezaran por «gracias» o
  «hasta la próxima» —«Gracias por el reporte, lo reviso mañana» desaparecía—, y
  a la vez no reconocía «¡Gracias por ver el video!» con signos (#58).
- **La píldora anunciaba el atajo de fábrica** aunque lo hubieras cambiado en
  Preferencias. Estaba escrito a mano como «⌘⌥», así que mentía justo a quien lo
  reasigna por chocar con otra aplicación. Ahora lee el configurado y se
  actualiza sin reiniciar; de paso, con el orden de modificadores de macOS, el
  mismo que muestra la pestaña de Atajos (#59).
- **Al asignar un atajo de dos teclas salía «hace falta combinar al menos dos
  teclas»**, con el atajo ya guardado correctamente. La captura validaba en cada
  evento y `flagsChanged` llega también al soltar, así que la bajada de la
  primera tecla encendía un aviso que ya no aplicaba. Ahora la combinación se
  decide al soltar, y mientras compones el botón enseña lo que llevas
  pulsado (#60).

## [0.5.0] — 2026-08-29

### Añadido

- **Perfiles por aplicación.** Gluffi cambia cómo dicta según dónde estés
  escribiendo. Dictar en Terminal ya no mete mayúscula inicial ni punto final;
  dictar en Mail sí. Se configuran en Preferencias → Perfiles, eligiendo las
  aplicaciones de una lista con nombre e icono, y se arrastran para decidir cuál
  gana. La píldora enseña qué perfil se está aplicando mientras grabas (#51).
- Tres perfiles de fábrica —«Terminal e IDE», «Mensajería» y «Correo y
  documentos»— con una lista amplia de aplicaciones ya clasificada. Las que no
  tengas instaladas se ven en gris y se quedan: el día que instales Slack, el
  perfil ya lo estaba esperando. Si los borras, no vuelven (#51).
- **Mayúscula inicial y punto final** como ajustes propios, en Preferencias →
  Texto. Los dos vienen como estaban, así que actualizar no cambia nada (#51).
- **Descarga de modelos de voz distintos a `large-v3`** —`tiny`, `base`, `small`
  y `medium`— desde la propia app. Un modelo más liviano transcribe mucho antes:
  medido en un M5, `small` tarda 0,6 s donde `large-v3` tarda 3,3 s para el mismo
  dictado de 1,6 s, a cambio de algo de precisión (#51).
- El historial guarda y muestra qué perfil se aplicó a cada dictado (#51).

### Corregido

- El historial atribuía cada dictado a la aplicación que estuviera al frente **al
  terminar** la transcripción. Cambiar de ventana mientras whisper corría lo
  registraba en una aplicación donde nunca se pegó nada. Ahora se anota la del
  momento en que empezaste a dictar (#51).

## [0.4.0] — 2026-08-29

### Añadido

- Modelo de lenguaje local opcional, configurable desde Preferencias →
  Inteligencia. Se apaga solo cuando no se usa (#49).
- Limpieza automática del dictado en tres niveles: quita muletillas, palabras
  repetidas y frases empezadas dos veces, con reglas y sin modelo, así que no
  añade espera (#50).
- Repaso opcional con el modelo que ya trae macOS 26, sin descargar nada (#48).

## [0.3.0]

### Añadido

- Diccionario personalizado: tus términos propios se escriben siempre bien,
  aunque whisper los oiga mal. Se le pasan además a whisper antes de transcribir,
  para que los oiga bien desde el principio (#40).
- Snippets por voz, con cifrado y Touch ID para los datos sensibles.
- Ortografía automática con el corrector del sistema, sin instalar ningún modelo
  (#40).
- Atajos editables, con modo «mantener pulsado» o «pulsar una vez».
- Aviso del permiso de Accesibilidad antes de que el usuario descubra el problema
  dictando (#36).

### Cambiado

- Rediseño completo: barra de menú, píldora flotante, Preferencias y
  Configuración.
- La app pasa a llamarse **Gluffi**.

### Eliminado

- Corrección con modelo de lenguaje descargado: el corrector del sistema hace lo
  mismo gratis (#41).
- Comandos por voz: para eso está Siri, y decidir si «abre Safari» era una orden
  se comía dictados (#43).
- Traducción a idiomas distintos del inglés: whisper solo traduce hacia inglés
  (#42).

## [0.2.0]

### Añadido

- Panel de preferencias nativo.
- Historial de transcripciones con búsqueda.
- Transcripción en vivo en ventana flotante.
- Píldora flotante para grabar sin atajo.
- Feedback sonoro con seis presets y archivo propio.
- Traducción por voz al inglés.

## [0.1.0]

### Añadido

- Dictado por voz offline con whisper.cpp: mantén ⌘⌥, suelta, y el texto se pega
  donde está el cursor.
- Auto-detección de `whisper-cli` y del modelo.
- Preservación del portapapeles al pegar.
- Cancelación con `Esc` durante la grabación o la transcripción.
