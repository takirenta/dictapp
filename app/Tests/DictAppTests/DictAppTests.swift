import XCTest
import SwiftUI
@testable import DictApp
import CEBP

final class DictAppTests: XCTestCase {
    private var notesFolder: URL!

    override func setUpWithError() throws {
        notesFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NoteWriterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: notesFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let notesFolder {
            try? FileManager.default.removeItem(at: notesFolder)
        }
        notesFolder = nil
    }

    // MARK: - Marker helpers

    func testMarkerCloseHandlesNestedMarkers() {
        let s = "[[R:[[G:1:46677]]みん‐しゅ【民主】]]tail"[...]
        let open = s.index(s.startIndex, offsetBy: 4) // just after "[[R:"
        let close = DictModel.markerClose(s, from: open)
        XCTAssertNotNil(close)
        if let close {
            XCTAssertEqual(String(s[open..<close]), "[[G:1:46677]]みん‐しゅ【民主】")
            XCTAssertEqual(String(s[close...]), "]]tail")
        }
    }

    func testPlainFromMarkersUnwrapsNestedRuby() {
        let input = "[[R:[[G:1:46677]]みん‐しゅ【民主】]]"
        XCTAssertEqual(DictModel.plainFromMarkers(input), "みん‐しゅ【民主】")
    }

    func testPlainFromMarkersDropsImageAndGaiji() {
        let input = "前[[I:abc.png]]中[[G:0:123]]後"
        XCTAssertEqual(DictModel.plainFromMarkers(input), "前中後")
        XCTAssertEqual(DictModel.stripGaijiMarkers(input), "前中後")
        XCTAssertEqual(
            DictModel.stripGaijiMarkers("[[R:[[G:1:46677]]みん‐しゅ【民主】]]"),
            "みん‐しゅ【民主】"
        )
    }

    // MARK: - Hashing / paths

    func testFnv1a64KnownVector() {
        XCTAssertEqual(DictModel.fnv1a64("a"), 0xaf63dc4c8601ec8c)
        XCTAssertEqual(DictModel.fnv1a64(""), 0xcbf29ce484222325)
    }

    func testFullTextIndexURLName() {
        let url = DictModel.fullTextIndexURL(for: "/x/y")
        let name = url.lastPathComponent
        XCTAssertTrue(name.hasSuffix(".sqlite"), name)
        let stem = String(name.dropLast(".sqlite".count))
        XCTAssertEqual(stem.count, 16, name)
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        XCTAssertTrue(stem.unicodeScalars.allSatisfy { hex.contains($0) }, name)
        XCTAssertEqual(stem, String(format: "%016llx", DictModel.fnv1a64("/x/y")))
    }

    func testDictionaryKindIsCaseInsensitive() {
        let mdict = DictInfo(path: "/x/FOO.MDX", title: "FOO")
        XCTAssertTrue(mdict.isMDict)
        XCTAssertEqual(mdict.kind, .mdict)
        XCTAssertEqual(DictInfo(path: "/x/foo.usrdict", title: "foo").kind, .userDict)
        let epwing = DictInfo(path: "/x/foo.EPWING", title: "foo")
        XCTAssertFalse(epwing.isMDict)
        XCTAssertEqual(epwing.kind, .epwing)
    }

    // MARK: - Note templates

    func testNoteTemplateExpandsHeadingAndLink() {
        let hit = Hit(
            heading: "民主【みんしゅ】",
            segments: [.text("[[G:0:123]]みんしゅ")],
            dictTitle: "テスト辞典"
        )
        let template = "# {{見出し}}\n関連: {{リンク}}\n## {{辞書}}\n{{本文}}"
        let expanded = NoteTemplate.expand(template, hit: hit)
        XCTAssertEqual(
            expanded,
            "# 民主\n関連: [[民主]]\n## テスト辞典\nみんしゅ"
        )
    }

    func testNoteTemplateExpandsGenericTokens() {
        let hit = Hit(heading: "語彙", segments: [.text("本文")], dictTitle: "辞書")
        let expanded = NoteTemplate.expand("{{見出し}}|{{リンク}}|{{辞書}}|{{本文}}", hit: hit)
        XCTAssertEqual(expanded, "語彙|[[語彙]]|辞書|本文")
    }

    // MARK: - Note reading

    func testReadingPrefersKanaSideOfBrackets() {
        func reading(_ heading: String) -> String {
            NoteWriter.reading(for: Hit(heading: heading, segments: [], dictTitle: "テスト辞典"))
        }
        // Kanji-first heading with a kana reading in brackets → the kana interior.
        XCTAssertEqual(reading("石母田正【いしもだしょう】"), "いしもだしょう")
        XCTAssertEqual(reading("石母田正［いしもだしょう］"), "いしもだしょう")
        XCTAssertEqual(reading("石母田正[いしもだしょう]"), "いしもだしょう")
        // Non-kana bracket interior keeps the current kanji-side preference.
        XCTAssertEqual(reading("集積回路【IC】"), "集積回路")
        // Kana-first heading with a kanji bracket interior keeps the current kana-side prefix.
        XCTAssertEqual(reading("いしもだ‐しょう【石母田正】"), "いしもだ‐しょう")
        // No kana-only bracket group → unchanged fallback (empty when no 【).
        XCTAssertEqual(reading("語源"), "")
        XCTAssertEqual(reading("語彙【ごい】"), "ごい")
    }

    // MARK: - Favorite id collisions

    func testFavoriteIDIsCollisionFreeAndStable() {
        let first = Favorite(heading: "c", dict: "a|b", body: "", added: Date())
        let second = Favorite(heading: "b|c", dict: "a", body: "", added: Date())
        XCTAssertNotEqual(first.id, second.id)

        let a = Favorite(heading: "y", dict: "x", body: "", added: Date(timeIntervalSince1970: 0))
        let b = Favorite(heading: "y", dict: "x", body: "other", added: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(a.id, b.id)
        XCTAssertEqual(a.id, Favorite(heading: "y", dict: "x", body: "other", added: Date()).id)
    }

    // MARK: - Note filename collisions

    func testSanitizedFileNameCollidesForDifferentHeadings() {
        XCTAssertEqual(NoteWriter.sanitizedFileName(for: "A/B"), "A_B")
        XCTAssertEqual(
            NoteWriter.sanitizedFileName(for: "A/B"),
            NoteWriter.sanitizedFileName(for: "A:B")
        )
        XCTAssertNotEqual(
            NoteWriter.sanitizedFileName(for: "A/B"),
            NoteWriter.sanitizedFileName(for: "AB")
        )
    }

    func testSaveSameHeadingTwiceSucceeds() {
        let hit = Hit(heading: "再保存", segments: [.text("本文")], dictTitle: "辞典X")

        let first = NoteWriter.save(hit: hit, to: notesFolder, template: NoteTemplate.default)
        let second = NoteWriter.save(hit: hit, to: notesFolder, template: NoteTemplate.default)

        guard case .success = first else {
            XCTFail("First save failed: \(first)")
            return
        }
        guard case .success = second else {
            XCTFail("Second save failed: \(second)")
            return
        }
    }

    func testNewSaveFencesGeneratedSectionWithMarkers() throws {
        let hit = Hit(heading: "マーカー", segments: [.text("本文")], dictTitle: "辞典X")
        let result = NoteWriter.save(hit: hit, to: notesFolder, template: NoteTemplate.default)
        let url: URL
        switch result {
        case .success(let savedURL):
            url = savedURL
        case .failure(let error):
            XCTFail("Save failed: \(error)")
            return
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("---\n"), text)
        XCTAssertTrue(text.contains("# マーカー"), text)
        XCTAssertTrue(text.contains("""
        <!-- quirel:begin 辞典X -->
        ## 辞典X

        > 本文
        <!-- quirel:end 辞典X -->
        """), text)
    }

    func testResaveOverMarkerFencedSectionReplacesOnlyInterior() throws {
        let heading = "再生成"
        let firstHit = Hit(heading: heading, segments: [.text("古い本文")], dictTitle: "辞典X")
        let firstResult = NoteWriter.save(hit: firstHit, to: notesFolder, template: NoteTemplate.default)
        let url: URL
        switch firstResult {
        case .success(let savedURL):
            url = savedURL
        case .failure(let error):
            XCTFail("First save failed: \(error)")
            return
        }

        let trailing = "手書きのメモ\n\n## 次の節\n\n次の本文\n"
        let original = try String(contentsOf: url, encoding: .utf8)
        try (original + "\n" + trailing).write(to: url, atomically: true, encoding: .utf8)

        let secondHit = Hit(heading: heading, segments: [.text("新しい本文")], dictTitle: "辞典X")
        let secondResult = NoteWriter.save(hit: secondHit, to: notesFolder, template: NoteTemplate.default)
        guard case .success = secondResult else {
            XCTFail("Second save failed: \(secondResult)")
            return
        }

        let updated = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(updated.contains("> 古い本文"), updated)
        XCTAssertTrue(updated.contains("""
        <!-- quirel:begin 辞典X -->
        ## 辞典X

        > 新しい本文
        <!-- quirel:end 辞典X -->
        """), updated)
        XCTAssertEqual(
            updated.components(separatedBy: "<!-- quirel:end 辞典X -->\n").last,
            trailing
        )
        XCTAssertEqual(updated.components(separatedBy: "<!-- quirel:begin 辞典X -->").count, 2)
        XCTAssertEqual(updated.components(separatedBy: "<!-- quirel:end 辞典X -->").count, 2)
    }

    func testLegacyNoteWithoutMarkersKeepsReplaceBehavior() throws {
        let heading = "従来ノート"
        let url = notesFolder.appendingPathComponent(
            NoteWriter.sanitizedFileName(for: heading) + ".md"
        )
        let original = """
        # 従来ノート

        ## 辞典X

        > 古い本文

        古いメモ

        ## 次の節

        次の本文
        """
        try (original + "\n").write(to: url, atomically: true, encoding: .utf8)

        let hit = Hit(heading: heading, segments: [.text("新しい本文")], dictTitle: "辞典X")
        let result = NoteWriter.save(hit: hit, to: notesFolder, template: NoteTemplate.default)
        guard case .success = result else {
            XCTFail("Save failed: \(result)")
            return
        }

        let updated = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(
            updated,
            "# 従来ノート\n\n## 辞典X\n\n> 新しい本文\n## 次の節\n\n次の本文\n"
        )
        XCTAssertFalse(updated.contains("quirel:begin"), updated)
        XCTAssertFalse(updated.contains("quirel:end"), updated)
    }

    func testConcurrentSavesToSameFileKeepBothSections() throws {
        let heading = "並行保存"
        let hits = [
            Hit(heading: heading, segments: [.text("Xの本文")], dictTitle: "辞典X"),
            Hit(heading: heading, segments: [.text("Yの本文")], dictTitle: "辞典Y"),
        ]

        for iteration in 0..<20 {
            let folder = notesFolder.appendingPathComponent("concurrent-\(iteration)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let group = DispatchGroup()
            let errorLock = NSLock()
            var errors: [Error] = []
            for hit in hits {
                group.enter()
                DispatchQueue.global().async {
                    let result = NoteWriter.save(hit: hit, to: folder, template: NoteTemplate.default)
                    if case .failure(let error) = result {
                        errorLock.lock()
                        errors.append(error)
                        errorLock.unlock()
                    }
                    group.leave()
                }
            }
            XCTAssertEqual(group.wait(timeout: .now() + 10), .success, "Saves timed out")
            XCTAssertTrue(errors.isEmpty, "Save failed: \(errors)")

            let url = folder.appendingPathComponent(NoteWriter.sanitizedFileName(for: heading) + ".md")
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(text.contains("## 辞典X"), text)
            XCTAssertTrue(text.contains("## 辞典Y"), text)
            XCTAssertTrue(text.contains("Xの本文"), text)
            XCTAssertTrue(text.contains("Yの本文"), text)
        }
    }

    func testSequentialSaveWithAnotherDictionaryAddsMarkersAndPreservesHandwriting() throws {
        let heading = "逐次保存"
        let handwritten = "手書きのメモ"
        let hitX = Hit(heading: heading, segments: [.text("X専用本文")], dictTitle: "辞典X")
        let hitY = Hit(heading: heading, segments: [.text("Y専用本文")], dictTitle: "辞典Y")

        let first = NoteWriter.save(hit: hitX, to: notesFolder, template: NoteTemplate.default)
        let url: URL
        switch first {
        case .success(let savedURL):
            url = savedURL
        case .failure(let error):
            XCTFail("First save failed: \(error)")
            return
        }

        let xBlock = """
        <!-- quirel:begin 辞典X -->
        ## 辞典X

        > X専用本文
        <!-- quirel:end 辞典X -->
        """
        var afterFirst = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(afterFirst.contains(xBlock), afterFirst)
        afterFirst += "\n\(handwritten)\n"
        try afterFirst.write(to: url, atomically: true, encoding: .utf8)

        let second = NoteWriter.save(hit: hitY, to: notesFolder, template: NoteTemplate.default)
        guard case .success = second else {
            XCTFail("Second save failed: \(second)")
            return
        }

        let updated = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(updated.contains("<!-- quirel:begin 辞典Y -->"), updated)
        XCTAssertTrue(updated.contains("<!-- quirel:end 辞典Y -->"), updated)
        XCTAssertTrue(updated.contains(xBlock), updated)
        XCTAssertTrue(updated.contains(handwritten), updated)
    }

    func testHandwrittenMarkerPrefixDoesNotFlipLegacyNoteIntoMarkerMode() throws {
        let heading = "手書きノート"
        let url = notesFolder.appendingPathComponent(
            NoteWriter.sanitizedFileName(for: heading) + ".md"
        )
        let original = """
        # 手書きノート

        <!-- quirel:begin hello

        ## 辞典X

        > 古い本文
        """
        try (original + "\n").write(to: url, atomically: true, encoding: .utf8)

        let hit = Hit(heading: heading, segments: [.text("新しい本文")], dictTitle: "辞典X")
        let result = NoteWriter.save(hit: hit, to: notesFolder, template: NoteTemplate.default)
        guard case .success = result else {
            XCTFail("Save failed: \(result)")
            return
        }

        let updated = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(updated.contains("<!-- quirel:begin hello"), updated)
        XCTAssertTrue(updated.contains("> 新しい本文"), updated)
        XCTAssertFalse(updated.contains("<!-- quirel:begin 辞典X -->"), updated)
        XCTAssertFalse(updated.contains("<!-- quirel:end 辞典X -->"), updated)
    }

    func testAnotherDictionaryMarkersDoNotChangeLegacySectionBehavior() throws {
        let heading = "別辞典ノート"
        let url = notesFolder.appendingPathComponent(
            NoteWriter.sanitizedFileName(for: heading) + ".md"
        )
        let original = """
        # 別辞典ノート

        <!-- quirel:begin 辞典Y -->
        ## 辞典Y

        > Yの本文
        <!-- quirel:end 辞典Y -->

        ## 辞典X

        > 古いX本文
        """
        try (original + "\n").write(to: url, atomically: true, encoding: .utf8)

        let hit = Hit(heading: heading, segments: [.text("新しいX本文")], dictTitle: "辞典X")
        let result = NoteWriter.save(hit: hit, to: notesFolder, template: NoteTemplate.default)
        guard case .success = result else {
            XCTFail("Save failed: \(result)")
            return
        }

        let updated = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(updated.contains("<!-- quirel:begin 辞典Y -->"), updated)
        XCTAssertTrue(updated.contains("<!-- quirel:end 辞典Y -->"), updated)
        XCTAssertTrue(updated.contains("> Yの本文"), updated)
        XCTAssertTrue(updated.contains("## 辞典X\n\n> 新しいX本文"), updated)
        XCTAssertFalse(updated.contains("<!-- quirel:begin 辞典X -->"), updated)
        XCTAssertFalse(updated.contains("<!-- quirel:end 辞典X -->"), updated)
    }

    func testMarkerTitleBreaksDoubleHyphens() throws {
        let hit = Hit(heading: "二重ハイフン", segments: [.text("本文")], dictTitle: "辞典--X")
        let first = NoteWriter.save(hit: hit, to: notesFolder, template: NoteTemplate.default)
        let url: URL
        switch first {
        case .success(let savedURL):
            url = savedURL
        case .failure(let error):
            XCTFail("First save failed: \(error)")
            return
        }

        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("<!-- quirel:begin 辞典- -X -->"), text)
        XCTAssertTrue(text.contains("<!-- quirel:end 辞典- -X -->"), text)
        XCTAssertFalse(text.contains("辞典--X -->"), text)

        let second = NoteWriter.save(hit: hit, to: notesFolder, template: NoteTemplate.default)
        guard case .success = second else {
            XCTFail("Second save failed: \(second)")
            return
        }
        let updated = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(updated.components(separatedBy: "<!-- quirel:begin 辞典- -X -->").count, 2)
        XCTAssertEqual(updated.components(separatedBy: "<!-- quirel:end 辞典- -X -->").count, 2)
    }

    func testLogseqAndMultiSectionTemplatesAreNotFenced() throws {
        let logseqHit = Hit(heading: "ログ", segments: [.text("ログ本文")], dictTitle: "辞典X")
        let first = NoteWriter.save(hit: logseqHit, to: notesFolder, template: NoteTemplate.logseqPreset)
        let logseqURL: URL
        switch first {
        case .success(let savedURL):
            logseqURL = savedURL
        case .failure(let error):
            XCTFail("First save failed: \(error)")
            return
        }
        let logseqText = try String(contentsOf: logseqURL, encoding: .utf8)
        XCTAssertFalse(logseqText.contains("quirel:"), logseqText)

        let template = """
        # {{見出し}}

        ## {{辞書}}

        {{引用}}

        ## メモ

        固定
        """
        let multiHit = Hit(heading: "複数節", segments: [.text("複数本文")], dictTitle: "辞典X")
        let multi = NoteWriter.save(hit: multiHit, to: notesFolder, template: template)
        let multiURL: URL
        switch multi {
        case .success(let savedURL):
            multiURL = savedURL
        case .failure(let error):
            XCTFail("Save failed: \(error)")
            return
        }
        let multiText = try String(contentsOf: multiURL, encoding: .utf8)
        XCTAssertFalse(multiText.contains("quirel:"), multiText)
    }

    func testSaveHeadinglessTemplateTwiceSucceeds() throws {
        let template = """
        ---
        tags: [辞書]
        ---

        ## {{辞書}}

        {{引用}}
        """
        let hit = Hit(heading: "見出しなし", segments: [.text("本文")], dictTitle: "辞典X")

        let first = NoteWriter.save(hit: hit, to: notesFolder, template: template)
        let second = NoteWriter.save(hit: hit, to: notesFolder, template: template)

        guard case .success = first else {
            XCTFail("First save failed: \(first)")
            return
        }
        guard case .success = second else {
            XCTFail("Second save failed: \(second)")
            return
        }
    }

    func testSaveRejectsDifferentHeadingWithCollidingFileName() throws {
        let firstHit = Hit(heading: "A/B", segments: [.text("最初の本文")], dictTitle: "辞典X")
        let collidingHit = Hit(heading: "A:B", segments: [.text("別の本文")], dictTitle: "辞典Y")

        let firstResult = NoteWriter.save(hit: firstHit, to: notesFolder, template: NoteTemplate.default)
        let url: URL
        switch firstResult {
        case .success(let savedURL):
            url = savedURL
        case .failure(let error):
            XCTFail("First save failed: \(error)")
            return
        }
        let before = try Data(contentsOf: url)

        let secondResult = NoteWriter.save(hit: collidingHit, to: notesFolder, template: NoteTemplate.default)
        switch secondResult {
        case .success:
            XCTFail("Save for colliding heading should have failed")
        case .failure(let error):
            XCTAssertTrue(error is NoteWriterError, "Unexpected error: \(error)")
        }

        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    // MARK: - Highlighting

    func testHighlightedPreservesTextAndUsesColourOnly() {
        let text = "これは民主主義のテストです"
        let result = highlighted(text, query: "民主", base: .primary, highlight: .yellow)
        XCTAssertEqual(String(result.characters), text)
        let runs = Array(result.runs)
        XCTAssertFalse(runs.isEmpty)
        // The query run is tinted with the highlight colour but carries no background box.
        let highlightedRuns = runs.filter { run in
            run.foregroundColor == .yellow
        }
        XCTAssertFalse(highlightedRuns.isEmpty)
        let highlightedText = highlightedRuns.map { String(result.characters[$0.range]) }.joined()
        XCTAssertEqual(highlightedText, "民主")
        XCTAssertTrue(runs.allSatisfy { $0.backgroundColor == nil })
    }

    func testQueryVariantsHandlesWidthCaseKanaAndSpace() {
        XCTAssertTrue(DictModel.queryVariants("でもくらしー").contains("デモクラシー"))
        XCTAssertTrue(DictModel.queryVariants("ﾃﾞﾓｸﾗｼｰ").contains("デモクラシー"))
        XCTAssertTrue(DictModel.queryVariants("Democracy").contains("democracy"))
        XCTAssertTrue(DictModel.queryVariants("ゼロ ウェイスト").contains("ゼロウェイスト"))
        XCTAssertEqual(DictModel.queryVariants("民主主義").first, "民主主義")
    }

    func testUserDictSanitizersKeepFormatIntact() {
        XCTAssertEqual(UserDict.sanitizeHeading("因子\n別行"), "因子 別行")
        XCTAssertEqual(UserDict.sanitizeBody("a\n## 見出し\nb"), "a\n ## 見出し\nb")
        XCTAssertEqual(UserDict.sanitizeBody("# title: X"), " # title: X")
        XCTAssertEqual(UserDict.sanitizeBody("普通の本文\n2行目"), "普通の本文\n2行目")
    }

    // MARK: - UserDict.append

    func testUserDictAppendCreatesFileWithDefaultHeader() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserDictTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("mine.usrdict").path
        try UserDict.append(heading: "見出し", body: "本文", toFile: file)

        let text = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# title: マイ辞書\n"), text)
        XCTAssertTrue(text.contains("\n## 見出し\n本文\n"), text)
    }

    func testUserDictAppendPreservesExistingEntries() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserDictTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("mine.usrdict").path
        let existing = "# title: マイ辞書\n\n## 既存\n本文1\n"
        try existing.write(toFile: file, atomically: true, encoding: .utf8)

        try UserDict.append(heading: "追加", body: "本文2", toFile: file)

        let text = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix(existing), text)
        XCTAssertTrue(text.hasSuffix("\n## 追加\n本文2\n"), text)
        let loaded = UserDict.load(path: file)
        XCTAssertEqual(loaded?.entries.map(\.heading), ["既存", "追加"])
        XCTAssertEqual(loaded?.entries.map(\.body), ["本文1", "本文2"])
    }

    func testUserDictAppendInvalidUTF8ThrowsAndLeavesFileUntouched() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserDictTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("mine.usrdict")
        let before = Data([0xFF, 0xFE, 0x00])
        try before.write(to: fileURL)

        XCTAssertThrowsError(try UserDict.append(heading: "見出し", body: "本文", toFile: fileURL.path))

        XCTAssertEqual(try Data(contentsOf: fileURL), before)
    }

    func testUserDictScanFindsUppercaseExtension() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UserDictTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let upper = dir.appendingPathComponent("test.USRDICT").path
        try "# title: Upper\n\n## 見出し\n本文\n".write(toFile: upper, atomically: true, encoding: .utf8)
        let mixed = dir.appendingPathComponent("mixed.Usrdict").path
        try "# title: Mixed\n\n## 見出し2\n本文2\n".write(toFile: mixed, atomically: true, encoding: .utf8)

        let found = UserDict.scan(folder: dir.path)
        XCTAssertEqual(found.map(\.title), ["Mixed", "Upper"])
        XCTAssertEqual(Set(found.map(\.path)), [mixed, upper])
    }

    func testSortHitsForDisplayOrderModes() {
        let d = UserDefaults.standard
        let savedMode = d.string(forKey: "dictOrder")
        let savedList = d.stringArray(forKey: "dictOrderList")
        defer {
            if let m = savedMode { d.set(m, forKey: "dictOrder") } else { d.removeObject(forKey: "dictOrder") }
            if let l = savedList { d.set(l, forKey: "dictOrderList") } else { d.removeObject(forKey: "dictOrderList") }
        }
        let hits = [
            Hit(heading: "x", segments: [.text("a")], dictTitle: "広辞苑第六版"),
            Hit(heading: "x", segments: [.text("b")], dictTitle: "百科事典X"),
            Hit(heading: "x", segments: [.text("c")], dictTitle: "三省堂　スーパー大辞林"),
        ]
        d.set("custom", forKey: "dictOrder")
        d.set(["百科事典X", "広辞苑第六版"], forKey: "dictOrderList")
        XCTAssertEqual(DictModel.sortHitsForDisplay(hits, selectedTitle: nil).map(\.dictTitle),
                       ["百科事典X", "広辞苑第六版", "三省堂　スーパー大辞林"])
        d.set("title", forKey: "dictOrder")
        let byTitle = DictModel.sortHitsForDisplay(hits, selectedTitle: nil).map(\.dictTitle)
        XCTAssertEqual(byTitle, byTitle.sorted())
    }

    func testSortHitsForDisplayTitleSortsScrambledHits() {
        let d = UserDefaults.standard
        let savedMode = d.string(forKey: "dictOrder")
        defer {
            if let m = savedMode { d.set(m, forKey: "dictOrder") } else { d.removeObject(forKey: "dictOrder") }
        }
        d.set("title", forKey: "dictOrder")
        let titles = ["ろ辞典", "あ辞典", "は辞典", "い辞典"]
        let hits = titles.map { Hit(heading: "x", segments: [.text($0)], dictTitle: $0) }
        XCTAssertEqual(
            DictModel.sortHitsForDisplay(hits, selectedTitle: nil).map(\.dictTitle),
            titles.sorted()
        )
    }

    func testMatchRankBodyOnlyExactLosesToHeadingPrefix() {
        XCTAssertEqual(DictModel.matchRank(heading: "民主", query: "民主", fromBody: true), 3)
        XCTAssertEqual(DictModel.matchRank(heading: "民主主義", query: "民主", fromBody: false), 1)
        XCTAssertEqual(DictModel.matchRank(heading: "民主", query: "民主", fromBody: false), 0)
        XCTAssertEqual(DictModel.matchRank(heading: "主義民主", query: "民主", fromBody: false), 2)
        XCTAssertEqual(DictModel.matchRank(heading: "その他", query: "民主", fromBody: false), 3)
    }

    func testGaijiTablesJSONCoversEncyclopediaMacron() throws {
        // Bundled EBMac-derived gaiji tables must map the 世界大百科 E1 code to ē (dēmokratia).
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/GaijiTables.json")
        let data = try Data(contentsOf: url)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let tables = obj["tables"] as! [String: Any]
        let ebst = tables["EBSTUDIO"] as! [String: Any]
        let h = ebst["h"] as! [String: String]
        XCTAssertEqual(h["41526"], "\u{0113}")
        let rules = obj["dicts"] as! [[String: String]]
        XCTAssertTrue(rules.contains { ($0["match"] ?? "").contains("世界大百科") })
        // 小学館 中日／日中辞典 (EBXA-C) table from EBWin's ZHONG_RI-ExtB.map
        let zh = (tables["ZHONG_RI_EXTB"] as! [String: Any])["h"] as! [String: String]
        XCTAssertEqual(zh["42595"], "\u{3010}")
        XCTAssertTrue(rules.contains { ($0["match"] ?? "").contains("小学館「中日") })
    }

    func testReadingPrefix() {
        XCTAssertEqual(DictModel.readingPrefix(of: "あいあいがさ【相合傘で行く】（和英）"), "あいあいがさ")
        XCTAssertEqual(DictModel.readingPrefix(of: "よたもの【与太者】（和英）"), "よたもの")
        XCTAssertEqual(DictModel.readingPrefix(of: "くさのね-みんしゅしゅぎ【草の根民主主義】"), "")   // 記号入りは除外
        XCTAssertEqual(DictModel.readingPrefix(of: "相合傘で行く"), "")
    }

    func testHeadingBridgeFindsDaijirinWaEiHeading() throws {
        // The 大辞林 和英 entry 「あいあいがさ【相合傘で行く】（和英）」 is not reachable through the
        // book's EPWING word index (key is only 相合傘/あいあいがさ); the FTS-heading bridge must find it.
        let book = NSHomeDirectory() + "/Dictionaries/epwing/1.Kokugo/Daijirin"
        let db = DictModel.fullTextIndexURL(for: book).path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: book) && FileManager.default.fileExists(atPath: db))
        _ = dict_init()
        let dicts = [DictInfo(path: book, title: "三省堂　スーパー大辞林")]
        let hits = DictModel.searchAllBooks(dicts: dicts, query: "相合傘で行く", method: 5).hits
        XCTAssertTrue(hits.contains { $0.heading.contains("相合傘で行く") },
                      "bridge hits: \(hits.map(\.heading))")
        XCTAssertTrue(hits.contains { $0.dictTitle.contains("大辞林") })
    }

    func testRefTermStripsArrowDecorations() {
        // 大辞林 和英 subbook writes 「→英和」 in the body; clicking the chip must search 「英和」.
        XCTAssertEqual(NoteWriter.refTerm("→英和"), "英和")
        XCTAssertEqual(NoteWriter.refTerm("→みん‐しゅ【民主】"), "民主")
        XCTAssertEqual(NoteWriter.refTerm(" ⇒ 広辞苑 "), "広辞苑")
        XCTAssertEqual(NoteWriter.refTerm("Ａ／Ｂ"), "Ａ")
    }

    func testKanaPrefixIsPartOfTheWord() {
        // Regression: 「お」 must not be treated as a glued reading prefix (お土産 → 土産 was wrong).
        XCTAssertEqual(NoteWriter.normalizedHeading("お土産"), "お土産")
        XCTAssertEqual(NoteWriter.normalizedHeading("お茶"), "お茶")
        XCTAssertEqual(NoteWriter.displayHeading("お-みやげ【お土産】"), "お土産")
        XCTAssertEqual(NoteWriter.displayHeading("おみやげ[お土産]"), "お土産")
        XCTAssertEqual(NoteWriter.displayHeading("しんまくにおえぬ慎莫に負えぬ"), "しんまくにおえぬ慎莫に負えぬ")
    }

    func testNormalizedHeadingKeepsMainWordForKanjiBracket() {
        XCTAssertEqual(NoteWriter.normalizedHeading("民主主義［制］"), "民主主義")
        XCTAssertEqual(NoteWriter.normalizedHeading("民主主義【みんしゅしゅぎ】"), "民主主義")
        XCTAssertEqual(NoteWriter.normalizedHeading("集積回路【IC】"), "集積回路")
    }

    func testStripSMCRemovesResearchWrappers() {
        XCTAssertEqual(DictModel.stripSMC("ＳＭＣ：ＥRepublicanＳＭＣ：Ｓ"), "Republican")
        XCTAssertEqual(DictModel.stripSMC("cf. ＳＭＣ：ＥdemocracyＳＭＣ：Ｓ と"), "cf. democracy と")
        XCTAssertEqual(DictModel.stripSMC("普通のテキスト"), "普通のテキスト")
    }

    func testKanaTrimVariantsYieldsWordPart() {
        let variants = DictModel.kanaTrimVariants("慎莫に負えぬしんまくにおえぬ")
        XCTAssertTrue(variants.contains("慎莫に負えぬ"))
        XCTAssertTrue(DictModel.kanaTrimVariants("民主主義").isEmpty)
    }

    func testHighlightedNoMatchStillReturnsOriginalText() {
        let text = "abc"
        let result = highlighted(text, query: "zzz", base: .primary, highlight: .yellow)
        XCTAssertEqual(String(result.characters), text)
        XCTAssertTrue(result.runs.allSatisfy { $0.backgroundColor == nil })
    }

    func testNormalizedHeadingHandlesBracketsAndReadingPrefix() {
        XCTAssertEqual(NoteWriter.normalizedHeading("しゃぜつ[謝絶]"), "謝絶")
        XCTAssertEqual(NoteWriter.normalizedHeading("しゃぜつ　（謝絶）"), "謝絶")
        XCTAssertEqual(NoteWriter.normalizedHeading("shazetsu謝絶"), "謝絶")
        XCTAssertEqual(NoteWriter.normalizedHeading("しゃ‐ぜつ【謝絶】"), "謝絶")
        XCTAssertEqual(NoteWriter.normalizedHeading("謝絶する"), "謝絶する")
        XCTAssertEqual(NoteWriter.normalizedHeading("民主"), "民主")
    }

    func testDisplayHeadingPrefersKanji() {
        XCTAssertEqual(NoteWriter.displayHeading("いしもだ‐しょう【石母田正】‥シヤウ"), "石母田正")
        XCTAssertEqual(NoteWriter.displayHeading("石母田正【いしもだしょう】"), "石母田正")
        XCTAssertEqual(NoteWriter.displayHeading("みんしゅ‐しゅぎ【民主主義】"), "民主主義")
        XCTAssertEqual(NoteWriter.displayHeading("アジア【Asia】"), "Asia")
        XCTAssertEqual(NoteWriter.displayHeading("あ【阿】"), "阿")
        XCTAssertEqual(NoteWriter.displayHeading("語源"), "語源")
        XCTAssertEqual(NoteWriter.displayHeading("しゃぜつ[謝絶]"), "謝絶")
    }

    // MARK: - Full-text + heading merge

    func testMergeFullTextHeadingHitsDedupesAndKeepsFTPositions() {
        let ftBody = Hit(heading: "民主主義【みんしゅしゅぎ】",
                         segments: [.text("FT本文")],
                         dictTitle: "辞典A")
        let subbookBody = Hit(heading: "民主主義【みんしゅしゅぎ】",
                              segments: [.text("見出し本文")],
                              dictTitle: "辞典A")
        let subbook1 = Hit(heading: "民主主義",
                           segments: [.text("サブブック1本文")],
                           dictTitle: "辞典A（サブブック2）")
        let subbook0Other = Hit(heading: "民主主義",
                                segments: [.text("見出し本文")],
                                dictTitle: "辞典A")
        let otherDict = Hit(heading: "民主主義",
                            segments: [.text("別辞典")],
                            dictTitle: "辞典B")

        let result = DictModel.mergeFullTextHeadingHits(
            ft: [ftBody],
            heading: [subbookBody, subbook1, subbook0Other, otherDict],
            budget: 300
        )

        // FT hit stays first with its own body; same title+normalized heading is dropped.
        XCTAssertEqual(result.hits.map(\.dictTitle), ["辞典A", "辞典A（サブブック2）", "辞典B"])
        XCTAssertEqual(result.hits.map(\.heading), ["民主主義【みんしゅしゅぎ】", "民主主義", "民主主義"])
        guard case .text(let firstBody)? = result.hits[0].segments.first else {
            return XCTFail("expected text segment")
        }
        XCTAssertEqual(firstBody, "FT本文")
        // Distinct dictTitle values: 辞典A, 辞典A（サブブック2）, 辞典B
        XCTAssertEqual(result.booksWithHits, 3)
    }

    func testMergeFullTextHeadingHitsRespectsBudget() {
        let ft = (0..<2).map { i in
            Hit(heading: "語\(i)", segments: [.text("ft\(i)")], dictTitle: "辞典A")
        }
        let heading = (0..<5).map { i in
            Hit(heading: "語\(i)", segments: [.text("h\(i)")], dictTitle: "辞典B")
        }
        let result = DictModel.mergeFullTextHeadingHits(ft: ft, heading: heading, budget: 4)
        XCTAssertEqual(result.hits.count, 4)
        XCTAssertEqual(result.hits.map(\.dictTitle), ["辞典A", "辞典A", "辞典B", "辞典B"])
        // FT entries occupied both "語0"/"語1" in 辞典A, so heading 辞典B's 語0/語1 stay
        // because dedupe is keyed by dictionary title as well as normalized heading.
        XCTAssertEqual(result.booksWithHits, 2)
    }

    // MARK: - Persistence safety

    @MainActor
    func testCorruptFavoritesAreBackedUpAndNotOverwritten() {
        let suiteName = "FavoritesStoreTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Could not create test defaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let corrupt = "[{\"heading\":\"broken\""
        defaults.set(corrupt, forKey: "favorites")

        let store = FavoritesStore(defaults: defaults)
        XCTAssertTrue(store.items.isEmpty)

        let favorite = Favorite(heading: "見出し", dict: "辞典", body: "本文", added: Date())
        store.toggle(favorite)

        // The original corrupt payload must remain untouched.
        XCTAssertEqual(defaults.string(forKey: "favorites"), corrupt)

        // A backup of the corrupt snapshot must exist under a separate key.
        let all = defaults.dictionaryRepresentation()
        let backupKeys = all.keys.filter { $0.hasPrefix("favorites.corrupt.") }
        XCTAssertFalse(backupKeys.isEmpty, "Expected corrupt favorites backup key")
        XCTAssertTrue(backupKeys.contains { all[$0] as? String == corrupt },
                      "Backup did not preserve the corrupt JSON: \(backupKeys)")
    }

    func testMigrationMovesOldFolderAndSetsFlag() throws {
        let suiteName = "MigrationTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Could not create test defaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("MigrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let oldDir = base.appendingPathComponent("DictApp", isDirectory: true)
        try FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
        try "index".write(to: oldDir.appendingPathComponent("data.sqlite"), atomically: true, encoding: .utf8)

        Migration.runIfNeeded(
            defaults: defaults,
            baseDirectory: base,
            oldDomainName: "MigrationTests.old-\(UUID().uuidString)"
        )

        let newDir = base.appendingPathComponent("Quirel", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newDir.path))
        XCTAssertTrue(defaults.bool(forKey: "didMigrateFromDictApp"))
    }

    func testMigrationLeavesFlagFalseWhenDestinationOccupied() throws {
        let suiteName = "MigrationTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Could not create test defaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("MigrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let oldDir = base.appendingPathComponent("DictApp", isDirectory: true)
        let newDir = base.appendingPathComponent("Quirel", isDirectory: true)
        try FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)

        Migration.runIfNeeded(
            defaults: defaults,
            baseDirectory: base,
            oldDomainName: "MigrationTests.old-\(UUID().uuidString)"
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: oldDir.path))
        XCTAssertFalse(defaults.bool(forKey: "didMigrateFromDictApp"))
    }

    func testMigrationSetsFlagWhenNothingToMigrate() throws {
        let suiteName = "MigrationTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Could not create test defaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("MigrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        Migration.runIfNeeded(
            defaults: defaults,
            baseDirectory: base,
            oldDomainName: "MigrationTests.old-\(UUID().uuidString)"
        )

        XCTAssertTrue(defaults.bool(forKey: "didMigrateFromDictApp"))
    }
}
