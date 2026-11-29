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

import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AssetFlow

enum NativeLockPresentationChecks {
  static let isEnabled = ProcessInfo.processInfo.environment["ASSETFLOW_NATIVE_LOCK_TESTS"] == "1"
}

@Suite("Lock Dismissed Confirmation Tests")
@MainActor
struct LockDismissedConfirmationTests {
  @Test(
    "macOS dismisses a confirmation or hides an error until unlock",
    .enabled(if: NativeLockPresentationChecks.isEnabled),
    arguments: [false, true])
  func lockingDismissesPrompt(retainsRequest: Bool) throws {
    let state = State()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: ConfirmationHost(state: state, retainsRequest: retainsRequest))
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    try #require(window.attachedSheet != nil)

    state.isLocked = true
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))

    #expect(window.attachedSheet == nil)

    state.isLocked = false
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    #expect((window.attachedSheet != nil) == retainsRequest)
  }

  @MainActor
  @Observable
  final class State {
    var isLocked = false
    var showConfirmation = true
  }

  private struct ConfirmationHost: View {
    @Bindable var state: State
    let retainsRequest: Bool

    var body: some View {
      Color.clear
        .modifier(
          LockAwarePrompt(
            title: Text("Confirm dummy action"), isPresented: $state.showConfirmation,
            style: retainsRequest ? .alert : .confirmationDialog,
            retainsRequestOnLock: retainsRequest
          ) {
            Button("Continue") { state.showConfirmation = false }
            Button("Cancel", role: .cancel) {}
          } message: {
            Text("Dummy data")
          }
        )
        .environment(\.isAppLocked, state.isLocked)
    }
  }
}
