// MARK: - Snap Compute (FIP: Snap Compute, farcasterorg Discussion #21)
//
// A snap is an interactive embed: a cast carries a snap URL, the client
// fetches it as a SnapResponse, and renders the snap's UI. Server-driven
// snaps answer over HTTP; Snap Compute snaps carry a program that runs
// locally in a sandbox (SnapVM) and renders without a round-trip.
//
// What this file implements (finite mode only):
// - Farcaster Snap embed rendering, separate from the app's own
//   Score Square composing: a cast embed URL is fetched with
//   `Accept: application/vnd.farcaster.snap+json` (content
//   negotiation is how a snap server knows to answer SnapResponse
//   JSON instead of its HTML page), the `ui` catalog is rendered
//   natively, inputs are collected, and `on.press` actions run:
//   submit (JFS-signed POST, response replaces the card), open_url,
//   open_snap, compose_cast (prefilled composer), paginator moves.
//   Wallet/profile/channel actions have no native route here yet and
//   say so instead of failing silently.
// - SnapResponse decoding (version / theme / compute / ui).
// - A minimal SnapScript interpreter for finite SnapScript snaps.
//   It runs the snap's `main` in-process, with an in-memory
//   shared-state store, and produces a render spec.
// - A native SwiftUI renderer for the render spec's element types
//   (stack, text, bar_chart, toggle_group, button).
// - SnapCardView: the feed card that fetches a snap URL and runs it.
//
// What it does NOT do (yet):
// - SnapVM bytecode execution. A fetched snap that carries only
//   `compute.bytecode` (base64url) renders its static `ui` when one is
//   present, and otherwise reports that bytecode is not supported.
//   A fetched snap may carry SnapScript source, which the
//   interpreter runs directly. A compiler to bytecode is a separate
//   piece of work.
// - Continuous execution (tick loop, sessions, checkpoints), bundle
//   submission, or capability approval. Shared state here is local to
//   the device; it is not yet submitted to the node as a bundle.
//
// The emulator: I could not find a standalone Snap Compute emulator in
// the FIP or a related PR. The FIP is a specification; the only pinned
// reference implementation it names is Berkeley SoftFloat, for
// floating-point arithmetic, not a SnapVM. The interpreter follows
// the FIP's own examples (Poll, Section 4.6; Platformer/Asteroids,
// Appendix 13, are continuous and not yet run).

import Foundation
import SwiftUI

// MARK: - JSON value

/// An arbitrary JSON value, for SnapResponse `ui` props and the render
/// spec. The FIP's UI spec is a JSON tree (root + elements), and props
/// carry strings, numbers, booleans, arrays and nested maps.
indirect enum SnapJSON: Decodable, Hashable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([SnapJSON])
    case object([String: SnapJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Int64.self) { self = .int(v); return }
        if let v = try? c.decode(Double.self) { self = .double(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        if let v = try? c.decode([SnapJSON].self) { self = .array(v); return }
        if let v = try? c.decode([String: SnapJSON].self) { self = .object(v); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a JSON value")
    }

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var int: Int64? { if case .int(let i) = self { return i }; return nil }
    var double: Double? {
        if case .double(let d) = self { return d }
        if case .int(let i) = self { return Double(i) }
        return nil
    }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var array: [SnapJSON]? { if case .array(let a) = self { return a }; return nil }
    var object: [String: SnapJSON]? { if case .object(let o) = self { return o }; return nil }
    func child(_ key: String) -> SnapJSON? { object?[key] }
}

// MARK: - SnapResponse

/// The snap envelope (FIP Section 2). `ui` is the static render spec;
/// `compute` is the optional program. A snap with neither is not a snap.
struct SnapResponse: Decodable {
    var version: String?
    var theme: SnapTheme?
    var effects: [String]?
    var compute: SnapCompute?
    var ui: SnapJSON?

    struct SnapTheme: Decodable {
        var accent: String?
    }

    struct SnapCompute: Decodable {
        var bytecode: String?
        var entrypoint: String?
        var executionMode: String?
        var gasLimit: Int64?
        var capabilities: [String]?
        var exports: [String]?
        var stateSchema: [String: String]?
    }

    /// A real snap: a supported spec version and a ui tree with a
    /// root and elements (compute snaps carry that static ui too).
    /// Arbitrary JSON that merely has a `ui` key is not a snap.
    var isSnap: Bool {
        guard let version, ["1.0", "2.0", "2.1"].contains(version),
              let ui, ui.child("root")?.string != nil,
              ui.child("elements")?.object != nil else { return false }
        return true
    }
    var hasCompute: Bool { compute?.bytecode != nil }
}

/// A snap the app can run. A fetched snap is identified by its URL; a
/// bundled example is identified by its id and carries SnapScript source
/// (the interpreter runs source; there is no bytecode compiler yet).
struct SnapDefinition: Identifiable, Hashable {
    var id: String
    var url: URL
    var title: String
    var source: String?
    var response: SnapResponse?
    /// Score Square match from a published snap JSON (Castrater).
    /// Nil for the old query-param snaps; the view falls back to
    /// parsing the match out of the URL.
    var scoreSquareMatch: ScoreSquareMatch? = nil

    static let scoreSquareURL = URL(string: "https://final-whistle.app/snaps/score-square")!
    static let isoglassSquareURL = URL(string: "https://final-whistle.app/snaps/isoglass-square")!

    // Identity is the id: two definitions with the same id are the
    // same snap. The conformance is manual because the response is
    // not Hashable, so it is ignored (as is the source).
    static func == (lhs: SnapDefinition, rhs: SnapDefinition) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Snap shared state (local, per snap instance)

/// Shared + per-user state for one snap instance, keyed by the snap URL.
/// This is the local stand-in for the protocol's SnapSharedState /
/// SnapUserState (RootPrefix 55/56). It lives in memory on the device;
/// nothing is submitted to the node yet, so votes here are visible to
/// this device only.
final class SnapStateStore {
    nonisolated(unsafe) static let shared = SnapStateStore()
    private let lock = NSLock()
    /// snap URL -> key -> fid -> JSON-encoded value string
    private var shared: [String: [String: [Int64: String]]] = [:]
    /// snap URL -> fid -> key -> JSON-encoded value string
    private var user: [String: [Int64: [String: String]]] = [:]

    private init() {}

    func sharedSet(snap: String, key: String, fid: Int64, value: String) {
        lock.withLock { shared[snap, default: [:]][key, default: [:]][fid] = value }
    }
    func sharedAll(snap: String, key: String) -> [Int64: String] {
        lock.withLock { shared[snap]?[key] ?? [:] }
    }
    func sharedCount(snap: String, key: String) -> Int64 {
        lock.withLock { Int64(shared[snap]?[key]?.count ?? 0) }
    }
    func sharedByFid(snap: String, key: String, fid: Int64) -> String? {
        lock.withLock { shared[snap]?[key]?[fid] }
    }
    func userSet(snap: String, fid: Int64, key: String, value: String) {
        lock.withLock { user[snap, default: [:]][fid, default: [:]][key] = value }
    }
    func userGet(snap: String, fid: Int64, key: String) -> String? {
        lock.withLock { user[snap]?[fid]?[key] }
    }
}

// MARK: - SnapScript value

/// A SnapScript runtime value. Maps are string-keyed; a fid-keyed map
/// (from @shared_get_all) stores the fid as its decimal string, and
/// @map_keys returns those strings, so `all_votes[fid]` indexes cleanly.
indirect enum SnapValue: Hashable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([SnapValue])
    case map([String: SnapValue])

    var isNull: Bool { if case .null = self { return true }; return false }
    var asBool: Bool {
        switch self {
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .double(let d): return d != 0
        case .string(let s): return !s.isEmpty
        case .null: return false
        default: return true
        }
    }
    var asString: String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d): return SnapValue.formatDouble(d)
        case .string(let s): return s
        case .array(let a): return "[" + a.map { $0.asString }.joined(separator: ", ") + "]"
        case .map: return "{map}"
        }
    }
    static func formatDouble(_ d: Double) -> String {
        if d == d.rounded() && abs(d) < 1e15 { return String(Int64(d)) }
        return String(d)
    }
    func toJSON() -> SnapJSON {
        switch self {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .int(let i): return .int(i)
        case .double(let d): return .double(d)
        case .string(let s): return .string(s)
        case .array(let a): return .array(a.map { $0.toJSON() })
        case .map(let m): return .object(m.mapValues { $0.toJSON() })
        }
    }
    static func fromJSON(_ j: SnapJSON) -> SnapValue {
        switch j {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .int(let i): return .int(i)
        case .double(let d): return .double(d)
        case .string(let s): return .string(s)
        case .array(let a): return .array(a.map { fromJSON($0) })
        case .object(let o): return .map(o.mapValues { fromJSON($0) })
        }
    }
    /// Encode as a compact JSON string (how shared state stores values).
    func jsonString() -> String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .string(let s):
            var out = "\""
            for ch in s {
                switch ch {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\t": out += "\\t"
                default: out.append(ch)
                }
            }
            return out + "\""
        case .array(let a): return "[" + a.map { $0.jsonString() }.joined(separator: ",") + "]"
        case .map(let m):
            let parts = m.keys.sorted().map { k in "\"\(k)\":\(m[k]!.jsonString())" }
            return "{" + parts.joined(separator: ",") + "}"
        }
    }
    /// Foundation value for JSONSerialization (snap POST inputs).
    var anyValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map { $0.anyValue }
        case .map(let m): return m.mapValues { $0.anyValue }
        }
    }
    /// Parse a JSON-encoded string back into a value (shared-state read).
    static func fromJSONString(_ s: String) -> SnapValue {
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let json = snapJSON(from: obj) else { return .string(s) }
        return fromJSON(json)
    }
}

private func snapJSON(from obj: Any) -> SnapJSON? {
    switch obj {
    case is NSNull: return .null
    case let b as Bool: return .bool(b)
    case let n as NSNumber:
        // JSONSerialization gives NSNumber for both ints and doubles.
        let d = n.doubleValue
        if d == d.rounded() && abs(d) < 9e15 { return .int(n.int64Value) }
        return .double(d)
    case let s as String: return .string(s)
    case let a as [Any]: return .array(a.compactMap { snapJSON(from: $0) })
    case let d as [String: Any]:
        var out: [String: SnapJSON] = [:]
        for (k, v) in d { if let j = snapJSON(from: v) { out[k] = j } }
        return .object(out)
    default: return nil
    }
}

// MARK: - SnapScript lexer

enum SnapToken: Equatable {
    case ident(String)
    case int(Int64)
    case double(Double)
    case string(String)
    case symbol(String)
    case eof
}

struct SnapLexer {
    private let src: [Character]
    private var i = 0

    init(_ source: String) { src = Array(source) }

    mutating func tokenize() throws -> [SnapToken] {
        var out: [SnapToken] = []
        while i < src.count {
            let c = src[i]
            if c.isWhitespace { i += 1; continue }
            if c == "/" && peek(1) == "/" { while i < src.count && src[i] != "\n" { i += 1 }; continue }
            if c == "/" && peek(1) == "*" {
                i += 2
                while i < src.count && !(src[i] == "*" && peek(1) == "/") { i += 1 }
                i += 2; continue
            }
            if c == "\"" {
                var s = ""
                i += 1
                while i < src.count && src[i] != "\"" {
                    if src[i] == "\\" && i + 1 < src.count {
                        let e = src[i + 1]
                        switch e {
                        case "n": s.append("\n")
                        case "t": s.append("\t")
                        case "r": s.append("\r")
                        case "\"": s.append("\"")
                        case "\\": s.append("\\")
                        default: s.append(e)
                        }
                        i += 2
                    } else { s.append(src[i]); i += 1 }
                }
                i += 1
                out.append(.string(s)); continue
            }
            if c.isNumber || (c == "-" && peek(1)?.isNumber == true && (out.last.map { isValueEnd($0) } ?? false) == false) {
                // A leading '-' is part of a number only at expression start.
                var j = i
                var num = ""
                if src[j] == "-" { num.append("-"); j += 1 }
                var isDouble = false
                while j < src.count && (src[j].isNumber || src[j] == ".") {
                    if src[j] == "." { isDouble = true }
                    num.append(src[j]); j += 1
                }
                i = j
                if isDouble, let d = Double(num) { out.append(.double(d)) }
                else if let v = Int64(num) { out.append(.int(v)) }
                else { throw SnapError.parse("bad number \(num)") }
                continue
            }
            if c.isLetter || c == "_" {
                var j = i
                var name = ""
                while j < src.count && (src[j].isLetter || src[j].isNumber || src[j] == "_") {
                    name.append(src[j]); j += 1
                }
                i = j
                out.append(.ident(name)); continue
            }
            if c == "@" {
                var j = i + 1
                var name = ""
                while j < src.count && (src[j].isLetter || src[j].isNumber || src[j] == "_") {
                    name.append(src[j]); j += 1
                }
                i = j
                out.append(.ident("@" + name)); continue
            }
            let two = String([c, peek(1) ?? " "])
            if ["==", "!=", "<=", ">=", "&&", "||", "??", "+=", "-="].contains(two) {
                out.append(.symbol(two)); i += 2; continue
            }
            out.append(.symbol(String(c))); i += 1
        }
        out.append(.eof)
        return out
    }

    private func peek(_ n: Int) -> Character? {
        let k = i + n
        return k < src.count ? src[k] : nil
    }
    private func isValueEnd(_ t: SnapToken) -> Bool {
        switch t {
        case .int, .double, .string, .eof: return true
        case .ident(let s): return s != "true" && s != "false" && s != "null" ? true : true
        case .symbol(let s): return s == ")" || s == "]" || s == "}"
        }
    }
}

enum SnapError: Error, LocalizedError {
    case parse(String)
    case runtime(String)
    var errorDescription: String? {
        switch self {
        case .parse(let m): return "Snap parse: \(m)"
        case .runtime(let m): return "Snap: \(m)"
        }
    }
}

// MARK: - SnapScript parser

/// AST for the SnapScript subset the finite example snaps use.
indirect enum SnapExpr {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case ident(String)
    case array([SnapExpr])
    case map([(String, SnapExpr)])
    case index(SnapExpr, SnapExpr)
    case field(SnapExpr, String)
    case call(String, [SnapExpr])
    case syscall(String, [SnapExpr])
    case unary(String, SnapExpr)
    case binary(String, SnapExpr, SnapExpr)
    case coalesce(SnapExpr, SnapExpr)
}

indirect enum SnapStmt {
    case expr(SnapExpr)
    case letDecl(name: String, mutable: Bool, value: SnapExpr)
    case assign(target: SnapExpr, value: SnapExpr)
    case ifStmt(cond: SnapExpr, then: [SnapStmt], elseIfs: [(SnapExpr, [SnapStmt])], elseBody: [SnapStmt]?)
    case forStmt(name: String, iter: SnapExpr, body: [SnapStmt])
    case whileStmt(cond: SnapExpr, body: [SnapStmt])
    case returnStmt(SnapExpr?)
    case fnDecl(name: String, params: [String], body: [SnapStmt], exported: Bool)
}

struct SnapParser {
    private var toks: [SnapToken]
    private var i = 0

    init(_ tokens: [SnapToken]) { toks = tokens }

    mutating func parseProgram() throws -> [SnapStmt] {
        var out: [SnapStmt] = []
        while peek() != .eof {
            // Skip stray semicolons and type/struct/session declarations.
            if matchSymbol(";") { continue }
            if matchIdent("struct") { try skipStruct(); continue }
            if matchIdent("session") { try skipSessionVar(); continue }
            if let s = try parseStmt() { out.append(s) }
        }
        return out
    }

    private mutating func skipStruct() throws {
        // struct Name { field: type; ... }
        _ = try expectIdent()
        try expectSymbol("{")
        var depth = 1
        while depth > 0 {
            guard peek() != .eof else { throw SnapError.parse("unterminated struct") }
            if matchSymbol("{") { depth += 1 } else if matchSymbol("}") { depth -= 1 } else { i += 1 }
        }
    }

    private mutating func skipSessionVar() throws {
        // session var name: Type = expr
        _ = try expectIdent() // var
        _ = try expectIdent()
        if matchSymbol(":") { _ = try expectIdent() }
        if matchSymbol("=") { _ = try parseExpr() }
        _ = matchSymbol(";")
    }

    private mutating func parseStmt() throws -> SnapStmt? {
        if matchIdent("export") {
            guard matchIdent("fn") else { throw SnapError.parse("export must precede fn") }
            return try parseFn(exported: true)
        }
        if matchIdent("fn") { return try parseFn(exported: false) }
        if matchIdent("let") || peekIsIdent("var") {
            let mutable = matchIdent("var")
            if !mutable { _ = matchIdent("let") }
            let name = try expectIdent()
            if matchSymbol(":") {
                // type annotation: skip one type token (possibly `map<...>`).
                try skipType()
            }
            try expectSymbol("=")
            let v = try parseExpr()
            _ = matchSymbol(";")
            return .letDecl(name: name, mutable: mutable, value: v)
        }
        if matchIdent("if") { return try parseIf() }
        if matchIdent("for") {
            let name = try expectIdent()
            guard matchIdent("in") else { throw SnapError.parse("for needs 'in'") }
            let iter = try parseExpr()
            let body = try parseBlock()
            return .forStmt(name: name, iter: iter, body: body)
        }
        if matchIdent("while") {
            let cond = try parseExpr()
            let body = try parseBlock()
            return .whileStmt(cond: cond, body: body)
        }
        if matchIdent("return") {
            if peek() == .symbol(";") || peek() == .symbol("}") || peek() == .eof {
                _ = matchSymbol(";")
                return .returnStmt(nil)
            }
            let v = try parseExpr()
            _ = matchSymbol(";")
            return .returnStmt(v)
        }
        // Expression statement, or an assignment `target = value`.
        let e = try parseExpr()
        if matchSymbol("=") {
            let v = try parseExpr()
            _ = matchSymbol(";")
            return .assign(target: e, value: v)
        }
        if matchSymbol("+=") {
            let v = try parseExpr()
            _ = matchSymbol(";")
            return .assign(target: e, value: .binary("+", e, v))
        }
        _ = matchSymbol(";")
        return .expr(e)
    }

    private mutating func parseFn(exported: Bool) throws -> SnapStmt {
        let name = try expectIdent()
        try expectSymbol("(")
        var params: [String] = []
        while peek() != .symbol(")") {
            let p = try expectIdent()
            params.append(p)
            if matchSymbol(":") { try skipType() }
            if !matchSymbol(",") { break }
        }
        try expectSymbol(")")
        // Optional return type: `-> Type`
        if matchSymbol("-") {
            guard matchSymbol(">") else { throw SnapError.parse("expected ->") }
            try skipType()
        }
        let body = try parseBlock()
        return .fnDecl(name: name, params: params, body: body, exported: exported)
    }

    private mutating func parseIf() throws -> SnapStmt {
        let cond = try parseExpr()
        let then = try parseBlock()
        var elseIfs: [(SnapExpr, [SnapStmt])] = []
        var elseBody: [SnapStmt]? = nil
        while matchIdent("else") {
            if matchIdent("if") {
                let c = try parseExpr()
                let b = try parseBlock()
                elseIfs.append((c, b))
            } else {
                elseBody = try parseBlock()
                break
            }
        }
        return .ifStmt(cond: cond, then: then, elseIfs: elseIfs, elseBody: elseBody)
    }

    private mutating func parseBlock() throws -> [SnapStmt] {
        try expectSymbol("{")
        var out: [SnapStmt] = []
        while peek() != .symbol("}") {
            guard peek() != .eof else { throw SnapError.parse("unterminated block") }
            if matchSymbol(";") { continue }
            if let s = try parseStmt() { out.append(s) }
        }
        _ = matchSymbol("}")
        return out
    }

    private mutating func skipType() throws {
        // A type is an identifier, optionally with `<...>` generics.
        _ = try expectIdent()
        if matchSymbol("<") {
            var depth = 1
            while depth > 0 {
                guard peek() != .eof else { throw SnapError.parse("unterminated type") }
                if matchSymbol("<") { depth += 1 } else if matchSymbol(">") { depth -= 1 } else { i += 1 }
            }
        }
    }

    // MARK: Expressions (precedence climbing)

    mutating func parseExpr() throws -> SnapExpr { try parseCoalesce() }

    private mutating func parseCoalesce() throws -> SnapExpr {
        var lhs = try parseOr()
        while matchSymbol("??") {
            let rhs = try parseOr()
            lhs = .coalesce(lhs, rhs)
        }
        return lhs
    }
    private mutating func parseOr() throws -> SnapExpr {
        var lhs = try parseAnd()
        while matchSymbol("||") { lhs = .binary("||", lhs, try parseAnd()) }
        return lhs
    }
    private mutating func parseAnd() throws -> SnapExpr {
        var lhs = try parseEquality()
        while matchSymbol("&&") { lhs = .binary("&&", lhs, try parseEquality()) }
        return lhs
    }
    private mutating func parseEquality() throws -> SnapExpr {
        var lhs = try parseCompare()
        while true {
            if matchSymbol("==") { lhs = .binary("==", lhs, try parseCompare()) }
            else if matchSymbol("!=") { lhs = .binary("!=", lhs, try parseCompare()) }
            else { break }
        }
        return lhs
    }
    private mutating func parseCompare() throws -> SnapExpr {
        var lhs = try parseAdd()
        while true {
            if matchSymbol("<") { lhs = .binary("<", lhs, try parseAdd()) }
            else if matchSymbol(">") { lhs = .binary(">", lhs, try parseAdd()) }
            else if matchSymbol("<=") { lhs = .binary("<=", lhs, try parseAdd()) }
            else if matchSymbol(">=") { lhs = .binary(">=", lhs, try parseAdd()) }
            else { break }
        }
        return lhs
    }
    private mutating func parseAdd() throws -> SnapExpr {
        var lhs = try parseMul()
        while true {
            if matchSymbol("+") { lhs = .binary("+", lhs, try parseMul()) }
            else if matchSymbol("-") { lhs = .binary("-", lhs, try parseMul()) }
            else { break }
        }
        return lhs
    }
    private mutating func parseMul() throws -> SnapExpr {
        var lhs = try parseUnary()
        while true {
            if matchSymbol("*") { lhs = .binary("*", lhs, try parseUnary()) }
            else if matchSymbol("/") { lhs = .binary("/", lhs, try parseUnary()) }
            else if matchSymbol("%") { lhs = .binary("%", lhs, try parseUnary()) }
            else { break }
        }
        return lhs
    }
    private mutating func parseUnary() throws -> SnapExpr {
        if matchSymbol("!") { return .unary("!", try parseUnary()) }
        if matchSymbol("-") { return .unary("-", try parseUnary()) }
        return try parsePostfix()
    }
    private mutating func parsePostfix() throws -> SnapExpr {
        var e = try parsePrimary()
        while true {
            if matchSymbol("[") {
                let idx = try parseExpr()
                try expectSymbol("]")
                e = .index(e, idx)
            } else if matchSymbol(".") {
                let f = try expectIdent()
                e = .field(e, f)
            } else { break }
        }
        return e
    }
    private mutating func parsePrimary() throws -> SnapExpr {
        let t = peek()
        switch t {
        case .int(let v): i += 1; return .int(v)
        case .double(let v): i += 1; return .double(v)
        case .string(let s): i += 1; return .string(s)
        case .ident(let name):
            i += 1
            if name == "true" { return .bool(true) }
            if name == "false" { return .bool(false) }
            if name == "null" { return .null }
            if name.hasPrefix("@") {
                try expectSymbol("(")
                let args = try parseArgs()
                try expectSymbol(")")
                return .syscall(String(name.dropFirst()), args)
            }
            if matchSymbol("(") {
                let args = try parseArgs()
                try expectSymbol(")")
                return .call(name, args)
            }
            return .ident(name)
        case .symbol("("):
            i += 1
            let e = try parseExpr()
            try expectSymbol(")")
            return e
        case .symbol("["):
            i += 1
            var items: [SnapExpr] = []
            while peek() != .symbol("]") {
                items.append(try parseExpr())
                if !matchSymbol(",") { break }
            }
            try expectSymbol("]")
            return .array(items)
        case .symbol("{"):
            i += 1
            var pairs: [(String, SnapExpr)] = []
            while peek() != .symbol("}") {
                let key: String
                switch peek() {
                case .string(let s): i += 1; key = s
                case .ident(let s): i += 1; key = s
                default: throw SnapError.parse("map key must be a string or identifier")
                }
                try expectSymbol(":")
                let v = try parseExpr()
                pairs.append((key, v))
                if !matchSymbol(",") { break }
            }
            try expectSymbol("}")
            return .map(pairs)
        default:
            throw SnapError.parse("unexpected token \(t)")
        }
    }
    private mutating func parseArgs() throws -> [SnapExpr] {
        var out: [SnapExpr] = []
        while peek() != .symbol(")") {
            out.append(try parseExpr())
            if !matchSymbol(",") { break }
        }
        return out
    }

    // MARK: Token helpers
    private func peek() -> SnapToken { toks[min(i, toks.count - 1)] }
    private func peekIsIdent(_ s: String) -> Bool {
        if case .ident(let n) = peek() { return n == s }
        return false
    }
    @discardableResult
    private mutating func matchSymbol(_ s: String) -> Bool {
        if peek() == .symbol(s) { i += 1; return true }
        return false
    }
    @discardableResult
    private mutating func matchIdent(_ s: String) -> Bool {
        if case .ident(let n) = peek(), n == s { i += 1; return true }
        return false
    }
    private mutating func expectSymbol(_ s: String) throws {
        guard matchSymbol(s) else { throw SnapError.parse("expected '\(s)', got \(peek())") }
    }
    private mutating func expectIdent() throws -> String {
        if case .ident(let n) = peek() { i += 1; return n }
        throw SnapError.parse("expected identifier, got \(peek())")
    }
}

// MARK: - SnapScript evaluator

/// Runs a finite SnapScript program. The entrypoint is `main(action,
/// inputs, button_index)`. Side effects (shared-state writes, emitted
/// casts) and the final render spec are collected on the runtime.
final class SnapRuntime {
    let snapID: String
    let selfFID: Int64
    private var functions: [String: ([String], [SnapStmt])] = [:]
    private var globals: [String: SnapValue] = [:]
    private(set) var renderSpec: SnapValue?
    private(set) var emittedCasts: [String] = []
    private var gasUsed: Int64 = 0
    private let gasLimit: Int64

    init(snapID: String, selfFID: Int64, gasLimit: Int64 = 1_000_000) {
        self.snapID = snapID
        self.selfFID = selfFID
        self.gasLimit = gasLimit
    }

    /// Run `main(action, inputs, button_index)` and return the render spec.
    func run(source: String, action: String, inputs: [String: SnapValue], buttonIndex: Int64) throws -> SnapValue? {
        var lexer = SnapLexer(source)
        let tokens = try lexer.tokenize()
        var parser = SnapParser(tokens)
        let stmts = try parser.parseProgram()
        for s in stmts {
            if case .fnDecl(let name, let params, let body, _) = s {
                functions[name] = (params, body)
            }
        }
        guard let (params, body) = functions["main"] else {
            throw SnapError.runtime("no main() entrypoint")
        }
        var env = Env()
        let args: [SnapValue] = [.string(action), .map(inputs), .int(buttonIndex)]
        for (idx, p) in params.enumerated() {
            env.define(p, idx < args.count ? args[idx] : .null, mutable: false)
        }
        _ = try execBlock(body, env: env)
        return renderSpec
    }

    // MARK: Statements
    private func execBlock(_ stmts: [SnapStmt], env: Env) throws -> SnapValue? {
        for s in stmts {
            if let r = try execStmt(s, env: env) { return r }
        }
        return nil
    }
    private func execStmt(_ s: SnapStmt, env: Env) throws -> SnapValue? {
        gasUsed += 1
        if gasUsed > gasLimit { throw SnapError.runtime("gas limit exceeded") }
        switch s {
        case .expr(let e):
            _ = try eval(e, env: env)
            return nil
        case .letDecl(let name, let mutable, let value):
            env.define(name, try eval(value, env: env), mutable: mutable)
            return nil
        case .assign(let target, let value):
            let v = try eval(value, env: env)
            try assign(target, v, env: env)
            return nil
        case .ifStmt(let cond, let then, let elseIfs, let elseBody):
            if try eval(cond, env: env).asBool { return try execBlock(then, env: env) }
            for (c, b) in elseIfs where try eval(c, env: env).asBool {
                return try execBlock(b, env: env)
            }
            if let eb = elseBody { return try execBlock(eb, env: env) }
            return nil
        case .forStmt(let name, let iter, let body):
            let v = try eval(iter, env: env)
            let items: [SnapValue]
            switch v {
            case .array(let a): items = a
            case .map(let m): items = m.keys.sorted().map { .string($0) }
            default: throw SnapError.runtime("for over non-iterable")
            }
            let child = Env(parent: env)
            for item in items {
                child.define(name, item, mutable: false)
                if let r = try execBlock(body, env: child) { return r }
            }
            return nil
        case .whileStmt(let cond, let body):
            var guardCount = 0
            while try eval(cond, env: env).asBool {
                guardCount += 1
                if guardCount > 100_000 { throw SnapError.runtime("while loop ran too long") }
                if let r = try execBlock(body, env: env) { return r }
            }
            return nil
        case .returnStmt(let e):
            if let e { return try eval(e, env: env) }
            return .null
        case .fnDecl:
            return nil // already registered
        }
    }
    private func assign(_ target: SnapExpr, _ value: SnapValue, env: Env) throws {
        switch target {
        case .ident(let name):
            try env.set(name, value)
        case .index(let base, let idx):
            var b = try eval(base, env: env)
            let k = try eval(idx, env: env)
            guard case .map(var m) = b else { throw SnapError.runtime("index-assign on non-map") }
            m[k.asString] = value
            b = .map(m)
            try assign(base, b, env: env)
        default:
            throw SnapError.runtime("cannot assign to this target")
        }
    }

    // MARK: Expressions
    private func eval(_ e: SnapExpr, env: Env) throws -> SnapValue {
        gasUsed += 1
        if gasUsed > gasLimit { throw SnapError.runtime("gas limit exceeded") }
        switch e {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .int(let v): return .int(v)
        case .double(let v): return .double(v)
        case .string(let s): return .string(s)
        case .ident(let name):
            if let v = env.lookup(name) { return v }
            if let v = globals[name] { return v }
            throw SnapError.runtime("undefined variable \(name)")
        case .array(let items):
            return .array(try items.map { try eval($0, env: env) })
        case .map(let pairs):
            var out: [String: SnapValue] = [:]
            for (k, v) in pairs { out[k] = try eval(v, env: env) }
            return .map(out)
        case .index(let base, let idx):
            let b = try eval(base, env: env)
            let k = try eval(idx, env: env)
            switch b {
            case .map(let m): return m[k.asString] ?? .null
            case .array(let a):
                if case .int(let i) = k, i >= 0, i < Int64(a.count) { return a[Int(i)] }
                return .null
            default: return .null
            }
        case .field(let base, let f):
            let b = try eval(base, env: env)
            if case .map(let m) = b { return m[f] ?? .null }
            return .null
        case .call(let name, let args):
            return try callFunction(name, args, env: env)
        case .syscall(let name, let args):
            return try syscall(name, args, env: env)
        case .unary(let op, let v):
            let val = try eval(v, env: env)
            switch op {
            case "!": return .bool(!val.asBool)
            case "-":
                if case .int(let i) = val { return .int(-i) }
                if case .double(let d) = val { return .double(-d) }
                throw SnapError.runtime("cannot negate \(val)")
            default: throw SnapError.runtime("unknown unary \(op)")
            }
        case .binary(let op, let l, let r):
            return try binary(op, l, r, env: env)
        case .coalesce(let l, let r):
            let lv = try eval(l, env: env)
            if lv.isNull { return try eval(r, env: env) }
            return lv
        }
    }

    private func binary(_ op: String, _ l: SnapExpr, _ r: SnapExpr, env: Env) throws -> SnapValue {
        // Short-circuit && and ||. The left side is bound first: `!try`
        // is not valid in an `if` condition, so the value is named
        // before it is negated.
        if op == "&&" {
            let lv = try eval(l, env: env)
            if !lv.asBool { return .bool(false) }
            return .bool(try eval(r, env: env).asBool)
        }
        if op == "||" {
            let lv = try eval(l, env: env)
            if lv.asBool { return .bool(true) }
            return .bool(try eval(r, env: env).asBool)
        }
        let lv = try eval(l, env: env)
        let rv = try eval(r, env: env)
        switch op {
        case "+":
            if case .string = lv { return .string(lv.asString + rv.asString) }
            if case .string = rv { return .string(lv.asString + rv.asString) }
            if case .int(let a) = lv, case .int(let b) = rv { return .int(a + b) }
            if case .double(let a) = lv, case .double(let b) = rv { return .double(a + b) }
            if case .int(let a) = lv, case .double(let b) = rv { return .double(Double(a) + b) }
            if case .double(let a) = lv, case .int(let b) = rv { return .double(a + Double(b)) }
            throw SnapError.runtime("cannot add \(lv) and \(rv)")
        case "-":
            if case .int(let a) = lv, case .int(let b) = rv { return .int(a - b) }
            if case .double(let a) = lv, case .double(let b) = rv { return .double(a - b) }
            if case .int(let a) = lv, case .double(let b) = rv { return .double(Double(a) - b) }
            if case .double(let a) = lv, case .int(let b) = rv { return .double(a - Double(b)) }
            throw SnapError.runtime("cannot subtract \(lv) and \(rv)")
        case "*":
            if case .int(let a) = lv, case .int(let b) = rv { return .int(a * b) }
            if case .double(let a) = lv, case .double(let b) = rv { return .double(a * b) }
            if case .int(let a) = lv, case .double(let b) = rv { return .double(Double(a) * b) }
            if case .double(let a) = lv, case .int(let b) = rv { return .double(a * Double(b)) }
            throw SnapError.runtime("cannot multiply \(lv) and \(rv)")
        case "/":
            if case .int(let a) = lv, case .int(let b) = rv, b != 0 { return .int(a / b) }
            if case .double(let a) = lv, case .double(let b) = rv, b != 0 { return .double(a / b) }
            throw SnapError.runtime("division by zero or bad types")
        case "%":
            if case .int(let a) = lv, case .int(let b) = rv, b != 0 { return .int(a % b) }
            throw SnapError.runtime("cannot modulo \(lv) and \(rv)")
        case "==": return .bool(lv == rv)
        case "!=": return .bool(lv != rv)
        case "<": return .bool(compare(lv, rv) < 0)
        case ">": return .bool(compare(lv, rv) > 0)
        case "<=": return .bool(compare(lv, rv) <= 0)
        case ">=": return .bool(compare(lv, rv) >= 0)
        default: throw SnapError.runtime("unknown operator \(op)")
        }
    }
    private func compare(_ a: SnapValue, _ b: SnapValue) -> Int {
        switch (a, b) {
        case (.int(let x), .int(let y)): return x < y ? -1 : (x > y ? 1 : 0)
        case (.double(let x), .double(let y)): return x < y ? -1 : (x > y ? 1 : 0)
        case (.int(let x), .double(let y)): return Double(x) < y ? -1 : (Double(x) > y ? 1 : 0)
        case (.double(let x), .int(let y)): return x < Double(y) ? -1 : (x > Double(y) ? 1 : 0)
        case (.string(let x), .string(let y)): return x < y ? -1 : (x > y ? 1 : 0)
        default: return 0
        }
    }

    private func callFunction(_ name: String, _ args: [SnapExpr], env: Env) throws -> SnapValue {
        let vals = try args.map { try eval($0, env: env) }
        // Builtins (not @-prefixed in SnapScript).
        switch name {
        case "to_str": return .string(vals.first?.asString ?? "null")
        case "to_int":
            if case .int(let i) = vals.first { return .int(i) }
            if case .double(let d) = vals.first { return .int(Int64(d)) }
            if case .string(let s) = vals.first, let i = Int64(s) { return .int(i) }
            return .null
        case "len":
            if case .array(let a) = vals.first { return .int(Int64(a.count)) }
            if case .string(let s) = vals.first { return .int(Int64(s.count)) }
            if case .map(let m) = vals.first { return .int(Int64(m.count)) }
            return .int(0)
        default: break
        }
        guard let (params, body) = functions[name] else {
            throw SnapError.runtime("unknown function \(name)")
        }
        let child = Env()
        for (idx, p) in params.enumerated() {
            child.define(p, idx < vals.count ? vals[idx] : .null, mutable: false)
        }
        return try execBlock(body, env: child) ?? .null
    }

    private func syscall(_ name: String, _ args: [SnapExpr], env: Env) throws -> SnapValue {
        let vals = try args.map { try eval($0, env: env) }
        switch name {
        case "self_fid": return .int(selfFID)
        case "render":
            if let spec = vals.first { renderSpec = spec }
            return .null
        case "shared_set":
            guard vals.count >= 2 else { throw SnapError.runtime("@shared_set needs key and value") }
            SnapStateStore.shared.sharedSet(snap: snapID, key: vals[0].asString, fid: selfFID, value: vals[1].jsonString())
            return .null
        case "shared_get_all":
            guard let key = vals.first?.asString else { return .map([:]) }
            let all = SnapStateStore.shared.sharedAll(snap: snapID, key: key)
            var out: [String: SnapValue] = [:]
            for (fid, js) in all { out[String(fid)] = SnapValue.fromJSONString(js) }
            return .map(out)
        case "shared_count":
            guard let key = vals.first?.asString else { return .int(0) }
            return .int(SnapStateStore.shared.sharedCount(snap: snapID, key: key))
        case "shared_get_by_fid":
            guard vals.count >= 2, let key = vals.first?.asString else { return .null }
            if case .int(let fid) = vals[1],
               let js = SnapStateStore.shared.sharedByFid(snap: snapID, key: key, fid: fid) {
                return SnapValue.fromJSONString(js)
            }
            return .null
        case "user_set":
            guard vals.count >= 2 else { throw SnapError.runtime("@user_set needs key and value") }
            SnapStateStore.shared.userSet(snap: snapID, fid: selfFID, key: vals[0].asString, value: vals[1].jsonString())
            return .null
        case "user_get":
            guard let key = vals.first?.asString else { return .null }
            if let js = SnapStateStore.shared.userGet(snap: snapID, fid: selfFID, key: key) {
                return SnapValue.fromJSONString(js)
            }
            return .null
        case "map_keys":
            if case .map(let m) = vals.first { return .array(m.keys.sorted().map { .string($0) }) }
            return .array([])
        case "emit_cast":
            if let text = vals.first?.asString { emittedCasts.append(text) }
            return .null
        case "ui_scene", "ui_update":
            // Continuous-mode scene syscalls; no-op in finite v1.
            return .null
        default:
            throw SnapError.runtime("unknown syscall @\(name)")
        }
    }

    /// A lexical scope. `define` creates a binding; `set` walks parents.
    final class Env {
        private var vars: [String: (SnapValue, Bool)] = [:]
        private let parent: Env?
        init(parent: Env? = nil) { self.parent = parent }
        func define(_ name: String, _ value: SnapValue, mutable: Bool) { vars[name] = (value, mutable) }
        func lookup(_ name: String) -> SnapValue? {
            if let v = vars[name] { return v.0 }
            return parent?.lookup(name)
        }
        func set(_ name: String, _ value: SnapValue) throws {
            if let cur = vars[name] {
                guard cur.1 else { throw SnapError.runtime("cannot assign to let \(name)") }
                vars[name] = (value, true)
                return
            }
            guard let p = parent else { throw SnapError.runtime("undefined variable \(name)") }
            try p.set(name, value)
        }
    }
}

// MARK: - Render spec

/// The UI tree a snap produces: a root element id plus a map of element
/// id -> element. Element types in v1: stack, text, bar_chart,
/// toggle_group, button. Props are the element's `props` map; children
/// are element ids (stacks only).
struct SnapRenderSpec {
    struct Element {
        var type: String
        var props: [String: SnapValue]
        var children: [String]
        /// Event bindings, e.g. `on: {press: {action: "submit",
        /// params: {target: "..."}}}`. Empty for static elements and
        /// for SnapScript-produced specs.
        var on: [String: SnapValue] = [:]
    }
    var root: String
    var elements: [String: Element]
    /// `ui.state`: author-supplied values `$state` / `$template`
    /// references resolve against, alongside the collected inputs.
    var state: [String: SnapValue] = [:]

    init?(value: SnapValue) {
        guard case .map(let m) = value,
              case .string(let root) = m["root"],
              case .map(let elMap) = m["elements"] else { return nil }
        var els: [String: Element] = [:]
        for (id, ev) in elMap {
            guard case .map(let em) = ev,
                  case .string(let type) = em["type"] else { continue }
            var props: [String: SnapValue] = [:]
            if case .map(let pm) = em["props"] { props = pm }
            var children: [String] = []
            if case .array(let arr) = em["children"] {
                children = arr.compactMap { if case .string(let s) = $0 { return s }; return nil }
            }
            var on: [String: SnapValue] = [:]
            if case .map(let om) = em["on"] { on = om }
            els[id] = Element(type: type, props: props, children: children, on: on)
        }
        self.root = root
        self.elements = els
        if case .map(let sm) = m["state"] { self.state = sm }
    }
    init?(json: SnapJSON) { self.init(value: SnapValue.fromJSON(json)) }
}

// MARK: - Snap fetching

/// Fetches a URL and decides whether it is a snap.
///
/// Content negotiation is the whole trick: the same URL serves an
/// HTML page to a browser and SnapResponse JSON to a client that
/// asks with `Accept: application/vnd.farcaster.snap+json`. Without
/// that header a snap embed looks like any other link and falls back
/// to a link preview — which is what happened to the Snap Compute
/// host's Score Square casts in this feed.
///
/// The first fetch is anonymous: probing every link embed in the feed
/// must not hand a signed identity to arbitrary hosts. Only once the
/// anonymous answer proves the URL is a snap does a signed-in viewer
/// re-fetch with a JFS `X-Snap-Payload` header, so the snap can
/// personalize (your vote, your squares). Results are cached per URL
/// and viewer FID so the feed does not re-fetch on every scroll.
enum SnapFetcher {
    static let mediaType = "application/vnd.farcaster.snap+json"
    nonisolated(unsafe) private static var cache: [String: SnapDefinition?] = [:]
    private static let lock = NSLock()

    @MainActor
    static func fetch(url: URL, identity: IdentityStore? = nil, parentCast: Cast? = nil) async -> SnapDefinition? {
        let fid = identity?.activeFIDValue ?? 0
        let key = "\(fid)|\(url.absoluteString)"
        if let c = lock.withLock({ cache[key] }) { return c }
        let def: SnapDefinition?
        if url.absoluteString.hasPrefix(SnapDefinition.scoreSquareURL.absoluteString) {
            // Score Square: the match travels in the URL query
            // (?home=ARS&away=CHE). The grid is native SwiftUI
            // (ScoreSquareView); this is the app's own composed snap,
            // not a fetched Farcaster Snap embed.
            def = SnapDefinition(
                id: "score-square",
                url: url,
                title: "Score Square",
                source: nil,
                response: nil
            )
        } else if url.absoluteString.hasPrefix(SnapDefinition.isoglassSquareURL.absoluteString) {
            // IsoGlass Square fallback link: same match-in-query shape
            // as Score Square, rendered by IsoGlassSquareView instead.
            def = SnapDefinition(
                id: "isoglass-square",
                url: url,
                title: "IsoGlass Square",
                source: nil,
                response: nil
            )
        } else {
            def = await fetchRemote(url: url, identity: identity, parentCast: parentCast)
        }
        lock.withLock { cache[key] = def }
        return def
    }

    /// The JFS payload a snap server receives, on an authenticated GET
    /// (no inputs) and on a submit POST (with inputs). `audience` is
    /// the target origin, so a payload signed for one snap host cannot
    /// be replayed at another.
    static func payload(fid: UInt64, target: URL, parentCast: Cast?, inputs: [String: Any]? = nil) -> [String: Any] {
        var surface: [String: Any] = ["type": "standalone"]
        if let parentCast {
            let hash = parentCast.hash.hasPrefix("0x") ? parentCast.hash : "0x" + parentCast.hash
            surface = [
                "type": "cast",
                "cast": ["hash": hash, "author": ["fid": parentCast.author.fid.value]],
            ]
        }
        var payload: [String: Any] = [
            "timestamp": Int64(Date().timeIntervalSince1970),
            "audience": origin(of: target),
            "user": ["fid": fid],
            "surface": surface,
        ]
        if let inputs {
            payload["fid"] = fid
            payload["inputs"] = inputs
        }
        return payload
    }

    static func origin(of url: URL) -> String {
        var origin = "\(url.scheme ?? "https")://\(url.host ?? "")"
        if let port = url.port { origin += ":\(port)" }
        return origin
    }

    private static func request(url: URL, method: String = "GET") -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(mediaType, forHTTPHeaderField: "Accept")
        req.setValue("FinalWhistle/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8
        return req
    }

    /// One snap GET. Returns the decoded response only when the answer
    /// really is a snap; HTML, images, 404s and other JSON are nil and
    /// the caller falls back to the normal link preview.
    @MainActor
    private static func getSnap(url: URL, identity: IdentityStore?, parentCast: Cast?, authenticated: Bool) async -> SnapResponse? {
        var req = request(url: url)
        if authenticated, let identity, let fid = identity.activeFIDValue {
            let payload = payload(fid: fid, target: url, parentCast: parentCast)
            guard let signed = try? identity.signSnapPayload(payload) else { return nil }
            req.setValue(signed.compact, forHTTPHeaderField: "X-Snap-Payload")
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= 2_000_000 else { return nil }
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if ct.contains("text/html") || ct.hasPrefix("image/") { return nil }
        guard let decoded = try? JSONDecoder().decode(SnapResponse.self, from: data),
              decoded.isSnap else { return nil }
        return decoded
    }

    @MainActor
    private static func fetchRemote(url: URL, identity: IdentityStore?, parentCast: Cast?) async -> SnapDefinition? {
        // Our own published snap JSON (Castrater): a Score Square match,
        // composed in the app. Checked on the anonymous answer first so
        // that path never changes; it is not a SnapResponse.
        var req = request(url: url)
        req.setValue("application/json, \(mediaType)", forHTTPHeaderField: "Accept")
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           data.count <= 2_000_000 {
            let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if !ct.contains("text/html"), !ct.hasPrefix("image/"),
               let snap = try? JSONDecoder().decode(PublishedSnapJSON.self, from: data),
               snap.type == "score-square" || snap.type == "isoglass-square", let m = snap.match,
               let home = ClubRegistry.club(forCode: m.home),
               let away = ClubRegistry.club(forCode: m.away) {
                let match = ScoreSquareMatch(home: home, away: away, creatorFID: m.creator)
                return SnapDefinition(id: snap.type, url: url, title: snap.type == "isoglass-square" ? "IsoGlass Square" : "Score Square", source: nil, response: nil, scoreSquareMatch: match)
            }
            if !ct.contains("text/html"), !ct.hasPrefix("image/"),
               let decoded = try? JSONDecoder().decode(SnapResponse.self, from: data),
               decoded.isSnap {
                // Proven snap. A signed-in viewer gets the personalized
                // page; if that fails, the anonymous page still renders.
                if identity?.activeFIDValue != nil,
                   let personal = await getSnap(url: url, identity: identity, parentCast: parentCast, authenticated: true) {
                    return SnapDefinition(id: url.absoluteString, url: url, title: url.host ?? "Snap", source: nil, response: personal)
                }
                return SnapDefinition(id: url.absoluteString, url: url, title: url.host ?? "Snap", source: nil, response: decoded)
            }
        }
        return nil
    }

    /// A submit action: POST the collected inputs as a JFS envelope to
    /// the action target and decode the next snap page. Throws with a
    /// plain-language message the card can show.
    @MainActor
    static func submit(target: URL, inputs: [String: SnapValue], identity: IdentityStore, parentCast: Cast?) async throws -> SnapResponse {
        guard let fid = identity.activeFIDValue else {
            throw SnapError.runtime("Sign in to interact with this snap.")
        }
        var inputValues: [String: Any] = [:]
        for (name, value) in inputs where !value.isNull {
            inputValues[name] = value.anyValue
        }
        let payload = payload(fid: fid, target: target, parentCast: parentCast, inputs: inputValues)
        let signed = try identity.signSnapPayload(payload)
        var req = request(url: target, method: "POST")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = signed.envelope
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw SnapError.runtime("The snap server did not answer.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SnapError.runtime("The snap server refused that (\(http.statusCode)).")
        }
        guard data.count <= 2_000_000,
              let decoded = try? JSONDecoder().decode(SnapResponse.self, from: data),
              decoded.isSnap else {
            throw SnapError.runtime("The snap server sent a page this app cannot render.")
        }
        return decoded
    }
}

// MARK: - Example snaps (from the FIP)

/// Example snaps the composer can offer. Score Square is the only
/// one for now; add more later by appending to `all` (a scripted
/// snap is a SnapDefinition with `source`).
enum SnapExamples {
    /// Score Square: a 5x5 grid for one match. The match travels in
    /// the snap URL as ?home=ARS&away=CHE. The grid is a native
    /// SwiftUI view (ScoreSquareView); the subset interpreter has no
    /// grid element and no random shuffle yet. State is local in v1.
    static let scoreSquare = SnapDefinition(
        id: "score-square",
        url: SnapDefinition.scoreSquareURL,
        title: "Score Square",
        source: nil,
        response: nil
    )

    /// IsoGlass Square: the same 5x5 match game as Score Square,
    /// rendered as an isometric glass board (IsoGlassSquareView).
    /// Separate snap type and URL, so Score Square casts, state, and
    /// rendering are untouched.
    static let isoglassSquare = SnapDefinition(
        id: "isoglass-square",
        url: SnapDefinition.isoglassSquareURL,
        title: "IsoGlass Square",
        source: nil,
        response: nil
    )

    /// All examples the composer can offer. `runnable` is false for
    /// continuous snaps (they need a tick loop, not in v1).
    static let all: [(definition: SnapDefinition, runnable: Bool)] = [
        (scoreSquare, true),
        (isoglassSquare, true),
    ]
}

// MARK: - Snap card (feed)

/// An interactive snap card: a fetched Farcaster Snap embed rendered
/// natively, or a bundled SnapScript example run in-process.
///
/// Fetched snaps: the `ui` catalog renders as SwiftUI, inputs collect
/// into `inputs`, and `on.press` actions run for real — submit POSTs
/// the inputs JFS-signed and the response replaces the card,
/// compose_cast opens the composer prefilled, open_url / open_snap
/// navigate, paginator actions move locally. Actions with no native
/// route in this app (wallet, profile, channel, mini app) say so.
///
/// This is the embed renderer only. Composing the app's own Score
/// Square snap is a separate path (ComposeView + ScoreSquareView)
/// and is untouched by it.
struct SnapCardView: View {
    let definition: SnapDefinition
    var selfFID: Int64 = 0
    /// The cast this snap is attached to. It travels in the snap
    /// payload surface, and Score Square Finalize replies to it.
    /// Nil when the card renders without a parent cast.
    var parentCast: Cast? = nil

    @EnvironmentObject private var identity: IdentityStore
    @Environment(\.openURL) private var openURL

    @State private var spec: SnapRenderSpec?
    @State private var inputs: [String: SnapValue] = [:]
    @State private var error: String?
    @State private var notice: String?
    @State private var emitted: [String] = []
    @State private var isLoading = true
    @State private var isSubmitting = false
    @State private var currentURL: URL?
    @State private var accentName: String?
    @State private var paginatorPage = 0
    @State private var composePrefill: ComposePrefill?
    /// Pages open_snap navigated away from, for the back button.
    @State private var history: [(url: URL, spec: SnapRenderSpec, accent: String?)] = []

    private struct ComposePrefill: Identifiable {
        var id = UUID()
        var text: String
        var link: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if !history.isEmpty {
                    Button {
                        goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.fwLime)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                }
                Text("SNAP")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.fwLime)
                Text(definition.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.fwText)
                    .lineLimit(1)
                Spacer()
                if isSubmitting {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)

            if definition.id == "score-square" {
                ScoreSquareView(snapID: definition.url.absoluteString, match: definition.scoreSquareMatch ?? ScoreSquareMatch.from(url: definition.url), parentCast: parentCast)
            } else if definition.id == "isoglass-square" {
                IsoGlassSquareView(snapID: definition.url.absoluteString, match: definition.scoreSquareMatch ?? ScoreSquareMatch.from(url: definition.url), parentCast: parentCast)
            } else if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else if let spec {
                renderElement(id: spec.root, spec: spec)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            } else if let error {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.fwMuted)
                    .padding(12)
            }

            if let notice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.fwAccentSoft)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            if spec != nil, let error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.fwAccentSoft)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            if !emitted.isEmpty {
                ForEach(Array(emitted.enumerated()), id: \.offset) { _, text in
                    Text("Would post: \(text)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.fwMuted)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
            }
        }
        .background(Color.fwPanel)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.fwLine, lineWidth: 1))
        .task { await load() }
        .sheet(item: $composePrefill) { prefill in
            ComposeView(prefillText: prefill.text, prefillLink: prefill.link)
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: Loading and pages

    private func load() async {
        if definition.id == "score-square" || definition.id == "isoglass-square" {
            isLoading = false
            return
        }
        currentURL = definition.url
        if let source = definition.source {
            await run(source: source, action: "get", buttonIndex: 0)
        } else if let response = definition.response {
            apply(response: response, url: definition.url)
        } else {
            error = "This snap has no UI to show."
        }
        isLoading = false
    }

    /// Show a snap page: new spec, its theme accent, inputs reseeded
    /// from the page's own defaults.
    private func apply(response: SnapResponse, url: URL) {
        guard let ui = response.ui, let newSpec = SnapRenderSpec(json: ui) else {
            error = "This snap has no UI to show."
            return
        }
        spec = newSpec
        currentURL = url
        accentName = response.theme?.accent
        inputs = [:]
        seedDefaults(from: newSpec)
        paginatorPage = initialPaginatorPage(in: newSpec)
        error = nil
        notice = nil
    }

    private func goBack() {
        guard let previous = history.popLast() else { return }
        spec = previous.spec
        currentURL = previous.url
        accentName = previous.accent
        inputs = [:]
        seedDefaults(from: previous.spec)
        paginatorPage = initialPaginatorPage(in: previous.spec)
        error = nil
        notice = nil
    }

    private func initialPaginatorPage(in spec: SnapRenderSpec) -> Int {
        for element in spec.elements.values where element.type == "paginator" {
            return max(0, intProp(element, "initialPage", 0))
        }
        return 0
    }

    /// Input defaults the author declared (toggle defaultValue, switch
    /// defaultChecked, input/slider defaultValue) are the starting
    /// inputs, so a submit with no taps sends what the page showed.
    private func seedDefaults(from spec: SnapRenderSpec) {
        for element in spec.elements.values {
            guard let name = rawStringProp(element, "name") else { continue }
            switch element.type {
            case "toggle_group":
                if let value = element.props["defaultValue"] ?? element.props["selected"] {
                    inputs[name] = resolve(value, spec: spec)
                }
            case "switch":
                if let value = element.props["defaultChecked"] {
                    inputs[name] = resolve(value, spec: spec)
                }
            case "input", "slider":
                if let value = element.props["defaultValue"] {
                    inputs[name] = resolve(value, spec: spec)
                }
            default:
                break
            }
        }
    }

    // MARK: SnapScript (bundled examples)

    private func run(source: String, action: String, buttonIndex: Int64) async {
        let fid = identity.activeFIDValue.map { Int64($0) } ?? selfFID
        let runtime = SnapRuntime(snapID: definition.id, selfFID: fid)
        do {
            let out = try runtime.run(source: source, action: action, inputs: inputs, buttonIndex: buttonIndex)
            if let out, let newSpec = SnapRenderSpec(value: out) {
                spec = newSpec
            }
            emitted.append(contentsOf: runtime.emittedCasts)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    private func refreshScript() async {
        guard let source = definition.source else { return }
        await run(source: source, action: "get", buttonIndex: 0)
    }

    // MARK: Dynamic values ($state / $template)

    /// Resolve a prop or action param: `{ $state: "/inputs/board" }`
    /// reads a collected input (or ui.state), `{ $template: "claim
    /// ${/inputs/board}" }` interpolates. Everything else is literal.
    private func resolve(_ value: SnapValue, spec: SnapRenderSpec) -> SnapValue {
        switch value {
        case .map(let map):
            if map.count == 1, case .string(let path) = map["$state"] {
                return lookup(path: path, spec: spec) ?? .null
            }
            if map.count == 1, case .string(let template) = map["$template"] {
                return .string(interpolate(template, spec: spec))
            }
            return .map(map.mapValues { resolve($0, spec: spec) })
        case .array(let array):
            return .array(array.map { resolve($0, spec: spec) })
        default:
            return value
        }
    }

    private func lookup(path: String, spec: SnapRenderSpec) -> SnapValue? {
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first else { return nil }
        var current: SnapValue?
        if first == "inputs", parts.count > 1 {
            current = inputs[parts[1]]
            for part in parts.dropFirst(2) {
                if case .map(let map) = current { current = map[part] } else { return nil }
            }
            return current
        }
        current = spec.state[first] ?? inputs[first]
        for part in parts.dropFirst() {
            if case .map(let map) = current { current = map[part] } else { return nil }
        }
        return current
    }

    private func interpolate(_ template: String, spec: SnapRenderSpec) -> String {
        var result = ""
        var rest = Substring(template)
        while let open = rest.range(of: "${"), let close = rest.range(of: "}", range: open.upperBound..<rest.endIndex) {
            result += rest[..<open.lowerBound]
            let path = String(rest[open.upperBound..<close.lowerBound])
            if let value = lookup(path: path, spec: spec), !value.isNull {
                result += value.asString
            }
            rest = rest[close.upperBound...]
        }
        result += rest
        return result
    }

    // MARK: Actions

    private func pressAction(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> (action: String, params: [String: SnapValue])? {
        guard case .map(let press) = element.on["press"],
              case .string(let action) = press["action"] else { return nil }
        var params: [String: SnapValue] = [:]
        if case .map(let raw) = press["params"] {
            params = raw.mapValues { resolve($0, spec: spec) }
        }
        return (action, params)
    }

    private func runPress(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) async {
        guard let (action, params) = pressAction(element, spec: spec) else {
            // No action binding: a bundled SnapScript snap treats a
            // button tap as its "post" action.
            if let source = definition.source {
                await run(source: source, action: "post", buttonIndex: 0)
                await refreshScript()
            }
            return
        }
        error = nil
        notice = nil
        switch action {
        case "submit":
            await submit(params: params)
        case "open_url":
            if let target = paramURL(params, "target"), let url = URL(string: target) {
                openURL(url)
            }
        case "open_snap":
            await openSnap(params: params)
        case "compose_cast":
            let text = paramString(params, "text") ?? ""
            var link = ""
            if case .array(let embeds) = params["embeds"],
               case .string(let first) = embeds.first {
                link = first
            }
            composePrefill = ComposePrefill(text: text, link: link)
        case "paginator_next":
            paginatorPage += 1
        case "paginator_prev":
            paginatorPage = max(0, paginatorPage - 1)
        case "paginator_go_to":
            if case .int(let page) = params["page"] {
                paginatorPage = max(0, Int(page))
            }
        default:
            notice = "This snap's \(action) action isn't supported in Final Whistle yet."
        }
    }

    private func submit(params: [String: SnapValue]) async {
        guard let targetString = paramString(params, "target"),
              let base = currentURL,
              let target = URL(string: targetString, relativeTo: base)?.absoluteURL else {
            error = "This snap's submit target is not a valid URL."
            return
        }
        guard isSecureSnapURL(target) else {
            error = "This snap submits over plain HTTP, so Final Whistle won't sign it."
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let response = try await SnapFetcher.submit(
                target: target, inputs: inputs, identity: identity, parentCast: parentCast
            )
            apply(response: response, url: target)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func openSnap(params: [String: SnapValue]) async {
        guard let targetString = paramString(params, "target"),
              let base = currentURL,
              let target = URL(string: targetString, relativeTo: base)?.absoluteURL else {
            error = "This snap's target is not a valid URL."
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        guard let next = await SnapFetcher.fetch(url: target, identity: identity, parentCast: parentCast),
              let response = next.response else {
            error = "That link is not a snap this app can render."
            return
        }
        if let spec, let currentURL {
            history.append((url: currentURL, spec: spec, accent: accentName))
        }
        apply(response: response, url: target)
    }

    private func isSecureSnapURL(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        return url.host == "localhost" || url.host == "127.0.0.1"
    }

    private func paramString(_ params: [String: SnapValue], _ key: String) -> String? {
        if case .string(let value) = params[key], !value.isEmpty { return value }
        return nil
    }

    private func paramURL(_ params: [String: SnapValue], _ key: String) -> String? {
        paramString(params, key)
    }

    // MARK: Prop access

    private func rawStringProp(_ element: SnapRenderSpec.Element, _ key: String) -> String? {
        if case .string(let value) = element.props[key] { return value }
        return nil
    }

    private func stringProp(_ element: SnapRenderSpec.Element, _ key: String, _ fallback: String, spec: SnapRenderSpec? = nil) -> String {
        guard let raw = element.props[key] else { return fallback }
        let value = spec.map { resolve(raw, spec: $0) } ?? raw
        if case .string(let string) = value { return string }
        if value.isNull { return fallback }
        return value.asString
    }

    private func intProp(_ element: SnapRenderSpec.Element, _ key: String, _ fallback: Int) -> Int {
        if case .int(let value) = element.props[key] { return Int(value) }
        if case .double(let value) = element.props[key] { return Int(value) }
        return fallback
    }

    private func doubleProp(_ element: SnapRenderSpec.Element, _ key: String, _ fallback: Double) -> Double {
        if case .double(let value) = element.props[key] { return value }
        if case .int(let value) = element.props[key] { return Double(value) }
        return fallback
    }

    private func boolProp(_ element: SnapRenderSpec.Element, _ key: String, _ fallback: Bool = false) -> Bool {
        if case .bool(let value) = element.props[key] { return value }
        return fallback
    }

    private func gapPoints(_ element: SnapRenderSpec.Element, fallback: CGFloat = 8) -> CGFloat {
        switch element.props["gap"] {
        case .string(let gap):
            switch gap {
            case "none": return 0
            case "sm": return 6
            case "md": return 12
            case "lg": return 20
            default: return fallback
            }
        case .int(let gap):
            return CGFloat(gap)
        case .double(let gap):
            return CGFloat(gap)
        default:
            return fallback
        }
    }

    // MARK: Colours

    /// Snap palette names (dark-mode hexes from @farcaster/snap) and
    /// literal #rrggbb, resolved against the page accent.
    private func snapColor(_ token: String?) -> Color {
        guard let token, !token.isEmpty, token != "accent" else {
            return paletteColor(accentName) ?? Color.fwAccent
        }
        if token.hasPrefix("#") { return Color(hex: token) }
        return paletteColor(token) ?? Color.fwAccent
    }

    private func paletteColor(_ name: String?) -> Color? {
        switch name {
        case "gray": return Color(hex: "#908CAA")
        case "blue": return Color(hex: "#9CCFD8")
        case "red": return Color(hex: "#EB6F92")
        case "amber": return Color(hex: "#F6C177")
        case "green": return Color(hex: "#56D4A4")
        case "teal": return Color(hex: "#3E8FB0")
        case "purple": return Color(hex: "#C4A7E7")
        case "pink": return Color(hex: "#EBBCBA")
        default: return nil
        }
    }

    /// Readable text on a #rrggbb cell, by relative luminance.
    private func readableText(onHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        func linear(_ channel: UInt64) -> Double {
            let s = Double(channel) / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear((value >> 16) & 0xFF)
            + 0.7152 * linear((value >> 8) & 0xFF)
            + 0.0722 * linear(value & 0xFF)
        return luminance >= 0.5 ? Color.black.opacity(0.85) : Color.white.opacity(0.9)
    }

    private func iconSymbol(_ name: String) -> String {
        let map: [String: String] = [
            "arrow-right": "arrow.right", "arrow-left": "arrow.left",
            "external-link": "arrow.up.right.square", "chevron-right": "chevron.right",
            "check": "checkmark", "x": "xmark",
            "alert-triangle": "exclamationmark.triangle", "info": "info.circle",
            "clock": "clock", "heart": "heart", "message-circle": "bubble.left",
            "repeat": "repeat", "share": "square.and.arrow.up", "user": "person",
            "users": "person.2", "star": "star", "trophy": "trophy",
            "zap": "bolt", "flame": "flame", "gift": "gift", "image": "photo",
            "play": "play", "pause": "pause", "wallet": "wallet.pass",
            "coins": "dollarsign.circle", "plus": "plus", "minus": "minus",
            "refresh-cw": "arrow.clockwise", "bookmark": "bookmark",
            "thumbs-up": "hand.thumbsup", "thumbs-down": "hand.thumbsdown",
            "trending-up": "chart.line.uptrend.xyaxis",
            "trending-down": "chart.line.downtrend.xyaxis",
        ]
        return map[name] ?? "circle"
    }

    // MARK: Element rendering

    /// Renders one element by id. Returns AnyView, not `some View`:
    /// containers recurse into renderElement, and a recursive
    /// `@ViewBuilder` returning `some View` makes the opaque type
    /// define itself. Type-erasing each branch breaks the cycle.
    private func renderElement(id: String, spec: SnapRenderSpec) -> AnyView {
        guard let element = spec.elements[id] else { return AnyView(EmptyView()) }
        switch element.type {
        case "stack":
            return AnyView(stackView(element, spec: spec))
        case "text":
            return AnyView(textView(element, spec: spec))
        case "badge":
            return AnyView(badgeView(element, spec: spec))
        case "button":
            return AnyView(buttonView(element, spec: spec))
        case "switch":
            return AnyView(switchView(element, spec: spec))
        case "toggle_group":
            return AnyView(toggleGroupView(element, spec: spec))
        case "input":
            return AnyView(inputView(element, spec: spec))
        case "slider":
            return AnyView(sliderView(element, spec: spec))
        case "progress":
            return AnyView(progressView(element, spec: spec))
        case "separator":
            return AnyView(separatorView(element))
        case "icon":
            return AnyView(iconView(element, spec: spec))
        case "image":
            return AnyView(imageView(element, spec: spec))
        case "item":
            return AnyView(itemView(element, spec: spec))
        case "item_group":
            return AnyView(itemGroupView(element, spec: spec))
        case "bar_chart":
            return AnyView(barChartView(element, spec: spec))
        case "cell_grid":
            return AnyView(cellGridView(element, spec: spec))
        case "paginator":
            return AnyView(paginatorView(element, spec: spec))
        case "canvas":
            return AnyView(canvasView(element, spec: spec))
        default:
            return AnyView(
                Text("Unsupported snap element: \(element.type)")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.fwMuted)
            )
        }
    }

    private func stackView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let gap = gapPoints(element)
        let horizontal = rawStringProp(element, "direction") == "horizontal"
        let equalWidth = boolProp(element, "equalWidth")
        return Group {
            if horizontal {
                HStack(alignment: .top, spacing: gap) {
                    ForEach(element.children, id: \.self) { child in
                        renderElement(id: child, spec: spec)
                            .frame(maxWidth: equalWidth ? .infinity : nil)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(element.children, id: \.self) { child in
                        renderElement(id: child, spec: spec)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func textView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let content = stringProp(element, "content", stringProp(element, "value", "", spec: spec), spec: spec)
        let small = rawStringProp(element, "size") == "sm"
        let bold = rawStringProp(element, "weight") == "bold"
        let align = rawStringProp(element, "align")
        let alignment: TextAlignment = align == "center" ? .center : (align == "right" ? .trailing : .leading)
        let frameAlignment: Alignment = align == "center" ? .center : (align == "right" ? .trailing : .leading)
        return Text(content)
            .font(.system(size: small ? 13 : 15, weight: bold ? .semibold : .regular))
            .foregroundStyle(small && !bold ? Color.fwMuted : Color.fwText)
            .multilineTextAlignment(alignment)
            .lineLimit(element.props["maxLines"] == nil ? nil : intProp(element, "maxLines", 6))
            .frame(maxWidth: .infinity, alignment: frameAlignment)
    }

    private func badgeView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let color = snapColor(rawStringProp(element, "color"))
        let outline = rawStringProp(element, "variant") == "outline"
        return HStack(spacing: 4) {
            if let icon = rawStringProp(element, "icon") {
                Image(systemName: iconSymbol(icon)).font(.system(size: 11, weight: .semibold))
            }
            Text(stringProp(element, "label", "", spec: spec))
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(outline ? color : Color.black.opacity(0.85))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(outline ? Color.clear : color)
        .overlay(Capsule().stroke(color, lineWidth: outline ? 1 : 0))
        .clipShape(Capsule())
    }

    private func buttonView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let primary = rawStringProp(element, "variant") != "secondary"
        let disabled = boolProp(element, "disabled") || isSubmitting
        return Button {
            Task { await runPress(element, spec: spec) }
        } label: {
            HStack(spacing: 6) {
                if let icon = rawStringProp(element, "icon") {
                    Image(systemName: iconSymbol(icon)).font(.system(size: 14, weight: .semibold))
                }
                Text(stringProp(element, "label", "Submit", spec: spec))
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(primary ? Color.white : Color.fwText)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(primary ? snapColor(nil) : Color.fwPanelSoft)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .opacity(disabled ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func switchView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let name = rawStringProp(element, "name") ?? "switch"
        let binding = Binding<Bool>(
            get: {
                if case .bool(let value) = inputs[name] { return value }
                return boolProp(element, "defaultChecked")
            },
            set: { inputs[name] = .bool($0) }
        )
        return Toggle(isOn: binding) {
            Text(stringProp(element, "label", name, spec: spec))
                .font(.system(size: 15))
                .foregroundStyle(Color.fwText)
        }
        .tint(snapColor(nil))
    }

    private func toggleGroupView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let name = rawStringProp(element, "name") ?? "choice"
        let multiple = boolProp(element, "multiple")
        var options: [String] = []
        if case .array(let array) = element.props["options"] {
            options = array.compactMap { if case .string(let value) = $0 { return value }; return nil }
        }
        let selected: Set<String> = {
            switch inputs[name] {
            case .string(let value): return [value]
            case .array(let array):
                return Set(array.compactMap { if case .string(let value) = $0 { return value }; return nil })
            default: return []
            }
        }()
        return VStack(alignment: .leading, spacing: 6) {
            if let label = rawStringProp(element, "label") {
                Text(label).font(.system(size: 13)).foregroundStyle(Color.fwMuted)
            }
            ForEach(Array(stride(from: 0, to: options.count, by: 3)), id: \.self) { rowStart in
              HStack(spacing: 8) {
                ForEach(options[rowStart..<min(rowStart + 3, options.count)], id: \.self) { option in
                    let isSelected = selected.contains(option)
                    Button {
                        if multiple {
                            var next = selected
                            if isSelected { next.remove(option) } else { next.insert(option) }
                            inputs[name] = .array(options.filter { next.contains($0) }.map { .string($0) })
                        } else {
                            inputs[name] = .string(option)
                        }
                        if definition.source != nil {
                            Task { await refreshScript() }
                        }
                    } label: {
                        Text(option)
                            .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.white : Color.fwText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(isSelected ? snapColor(nil) : Color.fwPanelSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 999))
                    }
                    .buttonStyle(.plain)
                }
              }
            }
        }
    }

    private func inputView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let name = rawStringProp(element, "name") ?? "input"
        let binding = Binding<String>(
            get: {
                if case .string(let value) = inputs[name] { return value }
                return rawStringProp(element, "defaultValue") ?? ""
            },
            set: { inputs[name] = .string($0) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            if let label = rawStringProp(element, "label") {
                Text(label).font(.system(size: 13)).foregroundStyle(Color.fwMuted)
            }
            TextField(rawStringProp(element, "placeholder") ?? "", text: binding)
                .font(.system(size: 15))
                .foregroundStyle(Color.fwText)
                .keyboardType(rawStringProp(element, "type") == "number" ? .decimalPad : .default)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.fwPanelSoft)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func sliderView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let name = rawStringProp(element, "name") ?? "slider"
        let low = doubleProp(element, "min", 0)
        let high = max(low, doubleProp(element, "max", 100))
        let step = doubleProp(element, "step", 1)
        let binding = Binding<Double>(
            get: {
                switch inputs[name] {
                case .double(let value): return value
                case .int(let value): return Double(value)
                default: return doubleProp(element, "defaultValue", low)
                }
            },
            set: { inputs[name] = .double($0) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let label = rawStringProp(element, "label") {
                    Text(label).font(.system(size: 13)).foregroundStyle(Color.fwMuted)
                }
                Spacer()
                if boolProp(element, "showValue") {
                    Text(SnapValue.formatDouble(binding.wrappedValue))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.fwText)
                }
            }
            Slider(value: binding, in: low...high, step: step > 0 ? step : 1)
                .tint(snapColor(nil))
        }
    }

    private func progressView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let value = doubleProp(element, "value", 0)
        let maxValue = max(1, doubleProp(element, "max", 100))
        return VStack(alignment: .leading, spacing: 6) {
            if let label = rawStringProp(element, "label") {
                Text(label).font(.system(size: 13)).foregroundStyle(Color.fwMuted)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.fwLine)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(snapColor(rawStringProp(element, "color")))
                        .frame(width: geo.size.width * CGFloat(min(1, max(0, value / maxValue))))
                }
            }
            .frame(height: 8)
        }
    }

    private func separatorView(_ element: SnapRenderSpec.Element) -> some View {
        Group {
            if rawStringProp(element, "orientation") == "vertical" {
                Rectangle().fill(Color.fwLine).frame(width: 1)
            } else {
                Rectangle().fill(Color.fwLine).frame(height: 1)
            }
        }
    }

    private func iconView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        Image(systemName: iconSymbol(rawStringProp(element, "name") ?? "circle"))
            .font(.system(size: rawStringProp(element, "size") == "sm" ? 14 : 20, weight: .semibold))
            .foregroundStyle(snapColor(rawStringProp(element, "color")))
    }

    private func imageView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let aspectParts = (rawStringProp(element, "aspect") ?? "16:9").split(separator: ":")
        let ratio: CGFloat = {
            guard aspectParts.count == 2,
                  let width = Double(aspectParts[0]),
                  let height = Double(aspectParts[1]), height > 0 else { return 16.0 / 9.0 }
            return CGFloat(width / height)
        }()
        return ZStack(alignment: .bottomLeading) {
            AsyncImage(url: URL(string: stringProp(element, "url", "", spec: spec))) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    ZStack {
                        Color.fwPanelSoft
                        Image(systemName: "photo").foregroundStyle(Color.fwMuted)
                    }
                }
            }
            if rawStringProp(element, "title") != nil || rawStringProp(element, "subtitle") != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let title = rawStringProp(element, "title") {
                        Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.white)
                    }
                    if let subtitle = rawStringProp(element, "subtitle") {
                        Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.85))
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.45))
            }
        }
        .aspectRatio(ratio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func itemView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if case .map(let media) = element.props["media"] {
                if case .string(let variant) = media["variant"], variant == "image",
                   case .string(let urlString) = media["url"], let url = URL(string: urlString) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            Color.fwPanelSoft
                        }
                    }
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else if case .string(let name) = media["name"] {
                    Image(systemName: iconSymbol(name))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(snapColor(nil))
                        .frame(width: 40, height: 40)
                        .background(Color.fwPanelSoft)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(stringProp(element, "title", "", spec: spec))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.fwText)
                if let description = rawStringProp(element, "description") {
                    Text(description)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.fwMuted)
                }
            }
            Spacer()
            ForEach(element.children, id: \.self) { child in
                renderElement(id: child, spec: spec)
            }
        }
    }

    private func itemGroupView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        VStack(alignment: .leading, spacing: gapPoints(element, fallback: 10)) {
            ForEach(element.children, id: \.self) { child in
                renderElement(id: child, spec: spec)
                if boolProp(element, "separator"), child != element.children.last {
                    Rectangle().fill(Color.fwLine).frame(height: 1)
                }
            }
        }
        .padding(boolProp(element, "border") ? 12 : 0)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.fwLine, lineWidth: boolProp(element, "border") ? 1 : 0)
        )
    }

    private func barChartView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        var rows: [(label: String, value: Double, color: String?)] = []
        let rawBars = element.props["bars"] ?? element.props["data"]
        if case .array(let array) = rawBars {
            for item in array {
                guard case .map(let map) = item,
                      case .string(let label) = map["label"] else { continue }
                var value = 0.0
                if case .int(let int) = map["value"] { value = Double(int) }
                if case .double(let double) = map["value"] { value = double }
                var color: String?
                if case .string(let token) = map["color"] { color = token }
                rows.append((label, value, color))
            }
        }
        let maxValue = max(1, doubleProp(element, "max", doubleProp(element, "max_value", rows.map { $0.value }.max() ?? 1)))
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.label) { row in
                HStack(spacing: 8) {
                    Text(row.label)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.fwMuted)
                        .frame(width: 72, alignment: .leading)
                        .lineLimit(1)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 4).fill(Color.fwLine)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(snapColor(row.color ?? rawStringProp(element, "color")))
                                .frame(width: geo.size.width * CGFloat(min(1, row.value / maxValue)))
                        }
                    }
                    .frame(height: 14)
                    Text(SnapValue.formatDouble(row.value))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.fwText)
                        .frame(width: 32, alignment: .trailing)
                }
            }
        }
    }

    private func cellGridView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let cols = min(32, max(1, intProp(element, "cols", 5)))
        let rows = min(16, max(1, intProp(element, "rows", 5)))
        let name = rawStringProp(element, "name") ?? "grid_tap"
        let select = rawStringProp(element, "select") ?? "off"
        let square = rawStringProp(element, "cellAspectRatio") == "square"
        let rowHeight = CGFloat(intProp(element, "rowHeight", 28))
        let gap = gapPoints(element, fallback: 2)
        var cells: [String: [String: SnapValue]] = [:]
        if case .array(let array) = element.props["cells"] {
            for item in array {
                guard case .map(let map) = item else { continue }
                var row = 0
                var col = 0
                if case .int(let value) = map["row"] { row = Int(value) }
                if case .int(let value) = map["col"] { col = Int(value) }
                cells["\(row),\(col)"] = map
            }
        }
        let selected: Set<String> = {
            guard select != "off", case .string(let value) = inputs[name], !value.isEmpty else { return [] }
            return select == "multiple" ? Set(value.split(separator: "|").map(String.init)) : [value]
        }()
        let maxWidth: CGFloat? = {
            switch rawStringProp(element, "maxWidth") {
            case "sm": return 160
            case "md": return 220
            default: return nil
            }
        }()
        return VStack(spacing: gap) {
          ForEach(Array(0..<rows), id: \.self) { row in
            HStack(spacing: gap) {
              ForEach(Array(0..<cols), id: \.self) { col in
                cellButton(element, spec: spec, row: row, col: col, cell: cells["\(row),\(col)"],
                           selected: selected, name: name, select: select,
                           square: square, rowHeight: rowHeight)
              }
            }
          }
        }
        .padding(4)
        .background(Color.fwPanelSoft.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .frame(maxWidth: maxWidth)
        .frame(maxWidth: .infinity)
    }

    private func cellButton(
        _ element: SnapRenderSpec.Element, spec: SnapRenderSpec,
        row: Int, col: Int, cell: [String: SnapValue]?,
        selected: Set<String>, name: String, select: String,
        square: Bool, rowHeight: CGFloat
    ) -> some View {
        var content = ""
        var colorToken: String?
        var textToken: String?
        var wire = "\(row),\(col)"
        if case .string(let value) = cell?["content"] { content = value }
        if case .string(let value) = cell?["color"] { colorToken = value }
        if case .string(let value) = cell?["textColor"] { textToken = value }
        if case .string(let value) = cell?["value"] { wire = value }
        let isSelected = selected.contains(wire)
        let background = colorToken.map { snapColor($0) } ?? Color.white.opacity(0.05)
        let foreground: Color = {
            if let textToken { return snapColor(textToken) }
            if let colorToken, colorToken.hasPrefix("#") { return readableText(onHex: colorToken) }
            return Color.fwText
        }()
        return Button {
            if select == "multiple" {
                var next = selected
                if isSelected { next.remove(wire) } else { next.insert(wire) }
                inputs[name] = .string(next.sorted().joined(separator: "|"))
            } else {
                inputs[name] = .string(wire)
            }
            if select == "off", element.on["press"] != nil {
                Task { await runPress(element, spec: spec) }
            }
        } label: {
            Text(content)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: square ? nil : rowHeight)
                .aspectRatio(square ? 1 : nil, contentMode: .fit)
                .background(background)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.white, lineWidth: isSelected ? 2 : 0)
                )
        }
        .buttonStyle(.plain)
        .disabled(select == "off" && element.on["press"] == nil)
    }

    private func paginatorView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let pages = element.children
        let page = min(max(0, paginatorPage), max(0, pages.count - 1))
        let showControls = element.props["showControls"] == nil ? true : boolProp(element, "showControls")
        let showIndicators = element.props["showIndicators"] == nil ? true : boolProp(element, "showIndicators")
        return VStack(alignment: .leading, spacing: 10) {
            if pages.indices.contains(page) {
                renderElement(id: pages[page], spec: spec)
            }
            if showIndicators, pages.count > 1 {
                HStack(spacing: 6) {
                    ForEach(pages.indices, id: \.self) { index in
                        Circle()
                            .fill(index == page ? snapColor(nil) : Color.fwLine)
                            .frame(width: 7, height: 7)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            if showControls, pages.count > 1 {
                HStack {
                    Button("Previous") { paginatorPage = max(0, page - 1) }
                        .disabled(page == 0)
                    Spacer()
                    Button("Next") { paginatorPage = min(pages.count - 1, page + 1) }
                        .disabled(page >= pages.count - 1)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.fwLime)
            }
        }
    }

    /// Static canvas ops (rect / circle / line / text / polygon) in
    /// the snap's logical coordinate space, scaled to card width.
    /// Sprite ops and continuous-session controls are not drawn here;
    /// a compute snap still shows its static ui frame.
    private func canvasView(_ element: SnapRenderSpec.Element, spec: SnapRenderSpec) -> some View {
        let width = max(1, doubleProp(element, "width", 320))
        let height = max(1, doubleProp(element, "height", 240))
        var ops: [[String: SnapValue]] = []
        if case .array(let array) = element.props["ops"] {
            for item in array {
                if case .map(let map) = item { ops.append(map) }
            }
        }
        let background = rawStringProp(element, "background").map { snapColor($0) } ?? Color.fwPanelSoft
        return Canvas { context, size in
            let scaleX = size.width / CGFloat(width)
            let scaleY = size.height / CGFloat(height)
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: CGFloat(x) * scaleX, y: CGFloat(y) * scaleY)
            }
            func number(_ map: [String: SnapValue], _ key: String) -> Double {
                if case .int(let value) = map[key] { return Double(value) }
                if case .double(let value) = map[key] { return value }
                return 0
            }
            for op in ops {
                guard case .string(let kind) = op["op"] else { continue }
                var color = snapColor(nil)
                if case .string(let token) = op["color"] { color = snapColor(token) }
                let filled = op["fill"] != .bool(false)
                switch kind {
                case "rect":
                    let rect = CGRect(
                        x: CGFloat(number(op, "x")) * scaleX,
                        y: CGFloat(number(op, "y")) * scaleY,
                        width: CGFloat(number(op, "w")) * scaleX,
                        height: CGFloat(number(op, "h")) * scaleY
                    )
                    if filled {
                        context.fill(Path(rect), with: .color(color))
                    } else {
                        context.stroke(Path(rect), with: .color(color), lineWidth: 2)
                    }
                case "circle":
                    let radius = CGFloat(number(op, "r")) * scaleX
                    let center = point(number(op, "x"), number(op, "y"))
                    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    if filled {
                        context.fill(Path(ellipseIn: rect), with: .color(color))
                    } else {
                        context.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: 2)
                    }
                case "line":
                    var path = Path()
                    path.move(to: point(number(op, "x1"), number(op, "y1")))
                    path.addLine(to: point(number(op, "x2"), number(op, "y2")))
                    context.stroke(path, with: .color(color), lineWidth: max(1, CGFloat(number(op, "width")) * scaleX))
                case "polygon":
                    var coords: [Double] = []
                    if case .array(let array) = op["points"] {
                        for item in array {
                            if case .int(let value) = item { coords.append(Double(value)) }
                            if case .double(let value) = item { coords.append(value) }
                        }
                    }
                    guard coords.count >= 6 else { continue }
                    var path = Path()
                    path.move(to: point(coords[0], coords[1]))
                    var index = 2
                    while index + 1 < coords.count {
                        path.addLine(to: point(coords[index], coords[index + 1]))
                        index += 2
                    }
                    path.closeSubpath()
                    context.stroke(path, with: .color(color), lineWidth: max(1, CGFloat(number(op, "width")) * scaleX))
                case "text":
                    guard case .string(let text) = op["text"] else { continue }
                    let fontSize = max(8, CGFloat(number(op, "size") == 0 ? 14 : number(op, "size")) * scaleX)
                    let anchor: UnitPoint = {
                        if case .string(let align) = op["align"] {
                            if align == "center" { return .center }
                            if align == "right" { return .trailing }
                        }
                        return .leading
                    }()
                    context.draw(
                        Text(text).font(.system(size: fontSize)).foregroundColor(color),
                        at: point(number(op, "x"), number(op, "y")),
                        anchor: anchor
                    )
                default:
                    continue
                }
            }
        }
        .aspectRatio(CGFloat(width / height), contentMode: .fit)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
