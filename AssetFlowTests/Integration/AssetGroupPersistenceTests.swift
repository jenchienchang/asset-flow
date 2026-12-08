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
import Testing

@testable import AssetFlow

@Suite("Asset Group Persistence Tests")
@MainActor
struct AssetGroupPersistenceTests {
  @Test("Create and rename validate group names before changing the store")
  func groupNames() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let index = try AssetGroupService.create(name: " S&P   500 ", in: context)
    let other = try AssetGroupService.create(name: "Other", in: context)
    #expect(index.name == "S&P 500")
    #expect(throws: (any Error).self) {
      try AssetGroupService.create(name: "s&p 500", in: context)
    }
    #expect(throws: (any Error).self) {
      try AssetGroupService.rename(other, to: " ", in: context)
    }
    #expect(throws: (any Error).self) {
      try AssetGroupService.rename(other, to: "S&P 500", in: context)
    }
    #expect(other.name == "Other")
    try AssetGroupService.rename(index, to: "Core holdings", in: context)
    #expect(index.name == "Core holdings")
    #expect(try context.fetchCount(FetchDescriptor<AssetGroupRecord>()) == 2)
  }

  @Test("Group membership tracks individual holdings when they move or are removed")
  func membershipUsesHoldingIdentity() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let brokerA = Platform(name: "Broker A")
    let brokerB = Platform(name: "Broker B")
    let vooA = Asset(name: "VOO", platform: brokerA)
    let vooB = Asset(name: "VOO", platform: brokerB)
    let ivv = Asset(name: "IVV", platform: brokerB)
    let index = AssetGroupRecord(name: "S&P 500")
    let other = AssetGroupRecord(name: "Other")
    context.insert(brokerA)
    context.insert(brokerB)
    context.insert(index)
    context.insert(other)

    for asset in [vooA, vooB, ivv] {
      context.insert(asset)
      asset.assign(to: index)
    }
    try context.save()
    #expect(Set((index.members ?? []).map(\.id)) == Set([vooA.id, vooB.id, ivv.id]))

    vooB.assign(to: other)
    ivv.assign(to: nil)
    try context.save()
    #expect(vooA.assetGroup?.id == index.id)
    #expect(vooB.assetGroup?.id == other.id)
    #expect(ivv.assetGroup == nil)
    #expect(index.members?.map(\.id) == [vooA.id])
    #expect(other.members?.map(\.id) == [vooB.id])
    #expect(try context.fetchCount(FetchDescriptor<Asset>()) == 3)
  }

  @Test("Group deletion clears membership and preserves snapshot values and category allocation")
  func deletingGroupPreservesPortfolio() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let group = AssetGroupRecord(name: "S&P 500")
    let category = AssetFlow.Category(name: "Stocks")
    let asset = Asset(name: "VOO")
    let snapshot = Snapshot(date: Date())
    let holding = SnapshotAssetValue(marketValue: 400)
    context.insert(group)
    context.insert(category)
    context.insert(asset)
    context.insert(snapshot)
    context.insert(holding)
    asset.category = category
    holding.asset = asset
    holding.snapshot = snapshot
    let assetID = asset.id

    asset.assign(to: group)
    try context.save()
    #expect(asset.assetGroup?.id == group.id)
    let total = CurrencyConversionService.totalValue(
      for: snapshot, displayCurrency: "USD", exchangeRate: nil)
    let categoryValues = CurrencyConversionService.categoryValues(
      for: snapshot, displayCurrency: "USD", exchangeRate: nil)

    context.delete(group)
    try context.save()

    let storedAsset = try #require(context.fetch(FetchDescriptor<Asset>()).first)
    #expect(storedAsset.id == assetID)
    #expect(storedAsset.assetGroup == nil)
    #expect(storedAsset.category?.id == category.id)
    #expect(storedAsset.snapshotAssetValues?.map(\.marketValue) == [400])
    #expect(try context.fetchCount(FetchDescriptor<AssetGroupRecord>()) == 0)
    #expect(total == 400)
    #expect(categoryValues == ["Stocks": 400])
    #expect(
      CurrencyConversionService.totalValue(for: snapshot, displayCurrency: "USD", exchangeRate: nil)
        == total)
    #expect(
      CurrencyConversionService.categoryValues(
        for: snapshot, displayCurrency: "USD", exchangeRate: nil) == categoryValues)
  }

  @Test("V5 holdings migrate without groups and new group membership survives reopening")
  func migrationAndReopen() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "portfolio.store")
    let assetID = try createV5Store(at: url)

    let groupID = try migrateAndAssignGroup(at: url, assetID: assetID)

    let reopened = try openCurrentStore(at: url)
    let context = reopened.mainContext
    let asset = try #require(context.fetch(FetchDescriptor<Asset>()).first)
    #expect(asset.id == assetID)
    #expect(asset.assetGroup?.id == groupID)
    #expect(asset.assetGroup?.name == "Renamed index")
    #expect(asset.snapshotAssetValues?.map(\.marketValue) == [400])
    #expect(asset.platform == "Broker A")
    let restoredMapping = try #require(asset.platformRecord?.assetCSVMapping)
    #expect(restoredMapping.rawHeaders == platformMapping.rawHeaders)
    #expect(restoredMapping.columnMap == platformMapping.columnMap)
  }

  private var platformMapping: CSVColumnMapping {
    CSVColumnMapping(
      schema: .assetWithoutPlatform, columnMap: [.assetName: 0, .marketValue: 1],
      rawHeaders: ["Symbol", "Total"])
  }

  private func createV5Store(at url: URL) throws -> UUID {
    let schema = Schema(versionedSchema: SchemaV5.self)
    let container = try ModelContainer(
      for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
    let context = container.mainContext
    let platform = SchemaV5.Platform(
      name: "Broker A", displayOrder: 3,
      assetCSVMappingData: try platformMapping.encodeSavedAssetMapping())
    let asset = SchemaV5.Asset(name: "VOO", platform: platform)
    let snapshot = SchemaV5.Snapshot(date: Date())
    let value = SchemaV5.SnapshotAssetValue(marketValue: 400)
    context.insert(platform)
    context.insert(asset)
    context.insert(snapshot)
    context.insert(value)
    value.asset = asset
    value.snapshot = snapshot
    try context.save()
    return asset.id
  }

  private func migrateAndAssignGroup(at url: URL, assetID: UUID) throws -> UUID {
    let container = try openCurrentStore(at: url)
    let context = container.mainContext
    let asset = try #require(context.fetch(FetchDescriptor<Asset>()).first)
    #expect(asset.id == assetID)
    #expect(asset.assetGroup == nil)
    #expect(asset.platformRecord?.displayOrder == 3)
    #expect(asset.snapshotAssetValues?.map(\.marketValue) == [400])

    let group = AssetGroupRecord(name: "Index")
    context.insert(group)
    asset.assign(to: group)
    group.name = "Renamed index"
    try context.save()
    return group.id
  }

  private func openCurrentStore(at url: URL) throws -> ModelContainer {
    let schema = CurrentSchema.schema
    return try ModelContainer(
      for: schema, migrationPlan: AssetFlowMigrationPlan.self,
      configurations: [ModelConfiguration(schema: schema, url: url)])
  }
}
