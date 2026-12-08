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

/// Precomputed converted totals for a single snapshot.
struct SnapshotSummary {
  let snapshot: Snapshot
  let date: Date
  let assetCount: Int
  let totalValue: Decimal
  let categoryValues: [String: Decimal]
  let platformValuesByID: [UUID: Decimal]
  let conversionStatus: CurrencyConversionStatus
  let nativeCurrencyTotals: [String: Decimal]
}

/// Shared helpers for snapshot fetching and one-pass aggregate computation.
@MainActor
enum SnapshotSummaryService {
  static func fetchSnapshots(using fetcher: any ModelFetching) throws -> [Snapshot] {
    let descriptor = FetchDescriptor<Snapshot>(sortBy: [SortDescriptor(\.date)])
    return try fetchModels(descriptor, from: fetcher, operation: "fetch snapshots")
  }

  static func fetchSnapshots(modelContext: ModelContext) throws -> [Snapshot] {
    try fetchSnapshots(using: ModelContextFetcher(modelContext: modelContext))
  }

  static func fetchSnapshotsNewestFirst(using fetcher: any ModelFetching) throws -> [Snapshot] {
    let descriptor = FetchDescriptor<Snapshot>(
      sortBy: [SortDescriptor(\.date, order: .reverse)])
    return try fetchModels(descriptor, from: fetcher, operation: "fetch snapshots")
  }

  static func fetchSnapshotsNewestFirst(modelContext: ModelContext) throws -> [Snapshot] {
    try fetchSnapshotsNewestFirst(using: ModelContextFetcher(modelContext: modelContext))
  }

  static func fetchLatestSnapshot(using fetcher: any ModelFetching) throws -> Snapshot? {
    try fetchNewestSnapshot(matching: nil, using: fetcher, operation: "fetch latest snapshot")
  }

  static func fetchLatestSnapshot(modelContext: ModelContext) throws -> Snapshot? {
    try fetchLatestSnapshot(using: ModelContextFetcher(modelContext: modelContext))
  }

  static func fetchSnapshot(on date: Date, using fetcher: any ModelFetching) throws -> Snapshot? {
    var descriptor = FetchDescriptor<Snapshot>(
      predicate: #Predicate { $0.date == date }
    )
    descriptor.fetchLimit = 1
    return try fetchModels(descriptor, from: fetcher, operation: "fetch snapshot by date").first
  }

  static func fetchSnapshot(on date: Date, modelContext: ModelContext) throws -> Snapshot? {
    try fetchSnapshot(
      on: date, using: ModelContextFetcher(modelContext: modelContext))
  }

  static func fetchLatestSnapshot(
    before date: Date,
    using fetcher: any ModelFetching
  ) throws -> Snapshot? {
    try fetchNewestSnapshot(
      matching: #Predicate { $0.date < date }, using: fetcher,
      operation: "fetch latest snapshot before date")
  }

  static func fetchLatestSnapshot(
    before date: Date,
    modelContext: ModelContext
  ) throws -> Snapshot? {
    try fetchLatestSnapshot(
      before: date, using: ModelContextFetcher(modelContext: modelContext))
  }

  private static func fetchNewestSnapshot(
    matching predicate: Predicate<Snapshot>?, using fetcher: any ModelFetching, operation: String
  ) throws -> Snapshot? {
    var descriptor = FetchDescriptor<Snapshot>(
      predicate: predicate, sortBy: [SortDescriptor(\.date, order: .reverse)])
    // SwiftData may apply the limit before dropping pending deletions.
    descriptor.fetchLimit = 1 + fetcher.pendingDeletionCount(for: Snapshot.self)
    return try fetchModels(descriptor, from: fetcher, operation: operation)
      .first(where: { !$0.isDeleted })
  }

  static func makeSummaries(
    for snapshots: [Snapshot],
    displayCurrency: String
  ) -> [SnapshotSummary] {
    snapshots.map { makeSummary(for: $0, displayCurrency: displayCurrency) }
  }

  static func makeSummary(
    for snapshot: Snapshot,
    displayCurrency: String
  ) -> SnapshotSummary {
    let assetValues = snapshot.assetValues ?? []
    let exchangeRate = snapshot.exchangeRate
    let report = CurrencyConversionService.totalValueReport(
      for: snapshot,
      displayCurrency: displayCurrency,
      exchangeRate: exchangeRate
    )
    var totalValue: Decimal = 0
    var categoryValues: [String: Decimal] = [:]
    var platformValues: [UUID: Decimal] = [:]

    if let convertedTotal = report.convertedTotal {
      totalValue = convertedTotal
      if let convertedCategoryValues = CurrencyConversionService.categoryValues(
        for: snapshot,
        displayCurrency: displayCurrency,
        exchangeRate: exchangeRate
      ) {
        categoryValues = convertedCategoryValues
      }

      for sav in assetValues {
        if let asset = sav.asset, let platformID = asset.platformRecord?.id,
          let converted = CurrencyConversionService.convert(
            value: sav.marketValue,
            from: asset.currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              ? displayCurrency : asset.currency,
            to: displayCurrency,
            using: exchangeRate,
            forSnapshotDate: snapshot.date
          )
        {
          platformValues[platformID, default: 0] += converted
        }
      }
    }

    return SnapshotSummary(
      snapshot: snapshot,
      date: snapshot.date,
      assetCount: assetValues.count,
      totalValue: totalValue,
      categoryValues: categoryValues,
      platformValuesByID: platformValues,
      conversionStatus: report.status,
      nativeCurrencyTotals: report.nativeTotals
    )
  }
}
