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
import SwiftData

enum AssetGroupMemberValue: Equatable {
  case omitted
  case recorded(Decimal)
  case unavailable

  var amount: Decimal? {
    switch self {
    case .omitted: 0
    case .recorded(let amount): amount
    case .unavailable: nil
    }
  }
}

struct AssetGroupSnapshotValue {
  let total: Decimal?
  let members: [UUID: AssetGroupMemberValue]

  func contribution(for memberID: UUID) -> Decimal? {
    guard let total, total != 0, let amount = members[memberID]?.amount else { return nil }
    let percentage = amount / total * 100
    return percentage.isFinite ? percentage : nil
  }
}

enum AssetGroupLatestValue: Equatable {
  case empty
  case noHistory
  case unavailable
  case value(Decimal)
}

struct AssetGroupHistoryEntry: Identifiable, ChartFilterable {
  var chartDate: Date { date }
  var id: Date { date }
  let date: Date
  let total: Decimal?
}

enum AssetGroupValuation {
  static func latest(
    of group: AssetGroupRecord, in snapshot: Snapshot?, displayCurrency: String,
    using fetcher: any ModelFetching
  ) throws -> AssetGroupLatestValue {
    try latest(of: group, in: snapshot, displayCurrency: displayCurrency) { members, date in
      let memberIDs = members.map(\.id)
      let belongsToMember = #Predicate<SnapshotAssetValue> { record in
        record.asset.flatMap { memberIDs.contains($0.id) } ?? false
      }
      let recordedByDate = #Predicate<SnapshotAssetValue> {
        $0.snapshot.flatMap { $0.date <= date } ?? false
      }
      var descriptor = FetchDescriptor<SnapshotAssetValue>(
        predicate: #Predicate { record in
          belongsToMember.evaluate(record) && recordedByDate.evaluate(record)
        })
      let pendingDeletions = group.modelContext?.deletedModelsArray ?? []
      // SwiftData can apply the limit before removing pending deletions from the results.
      if !pendingDeletions.contains(where: { $0 is Snapshot }) {
        descriptor.fetchLimit = 1 + pendingDeletions.count(where: { $0 is SnapshotAssetValue })
      }
      let matches = try fetchModels(
        descriptor, from: fetcher, operation: "check asset group history")
      return matches.contains(where: isEffective)
    }
  }

  static func latest(
    of group: AssetGroupRecord, in snapshot: Snapshot?, displayCurrency: String
  ) -> AssetGroupLatestValue {
    latest(of: group, in: snapshot, displayCurrency: displayCurrency) { members, date in
      members.contains { member in
        (member.snapshotAssetValues ?? []).contains { record in
          isEffective(record) && (record.snapshot.map { $0.date <= date } ?? false)
        }
      }
    }
  }

  private static func latest(
    of group: AssetGroupRecord, in snapshot: Snapshot?, displayCurrency: String,
    hasHistory: ([Asset], Date) throws -> Bool
  ) rethrows -> AssetGroupLatestValue {
    let members = group.effectiveMembers
    guard !members.isEmpty else { return .empty }
    guard let snapshot else { return .noHistory }
    let valuation = value(of: group, in: snapshot, displayCurrency: displayCurrency)
    if valuation.members.values.contains(where: { $0 != .omitted }) {
      return valuation.total.map(AssetGroupLatestValue.value) ?? .unavailable
    }
    return try hasHistory(members, snapshot.date) ? .value(0) : .noHistory
  }

  static func history(
    of group: AssetGroupRecord, in snapshots: [Snapshot], displayCurrency: String
  ) -> [AssetGroupHistoryEntry] {
    let hasRecords = group.effectiveMembers.contains { member in
      (member.snapshotAssetValues ?? []).contains(where: isEffective)
    }
    guard hasRecords else { return [] }
    return snapshots.filter { !$0.isDeleted }.sorted { $0.date < $1.date }.map { snapshot in
      AssetGroupHistoryEntry(
        date: snapshot.date,
        total: value(of: group, in: snapshot, displayCurrency: displayCurrency).total)
    }
  }

  private static func isEffective(_ record: SnapshotAssetValue) -> Bool {
    !record.isDeleted && record.snapshot?.isDeleted == false && record.asset != nil
  }

  static func value(
    of group: AssetGroupRecord, in snapshot: Snapshot, displayCurrency: String
  ) -> AssetGroupSnapshotValue {
    var members: [UUID: AssetGroupMemberValue] = [:]
    for member in group.effectiveMembers {
      members[member.id] = .omitted
    }
    for assetValue in snapshot.assetValues ?? [] where isEffective(assetValue) {
      guard let id = assetValue.asset?.id, members[id] != nil else { continue }
      let converted = CurrencyConversionService.convertedAssetValue(
        assetValue, in: snapshot, displayCurrency: displayCurrency)
      members[id] = converted.map(AssetGroupMemberValue.recorded) ?? .unavailable
    }

    // Use a stable summation order across SwiftData fetches.
    var total: Decimal = 0
    for id in members.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
      guard let amount = members[id]?.amount else {
        return AssetGroupSnapshotValue(total: nil, members: members)
      }
      total += amount
    }
    return AssetGroupSnapshotValue(total: total.isFinite ? total : nil, members: members)
  }
}
