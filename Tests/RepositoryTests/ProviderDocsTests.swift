import Foundation
import MeterDomain
import Testing

/// Every provider documents its external contracts. Remove this file with `docs/providers`.
@Suite struct ProviderDocsTests {
    @Test(arguments: ProviderID.allCases)
    func everyProviderHasAContractDoc(_ provider: ProviderID) throws {
        let docs = try FileManager.default.contentsOfDirectory(
            atPath: Repository.root.appending(path: "docs/providers").path)
        #expect(
            docs.contains { $0.hasPrefix(provider.rawValue) && $0.hasSuffix(".md") },
            "Add docs/providers/\(provider.rawValue).md with the provider's external contracts and rules."
        )
    }
}
