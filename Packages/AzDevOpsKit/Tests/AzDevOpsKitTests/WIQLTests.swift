import Testing
@testable import AzDevOpsKit

@Test func wiqlLiteralDoublesQuotes() {
    #expect(wiqlLiteral("Sprint 'X'") == "'Sprint ''X'''")
}

@Test func parsesAzureDates() {
    #expect(AzureJSON.parseDate("2026-12-18T20:48:31Z") != nil)
    #expect(AzureJSON.parseDate("2026-12-18T20:48:31.1234567Z") != nil)
    #expect(AzureJSON.parseDate("2026-12-18T20:48:31.12Z") != nil)
}
