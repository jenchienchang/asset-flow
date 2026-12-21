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

@Suite("Dashboard Refresh Tests")
@MainActor
struct DashboardRefreshTests {

  private struct TestContext {
    let container: ModelContainer
    let context: ModelContext
  }

  private func createTestContext() -> TestContext {
    let container = TestDataManager.createInMemoryContainer()
    return TestContext(container: container, context: container.mainContext)
  }

  private func createCashValue(in context: ModelContext) -> SnapshotAssetValue {
    let snapshot = Snapshot(date: Date())
    let asset = Asset(name: "Cash", platform: TestDataManager.platform(named: "Bank", in: context))
    let value = SnapshotAssetValue(marketValue: 100)
    context.insert(snapshot)
    context.insert(asset)
    context.insert(value)
    value.snapshot = snapshot
    value.asset = asset
    return value
  }

  @Test("Reopening a loaded dashboard reuses its results")
  func reopeningReusesResults() async {
    let tc = createTestContext()
    let fetcher = CountingFetcher(context: tc.context)
    let viewModel = DashboardViewModel(modelContext: tc.context, fetcher: fetcher)

    await viewModel.loadIfNeeded()
    #expect(viewModel.loadState == .loaded)
    await viewModel.loadIfNeeded()

    #expect(fetcher.count == 1)
  }

  @Test("Reopening recalculates returns across a daylight-saving time zone change")
  func reopeningAfterTimeZoneChange() async throws {
    let tc = createTestContext()
    let fetcher = CountingFetcher(context: tc.context)
    tc.context.autosaveEnabled = false
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let formatter = ISO8601DateFormatter()
    let beginDate = try #require(formatter.date(from: "2025-03-09T08:00:00Z"))
    let endDate = try #require(formatter.date(from: "2025-03-10T07:00:00Z"))

    let begin = createCashValue(in: tc.context)
    begin.snapshot?.date = beginDate
    let end = createCashValue(in: tc.context)
    end.snapshot?.date = endDate
    end.marketValue = 125

    let viewModel = DashboardViewModel(
      modelContext: tc.context, fetcher: fetcher, dateContext: { (calendar, calendar.timeZone) })
    await viewModel.loadIfNeeded()
    #expect(viewModel.returnRate(for: .oneMonth) == Decimal(string: "0.25"))
    #expect(viewModel.cumulativeTWR == Decimal(string: "0.25"))

    viewModel.pause()
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    await viewModel.loadIfNeeded()

    #expect(viewModel.returnRate(for: .oneMonth) == nil)
    #expect(viewModel.cumulativeTWR == nil)
    #expect(fetcher.count == 2)
  }

  @Test("Reopening retries a fetch that failed on the previous visit")
  func reopeningRetriesFailure() async {
    let tc = createTestContext()
    let fetcher = CountingFetcher(context: tc.context)
    fetcher.failNextFetch = true
    let viewModel = DashboardViewModel(modelContext: tc.context, fetcher: fetcher)

    await viewModel.loadIfNeeded()
    if case .failed = viewModel.loadState {
      viewModel.pause()
      await viewModel.loadIfNeeded()
      #expect(viewModel.loadState == .loaded)
      #expect(fetcher.count == 2)
    } else {
      Issue.record("Expected the first fetch to fail")
    }
  }

  @Test("Changes while Dashboard is hidden are loaded on the next visit")
  func changesWhileHidden() async {
    let tc = createTestContext()
    let fetcher = CountingFetcher(context: tc.context)
    let value = createCashValue(in: tc.context)
    let viewModel = DashboardViewModel(modelContext: tc.context, fetcher: fetcher)
    await viewModel.loadIfNeeded()
    viewModel.pause()

    value.marketValue = 200
    viewModel.requestRefresh()
    #expect(fetcher.count == 1)
    #expect(viewModel.totalPortfolioValue == 100)

    await viewModel.loadIfNeeded()
    #expect(viewModel.totalPortfolioValue == 200)
    #expect(fetcher.count == 2)
  }

  @Test("Published values keep their original currency while a refresh is pending")
  func displayCurrencyRefresh() async {
    let tc = createTestContext()
    let settings = SettingsService.createForTesting()
    settings.mainCurrency = "USD"
    _ = createCashValue(in: tc.context)
    let viewModel = DashboardViewModel(modelContext: tc.context, settingsService: settings)
    await viewModel.loadIfNeeded()

    settings.mainCurrency = "EUR"
    viewModel.requestRefresh()
    #expect(viewModel.displayCurrency == "USD")
    #expect(viewModel.totalPortfolioValue == 100)

    await viewModel.loadIfNeeded()
    #expect(viewModel.displayCurrency == "EUR")
  }

  @Test("Persisted reads use a separate context and pending edits use the shared context")
  func sourceContextSelection() async throws {
    let tc = createTestContext()
    let value = createCashValue(in: tc.context)
    try tc.context.save()
    let fetcher = CountingFetcher(context: tc.context)
    let viewModel = DashboardViewModel(
      modelContext: tc.context, fetcher: fetcher, observesStoreRevision: true)

    await viewModel.loadIfNeeded()
    #expect(viewModel.totalPortfolioValue == 100)
    let expectedSharedContextFetches = 0
    #expect(fetcher.count == expectedSharedContextFetches)

    tc.context.autosaveEnabled = false
    value.marketValue = 275
    viewModel.requestRefresh()
    await viewModel.loadIfNeeded()
    #expect(viewModel.totalPortfolioValue == 275)
    #expect(fetcher.count == 1)
  }

  @Test("An older calculation cannot overwrite a newer dashboard")
  func newerLoadWins() async {
    let tc = createTestContext()
    let value = createCashValue(in: tc.context)
    let gate = CalculationGate()
    let viewModel = DashboardViewModel(
      modelContext: tc.context,
      calculate: { input in
        let result = try await DashboardCalculator.calculate(input)
        await gate.pauseFirstCalculation()
        return result
      })

    let oldLoad = Task { await viewModel.loadData() }
    await gate.waitForFirstCalculation()
    #expect(viewModel.loadState == .loading)

    value.marketValue = 200
    await viewModel.loadData()
    #expect(viewModel.totalPortfolioValue == 200)

    await gate.resumeFirstCalculation()
    await oldLoad.value
    #expect(viewModel.totalPortfolioValue == 200)
    #expect(viewModel.loadState == .loaded)
  }

  private actor CalculationGate {
    private var didPause = false
    private var firstCalculation: CheckedContinuation<Void, Never>?
    private var waitingTest: CheckedContinuation<Void, Never>?

    func pauseFirstCalculation() async {
      guard !didPause else { return }
      didPause = true
      await withCheckedContinuation { continuation in
        firstCalculation = continuation
        waitingTest?.resume()
        waitingTest = nil
      }
    }

    func waitForFirstCalculation() async {
      guard !didPause else { return }
      await withCheckedContinuation { waitingTest = $0 }
    }

    func resumeFirstCalculation() {
      firstCalculation?.resume()
      firstCalculation = nil
    }
  }

  private final class CountingFetcher: ModelFetching {
    let context: ModelContext
    private(set) var count = 0
    var failNextFetch = false

    init(context: ModelContext) {
      self.context = context
    }

    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> [T] {
      count += 1
      if failNextFetch {
        failNextFetch = false
        throw CocoaError(.fileReadUnknown)
      }
      return try context.fetch(descriptor)
    }
  }
}
