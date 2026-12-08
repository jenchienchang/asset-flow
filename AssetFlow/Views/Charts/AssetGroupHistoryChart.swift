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

import Charts
import SwiftUI

struct AssetGroupHistoryChart: View {
  private struct Point: Identifiable {
    var id: Date { date }
    let date: Date
    let value: Decimal
    let segment: Int
  }

  let entries: [AssetGroupHistoryEntry]
  let currency: String

  var body: some View {
    let chart = chartData
    if chart.points.isEmpty {
      let message: LocalizedStringKey =
        entries.isEmpty ? "No data for selected period" : "No converted values for selected period"
      Text(message)
        .foregroundStyle(.secondary)
    } else {
      SingleSeriesLineChart(
        data: chart.points,
        dateKeyPath: \.date,
        valueOf: { $0.value.doubleValue },
        seriesOf: { $0.segment },
        color: .blue,
        height: ChartConstants.standardChartHeight,
        tooltipContent: { point in
          ChartTooltipView {
            Text(point.date.settingsFormatted()).font(.caption2)
            Text(point.value.formatted(currency: currency)).font(.caption.bold())
          }
        },
        xDomain: xDomain,
        unavailableDates: chart.unavailable,
        extraContent: {
          ForEach(chart.unavailable, id: \.self) { date in
            RuleMark(x: .value("Date", date))
              .foregroundStyle(.orange.opacity(0.6))
              .lineStyle(StrokeStyle(dash: [4, 4]))
          }
        })
    }
  }

  private var xDomain: ClosedRange<Date>? {
    guard let first = entries.first?.date, let last = entries.last?.date, first < last
    else { return nil }
    return first...last
  }

  private var chartData: (points: [Point], unavailable: [Date]) {
    var points: [Point] = []
    var unavailable: [Date] = []
    var segment = 0
    for entry in entries {
      if let total = entry.total {
        points.append(Point(date: entry.date, value: total, segment: segment))
      } else {
        unavailable.append(entry.date)
        segment += 1
      }
    }
    return (points, unavailable)
  }
}
