#!/bin/sh
# Compila AlvidiPlay, pasa las pruebas y, si todo va bien, deja AlvidiPlay.app en la carpeta principal.
# Necesita las herramientas de desarrollo de Apple (xcode-select --install); no hace falta Xcode.
set -eu
cd "$(dirname "$0")"
APP=build/AlvidiPlay.app
mkdir -p build
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

[ -n "${SOLO_PROBAR:-}" ] && echo "(sin cambiar tu app)"
echo "Compilando AlvidiPlay…"
# El modo DJ vive en ../DJKit (un paquete aparte que también compila solo); aquí entra en la misma app.
xcrun swiftc -O -target "$(uname -m)-apple-macosx14.0" -module-name AlvidiPlay -module-cache-path build/cache \
  $(find Sources ../DJKit/Sources/DJKit -name '*.swift' | sort) -o "$APP/Contents/MacOS/AlvidiPlay"

if [ ! -f Resources/AppIcon.icns ]; then
  xcrun swift Tools/icono.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier com.alvidiplay.app "$APP"

echo "Probando…"
"$APP/Contents/MacOS/AlvidiPlay" pruebas > build/pruebas.txt 2>&1 || { cat build/pruebas.txt; echo "Las pruebas fallan: no toco la app."; exit 1; }
tail -1 build/pruebas.txt

[ -n "${SOLO_PROBAR:-}" ] && exit 0
rm -rf ../AlvidiPlay.app
cp -R "$APP" ../AlvidiPlay.app
echo "Lista: AlvidiPlay.app"
