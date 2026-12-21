#!/bin/zsh
# Pruebas de arrastre y de pantallas con una biblioteca de mentira (sonidos del sistema y voz, nada de música real).
# Todo queda en engine/build/pruebas, que no se sube a GitHub y sobrevive a reinicios.
# Uso: pruebas/arrastre.sh           compila (sin instalar) y pasa las pruebas
#      pruebas/arrastre.sh --fotos   además guarda fotos de cada pantalla en build/pruebas/fotos
set -e
cd "${0:A:h}/.."
P=$PWD/build/pruebas; D=$P/demo
SOLO_PROBAR=1 ./build.sh 2>&1 | grep -E "error: [a-z]|FALLA|BIEN"
if [ ! -f $D/.hecha ]; then
  rm -rf $D; mkdir -p $D/Música $D/Vídeo
  for n in Glass Submarine Hero Funk Ping Blow; do afconvert -f m4af -d aac /System/Library/Sounds/$n.aiff "$D/Música/$n.m4a"; done
  say "Esto es una prueba larga del reproductor AlvidiPlay. $(yes 'Seguimos hablando para que dure un rato.' | head -40)" -o "$D/Música/Los Alvidi - Prueba larga.m4a" --data-format=aac
  say "Un paseo por el zoo para probar el buscador." -o "$D/Música/Me at the zoo.m4a" --data-format=aac
  swift pruebas/video.swift "$D/Vídeo/Colores - Alvidi.mp4" 6
  swift pruebas/video.swift "$D/Vídeo/Arcoíris de prueba.mp4" 4
  touch $D/.hecha
fi
# Descargador de mentira: finge bajar, avanza poco a poco y deja una canción de la demo.
cat > $P/falso <<F
#!/bin/sh
while [ \$# -gt 0 ]; do case "\$1" in -P) D="\$2"; shift;; --) U="\$2"; shift;; esac; shift; done
case "\$U" in *freno*) echo "ERROR: Sign in to confirm you're not a bot" >&2; exit 1;; esac
sleep 3; echo "[youtube] Extracting URL: x"; sleep 1; echo "[info] x: Downloading 1 format(s): 140"
echo "ALVIDI-TITULO|Grupo de prueba - Canción lenta (Official Video)"
for i in 1 2 3 4 5 6 7 8; do echo "ALVIDI-AVANCE|\${i}000000|8000000|NA|1200000"; sleep 1; done
cp "$D/Música/Hero.m4a" "\$D/140.m4a"; echo '{"title":"Grupo de prueba - Canción lenta (Official Video)","uploader":"Alvidi"}' > "\$D/140.info.json"
F
chmod +x $P/falso
rm -rf $P/copia; cp -R $D $P/copia
extra=(); [ "$1" = "--fotos" ] && { rm -rf $P/fotos; mkdir -p $P/fotos; extra=(--fotos $P/fotos); }
ALVIDIPLAY_ENCHUFE=$P/ag.sock caffeinate -i build/AlvidiPlay.app/Contents/MacOS/AlvidiPlay arrastre --carpeta $P/copia --descargador $P/falso $extra > $P/salida.txt 2>&1 || true
echo "$(grep -cE '^bien' $P/salida.txt) bien, $(grep -cE '^FALLA' $P/salida.txt) mal (todo en build/pruebas/salida.txt)"
grep -E "^FALLA" $P/salida.txt || true
