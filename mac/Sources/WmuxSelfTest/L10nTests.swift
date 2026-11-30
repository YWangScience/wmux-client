import Foundation
import WmuxCore

/// The UI string table: complete in every language, no duplicates, same placeholders everywhere;
/// and the system-language → UI-language resolution.
func testL10n() {
    T.begin("l10n table")
    let keys = L10n.keys
    T.check(keys.count > 200, "table has \(keys.count) keys")
    var seen = Set<String>()
    for k in keys where !seen.insert(k).inserted { T.check(false, "duplicate key \(k)") }
    T.eq(L10n.table.count, keys.count, "unique keys")

    for k in keys {
        guard let s = L10n.table[k] else { T.check(false, "missing \(k)"); continue }
        let ref = L10n.formatSpecifiers(s.en)
        T.check(!ref.contains { $0.hasSuffix("?") }, "\(k) [en]: malformed format specifier")
        for lang in L10n.Lang.allCases {
            let v = s[lang]
            T.check(!v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(k) [\(lang.rawValue)] is empty")
            T.eq(L10n.formatSpecifiers(v), ref, "\(k) [\(lang.rawValue)] format specifiers")
            // Ellipsis menu items keep their ellipsis (they open a dialog).
            if s.en.hasSuffix("…") {
                T.check(v.hasSuffix("…") || v.hasSuffix("…)") || v.hasSuffix("…）"), "\(k) [\(lang.rawValue)] keeps the trailing …")
            }
        }
    }
    for lang in L10n.Lang.allCases {
        T.eq(L10n.string("app_name", lang), "wmux Remote", "app name is never translated [\(lang.rawValue)]")
    }

    // Formatting fills placeholders in every language.
    for lang in L10n.Lang.allCases {
        let s = L10n.string("phase_update_required_detail", lang, [7, 9, "1.2.3"])
        T.check(s.contains("7") && s.contains("9") && s.contains("1.2.3") && !s.contains("%"), "format [\(lang.rawValue)]: \(s)")
        T.check(L10n.string("pair_err_invalid_left", lang, [3]).contains("3"), "format %d [\(lang.rawValue)]")
    }
    T.eq(L10n.string("no_such_key", .fr), "no_such_key", "unknown key falls back to the key")

    // Every key the app uses exists (keys built at run time: tab_kind_* has a fallback).
    for k in ["cancel", "computers_empty", "menu_go", "tab_kind_other", "ssh_err_bad_host", "ssh_exited", "err_unexpected_response"] {
        T.check(L10n.has(k), "key \(k) exists")
    }

    T.begin("l10n language")
    let cases: [([String], L10n.Lang)] = [
        ([], .en),
        (["en-US"], .en),
        (["en-GB", "zh-Hans-CN"], .en),
        (["zh-Hans-CN"], .zhHans),
        (["zh-CN"], .zhHans),
        (["zh-SG"], .zhHans),
        (["zh"], .zhHans),
        (["zh-Hant-TW"], .zhHant),
        (["zh-Hant"], .zhHant),
        (["zh-TW"], .zhHant),
        (["zh-HK"], .zhHant),
        (["zh_MO"], .zhHant),
        (["zh-Hant-HK"], .zhHant),
        (["ko-KR"], .ko),
        (["ja-JP"], .ja),
        (["ja"], .ja),
        (["it-IT"], .it),
        (["ru-RU"], .ru),
        (["fr-CA"], .fr),
        (["es-419"], .es),
        (["es-MX"], .es),
        (["pt-BR"], .pt),
        (["pt-PT"], .pt),
        (["de-DE", "fr-FR"], .fr),
        (["de-DE", "nl-NL"], .en),
        (["uk-UA", "ru-RU", "en-US"], .ru),
        (["sv-SE"], .en),
    ]
    for (prefs, want) in cases {
        T.eq(L10n.resolve(prefs), want, "resolve \(prefs)")
    }

    T.begin("l10n specifiers")
    T.eq(L10n.formatSpecifiers("a %@ b %d c %lld %1$@ 100%%"), ["%@", "%d", "%lld", "%1$@", "%%"], "parse")
    T.eq(L10n.formatSpecifiers("no placeholders"), [], "none")
}
