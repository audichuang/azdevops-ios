import Foundation
import Testing
@testable import AzDevOps
@testable import AzDevOpsKit

struct BoardUXTests {
    @Test func moveToastNamesCardColumnAndNote() {
        #expect(BoardsModel.moveToastText(cardId: 26, column: "Active", split: false, done: false, note: nil) == "#26 → Active")
        #expect(BoardsModel.moveToastText(cardId: 26, column: "Active", split: true, done: false, note: "已指派給你") == "#26 → Active（進行中） · 已指派給你")
        #expect(BoardsModel.moveToastText(cardId: 3, column: "Resolved", split: true, done: true, note: nil) == "#3 → Resolved（已完成）")
    }

    @Test func emptyColumnTitleSeparatesFilteredFromEmpty() {
        #expect(BoardsModel.emptyColumnTitle(filterActive: false, search: "") == "此欄位沒有卡片")
        #expect(BoardsModel.emptyColumnTitle(filterActive: true, search: "") == "沒有符合條件的卡片")
        #expect(BoardsModel.emptyColumnTitle(filterActive: false, search: " bug ") == "沒有符合條件的卡片")
        #expect(BoardsModel.emptyColumnTitle(filterActive: false, search: "   ") == "此欄位沒有卡片")
    }

    @Test func emptyDescriptionOnlyWritableWhenAlreadyMarkdown() {
        let unknown = WorkItem(id: 1, rev: 1, fields: ["System.Title": .string("t")], multilineFieldsFormat: [:])
        let html = WorkItem(id: 2, rev: 1, fields: ["System.Title": .string("t")], multilineFieldsFormat: ["System.Description": "html"])
        let md = WorkItem(id: 3, rev: 1, fields: ["System.Title": .string("t")], multilineFieldsFormat: ["System.Description": "markdown"])
        #expect(CardDetailModel.emptyDescriptionAction(for: unknown) == .openInAzure)
        #expect(CardDetailModel.emptyDescriptionAction(for: html) == .openInAzure)
        #expect(CardDetailModel.emptyDescriptionAction(for: md) == .addMarkdown)
    }
}
