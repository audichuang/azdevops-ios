import Foundation
import Testing
@testable import AzDevOps
@testable import AzDevOpsKit

struct ScopeAndSearchTests {
    @Test func reconcileKeepsStoredWhenProjectsUnknownAndDropsMissingOtherwise() {
        func project(_ id: String) -> Project { try! JSONDecoder().decode(Project.self, from: Data("{\"id\":\"\(id)\",\"name\":\"\(id)\"}".utf8)) }
        let a = project("a"), b = project("b")
        #expect(Session.reconcile(["x"], available: []) == ["x"])
        #expect(Session.reconcile(["a", "x"], available: [a, b]) == ["a"])
        #expect(Session.reconcile([], available: [a]) == [])
    }

    @Test func searchReferenceParsesExactIds() {
        #expect(SearchScreen.Reference("!87") == .pullRequest(87))
        #expect(SearchScreen.Reference(" #1402 ") == .workItem(1402))
        #expect(SearchScreen.Reference("# 5") == .workItem(5))
        #expect(SearchScreen.Reference("#0") == nil)
        #expect(SearchScreen.Reference("#abc") == nil)
        #expect(SearchScreen.Reference("87") == nil)
        #expect(SearchScreen.Reference("!8 7") == nil)
    }
}
