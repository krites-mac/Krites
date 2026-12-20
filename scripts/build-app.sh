#!/bin/zsh
# Compila l'app nativa "Krites.app" in dist/.
# Uso: npm run app            (solo build)
#      npm run app:install    (build + copia in /Applications)
# Variabili per le versioni distribuite (vedi .github/workflows/release.yml):
#   ARCHS="arm64 x86_64" architetture dell'eseguibile, più di una = app universale
#                       (predefinita: quella di questo Mac)
#   VERSION=1.2.3       versione dell'app (predefinita: quella di package.json)
#   NODE_BIN=<file>      binario di Node da includere, con le stesse architetture (scripts/fetch-node.sh)
#   OUT_DIR=<cartella>   dove creare Krites.app (predefinita: dist/)
#   SIGNING_P12=<file>   certificato di firma del progetto (predefinito ~/.config/conclave/signing.p12)
#   SIGNING_P12_PASSWORD password del .p12 (predefinita: ~/.config/conclave/signing.pass)
#                       Senza certificato la firma è ad-hoc (in CI è un errore, salvo ALLOW_ADHOC=1).
set -euo pipefail

ROOT="${0:A:h:h}"
APP="${OUT_DIR:-$ROOT/dist}/Krites.app"
ARCHS=(${=ARCHS:-$(uname -m)})
VERSION="${VERSION:-$(node -p 'require(process.argv[1]).version' "$ROOT/package.json")}"
BUILD="${BUILD_NUMBER:-1}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "→ Pulizia"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/server"

echo "→ Compilazione Swift (${ARCHS[*]})"
# Tutti i file Swift dell'app.
SOURCES=("${(@f)$(ls "$ROOT"/macos/*.swift)}")
# Senza -j il driver compila i file uno alla volta (86 s invece di 32 su un i7 del 2014).
JOBS="$(sysctl -n hw.ncpu)"
SLICES=()
for a in "${ARCHS[@]}"; do
  # SwiftMath (formule, vendorizzato in macos/vendor): modulo statico a sé, per architettura.
  mkdir -p "$TMP/$a"
  MATH_SOURCES=("$ROOT"/macos/vendor/SwiftMath/MathRender/**/*.swift)
  xcrun swiftc -O -j"$JOBS" -swift-version 6 -strict-concurrency=complete -target "$a-apple-macos26.0" -module-name SwiftMath -parse-as-library -emit-library -static \
    -emit-module -emit-module-path "$TMP/$a/SwiftMath.swiftmodule" "${MATH_SOURCES[@]}" -o "$TMP/$a/libSwiftMath.a"
  xcrun swiftc -O -j"$JOBS" -swift-version 6 -strict-concurrency=complete -target "$a-apple-macos26.0" "${SOURCES[@]}" -I "$TMP/$a" -L "$TMP/$a" -lSwiftMath \
    -o "$TMP/Krites-$a" -framework AppKit
  SLICES+=("$TMP/Krites-$a")
done
lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/Krites"

echo "→ Metadati App Intents (Comandi Rapidi)"
# Senza Xcode nessuno produce Metadata.appintents e Comandi Rapidi non vede "Chiedi al consiglio". Si rifà a mano
# quello che fa Xcode: swiftc estrae i valori costanti dei tipi conformi ai protocolli di App Intents
# (.swiftconstvalues) e appintentsmetadataprocessor li trasforma nel bundle dei metadati. AskCouncilIntent.swift
# è autonomo, quindi basta ricontrollare lui solo (secondi, non una seconda compilazione dell'app). Il modulo è
# "main", come quello dell'eseguibile (-o Krites-<arch>): i nomi dei tipi nei metadati devono coincidere.
INTENT_SRC="$ROOT/macos/AskCouncilIntent.swift"
INTENT_ARCH="${ARCHS[1]}"
AIMP="$(xcrun -f appintentsmetadataprocessor 2>/dev/null || true)"
[[ -n "$AIMP" && -x "$AIMP" ]] || { echo "appintentsmetadataprocessor non trovato (serve Xcode come strumenti attivi)"; exit 1; }
print -r -- '["AppIntent","AppEntity","TransientEntity","AppEnum","EntityQuery","AppShortcutsProvider","AppShortcutProviding","DynamicOptionsProvider","IntentValueQuery","AppIntentsPackage"]' > "$TMP/intent-protocols.json"
xcrun swiftc -typecheck -wmo -target "$INTENT_ARCH-apple-macos26.0" -module-name main "$INTENT_SRC" \
  -emit-const-values-path "$TMP/AskCouncilIntent.swiftconstvalues" \
  -Xfrontend -const-gather-protocols-file -Xfrontend "$TMP/intent-protocols.json"
print -r -- "$INTENT_SRC" > "$TMP/intent-sources.txt"
print -r -- "$TMP/AskCouncilIntent.swiftconstvalues" > "$TMP/intent-constvalues.txt"
XCODE_BUILD="$(xcodebuild -version | awk '/Build version/ {print $3}')"
"$AIMP" --output "$APP/Contents/Resources" --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" \
  --module-name main --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" --xcode-version "$XCODE_BUILD" \
  --platform-family macOS --deployment-target 26.0 --target-triple "$INTENT_ARCH-apple-macos26.0" \
  --source-file-list "$TMP/intent-sources.txt" --swift-const-vals-list "$TMP/intent-constvalues.txt" \
  2>&1 | grep -viE "Starting appintentsmetadataprocessor|Writing Metadata|Metadata root|^\s*$" || true
grep -q '"AskCouncilIntent"' "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata" 2>/dev/null \
  || { echo "Metadata.appintents senza AskCouncilIntent"; exit 1; }

if [[ -n "${NODE_BIN:-}" ]]; then
  echo "→ Node incluso"
  cp "$NODE_BIN" "$APP/Contents/MacOS/node"
  for a in "${ARCHS[@]}"; do
    [[ " $(lipo -archs "$APP/Contents/MacOS/node") " == *" $a "* ]] || { echo "Node senza $a"; exit 1; }
  done
fi

echo "→ Lingue dell'interfaccia"
# String Catalog con sorgente italiano (le chiavi sono il testo italiano), compilato da xcstringstool in un
# <lingua>.lproj/Localizable.strings per lingua, it compreso (chiave = valore). I .strings ancora da fondere
# fermano la build: andrebbero persi (node scripts/l10n/strings-to-xcstrings.mjs li porta nel catalogo).
XCSTRINGSTOOL="$(xcrun -f xcstringstool 2>/dev/null || true)"
if [[ -z "$XCSTRINGSTOOL" || ! -x "$XCSTRINGSTOOL" ]]; then
  echo "xcstringstool non trovato: cercato con 'xcrun -f xcstringstool' in $(xcode-select -p 2>/dev/null || echo '?')/usr/bin/xcstringstool."
  echo "Serve Xcode 15 o successivo come strumenti attivi (sudo xcode-select -s /Applications/Xcode.app)."
  exit 1
fi
LEFTOVER=("$ROOT"/macos/l10n/*.lproj/*.strings(N))
if (( ${#LEFTOVER} )); then
  echo "Restano .strings fuori dal catalogo: ${LEFTOVER[*]#$ROOT/}"
  echo "Fondili con: node scripts/l10n/strings-to-xcstrings.mjs"
  exit 1
fi
"$XCSTRINGSTOOL" compile "$ROOT/macos/l10n/Localizable.xcstrings" --output-directory "$APP/Contents/Resources" >/dev/null
# Frasi di Comandi Rapidi e Siri (KritesShortcuts): un <lingua>.lproj/AppShortcuts.strings per lingua, letto da macOS.
# Il catalogo usa "stringSet" (più frasi per lingua), come lo scrive Xcode; i metadati sopra non cambiano.
"$XCSTRINGSTOOL" compile "$ROOT/macos/l10n/AppShortcuts.xcstrings" --output-directory "$APP/Contents/Resources" >/dev/null
[[ -f "$APP/Contents/Resources/en.lproj/AppShortcuts.strings" ]] || { echo "compilazione delle frasi di Comandi Rapidi fallita"; exit 1; }
LOCALIZATIONS=""
for lp in "$APP"/Contents/Resources/*.lproj(N); do LOCALIZATIONS+="<string>${lp:t:r}</string>"; done
[[ -f "$APP/Contents/Resources/it.lproj/Localizable.strings" && -f "$APP/Contents/Resources/en.lproj/Localizable.strings" ]] \
  || { echo "compilazione del catalogo delle lingue fallita"; exit 1; }

echo "→ Sfondo"
cp "$ROOT/macos/Background.jpg" "$APP/Contents/Resources/"
cp "$ROOT/macos/BackgroundDark.jpg" "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/ProviderIcons"
cp "$ROOT"/macos/ProviderIcons/*.svg "$APP/Contents/Resources/ProviderIcons/"

echo "→ Font matematico"
# Latin Modern Math (GUST Font License) e licenza di SwiftMath (MIT).
mkdir -p "$APP/Contents/Resources/MathFonts"
cp "$ROOT"/macos/vendor/SwiftMath/fonts/* "$APP/Contents/Resources/MathFonts/"
cp "$ROOT/macos/vendor/SwiftMath/LICENSE" "$APP/Contents/Resources/MathFonts/SwiftMath-LICENSE.txt"

echo "→ Copia del motore"
cp -R "$ROOT/src" "$APP/Contents/Resources/server/"
cp "$ROOT/models.json" "$ROOT/.env.example" "$ROOT/package.json" "$APP/Contents/Resources/server/"

echo "→ Icona e colore d'accento"
# Icona nel formato di macOS 26 (AppIcon.icon, Icon Composer), generata con BrandLogoGeometry.swift da
# scripts/icon/generate.mjs: il controllo ferma la build se i file non corrispondono più alla geometria.
# actool la compila in Assets.car insieme all'AccentColor del marchio (interruttori, pulsanti predefiniti)
# e produce AppIcon.icns per chi legge solo CFBundleIconFile. Varianti scura e tinta sono in icon.json.
node "$ROOT/scripts/icon/generate.mjs" --check || exit 1
xcrun actool "$ROOT/macos/AppIcon.icon" "$ROOT/macos/Assets.xcassets" --compile "$APP/Contents/Resources" \
  --platform macosx --target-device mac --minimum-deployment-target 26.0 --app-icon AppIcon --accent-color AccentColor \
  --output-partial-info-plist "$TMP/assets.plist" --output-format human-readable-text >/dev/null
[[ -f "$APP/Contents/Resources/Assets.car" && -f "$APP/Contents/Resources/AppIcon.icns" ]] \
  || { echo "compilazione di icona e Assets.xcassets fallita"; exit 1; }

echo "→ Info.plist"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Krites</string>
  <key>CFBundleDisplayName</key><string>Krites</string>
  <key>CFBundleIdentifier</key><string>io.github.peppolone.conclave</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 peppolone — MIT License</string>
  <key>CFBundleExecutable</key><string>Krites</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>NSAccentColorName</key><string>AccentColor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array>$LOCALIZATIONS</array>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

# Firma con il certificato autofirmato del progetto: l'identità resta la stessa tra le versioni,
# così il Portachiavi riconosce l'app aggiornata e non chiede la password (con la firma ad-hoc
# cambierebbe a ogni build). Il certificato sta in un portachiavi temporaneo, mai in quello di login.
SIGNING_P12="${SIGNING_P12:-$HOME/.config/conclave/signing.p12}"
if [[ -z "${SIGNING_P12_PASSWORD:-}" && -f "$HOME/.config/conclave/signing.pass" ]]; then
  SIGNING_P12_PASSWORD="$(<"$HOME/.config/conclave/signing.pass")"
fi
if [[ -f "$SIGNING_P12" && -n "${SIGNING_P12_PASSWORD:-}" ]]; then
  echo "→ Firma (certificato del progetto)"
  KC="$TMP/signing.keychain-db"
  KCPASS="$(openssl rand -hex 16)"
  # Una riga per portachiavi, tra virgolette e rientrata: si tolgono solo rientro e virgolette.
  OLD_KCS=("${(@f)$(security list-keychains -d user | sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//')}")
  trap 'security list-keychains -d user -s "${OLD_KCS[@]}"; rm -rf "$TMP"' EXIT
  security create-keychain -p "$KCPASS" "$KC"
  security set-keychain-settings "$KC"
  security unlock-keychain -p "$KCPASS" "$KC"
  security import "$SIGNING_P12" -k "$KC" -P "$SIGNING_P12_PASSWORD" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPASS" "$KC" >/dev/null
  security list-keychains -d user -s "$KC" "${OLD_KCS[@]}"
  # Il certificato non è "fidato" per il sistema: codesign lo accetta indicandolo per impronta.
  CERT_SHA1="$(security find-certificate -a -Z "$KC" | awk '/SHA-1/ {print $3; exit}')"
  [[ -f "$APP/Contents/MacOS/node" ]] && codesign --force --sign "$CERT_SHA1" --keychain "$KC" "$APP/Contents/MacOS/node"
  codesign --force --sign "$CERT_SHA1" --keychain "$KC" "$APP"
  codesign -d -r- "$APP" 2>&1 | grep -q "certificate root" || { echo "Firma senza certificato del progetto"; exit 1; }
else
  echo "→ Firma ad-hoc (certificato del progetto assente: il Portachiavi chiederà la password dopo ogni build)"
  # In CI una build da distribuire senza certificato è un errore; le PR (senza secrets) lo dichiarano.
  if [[ -n "${CI:-}" && -z "${ALLOW_ADHOC:-}" ]]; then
    echo "In CI serve il certificato (secrets SIGNING_P12_BASE64/SIGNING_P12_PASSWORD) o ALLOW_ADHOC=1"; exit 1
  fi
  codesign --force --deep --sign - "$APP"
fi

if [[ "${1:-}" == "--install" ]]; then
  echo "→ Installazione in /Applications"
  rm -rf "/Applications/Krites.app"
  # L'app si chiamava "AI Council": la vecchia copia ripartirebbe all'accesso con una cartella dati vuota.
  rm -rf "/Applications/AI Council.app"
  cp -R "$APP" /Applications/
  echo "✓ Installata: /Applications/Krites.app"
else
  echo "✓ Pronta: $APP"
fi
