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

@Suite("Model Resolution Lookup Tests")
@MainActor
struct ModelResolutionLookupTests {

  @Test("Selection resolves a replacement model by stable app ID")
  func selectionResolvesReplacementByStableID() {
    let oldAsset = Asset(
      name: "Old name", platform: TestDataManager.platform(named: "Old platform", in: nil))
    let restoredAsset = Asset(
      name: "Restored name", platform: TestDataManager.platform(named: "New platform", in: nil))
    let stableID = UUID()
    oldAsset.id = stableID
    restoredAsset.id = stableID

    let resolved = ModelSelectionResolver.resolve(
      oldAsset, among: [restoredAsset], id: \.id)

    #expect(resolved === restoredAsset)
  }

  @Test("Selection clears when the selected app ID is absent")
  func selectionClearsWhenIDIsAbsent() {
    let oldAsset = Asset(
      name: "Old name", platform: TestDataManager.platform(named: "Old platform", in: nil))

    let resolved = ModelSelectionResolver.resolve(
      oldAsset,
      among: [Asset(name: "Other", platform: TestDataManager.platform(named: "Other", in: nil))],
      id: \.id)

    #expect(resolved == nil)
  }

  @Test("Restored group member selection requires the restored holding to remain in the group")
  func restoredGroupMemberSelection() {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let originalGroup = AssetGroupRecord(name: "Index")
    let original = Asset(name: "VOO")
    original.assign(to: originalGroup)
    let restoredGroup = AssetGroupRecord(id: originalGroup.id, name: "Index")
    let other = AssetGroupRecord(name: "Other")
    let restored = Asset(name: "VOO")
    restored.id = original.id
    context.insert(restoredGroup)
    context.insert(other)
    context.insert(restored)

    restored.assign(to: restoredGroup)
    #expect(
      ModelSelectionResolver.resolveGroupMember(original, among: [restored], in: restoredGroup)
        === restored)

    restored.assign(to: other)
    #expect(
      ModelSelectionResolver.resolveGroupMember(original, among: [restored], in: restoredGroup)
        == nil)
    restored.assign(to: nil)
    #expect(
      ModelSelectionResolver.resolveGroupMember(original, among: [restored], in: restoredGroup)
        == nil)
    #expect(ModelSelectionResolver.resolveGroupMember(original, among: [restored], in: nil) == nil)
    withExtendedLifetime(container) {}
  }

  @Test("Asset lookup preserves normalized first-match behavior")
  func assetLookupPreservesNormalizedFirstMatch() throws {
    let container = TestDataManager.createInMemoryContainer()
    let first = Asset(
      name: "AAPL",
      platform: TestDataManager.platform(named: "Interactive Brokers", in: container.mainContext))
    let second = Asset(
      name: " aapl ",
      platform: TestDataManager.platform(named: "interactive  brokers", in: container.mainContext))
    var lookup = AssetResolutionLookup(
      assets: [first, second], platforms: [first, second].compactMap(\.platformRecord))

    #expect(lookup.asset(named: "  AAPL  ", platform: "INTERACTIVE BROKERS") === first)

    let resolved = lookup.resolve(
      name: "AAPL", platform: "Interactive Brokers", in: container.mainContext)
    #expect(resolved === first)
  }

  @Test("Asset lookup indexes newly created assets for later rows")
  func assetLookupIndexesNewAssets() throws {
    let container = TestDataManager.createInMemoryContainer()
    var lookup = AssetResolutionLookup(assets: [], platforms: [])

    let first = lookup.resolve(name: "New Fund", platform: "Fidelity", in: container.mainContext)
    let second = lookup.resolve(
      name: " new  fund ", platform: "fidelity", in: container.mainContext)

    #expect(first === second)
  }

  @Test("Category lookup reuses normalized names and assigns the next display order")
  func categoryLookupReusesAndOrdersCategories() {
    let container = TestDataManager.createInMemoryContainer()
    let existing = Category(name: "Equities")
    existing.displayOrder = 4
    container.mainContext.insert(existing)
    var lookup = CategoryResolutionLookup(categories: [existing])

    #expect(lookup.category(named: "EQUITIES") === existing)
    let reused = lookup.resolve(name: " equities ", in: container.mainContext)
    let created = lookup.resolve(name: "Crypto", in: container.mainContext)
    let reusedAgain = lookup.resolve(name: "CRYPTO", in: container.mainContext)

    #expect(reused === existing)
    #expect(created?.displayOrder == 5)
    #expect(reusedAgain === created)
  }

  @Test("Snapshot value lookup preserves identity and indexes inserted values")
  func snapshotValueLookupPreservesIdentity() {
    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Interactive Brokers", in: nil))
    let existing = SnapshotAssetValue(marketValue: 0)
    existing.asset = asset
    var lookup = SnapshotAssetValueLookup(values: [existing])

    #expect(lookup.value(forAssetNamed: " aapl ", platform: "interactive brokers") === existing)
    #expect(lookup.value(for: asset) === existing)

    let otherAsset = Asset(
      name: "VTI", platform: TestDataManager.platform(named: "Schwab", in: nil))
    let inserted = SnapshotAssetValue(marketValue: 100)
    inserted.asset = otherAsset
    lookup.register(inserted)

    #expect(lookup.value(for: otherAsset) === inserted)
  }

  @Test("Cash flow lookup is case-insensitive and trims surrounding whitespace")
  func cashFlowLookupNormalizesDescriptions() {
    let operation = CashFlowOperation(cashFlowDescription: " Salary deposit ", amount: 100)
    let lookup = CashFlowDescriptionLookup(operations: [operation])

    #expect(lookup.contains("salary deposit"))
    #expect(lookup.contains("  SALARY DEPOSIT  "))
    #expect(lookup.contains("Bonus") == false)
  }
}
