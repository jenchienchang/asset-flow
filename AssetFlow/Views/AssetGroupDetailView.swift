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

struct AssetGroupTotalLabel: View {
  let value: AssetGroupLatestValue
  let currency: String

  var body: some View {
    switch value {
    case .empty:
      Text("No members")

    case .noHistory:
      Text("No recorded values")

    case .unavailable:
      Text("Unavailable")

    case .value(let amount):
      Text(amount.formatted(currency: currency))
        .monospacedDigit()
    }
  }
}

struct AssetGroupDetailView: View {
  let group: AssetGroupRecord
  let onOpenAsset: (Asset) -> Void
  let onDelete: () -> Void

  @Environment(\.modelContext) private var context
  @AppLocked private var isAppLocked
  @Environment(\.locale) private var locale
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Query(sort: \Snapshot.date) private var snapshots: [Snapshot]
  @Query(sort: \Asset.name) private var assets: [Asset]
  @State private var showRename = false
  @State private var showDelete = false
  @State private var showMembership = false
  @State private var minimumMembershipHeight: CGFloat = 0
  @State private var membershipTabHeights: (add: CGFloat, move: CGFloat) = (0, 0)
  @State private var membershipAction: AssetGroupMembershipActionPicker.Action = .add
  @State private var membershipAnchor = NSView()
  @State private var membershipPopoverLayout: AssetGroupMembershipPopoverLayout?
  @State private var membershipPopoverPlacement: Edge?
  @State private var name = ""
  @State private var renameError: String?
  @State private var timeRange: ChartTimeRange = .all
  @State private var historyModel = AssetGroupHistoryViewModel()

  private var currency: String { SettingsService.shared.mainCurrency }
  private var latest: AssetGroupLatestValue {
    AssetGroupValuation.latest(of: group, in: snapshots.last, displayCurrency: currency)
  }

  var body: some View {
    Form {
      history
    }
    .formStyle(.grouped)
    .onChange(of: snapshots.map(\.persistentModelID), initial: true) { loadHistory() }
    .onChange(of: currency) { loadHistory() }
    .refreshOnStoreChanges {
      historyModel.requestRefresh(group: group, snapshots: snapshots, displayCurrency: currency)
    }
    .onChange(of: isAppLocked) {
      if isAppLocked {
        showRename = false
        showDelete = false
        showMembership = false
        name = ""
        renameError = nil
      }
    }
    .alert(
      "Rename Asset Group",
      isPresented: LockedPresentationPolicy.dismiss.binding(
        for: $showRename, isLocked: { isAppLocked })
    ) {
      TextField("Name", text: $name)
      Button("Cancel", role: .cancel) {}
      Button("Save") { rename() }
    }
    .alert(
      "Cannot Rename Asset Group",
      isPresented: LockedPresentationPolicy.dismiss.binding(
        for: Binding(get: { renameError != nil }, set: { if !$0 { renameError = nil } }),
        isLocked: { isAppLocked })
    ) {
      Button("OK") {}
    } message: {
      Text(renameError ?? "")
    }
    .confirmationDialog(
      "Delete Asset Group?",
      isPresented: LockedPresentationPolicy.dismiss.binding(
        for: $showDelete, isLocked: { isAppLocked }),
      titleVisibility: .visible
    ) {
      Button("Delete Asset Group", role: .destructive) {
        guard !isAppLocked else { return }
        onDelete()
        context.delete(group)
      }
    } message: {
      Text("Your holdings and their snapshot history will be kept.")
    }
  }

  private var header: some View {
    HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 4) {
        Text(group.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Text("Latest Value").foregroundStyle(.secondary)
        AssetGroupTotalLabel(value: latest, currency: currency).font(.title3)
      }
      Spacer()
      Menu("Edit Group") {
        Button("Rename Asset Group") {
          guard !isAppLocked else { return }
          name = group.name
          showRename = true
        }
        Button("Delete Asset Group", role: .destructive) {
          guard !isAppLocked else { return }
          showDelete = true
        }
      }
      .disabled(isAppLocked)
    }
  }

  private var membership: some View {
    let members = group.effectiveMembers.sorted {
      ($0.name, $0.platform) < ($1.name, $1.platform)
    }
    let candidates = Self.membershipCandidates(assets, for: group)
    let valuation = snapshots.last.map {
      AssetGroupValuation.value(of: group, in: $0, displayCurrency: currency)
    }
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Members").font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        membershipPickerButton(candidates)
      }
      if !members.isEmpty {
        Text("Removing a holding recalculates this group’s full history.")
          .foregroundStyle(.secondary)
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
          GridRow {
            Text("Asset")
            Text("Platform")
            Text("Latest Value").gridColumnAlignment(.trailing)
            Text("Contribution").gridColumnAlignment(.trailing)
          }
          .font(.caption.bold())
          .foregroundStyle(.secondary)
          Divider()
          ForEach(members, id: \.id) { asset in
            GridRow {
              Button(asset.name) { if !isAppLocked { onOpenAsset(asset) } }
                .buttonStyle(.link)
                .disabled(isAppLocked)
              Text(platformName(asset))
              memberAmount(valuation?.members[asset.id])
              Text(valuation?.contribution(for: asset.id)?.formattedPercentage() ?? "—")
                .monospacedDigit()
              Button {
                guard !isAppLocked else { return }
                asset.assign(to: nil)
              } label: {
                Label("Remove from Group", systemImage: "minus.circle")
                  .labelStyle(.iconOnly)
              }
              .buttonStyle(.borderless)
              .disabled(isAppLocked)
              .helpWhenUnlocked(LocalizedStringKey("Remove from Group"))
            }
          }
        }
      }
    }
  }

  static func membershipCandidates(_ assets: [Asset], for group: AssetGroupRecord) -> [Asset] {
    let matchingNames = Set([group.name] + group.effectiveMembers.map(\.name))
    return assets.filter { !$0.isDeleted && $0.effectiveAssetGroup?.id != group.id }.sorted {
      lhs, rhs in
      let lhsMatches = matchingNames.contains(lhs.name)
      let rhsMatches = matchingNames.contains(rhs.name)
      if lhsMatches != rhsMatches { return lhsMatches }
      return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }
  }

  private func membershipPickerButton(_ candidates: [Asset]) -> some View {
    Button("Add or Move Holdings") {
      guard !isAppLocked else { return }
      membershipAction = candidates.contains { $0.effectiveAssetGroup == nil } ? .add : .move
      minimumMembershipHeight = measuredMinimumMembershipHeight()
      guard let layout = fittedMembershipPopover() else { return }
      membershipTabHeights = (
        measuredMembershipHeight(candidates, action: .add),
        measuredMembershipHeight(candidates, action: .move)
      )
      membershipPopoverLayout = layout
      membershipPopoverPlacement = nil
      showMembership = true
    }
    .background {
      MembershipPopoverAnchor(view: membershipAnchor)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: { _ in
      refreshMembershipPopoverLayout()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) {
      notification in
      guard let window = notification.object as? NSWindow, window === membershipAnchor.window
      else { return }
      refreshMembershipPopoverLayout()
    }
    .popover(
      isPresented: LockedPresentationPolicy.dismiss.binding(
        for: $showMembership, isLocked: { isAppLocked }),
      arrowEdge: membershipPopoverLayout?.arrowEdge ?? .top
    ) {
      if let layout = membershipPopoverLayout {
        let adding = membershipAction == .add
        let height = layout.height(
          fitting: adding ? membershipTabHeights.add : membershipTabHeights.move,
          otherTabHeight: adding ? membershipTabHeights.move : membershipTabHeights.add,
          placement: membershipPopoverPlacement)
        membershipPicker(candidates, selection: $membershipAction)
          .frame(height: height)
          .background {
            MembershipPopoverPlacementReader(anchor: membershipAnchor) { placement in
              guard showMembership, membershipPopoverPlacement != placement else { return }
              membershipPopoverPlacement = placement
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
          }
      }
    }
    .disabled(isAppLocked || candidates.isEmpty)
  }

  enum MembershipMeasurement {
    case minimum
    case content
  }

  func membershipPicker(
    _ candidates: [Asset], selection: Binding<AssetGroupMembershipActionPicker.Action>,
    measurement: MembershipMeasurement? = nil
  ) -> some View {
    let action = selection.wrappedValue
    let moving = action == .move
    let holdings = candidates.filter {
      moving ? $0.effectiveAssetGroup != nil : $0.effectiveAssetGroup == nil
    }
    let emptyMessage: LocalizedStringKey =
      moving ? "No holdings in other groups" : "No ungrouped holdings"
    let historyMessage: LocalizedStringKey =
      moving
      ? "Moving a holding recalculates both groups’ full histories."
      : "Adding a holding recalculates this group’s full history."

    return VStack(alignment: .leading, spacing: 0) {
      AssetGroupMembershipActionPicker(selection: selection)
        .padding()

      Divider()
      switch measurement {
      case .minimum:
        Color.clear.frame(height: 64)

      case .content:
        membershipPickerRows(holdings[...], emptyMessage: emptyMessage)

      case nil:
        ScrollView {
          membershipPickerRows(holdings[...], emptyMessage: emptyMessage)
        }
        .scrollIndicators(.visible)
        .id(action)
      }

      Divider()
      Text(historyMessage)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding()
    }
    .frame(width: 360)
  }

  private func membershipPickerRows(
    _ holdings: ArraySlice<Asset>, emptyMessage: LocalizedStringKey
  ) -> some View {
    LazyVStack(alignment: .leading, spacing: 12) {
      if holdings.isEmpty {
        Text(emptyMessage)
          .foregroundStyle(.secondary)
      }
      ForEach(holdings, id: \.id) { asset in
        membershipOption(asset)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
  }

  private func measuredMinimumMembershipHeight() -> CGFloat {
    // Measure both notices with a usable list viewport independent of holding names.
    [AssetGroupMembershipActionPicker.Action.add, .move].map { action in
      measuredMembershipHeight([], action: action, measurement: .minimum)
    }.reduce(0, max)
  }

  private func measuredMembershipHeight(
    _ candidates: [Asset], action: AssetGroupMembershipActionPicker.Action,
    measurement: MembershipMeasurement = .content
  ) -> CGFloat {
    let host = NSHostingView(
      rootView: membershipPicker(
        candidates, selection: .constant(action), measurement: measurement
      )
      .fixedSize(horizontal: false, vertical: true)
      .environment(\.locale, locale)
      .environment(\.dynamicTypeSize, dynamicTypeSize))
    return host.fittingSize.height.rounded(.up)
  }

  private func fittedMembershipPopover() -> AssetGroupMembershipPopoverLayout? {
    guard let window = membershipAnchor.window, !membershipAnchor.bounds.isEmpty
    else { return nil }
    let trigger = window.convertToScreen(membershipAnchor.convert(membershipAnchor.bounds, to: nil))
    return .fitting(
      trigger: trigger, window: window.frame,
      visibleScreen: window.screen?.visibleFrame ?? window.frame,
      minimumHeight: minimumMembershipHeight)
  }

  private func refreshMembershipPopoverLayout() {
    guard showMembership else { return }
    guard let layout = fittedMembershipPopover() else {
      showMembership = false
      return
    }
    if layout != membershipPopoverLayout {
      membershipPopoverLayout = layout
    }
  }

  private func membershipOption(_ asset: Asset) -> some View {
    let platform = platformName(asset)
    return Button {
      guard !isAppLocked else { return }
      asset.assign(to: group)
      showMembership = false
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(asset.name)
        if let source = asset.effectiveAssetGroup {
          AssetGroupMembershipSourceDetails(platform: platform, groupName: source.name)
        } else {
          Text(platform)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .helpWhenUnlocked(platform)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder
  private func memberAmount(_ memberValue: AssetGroupMemberValue?) -> some View {
    switch memberValue {
    case .recorded(let amount):
      Text(amount.formatted(currency: currency)).monospacedDigit()

    case .omitted:
      VStack(alignment: .trailing) {
        Text(Decimal.zero.formatted(currency: currency)).monospacedDigit()
        Text("Not recorded").font(.caption).foregroundStyle(.secondary)
      }

    case .unavailable:
      Text("Unavailable").foregroundStyle(.secondary)

    case nil:
      Text("Not recorded").foregroundStyle(.secondary)
    }
  }

  private func loadHistory() {
    historyModel.load(group: group, snapshots: snapshots, displayCurrency: currency)
  }

  private var history: some View {
    let entries = historyModel.entries
    return Section {
      if entries.isEmpty {
        Text("No recorded values").foregroundStyle(.secondary)
      } else {
        HStack {
          ChartTimeRangeSelector(selection: $timeRange)
            .disabled(isAppLocked)
          Spacer()
        }

        AssetGroupHistoryChart(
          entries: historyModel.chartEntries(in: timeRange), currency: currency)

        Table(Array(entries.reversed())) {
          TableColumn("Date") { entry in
            Text(entry.date.settingsFormatted())
          }
          TableColumn("Market Value") { entry in
            AssetValueHistoryAmount(value: entry.total, currency: currency)
          }
          .alignment(.trailing)
        }
        .assetValueHistoryTableStyle()
      }
    } header: {
      VStack(alignment: .leading, spacing: 24) {
        Group {
          header
          membership
        }
        .font(.body)
        .foregroundStyle(.primary)

        Text("Value History")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func platformName(_ asset: Asset) -> String {
    asset.platformRecord?.name ?? String(localized: "(No Platform)", table: "Asset")
  }

  private func rename() {
    guard !isAppLocked else { return }
    do {
      try AssetGroupService.rename(group, to: name, in: context)
    } catch {
      renameError = error.localizedDescription
    }
  }
}

private struct MembershipPopoverAnchor: NSViewRepresentable {
  let view: NSView

  func makeNSView(context: Context) -> NSView { view }

  func updateNSView(_ view: NSView, context: Context) {}
}

private struct MembershipPopoverPlacementReader: NSViewRepresentable {
  let anchor: NSView
  let onPlacement: (Edge?) -> Void

  func makeNSView(context: Context) -> ReaderView { ReaderView() }

  func updateNSView(_ view: ReaderView, context: Context) {
    view.anchor = anchor
    view.onPlacement = onPlacement
    view.reportAfterLayout()
  }

  final class ReaderView: NSView {
    weak var anchor: NSView?
    var onPlacement: ((Edge?) -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reportAfterLayout()
    }

    override func layout() {
      super.layout()
      reportAfterLayout()
    }

    func reportAfterLayout() {
      DispatchQueue.main.async { [weak self] in
        guard let self, let anchor, let anchorWindow = anchor.window, let window,
          window !== anchorWindow, !bounds.isEmpty, !anchor.bounds.isEmpty
        else { return }
        let popover = window.convertToScreen(convert(bounds, to: nil))
        let trigger = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        onPlacement?(
          AssetGroupMembershipPopoverLayout.actualArrowEdge(
            popover: popover, trigger: trigger))
      }
    }
  }
}
