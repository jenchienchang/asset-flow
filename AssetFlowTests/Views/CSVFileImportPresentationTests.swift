//  AssetFlow — snapshot-based portfolio management for macOS.
//  Copyright (C) 2026 Jen-Chien Chang
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program.  If not, see <https://www.gnu.org/licenses/>.
//

import Testing

@testable import AssetFlow

@Suite("CSV File Import Presentation Tests")
@MainActor
struct CSVFileImportPresentationTests {
  private let brokerA = BulkEntryPlatform.draft(name: "Broker A")
  private let brokerB = BulkEntryPlatform.draft(name: "Broker B")

  @Test("Canceling the file picker allows asset and cash flow requests to reopen it")
  func cancelAllowsReopening() {
    var presentation = CSVFileImportPresentation<CSVImportTarget>()

    presentation.request(.asset(platform: brokerA))
    #expect(presentation.isPresented)
    #expect(presentation.target == .asset(platform: brokerA))

    // SwiftUI dismisses before the cancellation callback.
    presentation.setPresented(false, requestID: presentation.requestID)
    presentation.cancel()
    #expect(!presentation.isPresented)
    #expect(presentation.target == nil)

    presentation.request(.asset(platform: brokerA))
    #expect(presentation.isPresented)
    #expect(presentation.target == .asset(platform: brokerA))

    presentation.setPresented(false, requestID: presentation.requestID)
    presentation.cancel()
    presentation.request(.cashFlow)
    #expect(presentation.isPresented)
    #expect(presentation.target == .cashFlow)
  }

  @Test("Successful selection retains the target until the completion callback")
  func completionAfterDismissalRetainsTarget() {
    var presentation = CSVFileImportPresentation<CSVImportTarget>()
    presentation.request(.cashFlow)

    // SwiftUI dismisses before onCompletion.
    presentation.setPresented(false, requestID: presentation.requestID)
    #expect(presentation.complete(requestID: presentation.requestID) == .cashFlow)
    #expect(!presentation.isPresented)
    #expect(presentation.target == nil)

    presentation.request(.asset(platform: brokerB))
    #expect(presentation.isPresented)
    #expect(presentation.complete(requestID: presentation.requestID) == .asset(platform: brokerB))
  }

  @Test("Old callbacks cannot consume a new file request after lock")
  func ignoresCallbacksFromCancelledRequest() {
    var presentation = CSVFileImportPresentation<CSVImportTarget>()
    presentation.request(.asset(platform: brokerA))
    let oldID = presentation.requestID
    presentation.cancel()

    presentation.request(.cashFlow)
    let newID = presentation.requestID

    presentation.setPresented(false, requestID: oldID)
    #expect(presentation.isPresented)
    #expect(presentation.complete(requestID: oldID) == nil)
    presentation.cancel(requestID: oldID)
    #expect(presentation.requestID == newID)
    #expect(presentation.target == .cashFlow)
    #expect(presentation.isPresented)
    #expect(presentation.complete(requestID: newID) == .cashFlow)
  }
}
