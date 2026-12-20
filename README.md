<p align="center"><img src="engine/Resources/Logo.png" width="128" alt="AlvidiPlay"></p>

# AlvidiPlay

Reproductor de música y vídeo **nativo para Mac** y **en local**. Descarga desde enlaces de YouTube y reproduce lo que hay en tu carpeta.

> En desarrollo: versión 0.1, primer prototipo.

## Cómo se usa

1. Abre `AlvidiPlay.app`. La primera vez pregunta dónde quieres tu carpeta; dentro crea `Música` y `Vídeo`.
2. En **Descargar**, instala el descargador (yt-dlp) con su botón. Solo hace falta una vez.
3. Pega enlaces y elige: solo sonido (lo normal), vídeo + sonido o vídeo sin sonido. En los vídeos, también la calidad: de 720p a 4K.

También puedes meter tus archivos en esas carpetas desde el Finder: aparecen solos.

- **Reproducir**: un clic selecciona y doble clic reproduce. Botón derecho para editar, reproducir a continuación o añadir a una lista.
- **Listas**: arrastra canciones o vídeos hasta el nombre de la lista. Con el + creas una nueva. Arrastra una lista arriba o abajo para cambiarla de sitio. Tecla de borrar: quita de la lista, no borra el archivo. Doble clic en la lista, o el lápiz, cambia el nombre.
- **Editar**: grupo, canción, artista y carátula. El archivo pasa a llamarse «Canción - Artista - Grupo».
- **Grupos**: etiquetas para juntar lo del mismo mundo. Al escribir uno recomienda los que ya tienes y se parecen. Pulsa el grupo de una canción para ver solo lo suyo: con la X de arriba vuelves a verlo todo. Botón derecho en la canción: cambia el nombre del grupo en todos sus archivos.
- **Columna «Listas»**: en qué listas está cada canción. Pulsa una para abrirla.
- **Borrar**: botón derecho, o la tecla de borrar en Música. Pregunta antes, y el archivo va a la Papelera.
- **Atrás y adelante**: deslizar con dos dedos, ⌘[ y ⌘], o los botones laterales del ratón.
- **Fundido entre canciones** (en Opciones): de 1 a 12 segundos. Solo entre canciones, no con vídeos.
- **Teclado**: espacio pausa y sigue; ← y → atrasan o adelantan 10 segundos; ⌘← y ⌘→ cambian de canción.
- **Buscar**: a la izquierda busca en todo; arriba, solo en la pantalla o lista que estés viendo (⌘F). Vale cualquier trozo de canción, artista, grupo o archivo, sin importar acentos ni signos («acdc» encuentra AC/DC). Si te equivocas en una letra, también lo encuentra. Esc limpia el buscador.
- **Igualar volumen** (en Opciones): todas suenan igual de fuertes, sin tocar los archivos.
- **Ordenar**: pulsa Nombre, Fecha o Duración; otra vez para darle la vuelta. En las listas, un tercer clic recupera el que pusiste a mano.

## Distribución

- `AlvidiPlay.app`: la aplicación.
- `engine/Sources/Core`: el motor (biblioteca, reproductor, descargas). Sin pantallas, pensado para compartirlo con la futura app de iPhone.
- `engine/Sources/App`: las pantallas del Mac.
- `engine/build.sh`: compila, pasa las pruebas y cambia `AlvidiPlay.app` solo si todo va bien.

## Por dentro

- **YouTube**: yt-dlp, en `~/Library/Application Support/AlvidiPlay`. Se baja de su GitHub oficial y se comprueba su huella SHA-256. Necesita Node 20 o Deno en el Mac.
- **Sin ffmpeg**: se piden formatos que el Mac ya entiende (H.264 hasta 1080p; AV1 para 1440p y 4K, solo si el chip lo lee: M3 o posterior) y macOS une vídeo y sonido sin recomprimir.
- **Cuando YouTube cambia**: la app lo reconoce por el error, busca versión nueva y ofrece actualizar. Si aún no hay arreglo, prepara un informe para copiarlo a un asistente.
- **Liquid Glass**: el de Apple pide macOS 26 y sus herramientas. Hasta entonces se usa un cristal propio parecido (`Theme.swift`).
- **Datos**: título, artista, grupo y carátula van dentro de cada archivo, el grupo en el campo «álbum» (los mp3, wav y flac no se reescriben: se recuerdan aparte). Listas, fechas e historial están en la carpeta oculta `.alvidiplay`, junto a la música.
- **Volumen igualado**: cada canción se mide una vez en LUFS (`Loudness.swift`) y se lleva a −16, el nivel de Apple Music. Las flojas solo suben hasta donde no saturan. Para ver las medidas: `… AlvidiPlay volumen ARCHIVO…`.
- **Inicio**: lo último escuchado, lo que más se escucha y lo recién añadido. Cuenta una escucha a partir de medio minuto y la apunta en `.alvidiplay/escuchas.json`; no sale del Mac. La parte de YouTube Music propone según lo que se escucha y abre, dentro de la app, la mezcla que hace YouTube Music a partir de una canción o la búsqueda de un grupo o un artista. No usa ninguna clave.
- **Por ordenar**: al acabar una descarga propone nombre, artista y grupo con lo que dice YouTube y con cómo está ordenado lo demás (`Core/Guess.swift`). No cambia nada hasta pulsar «Usar». Para ver qué propondría con fichas de yt-dlp: `… AlvidiPlay propuestas CARPETA FICHA.json…`.
- **Ecualizador**: el botón de las barras, junto al volumen. Diez filtros y un freno de picos sobre lo que suena; el archivo no cambia. En automático mide el reparto de graves y agudos de cada canción (una vez, junto al volumen) y corrige menos de la mitad de lo que se aparta de una mezcla equilibrada, con un tope de 3 dB. Para ver qué haría: `… AlvidiPlay ecualizador ARCHIVO…`.
- **Carpetas**: la música y las listas van juntas; los vídeos pueden ir en otra carpeta (**Opciones → Carpeta de los vídeos**). Cambiarla no mueve archivos.
- **Arrastrar desde el Finder**: copia archivos o carpetas enteras, la música a su carpeta y el vídeo a la suya. Con una lista abierta, entran también en ella. Los originales no se tocan.
- **YouTube Music**: music.youtube.com dentro de la app, con tu sesión si entras en ella, y arriba un botón para pasar a YouTube a secas. «Descargar» manda a la cola la canción que suena o el vídeo abierto; de la página solo se lee cuál es. El enlace queda en el comentario del archivo, y con el botón derecho está «Abrir en YouTube Music».
- **Sincronizar listas**: copia las listas de AlvidiPlay a YouTube (salen también en YouTube Music), solo en ese sentido y por la API oficial. Crea listas privadas con una marca en la descripción y solo toca esas; de ellas solo quita canciones que puso la propia app, nunca borra una lista y enseña los cambios antes de hacerlos. Caben unos 200 cambios al día. Hace falta un cliente de Google de tipo «Aplicación de escritorio»: la ventana explica cómo crearlo. El permiso se guarda en `~/Library/Application Support/AlvidiPlay/cuenta-youtube.json`, solo legible por tu usuario y fuera del proyecto (`Core/YouTubeAccount.swift`, `Core/ListSync.swift`).
- **Agentes**: `AlvidiPlay.app/Contents/MacOS/AlvidiPlay mcp` es un servidor MCP para buscar, editar, agrupar, hacer listas y poner descargas en cola. Se conecta y se apaga en **Opciones → Agentes**. Habla con la app por un archivo que solo abre tu usuario, sin puertos de red. No puede borrar: solo abre la pregunta en la app. Lo que cambia queda apuntado en `.alvidiplay/agentes.txt`.
- **Ritmo**: baja de una en una con una pausa. Si YouTube frena, espera 15, 30 o 60 minutos y sigue solo.
- **Prueba de arrastrar** (con una COPIA de la biblioteca, borra sus listas): `… AlvidiPlay arrastre --carpeta COPIA --fotos CARPETA` también retrata las pantallas.
- **Pruebas**: `AlvidiPlay.app/Contents/MacOS/AlvidiPlay pruebas`. Con YouTube de verdad: `… AlvidiPlay youtube ENLACE CARPETA`. Para abrir la app con otra carpeta sin tocar la tuya: `open -n AlvidiPlay.app --args --carpeta RUTA`.
- **Nombres de los archivos**: «Canción - Artista - Grupo» al descargar y al editar. `.alvidiplay/nombres-al-abrir` (vacío) hace que al abrir se pasen los antiguos «Artista - Canción», una sola vez.
- **Onda de sonido**: `SoundShape.swift` lee graves, medios y agudos del archivo y `SoundWave.swift` los dibuja al ritmo de lo que suena, sin tocar el audio. Parada en pausa.
