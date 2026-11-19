@testable import Cursive
import Foundation
import Testing

/// The About screen: every listed license text is in the app bundle (the fetch scripts and the
/// "About: build info and license notices" build phase put them there), and reflowing keeps
/// list items and copyright lines apart.
@MainActor
struct AcknowledgementsTests {
    @Test func everyLicenseFileIsBundled() {
        let items = Acknowledgement.swipeModels + Acknowledgement.dictionary + Acknowledgement.themes
            + [Acknowledgement.cursive]
        for item in items {
            for file in item.files {
                #expect(Acknowledgement.licenseFile(file) != nil, "\(file) for \(item.name) isn't in the bundle")
            }
        }
    }

    @Test func buildInfoHasACommit() {
        #expect(BuildInfo.commit?.isEmpty == false)
        #expect(BuildInfo.copyright?.hasPrefix("Copyright") == true)
    }

    @Test func reflowJoinsWrappedLinesButKeepsItemsApart() {
        let text = """
        Copyright (c) Some Company and its affiliates, and a few other holders.
        Copyright 2019 Another Company

        Redistribution and use in source and binary forms, with or without
        modification, are permitted provided that the following conditions are met:

        1. Redistributions of source code must retain the above copyright notice,
           this list of conditions and the following disclaimer.
        2. Short item.
        """
        // The expected text is one long line per paragraph.
        // swiftlint:disable line_length
        #expect(LicenseTextView.reflow(text) == """
        Copyright (c) Some Company and its affiliates, and a few other holders.
        Copyright 2019 Another Company

        Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

        1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
        2. Short item.
        """)
        // swiftlint:enable line_length
    }
}
