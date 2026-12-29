// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Syntax token kinds for code block highlighting.
public enum CodeTokenKind: Equatable, Sendable {
    case plain
    case keyword
    case string
    case number
    case comment
}

public struct CodeToken: Equatable, Sendable {
    public let text: String
    public let kind: CodeTokenKind

    public init(text: String, kind: CodeTokenKind) {
        self.text = text
        self.kind = kind
    }
}

/// Lexer-based syntax highlighter supporting 17 language families (ported from Highlight.kt).
public enum CodeHighlighter {
    private struct Lang {
        let name: String
        let keywords: Set<String>
        let literals: Set<String>
        let lineComments: [String]
        let blockComment: (String, String)?
        let quotes: Set<Character>
        let multilineQuotes: Set<Character>
        let tripleQuotes: Bool
        let charLiterals: Bool
        let isShell: Bool
        let caseless: Bool

        init(
            name: String,
            keywords: String,
            literals: Set<String> = ["true", "false", "null"],
            lineComments: [String] = ["//"],
            blockComment: (String, String)? = ("/*", "*/"),
            quotes: String = "\"'",
            multilineQuotes: String = "",
            tripleQuotes: Bool = false,
            charLiterals: Bool = false,
            isShell: Bool = false,
            caseless: Bool = false
        ) {
            self.name = name
            self.keywords = Set(keywords.split(separator: " ").map(String.init))
            self.literals = literals
            self.lineComments = lineComments
            self.blockComment = blockComment
            self.quotes = Set(quotes)
            self.multilineQuotes = Set(multilineQuotes)
            self.tripleQuotes = tripleQuotes
            self.charLiterals = charLiterals
            self.isShell = isShell
            self.caseless = caseless
        }
    }

    private static let cLike = "if else for while do switch case default break continue return goto sizeof typedef struct union enum static const extern volatile register inline void char short int long float double signed unsigned bool auto"

    private static let langs: [String: Lang] = {
        let kotlin = Lang(
            name: "kotlin",
            keywords: "package import class interface object fun val var if else when for while do return break continue throw try catch finally in is as typealias this super private public protected internal override open abstract sealed data enum inner companion lateinit const suspend inline operator infix vararg by get set init constructor where out reified",
            tripleQuotes: true
        )
        let java = Lang(
            name: "java",
            keywords: "package import class interface enum extends implements new if else for while do switch case default return break continue throw throws try catch finally this super private public protected static final abstract native synchronized transient volatile void boolean byte char short int long float double instanceof var record yield"
        )
        let js = Lang(
            name: "js",
            keywords: "var let const function return if else for while do switch case default break continue throw try catch finally new delete typeof instanceof in of class extends super this import export from as async await yield static get set interface type enum implements private public protected readonly declare namespace keyof",
            literals: ["true", "false", "null", "undefined", "NaN"],
            quotes: "\"'`",
            multilineQuotes: "`"
        )
        let python = Lang(
            name: "python",
            keywords: "def class return if elif else for while break continue pass import from as with try except finally raise lambda yield global nonlocal assert del in is not and or async await match case",
            literals: ["True", "False", "None"],
            lineComments: ["#"],
            blockComment: nil,
            tripleQuotes: true
        )
        let rust = Lang(
            name: "rust",
            keywords: "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type unsafe use where while u8 u16 u32 u64 u128 usize i8 i16 i32 i64 i128 isize f32 f64 bool char str",
            literals: ["true", "false", "None", "Some", "Ok", "Err"],
            quotes: "\"",
            charLiterals: true
        )
        let c = Lang(
            name: "c",
            keywords: "\(cLike) #include #define #ifdef #ifndef #endif #if #else #pragma",
            literals: ["true", "false", "NULL", "nullptr"]
        )
        let cpp = Lang(
            name: "cpp",
            keywords: "\(cLike) class namespace template typename public private protected virtual override new delete this using try catch throw constexpr noexcept nullptr operator friend explicit mutable #include #define #ifdef #ifndef #endif #if #else #pragma",
            literals: ["true", "false", "NULL", "nullptr"]
        )
        let go = Lang(
            name: "go",
            keywords: "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 float32 float64 string bool byte rune error",
            literals: ["true", "false", "nil", "iota"],
            quotes: "\"'`",
            multilineQuotes: "`"
        )
        let swift = Lang(
            name: "swift",
            keywords: "class struct enum protocol extension func var let if else guard switch case default for while repeat return break continue import in where throw throws try catch do self Self init deinit static private public internal fileprivate open override mutating async await some any",
            literals: ["true", "false", "nil"],
            quotes: "\"",
            tripleQuotes: true
        )
        let csharp = Lang(
            name: "csharp",
            keywords: "using namespace class struct interface enum public private protected internal static readonly const void var new if else for foreach while do switch case default return break continue throw try catch finally this base override virtual abstract sealed async await in out ref int long float double bool string char object"
        )
        let shell = Lang(
            name: "shell",
            keywords: "if then else elif fi for while until do done case esac in function return export local readonly echo exit set unset source",
            literals: [],
            lineComments: ["#"],
            blockComment: nil,
            isShell: true
        )
        let sql = Lang(
            name: "sql",
            keywords: "select from where insert into values update set delete create table drop alter add index primary key foreign references join left right inner outer on group by order having limit offset as and or not in is like distinct union all exists case when then else end begin commit rollback integer text real blob varchar",
            literals: ["true", "false", "null"],
            lineComments: ["--"],
            blockComment: nil,
            caseless: true
        )
        let json = Lang(name: "json", keywords: "", lineComments: [], blockComment: nil, quotes: "\"")
        let yaml = Lang(name: "yaml", keywords: "", literals: ["true", "false", "null", "yes", "no", "on", "off"], lineComments: ["#"], blockComment: nil)
        let lua = Lang(
            name: "lua",
            keywords: "and break do else elseif end for function goto if in local not or repeat return then until while",
            literals: ["true", "false", "nil"],
            lineComments: ["--"],
            blockComment: ("--[[", "]]")
        )
        let ruby = Lang(
            name: "ruby",
            keywords: "def class module if elsif else unless case when while until for in do end return yield begin rescue ensure raise require include extend attr_accessor self super then",
            literals: ["true", "false", "nil"],
            lineComments: ["#"],
            blockComment: nil
        )
        var map: [String: Lang] = [:]
        for k in ["kotlin", "kt", "kts"] { map[k] = kotlin }
        map["java"] = java
        for k in ["js", "javascript", "jsx", "ts", "typescript", "tsx", "mjs"] { map[k] = js }
        for k in ["python", "py"] { map[k] = python }
        for k in ["rust", "rs"] { map[k] = rust }
        for k in ["c", "h"] { map[k] = c }
        for k in ["cpp", "c++", "cc", "cxx", "hpp"] { map[k] = cpp }
        for k in ["go", "golang"] { map[k] = go }
        map["swift"] = swift
        for k in ["cs", "csharp", "c#"] { map[k] = csharp }
        for k in ["sh", "bash", "shell", "zsh", "console"] { map[k] = shell }
        for k in ["sql", "sqlite"] { map[k] = sql }
        map["json"] = json
        for k in ["yaml", "yml", "toml"] { map[k] = yaml }
        map["lua"] = lua
        for k in ["ruby", "rb"] { map[k] = ruby }
        return map
    }()

    public static func highlights(_ lang: String) -> Bool {
        langs[lang] != nil
    }

    public static func highlight(code: String, lang: String) -> [CodeToken] {
        guard let l = langs[lang] else {
            return [CodeToken(text: code, kind: .plain)]
        }
        let chars = Array(code)
        let n = chars.count
        var tokens: [CodeToken] = []
        var plainBuf = ""

        func flushPlain() {
            if !plainBuf.isEmpty {
                tokens.append(CodeToken(text: plainBuf, kind: .plain))
                plainBuf = ""
            }
        }

        func emit(_ kind: CodeTokenKind, start: Int, end: Int) {
            flushPlain()
            if end > start {
                tokens.append(CodeToken(text: String(chars[start..<end]), kind: kind))
            }
        }

        func hasPrefix(_ s: String, at index: Int) -> Bool {
            let sc = Array(s)
            guard index + sc.count <= n else { return false }
            for k in 0..<sc.count {
                if chars[index + k] != sc[k] { return false }
            }
            return true
        }

        func find(_ s: String, from index: Int) -> Int? {
            let sc = Array(s)
            if sc.isEmpty || index + sc.count > n { return nil }
            var pos = index
            while pos <= n - sc.count {
                var ok = true
                for k in 0..<sc.count {
                    if chars[pos + k] != sc[k] {
                        ok = false
                        break
                    }
                }
                if ok { return pos }
                pos += 1
            }
            return nil
        }

        func stringEnd(from start: Int, multiline: Bool) -> Int {
            let quote = chars[start]
            var e = start + 1
            while e < n {
                let c = chars[e]
                if c == "\\" {
                    e += 1
                } else if c == quote {
                    return e + 1
                } else if c == "\n" && !multiline {
                    return e
                }
                e += 1
            }
            return n
        }

        var i = 0
        while i < n {
            if let (open, close) = l.blockComment, hasPrefix(open, at: i) {
                let closePos = find(close, from: i + open.count)
                let end = closePos.map { $0 + close.count } ?? n
                emit(.comment, start: i, end: end)
                i = end
                continue
            }
            var matchedLine = false
            for lc in l.lineComments {
                if hasPrefix(lc, at: i) {
                    if l.name == "shell" && i > 0 && !chars[i - 1].isWhitespace {
                        continue
                    }
                    let nl = chars[i...].firstIndex(of: "\n") ?? n
                    emit(.comment, start: i, end: nl)
                    i = nl
                    matchedLine = true
                    break
                }
            }
            if matchedLine { continue }

            if l.tripleQuotes && (hasPrefix("\"\"\"", at: i) || hasPrefix("'''", at: i)) {
                let q = String(chars[i..<(i + 3)])
                let close = find(q, from: i + 3)
                let end = close.map { $0 + 3 } ?? n
                emit(.string, start: i, end: end)
                i = end
                continue
            }

            let c = chars[i]
            if l.charLiterals && c == "'" {
                if let end = charLiteralEnd(chars, start: i) {
                    emit(.string, start: i, end: end)
                    i = end
                    continue
                }
            }

            if l.quotes.contains(c) {
                let end = stringEnd(from: i, multiline: l.multilineQuotes.contains(c))
                emit(.string, start: i, end: end)
                i = end
                continue
            }

            if c.isNumber && (i == 0 || (!chars[i - 1].isLetter && !chars[i - 1].isNumber && chars[i - 1] != "_")) {
                var e = i + 1
                while e < n && (chars[e].isLetter || chars[e].isNumber || chars[e] == "_" || (chars[e] == "." && e + 1 < n && chars[e + 1].isNumber)) {
                    e += 1
                }
                emit(.number, start: i, end: e)
                i = e
                continue
            }

            if c.isLetter || c == "_" || (c == "#" && (i == 0 || chars[i - 1] == "\n")) {
                var e = i + 1
                while e < n && (chars[e].isLetter || chars[e].isNumber || chars[e] == "_") {
                    e += 1
                }
                let word = String(chars[i..<e])
                let key = l.caseless ? word.lowercased() : word
                if l.keywords.contains(key) {
                    emit(.keyword, start: i, end: e)
                } else if l.literals.contains(key) {
                    emit(.number, start: i, end: e)
                } else {
                    plainBuf += word
                }
                i = e
                continue
            }

            plainBuf.append(c)
            i += 1
        }
        flushPlain()
        return tokens
    }

    private static func charLiteralEnd(_ chars: [Character], start: Int) -> Int? {
        let n = chars.count
        guard start < n && chars[start] == "'" else { return nil }
        if start + 2 < n && chars[start + 1] == "\\" {
            // Escaped char literal: '\n', '\u{1F600}', '\x41'
            var e = start + 2
            while e < n && e - start <= 11 && chars[e] != "\n" {
                if chars[e] == "'" {
                    return e + 1
                }
                e += 1
            }
            return nil
        }
        if start + 2 < n && chars[start + 1] != "\\" && chars[start + 1] != "'" && chars[start + 1] != "\n" && chars[start + 2] == "'" {
            return start + 3
        }
        return nil
    }
}
