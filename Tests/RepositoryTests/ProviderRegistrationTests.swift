import Foundation
import MeterDomain
import Testing

/// The places a new `ProviderID` case needs that no `switch` reaches. The compiler names the
/// rest once the case exists.
@Suite struct ProviderRegistrationTests {
    @Test(arguments: ProviderID.allCases)
    func everyProviderHasItsOwnModuleAndTests(_ provider: ProviderID) throws {
        let module = "Provider" + provider.displayName.replacing(" ", with: "")
        let package = try Repository.text("Package.swift")
        let providers = try #require(package.firstMatch(of: /let providers = \[([^\]]*)\]/)).1
        #expect(
            providers.contains("\"\(module)\""),
            "Package.swift: add \"\(module)\" to `providers`, so MeterApp links it.")
        #expect(
            package.contains(".testTarget(\n            name: \"\(module)Tests\""),
            "Package.swift: add the \(module)Tests test target.")
        #expect(
            Repository.exists("Sources/\(module)"),
            "Put the provider's credentials, wire formats, and mapping in Sources/\(module).")
    }
}
