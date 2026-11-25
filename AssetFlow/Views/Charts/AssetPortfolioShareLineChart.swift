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

struct AssetPortfolioShareLineChart: View {
  @Environment(\.isAppLocked) private var isAppLocked

  let history: [AssetPortfolioShareEntry]
  @Binding var timeRange: ChartTimeRange

  var body: some View {
    if history.isEmpty {
      ChartEmptyMessage(text: "No recorded values", height: ChartConstants.standardChartHeight)
    } else {
      ChartTimeRangeSelector(selection: $timeRange)

      let visibleHistory = ChartDataService.filter(history, range: timeRange)
      let chart = AssetPortfolioShareChartData(history: visibleHistory)
      let uncalculatedDates = chart.unavailableRecordedDates

      if chart.points.isEmpty {
        ChartEmptyMessage(
          text: uncalculatedDates.isEmpty
            ? "No data for selected period" : "No portfolio shares available for selected period",
          height: ChartConstants.standardChartHeight
        )
      } else {
        shareChart(chart, history: visibleHistory)
      }

      if !uncalculatedDates.isEmpty {
        Label(
          """
          Portfolio shares are unavailable when exchange rates are missing, \
          the portfolio total is zero or negative, or the calculation exceeds the supported range.
          """,
          systemImage: "exclamationmark.triangle"
        )
        .font(.caption)
        .foregroundStyle(.secondary)

        if chart.points.isEmpty && !isAppLocked {
          VStack(alignment: .leading, spacing: 8) {
            Text("Affected snapshot dates")
              .font(.caption.bold())
              .accessibilityAddTraits(.isHeader)
            ScrollView {
              VStack(alignment: .leading, spacing: 4) {
                ForEach(uncalculatedDates, id: \.self) { date in
                  Text(date.settingsFormatted())
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: min(CGFloat(uncalculatedDates.count) * 24, 160))
          }
        }
      }
    }
  }

  private func shareChart(
    _ chart: AssetPortfolioShareChartData, history: [AssetPortfolioShareEntry]
  ) -> some View {
    let xDomain: ClosedRange<Date>? =
      if let first = history.first?.date, let last = history.last?.date, first < last {
        first...last
      } else {
        nil
      }

    return SingleSeriesLineChart(
      data: chart.points,
      dateKeyPath: \.date,
      valueOf: { $0.percentage.doubleValue },
      seriesOf: { $0.segment },
      color: .purple,
      height: ChartConstants.standardChartHeight,
      yAxisLabel: { ($0 / 100).formatted(.percent.precision(.significantDigits(1...4))) },
      tooltipContent: { point in
        ChartTooltipView {
          Text(point.date.settingsFormatted())
            .font(.caption2)
          Text(point.percentage.formattedPercentage())
            .font(.caption.bold())
        }
      },
      yDomain: { minimum, maximum in
        guard minimum == maximum else { return (minimum, maximum) }
        let padding = max(abs(minimum) * 0.1, 1)
        return (minimum - padding, maximum + padding)
      },
      xDomain: xDomain,
      unavailableDates: chart.unavailableDates,
      extraContent: {
        ForEach(chart.unavailableRecordedDates, id: \.self) { date in
          RuleMark(x: .value("Date", date))
            .foregroundStyle(.orange.opacity(0.6))
            .lineStyle(StrokeStyle(dash: [4, 4]))
        }
      }
    )
  }
}
