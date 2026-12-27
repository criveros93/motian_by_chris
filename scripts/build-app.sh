#!/bin/zsh
# Compila y crea build/Motian.app (u otra ruta: build-app.sh <ruta.app>)
set -e
cd "${0:A:h}/.."
swift build -c release --product MotianApp
FINAL=${1:-build/Motian.app}
# Se arma aparte y se cambia al final: así no se rompe una copia que esté abierta.
APP=$(mktemp -d)/Motian.app
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp resources/AppIcon.icns $APP/Contents/Resources/
cp .build/release/MotianApp $APP/Contents/MacOS/Motian
cat > $APP/Contents/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Motian</string>
<key>CFBundleIdentifier</key><string>local.motian.editor</string>
<key>CFBundleName</key><string>Motian</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.8.1</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Motian turns the speech in your videos into captions, on this Mac.</string>
<key>NSMicrophoneUsageDescription</key><string>Motian records your voice over the video when you click Record.</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string></array>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Video</string>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.movie</string><string>public.audio</string></array>
</dict><dict>
<key>CFBundleTypeName</key><string>Motian Project</string>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Owner</string>
<key>LSItemContentTypes</key><array><string>local.motian.project</string></array>
</dict></array>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>local.motian.project</string>
<key>UTTypeDescription</key><string>Motian Project</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>motian</string></array></dict>
</dict></array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - $APP
mkdir -p ${FINAL:h}
rm -rf $FINAL
mv $APP $FINAL
echo "Listo: ${FINAL:A}"
