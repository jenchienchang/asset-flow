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

@Suite("Asset Group Backup Tests")
@MainActor
struct AssetGroupBackupTests {
  @Test("Export omits memberships for holdings deleted before the context saves")
  func roundTripWithPendingDeletion() async throws {
    let source = TestDataManager.createInMemoryContainer()
    let target = TestDataManager.createInMemoryContainer()
    let context = source.mainContext
    context.autosaveEnabled = false
    let settings = SettingsService.createForTesting()
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "pending-deletion.zip")
    let group = AssetGroupRecord(name: "Index")
    let deleted = Asset(name: "QQQ")
    let kept = Asset(name: "VOO")
    context.insert(group)
    context.insert(deleted)
    context.insert(kept)
    deleted.assign(to: group)
    kept.assign(to: group)
    try context.save()
    let groupID = group.id
    let keptID = kept.id

    context.delete(deleted)
    try await BackupService.exportBackup(to: url, modelContext: context, settingsService: settings)
    try await BackupService.restoreFromBackup(
      at: url, modelContext: target.mainContext, settingsService: settings)

    let assets = try target.mainContext.fetch(FetchDescriptor<Asset>())
    #expect(assets.map(\.id) == [keptID])
    #expect(assets.first?.assetGroup?.id == groupID)
  }

  @Test("Backup replaces old groups and restores empty groups and membership by UUID")
  func roundTrip() async throws {
    let source = TestDataManager.createInMemoryContainer()
    let target = TestDataManager.createInMemoryContainer()
    let settings = SettingsService.createForTesting()
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "backup.zip")
    let populated = AssetGroupRecord(name: "Index, core")
    let empty = AssetGroupRecord(name: "Empty")
    let asset = Asset(name: "VOO")
    source.mainContext.insert(populated)
    source.mainContext.insert(empty)
    source.mainContext.insert(asset)
    asset.assign(to: populated)
    try source.mainContext.save()
    target.mainContext.insert(AssetGroupRecord(name: "Old group"))
    try target.mainContext.save()

    try await BackupService.exportBackup(
      to: url, modelContext: source.mainContext,
      settingsService: settings)
    try await BackupService.restoreFromBackup(
      at: url, modelContext: target.mainContext,
      settingsService: settings)
    let groups = try target.mainContext.fetch(FetchDescriptor<AssetGroupRecord>())
    #expect(Set(groups.map(\.id)) == [populated.id, empty.id])
    #expect(groups.first(where: { $0.id == populated.id })?.name == "Index, core")
    #expect(groups.first(where: { $0.id == empty.id })?.members?.isEmpty == true)
    let restored = try #require(target.mainContext.fetch(FetchDescriptor<Asset>()).first)
    #expect(restored.id == asset.id)
    #expect(restored.assetGroup?.id == populated.id)
  }

  @Test("v6 restore removes existing groups and restores holdings ungrouped")
  func legacyRestore() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let settings = SettingsService.createForTesting()
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let asset = Asset(name: "VOO")
    let group = AssetGroupRecord(name: "Old group")
    context.insert(asset)
    context.insert(group)
    asset.assign(to: group)
    try context.save()

    let files = try await exportFiles(in: directory, context: context, settings: settings)
    let manifest = BackupManifest(
      formatVersion: 6, exportTimestamp: ISO8601DateFormatter().string(from: Date()),
      appVersion: "test")
    try JSONEncoder().encode(manifest).write(to: files.appending(path: BackupCSV.manifestFileName))
    try FileManager.default.removeItem(at: files.appending(path: BackupCSV.AssetGroups.fileName))
    try FileManager.default.removeItem(
      at: files.appending(path: BackupCSV.AssetGroupMemberships.fileName))
    let archive = directory.appending(path: "legacy.zip")
    try await BackupService.createZip(from: files, to: archive)

    try await BackupService.restoreFromBackup(
      at: archive, modelContext: context,
      settingsService: settings)
    #expect(try context.fetchCount(FetchDescriptor<AssetGroupRecord>()) == 0)
    let restored = try #require(context.fetch(FetchDescriptor<Asset>()).first)
    #expect(restored.name == "VOO")
    #expect(restored.assetGroup == nil)
  }

  @Test("Invalid membership references leave the existing group graph intact")
  func invalidMembership() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let settings = SettingsService.createForTesting()
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let asset = Asset(name: "VOO")
    let group = AssetGroupRecord(name: "Index")
    context.insert(asset)
    context.insert(group)
    asset.assign(to: group)
    try context.save()
    let groupID = group.id

    let files = try await exportFiles(in: directory, context: context, settings: settings)
    let header = BackupCSV.AssetGroupMemberships.headers.joined(separator: ",")
    let rows = "\(header)\n\(asset.id.uuidString),\(UUID().uuidString)"
    try rows.write(
      to: files.appending(path: BackupCSV.AssetGroupMemberships.fileName),
      atomically: true, encoding: .utf8)
    let archive = directory.appending(path: "invalid.zip")
    try await BackupService.createZip(from: files, to: archive)

    do {
      try await BackupService.restoreFromBackup(
        at: archive, modelContext: context,
        settingsService: settings)
      Issue.record("Expected invalid membership to fail validation")
    } catch BackupError.validationFailed(let issues) {
      #expect(issues.contains { $0.column == "groupID" })
    }
    #expect(try context.fetchCount(FetchDescriptor<AssetGroupRecord>()) == 1)
    #expect(asset.assetGroup?.id == groupID)
  }

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func exportFiles(
    in directory: URL, context: ModelContext, settings: SettingsService
  ) async throws -> URL {
    let archive = directory.appending(path: "original.zip")
    try await BackupService.exportBackup(
      to: archive, modelContext: context, settingsService: settings)
    let extracted = directory.appending(path: "extracted")
    try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
    try await BackupService.extractZip(from: archive, to: extracted)
    return try BackupService.resolveBackupRoot(at: extracted)
  }
}
