import Foundation
import XCTest

final class LocalizationIntegrityTests: XCTestCase {
    private struct Catalog: Decodable {
        struct Entry: Decodable {
            let extractionState: String?
            let shouldTranslate: Bool?
            let localizations: [String: Translation]?
        }

        let sourceLanguage: String
        let strings: [String: Entry]
    }

    private struct Translation: Decodable {
        struct Unit: Decodable { let value: String }
        let stringUnit: Unit?
        let variations: [String: [String: Translation]]?
    }

    private struct Audit {
        var checked = 0
        var errors: [String] = []
        var implicitCounts: [String] = []
    }

    private let pluralForms = [
        "en": ["one", "other"],
        "zh-Hans": ["other"],
        "ar": ["zero", "one", "two", "few", "many", "other"],
    ]

    // Keep full ordered tokens, including argument position, width, precision and length.
    // Matching %% first avoids treating the second percent of a literal as a conversion.
    private func placeholders(_ value: String) -> [String] {
        guard value.contains("%") else { return [] }
        let token = #/%%|%(?:[1-9][0-9]*\$)?[-+ #0']*(?:[0-9]+|\*(?:[1-9][0-9]*\$)?)?(?:\.(?:[0-9]*|\*(?:[1-9][0-9]*\$)?))?(?:hh|ll|[hljztLq])?[@diuoxXfFeEgGaAcCsSpDUO]/#
        return value.matches(of: token).map { String($0.output) }.filter { $0 != "%%" }
    }

    private func inspect(_ key: String, translations: [String: Translation], audit: inout Audit) {
        let english = translations["en"]
        let reference = english?.stringUnit ?? english?.variations?["plural"]?["other"]?.stringUnit
        let keyArguments = placeholders(key)
        let expected = keyArguments.isEmpty ? placeholders(reference?.value ?? "") : keyArguments
        let plural = translations.values.contains { $0.variations != nil }

        for language in pluralForms.keys.sorted() {
            let label = "\(key) [\(language)]"
            guard let translation = translations[language] else {
                audit.errors.append("\(label): missing translation")
                continue
            }

            let units: [String: Translation]
            if plural {
                guard translation.stringUnit == nil, let variations = translation.variations,
                      variations.count == 1, let forms = variations["plural"] else {
                    audit.errors.append("\(label): expected plural variations")
                    continue
                }
                for form in pluralForms[language] ?? [] where forms[form] == nil {
                    audit.errors.append("\(label).\(form): missing plural form")
                }
                units = forms
            } else {
                units = ["default": translation]
            }

            for (form, unit) in units.sorted(by: { $0.key < $1.key }) {
                let path = plural ? "\(label).\(form)" : label
                guard unit.variations == nil, let text = unit.stringUnit?.value,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    audit.errors.append("\(path): missing or empty string unit")
                    continue
                }
                audit.checked += 1
                let actual = placeholders(text)
                guard actual != expected else { continue }
                // Arabic fixed counts can be expressed by the noun itself (e.g. تطبيقان).
                // Report these explicitly; never ignore another argument or a variable count.
                if language == "ar", ["zero", "one", "two"].contains(form),
                   expected == ["%lld"], actual.isEmpty {
                    audit.implicitCounts.append("\(path): implicit %lld — \(text)")
                } else {
                    audit.errors.append("\(path): expected \(expected), found \(actual)")
                }
            }
        }
    }

    func testEveryActiveEntryHasNonemptyTranslationsAndMatchingFormatArguments() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("SignaApp/Resources/Localizable.xcstrings")
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
        XCTAssertEqual(catalog.sourceLanguage, "en")
        let active = catalog.strings.filter { key, entry in
            !key.isEmpty && entry.extractionState != "stale" && entry.shouldTranslate != false
        }
        XCTAssertFalse(active.isEmpty)
        var audit = Audit()
        for (key, entry) in active.sorted(by: { $0.key < $1.key }) {
            inspect(key, translations: entry.localizations ?? [:], audit: &audit)
        }
        print("Catalog: \(active.count) entries, \(audit.checked) units, \(audit.implicitCounts.count) implicit Arabic counts")
        if !audit.implicitCounts.isEmpty {
            let report = XCTAttachment(string: audit.implicitCounts.joined(separator: "\n"))
            report.name = "Arabic fixed-count forms without an explicit placeholder"
            report.lifetime = .keepAlways
            add(report)
        }
        for error in audit.errors { XCTFail(error) }
    }

    func testFormatScannerKeepsPositionOrderAndMultiplicityButIgnoresEscapedPercents() {
        XCTAssertEqual(placeholders("%%@ 100%%"), [])
        XCTAssertEqual(placeholders("%@ %lld %d %@"), ["%@", "%lld", "%d", "%@"])
        XCTAssertEqual(placeholders("%%%1$@ — %2$lld / %03d %.2f"), ["%1$@", "%2$lld", "%03d", "%.2f"])
        XCTAssertEqual(placeholders("%3$*1$.*2$f %zu"), ["%3$*1$.*2$f", "%zu"])
        XCTAssertNotEqual(placeholders("%1$@ %2$@"), placeholders("%2$@ %1$@"))
    }

    private func value(_ text: String) -> Translation {
        Translation(stringUnit: .init(value: text), variations: nil)
    }

    func testAuditRejectsMissingBlankReorderedAndDroppedArguments() {
        var audit = Audit()
        inspect("label", translations: ["en": value("App"), "ar": value("\n  ")], audit: &audit)
        inspect("format", translations: [
            "en": value("%@ %lld %@"), "ar": value("%lld %@ %@"), "zh-Hans": value("%@ %lld"),
        ], audit: &audit)
        XCTAssertEqual(audit.errors.count, 4)
        for path in ["label [zh-Hans]", "label [ar]", "format [ar]", "format [zh-Hans]"] {
            XCTAssertTrue(audit.errors.contains { $0.hasPrefix(path) }, path)
        }
        XCTAssertTrue(audit.implicitCounts.isEmpty)
    }

    func testImplicitCountRuleCannotHideMissingFormsOrWrongTypes() {
        func plural(_ forms: [String: String]) -> Translation {
            Translation(stringUnit: nil, variations: ["plural": forms.mapValues(value)])
        }
        var audit = Audit()
        inspect("%lld items", translations: [
            "en": plural(["one": "one", "other": "%lld items"]),
            "zh-Hans": plural(["other": "%lld 项"]),
            "ar": plural(["zero": "لا شيء", "one": "%d", "two": "عنصران", "few": "عناصر", "other": "%lld"]),
        ], audit: &audit)
        XCTAssertEqual(audit.implicitCounts.count, 2)
        XCTAssertEqual(audit.errors.count, 4)
        for path in ["[en].one", "[ar].one", "[ar].few", "[ar].many"] {
            XCTAssertTrue(audit.errors.contains { $0.contains(path) }, path)
        }
    }
}
