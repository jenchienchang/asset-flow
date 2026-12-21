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

@Suite("Model Query Revision Tests")
@MainActor
struct ModelQueryRevisionTests {

  @Test("Dashboard ignores platform names and display order")
  func dashboardIgnoresPlatformEdits() {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let platform = Platform(name: "Bank")
    let asset = Asset(name: "Cash", platform: platform)
    let snapshot = Snapshot(date: Date())
    let value = SnapshotAssetValue(marketValue: 100)
    context.insert(platform)
    context.insert(asset)
    context.insert(snapshot)
    context.insert(value)
    value.asset = asset
    value.snapshot = snapshot
    func revision() -> ModelQueryRevision {
      ModelQueryRevision(
        snapshots: [snapshot], assets: [asset], platforms: [platform], snapshotAssetValues: [value])
    }
    let original = revision()
    platform.rename(to: "Renamed Bank")
    platform.displayOrder += 1
    let changed = revision()
    #expect(changed != original)
    #expect(changed.dashboard == original.dashboard)
    withExtendedLifetime(container) {}
  }

  @Test("Dashboard tracks the saved inputs to portfolio calculations")
  func dashboardTracksCalculationInputs() {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let snapshot = Snapshot(date: Date())
    let asset = Asset(name: "Cash")
    let category = Category(name: "Reserve")
    let value = SnapshotAssetValue(marketValue: 100)
    let flow = CashFlowOperation(cashFlowDescription: "Deposit", amount: 25)
    let rate = ExchangeRate(
      baseCurrency: "usd", ratesJSON: Data(#"{"eur":0.85}"#.utf8), fetchDate: snapshot.date)
    context.insert(snapshot)
    context.insert(asset)
    context.insert(category)
    context.insert(value)
    context.insert(flow)
    context.insert(rate)
    asset.category = category
    value.snapshot = snapshot
    value.asset = asset
    flow.snapshot = snapshot
    rate.snapshot = snapshot

    func revision() -> ModelQueryRevision.Dashboard {
      ModelQueryRevision(
        snapshots: [snapshot], assets: [asset], categories: [category],
        snapshotAssetValues: [value], cashFlowOperations: [flow], exchangeRates: [rate]
      ).dashboard
    }

    var before = revision()
    snapshot.date = snapshot.date.addingTimeInterval(86_400)
    #expect(revision() != before)

    before = revision()
    value.marketValue += 5
    #expect(revision() != before)

    before = revision()
    asset.currency = "EUR"
    #expect(revision() != before)

    before = revision()
    category.name = "Savings"
    #expect(revision() != before)

    before = revision()
    flow.amount += 10
    #expect(revision() != before)

    before = revision()
    rate.ratesJSON = Data(#"{"eur":0.90}"#.utf8)
    #expect(revision() != before)

    before = revision()
    value.snapshot = nil
    #expect(revision() != before)
    withExtendedLifetime(container) {}
  }

  @Test("Group revisions track renames, moves, and deletion")
  func assetGroupChanges() {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let first = AssetGroupRecord(name: "Index")
    let second = AssetGroupRecord(name: "Other")
    let asset = Asset(name: "VOO")
    context.insert(first)
    context.insert(second)
    context.insert(asset)
    asset.assign(to: first)

    let initial = ModelQueryRevision(assetGroups: [first, second])
    first.name = "Index funds"
    let renamed = ModelQueryRevision(assetGroups: [first, second])
    #expect(renamed != initial)
    asset.assign(to: second)
    let moved = ModelQueryRevision(assetGroups: [first, second])
    #expect(moved != renamed)
    #expect(ModelQueryRevision(assetGroups: [second]) != moved)
    withExtendedLifetime(container) {}
  }

  @Test("Revision changes when each queried model's data changes")
  func revisionTracksModelPropertyChanges() {
    let container = TestDataManager.createInMemoryContainer()
    let snapshot = Snapshot(date: Date(timeIntervalSince1970: 1_000))
    let asset = Asset(
      name: "Fund", platform: TestDataManager.platform(named: "Broker", in: container.mainContext))
    let category = Category(name: "Equities")
    let snapshotAssetValue = SnapshotAssetValue(marketValue: 100)
    let cashFlow = CashFlowOperation(cashFlowDescription: "Dividend", amount: 5)
    let exchangeRate = ExchangeRate(
      baseCurrency: "usd", ratesJSON: Data("{}".utf8),
      fetchDate: Date(timeIntervalSince1970: 1_000))
    snapshotAssetValue.snapshot = snapshot
    snapshotAssetValue.asset = asset
    cashFlow.snapshot = snapshot
    exchangeRate.snapshot = snapshot
    container.mainContext.insert(snapshot)
    container.mainContext.insert(asset)
    container.mainContext.insert(category)
    container.mainContext.insert(snapshotAssetValue)
    container.mainContext.insert(cashFlow)
    container.mainContext.insert(exchangeRate)

    let originalSnapshot = ModelQueryRevision(snapshots: [snapshot])
    snapshot.date = Date(timeIntervalSince1970: 1_001)
    #expect(ModelQueryRevision(snapshots: [snapshot]) != originalSnapshot)

    let originalAsset = ModelQueryRevision(assets: [asset])
    asset.updateIdentity(
      name: asset.name,
      platform: TestDataManager.platform(named: "Changed Broker", in: container.mainContext))
    #expect(ModelQueryRevision(assets: [asset]) != originalAsset)

    let originalCategory = ModelQueryRevision(categories: [category])
    category.name = "Fixed Income"
    #expect(ModelQueryRevision(categories: [category]) != originalCategory)

    let originalValue = ModelQueryRevision(snapshotAssetValues: [snapshotAssetValue])
    snapshotAssetValue.marketValue = 125
    #expect(
      ModelQueryRevision(snapshotAssetValues: [snapshotAssetValue]) != originalValue)

    let originalCashFlow = ModelQueryRevision(cashFlowOperations: [cashFlow])
    cashFlow.amount = 8
    #expect(ModelQueryRevision(cashFlowOperations: [cashFlow]) != originalCashFlow)

    let originalRate = ModelQueryRevision(exchangeRates: [exchangeRate])
    exchangeRate.ratesJSON = Data("{\"eur\": 0.9}".utf8)
    #expect(ModelQueryRevision(exchangeRates: [exchangeRate]) != originalRate)
  }

  @Test("Revision changes when a query's membership changes")
  func revisionTracksMembershipChanges() {
    let first = Snapshot(date: Date(timeIntervalSince1970: 1_000))
    let second = Snapshot(date: Date(timeIntervalSince1970: 2_000))
    let asset = Asset(name: "Fund", platform: TestDataManager.platform(named: "Broker", in: nil))

    let original = ModelQueryRevision(snapshots: [first], assets: [asset])
    let changed = ModelQueryRevision(snapshots: [first, second], assets: [asset])

    #expect(changed != original)
  }
}
