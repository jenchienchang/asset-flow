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

extension BackupService {
  nonisolated static func parseAssetGroups(
    groups: BackupCSVDocument?, memberships: BackupCSVDocument?, assetIDs: Set<UUID>,
    issues: inout [BackupValidationIssue]
  ) -> [BackupAssetGroupRecord] {
    let groupFile = BackupCSV.AssetGroups.fileName
    var groupIDs: Set<UUID> = []
    var names: Set<String> = []
    var groupsByID: [UUID: String] = [:]
    for record in groups?.records ?? [] {
      guard validateArity(record, expected: 2, file: groupFile, issues: &issues),
        let id = parseUUID(
          record.fields[0], file: groupFile, record: record,
          column: "id", issues: &issues)
      else { continue }
      validateUniqueID(id, ids: &groupIDs, file: groupFile, record: record, issues: &issues)
      let name = record.fields[1]
      let normalized = name.normalizedForIdentity
      guard !normalized.isEmpty, names.insert(normalized).inserted else {
        issues.append(
          issue(
            file: groupFile, record: record, column: "name",
            detail: String(
              localized: "Expected a nonempty, unique asset group name.", table: "Services")))
        continue
      }
      groupsByID[id] = name
    }

    let membershipFile = BackupCSV.AssetGroupMemberships.fileName
    var assignedAssets: Set<UUID> = []
    var memberIDs: [UUID: [UUID]] = [:]
    for record in memberships?.records ?? [] {
      guard validateArity(record, expected: 2, file: membershipFile, issues: &issues)
      else { continue }
      let assetID = parseUUID(
        record.fields[0], file: membershipFile, record: record,
        column: "assetID", issues: &issues)
      let groupID = parseUUID(
        record.fields[1], file: membershipFile, record: record,
        column: "groupID", issues: &issues)
      guard let assetID, let groupID else { continue }
      guard assetIDs.contains(assetID), assignedAssets.insert(assetID).inserted else {
        issues.append(
          issue(
            file: membershipFile, record: record, column: "assetID",
            detail: String(
              localized: "Expected an existing asset with one group membership.", table: "Services")
          ))
        continue
      }
      guard groupIDs.contains(groupID) else {
        issues.append(
          issue(
            file: membershipFile, record: record, column: "groupID",
            detail: String(localized: "Asset group ID was not found.", table: "Services")))
        continue
      }
      memberIDs[groupID, default: []].append(assetID)
    }
    return groupsByID.map { id, name in
      BackupAssetGroupRecord(id: id, name: name, memberIDs: memberIDs[id] ?? [])
    }
  }
}
