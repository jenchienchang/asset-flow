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

// Frozen definitions for stores saved before asset groups.
extension SchemaV5 {
  @Model
  final class Category {
    #Unique<Category>([\.name])

    var id: UUID
    var name: String
    var targetAllocationPercentage: Decimal?
    var minimumBalanceAmount: Decimal?
    var minimumBalanceCurrency: String?
    var displayOrder: Int

    @Relationship(deleteRule: .deny, inverse: \Asset.category)
    var assets: [Asset]?

    init(
      name: String,
      targetAllocationPercentage: Decimal? = nil
    ) {
      self.id = UUID()
      self.name = name
      self.targetAllocationPercentage = targetAllocationPercentage
      self.displayOrder = 0
      self.assets = []
    }
  }

  @Model
  final class Asset {
    #Unique<Asset>([\.identityKey])

    var id: UUID
    private(set) var identityKey: String = ""
    private(set) var name: String
    @Relationship(deleteRule: .nullify)
    private(set) var platformRecord: Platform?

    /// Display/interchange projection; identity and membership use platformRecord.
    var platform: String { platformRecord?.name ?? "" }
    var currency: String

    @Relationship(deleteRule: .nullify)
    var category: Category?

    @Relationship(deleteRule: .deny, inverse: \SnapshotAssetValue.asset)
    var snapshotAssetValues: [SnapshotAssetValue]?

    init(
      name: String,
      platform: Platform? = nil
    ) {
      self.id = UUID()
      self.name = name
      self.platformRecord = platform
      self.identityKey = AssetIdentity.key(name: name, platformID: platform?.id)
      self.currency = ""
      self.category = nil
      self.snapshotAssetValues = []
    }
  }

  @Model
  final class Snapshot {
    #Unique<Snapshot>([\.date])

    var id: UUID
    var date: Date
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \SnapshotAssetValue.snapshot)
    var assetValues: [SnapshotAssetValue]?

    @Relationship(deleteRule: .cascade, inverse: \CashFlowOperation.snapshot)
    var cashFlowOperations: [CashFlowOperation]?

    @Relationship(deleteRule: .cascade, inverse: \ExchangeRate.snapshot)
    var exchangeRate: ExchangeRate?

    init(date: Date) {
      self.id = UUID()
      self.date = Calendar.current.startOfDay(for: date)
      self.createdAt = Date()
      self.assetValues = []
      self.cashFlowOperations = []
    }
  }

  @Model
  final class SnapshotAssetValue {
    #Unique<SnapshotAssetValue>([\.snapshot, \.asset])

    var marketValue: Decimal

    @Relationship
    var snapshot: Snapshot?

    @Relationship
    var asset: Asset?

    init(marketValue: Decimal) {
      self.marketValue = marketValue
      self.snapshot = nil
      self.asset = nil
    }
  }

  @Model
  final class CashFlowOperation {
    #Unique<CashFlowOperation>([\.snapshot, \.cashFlowDescription])

    var id: UUID
    var cashFlowDescription: String
    var amount: Decimal
    var currency: String

    @Relationship
    var snapshot: Snapshot?

    init(
      cashFlowDescription: String,
      amount: Decimal
    ) {
      self.id = UUID()
      self.cashFlowDescription = cashFlowDescription
      self.amount = amount
      self.currency = ""
      self.snapshot = nil
    }
  }

  @Model
  final class ExchangeRate {
    var baseCurrency: String
    var ratesJSON: Data
    var fetchDate: Date
    var isFallback: Bool

    @Relationship
    var snapshot: Snapshot?

    @Transient
    private var _cachedRates: [String: Decimal]?

    init(
      baseCurrency: String,
      ratesJSON: Data,
      fetchDate: Date,
      isFallback: Bool = false
    ) {
      self.baseCurrency = baseCurrency
      self.ratesJSON = ratesJSON
      self.fetchDate = fetchDate
      self.isFallback = isFallback
      self.snapshot = nil
    }
  }

  @Model
  final class Platform {
    #Unique<Platform>([\.normalizedName])
    private(set) var id: UUID
    private(set) var name: String
    private(set) var normalizedName: String
    var displayOrder: Int
    private(set) var assetCSVMappingData: Data?

    @Relationship(deleteRule: .deny, inverse: \Asset.platformRecord)
    private(set) var assets: [Asset]?

    init(id: UUID = UUID(), name: String, displayOrder: Int = 0, assetCSVMappingData: Data? = nil) {
      self.id = id
      self.name = name.collapsingWhitespace
      normalizedName = name.normalizedForIdentity
      self.displayOrder = displayOrder
      self.assetCSVMappingData = assetCSVMappingData
      assets = []
    }
  }
}
