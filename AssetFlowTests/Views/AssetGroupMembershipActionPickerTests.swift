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

@Suite("Asset Group Membership Action Picker Tests")
@MainActor
struct AssetGroupMembershipActionPickerTests {
  @Test("A wrapped move row can scroll without raising the picker’s minimum height")
  func tallMoveRowDoesNotBlockOpening() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let group = AssetGroupRecord(name: "Target")
    let source = AssetGroupRecord(name: "Source")
    let platform = Platform(name: "Broker")
    let asset = Asset(name: "QQQ", platform: platform)
    context.insert(group)
    context.insert(source)
    context.insert(platform)
    context.insert(asset)
    asset.assign(to: source)
    try context.save()

    let detail = AssetGroupDetailView(group: group, onOpenAsset: { _ in }, onDelete: {})
    let compactMinimum = NSHostingView(
      rootView: detail.membershipPicker([asset], selection: .constant(.move), measurement: .minimum)
    ).fittingSize.height

    source.name = String(repeating: "Long source group name ", count: 40)
    let wrappedMinimum = NSHostingView(
      rootView: detail.membershipPicker([asset], selection: .constant(.move), measurement: .minimum)
    ).fittingSize.height
    let wrappedContent = NSHostingView(
      rootView: detail.membershipPicker([asset], selection: .constant(.move), measurement: .content)
    ).fittingSize.height

    let screen = CGRect(x: 0, y: 0, width: 1200, height: (compactMinimum + 32) * 2 + 24)
    let window = CGRect(x: 0, y: 0, width: 900, height: 600)
    let trigger = CGRect(x: 300, y: screen.midY - 12, width: 130, height: 24)
    let layout = AssetGroupMembershipPopoverLayout.fitting(
      trigger: trigger, window: window, visibleScreen: screen, minimumHeight: wrappedMinimum)

    #expect(wrappedMinimum == compactMinimum)
    #expect(wrappedContent > compactMinimum + 16)
    #expect(layout != nil)
    withExtendedLifetime(container) {}
  }

  @Test(
    "Each tab prioritizes exact group and member name matches equally", arguments: [false, true])
  func prioritizesMatchingNames(moving: Bool) throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let group = AssetGroupRecord(name: "Nasdaq 100 Index")
    let otherGroup = AssetGroupRecord(name: "Other")
    let memberPlatform = Platform(name: "Member Platform")
    let candidatePlatform = Platform(name: "Candidate Platform")
    context.insert(group)
    context.insert(otherGroup)
    context.insert(memberPlatform)
    context.insert(candidatePlatform)

    let memberNames = ["QQQ", "IWM"]
    let members = memberNames.map { name in
      let asset = Asset(name: name, platform: memberPlatform)
      context.insert(asset)
      asset.assign(to: group)
      return asset
    }
    let candidateNames = ["Zebra", "QQQ", "Nasdaq 100", "Apple", "Nasdaq 100 Index", "IWM"]
    let candidates = candidateNames.map { name in
      let asset = Asset(name: name, platform: candidatePlatform)
      context.insert(asset)
      asset.assign(to: moving ? otherGroup : nil)
      return asset
    }
    try context.save()

    let result = AssetGroupDetailView.membershipCandidates(members + candidates, for: group)
    #expect(
      result.map(\.name) == ["IWM", "Nasdaq 100 Index", "QQQ", "Apple", "Nasdaq 100", "Zebra"])
    #expect(result.allSatisfy { ($0.assetGroup != nil) == moving })
    withExtendedLifetime(container) {}
  }

  @Test(
    "The native segments fill the available width equally", arguments: [CGFloat(240), CGFloat(360)])
  func fillsAvailableWidth(width: CGFloat) throws {
    let host = NSHostingView(
      rootView: AssetGroupMembershipActionPicker(selection: .constant(.add))
        .padding(14)
        .frame(width: width))
    host.frame = NSRect(x: 0, y: 0, width: width, height: 80)
    _ = host.fittingSize
    host.layoutSubtreeIfNeeded()

    let control = try #require(findSegmentedControl(in: host))
    #expect(control.segmentDistribution == .fillEqually)
    #expect(abs(control.bounds.width - (width - 28)) <= 1)
    if #available(macOS 26.0, *) {
      #expect(control.borderShape == .capsule)
    }
    if #available(macOS 27.0, *) {
      #expect(control.role == .tabs)
    }
  }

  @Test("Selecting a native segment updates the SwiftUI binding")
  func nativeSelectionUpdatesBinding() throws {
    var selection = AssetGroupMembershipActionPicker.Action.move
    let host = NSHostingView(
      rootView: AssetGroupMembershipActionPicker(
        selection: Binding(get: { selection }, set: { selection = $0 })))
    host.frame = NSRect(x: 0, y: 0, width: 320, height: 30)
    _ = host.fittingSize
    host.layoutSubtreeIfNeeded()

    let control = try #require(findSegmentedControl(in: host))
    #expect(control.selectedSegment == AssetGroupMembershipActionPicker.Action.move.rawValue)
    control.selectedSegment = AssetGroupMembershipActionPicker.Action.add.rawValue
    control.sendAction(control.action, to: control.target)
    #expect(selection == .add)
  }

  @Test("When both sides fit the target height, the picker opens below")
  func prefersBelowWhenBothSidesFit() {
    let window = CGRect(x: 100, y: 200, width: 900, height: 800)
    let visibleScreen = CGRect(x: 0, y: 0, width: 1200, height: 1600)
    let trigger = CGRect(x: 780, y: 850, width: 130, height: 24)
    let layout = AssetGroupMembershipPopoverLayout.fitting(
      trigger: trigger, window: window, visibleScreen: visibleScreen, minimumHeight: 180)

    #expect(layout?.arrowEdge == .top)
    #expect(layout?.height == 640)
  }

  @Test("Space below the window is available when the display can fit the picker")
  func opensBelowPastWindowBottom() {
    let window = CGRect(x: 100, y: 400, width: 900, height: 600)
    let visibleScreen = CGRect(x: 0, y: 0, width: 1200, height: 1100)
    let trigger = CGRect(x: 780, y: 570, width: 130, height: 24)
    let layout = AssetGroupMembershipPopoverLayout.fitting(
      trigger: trigger, window: window, visibleScreen: visibleScreen, minimumHeight: 180)

    #expect(layout?.arrowEdge == .top)
    #expect(layout?.height == 480)
  }

  @Test("The picker opens above when only that side fits the target height")
  func opensAboveWhenTargetDoesNotFitBelow() {
    let window = CGRect(x: 100, y: 0, width: 900, height: 600)
    let visibleScreen = CGRect(x: 0, y: 0, width: 1200, height: 1100)
    let trigger = CGRect(x: 780, y: 450, width: 130, height: 24)
    let layout = AssetGroupMembershipPopoverLayout.fitting(
      trigger: trigger, window: window, visibleScreen: visibleScreen, minimumHeight: 180)

    #expect(layout?.arrowEdge == .bottom)
    #expect(layout?.height == 480)
  }

  @Test("A display boundary further limits the space available within the window")
  func respectsVisibleScreen() {
    let window = CGRect(x: 100, y: 200, width: 900, height: 600)
    let visibleScreen = CGRect(x: 0, y: 400, width: 1200, height: 500)
    let trigger = CGRect(x: 780, y: 710, width: 130, height: 24)
    let layout = AssetGroupMembershipPopoverLayout.fitting(
      trigger: trigger, window: window, visibleScreen: visibleScreen, minimumHeight: 180)

    #expect(layout?.arrowEdge == .top)
    #expect(layout?.height == 294)
  }

  @Test(
    "A partly offscreen window uses its full height to calculate the target",
    arguments: [CGFloat(900), CGFloat(380)])
  func opensAbovePartiallyVisibleWindow(screenHeight: CGFloat) {
    let window = CGRect(x: 100, y: -200, width: 900, height: 600)
    let visibleScreen = CGRect(x: 0, y: 0, width: 1200, height: screenHeight)
    let trigger = CGRect(x: 780, y: 75, width: 130, height: 24)
    let layout = AssetGroupMembershipPopoverLayout.fitting(
      trigger: trigger, window: window, visibleScreen: visibleScreen, minimumHeight: 180)

    #expect(layout?.arrowEdge == .bottom)
    #expect(layout?.height == (screenHeight == 900 ? 480 : 265))
  }

  @Test("A popover stays closed when neither side of the visible screen fits its content")
  func noPopoverWhenNoSideFits() {
    let window = CGRect(x: 100, y: -400, width: 900, height: 600)
    let visibleScreen = CGRect(x: 0, y: 0, width: 1200, height: 200)
    let trigger = CGRect(x: 780, y: 92, width: 130, height: 16)

    #expect(
      AssetGroupMembershipPopoverLayout.fitting(
        trigger: trigger, window: window, visibleScreen: visibleScreen,
        minimumHeight: 180) == nil)
  }

  @Test("The picker can use the other side if the preferred side is shorter than its content")
  func usesSideThatFitsTheContent() {
    let window = CGRect(x: 100, y: 200, width: 900, height: 900)
    let trigger = CGRect(x: 780, y: 606, width: 130, height: 24)
    let layout = AssetGroupMembershipPopoverLayout.fitting(
      trigger: trigger, window: window, visibleScreen: window, minimumHeight: 340)

    #expect(layout?.arrowEdge == .bottom)
    #expect(layout?.height == 454)
  }

  @Test("A long platform name leaves a separate visible line for the source group")
  func sourceGroupHasRoomAtPickerWidth() {
    let compact = sourceDetailsHeight(platform: "Broker A")
    let wrapped = sourceDetailsHeight(
      platform: "A very long broker name that fills the picker before the group can be shown")

    #expect(compact > 0)
    #expect(wrapped > compact)
  }

  @Test("Stacked move rows leave room for the distinguishing ends of long platform names")
  func stackedPlatformNameWraps() {
    let prefix = "International Brokerage and Investment Services for Individual Investors"
    let shorter = sourceDetailsHeight(platform: "\(prefix) Taiwan")
    let longer = sourceDetailsHeight(
      platform: "\(prefix) Taiwan Office for International Retirement and Custody Accounts")

    #expect(longer > shorter)
  }

  @Test(
    "Both tabs use the taller height unless both can use the downward placement",
    arguments: [
      (Edge.top, CGFloat(340), CGFloat(220), CGFloat(340)),
      (.top, 490, 220, 480),
      (.top, 600, 480, 480),
      (.bottom, 340, 340, 340),
      (.leading, 340, 340, 340),
      (.trailing, 340, 340, 340),
    ])
  func tabHeight(placement: Edge, taller: CGFloat, shortHeight: CGFloat, tallHeight: CGFloat)
    throws
  {
    let visibleScreen = CGRect(x: 0, y: 0, width: 1200, height: 1100)
    let window = CGRect(x: 100, y: 200, width: 900, height: 600)
    let trigger = CGRect(x: 780, y: 520, width: 130, height: 24)
    let layout = try #require(
      AssetGroupMembershipPopoverLayout.fitting(
        trigger: trigger, window: window, visibleScreen: visibleScreen, minimumHeight: 180))

    #expect(
      layout.height(fitting: 220, otherTabHeight: taller, placement: placement) == shortHeight)
    #expect(layout.height(fitting: taller, otherTabHeight: 220, placement: placement) == tallHeight)
  }

  @Test("Downward placement uses one height if the taller tab reaches the screen edge")
  func downwardSharedHeightWhenTallerTabDoesNotFit() throws {
    let visibleScreen = CGRect(x: 0, y: 0, width: 1200, height: 1100)
    let window = CGRect(x: 100, y: 0, width: 900, height: 600)
    let trigger = CGRect(x: 780, y: 300, width: 130, height: 24)
    let layout = try #require(
      AssetGroupMembershipPopoverLayout.fitting(
        trigger: trigger, window: window, visibleScreen: visibleScreen, minimumHeight: 180))

    #expect(layout.height(fitting: 220, otherTabHeight: 340, placement: .top) == 284)
    #expect(layout.height(fitting: 340, otherTabHeight: 220, placement: .top) == 284)
  }

  @Test("A native downward fallback uses one height when the preferred direction is upward")
  func downwardFallbackUsesSharedHeight() throws {
    let visibleScreen = CGRect(x: 0, y: 0, width: 1200, height: 1100)
    let window = CGRect(x: 100, y: 0, width: 900, height: 600)
    let trigger = CGRect(x: 780, y: 450, width: 130, height: 24)
    let layout = try #require(
      AssetGroupMembershipPopoverLayout.fitting(
        trigger: trigger, window: window, visibleScreen: visibleScreen, minimumHeight: 180))

    #expect(layout.arrowEdge == .bottom)
    #expect(layout.height(fitting: 220, otherTabHeight: 340, placement: .top) == 340)
  }

  @Test("Actual popover placement distinguishes downward openings from lateral openings")
  func actualPlacement() {
    let trigger = CGRect(x: 400, y: 400, width: 130, height: 24)
    let below = CGRect(x: 280, y: 150, width: 360, height: 240)
    let above = CGRect(x: 280, y: 434, width: 360, height: 240)
    let left = CGRect(x: 30, y: 260, width: 360, height: 240)
    let right = CGRect(x: 540, y: 260, width: 360, height: 240)

    #expect(
      AssetGroupMembershipPopoverLayout.actualArrowEdge(popover: below, trigger: trigger) == .top)
    #expect(
      AssetGroupMembershipPopoverLayout.actualArrowEdge(popover: above, trigger: trigger) == .bottom
    )
    #expect(
      AssetGroupMembershipPopoverLayout.actualArrowEdge(popover: left, trigger: trigger)
        == .trailing)
    #expect(
      AssetGroupMembershipPopoverLayout.actualArrowEdge(popover: right, trigger: trigger)
        == .leading)
  }

  private func sourceDetailsHeight(platform: String) -> CGFloat {
    let host = NSHostingView(
      rootView: AssetGroupMembershipSourceDetails(platform: platform, groupName: "S&P 500")
        .frame(width: 328))
    return host.fittingSize.height
  }

  private func findSegmentedControl(in view: NSView) -> NSSegmentedControl? {
    if let control = view as? NSSegmentedControl { return control }
    return view.subviews.lazy.compactMap { findSegmentedControl(in: $0) }.first
  }
}
