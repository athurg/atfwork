import Testing
@testable import ATFWork

private let installed = AppRelease(tag: "1.0.0", commit: "b")
private let stable = AppRelease(tag: "v1.10.0", commit: "d")
private let preview = AppRelease(tag: "main-latest", commit: "e")

// Letter order models successive commits on main.
private func update(_ releases: [AppRelease], from local: AppRelease = installed,
                    previews: Bool = true) throws -> AppRelease? {
    try AppRelease.choose(releases, installed: local, includePreview: previews, ahead: <)
}

@Test func stableOnlyUsesNumericVersions() throws {
    let older = AppRelease(tag: "v1.9.9", commit: "c")
    let beta = AppRelease(tag: "v2.0.0-beta", commit: "f")
    #expect(try update([stable, preview, older, beta], previews: false) == stable)
    #expect(try update([preview, beta], previews: false) == nil)
    #expect(try update([AppRelease(tag: "v1.0.0", commit: "c")], previews: false) == nil)
}

@Test func previewMustLeadBothStableAndInstalled() throws {
    #expect(try update([stable, preview]) == preview)
    #expect(try update([stable, AppRelease(tag: "main-latest", commit: "c")]) == stable)
    #expect(try update([stable, AppRelease(tag: "main-latest", commit: "d")]) == stable)
    let currentPreview = AppRelease(tag: "1.0.0", commit: "e")
    #expect(try update([stable, preview], from: currentPreview) == nil)
    #expect(try update([stable], from: currentPreview, previews: false) == nil)
    #expect(try update([preview], from: AppRelease(tag: "1.0.0", commit: "f")) == nil)
}

@Test func sameCommitDoesNotTriggerRepeatedPreview() throws {
    let releases = [AppRelease(tag: "v1.0.0", commit: "b"), AppRelease(tag: "main-latest", commit: "b")]
    let result = try AppRelease.choose(releases, installed: installed, includePreview: true) { _, _ in
        Issue.record("Identical commits should not require a comparison")
        return true
    }
    #expect(result == nil)
    #expect(try update([stable], from: AppRelease(tag: "1.0.0", commit: "d")) == stable)
}
