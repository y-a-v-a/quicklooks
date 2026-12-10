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

// MARK: - what each previewer does with a file

enum Kind: String {
    case yaml, ini, json, jsonl, dockerfile, dotfile, sqlite, plist, xml, archive, classfile, impex, log, font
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
        expect("\(name): within \(seconds) s", took <= seconds, "took \(String(format: "%.2f", took)) s")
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
let skipped: Set<String> = ["README.md", "sample.sql", ".DS_Store"]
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
let undeclared = DotfileRenderer.mappedExtensions.subtracting(declaredExtensions).sorted()
expect("every highlighted extension is declared by the host app", undeclared.isEmpty,
       "in DotfileRenderer but not in CONFIG_EXTS or SOURCE_EXTS: \(undeclared.joined(separator: " "))")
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
               contains: ["function a", "more characters"], within: 1.5)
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

let htmlCell = String(repeating: "<p>text</p>", count: 600)
expectRendered("ImpEx with HTML in a long cell",
               render(.impex, fixture("html.impex", "INSERT_UPDATE Product;code[unique=true];description\n;p1;\(htmlCell)\n")),
               contains: ["1 header", "2 lines", "more characters"], lacks: ["line breaks added"])

}

// MARK: - damaged copies of the samples

print("Damaged copies of every sample, \(iterations) each, seed \(seed)")
let damagedFiles = onlyDamaged
    ? try FileManager.default.contentsOfDirectory(at: samples, includingPropertiesForKeys: nil)
        .filter { !skipped.contains($0.lastPathComponent) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    : sampleFiles
for sample in damagedFiles {
    let name = sample.lastPathComponent
    let outcome = child(["fuzz", Kind.of(sample).rawValue, sample.path, String(seed), String(iterations), scratch.path],
                        timeout: max(120, Double(iterations)))
    let last = outcome.output.split(separator: "\n").last.map(String.init) ?? "?"
    if outcome.crashed || outcome.timedOut || outcome.status != 0 {
        let iteration = last == "SLOW" ? outcome.output.split(separator: "\n").dropLast().last.map(String.init) ?? "?" : last
        expect("damaged \(name)", false,
               "\(last == "SLOW" ? "took over 4 s" : outcome.summary) at iteration \(iteration); rebuild it with: "
               + "build/qltest mutate samples/\(name) \(seed) \(iteration) /tmp/\(name)")
    } else {
        expect("damaged \(name)", true)
    }
}

}

print(failures.isEmpty ? "\n\(passed) checks passed" : "\n\(passed) passed, \(failures.count) failed:")
for failure in failures { print("  - \(failure)") }
exit(failures.isEmpty ? 0 : 1)
