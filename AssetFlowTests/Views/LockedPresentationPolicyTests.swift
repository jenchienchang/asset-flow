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

import SwiftUI
import Testing

@testable import AssetFlow

@Suite("Locked Presentation Policy Tests")
@MainActor
struct LockedPresentationPolicyTests {
  @Test("Either lock source blocks a UI action")
  func combinesEnvironmentAndAuthenticationLocks() {
    #expect(!AppLocked.isLocked(environment: false, authentication: false))
    #expect(AppLocked.isLocked(environment: true, authentication: false))
    #expect(AppLocked.isLocked(environment: false, authentication: true))
    #expect(AppLocked.isLocked(environment: true, authentication: true))
  }

  @Test("A pending confirmation is hidden and discarded on lock")
  func discardsConfirmation() {
    let policy = LockedPresentationPolicy.dismiss
    var requested = true
    var locked = false
    let request = Binding(get: { requested }, set: { requested = $0 })
    let presentation = policy.binding(for: request, isLocked: { locked })

    #expect(presentation.wrappedValue)
    locked = true
    #expect(!presentation.wrappedValue)
    policy.lockChanged(isLocked: locked, request: request)
    #expect(!requested)
    locked = false
    #expect(!presentation.wrappedValue)
  }

  @Test("A saved error stays pending until the user acknowledges it")
  func retainsError() {
    let policy = LockedPresentationPolicy.awaitAcknowledgment
    var requested = true
    var locked = true
    let request = Binding(get: { requested }, set: { requested = $0 })
    let presentation = policy.binding(for: request, isLocked: { locked })

    policy.lockChanged(isLocked: locked, request: request)
    #expect(!presentation.wrappedValue)
    presentation.wrappedValue = false
    #expect(requested)
    locked = false
    #expect(presentation.wrappedValue)
    presentation.wrappedValue = false
    #expect(requested)
    request.wrappedValue = false
    #expect(!presentation.wrappedValue)
  }

  @Test("A suspended mapping preserves rows, assignments, and the Remember choice")
  func suspendsMappingWithoutCancelling() {
    let policy = LockedPresentationPolicy.suspend
    let edits = CSVColumnMappingEdits()
    edits.assignments = [.marketValue, .assetName]
    edits.remember = true
    var rows = [["125", "Dummy asset"]]
    var requested = true
    var locked = false
    let request = Binding(get: { requested }, set: { requested = $0 })
    let presentation = policy.binding(
      for: request, isLocked: { locked },
      onDismiss: {
        rows = []
        edits.assignments = nil
        edits.remember = nil
      })

    #expect(presentation.wrappedValue)
    locked = true
    policy.lockChanged(isLocked: locked, request: request)
    #expect(!presentation.wrappedValue)
    presentation.wrappedValue = false
    #expect(requested)
    #expect(rows == [["125", "Dummy asset"]])
    #expect(edits.assignments == [.marketValue, .assetName])
    #expect(edits.remember == true)

    locked = false
    #expect(presentation.wrappedValue)
    presentation.wrappedValue = false
    #expect(!requested)
    #expect(rows.isEmpty)
    #expect(edits.assignments == nil)
    #expect(edits.remember == nil)
  }
}
