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

// MARK: - Scalar Validation Helpers

extension BackupService {

  nonisolated static func localizedBackupMessage(
    _ value: String.LocalizationValue
  ) -> String {
    String(localized: value, table: "Services")
  }

  nonisolated static func scalar(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  nonisolated static func validateArity(
    _ record: BackupCSVRecord,
    expected: Int,
    file: String,
    issues: inout [BackupValidationIssue]
  ) -> Bool {
    guard record.fields.count == expected else {
      issues.append(
        issue(
          file: file,
          record: record,
          detail: localizedBackupMessage(
            "Expected \(expected) fields but found \(record.fields.count)."
          )))
      return false
    }
    return true
  }

  nonisolated static func parseUUID(
    _ value: String,
    file: String,
    record: BackupCSVRecord,
    column: String,
    issues: inout [BackupValidationIssue]
  ) -> UUID? {
    guard let id = UUID(uuidString: scalar(value)) else {
      issues.append(
        issue(
          file: file,
          record: record,
          column: column,
          detail: localizedBackupMessage("Expected a UUID.")))
      return nil
    }
    return id
  }

  nonisolated static func parseOptionalUUID(
    _ value: String,
    file: String,
    record: BackupCSVRecord,
    column: String,
    issues: inout [BackupValidationIssue]
  ) -> UUID? {
    let trimmed = scalar(value)
    guard !trimmed.isEmpty else { return nil }
    return parseUUID(
      trimmed,
      file: file,
      record: record,
      column: column,
      issues: &issues)
  }

  nonisolated static func validateUniqueID(
    _ id: UUID,
    ids: inout Set<UUID>,
    file: String,
    record: BackupCSVRecord,
    issues: inout [BackupValidationIssue]
  ) {
    if !ids.insert(id).inserted {
      issues.append(
        issue(
          file: file,
          record: record,
          column: "id",
          detail: localizedBackupMessage(
            "Duplicate entity ID '\(id.uuidString)'.")))
    }
  }

  nonisolated static func parseDate(
    _ value: String,
    file: String,
    record: BackupCSVRecord,
    column: String,
    issues: inout [BackupValidationIssue]
  ) -> Date? {
    guard let date = strictISO8601Date(value) else {
      issues.append(
        issue(
          file: file,
          record: record,
          column: column,
          detail: localizedBackupMessage("Expected an ISO 8601 date.")))
      return nil
    }
    return date
  }

  nonisolated static func strictISO8601Date(_ value: String) -> Date? {
    let text = scalar(value)
    let bytes = Array(text.utf8)
    guard bytes.count >= 20 else { return nil }

    let digitOffsets = [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18]
    guard digitOffsets.allSatisfy({ bytes[$0].isASCIIDigit }),
      bytes[4] == 0x2D,
      bytes[7] == 0x2D,
      bytes[10] == 0x54,
      bytes[13] == 0x3A,
      bytes[16] == 0x3A
    else { return nil }

    var index = 19
    var hasFractionalSeconds = false
    if index < bytes.count, bytes[index] == 0x2E {
      hasFractionalSeconds = true
      index += 1
      let fractionStart = index
      while index < bytes.count, bytes[index].isASCIIDigit {
        index += 1
      }
      guard index > fractionStart else { return nil }
    }

    guard validateTimeZone(in: bytes, index: &index),
      index == bytes.count
    else { return nil }

    let formatter = ISO8601DateFormatter()
    if hasFractionalSeconds {
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }
    return formatter.date(from: text)
  }

  private nonisolated static func validateTimeZone(
    in bytes: [UInt8],
    index: inout Int
  ) -> Bool {
    guard index < bytes.count else { return false }
    if bytes[index] == 0x5A {
      index += 1
      return true
    }

    guard bytes[index] == 0x2B || bytes[index] == 0x2D,
      index + 6 == bytes.count,
      bytes[index + 1].isASCIIDigit,
      bytes[index + 2].isASCIIDigit,
      bytes[index + 3] == 0x3A,
      bytes[index + 4].isASCIIDigit,
      bytes[index + 5].isASCIIDigit
    else { return false }
    index += 6
    return true
  }

  nonisolated static func parseDecimal(
    _ value: String,
    file: String,
    record: BackupCSVRecord,
    column: String,
    issues: inout [BackupValidationIssue]
  ) -> Decimal? {
    guard let decimal = strictDecimal(value) else {
      issues.append(
        issue(
          file: file,
          record: record,
          column: column,
          detail: localizedBackupMessage("Expected a decimal value.")))
      return nil
    }
    return decimal
  }

  nonisolated static func strictDecimal(_ value: String) -> Decimal? {
    Decimal.parseStrict(scalar(value))
  }

  nonisolated static func issue(
    file: String,
    record: BackupCSVRecord? = nil,
    column: String? = nil,
    detail: String
  ) -> BackupValidationIssue {
    BackupValidationIssue(
      file: file,
      row: record?.row,
      column: column,
      detail: detail)
  }
}
