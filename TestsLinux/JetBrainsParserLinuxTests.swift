import Foundation
import Testing
@testable import CodexBarCore

/// Tests for the regex-based JetBrains XML parser used on Linux.
/// These tests verify that the non-libxml2 implementation correctly parses
/// JetBrains AI Assistant quota files.
@Suite
struct JetBrainsParserLinuxTests {
    @Test
    func parsesQuotaXMLWithBothOptions() throws {
        let quotaInfo = [
            "{&#10;  &quot;type&quot;: &quot;Available&quot;,",
            "&#10;  &quot;current&quot;: &quot;7478.3&quot;,",
            "&#10;  &quot;maximum&quot;: &quot;1000000&quot;,",
            "&#10;  &quot;until&quot;: &quot;2026-11-09T21:00:00Z&quot;,",
            "&#10;  &quot;tariffQuota&quot;: {",
            "&#10;    &quot;current&quot;: &quot;7478.3&quot;,",
            "&#10;    &quot;maximum&quot;: &quot;1000000&quot;,",
            "&#10;    &quot;available&quot;: &quot;992521.7&quot;",
            "&#10;  }&#10;}",
        ].joined()
        let nextRefill = [
            "{&#10;  &quot;type&quot;: &quot;Known&quot;,",
            "&#10;  &quot;next&quot;: &quot;2026-01-16T14:00:54.939Z&quot;,",
            "&#10;  &quot;tariff&quot;: {",
            "&#10;    &quot;amount&quot;: &quot;1000000&quot;,",
            "&#10;    &quot;duration&quot;: &quot;PT720H&quot;",
            "&#10;  }&#10;}",
        ].joined()

        let data = Self.document(options: [
            "<option name=\"quotaInfo\" value=\"\(quotaInfo)\" />",
            "<option name=\"nextRefill\" value=\"\(nextRefill)\" />",
        ])
        let snapshot = try JetBrainsStatusProbe.parseXMLData(data, detectedIDE: nil)

        #expect(snapshot.quotaInfo.type == "Available")
        #expect(snapshot.quotaInfo.used == 7478.3)
        #expect(snapshot.quotaInfo.maximum == 1_000_000)
        #expect(snapshot.quotaInfo.available == 992_521.7)
        #expect(snapshot.refillInfo?.type == "Known")
        #expect(snapshot.refillInfo?.amount == 1_000_000)
    }

    @Test
    func parsesQuotaXMLWithOnlyQuotaInfo() throws {
        let quotaInfo = """
        {&quot;type&quot;:&quot;free&quot;,&quot;current&quot;:&quot;5000&quot;,&quot;maximum&quot;:&quot;100000&quot;}
        """

        let data = Self.document(options: ["<option name=\"quotaInfo\" value=\"\(quotaInfo)\" />"])
        let snapshot = try JetBrainsStatusProbe.parseXMLData(data, detectedIDE: nil)

        #expect(snapshot.quotaInfo.type == "free")
        #expect(snapshot.quotaInfo.used == 5000)
        #expect(snapshot.quotaInfo.maximum == 100_000)
        #expect(snapshot.refillInfo == nil)
    }

    @Test
    func parsesXMLWithReversedAttributeOrder() throws {
        // Test that parser handles value before name (different attribute order)
        let quotaInfo = """
        {&quot;type&quot;:&quot;paid&quot;,&quot;current&quot;:&quot;1000&quot;,&quot;maximum&quot;:&quot;50000&quot;}
        """

        let data = Self.document(options: ["<option value=\"\(quotaInfo)\" name=\"quotaInfo\" />"])
        let snapshot = try JetBrainsStatusProbe.parseXMLData(data, detectedIDE: nil)

        #expect(snapshot.quotaInfo.type == "paid")
        #expect(snapshot.quotaInfo.used == 1000)
        #expect(snapshot.quotaInfo.maximum == 50000)
    }

    @Test
    func handlesHTMLEntities() throws {
        let quotaInfo = [
            "{&quot;type&quot;:&quot;test&quot;",
            ",&quot;current&quot;:&quot;0&quot;",
            ",&quot;maximum&quot;:&quot;50000&quot;}",
        ].joined()

        let data = Self.document(options: ["<option name=\"quotaInfo\" value=\"\(quotaInfo)\" />"])
        let snapshot = try JetBrainsStatusProbe.parseXMLData(data, detectedIDE: nil)

        #expect(snapshot.quotaInfo.type == "test")
        #expect(snapshot.quotaInfo.maximum == 50000)
    }

    private static let invalidDocuments: [(String, [String])] = [
        ("\"AIAssistantQuotaManager2\"", []),
        ("\"SomeOtherComponent\"", ["<option name=\"quotaInfo\" value=\"{}\" />"]),
        ("\"AIAssistantQuotaManager2\"", ["<option name=\"quotaInfo\" value=\"\" />"]),
    ]

    @Test(arguments: Self.invalidDocuments)
    func `missing component or quota info is rejected`(component: String, options: [String]) {
        let data = Self.document(component: component, options: options)
        #expect(throws: JetBrainsStatusProbeError.noQuotaInfo) {
            _ = try JetBrainsStatusProbe.parseXMLData(data, detectedIDE: nil)
        }
    }

    @Test
    func parsesXMLWithSingleQuotes() throws {
        let quotaInfo = """
        {&quot;type&quot;:&quot;single&quot;,&quot;current&quot;:&quot;100&quot;,&quot;maximum&quot;:&quot;10000&quot;}
        """

        let data = Self.document(
            component: "'AIAssistantQuotaManager2'",
            options: ["<option name='quotaInfo' value='\(quotaInfo)' />"])
        let snapshot = try JetBrainsStatusProbe.parseXMLData(data, detectedIDE: nil)

        #expect(snapshot.quotaInfo.type == "single")
        #expect(snapshot.quotaInfo.maximum == 10000)
    }

    @Test(arguments: [false, true])
    func `portable XML extraction isolates the component and accepts both attribute orders`(reversed: Bool) {
        let quota = reversed ? "value='quota &quot;fixture&quot;' name='quotaInfo'" :
            "name='quotaInfo' value='quota &quot;fixture&quot;'"
        let xml = """
        <application>
          <component name='Other'><option name='quotaInfo' value='unrelated' /></component>
          <component name='AIAssistantQuotaManager2'>
            <option \(quota) />
            <option value='refill' name='nextRefill' />
          </component>
        </application>
        """
        let result = JetBrainsXMLParser.parse(data: Data(xml.utf8))
        #expect(result.quotaInfo == "quota &quot;fixture&quot;")
        #expect(result.nextRefill == "refill")
    }

    private static func document(
        component: String = "\"AIAssistantQuotaManager2\"",
        options: [String]) -> Data
    {
        let body = options.map { "    \($0)\n" }.joined()
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <application>
          <component name=\(component)>
        \(body)  </component>
        </application>
        """.utf8)
    }
}
