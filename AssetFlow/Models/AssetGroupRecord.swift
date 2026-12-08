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

@Model
final class AssetGroupRecord {
  private(set) var id: UUID
  var name: String

  @Relationship(deleteRule: .nullify, inverse: \Asset.assetGroup)
  private(set) var members: [Asset]?

  var effectiveMembers: [Asset] {
    (members ?? []).filter { $0.effectiveAssetGroup?.id == id }
  }

  init(id: UUID = UUID(), name: String) {
    self.id = id
    self.name = name
    self.members = []
  }
}
