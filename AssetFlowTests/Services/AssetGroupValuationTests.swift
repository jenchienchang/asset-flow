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
import Testing

@testable import AssetFlow

@Suite("Asset Group Valuation Tests")
@MainActor
struct AssetGroupValuationTests {
  @Test("Pending balance deletions agree in the group list and detail before autosave")
  func pendingBalanceDeletion() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    context.autosaveEnabled = false
    let fetcher = ModelContextFetcher(modelContext: context)
    let group = AssetGroupRecord(name: "Index")
    let first = Snapshot(date: Date(timeIntervalSince1970: 86_400))
    let second = Snapshot(date: first.date.addingTimeInterval(86_400))
    let latest = Snapshot(date: second.date.addingTimeInterval(86_400))
    for snapshot in [first, second, latest] { context.insert(snapshot) }
    context.insert(group)
    let member = addAsset(in: group, context: context)
    record(20, for: member, in: first, context: context)
    try context.save()
    record(30, for: member, in: second, context: context)
    try context.save()

    let firstBalance = try #require(first.assetValues?.first)
    let secondBalance = try #require(second.assetValues?.first)
    SnapshotDetailViewModel(snapshot: first, modelContext: context).removeAsset(firstBalance)

    #expect(
      try AssetGroupValuation.latest(of: group, in: latest, displayCurrency: "USD", using: fetcher)
        == .value(0))
    #expect(AssetGroupValuation.latest(of: group, in: latest, displayCurrency: "USD") == .value(0))
    #expect(AssetGroupValuation.latest(of: group, in: first, displayCurrency: "USD") == .noHistory)
    #expect(
      AssetGroupValuation.history(of: group, in: [first, second, latest], displayCurrency: "USD")
        .map(\.total) == [0, 30, 0])

    context.delete(secondBalance)
    #expect(
      try AssetGroupValuation.latest(of: group, in: latest, displayCurrency: "USD", using: fetcher)
        == .noHistory)
    #expect(AssetGroupValuation.latest(of: group, in: latest, displayCurrency: "USD") == .noHistory)
    #expect(
      AssetGroupValuation.history(of: group, in: [first, second, latest], displayCurrency: "USD")
        .isEmpty)
  }

  @Test("Changing the chart range only filters the last calculated group history")
  func chartRangeUsesCachedHistory() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let group = AssetGroupRecord(name: "Index")
    let first = Snapshot(date: Date(timeIntervalSince1970: 86_400))
    let latest = Snapshot(date: first.date.addingTimeInterval(31 * 86_400))
    context.insert(first)
    context.insert(latest)
    context.insert(group)
    let member = addAsset(in: group, context: context)
    record(20, for: member, in: first, context: context)
    record(30, for: member, in: latest, context: context)
    let latestBalance = try #require(latest.assetValues?.first)
    let history = AssetGroupHistoryViewModel()
    history.load(group: group, snapshots: [first, latest], displayCurrency: "USD")

    #expect(history.chartEntries(in: .all).map(\.total) == [20, 30])
    latestBalance.marketValue = 40
    #expect(history.chartEntries(in: .oneWeek).map(\.total) == [30])
    #expect(history.entries.map(\.total) == [20, 30])

    for _ in 0..<100 where history.entries.last?.total != 40 { await Task.yield() }
    #expect(history.chartEntries(in: .oneWeek).map(\.total) == [40])
    #expect(history.entries.map(\.total) == [20, 40])
    withExtendedLifetime(container) {}
  }

  @Test("Latest group valuation only queries history when the snapshot omits all members")
  func latestUsesBoundedHistoryLookup() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let fetcher = HistoryFetchSpy(context: context)
    let group = AssetGroupRecord(name: "Index")
    let current = Snapshot(date: Date())
    let earlier = Snapshot(date: current.date.addingTimeInterval(-86_400))
    let omitted = Snapshot(date: current.date.addingTimeInterval(86_400))
    context.insert(group)
    context.insert(current)
    context.insert(earlier)
    context.insert(omitted)
    let member = addAsset(in: group, context: context)
    let unrelated = addAsset(currency: "EUR", context: context)
    record(0, for: member, in: current, context: context)
    record(1, for: unrelated, in: earlier, context: context)
    try context.save()

    #expect(
      try AssetGroupValuation.latest(of: group, in: current, displayCurrency: "USD", using: fetcher)
        == .value(0))
    #expect(fetcher.historyLimits.isEmpty)
    member.currency = "EUR"
    #expect(
      try AssetGroupValuation.latest(of: group, in: current, displayCurrency: "USD", using: fetcher)
        == .unavailable)
    #expect(fetcher.historyLimits.isEmpty)
    #expect(
      try AssetGroupValuation.latest(of: group, in: earlier, displayCurrency: "USD", using: fetcher)
        == .noHistory)
    #expect(
      try AssetGroupValuation.latest(of: group, in: omitted, displayCurrency: "USD", using: fetcher)
        == .value(0))
    #expect(fetcher.historyLimits == [1, 1])
  }

  private final class HistoryFetchSpy: ModelFetching {
    let context: ModelContext
    var historyLimits: [Int?] = []

    init(context: ModelContext) {
      self.context = context
    }

    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> [T] {
      if T.self == SnapshotAssetValue.self {
        historyLimits.append(descriptor.fetchLimit)
      }
      return try context.fetch(descriptor)
    }
  }

  @Test("Only group members contribute and rates belong to the snapshot date")
  func valuesAndContributions() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let group = AssetGroupRecord(name: "S&P 500")
    let latest = Snapshot(date: Date())
    let earlier = Snapshot(date: latest.date.addingTimeInterval(-172_800))
    context.insert(group)
    context.insert(latest)
    context.insert(earlier)
    let usd = addAsset(in: group, context: context)
    let eur = addAsset(currency: "EUR", in: group, context: context)
    let gbp = addAsset(currency: "GBP", in: group, context: context)
    let nonmember = addAsset(currency: "JPY", context: context)
    record(400, for: usd, in: latest, context: context)
    record(700, for: eur, in: latest, context: context)
    record(500, for: gbp, in: latest, context: context)
    record(75, for: nonmember, in: latest, context: context)
    record(700, for: eur, in: earlier, context: context)
    try attachRates(["eur": 2, "gbp": 2], to: latest, context: context)
    try attachRates(["eur": 4], to: earlier, context: context)

    let latestValue = AssetGroupValuation.value(of: group, in: latest, displayCurrency: "USD")
    #expect(latestValue.total == 1_000)
    #expect(latestValue.members[eur.id] == .recorded(350))
    #expect(latestValue.members[nonmember.id] == nil)
    #expect(latestValue.contribution(for: usd.id) == 40)
    #expect(latestValue.contribution(for: eur.id) == 35)
    #expect(latestValue.contribution(for: gbp.id) == 25)

    let earlierValue = AssetGroupValuation.value(of: group, in: earlier, displayCurrency: "USD")
    #expect(earlierValue.total == 175)
    #expect(earlierValue.members[usd.id] == .omitted)
    #expect(earlierValue.contribution(for: usd.id) == 0)

    let other = AssetGroupRecord(name: "Other")
    context.insert(other)
    eur.assign(to: other)
    #expect(AssetGroupValuation.value(of: group, in: earlier, displayCurrency: "USD").total == 0)
    #expect(AssetGroupValuation.value(of: other, in: earlier, displayCurrency: "USD").total == 175)
    #expect(AssetGroupValuation.value(of: group, in: latest, displayCurrency: "USD").total == 650)
    #expect(AssetGroupValuation.value(of: other, in: latest, displayCurrency: "USD").total == 350)
  }

  @Test("Omitted balances and explicit zeros stay distinct, and zero totals have no percentages")
  func zeroAndOmittedMembers() {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let group = AssetGroupRecord(name: "S&P 500")
    let snapshot = Snapshot(date: Date())
    context.insert(group)
    context.insert(snapshot)
    let omitted = addAsset(currency: "EUR", in: group, context: context)
    let explicitZero = addAsset(in: group, context: context)
    record(0, for: explicitZero, in: snapshot, context: context)

    let value = AssetGroupValuation.value(of: group, in: snapshot, displayCurrency: "USD")
    #expect(value.total == 0)
    #expect(value.members[omitted.id] == .omitted)
    #expect(value.members[explicitZero.id] == .recorded(0))
    #expect(value.contribution(for: omitted.id) == nil)
    #expect(value.contribution(for: explicitZero.id) == nil)
  }

  @Test("A missing member rate makes the total and all contributions unavailable")
  func missingMemberRate() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let group = AssetGroupRecord(name: "S&P 500")
    let snapshot = Snapshot(date: Date())
    context.insert(group)
    context.insert(snapshot)
    let usd = addAsset(in: group, context: context)
    let eur = addAsset(currency: "EUR", in: group, context: context)
    record(400, for: usd, in: snapshot, context: context)
    record(700, for: eur, in: snapshot, context: context)

    let missing = AssetGroupValuation.value(of: group, in: snapshot, displayCurrency: "USD")
    #expect(missing.total == nil)
    #expect(missing.members[usd.id] == .recorded(400))
    #expect(missing.members[eur.id] == .unavailable)
    #expect(missing.contribution(for: usd.id) == nil)
    #expect(missing.contribution(for: eur.id) == nil)

    try attachRates(["usd": 2], to: snapshot, baseCurrency: "eur", context: context)
    let wrongBase = AssetGroupValuation.value(of: group, in: snapshot, displayCurrency: "USD")
    #expect(wrongBase.total == nil)

    let earlier = snapshot.date.addingTimeInterval(-172_800)
    try attachRates(["eur": 2], to: snapshot, rateDate: earlier, context: context)
    let wrongDate = AssetGroupValuation.value(of: group, in: snapshot, displayCurrency: "USD")
    #expect(wrongDate.total == nil)
  }

  @Test("Group history includes omissions before and after the first recorded value")
  func latestAndHistory() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let empty = AssetGroupRecord(name: "Empty")
    let group = AssetGroupRecord(name: "Index")
    let latest = Snapshot(date: Date())
    let earlier = Snapshot(date: latest.date.addingTimeInterval(-172_800))
    let before = Snapshot(date: earlier.date.addingTimeInterval(-172_800))
    context.insert(empty)
    context.insert(group)
    context.insert(latest)
    context.insert(earlier)
    context.insert(before)
    let asset = addAsset(in: group, context: context)
    let snapshots = [latest, before, earlier]

    #expect(AssetGroupValuation.latest(of: empty, in: latest, displayCurrency: "USD") == .empty)
    #expect(AssetGroupValuation.latest(of: group, in: latest, displayCurrency: "USD") == .noHistory)
    #expect(AssetGroupValuation.history(of: group, in: snapshots, displayCurrency: "USD").isEmpty)
    record(50, for: asset, in: earlier, context: context)
    #expect(AssetGroupValuation.latest(of: group, in: latest, displayCurrency: "USD") == .value(0))
    let history = AssetGroupValuation.history(of: group, in: snapshots, displayCurrency: "USD")
    #expect(history.map(\.date) == [before.date, earlier.date, latest.date])
    #expect(history.map(\.total) == [0, 50, 0])

    let earliest = Asset(name: "Earlier holding")
    context.insert(earliest)
    earliest.assign(to: group)
    record(25, for: earliest, in: before, context: context)
    let original = AssetGroupValuation.history(of: group, in: snapshots, displayCurrency: "USD")
    #expect(original.map(\.total) == [25, 50, 0])
    earliest.assign(to: empty)
    let updated = AssetGroupValuation.history(of: group, in: snapshots, displayCurrency: "USD")
    #expect(updated.map(\.date) == original.map(\.date))
    #expect(updated.map(\.total) == [0, 50, 0])
  }

  private func addAsset(
    currency: String = "", in group: AssetGroupRecord? = nil, context: ModelContext
  ) -> Asset {
    let asset = Asset(name: currency.isEmpty ? "USD holding" : "\(currency) holding")
    asset.currency = currency
    context.insert(asset)
    asset.assign(to: group)
    return asset
  }

  private func record(
    _ amount: Decimal, for asset: Asset, in snapshot: Snapshot, context: ModelContext
  ) {
    let value = SnapshotAssetValue(marketValue: amount)
    context.insert(value)
    value.asset = asset
    value.snapshot = snapshot
  }

  private func attachRates(
    _ rates: [String: Decimal], to snapshot: Snapshot, baseCurrency: String = "usd",
    rateDate: Date? = nil, context: ModelContext
  ) throws {
    let rate = ExchangeRate(
      baseCurrency: baseCurrency, ratesJSON: try JSONEncoder().encode(rates),
      fetchDate: rateDate ?? snapshot.date)
    context.insert(rate)
    rate.snapshot = snapshot
  }
}
