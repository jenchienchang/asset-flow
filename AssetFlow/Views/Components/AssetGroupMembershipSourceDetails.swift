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

import SwiftUI

struct AssetGroupMembershipSourceDetails: View {
  let platform: String
  let groupName: String

  var body: some View {
    ViewThatFits(in: .horizontal) {
      Text("\(platform) · Currently in \(groupName)")
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)

      VStack(alignment: .leading, spacing: 2) {
        Text("Currently in \(groupName)")
          .fontWeight(.medium)
          .fixedSize(horizontal: false, vertical: true)
        Text(platform)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }
}
