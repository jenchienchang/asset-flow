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

@Suite("Asset Group Localization Tests")
@MainActor
struct AssetGroupLocalizationTests {
  @Test("Asset group tooltips use the localized help overload")
  func tooltipOverloads() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let views = root.appending(path: "AssetFlow/Views")
    for (file, key) in [
      ("AssetListView.swift", "New Asset Group"),
      ("AssetListView.swift", "Hide Grouped Assets"),
      ("AssetListView.swift", "Group assets by platform or category"),
      ("AssetListView.swift", "Hide Stale Assets"),
      ("AssetGroupDetailView.swift", "Remove from Group"),
    ] {
      let source = try String(contentsOf: views.appending(path: file), encoding: .utf8)
      #expect(source.contains(#".helpWhenUnlocked(LocalizedStringKey("\#(key)"))"#))
    }
    let selector = try String(
      contentsOf: views.appending(path: "Charts/ChartTimeRangeSelector.swift"), encoding: .utf8)
    #expect(
      selector.contains(#".helpWhenUnlocked(LocalizedStringKey("Show \(label) time range"))"#))
  }

  @Test("Asset group controls, states, and errors are present in the compiled zh-Hant bundle")
  func compiledStrings() throws {
    let bundle = try traditionalChineseBundle()
    let keys: [String: [String]] = [
      "Localizable": [
        "Asset Groups", "New Asset Group", "Hide Grouped Assets", "Rename Asset Group",
        "Cannot Create Asset Group", "Cannot Rename Asset Group", "Delete Asset Group?",
        "Your holdings and their snapshot history will be kept.", "Edit Group",
        "Members", "Add or Move Holdings", "Remove from Group", "Back to Asset Group",
        "Holding action", "Add Holdings", "Move Holdings", "No ungrouped holdings",
        "No holdings in other groups",
        "Removing a holding recalculates this group’s full history.",
        "Adding a holding recalculates this group’s full history.",
        "Moving a holding recalculates both groups’ full histories.",
        "No members", "No recorded values", "Not recorded", "Unavailable", "Latest Value",
        "Contribution", "Value History", "Market Value", "No data for selected period",
        "No converted values for selected period", "%@ of portfolio", "Date", "Value", "Segment",
        "Group assets by platform or category", "Hide Stale Assets", "Show values converted to %@",
      ],
      "Asset": [
        "(No Platform)", "Enter an asset group name.",
        "An asset group with this name already exists.",
      ],
      "Services": [
        "Asset group ID was not found.", "Expected an existing asset with one group membership.",
        "Expected a nonempty, unique asset group name.",
        "Validated asset group member was not available during insertion.",
      ],
    ]
    for (table, values) in keys {
      for key in values {
        let translated = bundle.localizedString(forKey: key, value: nil, table: table)
        #expect(translated != key, "\(table): \(key)")
      }
    }
  }

  @Test("The move picker identifies the current group in Traditional Chinese")
  func currentGroupLabel() throws {
    let bundle = try traditionalChineseBundle()
    let group = "S&P 500"
    let platform = "Broker A"
    let subtitle = String(localized: "\(platform) · Currently in \(group)", bundle: bundle)
    #expect(subtitle == "Broker A · 目前屬於 S&P 500")
    #expect(String(localized: "Currently in \(group)", bundle: bundle) == "目前屬於 S&P 500")
  }

  @Test("Chart range labels and tooltips use Traditional Chinese")
  func chartRanges() throws {
    let bundle = try traditionalChineseBundle()
    let ranges = ChartTimeRange.allCases.map { $0.localizedLabel(in: bundle) }
    #expect(ranges == ["1週", "1個月", "3個月", "6個月", "1年", "3年", "5年", "全部"])
    let all = try #require(ranges.last)
    #expect(String(localized: "Show \(all) time range", bundle: bundle) == "顯示範圍：全部")
  }

  private func traditionalChineseBundle() throws -> Bundle {
    let path = try #require(Bundle.main.path(forResource: "zh-Hant", ofType: "lproj"))
    return try #require(Bundle(path: path))
  }
}
