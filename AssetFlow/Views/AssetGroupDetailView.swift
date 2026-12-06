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
  @Environment(\.isAppLocked) private var isAppLocked
  @Query(sort: \Snapshot.date) private var snapshots: [Snapshot]
  @Query(sort: \Asset.name) private var assets: [Asset]
  @State private var showRename = false
  @State private var showDelete = false
  @State private var showMembership = false
  @State private var name = ""
  @State private var renameError: String?
  @State private var timeRange: ChartTimeRange = .all

  private var currency: String { SettingsService.shared.mainCurrency }
  private var latest: AssetGroupLatestValue {
    AssetGroupValuation.latest(of: group, in: snapshots.last, displayCurrency: currency)
  }

  var body: some View {
    Form {
      history
    }
    .formStyle(.grouped)
    .onChange(of: isAppLocked) {
      if isAppLocked {
        showRename = false
        showDelete = false
        showMembership = false
        name = ""
        renameError = nil
      }
    }
    .alert("Rename Asset Group", isPresented: $showRename) {
      TextField("Name", text: $name)
      Button("Cancel", role: .cancel) {}
      Button("Save") { rename() }
    }
    .alert(
      "Cannot Rename Asset Group",
      isPresented: Binding(get: { renameError != nil }, set: { if !$0 { renameError = nil } })
    ) {
      Button("OK") {}
    } message: {
      Text(renameError ?? "")
    }
    .confirmationDialog("Delete Asset Group?", isPresented: $showDelete, titleVisibility: .visible)
    {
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
          name = group.name
          showRename = true
        }
        Button("Delete Asset Group", role: .destructive) { showDelete = true }
      }
      .disabled(isAppLocked)
    }
  }

  private var membership: some View {
    let members = (group.members ?? []).sorted {
      ($0.name, $0.platform) < ($1.name, $1.platform)
    }
    let candidates = assets.filter { $0.assetGroup?.id != group.id }
    let valuation = snapshots.last.map {
      AssetGroupValuation.value(of: group, in: $0, displayCurrency: currency)
    }
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Members").font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        Button("Add or Move Holdings") { showMembership = true }
          .popover(
            isPresented: Binding(
              get: { showMembership && !isAppLocked },
              set: { showMembership = $0 }
            )
          ) {
            membershipPicker(candidates)
          }
          .disabled(isAppLocked || candidates.isEmpty)
      }
      Text(
        "Adding, removing, or moving holdings recalculates the full history of each affected group."
      )
      .foregroundStyle(.secondary)
      if !members.isEmpty {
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

  private func membershipPicker(_ candidates: [Asset]) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        ForEach(candidates, id: \.id) { asset in
          Button {
            guard !isAppLocked else { return }
            asset.assign(to: group)
            showMembership = false
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(asset.name)
              if let source = asset.assetGroup {
                Text(verbatim: "\(platformName(asset)) · \(source.name)")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              } else {
                Text(platformName(asset)).font(.caption).foregroundStyle(.secondary)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding()
    }
    .frame(width: 360, height: 280)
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

  private var history: some View {
    let entries = AssetGroupValuation.history(of: group, in: snapshots, displayCurrency: currency)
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
          entries: ChartDataService.filter(entries, range: timeRange), currency: currency)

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
