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
import Testing

@testable import AssetFlow

@Suite("Dashboard Calculator Tests")
@MainActor
struct DashboardCalculatorTests {
  @Test("Large histories keep snapshot order through conversion and TWR")
  func largeHistoryKeepsOrder() async throws {
    let calendar = Calendar(identifier: .gregorian)
    let start = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_735_689_600))
    let holdings = (0..<2_000).map { _ in
      CurrencyConversionService.Holding(assetID: UUID(), currency: "EUR", amount: 2)
    }
    let categories = Array(repeating: "Cash", count: holdings.count)
    let dates = try (0..<8).map {
      try #require(calendar.date(byAdding: .day, value: $0, to: start))
    }
    let snapshots = dates.map { date in
      DashboardInput.Snapshot(
        date: date, holdings: holdings, categories: categories, cashFlows: [],
        rates: .init(baseCurrency: "USD", date: date, data: Data(#"{"eur":0.5}"#.utf8))
      )
    }
    let result = try await DashboardCalculator.calculate(
      DashboardInput(
        snapshots: snapshots,
        preferences: .init(displayCurrency: "USD", calendar: calendar, timeZone: calendar.timeZone)
      ))
    let history = try await result.categoryHistory.series(for: .allocation)

    #expect(result.dates == dates)
    #expect(result.twr.map(\.date) == dates)
    #expect(result.twr.allSatisfy { $0.value == 0 })
    #expect(result.latest?.assets.convertedTotal == 8_000)
    #expect(result.recentSnapshots.map(\.date) == Array(dates.suffix(5).reversed()))
    #expect(history.values["Cash"]?.map(\.value) == Array(repeating: 100, count: dates.count))
  }
}
