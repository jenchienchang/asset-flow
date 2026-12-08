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
import SwiftUI

struct AssetGroupMembershipActionPicker: NSViewRepresentable {
  enum Action: Int {
    case add
    case move
  }

  @Binding var selection: Action

  func makeCoordinator() -> Coordinator {
    Coordinator(selection: $selection)
  }

  func makeNSView(context: Context) -> NSSegmentedControl {
    let control = NSSegmentedControl(
      labels: [
        String(localized: "Add Holdings", locale: context.environment.locale),
        String(localized: "Move Holdings", locale: context.environment.locale),
      ],
      trackingMode: .selectOne,
      target: context.coordinator,
      action: #selector(Coordinator.selectionChanged(_:)))
    if #available(macOS 27.0, *) {
      control.role = .tabs
    }
    if #available(macOS 26.0, *) {
      control.borderShape = .capsule
    }
    control.segmentDistribution = .fillEqually
    control.setAccessibilityLabel(
      String(localized: "Holding action", locale: context.environment.locale))
    return control
  }

  func updateNSView(_ control: NSSegmentedControl, context: Context) {
    context.coordinator.selection = $selection
    control.selectedSegment = selection.rawValue
    control.isEnabled = context.environment.isEnabled
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView control: NSSegmentedControl, context: Context
  ) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return CGSize(width: width, height: control.intrinsicContentSize.height)
  }

  final class Coordinator: NSObject {
    var selection: Binding<Action>

    init(selection: Binding<Action>) {
      self.selection = selection
    }

    @objc func selectionChanged(_ sender: NSSegmentedControl) {
      guard sender.isEnabled, let action = Action(rawValue: sender.selectedSegment) else { return }
      selection.wrappedValue = action
    }
  }
}
