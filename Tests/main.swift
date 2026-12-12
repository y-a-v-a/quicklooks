//
// Test runner for the renderers. Built and started by Tests/run.sh.
//
//   qltest                 run everything
//   qltest --update        rewrite Tests/golden from the current output
//   qltest --golden        only compare the samples with Tests/golden
//   qltest --damaged [--seed <n>] [--iterations <n>]
//                          only the damaged copies, fonts included
//
// A wrong option, or an iteration count below 1, ends with exit status 64
// before anything is rendered.
//   qltest render <kind> <file>
//   qltest mutate <file> <seed> <iteration> <out>
//
// Every render happens in a child process, so a renderer that traps fails one
// test and not the run. The child is started with a fixed locale and time
// zone, which keeps the golden files the same on every machine.
//
import AppKit
import Compression
import SQLite3
import zlib
import UniformTypeIdentifiers

// MARK: - what each previewer does with a file

enum Kind: String {
    case yaml, ini, json, jsonl, dockerfile, dotfile, sqlite, plist, xml, archive, classfile, impex, log, font
    case markdown, markdownSource
    case archiveQuick

    /// The previewer macOS routes a file to, by the types build-quicklooks.sh claims.
    static func of(_ url: URL) -> Kind {
        switch url.pathExtension.lowercased() {
        case "yaml", "yml": return .yaml
        case "ini", "cfg", "config", "toml": return .ini
        case "json", "jsonc", "json5": return .json
        case "jsonl", "ndjson": return .jsonl
        case "dockerfile", "containerfile": return .dockerfile
        case "sqlite", "sqlite3", "db": return .sqlite
        case "plist": return .plist
        case "xml", "xsd", "pom": return .xml
        case "zip", "jar", "war", "ear", "tar", "tgz", "gz": return .archive
        case "class": return .classfile
        case "impex": return .impex
        case "log": return .log
        case "woff", "woff2": return .font
        case "md", "markdown": return .markdown
        default: return .dotfile
        }
    }

    func render(_ url: URL) throws -> NSAttributedString {
        switch self {
        case .yaml: return try YAMLRenderer.render(url: url)
        case .ini: return try ConfigRenderer.render(url: url)
        case .json: return try JSONRenderer.render(url: url)
        case .jsonl: return try JSONLRenderer.render(url: url)
        case .dockerfile: return try DockerfileRenderer.render(url: url)
        case .dotfile: return try DotfileRenderer.render(url: url)
        case .sqlite: return try SQLiteRenderer.render(url: url)
        case .plist: return try PlistRenderer.render(url: url)
        case .xml: return try XMLRenderer.render(url: url)
        case .archive: return try ArchiveRenderer.render(url: url)
        case .archiveQuick: return try ArchiveRenderer.render(url: url, budget: 0.02)
        case .classfile: return try ClassFileRenderer.render(url: url)
        case .impex: return try ImpexRenderer.render(url: url)
        case .log: return try LogRenderer.render(url: url)
        case .font: return try FontRenderer.render(url: url)
        case .markdown: return try MarkdownRenderer.render(url: url)
        case .markdownSource: return try MarkdownSourceRenderer.render(url: url)
        }
    }
}

/// One line per attribute run: `[colour] text`. A `*` marks bold and `~` a
/// font that is not the preview's monospace.
func dump(_ text: NSAttributedString) -> String {
    let colors: [(NSColor, String)] = [
        (PreviewStyle.key, "key"), (PreviewStyle.string, "string"), (PreviewStyle.number, "number"),
        (PreviewStyle.literal, "literal"), (PreviewStyle.tag, "tag"), (PreviewStyle.comment, "comment"),
        (PreviewStyle.plain, "plain"), (PreviewStyle.punct, "punct"), (PreviewStyle.dim, "dim")
    ]
    var lines: [String] = []
    text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
        let color = (attributes[.foregroundColor] as? NSColor).flatMap { c in colors.first { $0.0 == c }?.1 } ?? "?"
        let font = attributes[.font] as? NSFont
        let mark = font == PreviewStyle.mono ? "" : font == PreviewStyle.monoBold ? "*" : "~"
        let run = (text.string as NSString).substring(with: range)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
        lines.append("[\(color)\(mark)] \(run)")
    }
    return lines.joined(separator: "\n") + "\n"
}

// MARK: - mutations

struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { n <= 0 ? 0 : Int(next() % UInt64(n)) }
}

/// The `iteration`th damaged copy of `original`. Each one depends only on
/// the seed and its own number, so a failure can be rebuilt on its own.
func mutate(_ original: [UInt8], seed: UInt64, iteration: Int) -> [UInt8] {
    var rng = SplitMix64(state: seed &+ UInt64(iteration) &* 0x1000_0000_01B3)
    var bytes = original
    guard !bytes.isEmpty else { return bytes }
    for _ in 0...rng.below(3) {
        guard !bytes.isEmpty else { break }
        switch rng.below(20) {
        case 0..<4:
            bytes.removeLast(bytes.count - rng.below(bytes.count))
        case 4..<12:
            for _ in 0...rng.below(8) { bytes[rng.below(bytes.count)] = UInt8(truncatingIfNeeded: rng.next()) }
        case 12..<16:
            let at = rng.below(bytes.count)
            let fill: UInt8 = [0x00, 0xFF, 0x7F, 0x80][rng.below(4)]
            for i in at..<min(at + [1, 2, 4, 8, 12][rng.below(5)], bytes.count) { bytes[i] = fill }
        case 16..<18:
            let at = rng.below(bytes.count)
            bytes.removeSubrange(at..<min(at + 1 + rng.below(64), bytes.count))
        default:
            let at = rng.below(bytes.count)
            let slice = Array(bytes[at..<min(at + 1 + rng.below(64), bytes.count)])
            bytes.insert(contentsOf: slice, at: rng.below(bytes.count))
        }
    }
    return bytes
}

// MARK: - child commands

let arguments = CommandLine.arguments

if arguments.count >= 4, arguments[1] == "render", let kind = Kind(rawValue: arguments[2]) {
    do {
        let start = CFAbsoluteTimeGetCurrent()
        let rendered = try kind.render(URL(fileURLWithPath: arguments[3]))
        FileHandle.standardError.write(Data("\(CFAbsoluteTimeGetCurrent() - start)".utf8))
        print(dump(rendered), terminator: "")
        exit(0)
    } catch {
        print("THREW: \(type(of: error))")
        exit(3)
    }
}

if arguments.count >= 6, arguments[1] == "mutate" {
    let original = [UInt8](try Data(contentsOf: URL(fileURLWithPath: arguments[2])))
    let damaged = mutate(original, seed: UInt64(arguments[3])!, iteration: Int(arguments[4])!)
    try Data(damaged).write(to: URL(fileURLWithPath: arguments[5]))
    exit(0)
}

if arguments.count >= 7, arguments[1] == "fuzz", let kind = Kind(rawValue: arguments[2]) {
    let source = URL(fileURLWithPath: arguments[3])
    let original = [UInt8](try Data(contentsOf: source))
    let target = URL(fileURLWithPath: arguments[6]).appendingPathComponent(source.lastPathComponent)
    for iteration in 0..<Int(arguments[5])! {
        print(iteration)
        fflush(stdout)
        try Data(mutate(original, seed: UInt64(arguments[4])!, iteration: iteration)).write(to: target)
        let start = CFAbsoluteTimeGetCurrent()
        _ = try? kind.render(target)
        if CFAbsoluteTimeGetCurrent() - start > 4 {
            print("SLOW")
            exit(4)
        }
    }
    exit(0)
}

// MARK: - running children

struct Outcome {
    var status: Int32
    var crashed: Bool
    var timedOut: Bool
    var output: String
    /// Wall time of the child. `renderSeconds` is the renderer alone, which
    /// is what a time limit is about; printing a large result takes longer.
    var seconds: Double
    var renderSeconds: Double?

    var threw: Bool { !crashed && status == 3 }
    var rendered: Bool { !crashed && !timedOut && status == 0 }
    var summary: String {
        if timedOut { return "timed out after \(String(format: "%.1f", seconds)) s" }
        if crashed { return "crashed with signal \(status)" }
        if status == 3 { return output.trimmingCharacters(in: .whitespacesAndNewlines) }
        return "rendered in \(String(format: "%.2f", renderSeconds ?? seconds)) s"
    }
}

let executable = URL(fileURLWithPath: arguments[0]).standardizedFileURL

func child(_ childArguments: [String], timeout: Double = 30) -> Outcome {
    let process = Process()
    process.executableURL = executable
    process.arguments = childArguments + ["-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
    process.environment = ["TZ": "UTC", "PATH": "/usr/bin:/bin"]
    let pipe = Pipe()
    process.standardOutput = pipe
    let errors = Pipe()
    process.standardError = errors

    let start = CFAbsoluteTimeGetCurrent()
    var timedOut = false
    do { try process.run() } catch {
        return Outcome(status: -1, crashed: true, timedOut: false, output: "could not start: \(error)", seconds: 0,
                       renderSeconds: nil)
    }
    let watchdog = DispatchWorkItem {
        timedOut = true
        process.terminate()
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
    var reported = Data()
    let reading = DispatchGroup()
    DispatchQueue.global().async(group: reading) { reported = errors.fileHandleForReading.readDataToEndOfFile() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    reading.wait()
    watchdog.cancel()
    return Outcome(status: process.terminationStatus,
                   crashed: process.terminationReason == .uncaughtSignal && !timedOut,
                   timedOut: timedOut, output: String(decoding: data, as: UTF8.self),
                   seconds: CFAbsoluteTimeGetCurrent() - start,
                   renderSeconds: Double(String(decoding: reported, as: UTF8.self)))
}

func render(_ kind: Kind, _ url: URL, timeout: Double = 30) -> Outcome {
    child(["render", kind.rawValue, url.path], timeout: timeout)
}

// MARK: - bookkeeping

var passed = 0
var failures: [String] = []

func expect(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    if condition {
        passed += 1
    } else {
        let text = detail()
        failures.append(text.isEmpty ? name : "\(name)\n      \(text)")
        print("  FAIL  \(name)")
    }
}

/// The text of a dump without its colour labels, for `contains` checks that
/// should not care how a line was split into runs.
func plain(_ dump: String) -> String {
    var text = ""
    for line in dump.split(separator: "\n") {
        guard let close = line.firstIndex(of: "]") else { continue }
        var escaped = false
        for ch in line[close...].dropFirst(2) {
            if escaped {
                text.append(ch == "n" ? "\n" : ch == "r" ? "\r" : ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                text.append(ch)
            }
        }
    }
    return text
}

func brief(_ text: String) -> String {
    String(text.prefix(240)).replacingOccurrences(of: "\n", with: "\u{23CE}")
}

/// QLTEST_TIME_SCALE stretches every `within` limit, for a slower shared machine.
let timeScale = max(1, Double(ProcessInfo.processInfo.environment["QLTEST_TIME_SCALE"] ?? "") ?? 1)

func expectRendered(_ name: String, _ outcome: Outcome, contains: [String] = [], lacks: [String] = [],
                    within seconds: Double? = nil) {
    guard outcome.rendered else { return expect(name, false, outcome.summary) }
    let text = plain(outcome.output)
    for needle in contains {
        expect("\(name): shows \"\(needle)\"", text.contains(needle), brief(text))
    }
    for needle in lacks {
        expect("\(name): does not show \"\(needle)\"", !text.contains(needle), brief(text))
    }
    if let seconds {
        let took = outcome.renderSeconds ?? outcome.seconds
        expect("\(name): within \(seconds) s", took <= seconds * timeScale, "took \(String(format: "%.2f", took)) s")
    }
    if contains.isEmpty, lacks.isEmpty, seconds == nil { expect(name, true) }
}

func expectRun(_ name: String, _ outcome: Outcome, _ run: String) {
    expect("\(name): has run \(run)", outcome.output.split(separator: "\n").contains(Substring(run)), brief(plain(outcome.output)))
}

// MARK: - fixtures

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let samples = root.appendingPathComponent("samples")
let golden = root.appendingPathComponent("Tests/golden")
let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("qltest-\(getpid())")
try? FileManager.default.removeItem(at: scratch)
try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: scratch) }

@discardableResult
func fixture(_ name: String, _ bytes: [UInt8]) -> URL {
    let url = scratch.appendingPathComponent(name)
    try! Data(bytes).write(to: url)
    return url
}

func fixture(_ name: String, _ text: String) -> URL { fixture(name, Array(text.utf8)) }

func octal(_ n: Int) -> [UInt8] { Array(String(format: "%011o", n).utf8) + [0] }

func tarHeader(_ name: String, size: [UInt8], type: Character = "0") -> [UInt8] {
    var b = [UInt8](repeating: 0, count: 512)
    func put(_ s: String, _ at: Int) { for (i, x) in s.utf8.enumerated() { b[at + i] = x } }
    put(name, 0)
    put("0000644\0", 100)
    put("0000000\0", 108)
    put("0000000\0", 116)
    b.replaceSubrange(124..<136, with: size)
    put("00000000000\0", 136)
    for i in 148..<156 { b[i] = 32 }
    b[156] = type.asciiValue!
    put("ustar\0" + "00", 257)
    put(String(format: "%06o", b.reduce(0) { $0 + Int($1) }) + "\0 ", 148)
    return b
}

func tarMember(_ name: String, _ content: [UInt8]) -> [UInt8] {
    tarHeader(name, size: octal(content.count)) + content
        + [UInt8](repeating: 0, count: (512 - content.count % 512) % 512)
}

let tarEnd = [UInt8](repeating: 0, count: 1024)

/// Writes a gzip member a chunk at a time, so a test can make an archive far
/// bigger unpacked than anything it keeps in memory.
final class GzipWriter {
    private let handle: FileHandle
    private let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 16)
    private var length: UInt32 = 0
    private var checksum: UInt = 0

    init(_ handle: FileHandle) {
        self.handle = handle
        handle.write(Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3]))
        compression_stream_init(stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB)
    }

    func write(_ bytes: [UInt8], last: Bool = false) {
        length &+= UInt32(truncatingIfNeeded: bytes.count)
        bytes.withUnsafeBufferPointer { source in
            checksum = crc32(checksum, source.baseAddress, UInt32(bytes.count))
            stream.pointee.src_ptr = source.baseAddress ?? UnsafePointer(buffer)
            stream.pointee.src_size = bytes.count
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = 1 << 16
                let status = compression_stream_process(stream, last ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                handle.write(Data(bytes: buffer, count: (1 << 16) - stream.pointee.dst_size))
                if status != COMPRESSION_STATUS_OK { break }
                if !last, stream.pointee.src_size == 0 { break }
            }
        }
    }

    func finish() {
        write([], last: true)
        compression_stream_destroy(stream)
        stream.deallocate()
        buffer.deallocate()
        handle.write(Data(le(UInt64(checksum), 4) + le(UInt64(length), 4)))
    }
}

func gzipFixture(_ name: String, members: [[[UInt8]]]) -> URL {
    let url = scratch.appendingPathComponent(name)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try! FileHandle(forWritingTo: url)
    for chunks in members {
        let writer = GzipWriter(handle)
        for chunk in chunks { writer.write(chunk) }
        writer.finish()
    }
    try! handle.close()
    return url
}

func le(_ value: UInt64, _ width: Int) -> [UInt8] {
    (0..<width).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
}

/// A stored-only zip. `declaredCount` and `beforeEnd` let a test lie in the
/// end record or put a zip64 locator in front of it.
func zipFixture(_ name: String, entries: [(name: String, data: [UInt8])], declaredCount: Int? = nil,
                beforeEnd: [UInt8] = [], withEnd: Bool = true) -> URL {
    var body: [UInt8] = []
    var directory: [UInt8] = []
    for entry in entries {
        let offset = body.count
        let size = UInt64(entry.data.count)
        let nameBytes = Array(entry.name.utf8)
        body += le(0x0403_4B50, 4) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0x21, 2) + le(0, 4)
        body += le(size, 4) + le(size, 4) + le(UInt64(nameBytes.count), 2) + le(0, 2) + nameBytes + entry.data
        directory += le(0x0201_4B50, 4) + le(20, 2) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0x21, 2)
        directory += le(0, 4) + le(size, 4) + le(size, 4) + le(UInt64(nameBytes.count), 2) + le(0, 2) + le(0, 2)
        directory += le(0, 2) + le(0, 2) + le(0, 4) + le(UInt64(offset), 4) + nameBytes
    }
    let count = UInt64(declaredCount ?? entries.count)
    var bytes = body
    if withEnd {
        bytes += directory + beforeEnd
        bytes += le(0x0605_4B50, 4) + le(0, 2) + le(0, 2) + le(count, 2) + le(count, 2)
        bytes += le(UInt64(directory.count), 4) + le(UInt64(body.count), 4) + le(0, 2)
    }
    return fixture(name, bytes)
}

func sqliteFixture(_ name: String, _ sql: String) -> URL {
    let url = scratch.appendingPathComponent(name)
    var db: OpaquePointer?
    precondition(sqlite3_open(url.path, &db) == SQLITE_OK)
    var message: UnsafeMutablePointer<CChar>?
    if sqlite3_exec(db, sql, nil, nil, &message) != SQLITE_OK {
        fatalError("fixture \(name): \(message.map { String(cString: $0) } ?? "?")")
    }
    sqlite3_close(db)
    return url
}

// MARK: - golden files

/// Every option is checked before the first child starts, so a mistyped run
/// stops with exit status 64 and never reports checks it did not make.
struct Options {
    var update = false
    var onlyGolden = false
    var onlyDamaged = false
    var seed: UInt64 = 20260101
    var iterations = 150

    static let usage = """
        usage: qltest [--golden | --update | --damaged] [--seed <n>] [--iterations <n>]
          --seed        a whole number, 0 or more
          --iterations  damaged copies of each sample, 1 or more
        """

    struct Invalid: Error { let reason: String }

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        func value(of name: String) throws -> String {
            guard let value = rest.popFirst() else { throw Invalid(reason: "\(name) needs a value") }
            return value
        }
        while let argument = rest.popFirst() {
            switch argument {
            case "--update": update = true
            case "--golden": onlyGolden = true
            case "--damaged": onlyDamaged = true
            case "--seed":
                let text = try value(of: argument)
                guard let number = UInt64(text) else { throw Invalid(reason: "--seed \(text) is not a whole number") }
                seed = number
            case "--iterations":
                let text = try value(of: argument)
                guard let number = Int(text), number > 0 else {
                    throw Invalid(reason: "--iterations \(text) is not a number above 0")
                }
                iterations = number
            case "-AppleLocale", "-AppleLanguages":
                _ = try value(of: argument)
            default:
                throw Invalid(reason: "unknown argument \(argument)")
            }
        }
        if [update, onlyGolden, onlyDamaged].filter({ $0 }).count > 1 {
            throw Invalid(reason: "--golden, --update and --damaged do not go together")
        }
    }
}

let options: Options
do {
    options = try Options(Array(arguments.dropFirst()))
} catch let invalid as Options.Invalid {
    FileHandle.standardError.write(Data("qltest: \(invalid.reason)\n\(Options.usage)\n".utf8))
    exit(64)
}
let update = options.update
let onlyGolden = options.onlyGolden
let onlyDamaged = options.onlyDamaged
let seed = options.seed
let iterations = options.iterations

print("Samples against Tests/golden")
let skipped: Set<String> = ["README.md", ".DS_Store"]
let sampleFiles = try FileManager.default.contentsOfDirectory(at: samples, includingPropertiesForKeys: nil)
    .filter { !skipped.contains($0.lastPathComponent) && Kind.of($0) != .font }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }

for sample in sampleFiles {
    let name = sample.lastPathComponent
    let outcome = render(Kind.of(sample), sample)
    guard outcome.rendered || outcome.threw else {
        expect("sample \(name)", false, outcome.summary)
        continue
    }
    let expected = golden.appendingPathComponent(name + ".txt")
    if update {
        try FileManager.default.createDirectory(at: golden, withIntermediateDirectories: true)
        try outcome.output.write(to: expected, atomically: true, encoding: .utf8)
        continue
    }
    guard let wanted = try? String(contentsOf: expected, encoding: .utf8) else {
        expect("sample \(name)", false, "no golden file; run Tests/run.sh --update and review it")
        continue
    }
    if wanted == outcome.output {
        expect("sample \(name)", true)
    } else {
        let actual = scratch.appendingPathComponent(name + ".actual.txt")
        try outcome.output.write(to: actual, atomically: true, encoding: .utf8)
        let diff = Process()
        diff.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
        diff.arguments = ["-u", expected.path, actual.path]
        let pipe = Pipe()
        diff.standardOutput = pipe
        try diff.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        diff.waitUntilExit()
        expect("sample \(name)", false, text.split(separator: "\n").prefix(40).joined(separator: "\n      "))
    }
}
if update {
    print("Rewrote \(sampleFiles.count) golden files. Review the diff before committing.")
    exit(0)
}

if !onlyGolden {
if !onlyDamaged {

// MARK: - options

print("Options")

for wrong in [["--damaged", "--iterations", "0"], ["--damaged", "--iterations", "-5"], ["--iterations", "many"],
              ["--iterations"], ["--seed", "-1"], ["--seed", "x"], ["--seed"], ["--golden", "--damaged"],
              ["--nonsense"], ["render", "nonsense", "file"]] {
    let outcome = child(wrong)
    expect("qltest \(wrong.joined(separator: " ")) is a usage error",
           !outcome.crashed && !outcome.timedOut && outcome.status == 64
               && !outcome.output.contains("checks passed") && !outcome.output.contains("Damaged copies"),
           "status \(outcome.status), output: \(outcome.output.prefix(200))")
}

// MARK: - configuration

print("Configuration")

func config(_ json: String) -> PreviewConfig { PreviewConfig.parse(Data(json.utf8)) }
expect("no config file gives the defaults",
       PreviewConfig.load(from: scratch.appendingPathComponent("missing.json")) == PreviewConfig())
expect("config font size is read", config("{\"fontSize\": 16}").fontSize == 16)
expect("config font size may have a fraction", config("{\"fontSize\": 13.5}").fontSize == 13.5)
expect("config font size is held to 9...36",
       config("{\"fontSize\": 2}").fontSize == 9 && config("{\"fontSize\": 400}").fontSize == 36)
for wrong in ["", "not json", "[16]", "{\"fontSize\": \"16\"}", "{\"fontSize\": true}", "{\"fontSize\": null}",
              "{\"other\": 1}"] {
    expect("config \(wrong.isEmpty ? "that is empty" : wrong) gives the defaults", config(wrong) == PreviewConfig())
}

// MARK: - copied folder paths

print("Copied folder paths")

/// What a shell makes of the escaped path: one argument, or more.
func shellArguments(_ escaped: String, shell path: String = "/bin/sh") -> [String] {
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: path)
    shell.arguments = ["-c", "for a in " + escaped + "; do printf '%s\\0' \"$a\"; done"]
    let pipe = Pipe()
    shell.standardOutput = pipe
    shell.standardError = FileHandle.nullDevice
    do { try shell.run() } catch { return ["could not run \(path): \(error)"] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    shell.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
        .dropLast().map(String.init)
}
expect("a plain path is copied as Terminal does", CopyPathControl.shellEscaped("/Users/me/My Files") == "/Users/me/My\\ Files")
for path in ["/Users/me/My Files", "/tmp/it's (1) $HOME `x` *", "/tmp/x\npwd", "/tmp/x\r\npwd", "/tmp/a\tb\u{7F}'c'",
             "/tmp/caf\u{E9} \u{1F600}", "/tmp/a \u{301}b", "/tmp/x;\u{200D}pwd", "/tmp/a'\u{200D}b c'\u{200D}",
             "/tmp/*\u{FE0F}\u{20E3}", "/tmp/a`\u{301}", "/tmp/a>\u{200D}b", "/tmp/a'\u{301}\nb",
             "/tmp/!x", "/tmp/~x", "/tmp/a\\b", "/tmp/$(pwd)", "/tmp/-x", "/tmp/x\rpwd", "/tmp/a\u{2028}b",
             "/tmp/\u{1B}[31mred", "/tmp/a\u{85}b", "/tmp/{a,b}", "/tmp/#x", "/tmp/a\\\nb", "/tmp/a'\\''b"] {
    for shell in ["/bin/sh", "/bin/zsh"] {
        let arguments = shellArguments(CopyPathControl.shellEscaped(path), shell: shell)
        expect("\(shell) reads \(path.debugDescription) back as one path", arguments == [path], arguments.debugDescription)
    }
}

// MARK: - folder listing

print("Folder listing")

let crowded = scratch.appendingPathComponent("crowded", isDirectory: true)
try? FileManager.default.createDirectory(at: crowded.appendingPathComponent("sub"), withIntermediateDirectories: true)
for n in 0..<30 {
    FileManager.default.createFile(atPath: crowded.appendingPathComponent("sub/\(n < 20 ? "." : "")f\(100 + n)").path,
                                   contents: Data(count: 10))
}
FileManager.default.createFile(atPath: crowded.appendingPathComponent("top.txt").path, contents: Data(count: 7))
if let listing = try? FolderListing.read(crowded, cap: 5) {
    expect("a folder listing counts its items and files", listing.count == 2 && listing.size == 7, "\(listing.count) \(listing.size)")
    var opened = listing
    opened.items = listing.items.map { $0.isFolder ? $0.opened(cap: 5) : $0 }
    let sub = opened.items.first { $0.name == "sub" }
    expect("a long subfolder keeps a few items and counts them all",
           sub?.children.count == 10 && sub?.childCount == 30 && sub?.visibleChildCount == 10 && sub?.size == 300,
           "\(String(describing: sub?.children.map { $0.name })) \(String(describing: sub?.size))")
    func names(_ rows: [FolderRow]) -> [String] {
        rows.map {
            switch $0 {
            case .item(let item, let depth): return String(repeating: " ", count: depth) + item.name
            case .more(let count, let depth): return String(repeating: " ", count: depth) + "+\(count)"
            }
        }
    }
    expect("a long subfolder shows its first visible items and how many more",
           names(FolderRow.rows(opened, showHidden: false, cap: 5)) == ["sub", " f120", " f121", " f122", " f123", " f124", " +5", "top.txt"],
           "\(names(FolderRow.rows(opened, showHidden: false, cap: 5)))")
    expect("with hidden files on it shows the first of all items",
           names(FolderRow.rows(opened, showHidden: true, cap: 5)) == ["sub", " .f100", " .f101", " .f102", " .f103", " .f104", " +25", "top.txt"],
           "\(names(FolderRow.rows(opened, showHidden: true, cap: 5)))")
    expect("a long folder is cut at the top level too",
           names(FolderRow.rows(listing, showHidden: false, topCap: 1)) == ["sub", "+1"],
           "\(names(FolderRow.rows(listing, showHidden: false, topCap: 1)))")
    let stopped = StopFlag()
    stopped.set()
    expect("up to 100 subfolders list 200 items each", FolderListing.childCap(subfolders: 0) == 200 && FolderListing.childCap(subfolders: 100) == 200)
    expect("more subfolders share the budget", FolderListing.childCap(subfolders: 1000) == 20 && FolderListing.childCap(subfolders: 1_000_000) == 1)
    var shared = opened
    shared.childCap = 5
    expect("rows follow the cap the subfolders were opened with",
           names(FolderRow.rows(shared, showHidden: true)) == names(FolderRow.rows(opened, showHidden: true, cap: 5)))
    expect("a stopped read leaves the subfolder unread", listing.items.first { $0.isFolder }?.opened(stop: stopped).children.isEmpty == true)
} else {
    expect("a folder can be listed", false)
}

/// What `FolderListing.read` should give, the plain way: sort everything,
/// then keep the first `cap` of all and the first `cap` of the visible.
func referenceListing(_ url: URL, cap: Int) -> (names: [String], all: [String], visible: [String], size: Int64) {
    let entries = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.lastPathComponent != ".DS_Store" }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    var names: [String] = [], all: [String] = [], visible: [String] = [], size: Int64 = 0
    for entry in entries {
        let v = try? entry.resourceValues(forKeys: [.isHiddenKey, .isDirectoryKey, .fileSizeKey])
        let name = entry.lastPathComponent
        all.append(name)
        if v?.isHidden != true { visible.append(name) }
        if v?.isDirectory != true { size += Int64(v?.fileSize ?? 0) }
        if all.count <= cap || (v?.isHidden != true && visible.count <= cap) { names.append(name) }
    }
    return (names, all, visible, size)
}

let many = scratch.appendingPathComponent("many", isDirectory: true)
for dir in ["dir1", "dir12", ".dir3"] {
    try? FileManager.default.createDirectory(at: many.appendingPathComponent(dir), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: many.appendingPathComponent("\(dir)/inside").path, contents: Data(count: 99))
}
for n in [7, 31, 2, 40, 11, 1, 25, 10, 3, 19, 36, 5, 22, 14, 9, 28, 33, 17, 4, 38, 12, 6, 26, 20, 8, 35, 15, 30, 13, 24] {
    FileManager.default.createFile(atPath: many.appendingPathComponent("file\(n)").path, contents: Data(count: n))
    if n % 3 == 0 {
        var flagged = many.appendingPathComponent("file\(n)x")
        FileManager.default.createFile(atPath: flagged.path, contents: Data(count: 1000))
        var values = URLResourceValues()
        values.isHidden = true
        try? flagged.setResourceValues(values)
    }
    if n % 4 == 0 { FileManager.default.createFile(atPath: many.appendingPathComponent(".dot\(n)").path, contents: Data(count: 100)) }
}
FileManager.default.createFile(atPath: many.appendingPathComponent(".DS_Store").path, contents: Data(count: 5000))
let everything = referenceListing(many, cap: .max)
expect("the listing fixture has hidden items among the visible ones",
       everything.all.count == 50 && everything.visible.count == 32 && everything.all.first != everything.visible.first,
       "\(everything.all.count) \(everything.visible.count)")
for cap in [0, 1, 2, 3, 5, 8, 13, 32, 50, 1000, .max] {
    let expected = referenceListing(many, cap: cap)
    guard let listing = try? FolderListing.read(many, cap: cap) else {
        expect("a folder can be listed with cap \(cap)", false)
        continue
    }
    expect("cap \(cap): keeps the first of all items and of the visible ones, by name",
           listing.items.map(\.name) == expected.names, "\(listing.items.map(\.name)) != \(expected.names)")
    expect("cap \(cap): counts and sizes everything but .DS_Store",
           listing.count == expected.all.count && listing.visibleCount == expected.visible.count && listing.size == expected.size,
           "\(listing.count) \(listing.visibleCount) \(listing.size), expected \(expected.all.count) \(expected.visible.count) \(expected.size)")
    for showHidden in [false, true] {
        let shown = showHidden ? expected.all : expected.visible
        let rows = FolderRow.rows(listing, showHidden: showHidden, topCap: cap).map { row -> String in
            switch row {
            case .item(let item, _): return item.name
            case .more(let count, _): return "+\(count)"
            }
        }
        let expectedRows = Array(shown.prefix(cap)) + (shown.count > cap ? ["+\(shown.count - cap)"] : [])
        expect("cap \(cap), hidden files \(showHidden ? "on" : "off"): lists the first items and how many more",
               rows == expectedRows, "\(rows) != \(expectedRows)")
    }
}

let stopped = StopFlag()
stopped.set()
for cap in [0, 5] {
    do {
        _ = try FolderListing.read(many, cap: cap, stop: stopped)
        expect("a stopped read with cap \(cap) throws", false)
    } catch {
        expect("a stopped read with cap \(cap) throws CancellationError", error is CancellationError, "\(error)")
    }
}

let missing = scratch.appendingPathComponent("no such folder", isDirectory: true)
expect("a folder that is not there throws", (try? FolderListing.read(missing, cap: 5)) == nil)
let locked = scratch.appendingPathComponent("locked", isDirectory: true)
try? FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
FileManager.default.createFile(atPath: locked.appendingPathComponent("secret").path, contents: Data(count: 1))
try? FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
expect("an unreadable folder throws", (try? FolderListing.read(locked, cap: 5)) == nil)
let lockedRow = FolderItem(url: locked).opened()
expect("an unreadable subfolder keeps its row and says why", lockedRow.problem != nil && lockedRow.children.isEmpty,
       String(describing: lockedRow.problem))
try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)

let huge = scratch.appendingPathComponent("huge", isDirectory: true)
try? FileManager.default.createDirectory(at: huge, withIntermediateDirectories: true)
for n in 0..<300 {
    let file = huge.appendingPathComponent("sparse\(n)")
    FileManager.default.createFile(atPath: file.path, contents: nil)
    try? FileHandle(forWritingTo: file).truncate(atOffset: (1 << 55) - 1)
}
expect("sizes past Int64.max stop at Int64.max", (try? FolderListing.read(huge, cap: 5))?.size == .max,
       String(describing: (try? FolderListing.read(huge, cap: 5))?.size))

// MARK: - declared extensions

print("Declared extensions")

let buildScript = try String(contentsOf: root.appendingPathComponent("build-quicklooks.sh"), encoding: .utf8)
func declared(_ variable: String) -> [String] {
    guard let start = buildScript.range(of: "\n\(variable)=\""),
          let end = buildScript.range(of: "\"", range: start.upperBound..<buildScript.endIndex) else { return [] }
    return buildScript[start.upperBound..<end.lowerBound].split(whereSeparator: \.isWhitespace).map(String.init)
}
let declaredExtensions = declared("CONFIG_EXTS") + declared("SOURCE_EXTS")
expect("build-quicklooks.sh lists extensions", declaredExtensions.count > 50, "found \(declaredExtensions.count)")
let claimedTypes: Set<String> = {
    guard let line = buildScript.split(separator: "\n").first(where: { $0.contains("\"DotfilePreviewer:") }) else { return [] }
    return Set(line.split(separator: ":")[2].split(separator: ",").map(String.init))
}()
expect("build-quicklooks.sh lists the types of DotfilePreviewer", claimedTypes.contains("public.data"))
let undeclared = DotfileRenderer.mappedExtensions.subtracting(declaredExtensions).sorted().filter { ext in
    guard let type = UTType(filenameExtension: ext), type.isDeclared else { return true }
    return !claimedTypes.contains(type.identifier)
}
expect("every highlighted extension reaches DotfilePreviewer", undeclared.isEmpty,
       "in DotfileRenderer, but not in CONFIG_EXTS or SOURCE_EXTS and not of a type DotfilePreviewer claims: "
       + undeclared.joined(separator: " "))
let repeated = Dictionary(grouping: declaredExtensions, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
expect("no extension is declared twice", repeated.isEmpty, repeated.joined(separator: " "))

// MARK: - archives

print("Archives")

expectRendered("tar with an all-ones base-256 size",
               render(.archive, fixture("overflow.tar",
                                        tarHeader("evil.bin", size: [UInt8](repeating: 0xFF, count: 12)) + tarEnd)),
               contains: ["damaged or truncated"])

expectRendered("tar with a 2^63 size",
               render(.archive, fixture("hugeseek.tar",
                                        tarHeader("big.bin", size: [0x80, 0, 0, 0, 0x80, 0, 0, 0, 0, 0, 0, 0]) + tarEnd)),
               contains: ["damaged or truncated"])

let twoMembers = tarMember("first.txt", Array("one\n".utf8))
    + tarMember("second.bin", [UInt8](repeating: 7, count: 4000))
expectRendered("complete tar",
               render(.archive, fixture("whole.tar", twoMembers + tarEnd)),
               contains: ["2 files", "first.txt", "second.bin"], lacks: ["incomplete"])
expectRendered("tar cut inside a member",
               render(.archive, fixture("cut.tar", Array(twoMembers.prefix(1024 + 700)))),
               contains: ["first.txt", "second.bin", "damaged or truncated"])

expectRendered("complete tar.gz",
               render(.archive, gzipFixture("whole.tar.gz", members: [[twoMembers + tarEnd]])),
               contains: ["tar.gz archive", "2 files"], lacks: ["incomplete"])
let wholeGzip = [UInt8](try Data(contentsOf: scratch.appendingPathComponent("whole.tar.gz")))
expectRendered("tar.gz cut short",
               render(.archive, fixture("cut.tar.gz", Array(wholeGzip.prefix(wholeGzip.count - 30)))),
               contains: ["incomplete"])
expectRendered("tar.gz in two gzip members",
               render(.archive, gzipFixture("members.tar.gz", members: [[tarMember("first.txt", Array("one\n".utf8))],
                                                                       [tarMember("later.txt", Array("two\n".utf8)) + tarEnd]])),
               contains: ["2 files", "first.txt", "later.txt"], lacks: ["incomplete"])

let zeros = [UInt8](repeating: 0, count: 8 << 20)
let bomb = gzipFixture("bomb.tar.gz", members: [
    [tarHeader("zeros.img", size: octal(512 << 20))] + [[UInt8]](repeating: zeros, count: 64)
        + [tarMember("after.txt", Array("x\n".utf8)) + tarEnd]
])
expectRendered("tar.gz with a 512 MB member under a 20 ms budget",
               render(.archiveQuick, bomb), contains: ["zeros.img", "time limit reached"], within: 2)

let manyMembers = gzipFixture("empties.gz", members: [[[UInt8]]](repeating: [[]], count: 20_000) + [[Array("end\n".utf8)]])
expectRendered("gzip of 20,000 empty members under a 20 ms budget", render(.archiveQuick, manyMembers), within: 2)

expectRendered("gzip of plain text",
               render(.archive, gzipFixture("notes.txt.gz", members: [[Array("alpha\nbeta\n".utf8)]])),
               contains: ["alpha", "beta"])
var damagedGzip = [UInt8](try Data(contentsOf: scratch.appendingPathComponent("notes.txt.gz")))
damagedGzip.replaceSubrange(10..<14, with: [0xFF, 0xFF, 0xFF, 0xFF])
expectRendered("gzip with a damaged body", render(.archive, fixture("damaged.gz", damagedGzip)),
               contains: ["damaged"])

expectRendered("zip", render(.archive, zipFixture("plain.zip", entries: [("a.txt", [97]), ("dir/b.txt", [98, 98])])),
               contains: ["2 files", "a.txt", "dir/b.txt"], lacks: ["incomplete"])
expectRendered("zip whose zip64 locator points nowhere",
               render(.archive, zipFixture("badzip64.zip", entries: [("a.txt", [97])], declaredCount: 0xFFFF,
                                           beforeEnd: le(0x0706_4B50, 4) + le(0, 4) + le(0xFFFF_FFFF_FFFF_FFF0, 8) + le(1, 4))),
               contains: ["a.txt", "damaged"])
expectRendered("zip without its end record",
               render(.archive, zipFixture("cut.zip", entries: [("a.txt", [97])], withEnd: false)),
               contains: ["truncated"])
expect("text behind a .zip name is thrown back",
       render(.archive, fixture("not.zip", "just some text, long enough to be past the size check\n")).threw)

// MARK: - SQLite

print("SQLite")

let shadows = render(.sqlite, sqliteFixture("shadow.sqlite", """
    CREATE VIRTUAL TABLE notes USING fts5(body);
    INSERT INTO notes VALUES ('searchable');
    CREATE TABLE notes_archive(id INTEGER PRIMARY KEY, title TEXT);
    INSERT INTO notes_archive VALUES (1, 'kept by the user');
    """))
expectRendered("table that only shares a virtual table's prefix", shadows,
               contains: ["notes_archive  1 row\n", "\u{2501}\u{2501} notes_archive", "kept by the user",
                          "notes_data", "storage for notes"],
               lacks: ["notes_archive  1 row  storage", "\u{2501}\u{2501} notes_data"])

var garbage = [UInt8](try Data(contentsOf: samples.appendingPathComponent("sample.sqlite")).prefix(100))
garbage += (0..<8092).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
expectRendered("database that is garbage after its header", render(.sqlite, fixture("garbage.sqlite", garbage)),
               contains: ["pages"])
expectRendered("zero-byte database", render(.sqlite, fixture("empty.sqlite", [UInt8]())),
               contains: ["empty database"])
expect("text behind a .sqlite name is thrown back",
       render(.sqlite, fixture("not.sqlite", "this is not a database at all, whatever the name says\n")).threw)

expectRendered("row holding a 70 MB value",
               render(.sqlite, sqliteFixture("huge.sqlite", """
                   CREATE TABLE files(id INTEGER PRIMARY KEY, name TEXT, body BLOB);
                   INSERT INTO files VALUES (1, 'small', x'0102');
                   INSERT INTO files VALUES (2, 'huge', zeroblob(70000000));
                   INSERT INTO files VALUES (3, 'after', x'03');
                   """)),
               contains: ["small", "too large to show"], within: 3)

// MARK: - text

print("Text")

let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
expectRendered("JSON with a byte order mark", render(.json, fixture("bom.json", bom + Array("{\"a\": 1}\n".utf8))),
               contains: ["object, 1 key"], lacks: ["invalid"])
expectRendered("JSONL with a byte order mark",
               render(.jsonl, fixture("bom.jsonl", bom + Array("{\"a\": 1}\n{\"a\": 2}\n".utf8))),
               contains: ["2 records"], lacks: ["invalid"])
expectRendered("JSON with CRLF line ends", render(.json, fixture("crlf.json", "{\r\n  \"a\": [1, 2]\r\n}\r\n")),
               contains: ["object, 1 key"], lacks: ["invalid"])
for (name, text) in [("leading zero", "[01]"), ("bare fraction", "[.5]"), ("trailing point", "[1.]"),
                     ("empty exponent", "[1e]"), ("lone minus", "[-]"), ("plus sign", "[+1]")] {
    expectRendered("JSON number, \(name)", render(.json, fixture("number.json", text)), contains: ["invalid JSON"])
}
expectRendered("JSON numbers that are valid",
               render(.json, fixture("numbers.json", "[0, -0, 10, 1.5e+3, 0.1, 2E-2, -12.50]")),
               contains: ["array, 7 items", "1.5e+3", "-12.50"], lacks: ["invalid"])

let crlfYAML = render(.yaml, fixture("crlf.yaml", "parent:\r\n  enabled: true\r\n  count: 42\r\n"))
expectRendered("YAML with CRLF line ends", crlfYAML, lacks: ["\r"])

let webConfig = "<configuration>\n  <add key=\"a\" value=\"b = c\" />\n</configuration>\n"
expectRun("XML .config", render(.ini, fixture("web.config", "\n  " + webConfig)), "[tag] configuration")
expectRun("XML .config with a UTF-8 byte order mark",
          render(.ini, fixture("bom.config", bom + Array(webConfig.utf8))), "[tag] configuration")
expectRun("XML .config in UTF-16",
          render(.ini, fixture("utf16.config", [0xFF, 0xFE] + webConfig.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })),
          "[tag] configuration")
let splitSurrogate = "<!-- " + String(repeating: "x", count: 249) + "\u{1F600} -->\n" + webConfig
expectRun("XML .config in UTF-16 with a character split at the sniffed prefix",
          render(.ini, fixture("split.config", [0xFF, 0xFE] + splitSurrogate.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })),
          "[tag] configuration")
expectRun("XML .config in big-endian UTF-16",
          render(.ini, fixture("utf16be.config", [0xFE, 0xFF] + webConfig.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })),
          "[tag] configuration")
expectRun("INI .config", render(.ini, fixture("app.config", "[section]\nkey = <value>\n")), "[tag*] section")
expectRun("YAML with CRLF line ends", crlfYAML, "[key] parent")
expectRun("YAML with CRLF line ends", crlfYAML, "[literal] true")
expectRun("YAML with CRLF line ends", crlfYAML, "[number] 42")

let crlfINI = render(.ini, fixture("crlf.ini", "[core]\r\ncount = 42\r\nflag = true\r\n"))
expectRendered("INI with CRLF line ends", crlfINI, lacks: ["\r"])
expectRun("INI with CRLF line ends", crlfINI, "[number] 42")
expectRun("INI with CRLF line ends", crlfINI, "[literal] true")

expectRendered("YAML in Latin-1", render(.yaml, fixture("latin1.yaml", Array("name: caf".utf8) + [0xE9, 0x0A])),
               contains: ["caf\u{E9}", "Latin-1"])
expectRendered("YAML with a byte order mark", render(.yaml, fixture("bom.yaml", bom + Array("a: 1\n".utf8))),
               lacks: ["\u{FEFF}"])
expect("binary behind a .yaml name is thrown back",
       render(.yaml, fixture("binary.yaml", [0x4D, 0x5A, 0, 0, 1, 2, 3, 0, 0, 0])).threw)

let statement = "function a(b,c){return b+c*2;}var x=\"str\";"
let bundle = String(repeating: statement, count: 5_000_000 / statement.count)
expectRendered("5 MB of JavaScript on one line", render(.dotfile, fixture("bundle.cjs", bundle)),
               contains: ["function a", "minified, line breaks added", "truncated", "return b+c*2;\n"],
               lacks: ["more characters"], within: 1.5)
expectRendered("JavaScript on one line, two statements past the line limit",
               render(.dotfile, fixture("limit.cjs", String(repeating: "x();", count: 5002))),
               contains: ["minified, line breaks added", "truncated"])
expectRendered("JavaScript on one line, exactly at the line limit",
               render(.dotfile, fixture("atlimit.cjs", String(repeating: "x();", count: 5000))),
               contains: ["minified, line breaks added"], lacks: ["truncated"])
expectRendered("minified JavaScript with a regex after a condition",
               render(.dotfile, fixture("regex.cjs", "if(x)/a{1,3}/.test(y);while(z)/b{2}/.exec(y);var q=(a+b)/c;{d=1}"
                                        + String(repeating: "f(1);", count: 1100))),
               contains: ["if(x)/a{1,3}/.test(y);\n", "while(z)/b{2}/.exec(y);\n", "var q=(a+b)/c;\n", "  d=1\n"])
expectRendered("minified JavaScript with a template inside a template",
               render(.dotfile, fixture("nested.cjs", "const s=`${`a}b`}x;{tail}`;const t=`${'}'}y;{z}`;"
                                        + String(repeating: "f(1);", count: 1100))),
               contains: ["const s=`${`a}b`}x;{tail}`;\n", "const t=`${'}'}y;{z}`;\n"])
expectRendered("minified JavaScript with templates nested very deep",
               render(.dotfile, fixture("deep.cjs", String(repeating: "`${", count: 200_000) + ";f(1);")),
               contains: ["minified"], within: 2.5)
expectRendered("JSX on one long line keeps its text as it is",
               render(.dotfile, fixture("long.jsx", "const a=<div>before;after</div>;" + String(repeating: "f(1);", count: 1100))),
               contains: ["<div>before;after</div>;f(1);"], lacks: ["line breaks added"])
expectRendered("minified JavaScript with a comment inside a template",
               render(.dotfile, fixture("commented.cjs", "const u=`${/*`*/1}v;{w}`;" + String(repeating: "f(1);", count: 1100))),
               contains: ["const u=`${/*`*/1}v;{w}`;\n"])
expectRendered("JavaScript full of slashes that never close",
               render(.dotfile, fixture("slashes.cjs", String(repeating: "(/[", count: 80_000))),
               contains: ["(/[(/["], within: 2)
let calls = String(repeating: "f(1);", count: 1100)
expectRendered("minified JavaScript with a regex after a comment",
               render(.dotfile, fixture("banner.cjs", "// banner\n/a{1,3}/.test(\"aaa\");x=1;/*c*/\n/b{2}/.exec(y);" + calls)),
               contains: ["/a{1,3}/.test(\"aaa\");\n", "/b{2}/.exec(y);\n"])
expectRendered("minified JavaScript with a division after a postfix ++",
               render(.dotfile, fixture("postfix.cjs", "let i=4,n=2;const q=i++/n;const r=/a{1,3}/;" + calls)),
               contains: ["const q=i++/n;\n", "const r=/a{1,3}/;\n"])
expectRendered("minified JavaScript with a slash after a property, keyword, spread or division",
               render(.dotfile, fixture("slash.cjs", "x=a.return/2;y=/a{1,3}/;z=a instanceof/b{2}/;w=[.../c{2}/.source];"
                                        + "v=a/ /d{2}/.source.length;" + calls)),
               contains: ["y=/a{1,3}/;\n", "z=a instanceof/b{2}/;\n", "w=[.../c{2}/.source];\n", "v=a/ /d{2}/.source.length;\n"])
expectRendered("minified JavaScript with a regex or line comment inside a template",
               render(.dotfile, fixture("interpolated.cjs", "const v=`${f(/[}`]/)};{c}`;const w=`${a//`\n};{b}`;" + calls)),
               contains: ["const v=`${f(/[}`]/)};{c}`;\n", "const w=`${a//`\n", " };{b}`;\n"])
expectRendered("minified JavaScript with Unicode line separators",
               render(.dotfile, fixture("separators.cjs", "a();\u{2028}/a{1,3}/.test(b);x=1;//c\u{2028}y=`a\nb;{c}`;" + calls)),
               contains: ["/a{1,3}/.test(b);\n", "y=`a\n", " b;{c}`;\n"])
expectRendered("minified JavaScript with a hashbang and HTML-like comments",
               render(.dotfile, fixture("html.cjs", "#!/usr/bin/env node --title=a;b\nx=1;<!-- a;{b}\ny=2\n--> c;{d}\n" + calls)),
               contains: ["#!/usr/bin/env node --title=a;b\n", "<!-- a;{b}\n", "--> c;{d}\n"])
let undecided: [String] = [
    "const q={}/2;const r=/a{1,3}/;",
    "const n=function(){}/2;const m=/c{3}/;",
    "const l=async function(){}/2;const k=/e{5}/;",
    "if(a){b()}/d{4}/.test(c);",
    "function f(){const s=`${{}/2}`;1/2}const t=`a;b`;",
    "export default function(){}/a{1,3}/.test(\"aaa\");",
    "const q=a?b:{}/2;const r=/a{1,3}/;",
    "const o={function:0};if(true){1}/a{1,3}/.test(\"aaa\");",
    "const q=class{}/2;const r=/a{1,3}/;",
    "async function f(){await /a{1,3}/.test(x)}",
    "function*g(){yield/2/1;const r=/a{1,3}/}",
    "for(const x of /a{1,3}/.exec(\"aaa\"))f(x);",
    "async function f(){for await(const x of /a{1,3}/.exec(\"aaa\"))f(x)}",
    "var await=4;const q=await++/2;const r=/a{1,3}/;",
    "var x\n/a{1,3}/.test(\"aaa\");",
    "import \"fs\"\n/a{1,3}/.test(\"aaa\");",
    "let y=1\n/2/1;const r=/a{1,3}/;",
    "var yield=4;const q=yield--/2;const r=/a{1,3}/;",
]
for (n, code) in undecided.enumerated() {
    let shown = render(.dotfile, fixture("undecided\(n).mjs", "first();" + code + calls))
    expectRendered("minified JavaScript is reflowed up to an undecided slash: \(code)", shown, contains: ["first();\n"])
    expectRendered("minified JavaScript is left as written from an undecided slash on: \(code)", shown,
                   contains: [String(code.suffix(14)) + "f(1);f(1);"])
}
expectRendered("minified JavaScript with a regex on the line after a labeled break or continue",
               render(.dotfile, fixture("label.cjs", "outer:for(;;){if(a)break outer\n/a{1,3}/.test(\"aaa\");if(b)continue outer\n/b{2}/.test(b);x=1}" + calls)),
               contains: ["/a{1,3}/.test(\"aaa\");\n", "/b{2}/.test(b);\n"])
expectRendered("minified JavaScript with a division after a brace and no regex end on the line",
               render(.dotfile, fixture("divided.cjs", "const q={}/2;g();\n" + calls)),
               contains: ["const q={}/2;\n", "g();\n", "f(1);\n"])
let longComment: String = "/*" + String(repeating: "c", count: 6000) + "*/"
let blankLines: String = String(repeating: "{", count: 1000) + longComment + String(repeating: "\n", count: 1_000_000)
    + "x();" + String(repeating: "}", count: 1000)
expectRendered("JavaScript with deep nesting and a million blank lines",
               render(.dotfile, fixture("blank.cjs", blankLines)),
               contains: ["x();"], within: 2)
expectRendered("minified JavaScript with a regex on the line after debugger, break or continue",
               render(.dotfile, fixture("asi.cjs", "debugger\n/a{1,3}/.test(\"aaa\");for(;;){if(a)break\n/b{2}/.test(b);if(c)continue\n/c{3}/.test(c)}" + calls)),
               contains: ["/a{1,3}/.test(\"aaa\");\n", "/b{2}/.test(b);\n", "/c{3}/.test(c)\n"])
expect("JavaScript with short lines ended by a separator is not minified",
       !CodeReflow.isMinified(String(repeating: "f(1);\u{2028}", count: 2000)) && CodeReflow.isMinified(String(repeating: "f(1);", count: 2000)))
let nested: String = String(repeating: "{", count: 4999) + "0;" + String(repeating: "}", count: 4999)
let nestedShown = render(.dotfile, fixture("nested.cjs", nested))
expectRendered("minified JavaScript nested thousands deep still shows its code", nestedShown, contains: ["0;"], within: 1)
expect("minified JavaScript nested thousands deep stays small", nestedShown.output.utf8.count < 1_000_000, "\(nestedShown.output.utf8.count)")
expectRendered("minified JavaScript with an escaped name",
               render(.dotfile, fixture("escaped.cjs", "var \\u{61}bc=1;" + calls)),
               contains: ["var \\u{61}bc=1;\n"])
expectRendered("minified JavaScript with a megabyte of numbers and no statement end",
               render(.dotfile, fixture("numbers.cjs", "var d=[" + String(repeating: "1,", count: 500_000) + "1];")),
               contains: ["var d=[1,1,", "more characters"], within: 1.5)
let utf16SQL: [UInt8] = [0xFF, 0xFE] + "SELECT 1;\n".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
expectRendered("SQL in UTF-16", render(.dotfile, fixture("export.sql", utf16SQL)), contains: ["SELECT 1;", "UTF-16"])
expectRendered("SQL in Latin-1", render(.dotfile, fixture("latin1.sql", Array("SELECT 'caf".utf8) + [0xE9] + Array("';\n".utf8))),
               contains: ["caf\u{E9}", "Latin-1"])
let pythonComment = render(.dotfile, fixture("comment.py", "x = 1# one\ny = \"a#b\"\n"))
expectRun("Python, a comment right after an expression is a comment", pythonComment, "[comment] # one")
expectRun("Python, a hash in a string stays in the string", pythonComment, "[string] \"a#b\"")
let phpAttribute = render(.dotfile, fixture("attribute.php", "<?php\n#[Route(\u{27}/users\u{27})]\n# a comment\nfunction f() {}\n"))
expectRun("PHP, a string inside an attribute is a string", phpAttribute, "[string] \u{27}/users\u{27}")
expectRun("PHP, a hash comment is still a comment", phpAttribute, "[comment] # a comment")
expectRendered("PHP in Latin-1", render(.dotfile, fixture("latin1.php", Array("<?php echo 'caf".utf8) + [0xE9] + Array("';\n".utf8))),
               contains: ["caf\u{E9}", "Latin-1"])
expectRendered("5 MB of Go on one line", render(.dotfile, fixture("bundle.go", bundle)),
               contains: ["function a", "more characters"], lacks: ["line breaks added"], within: 1.5)
let manyLines = String(repeating: String(repeating: statement, count: 20) + "\n", count: 4000)
expectRendered("3 MB of JavaScript in 4,000 lines", render(.dotfile, fixture("wide.cjs", manyLines)),
               contains: ["4000 lines"], within: 2.5)
expectRendered("YAML with one very long value",
               render(.yaml, fixture("long.yaml", "key: " + String(repeating: "A", count: 200_000) + "\nnext: 1\n")),
               contains: ["more characters", "next"], within: 1.5)
expectRendered("4 MB of JSON on one line",
               render(.json, fixture("min.json", "[" + String(repeating: "{\"id\":12345,\"tags\":[\"a\",\"b\"]},", count: 130_000) + "1]")),
               within: 2.5)
expectRendered("JSONC with one very long line",
               render(.json, fixture("long.jsonc", "{\n  // note\n  \"k\": \"" + String(repeating: "x", count: 300_000) + "\"\n}\n")),
               contains: ["// note", "more characters"], within: 1.5)
expectRendered("log with one very long line",
               render(.log, fixture("long.log", "INFO start\nERROR " + String(repeating: "y", count: 300_000) + "\nINFO end\n")),
               contains: ["1 error", "more characters", "INFO end"], within: 1.5)

expectRendered("log with 300,000 dotted names on one line",
               render(.log, fixture("dotted.log", "ERROR " + String(repeating: "a.", count: 300_000) + "\nINFO end\n")),
               contains: ["1 error", "INFO end"], within: 1.5)
expectRendered("shell file that is one line of unclosed quotes",
               render(.dotfile, fixture(".bombrc", String(repeating: "\"\\\"", count: 400_000) + "\n")),
               within: 1.5)
expectRendered("XML nested 2,000 deep",
               render(.xml, fixture("deep.xml", String(repeating: "<a>\n", count: 2000) + "<key>k</key>\n"
                                    + String(repeating: "</a>\n", count: 2000))),
               contains: ["4001 lines"], within: 1.5)

var unmatched = ""
let wave = String(repeating: "<a></b>", count: 700)
for _ in 0..<160 { unmatched += wave + "\n" }
expectRendered("XML with 112,000 closing tags that match nothing", render(.xml, fixture("unmatched.xml", unmatched)),
               within: 2)
expectRendered("XML with a text node of 100,000 characters",
               render(.xml, fixture("longtext.xml", "<a>\n<b>" + String(repeating: "t", count: 100_000) + "</b>\n</a>\n")),
               contains: ["more characters", "</a>"], within: 1.5)

let markdown = "---\ntitle: T\n---\n# Head\n\nSome **bold** text.\n\n```swift\nlet n = 42 // note\n```\n"
let markdownFile = fixture("doc.md", markdown)
expectRendered("Markdown preview", render(.markdown, markdownFile),
               contains: ["title: T", "Head", "Some bold text.", "let n = 42 // note"], lacks: ["**", "```"])
let markdownSource = render(.markdownSource, markdownFile)
expectRendered("Markdown source", markdownSource, contains: ["# Head", "**bold**", "```swift"])
expectRun("Markdown source, heading", markdownSource, "[key*]  Head")
expectRun("Markdown source, comment in a fence", markdownSource, "[comment] // note")
expectRun("Markdown source, indented task list in a quote",
          render(.markdownSource, fixture("quoted-task.md", ">   - [ ] nested task\n")), "[literal] - [ ] ")
expectRendered("Markdown with a byte order mark and CRLF line ends",
               render(.markdown, fixture("bom.md", bom + Array("# Head\r\n\r\ntext\r\n".utf8))),
               contains: ["Head", "text"], lacks: ["\r", "\u{FEFF}", "#"])
expectRendered("Markdown source with one long line",
               render(.markdownSource, fixture("long.md", String(repeating: "word ", count: 40_000) + "\n")),
               contains: ["more characters"], within: 2)
for (name, opener) in [("brackets", "[ "), ("link starts without an end", "[a]( "), ("tags", "<a "),
                       ("backticks of growing length", "x"), ("emphasis", "**a b"), ("images", "![")] {
    let line = opener == "x"
        ? (1...250).map { String(repeating: "`", count: $0) + "a " }.joined()
        : String(repeating: opener, count: 30_000)
    expectRendered("Markdown source with a line of unmatched \(name)",
                   render(.markdownSource, fixture("unmatched.md", line + "\n")),
                   contains: ["more characters"], within: 2)
}
let ticks = String(repeating: "`", count: 150_000)
let shorterTicks = "x" + ticks + "a" + String(ticks.dropLast()) + "a" + String(repeating: "b", count: 60_000)
let manyTicks = "x" + (1...1_000).map { String(repeating: "`", count: $0) + "a" }.joined()
    + String(repeating: "b", count: 1_500_000)
let runLines: [(String, String)] = [
    ("one run of asterisks", "x" + String(repeating: "*", count: 300_000)),
    ("one run of underscores", " " + String(repeating: "_", count: 300_000)),
    ("one run of tildes", "x" + String(repeating: "~", count: 300_000)),
    ("a backtick run and one a backtick shorter", shorterTicks),
    ("backtick runs of 1,000 lengths before a long tail", manyTicks)
]
for (name, line) in runLines {
    expectRendered("Markdown source with \(name)", render(.markdownSource, fixture("runs.md", line + "\n")),
                   contains: ["more characters"], within: 2)
}
let codeSpans = render(.markdownSource, fixture("spans.md", "a ``b ` c`` d ```e`` f\n"))
expectRun("Markdown source, code span closed by a run of the same length", codeSpans, "[string] ``b ` c``")
expectRendered("Markdown source, backticks without a run of the same length stay plain", codeSpans,
               contains: [" d ```e`` f"])
let commentedFence = render(.markdownSource, fixture("commented-fence.md", "<!--\n~~~swift\n-->\n# After\n"))
expectRun("Markdown source, a fence opener inside an HTML comment stays comment", commentedFence, "[comment] ~~~swift")
expectRun("Markdown source, a heading after such a comment is a heading again", commentedFence, "[key*]  After")
let commentedBlocks = render(.markdownSource, fixture("commented-blocks.md", "<!--\n---\n- item\n> quote\n# no\n--> text\n"))
for line in ["---", "- item", "> quote", "# no", "-->"] {
    expectRun("Markdown source, \(line) inside an HTML comment is comment", commentedBlocks, "[comment] " + line)
}
expect("Markdown keeps two hard breaks in a row",
       (try? MarkdownRenderer.render(url: fixture("breaks.md", "a\\\n\\\nb\n")))?.string.contains("a\u{2028}\u{2028}b") == true)
if let tasks = try? MarkdownRenderer.render(url: fixture("tasks.md", "- [x] done\n- \\[x] escaped\n- **[x]** bold\n- *[ ] slanted*\n> 1. [ ] quoted\n")).string {
    expect("Markdown task markers become boxes", tasks.contains("\u{2611}\tdone") && tasks.contains("\u{2610}\tquoted"), tasks)
    expect("Markdown keeps an escaped or emphasized [x] as text",
           tasks.contains("[x] escaped") && tasks.contains("[x] bold") && tasks.contains("[ ] slanted"), tasks)
}
let longMarkdown = fixture("long.md", "first\n\nsecond\n\nthird\n")
expect("Markdown cut at its byte limit ends in the remainder note",
       (try? MarkdownRenderer.render(url: longMarkdown, maxBytes: 10))?.string.hasSuffix("remainder not shown\n") == true)
expect("Markdown read whole has no remainder note",
       (try? MarkdownRenderer.render(url: longMarkdown))?.string.contains("remainder not shown") == false)
let itemFence = render(.markdownSource, fixture("item-fence.md", "- ```swift\n  let a = 1\n  ```\n# After\n\n> ~~~\n> quoted\n> ~~~\n## Then\n\n~~~\n> ~~~\nstill code\n~~~\n"))
expectRun("Markdown source, a fence on a list item\u{27}s first line has its language", itemFence, "[tag] swift")
expectRun("Markdown source, a heading after a fence in a list item is a heading", itemFence, "[key*]  After")
expectRun("Markdown source, a fence in a quote closes at its quoted closer", itemFence, "[key*]  Then")
expectRun("Markdown source, a quoted closer does not close a fence outside a quote", itemFence, "[string] still code")
let sameAsPreview = render(.markdownSource, fixture("code-lines.md", "    ~~~\n    indented\n\n# One\n\n> ~~~\n> > ~~~\n> quoted\n> ~~~\n\n# Two\n\n1. item\n\n   ```\n   in item\n   ```\n# Three\n\n```\nunclosed\n# code\n"))
for title in ["One", "Two", "Three"] {
    expectRun("Markdown source, heading \(title) after a code block is a heading", sameAsPreview, "[key*]  " + title)
}
expectRun("Markdown source, a fence indented four columns is an indented code block", sameAsPreview, "[string]     ~~~")
expectRun("Markdown source, a deeper quoted fence line is code in a quoted fence", sameAsPreview, "[string] > > ~~~")
expectRun("Markdown source, an unclosed fence is code to the end", sameAsPreview, "[string] # code")
let openingRule = render(.markdownSource, fixture("opening-rule.md", "---\n# Title\nkey: value\n"))
expectRun("Markdown source, a first-line rule with no closing line is not front matter", openingRule, "[key*]  Title")
let codeSpanLine = render(.markdownSource, fixture("code-span-line.md", "```hello```\n# After\n\n~~~a`b\ncode\n~~~\n"))
expectRun("Markdown source, a backtick run with backticks after it is a code span", codeSpanLine, "[string] ```hello```")
expectRun("Markdown source, a heading after such a code span is a heading", codeSpanLine, "[key*]  After")
expectRun("Markdown source, a tilde fence may have a backtick in its tag", codeSpanLine, "[string] code")
let fences = render(.markdownSource, fixture("fences.md","```swift  \nlet a = 1\n```\n\n  ~~~ python \t\npass\n  ~~~\n"))
expectRendered("Markdown source keeps a fence header as written", fences,
               contains: ["```swift  \n", "  ~~~ python \t\n"], lacks: ["swswift"])
expectRun("Markdown source, language of a fence with trailing blanks", fences, "[tag] swift")
let listBlocks = render(.markdown, fixture("listblocks.md",
    "1. # First\n\n   more\n2. # Second\n3. ```\n   code\n   ```\n\n   after\n4. plain\n"))
expectRendered("Markdown list items that start with a heading or a code block keep their marker", listBlocks,
               contains: ["1.\tFirst\n", "\tmore\n", "2.\tSecond\n", "3.\t\ncode\n", "\tafter\n", "4.\tplain\n"],
               lacks: ["1.\tmore", "3.\tafter"])
let linksFile = fixture("links.md", "[guide](docs/guide.md) [site](https://example.com/a)\n\n> # Quoted\n>\n> text\n")
if let shown = try? MarkdownRenderer.render(url: linksFile) {
    let whole = shown.string as NSString
    func attribute(_ key: NSAttributedString.Key, of word: String) -> Any? {
        let range = whole.range(of: word)
        return range.location == NSNotFound ? nil : shown.attribute(key, at: range.location, effectiveRange: nil)
    }
    func blocks(of word: String) -> [NSTextBlock] {
        (attribute(.paragraphStyle, of: word) as? NSParagraphStyle)?.textBlocks ?? []
    }
    let sibling = linksFile.deletingLastPathComponent().appendingPathComponent("docs/guide.md")
    expect("Markdown relative link points next to the previewed file",
           (attribute(.link, of: "guide") as? URL)?.standardizedFileURL.path == sibling.standardizedFileURL.path,
           String(describing: attribute(.link, of: "guide")))
    expect("Markdown absolute link is kept",
           (attribute(.link, of: "site") as? URL)?.absoluteString == "https://example.com/a")
    expect("Markdown heading in a quote sits in the quote's block",
           blocks(of: "Quoted").first != nil && blocks(of: "Quoted").first === blocks(of: "text").first,
           "\(blocks(of: "Quoted").count) blocks")
} else {
    expect("Markdown with links renders", false)
}
let nestedQuotes = fixture("nested-quotes.md", "> outer\n>\n> > inner\n> >\n> > > deepest\n>\n> back\n")
if let shown = try? MarkdownRenderer.render(url: nestedQuotes) {
    let whole = shown.string as NSString
    func blocks(of word: String) -> [NSTextBlock] {
        let range = whole.range(of: word)
        guard range.location != NSNotFound else { return [] }
        return (shown.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks ?? []
    }
    let depths = ["outer", "inner", "deepest", "back"].map { blocks(of: $0).count }
    expect("Markdown nested quotes keep one block per level", depths == [1, 2, 3, 1], "\(depths)")
    expect("Markdown nested quote sits inside the outer quote's block",
           blocks(of: "outer").first != nil
               && blocks(of: "inner").first === blocks(of: "outer").first
               && blocks(of: "deepest").first === blocks(of: "outer").first
               && blocks(of: "deepest").dropFirst().first === blocks(of: "inner").last
               && blocks(of: "back").first === blocks(of: "outer").first)
} else {
    expect("Markdown with nested quotes renders", false)
}
/// Lays the text out and draws it, as the preview does. AppKit throws while
/// drawing a table it cannot place, which ends the run.
func drawnHeight(_ text: NSAttributedString) -> CGFloat {
    let storage = NSTextStorage(attributedString: text)
    let layout = MarkdownLayoutManager()
    storage.addLayoutManager(layout)
    let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
    layout.addTextContainer(container)
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800), textContainer: container)
    layout.ensureLayout(for: container)
    if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: bitmap)
    }
    return layout.usedRect(for: container).height
}

let quotedBlocks = fixture("quoted-blocks.md",
                           "> before\n>\n> ---\n>\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n>\n> after\n")
if let shown = try? MarkdownRenderer.render(url: quotedBlocks) {
    let whole = shown.string as NSString
    let from = whole.range(of: "before").location, to = NSMaxRange(whole.range(of: "after"))
    var outside: [String] = []
    var tableCells = 0
    if from != NSNotFound, to > from {
        let quote = (shown.attribute(.paragraphStyle, at: from, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.first
        shown.enumerateAttribute(.paragraphStyle, in: NSRange(location: from, length: to - from)) { value, range, _ in
            let blocks = (value as? NSParagraphStyle)?.textBlocks ?? []
            if quote == nil || blocks.first !== quote { outside.append(whole.substring(with: range)) }
            if blocks.last is NSTextTableBlock { tableCells += 1 }
        }
    } else {
        outside = ["text not found"]
    }
    expect("Markdown rule and table in a quote stay in the quote's block", outside.isEmpty, "\(outside)")
    expect("Markdown table in a quote keeps its cells", tableCells == 4, "\(tableCells) cells")

    expect("Markdown table in a quote can be drawn", drawnHeight(shown) > 0)
} else {
    expect("Markdown with a quoted rule and table renders", false)
}
let itemBlocks = fixture("item-blocks.md", "- | a | b |\n  |---|---|\n  | 1 | 2 |\n- item\n\n  ```\n  code\n  ```\n\n  ---\n\n  - deep\n\n    | c | d |\n    |---|---|\n    | 3 | 4 |\n\n> - quoted\n>\n>   | e | f |\n>   |---|---|\n>   | 5 | 6 |\n")
if let shown = try? MarkdownRenderer.render(url: itemBlocks) {
    let whole = shown.string as NSString
    func leftMargins(at location: Int) -> [CGFloat] {
        guard location != NSNotFound, location < whole.length else { return [] }
        let blocks = (shown.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks ?? []
        return blocks.map { $0.width(for: .margin, edge: .minX) }.filter { $0 > 0 }
    }
    expect("Markdown table that opens a list item keeps the marker",
           shown.string.contains("\u{2022}\t\na\n"), String(reflecting: String(shown.string.prefix(60))))
    let rule = whole.range(of: "\n\n", options: [], range: NSRange(location: whole.range(of: "code").location, length: 8))
    let margins = [
        leftMargins(at: whole.range(of: "a\n").location),
        leftMargins(at: whole.range(of: "code").location),
        rule.location == NSNotFound ? [] : leftMargins(at: rule.location + 1),
        leftMargins(at: whole.range(of: "c\n").location),
        leftMargins(at: whole.range(of: "e\n").location)
    ]
    expect("Markdown table, code and rule in a list item are indented to the item's text",
           margins == [[24], [24], [24], [48], [24]], "\(margins)")
    expect("Markdown blocks in list items can be drawn", drawnHeight(shown) > 0)
} else {
    expect("Markdown with blocks in list items renders", false)
}
let quoteOrder = fixture("quote-order.md", "- > inner\n\n> - outer\n\n1. first\n\n   > second\n   >\n   > - third\n")
if let shown = try? MarkdownRenderer.render(url: quoteOrder) {
    let whole = shown.string as NSString
    func quoteMargins(at location: Int) -> [CGFloat] {
        guard location != NSNotFound, location < whole.length else { return [-1] }
        let blocks = (shown.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks ?? []
        return blocks.filter { $0 is MarkdownBlock }.map { $0.width(for: .margin, edge: .minX) }
    }
    let margins = [
        quoteMargins(at: whole.range(of: "\u{2022}").location),
        quoteMargins(at: whole.range(of: "inner").location),
        quoteMargins(at: whole.range(of: "outer").location - 1),
        quoteMargins(at: whole.range(of: "outer").location),
        quoteMargins(at: whole.range(of: "1.").location),
        quoteMargins(at: whole.range(of: "second").location),
        quoteMargins(at: whole.range(of: "third").location)
    ]
    expect("Markdown quote in a list item starts at the item's text, quote around a list holds the marker",
           margins == [[], [24], [0], [0], [], [24], [24]], "\(margins) \(String(reflecting: shown.string))")
    expect("Markdown quotes in list items can be drawn", drawnHeight(shown) > 0)
} else {
    expect("Markdown with quotes in list items renders", false)
}
let leadingSublist = fixture("leading-sublist.md", "1. - child\n2. sibling\n\n- 1. > deep\n\n* * * x\n")
if let shown = try? MarkdownRenderer.render(url: leadingSublist) {
    let lines = shown.string.split(separator: "\n").dropFirst().map { $0.replacingOccurrences(of: "\t", with: " ") }
    expect("Markdown list item that opens with a sublist keeps its own marker",
           lines == ["1. ", "\u{25E6} child", "2. sibling", "\u{2022} ", "1. ", "deep", "\u{2022} ", "\u{25E6} ", "\u{25AA} x"], "\(lines)")
    expect("Markdown list items that open with a sublist can be drawn", drawnHeight(shown) > 0)
} else {
    expect("Markdown with a leading sublist renders", false)
}
expect("Markdown with a NUL byte is not text", render(.markdown, fixture("nul.md", [0x23, 0x20, 0x00, 0x41])).threw)

let htmlCell = String(repeating: "<p>text</p>", count: 600)
expectRendered("ImpEx with HTML in a long cell",
               render(.impex, fixture("html.impex", "INSERT_UPDATE Product;code[unique=true];description\n;p1;\(htmlCell)\n")),
               contains: ["1 header", "2 lines", "more characters"], lacks: ["line breaks added"])

// Stylesheets. `runs` are attribute runs as dump() writes them: `[color] text`.
var stylesheets = 0
func expectCSS(_ name: String, _ ext: String, _ code: String, runs: [String] = [], lacks: [String] = [],
               contains: [String] = []) {
    stylesheets += 1
    let outcome = render(.dotfile, fixture("sheet\(stylesheets).\(ext)", code))
    guard outcome.rendered else { return expect(name, false, outcome.summary) }
    for run in runs { expectRun("\(ext): \(name)", outcome, run) }
    for run in lacks {
        expect("\(ext): \(name): has no run \(run)", !outcome.output.split(separator: "\n").contains(Substring(run)),
               brief(plain(outcome.output)))
    }
    if !contains.isEmpty { expectRendered("\(ext): \(name)", outcome, contains: contains) }
}

func expectCSS(_ name: String, _ code: String, runs: [String] = [], lacks: [String] = [], contains: [String] = []) {
    expectCSS(name, "css", code, runs: runs, lacks: lacks, contains: contains)
}

expectCSS("pseudo-class and empty block at the top level", "a:hover{}", runs: ["[tag] a:hover", "[punct] {}\\n"])
expectCSS("minified declaration", "a{color:red}", runs: ["[tag] a", "[key] color", "[punct] :"])
expectCSS("minified rule with a pseudo-class inside a rule", "scss", ".x{a:hover{color:red}b{margin:0}}",
          runs: ["[tag] a:hover", "[key] color", "[tag] b", "[key] margin"])
expectCSS("ampersand", "scss", ".x { &:hover { color: red } &-b { margin: 0 } }",
          runs: ["[punct] &", "[tag] :hover", "[tag] -b", "[key] margin"])
expectCSS("is() and not()", "scss", ".x { a:is(.b, .c) > p:not(.d) { color: red } }",
          runs: ["[tag] p:not(.d)", "[key] color"])
expectCSS("a string with ; and { in an attribute selector", "scss", ".x { [data-x=\"a;b{c\"] { color: red } margin: 0 }",
          runs: ["[string] \"a;b{c\"", "[key] color", "[key] margin"])
expectCSS("interpolation as a property", "scss", ".a { #{$x}: 1px; color: red }",
          runs: ["[literal] #{$x}", "[number] 1px", "[key] color"])
expectCSS("interpolation in a selector", "scss", ".a-#{$b} { color: red }\n.c { margin: 0 }",
          runs: ["[tag] .a-", "[literal] #{$b}", "[key] color", "[tag] .c", "[key] margin"])
expectCSS("include with and without a block", "scss", ".a { @include x; @include y { color: red } margin: 0 }",
          runs: ["[literal] @include", "[key] color", "[key] margin"])
expectCSS("a Less mixin call", "less", ".a { .m(); color: red }", runs: ["[tag] .m()", "[key] color"])
expectCSS("a Sass map", "scss", "$map: (a: b);\n.x { color: red }", runs: ["[literal] $map", "[key] a", "[tag] .x", "[key] color"])
expectCSS("variables in a Less file", "less", "@c: red;\n.x { color: @c }", runs: ["[literal] @c", "[key] color"])
for (ext, code) in [("css", "a{background:url(//cdn/x.png);color:red}"), ("scss", "a { b: url(//cdn/x.png); color: red }")] {
    expectCSS("url without quotes holds //", ext, code, runs: ["[string] //cdn/x.png", "[key] color"], lacks: ["[comment] //cdn/x.png"])
}
expectCSS("url with a scheme", "scss", "a { b: url(http://x/y.png); color: red }", runs: ["[string] http://x/y.png", "[key] color"])
expectCSS("import of a url", "scss", "@import url(//x/a.css);\na { color: red }", runs: ["[string] //x/a.css", "[key] color"])
for ext in ["css", "scss"] {
    expectCSS("data url with ; and ,", ext, "a { b: url(data:image/png;base64,AAA=); color: red }",
              runs: ["[string] data:image/png;base64,AAA=", "[key] color"])
}
expectCSS("// is no comment in CSS", "a { b: c }\n// x\n.d { color: red }", lacks: ["[comment] // x"])
expectCSS("a } without a {", "} a { color: red }\n}}}\nb { margin: 0 }", runs: ["[key] color", "[key] margin"])
expectCSS("nesting 40 deep", "scss", String(repeating: "a{", count: 40) + "color:red" + String(repeating: "}", count: 40),
          runs: ["[key] color"])
let deepFallback = String(repeating: "a{", count: 41) + "\n/* note */ color: \"red\"; width: 10;"
expectCSS("nesting 41 deep gives the plain colors for the rest", "scss", deepFallback,
          runs: ["[comment] /* note */", "[string] \"red\"", "[number] 10"], lacks: ["[key] color"])
expectCSS("an unclosed comment", "a { color: red; }\n/* never closed\nb { margin: 0 }", runs: ["[key] color"],
          contains: ["b { margin: 0 }"])
expectCSS("an unclosed string stays on its line", "a { content: \"abc }\nb { color: red }", runs: ["[key] color"],
          lacks: ["[string] \"abc }"])
expectCSS("CRLF and tabs", "a {\r\n\tcolor: red;\r\n}\r\n", runs: ["[key] color"])
expectRendered("CRLF is folded", render(.dotfile, fixture("crlf.css", "a {\r\n  color: red;\r\n}\r\n")), lacks: ["\r"])
expectRendered("a stylesheet with a byte order mark",
               render(.dotfile, fixture("bom.css", bom + Array("@charset \"UTF-8\";\na{color:red}\n".utf8))), lacks: ["\u{FEFF}"])
expectCSS("@charset", "@charset \"UTF-8\";\na{color:red}", runs: ["[literal] @charset", "[string] \"UTF-8\"", "[key] color"])
for (ext, code) in [("scss", "// c\n/* d */\na { b: \"s\" 'q' 42; }\n"), ("less", "// c\n/* d */\na { b: \"s\" 'q' 42; }\n"),
                    ("styl", "// c\n/* d */\na\n  b: \"s\" 'q' 42\n")] {
    expectCSS("comments, strings and numbers", ext, code,
              runs: ["[comment] // c", "[comment] /* d */", "[string] \"s\"", "[string] 'q'", "[number] 42"])
}
expectCSS("indented Sass", "sass", ".card\n  color: red\n  &:hover\n    color: blue\n$v: 1px\n",
          runs: ["[tag] .card", "[key] color", "[tag] :hover", "[literal] $v"])
expectCSS("Stylus without colons", "styl", "a\n  color red\n  b, c\n    margin 0\n", runs: ["[tag] a", "[key] color", "[key] margin"])
expectCSS("PostCSS", "pcss", "a { &:hover { color: red } } // c", runs: ["[key] color", "[comment] // c"])
expectRendered("a stylesheet in UTF-16",
               render(.dotfile, fixture("utf16.css", [0xFF, 0xFE] + "a{color:red}\n".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })),
               contains: ["a{color:red}", "UTF-16"])
expectRendered("a stylesheet in Latin-1",
               render(.dotfile, fixture("latin1.css", Array("a::after{content:\"caf".utf8) + [0xE9] + Array("\"}\n".utf8))),
               contains: ["caf\u{E9}", "Latin-1"])
expect("binary behind a .css name is thrown back", render(.dotfile, fixture("nul.css", [0x61, 0x7B, 0x00, 0x7D])).threw)
expect("binary behind a .scss name is thrown back", render(.dotfile, fixture("nul.scss", [0x61, 0x7B, 0x00, 0x7D])).threw)

let rule = ".x{color:red;margin:0 auto;font:12px/1.5 serif}"
expectRendered("CSS with only short lines is left as it is",
               render(.dotfile, fixture("short.css", rule + "\n" + rule + "\n")), contains: [rule + "\n"],
               lacks: ["line breaks added"])
let longCSS = "a { color: red }\n" + String(repeating: rule, count: 120) + "\nb { margin: 0 }\n"
expectRendered("only the long line of a stylesheet gets line breaks",
               render(.dotfile, fixture("mixed.css", longCSS)),
               contains: ["a { color: red }\n", ".x{\n", "color:red;\n", "font:12px/1.5 serif\n", "}\n", "b { margin: 0 }\n",
                          "minified, line breaks added"])
expectRendered("strings, comments and urls are not split",
               render(.dotfile, fixture("keep.css", "a{b:\"x;y{z}\";c:url(data:a;b,c);/* d;e{f} */g:h}"
                                        + String(repeating: rule, count: 120))),
               contains: ["b:\"x;y{z}\";\n", "c:url(data:a;b,c);\n", "/* d;e{f} */g:h\n"])
expectRendered("a very deeply nested minified line is not indented without limit",
               render(.dotfile, fixture("deep.css", String(repeating: "a{", count: 300) + String(repeating: rule, count: 120))),
               contains: ["minified"], lacks: [String(repeating: " ", count: 100)])
let longRules = String(repeating: "a{b:c}", count: 1800)
expectRendered("minified CSS stops at 5,000 lines", render(.dotfile, fixture("many.css", longRules + "/* end */")),
               contains: ["5000 lines", "truncated"], lacks: ["/* end */"])
let dataRules = String(repeating: "a{b:url(data:x;y)}", count: 1800)
expectRendered("minified CSS cut inside a url keeps it whole", render(.dotfile, fixture("data.css", dataRules)),
               contains: ["b:url(data:x;y)\n", "truncated"], lacks: ["data:x;\n"])
let cssRule = ".a{color:red;margin:0 auto;background:url(data:x;base64,AAAA)}"
expectRendered("4 MB of CSS on one line, colored and broken up",
               render(.dotfile, fixture("big.css", String(repeating: cssRule, count: 4_300_000 / cssRule.count))),
               contains: ["5000 lines", "minified, line breaks added", "truncated"], within: 2)
expectRendered("4 MB of SCSS in one declaration",
               render(.dotfile, fixture("one.scss", "a{b:" + String(repeating: "1px ", count: 1_000_000) + "}")),
               contains: ["more characters"], within: 2)
// A quote that fails to close leaves no later quote on its line to open, so only `url(` needs a memory of
// failing; this line of unclosed urls is quadratic without it.
expectRendered("a megabyte of unclosed urls on one line",
               render(.dotfile, fixture("urls.css", "a{" + String(repeating: "b:url(d ", count: 400_000) + "}")),
               contains: ["more characters"], within: 2)
expectRendered("a megabyte of unclosed quotes",
               render(.dotfile, fixture("quotes.css", "a{" + String(repeating: "b:\"c\\\" '", count: 200_000) + "}")),
               contains: ["more characters"], within: 2)
expectRendered("4 MB of statements that each open a parenthesis and never close it",
               render(.dotfile, fixture("parens.css", "a{" + String(repeating: "x(;", count: 1_300_000) + "}")),
               contains: ["more characters"], within: 2)

// `//` and url( in the scanner.
expectCSS("// is not a comment inside url(#{...})", "scss", ".a { background: url(#{$base}//x.png); color: red; }\n.b { c: d }",
          runs: ["[key] color", "[tag] .b", "[key] c"], lacks: ["[comment] //x.png); color: red; }"])
expectCSS("// is a comment again after url($var)", "scss", ".a { b: url($base) c; // note\n  d: e }",
          runs: ["[comment] // note", "[key] d"])
expectCSS("// after a colon in a variable is no comment", "scss", "$u: http://x;\n.a { color: red }",
          runs: ["[literal] $u", "[tag] .a", "[key] color"], lacks: ["[comment] //x;"])
expectCSS("// after a colon in a value is no comment", "scss", "a { b: http://x; c: d }",
          runs: ["[key] b", "[key] c"], lacks: ["[comment] //x; c: d }"])
expectCSS("a Less interpolation as a property name", "less", ".a { @{prop}-color: red; margin: 0 }\n.b { c: d }",
          runs: ["[literal] @{prop}", "[key] -color", "[key] margin", "[tag] .b", "[key] c"])
let fallbackInComment = String(repeating: "a{", count: 40) + "\n/* note\n more */ a{ \"s\" 12; color: red }\n"
expectCSS("the plain colors start inside a comment from an earlier line", "scss", fallbackInComment,
          runs: ["[comment]  more */", "[string] \"s\"", "[number] 12"])

// Line breaks, called directly: how the lines come out is the point here.
let shortRule = "a{b:c}"
let reflowShort = (0..<4999).map { _ in shortRule }
let unbreakable = "/*" + String(repeating: "x", count: 5100) + "*/"
let fullThenMore = CSSReflow.reflow((reflowShort + [unbreakable, "b{c:d}"]).joined(separator: "\n"),
                                    limit: 5000, maxLines: 5000, lineComments: false)
expect("reflow says so when the line cap is reached before a last line",
       fullThenMore.stoppedEarly && fullThenMore.text.components(separatedBy: "\n").count == 5000,
       "stoppedEarly \(fullThenMore.stoppedEarly), \(fullThenMore.text.components(separatedBy: "\n").count) lines")
let fullAtEnd = CSSReflow.reflow((reflowShort + [unbreakable, "  "]).joined(separator: "\n"),
                                 limit: 5000, maxLines: 5000, lineComments: false)
expect("reflow does not say so when only blank space is left", !fullAtEnd.stoppedEarly)

let keepers = "a{b:'x;y{z}';c:#{a;b}d:e;f:@{g;h}}" + String(repeating: rule, count: 300)
let keptText = CSSReflow.reflow(keepers, limit: 5000, maxLines: 5000, lineComments: true).text
expect("reflow keeps apostrophe strings and interpolations whole",
       keptText.contains("b:'x;y{z}';\n") && keptText.contains("c:#{a;b}d:e;\n") && keptText.contains("f:@{g;h}\n"),
       brief(keptText))

let commentTail = " note " + String(repeating: "a{b:c;} ", count: 800) + "*/ .y{c:d;e:f}"
let afterBlock = CSSReflow.reflow("/* start\n" + commentTail, limit: 5000, maxLines: 5000, lineComments: false).text
    .components(separatedBy: "\n")
let blockOK = afterBlock.count > 2 && afterBlock[1].hasPrefix(" note a{b:c;} a{b:c;}") && afterBlock[1].hasSuffix("*/ .y{")
    && afterBlock[2] == "  c:d;"
expect("reflow copies a long line inside a block comment as it is, and breaks what follows", blockOK,
       brief(afterBlock.prefix(4).map { String($0.prefix(40)) }.joined(separator: "|")))
let notAComment = "// note { with ; and } inside"
let urlWithSlashes = ".x{background:url(//cdn/a.png);color:red}"
let withSlashes = String(repeating: rule, count: 250) + urlWithSlashes + notAComment + "\n.after{color:blue}\n"
let scssFlow = CSSReflow.reflow(withSlashes, limit: 5000, maxLines: 5000, lineComments: true).text
expect("reflow keeps a // comment whole where the dialect has them", scssFlow.contains(notAComment + "\n"), brief(scssFlow))
expect("reflow does not take // in an unquoted url for a comment",
       scssFlow.contains("background:url(//cdn/a.png);\n") && scssFlow.contains("color:red\n"), brief(scssFlow))
let cssFlow = CSSReflow.reflow(withSlashes, limit: 5000, maxLines: 5000, lineComments: false).text
expect("reflow gives // no meaning in plain CSS", cssFlow.contains("// note {\n"), brief(cssFlow))
let lessInterp = CSSReflow.reflow(String(repeating: ".a-@{b}{color:red;margin:0 auto}", count: 200), limit: 5000,
                                  maxLines: 5000, lineComments: true).text
expect("reflow keeps a Less @{...} whole", lessInterp.contains(".a-@{b}{\n") && !lessInterp.contains(".a-@{\n"), brief(lessInterp))
let indented = CSSReflow.reflow("    " + String(repeating: rule, count: 120), limit: 5000, maxLines: 5000, lineComments: false).text
    .components(separatedBy: "\n")
expect("reflow keeps the indent the long line already had",
       indented.first == "    .x{" && indented.dropFirst().first == "      color:red;" && indented.contains("    }"),
       brief(indented.prefix(3).joined(separator: "|")))
let deepIndent = CSSReflow.reflow(String(repeating: " ", count: 100) + String(repeating: rule, count: 120), limit: 5000,
                                  maxLines: 5000, lineComments: false).text.components(separatedBy: "\n")
expect("reflow keeps at most 40 characters of a long line's own indent",
       deepIndent.first == String(repeating: " ", count: 40) + ".x{", brief(deepIndent.first.map { String($0.prefix(60)) } ?? ""))
let ruleLine = String(repeating: rule, count: 250)
let openAfterURL = CSSReflow.reflow("a{b:url(//x)} /* open\n" + ruleLine + "\n*/ .y{c:d}", limit: 5000,
                                    maxLines: 5000, lineComments: true).text.components(separatedBy: "\n")
expect("reflow sees a /* opened after a // in a url, and leaves the long line in it as it is",
       openAfterURL.count == 3 && openAfterURL[1] == ruleLine, brief(openAfterURL.map { String($0.prefix(30)) }.joined(separator: "|")))

let fenced = render(.markdown, fixture("css.md", "```css\na:hover { color: red; } // c\n```\n\n```sass\n.a\n  b: c\n```\n"))
expectRendered("CSS and Sass blocks in Markdown", fenced, contains: ["a:hover { color: red; } // c", "b: c"])

}

// MARK: - damaged copies of the samples

print("Damaged copies of every sample, \(iterations) each, seed \(seed)")
let damagedFiles = onlyDamaged
    ? try FileManager.default.contentsOfDirectory(at: samples, includingPropertiesForKeys: nil)
        .filter { !skipped.contains($0.lastPathComponent) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    : sampleFiles
let damagedKinds = damagedFiles.flatMap { sample -> [(URL, Kind)] in
    let kind = Kind.of(sample)
    return kind == .markdown ? [(sample, .markdown), (sample, .markdownSource)] : [(sample, kind)]
}
for (sample, kind) in damagedKinds {
    let name = sample.lastPathComponent + (kind == .markdownSource ? ", source" : "")
    let outcome = child(["fuzz", kind.rawValue, sample.path, String(seed), String(iterations), scratch.path],
                        timeout: max(120, Double(iterations)))
    let last = outcome.output.split(separator: "\n").last.map(String.init) ?? "?"
    if outcome.crashed || outcome.timedOut || outcome.status != 0 {
        let iteration = last == "SLOW" ? outcome.output.split(separator: "\n").dropLast().last.map(String.init) ?? "?" : last
        expect("damaged \(name)", false,
               "\(last == "SLOW" ? "took over 4 s" : outcome.summary) at iteration \(iteration); rebuild it with: "
               + "build/qltest mutate samples/\(sample.lastPathComponent) \(seed) \(iteration) "
               + "/tmp/\(sample.lastPathComponent)")
    } else {
        expect("damaged \(name)", true)
    }
}

}

print(failures.isEmpty ? "\n\(passed) checks passed" : "\n\(passed) passed, \(failures.count) failed:")
for failure in failures { print("  - \(failure)") }
exit(failures.isEmpty ? 0 : 1)
