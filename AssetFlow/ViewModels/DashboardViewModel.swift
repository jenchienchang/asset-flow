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

/// Performance period for growth and return rate calculations.
nonisolated enum DashboardPeriod: CaseIterable, Sendable {
  case oneMonth
  case threeMonths
  case oneYear

  /// Number of months to look back.
  var months: Int {
    switch self {
    case .oneMonth: return 1
    case .threeMonths: return 3
    case .oneYear: return 12
    }
  }
}

/// Data point for portfolio value or TWR history charts.
nonisolated struct DashboardDataPoint: Identifiable, Sendable {
  var id: Date { date }
  let date: Date
  let value: Decimal
}

/// Data for a recent snapshot row on the dashboard.
nonisolated struct RecentSnapshotData: Sendable {
  let date: Date
  let totalValue: Decimal
  let assetCount: Int
  let conversionStatus: CurrencyConversionStatus
  let nativeCurrencyTotals: [String: Decimal]
}

/// Owns dashboard state and takes a value copy of the source data under observation.
@Observable
@MainActor
final class DashboardViewModel {
  @ObservationIgnored private let refresh = ObservedRefresh()
  @ObservationIgnored private let modelContext: ModelContext
  @ObservationIgnored private let fetcher: any ModelFetching
  @ObservationIgnored private let observesStoreRevision: Bool
  @ObservationIgnored private let settingsService: SettingsService
  @ObservationIgnored private let dateContext: () -> (calendar: Calendar, timeZone: TimeZone)
  private typealias Calculation = @Sendable (DashboardInput) async throws -> DashboardResults

  @ObservationIgnored private let calculate: Calculation
  @ObservationIgnored private var currentLoad: Task<Void, Never>?
  @ObservationIgnored private var loadPreferences: DashboardInput.Preferences?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var needsLoad = true
  @ObservationIgnored private var isVisible = false

  private enum Source {
    case sharedContext(DashboardInput)
    case persisted(ModelContainer, DashboardInput.Preferences)
  }

  private var results: DashboardResults?
  private(set) var loadState: DataLoadState = .idle

  var isEmpty: Bool {
    if case .failed = loadState { return false }
    return latestSnapshotDate == nil
  }
  var displayCurrency: String { results?.displayCurrency ?? settingsService.mainCurrency }
  var latestSnapshotDate: Date? { results?.latest?.date }
  var totalPortfolioValue: Decimal { results?.latest?.assets.convertedTotal ?? 0 }
  var assetCount: Int { results?.latest?.assetCount ?? 0 }
  var latestConversionStatus: CurrencyConversionStatus {
    results?.latest?.assets.status ?? .notNeeded
  }
  var latestNativeCurrencyTotals: [String: Decimal] { results?.latest?.assets.nativeTotals ?? [:] }
  var conversionStatus: CurrencyConversionStatus { results?.conversionStatus ?? .notNeeded }
  var conversionIssueDates: [Date] { results?.conversionIssueDates ?? [] }
  var assetConversionStatus: CurrencyConversionStatus {
    results?.assetConversionStatus ?? .notNeeded
  }
  var assetConversionIssueDates: [Date] { results?.assetConversionIssueDates ?? [] }
  var cumulativeTWR: Decimal? { results?.twr.last?.value }
  var cagr: Decimal? { results?.cagr }
  var categoryAllocations: [CategoryAllocationData] { results?.latestAllocations ?? [] }
  var portfolioValueHistory: [DashboardDataPoint] { results?.portfolioHistory ?? [] }
  var twrHistory: [DashboardDataPoint] { results?.twr ?? [] }
  var recentSnapshots: [RecentSnapshotData] { results?.recentSnapshots ?? [] }
  var snapshotDates: [Date] { results?.dates ?? [] }
  var categoryHistory: DashboardCategoryHistory? { results?.categoryHistory }

  init(
    modelContext: ModelContext,
    fetcher: (any ModelFetching)? = nil,
    settingsService: SettingsService = .shared,
    observesStoreRevision: Bool = false,
    dateContext: @escaping () -> (calendar: Calendar, timeZone: TimeZone) = {
      (.current, .current)
    },
    calculate: @escaping @Sendable (DashboardInput) async throws -> DashboardResults =
      DashboardCalculator.calculate
  ) {
    self.modelContext = modelContext
    self.observesStoreRevision = observesStoreRevision
    self.fetcher = fetcher ?? ModelContextFetcher(modelContext: modelContext)
    self.settingsService = settingsService
    self.dateContext = dateContext
    self.calculate = calculate
  }

  func loadIfNeeded() async {
    guard !Task.isCancelled else { return }
    isVisible = true
    switch loadState {
    case .idle, .failed:
      await loadData()

    case .loading, .loaded:
      if needsLoad || loadPreferences != currentPreferences {
        await loadData()
      } else {
        await currentLoad?.value
      }
    }
  }

  func loadData() async {
    isVisible = true
    await startLoad().value
  }

  func pause() {
    isVisible = false
    if currentLoad != nil {
      invalidateLoad()
    }
  }

  func requestRefresh() {
    invalidateLoad()
    guard isVisible else { return }
    refresh.request { [weak self] in
      guard let self, self.isVisible, self.needsLoad else { return }
      _ = self.startLoad()
    }
  }

  private func invalidateLoad() {
    generation &+= 1
    needsLoad = true
    currentLoad?.cancel()
    currentLoad = nil
  }

  private var currentPreferences: DashboardInput.Preferences {
    let (calendar, timeZone) = dateContext()
    return DashboardInput.Preferences(
      displayCurrency: settingsService.mainCurrency, calendar: calendar, timeZone: timeZone)
  }

  private func startLoad() -> Task<Void, Never> {
    invalidateLoad()
    needsLoad = false
    let generation = generation
    let calculate = calculate
    loadState = .loading

    let source = refresh.perform {
      Result<Source, any Error> {
        let preferences = currentPreferences
        loadPreferences = preferences
        if observesStoreRevision && !modelContext.hasChanges {
          return .persisted(modelContext.container, preferences)
        }
        let snapshots = try SnapshotSummaryService.fetchSnapshots(using: fetcher)
        return .sharedContext(
          try DashboardInput(capturing: snapshots, preferences: preferences))
      }
    } reload: { [weak self] in
      self?.requestRefresh()
    }

    let task = Task { [weak self] in
      do {
        let input: DashboardInput
        switch try source.get() {
        case .sharedContext(let captured):
          input = captured

        case .persisted(let container, let preferences):
          input = try await DashboardStoreReader.read(from: container, preferences: preferences)
        }
        try Task.checkCancellation()
        let payload = try await calculate(input)
        try Task.checkCancellation()
        guard let self, self.generation == generation else { return }
        self.results = payload
        self.loadState = .loaded
        self.currentLoad = nil
      } catch {
        guard let self, self.generation == generation, !Task.isCancelled else { return }
        if error is CancellationError {
          self.needsLoad = true
          self.loadState = self.results == nil ? .idle : .loaded
        } else {
          self.loadState = .failed(error.localizedDescription)
        }
        self.currentLoad = nil
      }
    }
    currentLoad = task
    return task
  }

  func categoryAllocations(forSnapshotDate date: Date) -> [CategoryAllocationData] {
    results?.snapshotsByDate[date]?.allocations() ?? []
  }

  func categoryAllocationConversionStatus(forSnapshotDate date: Date) -> CurrencyConversionStatus {
    results?.snapshotsByDate[date]?.assets.status ?? .notNeeded
  }

  func growthRate(for period: DashboardPeriod) -> Decimal? {
    results?.periods[period]?.growth
  }

  func returnRate(for period: DashboardPeriod) -> Decimal? {
    results?.periods[period]?.returnRate
  }

  func periodDateRange(for period: DashboardPeriod) -> (begin: Date, end: Date)? {
    guard let period = results?.periods[period] else { return nil }
    return (period.begin, period.end)
  }
}
