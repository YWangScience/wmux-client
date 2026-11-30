import Foundation

/// UI strings in ten languages, picked from the system's preferred languages. A plain Swift table
/// keeps the SwiftPM build free of .lproj / .xcstrings processing (no Xcode in this toolchain); the
/// strings themselves live in `L10nStrings.swift`. Every entry is an `L10n.S`, whose memberwise
/// initializer makes a missing language a compile error; WmuxSelfTest checks the rest (no empty
/// strings, no duplicate keys, identical format specifiers in every language).
///
/// The app's Info.plist declares the same languages in `CFBundleLocalizations`, so AppKit's own
/// menus (Edit, Window, Services…) follow the same choice.
public enum L10n {
    public enum Lang: String, CaseIterable, Sendable {
        case en
        case zhHans = "zh-Hans"
        case zhHant = "zh-Hant"
        case ko, ja, it, ru, fr, es, pt
    }

    /// One UI string in every supported language.
    public struct S: Sendable {
        public let en, zhHans, zhHant, ko, ja, it, ru, fr, es, pt: String

        public subscript(_ lang: Lang) -> String {
            switch lang {
            case .en: return en
            case .zhHans: return zhHans
            case .zhHant: return zhHant
            case .ko: return ko
            case .ja: return ja
            case .it: return it
            case .ru: return ru
            case .fr: return fr
            case .es: return es
            case .pt: return pt
            }
        }
    }

    /// The UI language: the first of the user's preferred languages that is supported, else English.
    public static let lang: Lang = resolve(Locale.preferredLanguages)

    /// First supported language in `preferred` (BCP 47 tags such as "zh-Hant-TW", "pt-BR", "en-US").
    public static func resolve(_ preferred: [String]) -> Lang {
        for tag in preferred {
            if let l = match(tag) { return l }
        }
        return .en
    }

    /// The supported language for one tag; nil when unsupported.
    public static func match(_ tag: String) -> Lang? {
        let parts = tag.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-").map(String.init)
        guard let base = parts.first else { return nil }
        switch base {
        case "en": return .en
        case "zh":
            if parts.contains("hant") { return .zhHant }
            if parts.contains("hans") { return .zhHans }
            if parts.contains(where: { ["tw", "hk", "mo"].contains($0) }) { return .zhHant }
            return .zhHans
        case "ko": return .ko
        case "ja": return .ja
        case "it": return .it
        case "ru": return .ru
        case "fr": return .fr
        case "es": return .es
        case "pt": return .pt
        default: return nil
        }
    }

    /// Key → strings. Built from `entries` keeping the first of any duplicate key (the self-test
    /// fails on duplicates; a duplicate in a dictionary literal would trap at launch instead).
    public static let table: [String: S] = Dictionary(entries, uniquingKeysWith: { first, _ in first })

    /// All keys in source order (for the self-test).
    public static var keys: [String] { entries.map(\.0) }

    public static func has(_ key: String) -> Bool { table[key] != nil }

    /// Localized string for `key` in the UI language; `%@` / `%d` placeholders are filled from
    /// `args` in order. An unknown key returns the key itself.
    public static func t(_ key: String, _ args: CVarArg...) -> String {
        string(key, lang, args)
    }

    /// `key` in a given language (for tests and previews).
    public static func string(_ key: String, _ lang: Lang, _ args: [CVarArg] = []) -> String {
        guard let s = table[key] else { return key }
        let fmt = s[lang]
        return args.isEmpty ? fmt : String(format: fmt, locale: nil, arguments: args)
    }

    /// The format specifiers in `s`, in order ("%@", "%d", "%lld", "%1$@", "%%"…).
    public static func formatSpecifiers(_ s: String) -> [String] {
        var out: [String] = []
        let chars = Array(s)
        var i = 0
        let flags = Set("-+ #0'")
        let lengths = ["hh", "h", "ll", "l", "q", "z", "t", "j", "L"]
        let conversions = Set("@dDiuUxXoOfFeEgGcCsSpaA%")
        while i < chars.count {
            guard chars[i] == "%" else { i += 1; continue }
            var j = i + 1
            var spec = "%"
            // positional "n$"
            var k = j
            while k < chars.count, chars[k].isNumber { k += 1 }
            if k > j, k < chars.count, chars[k] == "$" { spec += String(chars[j...k]); j = k + 1 }
            while j < chars.count, flags.contains(chars[j]) { spec.append(chars[j]); j += 1 }
            while j < chars.count, chars[j].isNumber || chars[j] == "." { spec.append(chars[j]); j += 1 }
            for l in lengths where String(chars[j..<min(j + l.count, chars.count)]) == l {
                spec += l; j += l.count; break
            }
            if j < chars.count, conversions.contains(chars[j]) {
                spec.append(chars[j]); j += 1
                out.append(spec)
            } else {
                out.append(spec + "?") // malformed: never equal to a real specifier
            }
            i = j
        }
        return out
    }
}
