#!/usr/bin/env bash
#
# Builds DevQuickLook.app with its Quick Look preview extensions embedded and
# installs it into ~/Applications:
#
#   YAMLPreviewer.appex   public.yaml                          .yaml .yml
#   INIPreviewer.appex    com.microsoft.ini, public.toml       .ini .cfg .config .toml
#   JSONPreviewer.appex   public.json, nl.vincentbruijn.jsonc, .json .jsonc .json5
#                         nl.vincentbruijn.json5
#   JSONLPreviewer.appex  nl.vincentbruijn.jsonl               .jsonl .ndjson
#   DockerfilePreviewer   nl.vincentbruijn.dockerfile          *.Dockerfile *.Containerfile
#   DotfilePreviewer      public.data,                         .zshrc .gitconfig Dockerfile,
#                         nl.vincentbruijn.config-text,        .conf .env .go .rs .tf …
#                         nl.vincentbruijn.source-text,        .py .sql .php .js .css .scss .sass
#                         public.python-script, Sequel Ace's
#                         com.sequel-ace.sequel-ace.sql,
#                         public.php-script,
#                         com.netscape.javascript-source,
#                         public.css
#   SQLitePreviewer       nl.vincentbruijn.sqlite              .sqlite .sqlite3 .db .db3 .s3db
#                                                              .sl3 .gpkg .mbtiles
#   PlistPreviewer        com.apple.property-list and the      .plist .entitlements .xcprivacy
#                         Xcode subtypes below                 .stringsdict
#   XMLPreviewer          public.xml,                          .xml .xsd .xsl .xslt .jrxml .wsdl
#                         nl.vincentbruijn.xml-text            .iml .pom
#   ArchivePreviewer      public.zip-archive, java archives,   .zip .jar .war .ear .tar .tgz .gz
#                         tar and gzip
#   ImpexPreviewer        nl.vincentbruijn.impex               .impex
#   ClassFilePreviewer    com.sun.java-class                   .class
#   LogPreviewer          com.apple.log                        .log
#   FontPreviewer         nl.vincentbruijn.woff2,              .woff2 .woff
#                         nl.vincentbruijn.woff
#   MarkdownPreviewer     net.daringfireball.markdown          .md .markdown
#   FolderPreviewer       public.folder                        folders
#
# No Xcode project: an app extension is a bundle with an Info.plist and a
# binary, and swiftc produces both. The only non-obvious part is the entry
# point, which must be NSExtensionMain instead of main.
#
#   ./build-quicklooks.sh              build + install to ~/Applications
#   ./build-quicklooks.sh --build-only build into ./build, do not install
#   ./build-quicklooks.sh --uninstall  remove the installed app
#   ./build-quicklooks.sh --version    print the version and stop
#
# The version comes from the VERSION file and follows semver.org.
#
# Two environment variables change the build, both meant for a release:
#
#   ARCHS="arm64 x86_64"   build a universal binary; default is this Mac only
#   CODESIGN_IDENTITY="Developer ID Application: Name (TEAMID)"
#                          sign with that certificate, the hardened runtime
#                          and a timestamp, as notarization requires; default
#                          is an ad-hoc signature
#
set -euo pipefail

APP_NAME="DevQuickLook"
APP_ID="nl.vincentbruijn.devquicklook"
MIN_MACOS="13.0"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SEMVER_NUM='(0|[1-9][0-9]*)'
SEMVER_RE="^${SEMVER_NUM}\\.${SEMVER_NUM}\\.${SEMVER_NUM}(-[0-9A-Za-z.-]+)?(\\+[0-9A-Za-z.-]+)?\$"
VERSION="$(tr -d '[:space:]' < "$HERE/VERSION" 2>/dev/null || true)"
if ! [[ "$VERSION" =~ $SEMVER_RE ]]; then
  echo "VERSION must hold a semantic version such as 0.1.0, found: '${VERSION}'" >&2
  exit 1
fi
BUNDLE_VERSION="${VERSION%%[-+]*}"
SRC="$HERE/Sources"
BUILD="$HERE/build"
DEST="$HOME/Applications/${APP_NAME}.app"
LEGACY="$HOME/Applications/JSONLPreview.app"   # pre-YAML layout
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# name : bundle-id-suffix : comma-separated UTIs : sources, relative to Sources/
# Every extension also gets the files in SHARED.
EXTENSIONS=(
  "YAMLPreviewer:yaml:public.yaml:Formats/YAML/YAMLRenderer.swift Formats/YAML/YAMLPreviewViewController.swift"
  "INIPreviewer:ini:com.microsoft.ini,public.toml:Formats/XML/XMLHighlighter.swift Formats/XML/XMLRenderer.swift Formats/INI/INIRenderer.swift Formats/INI/ConfigRenderer.swift Formats/INI/INIPreviewViewController.swift"
  "JSONPreviewer:json:public.json,nl.vincentbruijn.jsonc,nl.vincentbruijn.json5:Formats/JSON/JSONValue.swift Formats/JSON/JSONLRenderer.swift Formats/JSON/JSONCRenderer.swift Formats/JSON/JSONRenderer.swift Formats/JSON/JSONPreviewViewController.swift"
  "JSONLPreviewer:jsonl:nl.vincentbruijn.jsonl:Formats/JSON/JSONValue.swift Formats/JSON/JSONLRenderer.swift Formats/JSON/JSONLPreviewViewController.swift"
  "DockerfilePreviewer:dockerfile:nl.vincentbruijn.dockerfile:Formats/Dockerfile/DockerfileRenderer.swift Formats/Dockerfile/DockerfilePreviewViewController.swift"
  "DotfilePreviewer:dotfile:public.data,nl.vincentbruijn.config-text,nl.vincentbruijn.source-text,public.python-script,com.sequel-ace.sequel-ace.sql,org.iso.sql,public.php-script,com.netscape.javascript-source,public.css:Formats/CSS/CSSUnits.swift Formats/CSS/CSSScanner.swift Formats/CSS/CSSBlocks.swift Formats/CSS/CSSIndented.swift Formats/CSS/CSSReflow.swift Formats/CSS/CSSRenderer.swift Formats/Dockerfile/DockerfileRenderer.swift Formats/INI/INIRenderer.swift Formats/YAML/YAMLRenderer.swift Formats/JSON/JSONValue.swift Formats/JSON/JSONLRenderer.swift Formats/JSON/JSONCRenderer.swift Formats/JSON/JSONRenderer.swift Formats/Dotfile/PlainTextRenderer.swift Formats/Dotfile/Languages.swift Formats/Dotfile/CodeReflow.swift Formats/SQLite/SQLiteRenderer.swift Formats/ClassFile/ClassFileRenderer.swift Formats/Archive/ArchiveRenderer.swift Formats/Dotfile/DotfileRenderer.swift Formats/Dotfile/DotfilePreviewViewController.swift"
  "SQLitePreviewer:sqlite:nl.vincentbruijn.sqlite:Formats/SQLite/SQLiteRenderer.swift Formats/SQLite/SQLitePreviewViewController.swift"
  "PlistPreviewer:plist:com.apple.property-list,com.apple.xcode.entitlements-property-list,com.apple.xcode.app-privacy-property-list,com.apple.xcode.strings-dictionary:Formats/XML/XMLHighlighter.swift Formats/Plist/PlistRenderer.swift Formats/Plist/PlistPreviewViewController.swift"
  "XMLPreviewer:xml:public.xml,nl.vincentbruijn.xml-text:Formats/XML/XMLHighlighter.swift Formats/XML/XMLRenderer.swift Formats/XML/XMLPreviewViewController.swift"
  "ArchivePreviewer:archive:public.zip-archive,com.sun.java-archive,com.sun.web-application-archive,nl.vincentbruijn.ear,public.tar-archive,org.gnu.gnu-zip-tar-archive,org.gnu.gnu-zip-archive:Formats/ClassFile/ClassFileRenderer.swift Formats/Archive/ArchiveRenderer.swift Formats/Archive/ArchivePreviewViewController.swift"
  "ImpexPreviewer:impex:nl.vincentbruijn.impex:Formats/Impex/ImpexRenderer.swift Formats/Impex/ImpexPreviewViewController.swift"
  "ClassFilePreviewer:classfile:com.sun.java-class:Formats/ClassFile/ClassFileRenderer.swift Formats/ClassFile/ClassFilePreviewViewController.swift"
  "LogPreviewer:log:com.apple.log:Formats/Log/LogRenderer.swift Formats/Log/LogPreviewViewController.swift"
  "FontPreviewer:font:nl.vincentbruijn.woff2,nl.vincentbruijn.woff:Formats/Font/FontRenderer.swift Formats/Font/FontPreviewViewController.swift"
  "MarkdownPreviewer:markdown:net.daringfireball.markdown:Formats/CSS/CSSUnits.swift Formats/CSS/CSSScanner.swift Formats/CSS/CSSBlocks.swift Formats/CSS/CSSIndented.swift Formats/CSS/CSSReflow.swift Formats/CSS/CSSRenderer.swift Formats/Dotfile/PlainTextRenderer.swift Formats/Dotfile/Languages.swift Formats/Dotfile/CodeReflow.swift Formats/Markdown/MarkdownStyle.swift Formats/Markdown/MarkdownCode.swift Formats/Markdown/MarkdownRenderer.swift Formats/Markdown/MarkdownSourceRenderer.swift Formats/Markdown/MarkdownPreviewViewController.swift"
  "FolderPreviewer:folder:public.folder:Formats/Folder/FolderListing.swift Formats/Folder/FolderTable.swift Formats/Folder/FolderPathBar.swift Formats/Folder/FolderPreviewViewController.swift"
)
SHARED="Core/PreviewConfig.swift Core/PreviewStyle.swift Core/TextPreviewController.swift Core/TextSource.swift Core/ByteReader.swift"

# Extensions nothing on macOS declares, so they resolve to dyn.* and reach no
# previewer at all — not even a public.data claim. Declared below as two types
# for DotfilePreviewer. Tests/run.sh fails when an extension highlighted in
# Sources/Formats/Dotfile/DotfileRenderer.swift is missing here. Check a new
# one resolves to dyn.* first: declaring an extension the system already owns does nothing.
CONFIG_EXTS="env envrc conf properties lock service socket timer mount target desktop
  gitconfig editorconfig npmrc gitignore gitattributes dockerignore tf tfvars hcl nomad"
SOURCE_EXTS="go rs kt kts dart zig gradle groovy scala sc cs fsx jsx cjs v sv svh sol
  prisma cue scss less styl sass pcss postcss hx vala wgsl cu ino jsonnet libsonnet nix lua hs elm purs
  clj cljs cljc el lisp scm rkt asm vim fish zsh-theme cmake bzl bazel star rake gemspec
  podspec awk sed ps1 psm1 jl ex exs rego just gql graphql vue svelte astro mdx
  vm jsp snap http drl pyw pyi sql"

ext_xml() {
  for e in $1; do printf '                    <string>%s</string>\n' "$e"; done
}

unregister() {
  local app="$1"
  [ -d "$app" ] || return 0
  for appex in "$app"/Contents/PlugIns/*.appex; do
    [ -d "$appex" ] && pluginkit -r "$appex" 2>/dev/null || true
  done
  [ -x "$LSREGISTER" ] && "$LSREGISTER" -u "$app" 2>/dev/null || true
  rm -rf "$app"
}

INSTALL=1
case "${1:-}" in
  --version)
    echo "$VERSION"
    exit 0
    ;;
  --uninstall)
    unregister "$DEST"
    unregister "$LEGACY"
    qlmanage -r >/dev/null 2>&1 || true
    qlmanage -r cache >/dev/null 2>&1 || true
    echo "Removed $DEST"
    exit 0
    ;;
  --build-only) INSTALL=0 ;;
  "") ;;
  *) echo "unknown option: $1" >&2; exit 64 ;;
esac

ARCHS="${ARCHS:-$(uname -m)}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
APP="$BUILD/${APP_NAME}.app"
THIN="$BUILD/thin"

# compile <output> <swiftc arguments>: one slice per architecture, then lipo.
compile() {
  local out="$1" slices=() arch
  shift
  for arch in $ARCHS; do
    mkdir -p "$THIN/$arch"
    swiftc -target "${arch}-apple-macos${MIN_MACOS}" -O \
      -o "$THIN/$arch/$(basename "$out")" "$@"
    slices+=("$THIN/$arch/$(basename "$out")")
  done
  lipo -create "${slices[@]}" -output "$out"
}

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/PlugIns"

# --------------------------------------------------------------- extensions --

for spec in "${EXTENSIONS[@]}"; do
  IFS=":" read -r EXT_NAME SUFFIX UTIS SOURCES <<< "$spec"
  APPEX="$APP/Contents/PlugIns/${EXT_NAME}.appex"
  mkdir -p "$APPEX/Contents/MacOS"

  UTI_XML=""
  while IFS= read -r uti; do
    UTI_XML="${UTI_XML}                <string>${uti}</string>"$'\n'
  done < <(tr ',' '\n' <<< "$UTIS")

  # An array, so a checkout path with spaces stays one argument per file.
  FILES=()
  # shellcheck disable=SC2086
  for f in $SHARED $SOURCES; do FILES+=("$SRC/$f"); done

  compile "$APPEX/Contents/MacOS/$EXT_NAME" \
    -module-name "$EXT_NAME" \
    -framework Cocoa -framework Quartz -lsqlite3 -lz \
    -Xlinker -e -Xlinker _NSExtensionMain \
    "${FILES[@]}"

  cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>${EXT_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${APP_ID}.${SUFFIX}</string>
    <key>CFBundleExecutable</key>
    <string>${EXT_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>${BUNDLE_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUNDLE_VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLSupportedContentTypes</key>
            <array>
${UTI_XML}            </array>
            <key>QLSupportsSearchableItems</key>
            <false/>
        </dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.quicklook.preview</string>
        <key>NSExtensionPrincipalClass</key>
        <string>${EXT_NAME}.PreviewViewController</string>
    </dict>
</dict>
</plist>
PLIST
  plutil -lint "$APPEX/Contents/Info.plist" >/dev/null
done

# ---------------------------------------------------------------- host app ---

compile "$APP/Contents/MacOS/$APP_NAME" \
  -module-name "$APP_NAME" \
  -framework Cocoa \
  "$SRC/App/DevQuickLookApp.swift"
rm -rf "$THIN"

# An extension can only claim a type something on the system declares.
# public.yaml is declared by macOS itself (CoreTypes.bundle). The INI and TOML
# types are not declared on every Mac (macOS 26.6.2 has neither), so they are
# imported below: an import is ignored wherever something declares the type,
# and fills the gap where nothing does. Apart from those, only JSONL,
# JSONC, JSON5, SQLite, *.Dockerfile, ImpEx, .ear, the XML dialects, WOFF and
# WOFF2, and the dyn.* extensions need a
# declaration here. The web fonts conform to public.data, not public.font:
# Font Book opens public.font, so declaring that would make it the default
# app for .woff2 files, and the system font previewer would compete for them.
# Dotfiles and a bare Dockerfile have no extension to declare; they resolve to
# public.data, which DotfilePreviewer claims and filters by content.
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>Dev Quick Look</string>
    <key>CFBundleIdentifier</key>
    <string>${APP_ID}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${BUNDLE_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUNDLE_VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.jsonl</string>
            <key>UTTypeDescription</key>
            <string>JSON Lines Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>jsonl</string>
                    <string>ndjson</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>application/jsonl</string>
                    <string>application/x-ndjson</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.jsonc</string>
            <key>UTTypeDescription</key>
            <string>JSON with Comments</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>jsonc</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.json5</string>
            <key>UTTypeDescription</key>
            <string>JSON5 Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>json5</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>application/json5</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.microsoft.ini</string>
            <key>UTTypeDescription</key>
            <string>INI Configuration File</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>ini</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>public.toml</string>
            <key>UTTypeDescription</key>
            <string>TOML Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>toml</string>
                    <string>cfg</string>
                    <string>config</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>application/toml</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.config-text</string>
            <key>UTTypeDescription</key>
            <string>Configuration File</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
$(ext_xml "$CONFIG_EXTS")
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.source-text</string>
            <key>UTTypeDescription</key>
            <string>Source Code</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.source-code</string>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
$(ext_xml "$SOURCE_EXTS")
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.sqlite</string>
            <key>UTTypeDescription</key>
            <string>SQLite Database</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.database</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>sqlite</string>
                    <string>sqlite3</string>
                    <string>db</string>
                    <string>db3</string>
                    <string>s3db</string>
                    <string>sl3</string>
                    <string>gpkg</string>
                    <string>mbtiles</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>application/vnd.sqlite3</string>
                    <string>application/x-sqlite3</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.dockerfile</string>
            <key>UTTypeDescription</key>
            <string>Dockerfile</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>dockerfile</string>
                    <string>containerfile</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.xml-text</string>
            <key>UTTypeDescription</key>
            <string>XML Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.xml</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>xsd</string>
                    <string>xsl</string>
                    <string>xslt</string>
                    <string>jrxml</string>
                    <string>wsdl</string>
                    <string>iml</string>
                    <string>pom</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.impex</string>
            <key>UTTypeDescription</key>
            <string>SAP Commerce ImpEx Script</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>impex</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.ear</string>
            <key>UTTypeDescription</key>
            <string>Java Enterprise Archive</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>com.sun.java-archive</string>
                <string>public.zip-archive</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>ear</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.woff2</string>
            <key>UTTypeDescription</key>
            <string>WOFF2 Web Font</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>woff2</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>font/woff2</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>nl.vincentbruijn.woff</string>
            <key>UTTypeDescription</key>
            <string>WOFF Web Font</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>woff</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>font/woff</string>
                    <string>application/font-woff</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# ---------------------------------------------------------------- signing ----

# App Sandbox is required for app extensions. Quick Look hands the extension a
# sandbox extension for the file being previewed, so read access to that file
# needs no entitlement of its own.
ENTS="$BUILD/sandbox.entitlements"
cat > "$ENTS" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <true/>
    <key>com.apple.security.files.user-selected.read-only</key>
    <true/>
    <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
    <array>
        <string>/.config/quicklooks/</string>
    </array>
</dict>
</plist>
PLIST

# Nested code first, then the container; otherwise the outer seal is stale.
if [ "$CODESIGN_IDENTITY" = "-" ]; then
  SIGN_OPTS=(--timestamp=none)
else
  SIGN_OPTS=(--options runtime --timestamp)
fi
for appex in "$APP"/Contents/PlugIns/*.appex; do
  codesign --force --sign "$CODESIGN_IDENTITY" "${SIGN_OPTS[@]}" --entitlements "$ENTS" "$appex"
done
codesign --force --sign "$CODESIGN_IDENTITY" "${SIGN_OPTS[@]}" --entitlements "$ENTS" "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP"

# ---------------------------------------------------------------- install ----

if [ "$INSTALL" -eq 1 ]; then
  unregister "$LEGACY"
  unregister "$DEST"
  mkdir -p "$HOME/Applications"
  ditto "$APP" "$DEST"

  "$LSREGISTER" -f "$DEST"
  for appex in "$DEST"/Contents/PlugIns/*.appex; do
    pluginkit -a "$appex" 2>/dev/null || true
  done
  qlmanage -r >/dev/null 2>&1 || true
  qlmanage -r cache >/dev/null 2>&1 || true

  cat <<EOF

Installed $DEST

Next:
  open "$DEST"          # run once to register, then quit

Verify:
  pluginkit -m -p com.apple.quicklook.preview -v | grep devquicklook
  qlmanage -p some.yaml
EOF
fi
