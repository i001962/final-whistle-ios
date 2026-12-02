// MARK: - Snap Compute (FIP: Snap Compute, farcasterorg Discussion #21)
//
// A snap is an interactive embed: a cast carries a snap URL, the client
// fetches it as a SnapResponse, and renders the snap's UI. Server-driven
// snaps answer over HTTP; Snap Compute snaps carry a program that runs
// locally in a sandbox (SnapVM) and renders without a round-trip.
//
// What this file implements (v1, finite mode only):
// - SnapResponse decoding (version / theme / compute / ui).
// - A minimal SnapScript interpreter for the FIP's finite example snaps
//   (the Poll snap). It runs the snap's `main` in-process, with an
//   in-memory shared-state store, and produces a render spec.
// - A native SwiftUI renderer for the render spec's element types
//   (stack, text, bar_chart, toggle_group, button).
// - SnapCardView: the feed card that fetches a snap URL and runs it.
//
// What it does NOT do (yet):
// - SnapVM bytecode execution. A fetched snap that carries only
//   `compute.bytecode` (base64url) renders its static `ui` when one is
//   present, and otherwise reports that bytecode is not supported.
//   The bundled examples ship as SnapScript source, which the
//   interpreter runs directly. A compiler to bytecode is a separate
//   piece of work.
// - Continuous execution (tick loop, sessions, checkpoints), bundle
//   submission, or capability approval. Shared state here is local to
//   the device; it is not yet submitted to the node as a bundle.
//
// The emulator: I could not find a standalone Snap Compute emulator in
// the FIP or a related PR. The FIP is a specification; the only pinned
// reference implementation it names is Berkeley SoftFloat, for
// floating-point arithmetic, not a SnapVM. The example snaps below are
// taken from the FIP itself (Poll, Section 4.6; Platformer/Asteroids,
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
    var theme: [String: String]?
    var compute: SnapCompute?
    var ui: SnapJSON?

    struct SnapCompute: Decodable {
        var bytecode: String?
        var entrypoint: String?
        var executionMode: String?
        var gasLimit: Int64?
        var capabilities: [String]?
        var exports: [String]?
        var stateSchema: [String: String]?
    }

    var isSnap: Bool { ui != nil || compute != nil }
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

    static let pollURL = URL(string: "https://final-whistle.app/snaps/poll")!
    static let scoreSquareURL = URL(string: "https://final-whistle.app/snaps/score-square")!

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
    }
    var root: String
    var elements: [String: Element]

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
            els[id] = Element(type: type, props: props, children: children)
        }
        self.root = root
        self.elements = els
    }
    init?(json: SnapJSON) { self.init(value: SnapValue.fromJSON(json)) }
}

// MARK: - Snap fetching

/// Fetches a URL and decides whether it is a snap. A snap URL serves a
/// SnapResponse (JSON with `ui` and/or `compute`). Anything else (HTML,
/// an image, a 404) is not a snap and the caller falls back to the
/// normal link preview. Results are cached per URL so the feed does not
/// re-fetch on every scroll.
enum SnapFetcher {
    nonisolated(unsafe) private static var cache: [String: SnapDefinition?] = [:]
    private static let lock = NSLock()

    static func cached(_ url: URL) -> SnapDefinition?? {
        lock.withLock { cache[url.absoluteString] }
    }

    static func fetch(url: URL) async -> SnapDefinition? {
        if let c = cached(url) { return c }
        let def: SnapDefinition?
        if url.absoluteString == SnapDefinition.pollURL.absoluteString {
            def = SnapExamples.poll
        } else if url.absoluteString.hasPrefix(SnapDefinition.scoreSquareURL.absoluteString) {
            // Score Square: the match travels in the URL query
            // (?home=ARS&away=CHE). The grid is native SwiftUI
            // (ScoreSquareView); the subset interpreter has no grid
            // element and no random shuffle yet.
            def = SnapDefinition(
                id: "score-square",
                url: url,
                title: "Score Square",
                source: nil,
                response: nil
            )
        } else {
            def = await fetchRemote(url: url)
        }
        lock.withLock { cache[url.absoluteString] = def }
        return def
    }

    private static func fetchRemote(url: URL) async -> SnapDefinition? {
        var req = URLRequest(url: url)
        req.setValue("FinalWhistle/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        // A snap serves JSON. HTML (a normal web page) is not a snap.
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if ct.contains("text/html") { return nil }
        // Our own published snap JSON (Castrater): a Score Square match
        // or a Poll source. This is how snaps composed in the app now
        // travel; the old query-param / bundled forms still work. The
        // format is the standard Snap JSON v1 (docs/snap-json-format.md);
        // decoding also accepts the v0 shape (`id`, no `version`).
        if let snap = try? JSONDecoder().decode(PublishedSnapJSON.self, from: data) {
            if snap.type == "score-square", let m = snap.match,
               let home = ClubRegistry.club(forCode: m.home),
               let away = ClubRegistry.club(forCode: m.away) {
                let match = ScoreSquareMatch(home: home, away: away, creatorFID: m.creator)
                return SnapDefinition(id: "score-square", url: url, title: "Score Square", source: nil, response: nil, scoreSquareMatch: match)
            }
            if snap.type == "poll", let source = snap.source {
                return SnapDefinition(id: "poll", url: url, title: "Poll", source: source, response: nil)
            }
        }
        guard let decoded = try? JSONDecoder().decode(SnapResponse.self, from: data),
              decoded.isSnap else { return nil }
        return SnapDefinition(id: url.absoluteString, url: url, title: "Snap", source: nil, response: decoded)
    }
}

// MARK: - Example snaps (from the FIP)

/// The FIP's own example snaps. The Poll snap (Section 4.6) is the
/// finite-mode reference; the Platformer/Asteroids examples (Appendix
/// 13) are continuous and are listed here so the composer can offer
/// them, but they do not run in v1 (no tick loop yet).
enum SnapExamples {
    static let poll = SnapDefinition(
        id: "poll",
        url: SnapDefinition.pollURL,
        title: "Poll: Favorite color?",
        source: pollSource,
        response: nil
    )

    static let pollSource = """
    export fn main(action: str, inputs: map, button_index: i64) {
      if action == "post" {
        let choice = inputs["choice"]
        @shared_set("vote", choice)
        @emit_cast("I voted " + choice + " in the poll!")
      }
      let all_votes = @shared_get_all("vote")
      var counts = {}
      for fid in @map_keys(all_votes) {
        let v = all_votes[fid]
        counts[v] = (counts[v] ?? 0) + 1
      }
      let total = @shared_count("vote")
      let my_vote = @shared_get_by_fid("vote", @self_fid())
      @render({
        root: "main",
        elements: {
          main: { type: "stack", props: { gap: 8, padding: 16 }, children: ["title", "chart", "picker", "vote_btn"] },
          title: { type: "text", props: { value: "Poll: Favorite color? (" + to_str(total) + " votes)" } },
          chart: { type: "bar_chart", props: {
            data: [
              { label: "red", value: (counts["red"] ?? 0) },
              { label: "blue", value: (counts["blue"] ?? 0) },
              { label: "green", value: (counts["green"] ?? 0) }
            ],
            max_value: 10
          } },
          picker: { type: "toggle_group", props: {
            name: "choice",
            options: ["red", "blue", "green"],
            selected: my_vote
          } },
          vote_btn: { type: "button", props: { label: "Vote", value: "submit" } }
        }
      })
    }
    """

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

    /// All examples the composer can offer. `runnable` is false for the
    /// continuous ones (they need a tick loop, not in v1).
    static let all: [(definition: SnapDefinition, runnable: Bool)] = [
        (poll, true),
        (scoreSquare, true),
    ]
}

// MARK: - Snap card (feed)

/// An interactive snap card. Runs the snap's `main` in-process (finite
/// mode) and renders the resulting UI natively. Toggle selections feed
/// `inputs`; a button tap runs `main("post", inputs, button_index)` and
/// re-renders. Emitted casts are shown as a pending note, not posted
/// automatically.
struct SnapCardView: View {
    let definition: SnapDefinition
    var selfFID: Int64 = 0
    /// The cast this snap is attached to, so a snap can reply to it
    /// (Score Square Finalize posts the winners reply). Nil when the
    /// card renders without a parent cast.
    var parentCast: Cast? = nil

    @State private var spec: SnapRenderSpec?
    @State private var inputs: [String: SnapValue] = [:]
    @State private var error: String?
    @State private var emitted: [String] = []
    @State private var isLoading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("SNAP")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color(hex: "#a2e634"))
                Text(definition.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: "#f4f6ff"))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)

            if definition.id == "score-square" {
                ScoreSquareView(snapID: definition.url.absoluteString, match: definition.scoreSquareMatch ?? ScoreSquareMatch.from(url: definition.url), parentCast: parentCast)
            } else if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else if let error {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: "#a6abd0"))
                    .padding(12)
            } else if let spec {
                renderElement(id: spec.root, spec: spec)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }

            if !emitted.isEmpty {
                ForEach(Array(emitted.enumerated()), id: \.offset) { _, text in
                    Text("Would post: \(text)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: "#a6abd0"))
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
            }
        }
        .background(Color(hex: "#12162e"))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(hex: "#262c52"), lineWidth: 1))
        .task { await load() }
    }

    private func load() async {
        // Score Square is a native view, not SnapScript; nothing to run.
        if definition.id == "score-square" {
            isLoading = false
            return
        }
        if let source = definition.source {
            await run(source: source, action: "get", buttonIndex: 0)
        } else if let ui = definition.response?.ui, let s = SnapRenderSpec(json: ui) {
            spec = s
            isLoading = false
        } else if definition.response?.hasCompute == true {
            error = "This snap runs bytecode, which this build does not execute yet."
            isLoading = false
        } else {
            error = "This snap has no UI to show."
            isLoading = false
        }
    }

    private func run(source: String, action: String, buttonIndex: Int64) async {
        let runtime = SnapRuntime(snapID: definition.id, selfFID: selfFID)
        do {
            let out = try runtime.run(source: source, action: action, inputs: inputs, buttonIndex: buttonIndex)
            if let out, let s = SnapRenderSpec(value: out) { spec = s }
            // Emitted casts accumulate: a refresh ("get") after a vote
            // ("post") must not clear the cast the vote just emitted.
            emitted.append(contentsOf: runtime.emittedCasts)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    /// Renders one element by id. Returns AnyView, not `some View`:
    /// the stack case recurses into renderElement, and a recursive
    /// `@ViewBuilder` returning `some View` makes the opaque type
    /// define itself (the compiler cannot resolve the concrete type).
    /// Type-erasing each branch to AnyView breaks the cycle.
    private func renderElement(id: String, spec: SnapRenderSpec) -> AnyView {
        guard let el = spec.elements[id] else { return AnyView(EmptyView()) }
        switch el.type {
        case "stack":
            let gap = CGFloat(intProp(el, "gap", 8))
            let pad = CGFloat(intProp(el, "padding", 0))
            return AnyView(
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(el.children, id: \.self) { child in
                        renderElement(id: child, spec: spec)
                    }
                }
                .padding(pad)
            )
        case "text":
            return AnyView(
                Text(stringProp(el, "value", ""))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(hex: "#f4f6ff"))
            )
        case "bar_chart":
            return AnyView(barChart(el))
        case "toggle_group":
            return AnyView(toggleGroup(el))
        case "button":
            return AnyView(
                Button {
                    Task { await onButton(el) }
                } label: {
                    Text(stringProp(el, "label", "Submit"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color(hex: "#bd195d"))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            )
        default:
            return AnyView(
                Text("Unsupported snap element: \(el.type)")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(hex: "#a6abd0"))
            )
        }
    }

    private func barChart(_ el: SnapRenderSpec.Element) -> some View {
        let maxV = max(1, intProp(el, "max_value", 10))
        var rows: [(label: String, value: Int64)] = []
        if case .array(let arr) = el.props["data"] {
            for item in arr {
                if case .map(let m) = item,
                   case .string(let label) = m["label"] {
                    let v: Int64
                    if case .int(let i) = m["value"] { v = i }
                    else if case .double(let d) = m["value"] { v = Int64(d) }
                    else { v = 0 }
                    rows.append((label, v))
                }
            }
        }
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.label) { row in
                HStack(spacing: 8) {
                    Text(row.label)
                        .font(.system(size: 13))
                        .foregroundStyle(Color(hex: "#a6abd0"))
                        .frame(width: 44, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(hex: "#262c52"))
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(hex: "#bd195d"))
                                .frame(width: geo.size.width * CGFloat(row.value) / CGFloat(maxV))
                        }
                    }
                    .frame(height: 14)
                    Text("\(row.value)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(hex: "#f4f6ff"))
                        .frame(width: 24, alignment: .trailing)
                }
            }
        }
    }

    private func toggleGroup(_ el: SnapRenderSpec.Element) -> some View {
        let name = stringProp(el, "name", "choice")
        let options: [String] = {
            if case .array(let arr) = el.props["options"] {
                return arr.compactMap { if case .string(let s) = $0 { return s }; return nil }
            }
            return []
        }()
        let selected = selectedValue(el, name: name)
        return HStack(spacing: 8) {
            ForEach(options, id: \.self) { opt in
                let isSel = selected == opt
                Button {
                    inputs[name] = .string(opt)
                    Task { await refresh() }
                } label: {
                    Text(opt)
                        .font(.system(size: 14, weight: isSel ? .semibold : .regular))
                        .foregroundStyle(isSel ? .white : Color(hex: "#f4f6ff"))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(isSel ? Color(hex: "#bd195d") : Color(hex: "#262c52"))
                        .clipShape(RoundedRectangle(cornerRadius: 999))
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// The selected option: the local input wins (the user just tapped),
    /// otherwise the snap's `selected` prop (e.g. my existing vote).
    private func selectedValue(_ el: SnapRenderSpec.Element, name: String) -> String? {
        if case .string(let s) = inputs[name] { return s }
        if case .string(let s) = el.props["selected"] { return s }
        return nil
    }

    private func onButton(_ el: SnapRenderSpec.Element) async {
        guard let source = definition.source else { return }
        // A button press is a "post" action; the snap writes state and
        // re-renders. Button index is 0 for the single-button Poll snap.
        await run(source: source, action: "post", buttonIndex: 0)
        await refresh()
    }

    private func refresh() async {
        guard let source = definition.source else { return }
        await run(source: source, action: "get", buttonIndex: 0)
    }

    private func stringProp(_ el: SnapRenderSpec.Element, _ key: String, _ fallback: String) -> String {
        if case .string(let s) = el.props[key] { return s }
        return fallback
    }
    private func intProp(_ el: SnapRenderSpec.Element, _ key: String, _ fallback: Int64) -> Int64 {
        if case .int(let i) = el.props[key] { return i }
        if case .double(let d) = el.props[key] { return Int64(d) }
        return fallback
    }
}
