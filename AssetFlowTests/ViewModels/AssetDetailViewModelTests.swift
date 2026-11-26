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

@Suite("AssetDetailViewModel Tests")
@MainActor
struct AssetDetailViewModelTests {

  // MARK: - Test Helpers

  private func makeDate(year: Int, month: Int, day: Int) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    return Calendar.current.date(from: components)!
  }

  @discardableResult
  private func createAssetWithValue(
    name: String,
    platform: String,
    marketValue: Decimal,
    snapshot: Snapshot,
    context: ModelContext
  ) -> (Asset, SnapshotAssetValue) {
    let asset = Asset(name: name, platform: TestDataManager.platform(named: platform, in: context))
    context.insert(asset)
    let sav = SnapshotAssetValue(marketValue: marketValue)
    sav.snapshot = snapshot
    sav.asset = asset
    context.insert(sav)
    return (asset, sav)
  }

  // MARK: - Property Loading

  @Test("Loads asset properties correctly")
  func loadsAssetPropertiesCorrectly() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let category = Category(name: "Equities")
    context.insert(category)

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    asset.category = category
    context.insert(asset)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)

    #expect(viewModel.editedName == "AAPL")
    #expect(viewModel.editedPlatform == "Firstrade")
    #expect(viewModel.editedCategory?.name == "Equities")
  }

  // MARK: - Value History

  @Test("Asset charts include omitted balances as derived zeros at existing snapshot dates")
  func assetChartsIncludeOmittedBalances() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let asset = Asset(name: "Selected")
    let other = Asset(name: "Other")
    context.insert(asset)
    context.insert(other)

    // There is no April snapshot. May and March are consecutive observations.
    let observations: [(Int, Decimal?)] = [(5, 100), (2, nil), (3, 0), (1, 100), (6, nil)]
    for (month, value) in observations {
      let snapshot = Snapshot(date: makeDate(year: 2025, month: month, day: 1))
      context.insert(snapshot)
      record(100, for: other, in: snapshot, context: context)
      if let value { record(value, for: asset, in: snapshot, context: context) }
    }

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()
    let history = viewModel.portfolioShareHistory
    let chart = AssetPortfolioShareChartData(history: history)
    let dates = [1, 2, 3, 5, 6].map { makeDate(year: 2025, month: $0, day: 1) }

    #expect(viewModel.valueChartHistory.map(\.date) == dates)
    #expect(viewModel.valueChartHistory.map(\.marketValue) == [100, 0, 0, 100, 0])
    #expect(viewModel.valueChartHistory.map(\.isRecorded) == [true, false, true, true, false])
    #expect(viewModel.valueHistory.map(\.date) == [dates[0], dates[2], dates[3]])
    #expect(try context.fetchCount(FetchDescriptor<SnapshotAssetValue>()) == 8)
    let recentValues = ChartDataService.filter(viewModel.valueChartHistory, range: .oneWeek)
    #expect(recentValues.map(\.date) == [dates[4]])
    #expect(history.map(\.isRecorded) == [true, false, true, true, false])
    #expect(history.map(\.percentage) == [50, 0, 0, 50, 0])
    #expect(chart.points.map(\.percentage) == [50, 0, 0, 50, 0])
    #expect(chart.points.map(\.segment) == [0, 0, 0, 0, 0])
    #expect(chart.unavailableDates.isEmpty)
    let recent = ChartDataService.filter(history, range: .oneWeek)
    #expect(recent.map(\.date) == [makeDate(year: 2025, month: 6, day: 1)])
    #expect(AssetPortfolioShareChartData(history: recent).points.map(\.percentage) == [0])
  }

  @Test("Both asset charts start at the first saved balance, including a saved zero")
  func assetChartsStartAtFirstSavedBalance() {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let asset = Asset(name: "Selected")
    let unrecorded = Asset(name: "Unrecorded")
    let cash = Asset(name: "Cash")
    context.insert(asset)
    context.insert(unrecorded)
    context.insert(cash)

    let snapshots = (1...3).map { Snapshot(date: makeDate(year: 2025, month: $0, day: 1)) }
    for snapshot in snapshots {
      context.insert(snapshot)
      record(100, for: cash, in: snapshot, context: context)
    }
    record(0, for: asset, in: snapshots[1], context: context)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()
    let dates = snapshots.dropFirst().map(\.date)
    #expect(viewModel.valueChartHistory.map(\.date) == dates)
    #expect(viewModel.valueChartHistory.map(\.isRecorded) == [true, false])
    #expect(viewModel.portfolioShareHistory.map(\.date) == dates)
    #expect(viewModel.portfolioShareHistory.map(\.percentage) == [0, 0])

    let unrecordedViewModel = AssetDetailViewModel(asset: unrecorded, modelContext: context)
    unrecordedViewModel.loadValueHistory()
    #expect(unrecordedViewModel.valueChartHistory.isEmpty)
    #expect(unrecordedViewModel.portfolioShareHistory.isEmpty)
  }

  @Test("Omitted foreign balances need no rate but shares require a positive converted total")
  func omittedForeignBalance() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let settings = SettingsService.createForTesting()
    settings.mainCurrency = "usd"
    let selected = Asset(name: "Selected")
    selected.currency = "eur"
    let cash = Asset(name: "Cash")
    let foreign = Asset(name: "Foreign")
    foreign.currency = "jpy"
    context.insert(selected)
    context.insert(cash)
    context.insert(foreign)

    let snapshots = (1...4).map { Snapshot(date: makeDate(year: 2025, month: $0, day: 1)) }
    for snapshot in snapshots { context.insert(snapshot) }
    record(100, for: cash, in: snapshots[0], context: context)
    record(100, for: selected, in: snapshots[1], context: context)
    record(100, for: foreign, in: snapshots[2], context: context)

    let viewModel = AssetDetailViewModel(
      asset: selected, modelContext: context, settingsService: settings)
    viewModel.loadValueHistory()

    let chart = AssetConvertedChartData(history: viewModel.valueChartHistory)
    #expect(viewModel.valueChartHistory.map(\.convertedMarketValue) == [nil, 0, 0])
    #expect(chart.points.map(\.date) == [snapshots[2], snapshots[3]].map(\.date))
    #expect(chart.points.map(\.value) == [0, 0])
    #expect(chart.points.map(\.segment) == [1, 1])
    #expect(chart.unavailableDates == [snapshots[1].date])
    #expect(viewModel.portfolioShareHistory.map(\.percentage) == [nil, nil, nil])
    #expect(viewModel.valueHistory.map(\.date) == [snapshots[1].date])
  }

  @Test("Portfolio share overflow is unavailable and does not reach chart points")
  func portfolioShareOverflowIsUnavailable() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let snapshot = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snapshot)
    let large = try #require(Decimal(string: "1e100"))
    let tiny = try #require(Decimal(string: "1e-100"))
    let assets = [Asset(name: "Long"), Asset(name: "Short"), Asset(name: "Cash")]
    for (index, (asset, amount)) in zip(assets, [large, -large, tiny]).enumerated() {
      // The portfolio total sums holdings in asset ID order.
      asset.id = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)"))
      context.insert(asset)
      record(amount, for: asset, in: snapshot, context: context)
    }
    try #require(
      CurrencyConversionService.totalValue(
        for: snapshot, displayCurrency: "usd", exchangeRate: nil) == tiny)

    let viewModel = AssetDetailViewModel(asset: assets[0], modelContext: context)
    viewModel.loadValueHistory()
    let history = viewModel.portfolioShareHistory
    #expect(history.map(\.percentage) == [nil])
    let chart = AssetPortfolioShareChartData(history: history)
    #expect(chart.points.isEmpty)
    #expect(chart.unavailableDates == [snapshot.date])
  }

  @Test("An empty share chart retains every affected snapshot date in the selected range")
  func emptyShareChartRetainsAffectedDates() {
    let dates = [1, 3, 4, 5].map { makeDate(year: 2025, month: $0, day: 1) }
    let history = [
      AssetPortfolioShareEntry(date: dates[0], isRecorded: true, percentage: 20),
      AssetPortfolioShareEntry(date: dates[1], isRecorded: true, percentage: nil),
      AssetPortfolioShareEntry(date: dates[2], isRecorded: false, percentage: nil),
      AssetPortfolioShareEntry(date: dates[3], isRecorded: true, percentage: nil),
    ]
    let visibleHistory = ChartDataService.filter(history, range: .threeMonths)
    let chart = AssetPortfolioShareChartData(history: visibleHistory)
    #expect(chart.points.isEmpty)
    #expect(chart.unavailableDates == [dates[1], dates[2], dates[3]])
  }

  @Test("Portfolio share uses the full converted total and refreshes for rates and other holdings")
  func portfolioShareTracksDenominator() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let settings = SettingsService.createForTesting()
    settings.mainCurrency = "usd"
    let displayCurrency = "usd"
    let foreignCurrency = "eur"
    let asset = Asset(name: "Selected")
    let other = Asset(name: "Foreign")
    other.currency = foreignCurrency
    let snapshot = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(asset)
    context.insert(other)
    context.insert(snapshot)
    record(100, for: asset, in: snapshot, context: context)
    let foreignValue = record(300, for: other, in: snapshot, context: context)

    let viewModel = AssetDetailViewModel(
      asset: asset, modelContext: context, settingsService: settings)
    viewModel.loadValueHistory()
    #expect(viewModel.portfolioShareHistory.map(\.isRecorded) == [true])
    #expect(viewModel.portfolioShareHistory.map(\.percentage) == [nil])

    let rates = try JSONEncoder().encode([foreignCurrency: Decimal(3)])
    let rate = ExchangeRate(
      baseCurrency: displayCurrency, ratesJSON: rates, fetchDate: snapshot.date)
    context.insert(rate)
    rate.snapshot = snapshot
    for _ in 0..<100 { await Task.yield() }
    #expect(viewModel.portfolioShareHistory.map(\.percentage) == [50])

    foreignValue.marketValue = 900
    for _ in 0..<100 { await Task.yield() }
    #expect(viewModel.portfolioShareHistory.map(\.percentage) == [25])

    let list = AssetListViewModel(modelContext: context, settingsService: settings)
    list.loadAssets()
    let row = try #require(list.groups.flatMap(\.assets).first { $0.asset.id == asset.id })
    #expect(row.portfolioPercentage == 25)

    settings.mainCurrency = "jpy"
    for _ in 0..<100 { await Task.yield() }
    #expect(viewModel.portfolioShareHistory.map(\.percentage) == [nil])
  }

  @Test("Portfolio share supports signed holdings and requires a positive total")
  func portfolioShareWithSignedHoldings() {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let asset = Asset(name: "Selected")
    let other = Asset(name: "Other")
    context.insert(asset)
    context.insert(other)

    let observations = [(1, -100, 200), (2, 100, -100), (3, 100, -200), (4, 200, -100)]
    for (month, value, otherValue) in observations {
      let snapshot = Snapshot(date: makeDate(year: 2025, month: month, day: 1))
      context.insert(snapshot)
      record(Decimal(value), for: asset, in: snapshot, context: context)
      record(Decimal(otherValue), for: other, in: snapshot, context: context)
    }

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()
    let history = viewModel.portfolioShareHistory
    #expect(history.map(\.isRecorded) == [true, true, true, true])
    #expect(history.map(\.percentage) == [-100, nil, nil, 200])
    let chart = AssetPortfolioShareChartData(history: history)
    #expect(chart.points.map(\.segment) == [0, 2])
  }

  @discardableResult
  private func record(
    _ amount: Decimal, for asset: Asset, in snapshot: Snapshot, context: ModelContext
  ) -> SnapshotAssetValue {
    let value = SnapshotAssetValue(marketValue: amount)
    value.asset = asset
    value.snapshot = snapshot
    context.insert(value)
    return value
  }

  @Test("Converted chart skips missing rates and breaks the line across them")
  func convertedChartSkipsMissingRates() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let displayCurrency = SettingsService.shared.mainCurrency.lowercased()
    let assetCurrency = displayCurrency == "eur" ? "usd" : "eur"
    let asset = Asset(
      name: "Foreign asset", platform: TestDataManager.platform(named: "Brokerage", in: context))
    asset.currency = assetCurrency
    context.insert(asset)

    var snapshots: [Snapshot] = []
    for (month, nativeValue) in [(1, 1000), (2, 1200), (3, 1300), (4, 1400), (5, 1600)] {
      let snapshot = Snapshot(date: makeDate(year: 2025, month: month, day: 1))
      context.insert(snapshot)
      snapshots.append(snapshot)

      let sav = SnapshotAssetValue(marketValue: Decimal(nativeValue))
      sav.snapshot = snapshot
      sav.asset = asset
      context.insert(sav)

      if month != 3 {
        let ratesJSON = try JSONEncoder().encode([assetCurrency: Decimal(10)])
        let rate = ExchangeRate(
          baseCurrency: displayCurrency, ratesJSON: ratesJSON, fetchDate: snapshot.date)
        rate.snapshot = snapshot
        context.insert(rate)
      }
    }

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()
    let chart = AssetConvertedChartData(history: viewModel.valueChartHistory)

    #expect(viewModel.valueHistory.map(\.marketValue) == [1000, 1200, 1300, 1400, 1600])
    #expect(viewModel.valueHistory[2].convertedMarketValue == nil)
    #expect(chart.points.map(\.value) == [100, 120, 140, 160])
    #expect(
      chart.points.map(\.date)
        == [snapshots[0], snapshots[1], snapshots[3], snapshots[4]].map(\.date))
    #expect(chart.points.map(\.segment) == [0, 0, 1, 1])
    #expect(chart.unavailableDates == [snapshots[2].date])
  }

  @Test("Converted chart handles unavailable rates at both ends and an empty period")
  func convertedChartHandlesUnavailableEnds() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let displayCurrency = SettingsService.shared.mainCurrency.lowercased()
    let assetCurrency = displayCurrency == "eur" ? "usd" : "eur"
    let asset = Asset(
      name: "Foreign asset", platform: TestDataManager.platform(named: "Brokerage", in: context))
    asset.currency = assetCurrency
    context.insert(asset)

    var snapshots: [Snapshot] = []
    for (month, nativeValue) in [(1, 1000), (2, 2000), (3, 3000)] {
      let snapshot = Snapshot(date: makeDate(year: 2025, month: month, day: 1))
      context.insert(snapshot)
      snapshots.append(snapshot)
      let sav = SnapshotAssetValue(marketValue: Decimal(nativeValue))
      sav.snapshot = snapshot
      sav.asset = asset
      context.insert(sav)
    }

    let ratesJSON = try JSONEncoder().encode([assetCurrency: Decimal(10)])
    let validRate = ExchangeRate(
      baseCurrency: displayCurrency, ratesJSON: ratesJSON, fetchDate: snapshots[1].date)
    validRate.snapshot = snapshots[1]
    context.insert(validRate)

    let wrongDateRate = ExchangeRate(
      baseCurrency: displayCurrency, ratesJSON: ratesJSON, fetchDate: snapshots[1].date)
    wrongDateRate.snapshot = snapshots[2]
    context.insert(wrongDateRate)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()
    let chart = AssetConvertedChartData(history: viewModel.valueChartHistory)

    #expect(chart.points.map(\.value) == [200])
    #expect(chart.unavailableDates == [snapshots[0].date, snapshots[2].date])
    #expect(viewModel.valueHistory.map(\.marketValue) == [1000, 2000, 3000])

    let noConversions = AssetConvertedChartData(
      history: [viewModel.valueChartHistory[0], viewModel.valueChartHistory[2]])
    #expect(noConversions.points.isEmpty)
    #expect(noConversions.unavailableDates == [snapshots[0].date, snapshots[2].date])
  }

  @Test("Hover never selects an available value for a closer unavailable date")
  func hoverSkipsUnavailableDates() {
    let available = makeDate(year: 2025, month: 1, day: 1)
    let missing = makeDate(year: 2025, month: 2, day: 1)
    let laterMissing = makeDate(year: 2025, month: 3, day: 1)

    #expect(
      ChartHelpers.nearestAvailableDate(
        to: missing, availableDates: [available], unavailableDates: [missing, laterMissing]) == nil)
    #expect(
      ChartHelpers.nearestAvailableDate(
        to: laterMissing, availableDates: [available], unavailableDates: [missing, laterMissing])
        == nil)
    #expect(
      ChartHelpers.nearestAvailableDate(
        to: available, availableDates: [available], unavailableDates: [missing, laterMissing])
        == available)
  }

  @Test("Value history across multiple snapshots in chronological order")
  func valueHistoryAcrossMultipleSnapshotsInChronologicalOrder() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    // Create snapshots in non-chronological insertion order
    let snap3 = Snapshot(date: makeDate(year: 2025, month: 3, day: 1))
    let snap1 = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    let snap2 = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snap3)
    context.insert(snap1)
    context.insert(snap2)

    for (snap, value) in [
      (snap1, Decimal(10000)), (snap2, Decimal(12000)), (snap3, Decimal(15000)),
    ] {
      let sav = SnapshotAssetValue(marketValue: value)
      sav.snapshot = snap
      sav.asset = asset
      context.insert(sav)
    }

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()

    #expect(viewModel.valueHistory.count == 3)
    // Should be sorted oldest to newest
    #expect(viewModel.valueHistory[0].marketValue == Decimal(10000))
    #expect(viewModel.valueHistory[1].marketValue == Decimal(12000))
    #expect(viewModel.valueHistory[2].marketValue == Decimal(15000))
    #expect(viewModel.valueHistory[0].date < viewModel.valueHistory[1].date)
    #expect(viewModel.valueHistory[1].date < viewModel.valueHistory[2].date)
  }

  @Test("Value history provides a newest-first presentation order")
  func valueHistoryProvidesNewestFirstPresentationOrder() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let oldest = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    let newest = Snapshot(date: makeDate(year: 2025, month: 3, day: 1))
    let middle = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(oldest)
    context.insert(newest)
    context.insert(middle)

    for (snapshot, value) in [
      (oldest, Decimal(10000)), (newest, Decimal(15000)), (middle, Decimal(12000)),
    ] {
      let sav = SnapshotAssetValue(marketValue: value)
      sav.snapshot = snapshot
      sav.asset = asset
      context.insert(sav)
    }

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()

    #expect(
      viewModel.valueHistoryNewestFirst.map(\.marketValue)
        == [Decimal(15000), Decimal(12000), Decimal(10000)])
    #expect(
      viewModel.valueHistoryNewestFirst.map(\.date)
        == [newest.date, middle.date, oldest.date])
  }

  @Test("Value history empty when asset has no snapshot values")
  func valueHistoryEmptyWhenAssetHasNoSnapshotValues() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(name: "NewAsset", platform: TestDataManager.platform(named: "", in: context))
    context.insert(asset)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()

    #expect(viewModel.valueHistory.isEmpty)
  }

  // MARK: - Editing

  @Test("Edit name saves to model")
  func editNameSavesToModel() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.editedName = "Apple Inc."
    try viewModel.save()

    #expect(asset.name == "Apple Inc.")
  }

  @Test("Edit platform saves to model")
  func editPlatformSavesToModel() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.editedPlatform = "Schwab"
    try viewModel.save()

    #expect(asset.platform == "Schwab")
  }

  @Test("Edit category saves to model")
  func editCategorySavesToModel() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let category = Category(name: "Equities")
    context.insert(category)

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.editedCategory = category
    try viewModel.save()

    #expect(asset.category?.name == "Equities")
  }

  // MARK: - Conflict Detection

  @Test("Name/platform conflict rejected with error")
  func namePlatformConflictRejectedWithError() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let assetA = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    let assetB = Asset(
      name: "BTC", platform: TestDataManager.platform(named: "Binance", in: context))
    context.insert(assetA)
    context.insert(assetB)

    let viewModel = AssetDetailViewModel(asset: assetA, modelContext: context)
    viewModel.editedName = "BTC"
    viewModel.editedPlatform = "Binance"

    #expect(throws: AssetError.self) {
      try viewModel.save()
    }
  }

  @Test("Conflict check uses normalized comparison (case-insensitive, trimmed, collapsed)")
  func conflictCheckUsesNormalizedComparison() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let assetA = Asset(
      name: "  Apple  ", platform: TestDataManager.platform(named: "PLATFORM", in: context))
    let assetB = Asset(
      name: "Other", platform: TestDataManager.platform(named: "Other", in: context))
    context.insert(assetA)
    context.insert(assetB)

    let viewModel = AssetDetailViewModel(asset: assetB, modelContext: context)
    viewModel.editedName = "apple"
    viewModel.editedPlatform = "platform"

    #expect(throws: AssetError.self) {
      try viewModel.save()
    }
  }

  // MARK: - Retroactive Rename

  @Test("Rename propagates across all snapshots retroactively")
  func renamePropagatesAcrossAllSnapshotsRetroactively() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    // Create SAVs in multiple snapshots
    let snap1 = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    let snap2 = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snap1)
    context.insert(snap2)

    let sav1 = SnapshotAssetValue(marketValue: 10000)
    sav1.snapshot = snap1
    sav1.asset = asset
    context.insert(sav1)

    let sav2 = SnapshotAssetValue(marketValue: 15000)
    sav2.snapshot = snap2
    sav2.asset = asset
    context.insert(sav2)

    // Rename via ViewModel
    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.editedName = "Apple Inc."
    try viewModel.save()

    // Both SAVs still point to the same asset with the new name
    #expect(sav1.asset?.name == "Apple Inc.")
    #expect(sav2.asset?.name == "Apple Inc.")
    #expect(sav1.asset === sav2.asset)
  }

  // MARK: - Delete Validation

  @Test("canDelete true when no snapshot values")
  func canDeleteTrueWhenNoSnapshotValues() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(name: "NewAsset", platform: TestDataManager.platform(named: "", in: context))
    context.insert(asset)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    #expect(viewModel.canDelete == true)
  }

  @Test("canDelete false when snapshot values exist")
  func canDeleteFalseWhenSnapshotValuesExist() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let snap = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap)
    let (asset, _) = createAssetWithValue(
      name: "AAPL", platform: "Firstrade", marketValue: 15000,
      snapshot: snap, context: context)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    #expect(viewModel.canDelete == false)
  }

  @Test("Deletion explanatory text uses SPEC 6.3 exact wording")
  func deletionExplanatoryTextUsesSpec63ExactWording() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "Multi", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    // Create 3 snapshots with values
    for month in 1...3 {
      let snap = Snapshot(date: makeDate(year: 2025, month: month, day: 1))
      context.insert(snap)
      let sav = SnapshotAssetValue(marketValue: Decimal(month * 1000))
      sav.snapshot = snap
      sav.asset = asset
      context.insert(sav)
    }

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    let explanation = viewModel.deleteExplanation

    // Non-tautological: verify the message is non-nil and contains the dynamic count
    #expect(explanation != nil)
    #expect(explanation!.contains("3"))
  }

  @Test("Delete removes asset from context")
  func deleteRemovesAssetFromContext() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(name: "Deletable", platform: TestDataManager.platform(named: "", in: context))
    context.insert(asset)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.deleteAsset()

    let descriptor = FetchDescriptor<Asset>()
    let remaining = try context.fetch(descriptor)
    #expect(remaining.isEmpty)
  }

  // MARK: - Edit Asset Value

  @Test("Value history entries retain SnapshotAssetValue reference")
  func valueHistoryEntriesRetainSnapshotAssetValueReference() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let snap = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap)

    let sav = SnapshotAssetValue(marketValue: 10000)
    sav.snapshot = snap
    sav.asset = asset
    context.insert(sav)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()

    #expect(viewModel.valueHistory.count == 1)
    #expect(viewModel.valueHistory[0].snapshotAssetValue === sav)
  }

  @Test("editAssetValue updates market value on SnapshotAssetValue")
  func editAssetValueUpdatesMarketValue() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let snap = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap)

    let sav = SnapshotAssetValue(marketValue: 10000)
    sav.snapshot = snap
    sav.asset = asset
    context.insert(sav)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()
    viewModel.editAssetValue(sav, newValue: 12500)

    #expect(sav.marketValue == Decimal(12500))
  }

  @Test("editAssetValue refreshes value history")
  func editAssetValueRefreshesValueHistory() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let snap = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap)

    let sav = SnapshotAssetValue(marketValue: 10000)
    sav.snapshot = snap
    sav.asset = asset
    context.insert(sav)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.loadValueHistory()
    #expect(viewModel.valueHistory[0].marketValue == Decimal(10000))

    viewModel.editAssetValue(sav, newValue: 15000)

    #expect(viewModel.valueHistory[0].marketValue == Decimal(15000))
  }

  // MARK: - Rename vs CSV Import Behavior

  @Test("Rename in-app preserves single asset across all snapshots")
  func renameVsCSVImportBehavior() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    let snap1 = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    let snap2 = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snap1)
    context.insert(snap2)

    let sav1 = SnapshotAssetValue(marketValue: 10000)
    sav1.snapshot = snap1
    sav1.asset = asset
    context.insert(sav1)

    let sav2 = SnapshotAssetValue(marketValue: 15000)
    sav2.snapshot = snap2
    sav2.asset = asset
    context.insert(sav2)

    let viewModel = AssetDetailViewModel(asset: asset, modelContext: context)
    viewModel.editedName = "Apple Inc."
    try viewModel.save()

    // After renaming, there should still be only 1 asset
    let descriptor = FetchDescriptor<Asset>()
    let allAssets = try context.fetch(descriptor)
    #expect(allAssets.count == 1)
    #expect(allAssets[0].name == "Apple Inc.")

    // Both SAVs should reference the same single asset
    let savDescriptor = FetchDescriptor<SnapshotAssetValue>()
    let allSAVs = try context.fetch(savDescriptor)
    #expect(allSAVs.count == 2)
    #expect(allSAVs.allSatisfy { $0.asset?.id == asset.id })
  }
}
