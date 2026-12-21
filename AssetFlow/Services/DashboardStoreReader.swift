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

/// Reads committed data through a new context for each dashboard load.
@ModelActor
actor DashboardStoreReader {
  @concurrent
  static func read(
    from container: ModelContainer, preferences: DashboardInput.Preferences
  ) async throws -> DashboardInput {
    try Task.checkCancellation()
    let reader = DashboardStoreReader(modelContainer: container)
    return try await reader.read(preferences: preferences)
  }

  private func read(preferences: DashboardInput.Preferences) throws -> DashboardInput {
    let snapshots: [Snapshot]
    do {
      snapshots = try modelContext.fetch(FetchDescriptor(sortBy: [SortDescriptor(\.date)]))
    } catch {
      throw PersistenceError.fetchFailed(operation: "fetch snapshots", underlying: error)
    }
    try Task.checkCancellation()
    return try DashboardInput(capturing: snapshots, preferences: preferences)
  }
}

extension DashboardInput {
  /// Call from the actor that owns the supplied snapshots' context.
  nonisolated init(capturing snapshots: [AssetFlow.Snapshot], preferences: Preferences) throws {
    var assetMetadata: [PersistentIdentifier: AssetMetadata] = [:]
    let inputs = try snapshots.map { snapshot in
      try Task.checkCancellation()
      return Snapshot(capturing: snapshot, assetMetadata: &assetMetadata)
    }
    self.init(snapshots: inputs, preferences: preferences)
  }
}

private nonisolated struct AssetMetadata {
  let id: UUID
  let currency: String
  let category: String
}

extension DashboardInput.Snapshot {
  fileprivate nonisolated init(
    capturing snapshot: AssetFlow.Snapshot,
    assetMetadata: inout [PersistentIdentifier: AssetMetadata]
  ) {
    var holdings: [CurrencyConversionService.Holding] = []
    var categories: [String] = []
    for value in snapshot.assetValues ?? [] {
      let metadata = value.asset.map { asset in
        let identifier = asset.persistentModelID
        if let cached = assetMetadata[identifier] { return cached }
        let metadata = AssetMetadata(
          id: asset.id, currency: asset.currency, category: asset.category?.name ?? "")
        assetMetadata[identifier] = metadata
        return metadata
      }
      holdings.append(
        .init(assetID: metadata?.id, currency: metadata?.currency, amount: value.marketValue))
      categories.append(metadata?.category ?? "")
    }
    self.init(
      date: snapshot.date,
      holdings: holdings,
      categories: categories,
      cashFlows: (snapshot.cashFlowOperations ?? []).map {
        .init(currency: $0.currency, amount: $0.amount)
      },
      rates: snapshot.exchangeRate.map {
        .init(baseCurrency: $0.baseCurrency, date: $0.fetchDate, data: $0.ratesJSON)
      }
    )
  }
}
