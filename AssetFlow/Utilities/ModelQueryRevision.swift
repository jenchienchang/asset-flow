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

/// Value projection used by `.onChange` when a view's cached state depends on
/// several SwiftData queries. It compares model fields as well as membership,
/// since the query arrays can contain the same model instances after an edit.
struct ModelQueryRevision: Equatable {
  struct SnapshotRevision: Equatable {
    let persistenceID: PersistentIdentifier
    let id: UUID
    let date: Date
    let createdAt: Date
  }

  fileprivate struct AssetRevision: Equatable {
    let persistenceID: PersistentIdentifier
    let id: UUID
    let name: String
    let snapshotRow: SnapshotRowAssetRevision
    let categoryID: UUID?
  }

  fileprivate struct SnapshotRowAssetRevision: Equatable {
    let platformID: UUID?
    let platformName: String?
    let currency: String
  }

  private struct AssetGroupRevision: Equatable {
    let persistenceID: PersistentIdentifier
    let id: UUID
    let name: String
    let memberIDs: [UUID]
  }

  fileprivate struct CategoryRevision: Equatable {
    let persistenceID: PersistentIdentifier
    let id: UUID
    let name: String
    let targetAllocationPercentage: Decimal?
    let minimumBalanceAmount: Decimal?
    let minimumBalanceCurrency: String?
    let displayOrder: Int
  }

  fileprivate struct SnapshotAssetValueRevision: Equatable {
    let assetID: UUID?
    let marketValue: Decimal
  }

  fileprivate struct CashFlowOperationRevision: Equatable {
    let persistenceID: PersistentIdentifier
    let id: UUID
    let snapshotID: UUID?
    let cashFlowDescription: String
    let amount: Decimal
    let currency: String
  }

  fileprivate struct ExchangeRateRevision: Equatable {
    let persistenceID: PersistentIdentifier
    let snapshotID: UUID?
    let baseCurrency: String
    let ratesJSON: Data
    let fetchDate: Date
    let isFallback: Bool
  }

  private struct PlatformRevision: Equatable {
    let persistenceID: PersistentIdentifier
    let id: UUID
    let name: String
    let displayOrder: Int
    let assetIDs: [UUID]
  }

  struct BulkEntry: Equatable {
    private let platforms: [PlatformRevision]
    let snapshots: [SnapshotRevision]
    fileprivate let assets: [AssetRevision]
    fileprivate let categories: [CategoryRevision]
    fileprivate let snapshotAssetValues: [UUID?: [PersistentIdentifier: SnapshotAssetValueRevision]]

    fileprivate init(
      snapshots: [Snapshot], assets: [Asset], platforms: [Platform],
      categories: [Category], snapshotAssetValues: [SnapshotAssetValue]
    ) {
      self.platforms = platforms.map {
        PlatformRevision(
          persistenceID: $0.persistentModelID, id: $0.id, name: $0.name,
          displayOrder: $0.displayOrder,
          assetIDs: ($0.assets ?? []).map(\.id).sorted { $0.uuidString < $1.uuidString })
      }
      self.snapshots = snapshots.map {
        SnapshotRevision(
          persistenceID: $0.persistentModelID,
          id: $0.id,
          date: $0.date,
          createdAt: $0.createdAt)
      }
      self.assets = assets.map { asset in
        let platform = asset.platformRecord
        return AssetRevision(
          persistenceID: asset.persistentModelID,
          id: asset.id,
          name: asset.name,
          snapshotRow: SnapshotRowAssetRevision(
            platformID: platform?.id, platformName: platform?.name, currency: asset.currency),
          categoryID: asset.category?.id)
      }
      self.categories = categories.map {
        CategoryRevision(
          persistenceID: $0.persistentModelID,
          id: $0.id,
          name: $0.name,
          targetAllocationPercentage: $0.targetAllocationPercentage,
          minimumBalanceAmount: $0.minimumBalanceAmount,
          minimumBalanceCurrency: $0.minimumBalanceCurrency,
          displayOrder: $0.displayOrder)
      }
      self.snapshotAssetValues = snapshotAssetValues.reduce(into: [:]) { grouped, value in
        grouped[value.snapshot?.id, default: [:]][value.persistentModelID] =
          SnapshotAssetValueRevision(assetID: value.asset?.id, marketValue: value.marketValue)
      }
    }
  }

  struct SnapshotRowRevision: Equatable {
    fileprivate let snapshot: SnapshotRevision
    fileprivate let balances: [PersistentIdentifier: SnapshotAssetValueRevision]
    fileprivate let assets: [UUID: SnapshotRowAssetRevision]
    fileprivate let exchangeRates: [ExchangeRateRevision]
  }

  /// Store fields consumed when loading dashboard calculations.
  struct Dashboard: Equatable {
    private struct HoldingAsset: Equatable {
      let currency: String
      let categoryName: String
    }

    private struct CashFlow: Equatable {
      let snapshotID: UUID
      let amount: Decimal
      let currency: String
    }

    private struct Rate: Equatable {
      let snapshotID: UUID
      let baseCurrency: String
      let ratesJSON: Data
      let fetchDate: Date
    }

    private let snapshotDates: [PersistentIdentifier: Date]
    private let balances: [UUID?: [PersistentIdentifier: SnapshotAssetValueRevision]]
    private let holdingAssets: [UUID: HoldingAsset]
    private let cashFlows: [PersistentIdentifier: CashFlow]
    private let rates: [PersistentIdentifier: Rate]

    fileprivate init(
      bulkEntry: BulkEntry,
      cashFlowOperations: [CashFlowOperationRevision],
      exchangeRates: [ExchangeRateRevision]
    ) {
      let snapshotIDs = Set(bulkEntry.snapshots.map(\.id))
      snapshotDates = Dictionary(
        bulkEntry.snapshots.lazy.map { ($0.persistenceID, $0.date) },
        uniquingKeysWith: { first, _ in first })
      let balances = bulkEntry.snapshotAssetValues.filter { snapshotID, _ in
        snapshotID.map(snapshotIDs.contains) ?? false
      }
      self.balances = balances
      let heldAssetIDs = Set(balances.values.lazy.flatMap { $0.values }.compactMap(\.assetID))
      let categoryNames = Dictionary(
        bulkEntry.categories.lazy.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
      holdingAssets = Dictionary(
        bulkEntry.assets.lazy.filter { heldAssetIDs.contains($0.id) }.map { asset in
          let name = asset.categoryID.flatMap { categoryNames[$0] } ?? ""
          return (asset.id, HoldingAsset(currency: asset.snapshotRow.currency, categoryName: name))
        },
        uniquingKeysWith: { first, _ in first })
      cashFlows = Dictionary(
        cashFlowOperations.lazy.compactMap { flow in
          guard let snapshotID = flow.snapshotID, snapshotIDs.contains(snapshotID) else {
            return nil
          }
          return (
            flow.persistenceID,
            CashFlow(
              snapshotID: snapshotID, amount: flow.amount, currency: flow.currency)
          )
        },
        uniquingKeysWith: { first, _ in first })
      rates = Dictionary(
        exchangeRates.lazy.compactMap { rate in
          guard let snapshotID = rate.snapshotID, snapshotIDs.contains(snapshotID) else {
            return nil
          }
          return (
            rate.persistenceID,
            Rate(
              snapshotID: snapshotID, baseCurrency: rate.baseCurrency,
              ratesJSON: rate.ratesJSON, fetchDate: rate.fetchDate)
          )
        },
        uniquingKeysWith: { first, _ in first })
    }
  }

  let dashboard: Dashboard

  let bulkEntry: BulkEntry
  var snapshots: [SnapshotRevision] { bulkEntry.snapshots }
  private let assetGroups: [AssetGroupRevision]
  private let cashFlowOperations: [CashFlowOperationRevision]
  private let ratesBySnapshot: [UUID?: [ExchangeRateRevision]]
  private let snapshotsByID: [UUID: SnapshotRevision]
  private let rowAssetsByID: [UUID: SnapshotRowAssetRevision]

  func snapshotRow(for snapshotID: UUID) -> SnapshotRowRevision? {
    guard let snapshot = snapshotsByID[snapshotID] else { return nil }
    let balances = bulkEntry.snapshotAssetValues[snapshotID] ?? [:]
    var assets: [UUID: SnapshotRowAssetRevision] = [:]
    for balance in balances.values {
      if let id = balance.assetID { assets[id] = rowAssetsByID[id] }
    }
    return SnapshotRowRevision(
      snapshot: snapshot, balances: balances, assets: assets,
      exchangeRates: ratesBySnapshot[snapshotID] ?? [])
  }

  init(
    snapshots: [Snapshot] = [],
    assets: [Asset] = [],
    platforms: [Platform] = [],
    categories: [Category] = [],
    assetGroups: [AssetGroupRecord] = [],
    snapshotAssetValues: [SnapshotAssetValue] = [],
    cashFlowOperations: [CashFlowOperation] = [],
    exchangeRates: [ExchangeRate] = []
  ) {
    self.bulkEntry = BulkEntry(
      snapshots: snapshots, assets: assets, platforms: platforms, categories: categories,
      snapshotAssetValues: snapshotAssetValues)
    self.assetGroups = assetGroups.map {
      AssetGroupRevision(
        persistenceID: $0.persistentModelID, id: $0.id, name: $0.name,
        memberIDs: $0.effectiveMembers.map(\.id).sorted { $0.uuidString < $1.uuidString })
    }
    self.cashFlowOperations = cashFlowOperations.map {
      CashFlowOperationRevision(
        persistenceID: $0.persistentModelID,
        id: $0.id,
        snapshotID: $0.snapshot?.id,
        cashFlowDescription: $0.cashFlowDescription,
        amount: $0.amount,
        currency: $0.currency)
    }
    let rateRevisions = exchangeRates.map {
      ExchangeRateRevision(
        persistenceID: $0.persistentModelID,
        snapshotID: $0.snapshot?.id,
        baseCurrency: $0.baseCurrency,
        ratesJSON: $0.ratesJSON,
        fetchDate: $0.fetchDate,
        isFallback: $0.isFallback)
    }
    self.ratesBySnapshot = Dictionary(grouping: rateRevisions, by: \.snapshotID)
    self.dashboard = Dashboard(
      bulkEntry: bulkEntry, cashFlowOperations: self.cashFlowOperations,
      exchangeRates: rateRevisions)
    self.snapshotsByID = Dictionary(
      bulkEntry.snapshots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    self.rowAssetsByID = Dictionary(
      bulkEntry.assets.map { ($0.id, $0.snapshotRow) }, uniquingKeysWith: { first, _ in first })
  }
}
