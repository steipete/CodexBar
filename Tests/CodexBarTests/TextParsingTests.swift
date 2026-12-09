import Testing
@testable import CodexBarCore

struct TextParsingTests {
    @Test
    func `first capture preserves text and selects only the first match`() {
        #expect(TextParsing.firstCapture(pattern: #"value=(.*)"#, text: "🦞value=  1,234.56  ") == "  1,234.56  ")
        #expect(TextParsing.firstCapture(pattern: #"VALUE: ([a-z]+)"#, text: "🦞value: ok") == nil)
        #expect(TextParsing.firstCapture(
            pattern: #"VALUE: ([a-z]+)"#,
            text: "🦞value: ok",
            options: [.caseInsensitive]) == "ok")
        #expect(TextParsing.firstCapture(pattern: #"()"#, text: "value")?.isEmpty == true)
        #expect(TextParsing.firstCapture(pattern: #"(a)?b"#, text: "b ab") == nil)
        #expect(TextParsing.firstCapture(pattern: #"value"#, text: "value") == nil)
        #expect(TextParsing.firstCapture(pattern: #"["#, text: "value") == nil)
    }

    @Test
    func `quota slugs preserve Unicode letters and collapse separators`() {
        #expect(TextParsing.slug("— Café / 试用 ++ 42 —") == "café-试用-42")
        #expect(TextParsing.slug(" / 🦞 ++ ").isEmpty)
    }

    @Test
    func `strip ANSI codes removes cursor visibility CSI`() {
        let input = "\u{001B}[?25hhello\u{001B}[0m"
        let stripped = TextParsing.stripANSICodes(input)
        #expect(stripped == "hello")
    }

    @Test
    func `first number parses decimal separators`() {
        let dotDecimal = TextParsing.firstNumber(pattern: #"Credits:\s*([0-9][0-9., ]*)"#, text: "Credits: 54.72")
        #expect(dotDecimal == 54.72)

        let commaDecimal = TextParsing.firstNumber(pattern: #"Credits:\s*([0-9][0-9., ]*)"#, text: "Credits: 54,72")
        #expect(commaDecimal == 54.72)

        let mixedCommaDecimal = TextParsing.firstNumber(
            pattern: #"Credits:\s*([0-9][0-9., ]*)"#,
            text: "Credits: 1.234,56")
        #expect(mixedCommaDecimal == 1234.56)

        let mixedDotDecimal = TextParsing.firstNumber(
            pattern: #"Credits:\s*([0-9][0-9., ]*)"#,
            text: "Credits: 1,234.56")
        #expect(mixedDotDecimal == 1234.56)
    }
}
