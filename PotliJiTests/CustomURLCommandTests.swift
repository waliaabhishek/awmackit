import XCTest

@testable import PotliJi

@MainActor
final class CustomURLCommandTests: XCTestCase {
    func testCanonicalAndLegacySchemesUseTheSameLinkRouterCommandParser() throws {
        let schemes = [
            AppIdentity.canonicalLinkRouterScheme,
            AppIdentity.canonicalProductScheme,
            AppIdentity.LegacyCompatibility.linkRouterScheme,
            AppIdentity.LegacyCompatibility.productScheme,
        ]
        let catalog = BrowserCatalog()

        for scheme in schemes {
            let url = try XCTUnwrap(
                URL(string: "\(scheme)://open?source=browser-extension&prompt=1&url=https%3A%2F%2Fexample.com")
            )
            XCTAssertTrue(CustomURLCommand.supports(url))
            let command = try CustomURLCommand(url: url, browserCatalog: catalog)
            guard case .open(let request) = command.action else {
                return XCTFail("Expected an open command for \(scheme).")
            }
            XCTAssertEqual(request.urls, [URL(string: "https://example.com")!])
            XCTAssertEqual(request.trigger, .browserExtension)
            XCTAssertTrue(request.forcePrompt)
        }
    }

    func testCanonicalProductSchemeClaimsRecognizedLinkRouterCommands() throws {
        let scheme = AppIdentity.canonicalProductScheme
        let urls = [
            "\(scheme)://open?url=https%3A%2F%2Fexample.com",
            "\(scheme)://clean?url=https%3A%2F%2Fexample.com",
            "\(scheme)://clean-and-copy?url=https%3A%2F%2Fexample.com",
            "\(scheme)://settings",
            "\(scheme)://history",
        ]
        let catalog = BrowserCatalog()

        for rawURL in urls {
            let url = try XCTUnwrap(URL(string: rawURL))
            XCTAssertTrue(CustomURLCommand.supports(url), "Expected \(rawURL) to remain supported.")
            XCTAssertNoThrow(try CustomURLCommand(url: url, browserCatalog: catalog))
        }
    }

    func testCanonicalProductSchemeDoesNotClaimUnknownModuleCommand() throws {
        let url = try XCTUnwrap(URL(string: "\(AppIdentity.canonicalProductScheme)://fixture"))

        XCTAssertFalse(CustomURLCommand.supports(url))
        XCTAssertThrowsError(try CustomURLCommand(url: url, browserCatalog: BrowserCatalog()))
    }

    func testDedicatedAndLegacySchemesPreserveSchemeLevelCompatibility() throws {
        let schemes = [
            AppIdentity.canonicalLinkRouterScheme,
            AppIdentity.LegacyCompatibility.linkRouterScheme,
            AppIdentity.LegacyCompatibility.productScheme,
        ]

        for scheme in schemes {
            let url = try XCTUnwrap(URL(string: "\(scheme)://fixture"))
            XCTAssertTrue(CustomURLCommand.supports(url), "Expected \(scheme) to remain Link Router-owned.")
        }
    }

    func testUnrelatedSchemeIsRejected() throws {
        let url = try XCTUnwrap(URL(string: "other-product://open?url=https%3A%2F%2Fexample.com"))
        XCTAssertFalse(CustomURLCommand.supports(url))
        XCTAssertThrowsError(try CustomURLCommand(url: url, browserCatalog: BrowserCatalog()))
    }
}
