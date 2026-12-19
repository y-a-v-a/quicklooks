# Quick Look for config formats on macOS

Space-bar previews for the config and data formats macOS leaves blank or
renders plain, syntax coloured, installed to `~/Applications` — no sudo, no
`/Applications` clutter, no Xcode project.

Documentation: <https://y-a-v-a.github.io/quicklooks/>

| Extensions | Type | Previewer | Before |
| --- | --- | --- | --- |
| `.yaml` `.yml` | `public.yaml` | `YAMLPreviewer` | nothing |
| `.ini` | `com.microsoft.ini` | `INIPreviewer` | nothing |
| `.cfg` `.config` `.toml` | `public.toml` | `INIPreviewer` | nothing |
| `.json` | `public.json` | `JSONPreviewer` | plain built-in preview |
| `.jsonc` `.json5` | `nl.vincentbruijn.jsonc`, `nl.vincentbruijn.json5` | `JSONPreviewer` | nothing |
| `.jsonl` `.ndjson` | `nl.vincentbruijn.jsonl` | `JSONLPreviewer` | nothing |
| `*.Dockerfile` `*.Containerfile` | `nl.vincentbruijn.dockerfile` | `DockerfilePreviewer` | nothing |
| dotfiles, `Dockerfile`, `Brewfile` and other extensionless text, SQLite and archives | `public.data` | `DotfilePreviewer` | nothing |
| `.conf` `.env` `.tf` `.lock` `.properties` `.service` … | `nl.vincentbruijn.config-text` | `DotfilePreviewer` | nothing |
| `.go` `.rs` `.kt` `.dart` `.zig` `.lua` `.nix` `.vue` `.vm` `.jsp` `.snap` `.http` `.drl` … | `nl.vincentbruijn.source-text` | `DotfilePreviewer` | nothing |
| `.py` | `public.python-script` | `DotfilePreviewer` | plain built-in preview |
| `.sql` | `org.iso.sql` or Sequel Ace's `com.sequel-ace.sequel-ace.sql`, whichever an installed app declares, else `nl.vincentbruijn.source-text` | `DotfilePreviewer` | plain built-in preview, or nothing |
| `.php` `.phtml` | `public.php-script` | `DotfilePreviewer` | plain built-in preview |
| `.js` `.mjs` | `com.netscape.javascript-source` | `DotfilePreviewer` | plain built-in preview |
| `.sqlite` `.sqlite3` `.db` `.db3` `.s3db` `.sl3` `.gpkg` `.mbtiles` | `nl.vincentbruijn.sqlite` | `SQLitePreviewer` | nothing |
| `.plist` `.entitlements` `.xcprivacy` `.stringsdict` | `com.apple.property-list` and its Xcode subtypes | `PlistPreviewer` | plain built-in preview |
| `.xml` | `public.xml` | `XMLPreviewer` | plain built-in preview |
| `.xsd` `.xsl` `.xslt` `.jrxml` `.wsdl` `.iml` `.pom` | `nl.vincentbruijn.xml-text` | `XMLPreviewer` | nothing |
| `.zip` `.jar` `.war` `.ear` | `public.zip-archive`, `com.sun.java-archive`, `com.sun.web-application-archive`, `nl.vincentbruijn.ear` | `ArchivePreviewer` | icon only |
| `.tar` `.tgz` `.tar.gz` `.gz` | `public.tar-archive`, `org.gnu.gnu-zip-tar-archive`, `org.gnu.gnu-zip-archive` | `ArchivePreviewer` | icon only |
| `.class` | `com.sun.java-class` | `ClassFilePreviewer` | icon only |
| `.impex` | `nl.vincentbruijn.impex` | `ImpexPreviewer` | nothing |
| `.log` | `com.apple.log` | `LogPreviewer` | plain built-in preview |
| `.woff2` `.woff` | `nl.vincentbruijn.woff2`, `nl.vincentbruijn.woff` | `FontPreviewer` | nothing |
| `.md` `.markdown` | `net.daringfireball.markdown` | `MarkdownPreviewer` | plain built-in preview |
| folders | `public.folder` | `FolderPreviewer` | icon only |

Requires macOS 13 or later and Xcode's command line tools for `swiftc`.
Developed and verified on macOS 26.5.

![Quick Look previewing a YAML file: keys in blue, strings in red, numbers in
purple, comments in green, with a line-number gutter and a header showing the
filename, line count and file size.](docs/yaml-preview.png)

## Install

```sh
git clone https://github.com/y-a-v-a/quicklooks.git
cd quicklooks
./build-quicklooks.sh
open ~/Applications/DevQuickLook.app   # run once to register, then quit
```

Then select a file in Finder and press space. Check the previewers appear under
System Settings → General → Login Items & Extensions → Quick Look, where you
can also turn any of them off individually.

```sh
./build-quicklooks.sh --build-only   # build into ./build, do not install
./build-quicklooks.sh --uninstall    # remove it again
```

Each [release](https://github.com/y-a-v-a/quicklooks/releases) also has the
built app as a zip and a disk image. They are not notarized yet, so macOS
blocks them when they are opened from a download. Until they are, building from
source as above is the way to install.

Sample files with the awkward cases live in `samples/`. `Tests/run.sh` renders
every one of them and compares the result with a recorded copy; see
[Tests](#tests).

## Configuration

Previews use a 14-point monospaced font. To change the size, create
`~/.config/quicklooks/config.json`:

```sh
mkdir -p ~/.config/quicklooks
echo '{ "fontSize": 16 }' > ~/.config/quicklooks/config.json
qlmanage -r && qlmanage -r cache
```

| Key | Default | Meaning |
| --- | --- | --- |
| `fontSize` | `14` | text size in points, held to 9–36 |

The file is read once when a previewer starts, so reset Quick Look as above
after a change. A file that is missing or wrong is ignored, and a setting that
is not a number keeps its default. The previewers are sandboxed; an entitlement
in `build-quicklooks.sh` lets them read that one folder and nothing else
outside the file being previewed.

## Why this is needed at all

Most of these files resolve to a perfectly good type that simply has no
previewer attached.

macOS ships a previewer bound to `public.plain-text`, and a file gets it by
*conforming* to that type. But the system already declares `public.yaml`,
`com.microsoft.ini` and `public.toml` itself, and every one of them conforms to
`public.text` — the parent — rather than to `public.plain-text`:

```sh
mdls -name kMDItemContentTypeTree some.yaml   # public.text, no public.plain-text
```

So the type resolves, nothing claims it, and you get an empty preview pane.

Not every Mac declares the INI and TOML types, though: macOS 26.6.2 has
neither, and `.ini`, `.toml`, `.cfg` and `.config` then resolve to `dyn.*`
types that no previewer can claim. So the host app imports `com.microsoft.ini`
and `public.toml` itself. Where something declares them, the import is ignored
(see below); where nothing does, it fills the gap.

The obvious fix does not work. You can ship a bundle carrying
`UTImportedTypeDeclarations` to restate the conformance, but a **declared** type
beats an **imported** one, so the system's version wins and the import is
ignored. You cannot restate the conformance of a type you do not own.

A Quick Look preview extension names the type it handles directly, in
`QLSupportedContentTypes`. Conformance stops mattering, which is what this
project uses. It also works for a type the system already previews — that is how
`JSONPreviewer` takes `.json` over from the built-in one.

The exception is JSONL. Nothing declares it, so the host app declares
`nl.vincentbruijn.jsonl` in its Info.plist, conforming to `public.plain-text`
and deliberately **not** to `public.json` — a JSONL file is not valid JSON, so
nothing else should treat it as one document. The reverse does happen: log
buffers and exports are often JSONL behind a `.json` name, so `JSONPreviewer`
retries as JSONL when the whole-document parse fails and every line parses on
its own.

`.jsonc`, `.json5`, `.sqlite`, `.woff2`, `app.Dockerfile` and a list of developer extensions
(`.go`, `.conf`, `.tf`, …) are undeclared too, so the host app declares them.
Undeclared, they resolve to `dyn.*` types that no previewer can reach.
`.woff2` and `.woff` are declared as plain data, not as `public.font`: Font
Book opens every `public.font`, so it would become their default app.

Dotfiles cannot be declared at all. `.zshrc`, `.gitconfig` and a bare
`Dockerfile` have no extension, and a type can only be matched on extension or
MIME type, never on a filename. They resolve to `public.data`. So
`DotfilePreviewer` claims `public.data` and checks the content: text if the
first 8 KB has no NUL byte and decodes as UTF-8. The filename then picks the
renderer. It also checks for SQLite's 16-byte magic header, so Chrome's
`History` and other extensionless databases get the SQLite preview, and for the
leading bytes of a zip, gzip or tar, so an archive saved without its extension
is listed like one. Anything
else is thrown back, and Quick Look shows its usual icon view. A `dyn.*` type is *not* matched by a `public.data` claim, so
`Dockerfile.prod` and other unlisted extensions still get nothing.

## What gets built

No Xcode project. An app extension is an `Info.plist` plus a binary, and
`swiftc` produces both.

```
~/Applications/DevQuickLook.app
  Contents/Info.plist                    UTImportedTypeDeclarations for jsonl,
                                         jsonc, json5, sqlite, dockerfile, config, source,
                                         xml-text, impex, ear, woff2, woff
  Contents/MacOS/DevQuickLook            host app, does nothing
  Contents/PlugIns/YAMLPreviewer.appex   claims public.yaml
  Contents/PlugIns/INIPreviewer.appex    claims com.microsoft.ini, public.toml
  Contents/PlugIns/JSONPreviewer.appex   claims public.json, jsonc, json5
  Contents/PlugIns/JSONLPreviewer.appex  claims nl.vincentbruijn.jsonl
  Contents/PlugIns/DockerfilePreviewer.appex
                                         claims nl.vincentbruijn.dockerfile
  Contents/PlugIns/DotfilePreviewer.appex
                                         claims public.data, config, source
  Contents/PlugIns/SQLitePreviewer.appex claims nl.vincentbruijn.sqlite
  Contents/PlugIns/PlistPreviewer.appex  claims com.apple.property-list
  Contents/PlugIns/XMLPreviewer.appex    claims public.xml, xml-text
  Contents/PlugIns/ArchivePreviewer.appex
                                         claims zip, java archives, tar, gzip
  Contents/PlugIns/ClassFilePreviewer.appex
                                         claims com.sun.java-class
  Contents/PlugIns/ImpexPreviewer.appex  claims nl.vincentbruijn.impex
  Contents/PlugIns/LogPreviewer.appex    claims com.apple.log
  Contents/PlugIns/FontPreviewer.appex   claims nl.vincentbruijn.woff2, woff
  Contents/PlugIns/MarkdownPreviewer.appex
                                         claims net.daringfireball.markdown
```

The host app exists only because an extension must ship inside an app, and a
UTI must be declared by something LaunchServices knows about. One appex can
claim several types, which is how `.ini` and `.toml` share a previewer. Each
links with `-e _NSExtensionMain` rather than `main` — the one part that is not
plist wiring — and is ad-hoc signed with App Sandbox on, plus read-only access
to `~/.config/quicklooks/`. Nothing declares
`CFBundleDocumentTypes`, so your editor stays the default opener.

| Path | Role |
| --- | --- |
| `build-quicklooks.sh` | builds, signs and installs everything |
| `Sources/App/` | the host app |
| `Sources/Core/PreviewConfig.swift` | reads `~/.config/quicklooks/config.json` |
| `Sources/Core/PreviewStyle.swift` | shared palette and the `t()` append helper |
| `Sources/Core/TextPreviewController.swift` | scrolling monospace view, base class |
| `Sources/Core/TextSource.swift` | reads and decodes a text file once, for every line-based format |
| `Sources/Core/FirstScreen.swift` | asks a renderer for only the first screen, so the panel opens sooner |
| `Sources/Core/ByteReader.swift` | bounds-checked binary reads, and the report header |
| `Sources/Formats/<Format>/` | one folder per format: its renderer and its controller |
| `Sources/Formats/*/*Renderer.swift` | file bytes to attributed string |
| `Sources/Formats/*/*PreviewViewController.swift` | four-line subclass naming its renderer |
| `Sources/Formats/JSON/JSONValue.swift` | order-preserving JSON parser and pretty-printer |
| `Sources/Formats/XML/XMLHighlighter.swift` | XML tokenizer shared by the plist and XML previewers |
| `Sources/Formats/Dotfile/` | text sniffing, and filename → renderer |
| `Sources/Formats/Folder/` | the folder list, built from views instead of text |
| `Tests/` | the test runner, and the recorded output of every sample |
| `Bench/` | times each preview, the samples and a large file of each kind |

Every extension is compiled with the six `Core/` files; the rest it lists
itself in the `EXTENSIONS` array, by path relative to `Sources/`. Formats
reuse each other's renderers, the dotfile previewer most of all, so a folder
groups code by format, not by extension. Adding a format takes a folder with a
renderer and a controller subclass, and one line in the `EXTENSIONS` array.
For an Xcode project instead, make one Quick Look Preview Extension target per
format and copy the plist bodies out of that script.

## The renderers

All share the palette in `PreviewStyle.swift` and read a bounded prefix —
`quicklookd` kills slow previews — noting in the header when output was cut.
Caps are the `render` defaults. Each renderer comments the cases that look like
markup but are not. Rendering runs off the main thread, so a slow file does not
freeze the preview panel.

Quick Look shows its spinner until a previewer says it is ready, so a large
file is rendered twice. First only the first screen, its first 150 lines, is
coloured, and the panel opens with that. Then the whole file is rendered on the
same thread and put in its place. The first screen is the start of the whole
preview, header included: line counts, `truncated` and a log's error count
describe the whole file from the start, so nothing on screen moves when the
rest arrives. Line-based text, JSON, JSONL, logs and XML work this way;
Markdown is parsed, so its first screen is the start of the file parsed on its
own, and a link defined further down shows as a link only once the rest is
there. Archives, databases, class files and fonts are rendered once, and so
is ImpEx: it pads cells and leaves out blank rows, so the first screen could
not tell whether a line further down will be cut.

**Text** is read the same way for every line-based format, by
`TextSource.swift`: at most 4 MB and 5,000 lines. A byte order mark is
honored and dropped, UTF-16 included. A file that is not UTF-8 is read as
Latin-1 and the header says so; the dotfile previewer is stricter and refuses
it, since it also receives every binary without an extension. Windows line ends are folded. A line over 5,000
characters is colored whole and then cut, with a count of what was left out, so
a quote that closes past the cut still closes and a minified bundle stays
fast to lay out.

**JSON and JSONL** share a hand-written parser. `JSONSerialization` returns an
unordered dictionary and pushes numbers through `NSNumber`, turning `1.0` into
`1`. `JSONValue.swift` keeps both order and source text, and one `sortKeys`
flag decides the rest: JSONL sorts so records diff by eye; `.json` keeps its
author's order. Malformed documents report line and column, and still show it.
Numbers follow the JSON grammar, so `01`, `.5` and `1.` are reported too, as is
a `\u` escape without four ASCII hex digits.
JSONC, like `tsconfig.json`, is shown as written, comments kept.

**YAML** and **INI/TOML** highlight rather than parse, so half-written files
degrade one line at a time and keep their layout. INI and TOML share a lexer
but split on inline comments — in INI, `path = C:\tmp ; note` is all value — so
the dialect comes from the extension. A `.config` that starts with `<`, like
.NET's `web.config`, is XML despite its TOML type and gets the XML preview.

**Dockerfile** is highlighted the same way. It follows backslash continuations,
BuildKit heredocs (`RUN <<EOF`), whose bodies are literal, and the
`# escape=` directive.

**Dotfiles** reuse these by name — `.gitconfig` is INI — or get comments and
strings highlighted. Python, SQL, PHP and JavaScript also get their keywords.
Minified JavaScript, with a line over 5,000 characters, gets line breaks after
`;`, `{` and `}` first, like minified XML, with strings, comments and regex
literals left whole; the header says so. Where only a parser could tell a regex
from a division (a slash after `}`, `await`, `yield` or a `for` header's `of`, or at the start of a line, with another slash
further on the line), nothing is guessed: the rest is shown as it is. A `.jsx` file is left as it is, since
a line break inside JSX text would change that text. JSX in a `.js` file is
not recognized: a minifier compiles it away first, so a minified file has none.

**Property lists** are XML, so they are highlighted like markup, with the text
inside `<key>`, `<string>`, `<integer>`, `<real>` and `<date>` coloured by
element. Binary (`bplist00`, which is how most of `~/Library/Preferences` is
stored) and OpenStep plists have no readable source; they are decoded with
`PropertyListSerialization` and shown as XML, which sorts the keys. The header
says when that happened.

**XML** uses the same tokenizer as plists, with attribute names coloured instead
of element text. A
minified document, with a line over 5,000 characters, gets line breaks between
adjacent tags, indented by depth, before the 5,000-line cap applies; the header
says so. SVG, XHTML and other types conform to `public.xml`, but claiming it
does not take them over: SVG still gets Apple's own preview.

**Archives** are listed, never unpacked. A zip keeps its table of contents at
the end of the file, so a 3.7 GB zip64 archive lists as fast as a small one.
An archive with more than 40 entries also gets a size summary per top-level
folder, and the entry list shows the first 1,500 by path; the totals count all. A jar, war or ear also shows its manifest and the Java
version of up to five sampled classes. A tar has no index, so each header is
read and the member data is skipped: a seek for `.tar`, decompress-and-discard
for `.tar.gz`. Like the SQLite counts, that runs under a 2-second budget, and a
listing cut short says how far it got. A plain `.gz` shows the original name,
its size and, if it is text, its first 200 lines. Gzip is read with zlib, which
checks the checksum and carries on into the next member of a file made by
concatenating several. A damaged or truncated archive, a tar that ends inside
a member included, shows what was read and what went wrong. A file that is not an archive
at all is thrown back for the icon view.

**Class files** are shown as the declaration they compile from: modifiers,
supertypes, fields, and method signatures with `throws`, plus the Java version
(major 61 is Java 17). Only the constant pool and member tables are read.
Generics are shown erased, as in plain `javap`, and synthetic members are
counted but not listed. A universal Mach-O binary shares the `0xCAFEBABE` magic
and is told apart by its next field.

**ImpEx** colours header lines (`INSERT_UPDATE Product;code[unique=true]`),
their modifiers, `$macro` definitions and references, `#%` code execution, and
quoted values, including ones that span lines. A header and its rows line up in
columns when the block has at most 1,000 rows and every cell is at most 48
characters. Wider blocks, like translation exports, are left as written. The
preview scrolls sideways instead of wrapping, and a long line is cut like in
any other text file.

**Logs** are read from the end, the last 1 MB and at most 5,000 lines, since
that is where the recent lines are. The first level word on a line (`ERROR`,
`WARN`, `SEVERE`, …) is coloured and counted in the header, and timestamps,
exception names and stack frames are picked out. The Java Service Wrapper
prefix that Hybris console logs carry (`INFO | jvm 1 | main | … |`) is dimmed,
and the level after it is used. A `.log` that is binary shows metadata only.

**Web fonts**, WOFF2 and WOFF, are drawn in their own typeface: the name, the
alphabet, digits and punctuation, a pangram from 12 to 72 points, and the first
2,000 characters the font maps, each with its code point. CoreText unpacks both
formats and nothing is installed. Only characters the font maps are drawn in
it, never borrowed from a system font, so a subset lists what each alphabet row
lacks and an icon font shows its icons with their Private Use Area code points.
A variable font is shown at its default, then each named instance, up to 40,
drawn in itself beside its axis values; a collection lists its fonts the same
way. The copyright, designer and license strings come last. `.ttf` and `.otf`
keep the built-in preview.

**Markdown** is rendered rather than coloured: headings (H1 and H2 with a
dotted rule), bold, italic, strikethrough, links, nested lists, task lists
(`- [ ]` and `- [x]` as boxes), quotes, GitHub tables with their column
alignment, and horizontal rules. Code, inline and fenced, is green monospace on
a light-green background with rounded corners. A fenced block with a language
tag (`swift`, `js`/`ts`, `python`, `go`, `rust`, `java`/`kotlin`, `c`/`cpp`,
`ruby`, `sql`, `sh`, `json`, `yaml`, `css`, `html`, `dockerfile`, `lua`, …)
gets its comments, strings, numbers and keywords coloured by the same shallow
scanner as the dotfile previewer. Foundation's own CommonMark parser does the parsing,
so there is no dependency. YAML front matter is shown at the top as a grey
block, images as their alt text (a preview cannot load them), and raw HTML as
dimmed source. The first 2 MB is shown. Light and dark mode each have their own
colours. Other apps can ship a Markdown previewer too; if one of them wins,
turn it off under System Settings → General → Login Items & Extensions →
Quick Look.

A **Preview | Source** switch in the top-right corner shows the Markdown
source instead: line-numbered and coloured like the other previewers, with
heading markers, emphasis, code spans, links, list and quote markers, tables,
front matter and HTML picked out, and fenced code coloured by its language
tag. Every file opens in Preview.

**Folders** are shown like Finder's list view: icon, name and totals on top,
Name, Date Modified, Size and Kind below, the path at the bottom. Each
subfolder is shown open one level deep and no further; its size is the sum of
the files directly in it, folders below that show "--", and so does an app
or other package: its size would take reading everything inside it. The folder itself is
read before the panel opens, its subfolders in the background, so a folder
whose files iCloud has offloaded still opens at once. A subfolder with more
than 200 items lists the first 200, and the folder itself its first 5,000; a
last row says how many more there are. A folder with more than 100 subfolders
lists fewer of each, 20,000 between them, so the list stays bounded. "Show hidden files" adds dotfiles, dimmed;
`.DS_Store` never shows. Clicking a folder in the path copies its path,
escaped for the shell (`My\ Files`), as dropping it on Terminal does.
Buttons act on mouse down: Quick Look hands an extension a click's mouse up
only with the next event, so a normal button stays pressed until then.

**SQLite** shows the header metadata, then every table with its row count, and
columns, indexes and 10 rows for the first 20. The database is opened
read-only with `immutable=1`, so WAL writes not yet checkpointed are not shown.
Counts use `count(1)`, which a deadline can interrupt, unlike `count(*)`.
The file is treated as untrusted: `trusted_schema` is off, cell sizes are
checked, and a value over 64 MB is reported, not loaded. The storage tables of
an FTS or R-tree table are folded into it only when a virtual table of that
kind and name exists, so an ordinary table named `notes_data` stays listed.

## Tests

```sh
Tests/run.sh             # everything, about a minute
Tests/run.sh --golden    # only compare the samples with Tests/golden
Tests/run.sh --update    # rewrite Tests/golden; review the diff
Tests/run.sh --damaged --seed 7 --iterations 2000
```

The runner compiles the renderers without the view code and renders each file
in a child process, so a renderer that traps fails one test, not the run.
The child runs with a fixed locale and time zone. A wrong option, or an
iteration count below 1, stops the run with exit status 64 before anything is
rendered. `QLTEST_TIME_SCALE=3` triples the time limits of the timed checks;
the workflows set it, because a shared runner is slower than a Mac on a desk.

- **Samples.** Each file in `samples/` is rendered and compared with
  `Tests/golden/<name>.txt`, which records the text and the color of every run.
  After a change that is meant to alter output, run `--update` and read the
  diff.
- **Built files.** Archives, databases and text made by the runner for the
  cases a sample cannot hold: a tar size field that overflows, a truncated
  tar, a gzip of several members, a 512 MB member under a short deadline, a
  5 MB one-line file, a byte order mark, Windows line ends, Latin-1.
- **Damaged copies.** Every sample is damaged 150 times, the same way on each
  run, and must render or be refused within 4 seconds without crashing. A
  failure prints the command that rebuilds the file. `--damaged` runs this
  part and the samples only, with any seed and count, and includes the fonts.
- **Configuration.** A wrong, empty or missing config file gives the defaults,
  and the font size is held to its range.
- **Declared extensions.** Every extension `DotfileRenderer.swift` highlights
  must be in `CONFIG_EXTS` or `SOURCE_EXTS` in `build-quicklooks.sh`.
- **First screen.** Every sample, and files built for the cases at the cut, is
  rendered with a first screen of three lines: the result must be the start
  of the whole preview, colours included, or the whole preview when it fits.

## Speed

```sh
Bench/run.sh                     # the samples and a large file of each kind
Bench/run.sh --runs 9 some.yaml  # any file, median of 9
```

The benchmark drives the real `TextPreviewController` in a window the size of
the panel and prints, in milliseconds: `render`, one full render; `ready`,
until `preparePreviewOfFile` returns, which is when Quick Look swaps its
spinner for the preview; `drawn`, until the panel is drawn; and `complete`,
until the view holds all of the file. The large files are written to
`build/bench-inputs`, the same on every run.

Measured on an M2 Pro with macOS 26.7.3, against 0.1.1, median of 9:

| File | Size | Ready before | Ready now | Drawn before | Drawn now |
| --- | --- | --- | --- | --- | --- |
| `large.json` | 912 KB | 525 ms | 10.7 ms | 535 ms | 18.2 ms |
| `large.md` | 103 KB | 328 ms | 11.7 ms | 328 ms | 11.7 ms |
| `large.xml` | 243 KB | 247 ms | 4.2 ms | 265 ms | 19.4 ms |
| `large.ini` | 182 KB | 204 ms | 4.5 ms | 220 ms | 16.9 ms |
| `large.log` | 1.7 MB | 145 ms | 12.7 ms | 157 ms | 23.0 ms |
| `large.yaml` | 281 KB | 131 ms | 3.1 ms | 143 ms | 13.8 ms |
| `minified.js` | 1.6 MB | 75 ms | 6.7 ms | 86 ms | 14.8 ms |
| `large.js` | 267 KB | 66 ms | 2.8 ms | 80 ms | 14.1 ms |
| `large.py` | 232 KB | 60 ms | 2.2 ms | 73 ms | 12.7 ms |
| `minified.xml` | 40 KB | 58 ms | 2.7 ms | 69 ms | 13.6 ms |
| `large.jsonl` | 404 KB | 27 ms | 1.0 ms | 34 ms | 7.4 ms |

`minified.xml` is one of the samples; the others are the large files. Ready
is 11 to 59 times sooner. Drawn includes AppKit drawing a screen of text, up
to 12 ms that every preview pays, which is also why a sample of a few
kilobytes looks no faster: it was ready in about a millisecond already, and is
now ready in half that. The whole file is in the view sooner too, up to 3 times,
except for large Markdown, which is parsed twice and takes 4% longer.

Most of the gain is the first screen. The rest makes every render faster: a
coloured run is appended without building an attribute dictionary for it,
the JSON parser reads UTF-8 bytes instead of Characters, the log levels are
one pattern instead of four, and lines are split, and minified code converted,
straight from the bytes.

The view controllers and the plists are not covered. Check those by installing
and pressing space on the samples.

## Versioning

The project follows [Semantic Versioning](https://semver.org). The version
lives in the `VERSION` file, and the build writes it into the `Info.plist` of
the app and of every extension. `./build-quicklooks.sh --version` prints it.

While the version is below 1.0.0, a minor bump (0.1.0 → 0.2.0) may change
behavior, such as which file types are claimed or how the config file is read.
A patch bump (0.1.0 → 0.1.1) only fixes bugs.

To release, change `VERSION`, commit, and tag the commit with the same number
prefixed with `v`. Pushing the tag publishes the release; see
[Releases](#releases).

```sh
echo 0.2.0 > VERSION
git commit -am "Release 0.2.0"
git tag -a v0.2.0 -m "v0.2.0"
git push origin main v0.2.0
```

A pre-release such as `0.2.0-rc.1` is accepted in `VERSION`. macOS allows
only three numbers in a bundle version, so the plists then say `0.2.0`.

## Releases

Two GitHub Actions workflows build the app on a macOS runner:

- **Build** (`.github/workflows/build.yml`) runs on every push to `main` and
  on every pull request. It runs the tests, builds a universal app for Apple
  silicon and Intel, packs it, and keeps the packages as a workflow artifact
  for 14 days.
- **Release** (`.github/workflows/release.yml`) runs when a tag `vX.Y.Z` is
  pushed. It stops if the tag differs from `VERSION`. Otherwise it does the
  same build and publishes a GitHub release with `DevQuickLook-X.Y.Z.zip`,
  `DevQuickLook-X.Y.Z.dmg` and `SHA256SUMS.txt`. A tag with a pre-release
  part, such as `v0.2.0-rc.1`, becomes a pre-release. Started by hand from the
  Actions tab, or by a pull request that changes this workflow or `scripts/`,
  it builds the packages without publishing.

The same steps work on a Mac:

```sh
ARCHS="arm64 x86_64" ./build-quicklooks.sh --build-only
scripts/package.sh                 # writes build/dist
```

### Signing and notarization

Without credentials the app gets an ad-hoc signature, and the release notes say
it is not notarized. The Release workflow signs and notarizes once these
repository secrets exist (Settings → Secrets and variables → Actions):

| Secret | Holds |
| --- | --- |
| `MACOS_CERTIFICATE_P12` | A *Developer ID Application* certificate with its private key, exported from Keychain Access as `.p12`, then `base64 -i certificate.p12` |
| `MACOS_CERTIFICATE_PASSWORD` | The password given at that export |
| `NOTARY_KEY_P8` | The contents of an App Store Connect API key file, `AuthKey_XXXXXXXXXX.p8` |
| `NOTARY_KEY_ID` | The key ID of that API key |
| `NOTARY_ISSUER_ID` | The issuer ID shown above the key list |

Both need a paid Apple Developer Program membership. With the two certificate
secrets the build signs with the certificate, the hardened runtime and a
timestamp. With the three notary secrets as well, `scripts/notarize.sh` sends
the app to Apple, waits for the verdict, and staples the ticket to the app
before it is packed.

By hand:

```sh
export CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
ARCHS="arm64 x86_64" ./build-quicklooks.sh --build-only
NOTARY_KEY_PATH=~/AuthKey_XXXXXXXXXX.p8 NOTARY_KEY_ID=XXXXXXXXXX \
  NOTARY_ISSUER_ID=00000000-0000-0000-0000-000000000000 scripts/notarize.sh
scripts/package.sh
```

The signing and notarization steps have not run with real credentials yet.

## Adding an extension

To preview another undeclared extension, add it to `CONFIG_EXTS` or
`SOURCE_EXTS` in `build-quicklooks.sh` and, for highlighting, to
`Sources/Formats/Dotfile/DotfileRenderer.swift`. The tests fail when the
second is done without the first.

An earlier version of this project shipped `install-dev-utis.sh`, which wrote a
stub `~/Applications/DevUTIs.app` declaring types for YAML and JSONL. Its YAML
half never worked, for the reason above, and the host app now declares the
JSONL type itself, so the script is gone. If you still have that app, remove
it:

```sh
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -u ~/Applications/DevUTIs.app
rm -rf ~/Applications/DevUTIs.app
```

## Debugging

```sh
pluginkit -m -p com.apple.quicklook.preview -v | grep devquicklook   # registered?
qlmanage -p some.yaml                     # preview in a window, stderr visible
mdls -name kMDItemContentType some.yaml   # confirm the UTI resolved
qlmanage -r && qlmanage -r cache          # previews are cached per file
log stream --predicate 'process == "quicklookd" OR process == "QuickLookUIService"'
```

A `dyn.ah62d4rv4…` content type means LaunchServices has not picked up a
declaration. Re-run `lsregister -f`, then log out and back in — it caches
aggressively and does not always win on the first try.

---

MIT licensed — see [LICENSE](LICENSE).

© 2026 Vincent Bruijn
