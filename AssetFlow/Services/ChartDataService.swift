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

/// Time range options for chart zoom selectors (SPEC 12).
enum ChartTimeRange: String, CaseIterable, Identifiable {
  case oneWeek = "1W"
  case oneMonth = "1M"
  case threeMonths = "3M"
  case sixMonths = "6M"
  case oneYear = "1Y"
  case threeYears = "3Y"
  case fiveYears = "5Y"
  case all = "All"

  var id: String { rawValue }

  func localizedLabel(in bundle: Bundle = .main) -> String {
    switch self {
    case .oneWeek: String(localized: "1W", bundle: bundle)
    case .oneMonth: String(localized: "1M", bundle: bundle)
    case .threeMonths: String(localized: "3M", bundle: bundle)
    case .sixMonths: String(localized: "6M", bundle: bundle)
    case .oneYear: String(localized: "1Y", bundle: bundle)
    case .threeYears: String(localized: "3Y", bundle: bundle)
    case .fiveYears: String(localized: "5Y", bundle: bundle)
    case .all: String(localized: "All", bundle: bundle)
    }
  }

  /// Returns the start date for this range relative to a reference date,
  /// or nil for `.all` (no filtering).
  func startDate(from referenceDate: Date) -> Date? {
    switch self {
    case .oneWeek:
      return Calendar.current.date(byAdding: .day, value: -7, to: referenceDate)

    case .oneMonth:
      return Calendar.current.date(byAdding: .month, value: -1, to: referenceDate)

    case .threeMonths:
      return Calendar.current.date(byAdding: .month, value: -3, to: referenceDate)

    case .sixMonths:
      return Calendar.current.date(byAdding: .month, value: -6, to: referenceDate)

    case .oneYear:
      return Calendar.current.date(byAdding: .year, value: -1, to: referenceDate)

    case .threeYears:
      return Calendar.current.date(byAdding: .year, value: -3, to: referenceDate)

    case .fiveYears:
      return Calendar.current.date(byAdding: .year, value: -5, to: referenceDate)

    case .all:
      return nil
    }
  }
}

/// Protocol for chart data types that can be filtered by date.
protocol ChartFilterable {
  var chartDate: Date { get }
}

extension DashboardDataPoint: ChartFilterable {
  var chartDate: Date { date }
}

extension CategoryValueHistoryEntry: ChartFilterable {
  var chartDate: Date { date }
}

extension CategoryAllocationHistoryEntry: ChartFilterable {
  var chartDate: Date { date }
}

extension PlatformValueHistoryEntry: ChartFilterable {
  var chartDate: Date { date }
}

/// Stateless chart data filtering and formatting service.
///
/// Filters data points by time range using the latest point's date as reference.
/// Provides abbreviated axis labels for large values (K/M/B).
enum ChartDataService {

  // MARK: - Filter

  /// Filters chart data points by time range.
  ///
  /// Uses the latest data point's date as the reference for range calculation,
  /// not `Date.now`, for consistency with the portfolio timeline.
  static func filter<T: ChartFilterable>(_ items: [T], range: ChartTimeRange) -> [T] {
    guard !items.isEmpty else { return [] }
    guard range != .all else { return items }
    guard let latestDate = items.map(\.chartDate).max(),
      let startDate = range.startDate(from: latestDate)
    else { return items }

    return items.filter { $0.chartDate >= startDate }
  }

  // MARK: - Rebase TWR

  /// Rebases cumulative TWR data points so the first point starts at 0%.
  ///
  /// Use after filtering by time range to show period-specific returns
  /// instead of inception-based values. The formula `(1 + C_i) / (1 + C_k) - 1`
  /// isolates the sub-period return from the cumulative chain.
  static func rebasedTWR(_ points: [DashboardDataPoint]) -> [DashboardDataPoint] {
    guard let base = points.first else { return [] }
    let baseFactor = 1 + base.value
    guard baseFactor != 0 else { return points }
    return points.map { point in
      DashboardDataPoint(
        date: point.date,
        value: (1 + point.value) / baseFactor - 1
      )
    }
  }

  // MARK: - Abbreviated Labels

  /// Returns an abbreviated string for large numeric values.
  ///
  /// - 3,000,000,000 → "3B"
  /// - 2,000,000 → "2M"
  /// - 5,000 → "5K"
  /// - 1,500 → "1.5K"
  /// - 500 → "500"
  static func abbreviatedLabel(for value: Double) -> String {
    let absValue = abs(value)
    let sign = value < 0 ? "-" : ""

    if absValue >= 1_000_000_000 {
      let billions = absValue / 1_000_000_000
      return sign + formatAbbreviated(billions, suffix: "B")
    } else if absValue >= 1_000_000 {
      let millions = absValue / 1_000_000
      return sign + formatAbbreviated(millions, suffix: "M")
    } else if absValue >= 1_000 {
      let thousands = absValue / 1_000
      return sign + formatAbbreviated(thousands, suffix: "K")
    } else {
      return sign + formatWhole(absValue)
    }
  }

  // MARK: - Private Helpers

  private static func formatAbbreviated(_ value: Double, suffix: String) -> String {
    let formatted = String(format: "%.1f", value)
    if formatted.hasSuffix(".0") {
      return String(formatted.dropLast(2)) + suffix
    }
    return formatted + suffix
  }

  private static func formatWhole(_ value: Double) -> String {
    if value == value.rounded(.down) {
      return "\(Int(value))"
    }
    return String(format: "%.0f", value)
  }
}
