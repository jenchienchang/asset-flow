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

import SwiftData
import SwiftUI

/// Projects store queries outside the view that owns navigation and selection state.
struct PortfolioStoreView: View {
  @Environment(\.modelContext) private var modelContext
  @Query private var querySnapshots: [Snapshot]
  @Query private var queryPlatforms: [Platform]
  @Query private var queryAssets: [Asset]
  @Query private var queryAssetGroups: [AssetGroupRecord]
  @Query private var queryCategories: [Category]
  @Query private var querySnapshotAssetValues: [SnapshotAssetValue]
  @Query private var queryCashFlowOperations: [CashFlowOperation]
  @Query private var queryExchangeRates: [ExchangeRate]

  var body: some View {
    ContentView(
      revision: modelQueryRevision,
      goalRateRequestID: goalRateRequestID,
      querySnapshots: querySnapshots,
      queryPlatforms: queryPlatforms,
      queryAssets: queryAssets,
      queryAssetGroups: queryAssetGroups,
      queryCategories: queryCategories,
      dashboardViewModel: DashboardViewModel(
        modelContext: modelContext, observesStoreRevision: true)
    )
  }

  private var goalRateRequestID: String {
    let display = SettingsService.shared.mainCurrency
    let currencies = CategoryGoalAssessmentService.requiredCurrencies(
      categories: queryCategories, displayCurrency: display
    ).sorted().joined(separator: ",")
    let snapshots = querySnapshots.map {
      "\(ObjectIdentifier($0))-\($0.date.timeIntervalSince1970)"
    }.sorted().joined(separator: ",")
    let recordedCurrencies = Set(
      queryAssets.map(\.currency) + queryCashFlowOperations.map(\.currency)
    ).sorted().joined(separator: ",")
    return "\(display)|\(currencies)|\(snapshots)|\(recordedCurrencies)"
  }

  private var modelQueryRevision: ModelQueryRevision {
    ModelQueryRevision(
      snapshots: querySnapshots,
      assets: queryAssets,
      platforms: queryPlatforms,
      categories: queryCategories,
      assetGroups: queryAssetGroups,
      snapshotAssetValues: querySnapshotAssetValues,
      cashFlowOperations: queryCashFlowOperations,
      exchangeRates: queryExchangeRates)
  }
}
