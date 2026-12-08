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

struct AssetGroupMembershipPopoverLayout: Equatable {
  let arrowEdge: Edge
  private let targetHeight: CGFloat
  private let spaceBelow: CGFloat
  private let spaceAbove: CGFloat
  private let screenHeight: CGFloat

  var height: CGFloat {
    min(targetHeight, arrowEdge == .top ? spaceBelow : spaceAbove)
  }

  func height(fitting contentHeight: CGFloat, otherTabHeight: CGFloat, placement: Edge?) -> CGFloat
  {
    let tallerTabHeight = max(contentHeight, otherTabHeight)
    let sharedHeight = min(targetHeight, tallerTabHeight)
    switch placement {
    case .top where arrowEdge == .top && tallerTabHeight <= spaceBelow:
      return min(targetHeight, contentHeight)

    case .top:
      return min(sharedHeight, spaceBelow)

    case .bottom:
      return min(sharedHeight, spaceAbove)

    case .leading, .trailing:
      return min(sharedHeight, screenHeight)

    case nil:
      return min(sharedHeight, height)
    }
  }

  static func actualArrowEdge(popover: CGRect, trigger: CGRect) -> Edge? {
    if popover.maxX <= trigger.minX { return .trailing }
    if popover.minX >= trigger.maxX { return .leading }
    if popover.maxY <= trigger.minY { return .top }
    if popover.minY >= trigger.maxY { return .bottom }
    return nil
  }

  static func fitting(
    trigger: CGRect, window: CGRect, visibleScreen: CGRect, minimumHeight: CGFloat
  ) -> Self? {
    let targetHeight = window.height * 0.8
    let arrowClearance: CGFloat = 16
    let below = max(0, trigger.minY - visibleScreen.minY - arrowClearance)
    let above = max(0, visibleScreen.maxY - trigger.maxY - arrowClearance)
    let opensAbove = below < targetHeight && above > below
    let layout = Self(
      arrowEdge: opensAbove ? .bottom : .top, targetHeight: targetHeight, spaceBelow: below,
      spaceAbove: above, screenHeight: visibleScreen.height)
    return layout.height >= minimumHeight ? layout : nil
  }
}
