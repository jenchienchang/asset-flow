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
    of group: AssetGroupRecord, in snapshot: Snapshot?, displayCurrency: String
  ) -> AssetGroupLatestValue {
    guard !(group.members ?? []).isEmpty else { return .empty }
    guard let snapshot, let first = firstRecordedDate(of: group), first <= snapshot.date else {
      return .noHistory
    }
    return value(of: group, in: snapshot, displayCurrency: displayCurrency)
      .total.map(AssetGroupLatestValue.value) ?? .unavailable
  }

  static func history(
    of group: AssetGroupRecord, in snapshots: [Snapshot], displayCurrency: String
  ) -> [AssetGroupHistoryEntry] {
    guard firstRecordedDate(of: group) != nil else { return [] }
    return snapshots.sorted { $0.date < $1.date }.map { snapshot in
      AssetGroupHistoryEntry(
        date: snapshot.date,
        total: value(of: group, in: snapshot, displayCurrency: displayCurrency).total)
    }
  }

  private static func firstRecordedDate(of group: AssetGroupRecord) -> Date? {
    (group.members ?? []).lazy.flatMap { $0.snapshotAssetValues ?? [] }
      .compactMap { $0.snapshot?.date }.min()
  }

  static func value(
    of group: AssetGroupRecord, in snapshot: Snapshot, displayCurrency: String
  ) -> AssetGroupSnapshotValue {
    var members: [UUID: AssetGroupMemberValue] = [:]
    for member in group.members ?? [] {
      members[member.id] = .omitted
    }
    for assetValue in snapshot.assetValues ?? [] {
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
