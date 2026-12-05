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
import SwiftData
import SwiftUI
import Testing

@testable import AssetFlow

@Suite("New Snapshot Sheet Lock Tests")
@MainActor
struct NewSnapshotSheetLockTests {
  @Test(
    "macOS dismisses the New Snapshot sheet and unlocking leaves it closed",
    .enabled(if: NativeLockPresentationChecks.isEnabled))
  func lockDismissesNewSnapshotSheet() throws {
    let container = TestDataManager.createInMemoryContainer()
    let viewModel = SnapshotListViewModel(modelContext: container.mainContext)
    let state = Presentation()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: SnapshotSheetHost(state: state, viewModel: viewModel).modelContainer(container))
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    try #require(window.attachedSheet != nil)

    state.isLocked = true
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    #expect(window.attachedSheet == nil)
    #expect(!state.showsSheet)

    state.isLocked = false
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    #expect(window.attachedSheet == nil)
  }

  @MainActor
  @Observable
  final class Presentation {
    var showsSheet = true
    var isLocked = false
  }

  private struct SnapshotSheetHost: View {
    @Bindable var state: Presentation
    let viewModel: SnapshotListViewModel

    var body: some View {
      Color.clear
        .sheet(isPresented: $state.showsSheet) {
          NewSnapshotSheet(viewModel: viewModel, onBulkEntry: { _ in })
        }
        .environment(\.isAppLocked, state.isLocked)
    }
  }
}
