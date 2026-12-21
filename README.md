<p align="center"><img src="engine/Resources/Logo.png" width="128" alt="AlvidiPlay"></p>

# AlvidiPlay

AlvidiPlay es un reproductor de música y vídeo para Mac. Todo está en tu ordenador: tus canciones y vídeos son archivos de una carpeta tuya, y la app los ordena, los reproduce y te ayuda a traer más desde YouTube.

Es un proyecto personal. Más adelante tendrá su versión para iPhone.

## Qué hace

- **Reproduce tu música y tus vídeos**, con fundido entre canciones, volumen igualado y un ecualizador que se ajusta solo a cada canción.
- **Listas** que haces arrastrando canciones, y tres que se hacen solas: las recientes, las más escuchadas y las olvidadas.
- **Inicio** con lo último que has escuchado, tus favoritas y propuestas de YouTube Music.
- **Descarga de YouTube**: pegas un enlace, o pulsas «Descargar» mientras escuchas YouTube Music dentro de la app. Después te propone el nombre y el artista.
- **Trae tu Apple Music**: lee la lista que exportas desde la app Música y busca cada canción en YouTube Music.
- **Modo DJ**: ordena una lista por ritmo y tono y la mezcla sola, con efectos, sin cortes entre canciones.
- **Repetidas**: encuentra las canciones que tienes dos veces y te deja elegir con cuál quedarte.
- **Listado**: guarda todas tus canciones, con su enlace de YouTube, en un archivo para Excel o Numbers.
- **Ayudante**: un asistente como Claude puede buscar, ordenar y hacer listas por ti. No puede borrar nada.

Nada sale de tu Mac: tus escuchas, listas y ajustes se quedan en tu carpeta.

## Cómo empezar

1. Abre `AlvidiPlay.app` y elige tu carpeta. Dentro crea `Música` y `Vídeo`.
2. Mete tus archivos ahí, o arrástralos a la ventana.
3. Para descargar de YouTube, entra en **Descargar** y pulsa el botón que instala el descargador. Solo hace falta una vez.

## Para quien quiera compilarlo

Hace falta un Mac con las herramientas de línea de comandos de Apple. `engine/build.sh` compila la app, pasa las pruebas y solo cambia `AlvidiPlay.app` si todo va bien.

- `engine/Sources/Core`: el motor, sin pantallas (biblioteca, reproductor y descargas).
- `engine/Sources/App`: las pantallas del Mac.
- `DJKit`: el modo DJ (análisis de ritmo y tono, orden de la lista y mezcla).
