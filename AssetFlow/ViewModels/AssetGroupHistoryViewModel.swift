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

import Observation

@MainActor
@Observable
final class AssetGroupHistoryViewModel {
  private(set) var entries: [AssetGroupHistoryEntry] = []
  @ObservationIgnored private let refresh = ObservedRefresh()

  func load(group: AssetGroupRecord, snapshots: [Snapshot], displayCurrency: String) {
    refresh.perform {
      let history = AssetGroupValuation.history(
        of: group, in: snapshots, displayCurrency: displayCurrency)
      refresh.publish { self.entries = history }
    } reload: { [weak self] in
      self?.load(group: group, snapshots: snapshots, displayCurrency: displayCurrency)
    }
  }

  func requestRefresh(group: AssetGroupRecord, snapshots: [Snapshot], displayCurrency: String) {
    refresh.request { [weak self] in
      self?.load(group: group, snapshots: snapshots, displayCurrency: displayCurrency)
    }
  }

  func chartEntries(in range: ChartTimeRange) -> [AssetGroupHistoryEntry] {
    ChartDataService.filter(entries, range: range)
  }
}
