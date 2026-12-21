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

import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AssetFlow

@Suite("Category History Presentation Tests")
@MainActor
struct CategoryHistoryPresentationTests {
  @Test("Switching metrics keeps the plotted series until the requested series is ready")
  func pendingMetricKeepsPlot() {
    let historyID = UUID()
    var presentation = CategoryHistoryPresentation()
    presentation.show(series(250), for: .value, historyID: historyID)

    presentation.select(.allocation)
    #expect(presentation.needsSeries(for: historyID))
    #expect(presentation.plot(for: historyID)?.metric == .value)
    #expect(presentation.plot(for: historyID)?.series.values["Equities"]?.first?.value == 250)

    presentation.show(series(75), for: .allocation, historyID: historyID)
    #expect(presentation.plot(for: historyID)?.metric == .allocation)
    #expect(presentation.plot(for: historyID)?.series.values["Equities"]?.first?.value == 75)

    presentation.select(.value)
    #expect(!presentation.needsSeries(for: historyID))
    #expect(presentation.plot(for: historyID)?.metric == .value)
  }

  @Test("A late result or new history never displays the wrong series")
  func supersededSeries() {
    let historyID = UUID()
    var presentation = CategoryHistoryPresentation()
    presentation.show(series(250), for: .value, historyID: historyID)
    presentation.select(.allocation)
    presentation.select(.value)
    presentation.show(series(75), for: .allocation, historyID: historyID)

    #expect(presentation.plot(for: historyID)?.metric == .value)
    let newHistoryID = UUID()
    #expect(presentation.plot(for: newHistoryID) == nil)
    #expect(presentation.needsSeries(for: newHistoryID))

    presentation.show(series(300), for: .value, historyID: newHistoryID)
    #expect(presentation.plot(for: historyID) == nil)
    #expect(presentation.plot(for: newHistoryID)?.series.values["Equities"]?.first?.value == 300)
  }

  @Test("Legend labels reserve the same space with and without data")
  func legendLabelSize() {
    let withData = NSHostingView(
      rootView: CategoryHistoryLegendLabel(
        name: "Equities", color: .blue, isDisabled: false, noData: false))
    let withoutData = NSHostingView(
      rootView: CategoryHistoryLegendLabel(
        name: "Equities", color: .blue, isDisabled: false, noData: true))
    let labeled = NSHostingView(
      rootView: HStack(spacing: 4) {
        Circle().frame(width: 8, height: 8)
        Text(verbatim: "Equities").font(.caption2)
        Text("(no data)").font(.caption2)
      })

    #expect(withData.fittingSize == labeled.fittingSize)
    #expect(withoutData.fittingSize == labeled.fittingSize)
  }

  private func series(_ value: Decimal) -> DashboardCategoryHistory.Series {
    DashboardCategoryHistory.Series(
      categoryNames: ["Equities"],
      values: ["Equities": [DashboardDataPoint(date: .distantPast, value: value)]])
  }
}
