import Foundation
import Testing
@testable import MPCMSKit

@Suite("Markdown Block Parser")
struct MarkdownBlockParserTests {
    @Test("Parses headings, paragraphs, code blocks, quotes, lists, breaks, and images")
    func parseFullDocument() {
        let markdown = """
        # Hello MPCMS

        First paragraph line one
        line two with **bold**.

        ---

        > Quoted thought
        >
        > - Nested bullet

        ```swift
        let x = 42
        ```

        - Alpha
        - Beta

        1. First
        2. Second

        ![Sunset](https://media.example.com/sunset.webp)
        """

        let blocks = MarkdownBlockParser.parse(markdown)
        #expect(blocks.count == 8)
        #expect(blocks[0] == .heading(level: 1, text: "Hello MPCMS"))
        #expect(blocks[1] == .paragraph("First paragraph line one\nline two with **bold**."))
        #expect(blocks[2] == .thematicBreak)
        #expect(blocks[3] == .blockquote([.paragraph("Quoted thought"), .unorderedList(["Nested bullet"])]))
        #expect(blocks[4] == .codeBlock(language: "swift", code: "let x = 42"))
        #expect(blocks[5] == .unorderedList(["Alpha", "Beta"]))
        #expect(blocks[6] == .orderedList(start: 1, items: ["First", "Second"]))
        #expect(blocks[7] == .image(alt: "Sunset", url: URL(string: "https://media.example.com/sunset.webp")!))
    }
}
