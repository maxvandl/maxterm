import XCTest
@testable import MaxTerm

final class ThemeTests: MaxTermTestCase {
    /// A minimal theme folder in the documented format (scheme.theme JSON with // comments, optional gui.theme).
    private func makeTheme(named name: String, in dir: URL) throws {
        let folder = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        // test theme
        {
          "styles": [
            { "name": "text.default", "style": { "foreground": "#c0c0c0", "background": "#101010",
                                                 "fontFamilies": "Menlo, Monaco", "fontSize": 15 } },
            { "name": "text.selection", "style": { "background": "#80335577" } },
            { "name": "terminal.ansiRed", "style": { "foreground": "#C4265E" } }
          ],
          "scopes": [
            { "scope": "string", "style": { "foreground": "#E6DB74" } },
            { "scope": ["token.error-token"], "style": { "foreground": "#f44747" } },
            { "scope": "meta.diff, meta.diff.header", "style": { "foreground": "#75715E" } },
            { "scope": "constant.numeric - match", "style": { "foreground": "#000000" } }
          ]
        }
        """.write(to: folder.appendingPathComponent("scheme.theme"), atomically: true, encoding: .utf8)
        try "QWidget {\n\tbackground-color: #202020;\n}\nQTabBar::tab:selected {\n\tbackground-color: #303030;\n}\n"
            .write(to: folder.appendingPathComponent("gui.theme"), atomically: true, encoding: .utf8)
    }

    func testLoadsThemeFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("themes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try makeTheme(named: "night", in: dir)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("not-a-theme"), withIntermediateDirectories: true)

        let themes = ThemeLoader.loadAll(from: dir)
        XCTAssertEqual(themes.map(\.name), ["MaxTerm Dark", "MaxTerm Teal", "night"])
        let t = themes[2]
        func red(_ c: NSColor) -> CGFloat { c.usingColorSpace(.sRGB)!.redComponent }
        XCTAssertEqual(red(t.background), 0x10 / 255, accuracy: 0.01)
        XCTAssertEqual(red(t.chrome), 0x20 / 255, accuracy: 0.01)            // from gui.theme
        XCTAssertEqual(red(t.tab), 0x30 / 255, accuracy: 0.01)
        XCTAssertEqual(red(t.ansi[1]), 0xC4 / 255, accuracy: 0.01)          // terminal.ansiRed
        XCTAssertEqual(t.ansi.count, 16)
        XCTAssertEqual(t.fontFamilies, ["Menlo", "Monaco"])
        XCTAssertEqual(t.fontSize, 15)
        XCTAssertNotNil(t.color(forScope: "token.error-token.macos"))         // longest-prefix match
        XCTAssertNotNil(t.color(forScope: "meta.diff.header"))                // comma-separated selectors
        XCTAssertNil(t.scopeColors["constant.numeric - match"])               // exclusions skipped
    }

    func testBuiltInThemeHasHighlightColors() {
        XCTAssertTrue(AppTheme.dark.scopeColors.isEmpty)
        for scope in ["token.error-token", "string.quoted", "constant.numeric", "markup.heading", "punctuation.definition.block"] {
            XCTAssertNotNil(AppTheme.dark.color(forScope: scope), scope)
        }
    }

    func testColorParse() {
        XCTAssertEqual(ColorParse.parse("#805050FF")!.usingColorSpace(.sRGB)!.alphaComponent, 0x80 / 255, accuracy: 0.01)
        XCTAssertNotNil(ColorParse.parse("white, #f0f0f8ff"))
        XCTAssertNil(ColorParse.parse("nonsense"))
    }

    /// Fonts dropped into the fonts folder become available to themes by family name.
    func testRegistersFontsFromFolder() throws {
        let source = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Courier New.ttf")
        guard FileManager.default.fileExists(atPath: source.path) else { throw XCTSkip("sample font not present") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fonts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.copyItem(at: source, to: dir.appendingPathComponent("Sample.ttf"))
        try "not a font".write(to: dir.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        ThemeLoader.registerFonts(in: dir)                                   // ignores non-font files
        XCTAssertNotNil(NSFont(name: "CourierNewPSMT", size: 12))
    }
}
