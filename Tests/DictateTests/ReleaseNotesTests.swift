import Testing
@testable import Dictate

@Test func releaseNotesPreserveSectionsAndSkipEmptyReleases() {
    let notes = ReleaseNotes.parse("""
    # Changelog
    Introduction
    ## Unreleased

    ## 1.1.0
    ### Fixed
    - A fix
    ## 1.0.0
    First public release.
    """)
    #expect(notes.map(\.id) == ["1.1.0", "1.0.0"])
    #expect(notes.first?.lines == ["### Fixed", "- A fix"])
    #expect(notes.last?.lines == ["First public release."])
}
