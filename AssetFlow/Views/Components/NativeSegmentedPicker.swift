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

struct NativeSegmentedPicker<Selection: Equatable>: NSViewRepresentable {
  enum Presentation {
    case tabs
    case compact
  }

  let label: LocalizedStringResource
  let options: [(value: Selection, title: LocalizedStringResource)]
  @Binding var selection: Selection
  let presentation: Presentation

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> NSSegmentedControl {
    let control = NSSegmentedControl(
      labels: options.map { localized($0.title, locale: context.environment.locale) },
      trackingMode: .selectOne,
      target: context.coordinator,
      action: #selector(Coordinator.selectionChanged(_:)))
    if #available(macOS 27.0, *) {
      control.role = presentation == .tabs ? .tabs : .valueSelection
    }
    if #available(macOS 26.0, *) {
      control.borderShape = .capsule
    }
    control.segmentDistribution = presentation == .tabs ? .fillEqually : .fit
    return control
  }

  func updateNSView(_ control: NSSegmentedControl, context: Context) {
    let locale = context.environment.locale
    control.setAccessibilityLabel(localized(label, locale: locale))
    if control.segmentCount != options.count {
      control.segmentCount = options.count
    }
    for (index, option) in options.enumerated() {
      let title = localized(option.title, locale: locale)
      if control.label(forSegment: index) != title {
        control.setLabel(title, forSegment: index)
      }
    }
    control.selectedSegment = options.firstIndex { $0.value == selection } ?? -1
    control.isEnabled = context.environment.isEnabled

    let selection = $selection
    let options = options
    context.coordinator.select = { index in
      guard options.indices.contains(index) else { return }
      selection.wrappedValue = options[index].value
    }
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView control: NSSegmentedControl, context: Context
  ) -> CGSize? {
    let size = control.intrinsicContentSize
    if presentation == .compact { return size }
    guard let width = proposal.width, width.isFinite else { return nil }
    return CGSize(width: width, height: size.height)
  }

  private func localized(_ resource: LocalizedStringResource, locale: Locale) -> String {
    var resource = resource
    resource.locale = locale
    return String(localized: resource)
  }

  final class Coordinator: NSObject {
    var select: ((Int) -> Void)?

    @objc func selectionChanged(_ sender: NSSegmentedControl) {
      guard sender.isEnabled else { return }
      select?(sender.selectedSegment)
    }
  }
}
