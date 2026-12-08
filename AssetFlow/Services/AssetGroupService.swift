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

@MainActor
enum AssetGroupService {
  static func create(name: String, in context: ModelContext) throws -> AssetGroupRecord {
    let name = try validatedName(name, except: nil, in: context)
    let group = AssetGroupRecord(name: name)
    context.insert(group)
    return group
  }

  static func rename(_ group: AssetGroupRecord, to name: String, in context: ModelContext) throws {
    group.name = try validatedName(name, except: group.id, in: context)
  }

  private static func validatedName(
    _ name: String, except id: UUID?, in context: ModelContext
  ) throws -> String {
    let displayName = name.collapsingWhitespace
    let key = displayName.normalizedForIdentity
    guard !key.isEmpty else { throw AssetGroupNameError.empty }
    let groups = try context.fetch(FetchDescriptor<AssetGroupRecord>())
    guard !groups.contains(where: { $0.id != id && $0.name.normalizedForIdentity == key }) else {
      throw AssetGroupNameError.duplicate
    }
    return displayName
  }
}

private enum AssetGroupNameError: LocalizedError {
  case empty
  case duplicate

  var errorDescription: String? {
    switch self {
    case .empty:
      String(localized: "Enter an asset group name.", table: "Asset")

    case .duplicate:
      String(localized: "An asset group with this name already exists.", table: "Asset")
    }
  }
}
