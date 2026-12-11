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

import Foundation
import Testing

@testable import AssetFlow

@Suite("Settings Backup File Selection Tests")
@MainActor
struct SettingsBackupFileSelectionTests {
  private let backupURL = URL(filePath: "/tmp/AssetFlow-test-backup.zip")

  @Test("A backup file picker does not open while locked")
  func skipsPickerWhenLocked() {
    let presentation = SettingsBackupPanelPresentation()
    let panel = Panel()
    var selection: URL?
    presentation.begin(
      isLocked: { true }, present: panel.present, dismiss: panel.dismiss,
      onSelection: { selection = $0 })

    #expect(panel.complete == nil)
    #expect(selection == nil)
  }

  @Test("Locking during selection discards the accepted backup URL")
  func discardsSelectionWhenLockActivates() {
    let authentication = AuthenticationService.createForTesting()
    authentication.isAppLockEnabled = true
    let presentation = SettingsBackupPanelPresentation()
    let panel = Panel()
    var selection: URL?
    presentation.begin(
      isLocked: { authentication.isLocked }, present: panel.present, dismiss: panel.dismiss,
      onSelection: { selection = $0 })

    authentication.lockOnLaunchIfNeeded()
    panel.complete?(backupURL)
    #expect(authentication.isLocked)
    #expect(selection == nil)
  }

  @Test("An unlocked file picker returns the accepted URL or cancellation")
  func acceptsSelectionWhileUnlocked() {
    let presentation = SettingsBackupPanelPresentation()
    let cancelledPanel = Panel()
    let acceptedPanel = Panel()
    var selections: [URL] = []
    presentation.begin(
      isLocked: { false }, present: cancelledPanel.present, dismiss: cancelledPanel.dismiss,
      onSelection: { selections.append($0) })
    cancelledPanel.complete?(nil)
    #expect(selections.isEmpty)

    presentation.begin(
      isLocked: { false }, present: acceptedPanel.present, dismiss: acceptedPanel.dismiss,
      onSelection: { selections.append($0) })
    acceptedPanel.complete?(backupURL)
    #expect(selections == [backupURL])
  }

  @Test("Lock cancellation dismisses the panel and invalidates a later selection")
  func cancelsOnLock() {
    let presentation = SettingsBackupPanelPresentation()
    let panel = Panel()
    var locked = false
    var selection: URL?
    presentation.begin(
      isLocked: { locked }, present: panel.present, dismiss: panel.dismiss,
      onSelection: { selection = $0 })

    locked = true
    presentation.cancel()
    #expect(panel.dismissCount == 1)

    locked = false
    panel.complete?(backupURL)
    #expect(selection == nil)
  }

  @Test("A cancelled panel callback cannot affect a new request")
  func ignoresCallbackFromReplacedPanel() {
    let presentation = SettingsBackupPanelPresentation()
    let oldPanel = Panel()
    let newPanel = Panel()
    var selections: [URL] = []
    presentation.begin(
      isLocked: { false }, present: oldPanel.present, dismiss: oldPanel.dismiss,
      onSelection: { selections.append($0) })
    presentation.cancel()
    presentation.begin(
      isLocked: { false }, present: newPanel.present, dismiss: newPanel.dismiss,
      onSelection: { selections.append($0) })

    oldPanel.complete?(backupURL)
    #expect(selections.isEmpty)
    newPanel.complete?(backupURL)
    #expect(selections == [backupURL])
    #expect(newPanel.dismissCount == 0)
  }

  private final class Panel {
    var complete: ((URL?) -> Void)?
    var dismissCount = 0

    func present(_ complete: @escaping (URL?) -> Void) {
      self.complete = complete
    }

    func dismiss() {
      dismissCount += 1
    }
  }
}
