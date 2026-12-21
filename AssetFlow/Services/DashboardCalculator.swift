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

/// Values copied from a SwiftData context before a dashboard calculation.
nonisolated struct DashboardInput: Sendable {
  struct Snapshot: Sendable {
    let date: Date
    let holdings: [CurrencyConversionService.Holding]
    // Category keys share the holdings' indices so the conversion can be reused.
    let categories: [String]
    let cashFlows: [CurrencyConversionService.CashFlow]
    let rates: Rates?
  }

  struct Rates: Sendable {
    let baseCurrency: String
    let date: Date
    let data: Data

    func matching(_ snapshotDate: Date, timeZone: TimeZone) -> ExchangeRateValues? {
      guard ExchangeRateValues.matchesDate(date, snapshotDate, timeZone: timeZone) else {
        return nil
      }
      return ExchangeRateValues(
        baseCurrency: baseCurrency, rates: ExchangeRateValues.decode(data))
    }
  }

  struct Preferences: Equatable, Sendable {
    let displayCurrency: String
    let calendar: Calendar
    let timeZone: TimeZone
  }

  let snapshots: [Snapshot]
  let preferences: Preferences
}

nonisolated struct DashboardResults: Sendable {
  struct Snapshot: Sendable {
    let date: Date
    let assetCount: Int
    let assets: CurrencyConversionReport
    let status: CurrencyConversionStatus
    let categoryValues: [String: Decimal]
    let netCashFlow: Decimal?

    func allocations() -> [CategoryAllocationData] {
      guard let total = assets.convertedTotal, total > 0 else { return [] }
      return categoryValues.map { name, value in
        CategoryAllocationData(
          categoryName: name.isEmpty ? "Uncategorized" : name,
          value: value,
          percentage: CalculationService.categoryAllocation(categoryValue: value, totalValue: total)
        )
      }.sorted { $0.value > $1.value }
    }
  }

  struct Period: Sendable {
    let begin: Date
    let end: Date
    let growth: Decimal?
    let returnRate: Decimal?
  }

  let displayCurrency: String
  let latest: Snapshot?
  let snapshotsByDate: [Date: Snapshot]
  let dates: [Date]
  let latestAllocations: [CategoryAllocationData]
  let conversionStatus: CurrencyConversionStatus
  let conversionIssueDates: [Date]
  let assetConversionStatus: CurrencyConversionStatus
  let assetConversionIssueDates: [Date]
  let cagr: Decimal?
  let twr: [DashboardDataPoint]
  let portfolioHistory: [DashboardDataPoint]
  let categoryHistory: DashboardCategoryHistory
  let recentSnapshots: [RecentSnapshotData]
  let periods: [DashboardPeriod: Period]
}

nonisolated struct DashboardCategoryHistory: Sendable {
  enum Metric: Hashable, Sendable {
    case value
    case allocation
  }

  struct Series: Sendable {
    let categoryNames: Set<String>
    let values: [String: [DashboardDataPoint]]
  }

  let id = UUID()
  let snapshots: [DashboardResults.Snapshot]

  var isEmpty: Bool { snapshots.allSatisfy { $0.categoryValues.isEmpty } }

  @concurrent
  func series(for metric: Metric) async throws -> Series {
    var histories: [String: [DashboardDataPoint]] = [:]
    var categories: Set<String> = []
    for snapshot in snapshots {
      try Task.checkCancellation()
      categories.formUnion(snapshot.categoryValues.keys)
      let total = snapshot.assets.convertedTotal ?? 0
      guard metric == .value || total > 0 else { continue }
      for category in categories {
        let amount = snapshot.categoryValues[category, default: 0]
        let value =
          metric == .value
          ? amount
          : CalculationService.categoryAllocation(
            categoryValue: amount, totalValue: total)
        histories[category, default: []].append(
          DashboardDataPoint(date: snapshot.date, value: value))
      }
    }
    return Series(categoryNames: categories, values: histories)
  }
}

nonisolated enum DashboardCalculator {
  @concurrent
  static func calculate(_ input: DashboardInput) async throws -> DashboardResults {
    let snapshots = try await summarize(input)
    let latest = snapshots.last
    let assetStatus = CurrencyConversionStatus.merged(snapshots.map(\.assets.status))
    let portfolioHistory =
      assetStatus.isComplete
      ? snapshots.compactMap { snapshot in
        snapshot.assets.convertedTotal.map { DashboardDataPoint(date: snapshot.date, value: $0) }
      } : []
    let categoryHistory = DashboardCategoryHistory(
      snapshots: assetStatus.isComplete ? snapshots : [])
    let twr = try twrHistory(snapshots: snapshots, calendar: input.preferences.calendar)
    var periods: [DashboardPeriod: DashboardResults.Period] = [:]
    for period in DashboardPeriod.allCases {
      periods[period] = try performance(
        for: period, snapshots: snapshots, calendar: input.preferences.calendar)
    }
    return DashboardResults(
      displayCurrency: input.preferences.displayCurrency,
      latest: latest,
      snapshotsByDate: Dictionary(
        snapshots.lazy.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first }),
      dates: snapshots.map(\.date),
      latestAllocations: latest?.allocations() ?? [],
      conversionStatus: CurrencyConversionStatus.merged(snapshots.map(\.status)),
      conversionIssueDates: snapshots.filter { !$0.status.isComplete }.map(\.date),
      assetConversionStatus: assetStatus,
      assetConversionIssueDates: snapshots.filter { !$0.assets.status.isComplete }.map(\.date),
      cagr: cagr(snapshots: snapshots, calendar: input.preferences.calendar),
      twr: twr,
      portfolioHistory: portfolioHistory,
      categoryHistory: categoryHistory,
      recentSnapshots: snapshots.reversed().prefix(5).map {
        RecentSnapshotData(
          date: $0.date, totalValue: $0.assets.convertedTotal ?? 0, assetCount: $0.assetCount,
          conversionStatus: $0.assets.status, nativeCurrencyTotals: $0.assets.nativeTotals)
      },
      periods: periods
    )
  }

  private static func summarize(
    _ input: DashboardInput
  ) async throws -> [DashboardResults.Snapshot] {
    let recordCount = input.snapshots.reduce(0) { $0 + $1.holdings.count + $1.cashFlows.count }
    // Reserve worker fan-out for large histories and cap contention with interactive work.
    let workers = min(4, ProcessInfo.processInfo.activeProcessorCount, recordCount / 8_000)
    guard workers > 1, input.snapshots.count > 1 else {
      return try summarize(input.snapshots[...], input: input)
    }

    let chunkSize = (input.snapshots.count + workers - 1) / workers
    return try await withThrowingTaskGroup(of: (Int, [DashboardResults.Snapshot]).self) { group in
      for start in stride(from: 0, to: input.snapshots.count, by: chunkSize) {
        let end = min(start + chunkSize, input.snapshots.count)
        group.addTask {
          (start, try summarize(input.snapshots[start..<end], input: input))
        }
      }
      var chunks: [(Int, [DashboardResults.Snapshot])] = []
      for try await chunk in group { chunks.append(chunk) }
      return chunks.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
    }
  }

  private static func summarize(
    _ snapshots: ArraySlice<DashboardInput.Snapshot>, input: DashboardInput
  ) throws -> [DashboardResults.Snapshot] {
    try snapshots.map { snapshot in
      try Task.checkCancellation()
      return summarize(
        snapshot, displayCurrency: input.preferences.displayCurrency,
        timeZone: input.preferences.timeZone)
    }
  }

  private static func summarize(
    _ snapshot: DashboardInput.Snapshot, displayCurrency: String, timeZone: TimeZone
  ) -> DashboardResults.Snapshot {
    var decodedRate: ExchangeRateValues??
    func matchingRate() -> ExchangeRateValues? {
      if let decodedRate { return decodedRate }
      let rate = snapshot.rates?.matching(snapshot.date, timeZone: timeZone)
      decodedRate = .some(rate)
      return rate
    }
    let (assets, convertedValues) = CurrencyConversionService.assetValueConversion(
      for: snapshot.holdings, displayCurrency: displayCurrency, individualValues: .completeOnly,
      matchingRate: matchingRate
    )
    let cashFlow = CurrencyConversionService.netCashFlowReport(
      for: snapshot.cashFlows, displayCurrency: displayCurrency, matchingRate: matchingRate)
    var categoryValues: [String: Decimal] = [:]
    if assets.status.isComplete {
      for (index, category) in snapshot.categories.enumerated() {
        categoryValues[category, default: 0] += convertedValues[index] ?? 0
      }
    }
    return DashboardResults.Snapshot(
      date: snapshot.date, assetCount: snapshot.holdings.count, assets: assets,
      status: .merged([assets.status, cashFlow.status]), categoryValues: categoryValues,
      netCashFlow: cashFlow.convertedTotal)
  }

  private static func twrHistory(
    snapshots: [DashboardResults.Snapshot], calendar: Calendar
  ) throws -> [DashboardDataPoint] {
    guard snapshots.count >= 2, let first = snapshots.first else { return [] }
    var cumulative = Decimal(1)
    var points = [DashboardDataPoint(date: first.date, value: 0)]
    for (begin, end) in zip(snapshots, snapshots.dropFirst()) {
      try Task.checkCancellation()
      guard
        let result = try modifiedDietz(
          begin: begin, end: end, interval: CollectionOfOne(end), calendar: calendar
        )
      else { return [] }
      cumulative *= 1 + result
      points.append(DashboardDataPoint(date: end.date, value: cumulative - 1))
    }
    return points
  }

  private static func cagr(
    snapshots: [DashboardResults.Snapshot], calendar: Calendar
  ) -> Decimal? {
    guard snapshots.count >= 2,
      let begin = snapshots.first, let end = snapshots.last,
      let beginValue = begin.assets.convertedTotal, let endValue = end.assets.convertedTotal
    else { return nil }
    let years = Decimal(days(from: begin.date, to: end.date, calendar: calendar)) / Decimal(365.25)
    return CalculationService.cagr(beginValue: beginValue, endValue: endValue, years: years)
  }

  private static func performance(
    for period: DashboardPeriod, snapshots: [DashboardResults.Snapshot], calendar: Calendar
  ) throws -> DashboardResults.Period? {
    guard snapshots.count >= 2, let end = snapshots.last,
      let target = calendar.date(byAdding: .month, value: -period.months, to: end.date)
    else { return nil }

    // Snapshot dates arrive in ascending order. Retain the earlier one on a tie.
    var closest = 0
    var distance = Int.max
    for index in snapshots.indices.dropLast() {
      try Task.checkCancellation()
      let candidate = abs(days(from: snapshots[index].date, to: target, calendar: calendar))
      if candidate < distance {
        closest = index
        distance = candidate
      }
    }
    let begin = snapshots[closest]
    let growth = begin.assets.convertedTotal.flatMap { beginValue in
      end.assets.convertedTotal.flatMap { endValue in
        CalculationService.growthRate(beginValue: beginValue, endValue: endValue)
      }
    }
    return DashboardResults.Period(
      begin: begin.date, end: end.date, growth: growth,
      returnRate: try modifiedDietz(
        begin: begin, end: end, interval: snapshots[(closest + 1)...], calendar: calendar))
  }

  private static func modifiedDietz(
    begin: DashboardResults.Snapshot, end: DashboardResults.Snapshot,
    interval: some Sequence<DashboardResults.Snapshot>, calendar: Calendar
  ) throws -> Decimal? {
    guard begin.status.isComplete, let beginValue = begin.assets.convertedTotal,
      let endValue = end.assets.convertedTotal
    else { return nil }
    let totalDays = days(from: begin.date, to: end.date, calendar: calendar)
    guard totalDays > 0 else { return nil }

    var flows: [(amount: Decimal, daysSinceStart: Int)] = []
    for snapshot in interval {
      try Task.checkCancellation()
      guard snapshot.status.isComplete, let flow = snapshot.netCashFlow else { return nil }
      if flow != 0 {
        flows.append((flow, days(from: begin.date, to: snapshot.date, calendar: calendar)))
      }
    }
    return CalculationService.modifiedDietzReturn(
      beginValue: beginValue, endValue: endValue, cashFlows: flows, totalDays: totalDays)
  }

  private static func days(from begin: Date, to end: Date, calendar: Calendar) -> Int {
    calendar.dateComponents([.day], from: begin, to: end).day ?? 0
  }
}
