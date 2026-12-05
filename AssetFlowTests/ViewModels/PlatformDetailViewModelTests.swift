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

@Suite("PlatformDetailViewModel Tests")
@MainActor
struct PlatformDetailViewModelTests {

  @Test("Platform details save and clear mappings independently of snapshots")
  func savesAndClearsAssetCSVMapping() throws {
    let tc = makeTestContext()
    let platform = try #require(try PlatformService.resolve(name: "Broker", in: tc.context))
    let viewModel = PlatformDetailViewModel(platform: platform, modelContext: tc.context)
    let mapping = CSVColumnMapping(
      schema: .assetWithoutPlatform, columnMap: [.assetName: 1, .marketValue: 0],
      rawHeaders: ["Total", "Ticker"])

    try viewModel.saveAssetCSVMapping(mapping)

    let saved = try #require(ModelContext(tc.container).fetch(FetchDescriptor<Platform>()).first)
    #expect(saved.assetCSVMapping?.columnMap == mapping.columnMap)
    let invalid = CSVColumnMapping(
      schema: .assetWithoutPlatform, columnMap: [.assetName: 0, .marketValue: 0],
      rawHeaders: ["Total", "Ticker"])
    #expect(throws: PlatformError.invalidCSVMapping) {
      try viewModel.saveAssetCSVMapping(invalid)
    }
    #expect(platform.assetCSVMapping?.columnMap == mapping.columnMap)

    try viewModel.saveAssetCSVMapping(nil)
    let cleared = try ModelContext(tc.container).fetch(FetchDescriptor<Platform>()).first
    #expect(cleared?.assetCSVMapping == nil)
    #expect(try tc.context.fetchCount(FetchDescriptor<Snapshot>()) == 0)
  }

  // MARK: - Test Helpers

  private func makeDate(year: Int, month: Int, day: Int) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    return Calendar.current.date(from: components)!
  }

  private struct TestContext {
    let container: ModelContainer
    let context: ModelContext
  }

  private func makeTestContext() -> TestContext {
    let container = TestDataManager.createInMemoryContainer()
    return TestContext(container: container, context: container.mainContext)
  }

  @discardableResult
  private func createAssetWithValue(
    name: String,
    platform: String,
    category: AssetFlow.Category? = nil,
    marketValue: Decimal,
    snapshot: Snapshot,
    context: ModelContext
  ) -> (Asset, SnapshotAssetValue) {
    let asset = Asset(name: name, platform: TestDataManager.platform(named: platform, in: context))
    asset.category = category
    context.insert(asset)
    let sav = SnapshotAssetValue(marketValue: marketValue)
    sav.snapshot = snapshot
    sav.asset = asset
    context.insert(sav)
    return (asset, sav)
  }

  // MARK: - Asset Listing

  @Test("Store refresh preserves a rename draft and reloads assets")
  func storeRefreshPreservesRenameDraftAndReloadsAssets() {
    let tc = makeTestContext()
    let context = tc.context
    let snapshot = Snapshot(date: makeDate(year: 2025, month: 6, day: 1))
    context.insert(snapshot)
    createAssetWithValue(
      name: "AAPL", platform: "Firstrade", marketValue: 5000,
      snapshot: snapshot, context: context)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.loadData()
    viewModel.editedName = "Uncommitted Rename"
    context.insert(
      Asset(name: "MSFT", platform: TestDataManager.platform(named: "Firstrade", in: context)))

    viewModel.reloadAfterStoreChange()

    #expect(viewModel.editedName == "Uncommitted Rename")
    #expect(viewModel.assets.count == 2)
  }

  @Test("Lists assets for selected platform")
  func listsAssetsForSelectedPlatform() {
    let tc = makeTestContext()
    let context = tc.context

    let snap = Snapshot(date: makeDate(year: 2025, month: 6, day: 1))
    context.insert(snap)

    createAssetWithValue(
      name: "AAPL", platform: "Firstrade",
      marketValue: 5000, snapshot: snap, context: context)
    createAssetWithValue(
      name: "MSFT", platform: "Firstrade",
      marketValue: 3000, snapshot: snap, context: context)
    // Asset on a different platform — should be excluded
    createAssetWithValue(
      name: "BND", platform: "Vanguard",
      marketValue: 2000, snapshot: snap, context: context)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.loadData()

    #expect(viewModel.assets.count == 2)
    #expect(viewModel.assets.allSatisfy { $0.asset.platform == "Firstrade" })
  }

  @Test("Assets sorted alphabetically")
  func assetsSortedAlphabetically() {
    let tc = makeTestContext()
    let context = tc.context

    let snap = Snapshot(date: makeDate(year: 2025, month: 6, day: 1))
    context.insert(snap)

    createAssetWithValue(
      name: "MSFT", platform: "Firstrade",
      marketValue: 3000, snapshot: snap, context: context)
    createAssetWithValue(
      name: "AAPL", platform: "Firstrade",
      marketValue: 5000, snapshot: snap, context: context)
    createAssetWithValue(
      name: "GOOG", platform: "Firstrade",
      marketValue: 2000, snapshot: snap, context: context)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.loadData()

    #expect(viewModel.assets.count == 3)
    #expect(viewModel.assets[0].asset.name == "AAPL")
    #expect(viewModel.assets[1].asset.name == "GOOG")
    #expect(viewModel.assets[2].asset.name == "MSFT")
  }

  @Test("Latest value from most recent snapshot with direct values")
  func latestValueFromDirectSnapshot() {
    let tc = makeTestContext()
    let context = tc.context

    let snap1 = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap1)
    let snap2 = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snap2)

    let (asset, _) = createAssetWithValue(
      name: "AAPL", platform: "Firstrade",
      marketValue: 5000, snapshot: snap1, context: context)

    let sav2 = SnapshotAssetValue(marketValue: 7000)
    sav2.snapshot = snap2
    sav2.asset = asset
    context.insert(sav2)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.loadData()

    #expect(viewModel.assets.count == 1)
    #expect(viewModel.assets[0].latestValue == 7000)
  }

  @Test("Total value sums assets on platform")
  func totalValueSumsAssetsOnPlatform() {
    let tc = makeTestContext()
    let context = tc.context

    let snap = Snapshot(date: makeDate(year: 2025, month: 6, day: 1))
    context.insert(snap)

    createAssetWithValue(
      name: "AAPL", platform: "Firstrade",
      marketValue: 5000, snapshot: snap, context: context)
    createAssetWithValue(
      name: "MSFT", platform: "Firstrade",
      marketValue: 3000, snapshot: snap, context: context)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.loadData()

    #expect(viewModel.totalValue == 8000)
  }

  @Test("Assets from other platforms excluded")
  func assetsFromOtherPlatformsExcluded() {
    let tc = makeTestContext()
    let context = tc.context

    let snap = Snapshot(date: makeDate(year: 2025, month: 6, day: 1))
    context.insert(snap)

    createAssetWithValue(
      name: "AAPL", platform: "Firstrade",
      marketValue: 5000, snapshot: snap, context: context)
    createAssetWithValue(
      name: "BND", platform: "Vanguard",
      marketValue: 2000, snapshot: snap, context: context)
    createAssetWithValue(
      name: "BTC", platform: "Coinbase",
      marketValue: 10000, snapshot: snap, context: context)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.loadData()

    #expect(viewModel.assets.count == 1)
    #expect(viewModel.assets[0].asset.name == "AAPL")
    #expect(viewModel.totalValue == 5000)
  }

  // MARK: - Value History

  @Test("Value history computed across snapshots")
  func valueHistoryComputedAcrossSnapshots() {
    let tc = makeTestContext()
    let context = tc.context

    let snap1 = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap1)
    let snap2 = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snap2)

    createAssetWithValue(
      name: "AAPL", platform: "Firstrade",
      marketValue: 5000, snapshot: snap1, context: context)
    createAssetWithValue(
      name: "AAPL", platform: "Firstrade",
      marketValue: 7000, snapshot: snap2, context: context)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.loadData()

    #expect(viewModel.valueHistory.count == 2)
    #expect(viewModel.valueHistory[0].date == snap1.date)
    #expect(viewModel.valueHistory[0].totalValue == 5000)
    #expect(viewModel.valueHistory[1].date == snap2.date)
    #expect(viewModel.valueHistory[1].totalValue == 7000)
  }

  @Test("Value history uses direct values only, no carry-forward")
  func valueHistoryUsesDirectValuesOnly() {
    let tc = makeTestContext()
    let context = tc.context

    // Snapshot 1: Firstrade has AAPL = 5000
    let snap1 = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap1)
    createAssetWithValue(
      name: "AAPL", platform: "Firstrade",
      marketValue: 5000, snapshot: snap1, context: context)

    // Snapshot 2: Only Vanguard updated — Firstrade NOT carried forward
    let snap2 = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snap2)
    createAssetWithValue(
      name: "BND", platform: "Vanguard",
      marketValue: 3000, snapshot: snap2, context: context)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.loadData()

    // Snap2: Firstrade has no direct values, so totalValue = 0
    #expect(viewModel.valueHistory.count == 2)
    #expect(viewModel.valueHistory[1].date == snap2.date)
    #expect(viewModel.valueHistory[1].totalValue == 0)
  }

  @Test("Value history shows zero for snapshots before platform existed")
  func valueHistoryShowsZeroForSnapshotsBeforePlatformExisted() {
    let tc = makeTestContext()
    let context = tc.context

    // Snapshot 1: Only Vanguard — Firstrade doesn't exist yet
    let snap1 = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap1)
    createAssetWithValue(
      name: "BND", platform: "Vanguard",
      marketValue: 3000, snapshot: snap1, context: context)

    // Snapshot 2: Firstrade appears for the first time
    let snap2 = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snap2)
    createAssetWithValue(
      name: "AAPL", platform: "Firstrade",
      marketValue: 5000, snapshot: snap2, context: context)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.loadData()

    #expect(viewModel.valueHistory.count == 2)
    #expect(viewModel.valueHistory[0].date == snap1.date)
    #expect(viewModel.valueHistory[0].totalValue == 0)
    #expect(viewModel.valueHistory[1].date == snap2.date)
    #expect(viewModel.valueHistory[1].totalValue == 5000)
  }

  // MARK: - Rename

  @Test("Rename updates platformName and editedName")
  func renameUpdatesPlatformNameAndEditedName() throws {
    let tc = makeTestContext()
    let context = tc.context

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.editedName = "Interactive Brokers"
    try viewModel.save()

    #expect(viewModel.platformName == "Interactive Brokers")
    #expect(viewModel.editedName == "Interactive Brokers")
    #expect(asset.platform == "Interactive Brokers")
  }

  @Test("Rename rejects empty name")
  func renameRejectsEmptyName() {
    let tc = makeTestContext()
    let context = tc.context

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.editedName = "   "

    #expect(throws: PlatformError.emptyName) {
      try viewModel.save()
    }
  }

  @Test("Rename rejects duplicate platform name (case-insensitive)")
  func renameRejectsDuplicatePlatformNameCaseInsensitive() {
    let tc = makeTestContext()
    let context = tc.context

    let asset1 = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset1)
    let asset2 = Asset(
      name: "BND", platform: TestDataManager.platform(named: "Vanguard", in: context))
    context.insert(asset2)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.editedName = "vanguard"

    #expect(throws: PlatformError.duplicateName("vanguard")) {
      try viewModel.save()
    }
  }

  @Test("Self-rename with different casing succeeds")
  func selfRenameWithDifferentCasingSucceeds() throws {
    let tc = makeTestContext()
    let context = tc.context

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let viewModel = PlatformDetailViewModel(
      platform: TestDataManager.platform(named: "Firstrade", in: context)!, modelContext: context)
    viewModel.editedName = "FIRSTRADE"
    try viewModel.save()

    #expect(viewModel.platformName == "FIRSTRADE")
    #expect(asset.platform == "FIRSTRADE")
  }
}
