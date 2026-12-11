import AppKit
import CoreText
import Foundation
import Testing

@testable import Tinycast

extension DesignSystemSuite {
    @Suite("App Font Selection")
    struct AppFontSelectionTests {
        @Test func normalizationTrimsAndClearsBlankNames() {
            #expect(AppFontSelection.normalized(nil) == nil)
            #expect(AppFontSelection.normalized("") == nil)
            #expect(AppFontSelection.normalized("   \n\t ") == nil)
            #expect(AppFontSelection.normalized("  Menlo  ") == "Menlo")
        }

        @Test func systemSelectionIsDefaultAndIdentity() {
            let selection = AppFontSelection(primary: " ", chinese: "", monospace: nil)
            #expect(selection == .system)
            #expect(selection.isSystem)
        }

        @Test func customPrimaryAndChineseCascadeResolveSeparateScripts() {
            let selection = AppFontSelection(primary: "Helvetica Neue", chinese: "Songti SC")
            let font = AppFontResolver.nsFont(size: 15, weight: .regular, selection: selection)

            let latin = CTFontCreateForString(font, "Hello" as CFString, CFRange(location: 0, length: 5))
            let chinese = CTFontCreateForString(font, "你好" as CFString, CFRange(location: 0, length: 2))

            #expect(font.familyName == "Helvetica Neue")
            #expect((CTFontCopyFamilyName(latin) as String) == "Helvetica Neue")
            #expect((CTFontCopyFamilyName(chinese) as String) == "Songti SC")
        }

        @Test func systemPrimaryWithChineseCascadeKeepsSystemLatinAndCustomChinese() {
            let selection = AppFontSelection(chinese: "Songti SC")
            let font = AppFontResolver.nsFont(for: .body, selection: selection)

            let latin = CTFontCreateForString(font, "Tinycast" as CFString, CFRange(location: 0, length: 8))
            let chinese = CTFontCreateForString(font, "启动器" as CFString, CFRange(location: 0, length: 3))

            #expect((CTFontCopyPostScriptName(latin) as String).hasPrefix(".SFNS"))
            #expect((CTFontCopyFamilyName(chinese) as String) == "Songti SC")
        }

        @Test func monospaceFontResolvesWithChineseCascade() {
            let selection = AppFontSelection(chinese: "Songti SC", monospace: "Menlo")
            let font = AppFontResolver.nsFont(size: 13, weight: .regular, monospaced: true, selection: selection)

            let code = CTFontCreateForString(font, "let x = 1" as CFString, CFRange(location: 0, length: 9))
            let chinese = CTFontCreateForString(font, "注释" as CFString, CFRange(location: 0, length: 2))

            #expect((CTFontCopyFamilyName(code) as String) == "Menlo")
            #expect((CTFontCopyFamilyName(chinese) as String) == "Songti SC")
        }

        @Test func missingFontGracefullyFallsBackToSystem() {
            let selection = AppFontSelection(
                primary: "NonExistentPrimaryFontXYZ",
                chinese: "NonExistentChineseFontXYZ",
                monospace: "NonExistentMonoFontXYZ")
            let body = AppFontResolver.nsFont(for: .body, selection: selection)
            let code = AppFontResolver.nsFont(for: .callout, monospaced: true, selection: selection)

            #expect(body.pointSize > 0)
            #expect(code.pointSize > 0)
        }

        @Test @MainActor func addingTraitsPreservesChineseCascade() {
            let selection = AppFontSelection(primary: "Helvetica Neue", chinese: "Songti SC")
            let base = AppFontResolver.nsFont(size: 15, weight: .regular, selection: selection)
            let bold = AppFontResolver.adding(.bold, to: base, selection: selection)
            let italic = AppFontResolver.adding(.italic, to: base, selection: selection)

            let boldZH = CTFontCreateForString(bold, "中文" as CFString, CFRange(location: 0, length: 2))
            let italicZH = CTFontCreateForString(italic, "中文" as CFString, CFRange(location: 0, length: 2))

            #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
            #expect(italic.fontDescriptor.symbolicTraits.contains(.italic))
            #expect((CTFontCopyFamilyName(boldZH) as String) == "Songti SC")
            #expect((CTFontCopyFamilyName(italicZH) as String) == "Songti SC")
        }

        @Test func installedFontCatalogClassifiesFamiliesAndKeepsMissingSelection() {
            let snapshot = InstalledFontCatalog.load()
            #expect(!snapshot.primary.isEmpty)
            #expect(!snapshot.chinese.isEmpty)
            #expect(!snapshot.monospace.isEmpty)
            #expect(snapshot.primary.contains { $0.family == "Helvetica Neue" })
            #expect(snapshot.chinese.contains { $0.family == "Songti SC" })
            #expect(snapshot.monospace.contains { $0.family == "Menlo" })

            let preserved = InstalledFontCatalog.options(
                from: snapshot.primary, selecting: "MissingCustomFontXYZ")
            #expect(preserved.first?.family == "MissingCustomFontXYZ")
            #expect(preserved.first?.isMissing == true)
        }

        @Test @MainActor func appSettingsPersistsAndNormalizesFonts() throws {
            let suite = "AppFontSelectionTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let settings = AppSettings(defaults: defaults, domain: suite)
            #expect(settings.fontSelection == .system)

            settings.primaryFont = "  Helvetica Neue  "
            settings.chineseFont = "Songti SC"
            settings.monospaceFont = "Menlo"
            #expect(settings.primaryFont == "Helvetica Neue")
            #expect(
                settings.fontSelection
                    == AppFontSelection(primary: "Helvetica Neue", chinese: "Songti SC", monospace: "Menlo"))

            let reloaded = AppSettings(defaults: defaults, domain: suite)
            #expect(reloaded.primaryFont == "Helvetica Neue")
            #expect(reloaded.chineseFont == "Songti SC")
            #expect(reloaded.monospaceFont == "Menlo")

            settings.primaryFont = "   "
            #expect(settings.primaryFont == nil)
            #expect(defaults.object(forKey: AppSettingsKey.primaryFont.rawValue) == nil)
        }

        @Test @MainActor func noteMarkdownTypographyUpdatesAndPreservesChineseCascade() {
            let previous = NoteMarkdownTypography.fonts
            defer { NoteMarkdownTypography.fonts = previous }

            NoteMarkdownTypography.fonts = AppFontSelection(
                primary: "Helvetica Neue", chinese: "Songti SC", monospace: "Menlo")

            let bold = NoteMarkdownTypography.adding(.bold, to: NoteMarkdownTypography.body)
            let boldZH = CTFontCreateForString(bold, "笔记" as CFString, CFRange(location: 0, length: 2))
            let codeEN = CTFontCreateForString(
                NoteMarkdownTypography.codeBlock, "let x = 1" as CFString, CFRange(location: 0, length: 9))
            let codeZH = CTFontCreateForString(
                NoteMarkdownTypography.codeBlock, "中文" as CFString, CFRange(location: 0, length: 2))

            #expect(NoteMarkdownTypography.body.familyName == "Helvetica Neue")
            #expect((CTFontCopyFamilyName(boldZH) as String) == "Songti SC")
            #expect((CTFontCopyFamilyName(codeEN) as String) == "Menlo")
            #expect((CTFontCopyFamilyName(codeZH) as String) == "Songti SC")
        }
    }
}
