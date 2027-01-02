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

import AppKit
import SwiftUI

/// Keeps a mapping draft alive while its native sheet is hidden for app lock.
struct CSVMappingSheetPresentation<SheetContent: View>: ViewModifier {
  @AppLocked private var isAppLocked
  let isPresented: Binding<Bool>
  var onDismiss: () -> Void = {}
  @ViewBuilder var sheetContent: () -> SheetContent

  func body(content: Content) -> some View {
    let unlockedPresentation = LockedPresentationPolicy.suspend.binding(
      for: isPresented,
      isLocked: { isAppLocked },
      onDismiss: onDismiss)
    content.sheet(isPresented: unlockedPresentation) {
      CSVMappingSheetContent(isPresented: isPresented, content: sheetContent)
    }
  }
}

private struct CSVMappingSheetContent<Content: View>: View {
  @AppLocked private var isAppLocked
  let isPresented: Binding<Bool>
  @ViewBuilder var content: () -> Content

  var body: some View {
    if !isAppLocked && isPresented.wrappedValue {
      content()
    } else {
      Color(nsColor: .windowBackgroundColor)
        .accessibilityHidden(true)
    }
  }
}

@Observable
final class CSVColumnMappingEdits {
  var assignments: [CanonicalColumn?]?
  var remember: Bool?
}

/// Sizing for the scrollable mapping table.
enum ColumnMappingPreviewLayout {
  nonisolated static let cellHorizontalPadding: CGFloat = 8
  nonisolated static let cellVerticalPadding: CGFloat = 2
  nonisolated static let headerVerticalPadding: CGFloat = 4
  nonisolated static let textMeasurementClearance: CGFloat = 8
  static let dataRowHeight: CGFloat = 24
  static let pickerRowHeight: CGFloat = 36
  static let dividerHeight: CGFloat = 1

  static func dataRowBackgroundColor(
    at rowIndex: Int, showsAlternatingRowBackgrounds: Bool
  ) -> NSColor? {
    guard showsAlternatingRowBackgrounds && !rowIndex.isMultiple(of: 2) else { return nil }
    // Plain rows inherit the sheet surface; the palette's first color is darker there.
    return NSColor.alternatingContentBackgroundColors.dropFirst().first
  }

  nonisolated static func displayValue(_ value: String) -> String {
    guard value.rangeOfCharacter(from: .newlines) != nil else { return value }

    var displayed = String()
    displayed.reserveCapacity(value.utf8.count)
    var previousWasCarriageReturn = false
    for scalar in value.unicodeScalars {
      if scalar.value == 13 {
        displayed.append(" ↵ ")
        previousWasCarriageReturn = true
      } else if scalar.value == 10 && previousWasCarriageReturn {
        previousWasCarriageReturn = false
      } else if CharacterSet.newlines.contains(scalar) {
        displayed.append(" ↵ ")
        previousWasCarriageReturn = false
      } else {
        displayed.unicodeScalars.append(scalar)
        previousWasCarriageReturn = false
      }
    }
    return displayed
  }

  nonisolated static func columnWidths(
    headers: [String],
    rows: [SpreadsheetFields]
  ) throws -> [CGFloat] {
    let captionFont = NSFont.preferredFont(forTextStyle: .caption1)
    let headerFont = NSFont.systemFont(ofSize: captionFont.pointSize, weight: .semibold)
    let captionAttributes: [NSAttributedString.Key: Any] = [.font: captionFont]
    let headerAttributes: [NSAttributedString.Key: Any] = [.font: headerFont]
    let cellInsets = 2 * cellHorizontalPadding + textMeasurementClearance

    var widths = headers.map { header in
      ceil((displayValue(header) as NSString).size(withAttributes: headerAttributes).width)
        + cellInsets
    }

    for (rowIndex, row) in rows.enumerated() {
      if rowIndex.isMultiple(of: 256) {
        try Task.checkCancellation()
      }
      row.forEachStoredValue { columnIndex, value in
        guard widths.indices.contains(columnIndex) else { return }
        let text = displayValue(value)
        let textWidth = ceil((text as NSString).size(withAttributes: captionAttributes).width)
        widths[columnIndex] = max(widths[columnIndex], textWidth + cellInsets)
      }
    }
    return widths
  }

  static func fittedColumnWidths(
    textWidths: [CGFloat], pickerWidths: [Int: CGFloat]
  ) -> [CGFloat] {
    guard !textWidths.isEmpty,
      textWidths.indices.allSatisfy({ pickerWidths[$0] != nil })
    else { return [] }
    return textWidths.enumerated().map { index, textWidth in
      max(textWidth, pickerWidths[index] ?? textWidth)
    }
  }

  static func pickerWidthsExceedingPrepared(
    preparedWidths: [CGFloat], measuredWidths: [Int: CGFloat]
  ) -> [Int: CGFloat] {
    measuredWidths.filter { index, width in
      preparedWidths.indices.contains(index) && width > preparedWidths[index]
    }
  }

  /// Finishes text and picker sizing within the existing CSV loading task.
  @MainActor
  static func prepareColumnWidths(
    headers: [String],
    rows: [SpreadsheetFields],
    schema: CSVColumnSchema,
    initialMapping: [CanonicalColumn: Int]
  ) async throws -> [CGFloat] {
    let measurement = Task.detached(priority: .userInitiated) {
      try columnWidths(headers: headers, rows: rows)
    }
    let textWidths = try await withTaskCancellationHandler {
      try await measurement.value
    } onCancel: {
      measurement.cancel()
    }
    try Task.checkCancellation()

    var assignments = [CanonicalColumn?](repeating: nil, count: headers.count)
    let platformFilterColumn = schema.platformFilterColumn(in: headers)
    for (column, index) in initialMapping
    where assignments.indices.contains(index) && index != platformFilterColumn {
      assignments[index] = column
    }
    var pickerWidths: [Int: CGFloat] = [:]
    var measuredSelections: [CanonicalColumn?: CGFloat] = [:]
    for index in headers.indices {
      if index.isMultiple(of: 256) {
        try Task.checkCancellation()
      }
      if index == platformFilterColumn {
        pickerWidths[index] = NSHostingView(rootView: PlatformFilterColumnCell()).fittingSize.width
        continue
      }
      let selection = assignments[index]
      if let measured = measuredSelections[selection] {
        pickerWidths[index] = measured
      } else {
        let cell = ColumnMappingPickerCell(
          schema: schema,
          selection: .constant(selection),
          isDuplicate: false)
        let measured = NSHostingView(rootView: cell).fittingSize.width
        measuredSelections[selection] = measured
        pickerWidths[index] = measured
      }
    }
    return fittedColumnWidths(textWidths: textWidths, pickerWidths: pickerWidths)
  }

  static func maxSheetWidth(parentWidth: CGFloat) -> CGFloat {
    max(1, parentWidth - 32)
  }

  static func columnOffsets(for widths: [CGFloat]) -> [CGFloat] {
    var offsets: [CGFloat] = [0]
    offsets.reserveCapacity(widths.count + 1)
    var offset: CGFloat = 0
    for width in widths {
      offset += width
      offsets.append(offset)
    }
    return offsets
  }
}

struct ColumnMappingPreviewDataRow: View {
  let values: SpreadsheetFields
  let columnWidths: [CGFloat]
  var columnOffsets: [CGFloat]?

  var body: some View {
    switch values {
    case .dense:
      HStack(spacing: 0) {
        ForEach(columnWidths.indices, id: \.self) { column in
          cell(values[column], width: columnWidths[column])
        }
      }

    case .sparse(let populated):
      let offsets = columnOffsets ?? ColumnMappingPreviewLayout.columnOffsets(for: columnWidths)
      let columns = populated.keys.filter { columnWidths.indices.contains($0) }.sorted()
      HStack(spacing: 0) {
        if columns.count < columnWidths.count {
          cell("", width: 0).hidden()
        }
        ForEach(columns.indices, id: \.self) { index in
          let column = columns[index]
          let previousEnd = index == 0 ? 0 : offsets[columns[index - 1] + 1]
          let gap = offsets[column] - previousEnd
          if gap > 0 { Color.clear.frame(width: gap, height: 0) }
          cell(values[column], width: columnWidths[column])
        }
      }
      .frame(width: offsets.last, alignment: .leading)
    }
  }

  private func cell(_ value: String, width: CGFloat) -> some View {
    Text(ColumnMappingPreviewLayout.displayValue(value))
      .font(.caption)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .helpWhenUnlocked(value)
      .fixedSize(horizontal: true, vertical: false)
      .padding(.horizontal, ColumnMappingPreviewLayout.cellHorizontalPadding)
      .padding(.vertical, ColumnMappingPreviewLayout.cellVerticalPadding)
      .frame(width: width, alignment: .leading)
  }
}

struct ColumnMappingPreviewScrollView<Content: View>: View {
  let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    ScrollView([.horizontal, .vertical]) {
      content
    }
  }
}

private struct PlatformFilterColumnCell: View {
  var body: some View {
    Text("Used to filter rows", tableName: "Import")
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: true, vertical: false)
      .padding(.horizontal, ColumnMappingPreviewLayout.cellHorizontalPadding)
      .accessibilityLabel(Text("Platform column, used to filter rows", tableName: "Import"))
  }
}

private struct ColumnMappingPickerCell: View {
  let schema: CSVColumnSchema
  @Binding var selection: CanonicalColumn?
  let isDuplicate: Bool
  var accessibilityLabel = ""

  var body: some View {
    Picker("", selection: $selection) {
      Text(String(localized: "— Skip —", table: "Import"))
        .tag(CanonicalColumn?.none)

      ForEach(schema.allColumns) { column in
        Text(LocalizedStringKey(column.rawValue))
          .tag(CanonicalColumn?.some(column))
      }
    }
    .labelsHidden()
    .accessibilityLabel(Text(verbatim: accessibilityLabel))
    .padding(.horizontal, 4)
    .padding(.vertical, 4)
    .overlay(
      isDuplicate
        ? RoundedRectangle(cornerRadius: 4).stroke(.red, lineWidth: 1.5)
        : nil
    )
  }
}

/// Sheet for mapping spreadsheet column headers to canonical AssetFlow columns.
///
/// Presents a full table preview with a dropdown above each column,
/// allowing users to assign each column to a canonical field or skip it.
/// Auto-detected mappings are pre-selected.
struct ColumnMappingSheet: View {
  @AppLocked private var isAppLocked
  struct BulkEntryOptions {
    let isRemembered: Bool
    let canRemember: Bool
    let replacesSavedMapping: Bool
    let replacesCSVValues: Bool
  }

  let rawHeaders: [String]
  let schema: CSVColumnSchema
  let sampleRows: [SpreadsheetFields]
  let preparedColumnWidths: [CGFloat]
  private let accessibilityLabels: [String]
  private let worksheetColumns: [Int]?
  private let platformFilterColumn: Int?
  let parentSize: CGSize
  let showsAlternatingRowBackgrounds: Bool
  let bulkEntryOptions: BulkEntryOptions?
  let confirmTitle: String
  let onConfirm: (CSVColumnMapping, Bool) -> Void
  let onCancel: () -> Void

  private let initialAssignments: [CanonicalColumn?]
  private let externalEdits: CSVColumnMappingEdits?
  @State private var localEdits = CSVColumnMappingEdits()
  @State private var pickerCellWidths: [Int: CGFloat] = [:]
  private var edits: CSVColumnMappingEdits { externalEdits ?? localEdits }
  private var columnAssignments: [CanonicalColumn?] { edits.assignments ?? initialAssignments }
  private var rememberMapping: Bool { edits.remember ?? bulkEntryOptions?.isRemembered ?? false }

  init(
    rawHeaders: [String],
    worksheetColumns: [Int]? = nil,
    schema: CSVColumnSchema,
    sampleRows: [SpreadsheetFields],
    preparedColumnWidths: [CGFloat],
    initialMapping: [CanonicalColumn: Int],
    parentSize: CGSize,
    showsAlternatingRowBackgrounds: Bool = false,
    bulkEntryOptions: BulkEntryOptions? = nil,
    edits: CSVColumnMappingEdits? = nil,
    confirmTitle: String = String(localized: "Confirm", table: "Import"),
    onConfirm: @escaping (CSVColumnMapping, Bool) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.rawHeaders = rawHeaders
    self.schema = schema
    self.sampleRows = sampleRows
    self.preparedColumnWidths = preparedColumnWidths
    let platformFilterColumn = schema.platformFilterColumn(in: rawHeaders)
    self.platformFilterColumn = platformFilterColumn
    self.worksheetColumns = worksheetColumns
    self.accessibilityLabels = Self.pickerAccessibilityLabels(
      headers: rawHeaders, worksheetColumns: worksheetColumns)
    self.parentSize = parentSize
    self.showsAlternatingRowBackgrounds = showsAlternatingRowBackgrounds
    self.bulkEntryOptions = bulkEntryOptions
    self.externalEdits = edits
    self.confirmTitle = confirmTitle
    self.onConfirm = onConfirm
    self.onCancel = onCancel

    // Build initial assignments array from the partial mapping (inverse: index → column)
    var assignments = [CanonicalColumn?](repeating: nil, count: rawHeaders.count)
    for (column, index) in initialMapping
    where rawHeaders.indices.contains(index) && index != platformFilterColumn {
      assignments[index] = column
    }
    initialAssignments = assignments
  }

  // MARK: - Computed

  private var mappedRequiredCount: Int {
    let mapped = Set(columnAssignments.compactMap { $0 })
    return schema.requiredColumns.filter { mapped.contains($0) }.count
  }

  private var allRequiredMapped: Bool {
    mappedRequiredCount == schema.requiredColumns.count
  }

  private var hasDuplicateAssignments: Bool {
    let assigned = columnAssignments.compactMap { $0 }
    return assigned.count != Set(assigned).count
  }

  private var duplicateColumns: Set<CanonicalColumn> {
    let assigned = columnAssignments.compactMap { $0 }
    var seen = Set<CanonicalColumn>()
    var duplicates = Set<CanonicalColumn>()
    for col in assigned where !seen.insert(col).inserted {
      duplicates.insert(col)
    }
    return duplicates
  }

  private var isConfirmDisabled: Bool {
    !allRequiredMapped || hasDuplicateAssignments
  }

  private var columnWidths: [CGFloat] {
    preparedColumnWidths.enumerated().map { index, width in
      max(width, pickerCellWidths[index] ?? width)
    }
  }

  private var maxSheetWidth: CGFloat {
    ColumnMappingPreviewLayout.maxSheetWidth(parentWidth: parentSize.width)
  }

  private var maxSheetHeight: CGFloat {
    max(1, parentSize.height * Self.maxParentHeightRatio)
  }

  // MARK: - Body

  var body: some View {
    sheetContent(table: csvTable)
      .frame(
        maxWidth: maxSheetWidth,
        maxHeight: maxSheetHeight,
        alignment: .topLeading
      )
      .background(pickerCellMeasurement)
      .onPreferenceChange(PickerCellWidthsPreferenceKey.self) { widths in
        let expanded = ColumnMappingPreviewLayout.pickerWidthsExceedingPrepared(
          preparedWidths: preparedColumnWidths, measuredWidths: widths)
        if pickerCellWidths != expanded {
          pickerCellWidths = expanded
        }
      }
      .fixedSize(horizontal: true, vertical: true)
  }

  private func sheetContent(table: some View) -> some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        Text(String(localized: "Map Columns", table: "Import"))
          .font(.headline)

        Divider()

        Text(
          String(
            localized:
              "Use the dropdowns above each column to assign it to the corresponding field.",
            table: "Import")
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        table
        statusBar
        if let bulkEntryOptions {
          bulkEntryControls(bulkEntryOptions)
        }
      }
      .padding()

      Divider()

      HStack {
        Spacer()
        Button(String(localized: "Cancel", table: "Import")) {
          if !isAppLocked { onCancel() }
        }
        .keyboardShortcut(.cancelAction)
        Button(confirmTitle) {
          confirmMapping()
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(isConfirmDisabled)
      }
      .padding()
    }
  }

  private func bulkEntryControls(_ options: BulkEntryOptions) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if platformFilterColumn != nil {
        Text("The Platform column filters out rows for other platforms.", tableName: "Import")
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if options.replacesCSVValues {
        Text(
          "Import replaces the previously imported values for this platform in this draft.",
          tableName: "Import"
        )
        .font(.callout)
      }
      Toggle(isOn: Binding(get: { rememberMapping }, set: { edits.remember = $0 })) {
        Text("Remember this mapping for future imports", tableName: "Import")
      }
      .toggleStyle(.checkbox)
      .disabled(!options.canRemember)
      .accessibilityHint(rememberExplanation(options))
      Text(rememberExplanation(options))
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func rememberExplanation(_ options: BulkEntryOptions) -> String {
    if !options.canRemember {
      return String(
        localized: "Blank or duplicate headers allow a one-time import only.", table: "Import")
    }
    if options.replacesSavedMapping {
      return String(
        localized:
          "Use this mapping again in this draft. It replaces the saved mapping after Save Snapshot succeeds.",
        table: "Import")
    }
    return String(
      localized: "Use this mapping again in this draft. It is saved after Save Snapshot succeeds.",
      table: "Import")
  }

  private var pickerCellMeasurement: some View {
    let dupes = duplicateColumns
    return HStack(spacing: 0) {
      ForEach(rawHeaders.indices, id: \.self) { index in
        pickerCell(at: index, duplicates: dupes)
          .fixedSize(horizontal: true, vertical: true)
          .background(
            GeometryReader { proxy in
              Color.clear.preference(
                key: PickerCellWidthsPreferenceKey.self,
                value: [index: proxy.size.width])
            })
      }
    }
    .hidden()
    .accessibilityHidden(true)
    .allowsHitTesting(false)
  }

  // MARK: - CSV Table

  private var csvTable: some View {
    ColumnMappingPreviewScrollView {
      LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
        Section {
          dataRows
        } header: {
          tableHeader
        }
      }
    }
  }

  @ViewBuilder
  private var dataRows: some View {
    if sampleRows.isEmpty {
      Text(String(localized: "No data rows in this file.", table: "Import"))
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, 8)
        .frame(height: ColumnMappingPreviewLayout.dataRowHeight, alignment: .leading)
    } else {
      let widths = columnWidths
      let offsets = ColumnMappingPreviewLayout.columnOffsets(for: widths)
      ForEach(sampleRows.indices, id: \.self) { rowIndex in
        ColumnMappingPreviewDataRow(
          values: sampleRows[rowIndex],
          columnWidths: widths,
          columnOffsets: offsets
        )
        .background {
          if let backgroundColor = ColumnMappingPreviewLayout.dataRowBackgroundColor(
            at: rowIndex, showsAlternatingRowBackgrounds: showsAlternatingRowBackgrounds)
          {
            Color(nsColor: backgroundColor)
          }
        }
      }
    }
  }

  private var tableHeader: some View {
    VStack(alignment: .leading, spacing: 0) {
      pickerRow

      Divider()
        .frame(height: ColumnMappingPreviewLayout.dividerHeight)

      headerRow

      Divider()
        .frame(height: ColumnMappingPreviewLayout.dividerHeight)
    }
    .background(.background)
  }

  private var pickerRow: some View {
    let dupes = duplicateColumns
    return HStack(spacing: 0) {
      ForEach(rawHeaders.indices, id: \.self) { index in
        pickerCell(at: index, duplicates: dupes)
          .frame(width: columnWidths[index], alignment: .leading)
      }
    }
    .frame(height: ColumnMappingPreviewLayout.pickerRowHeight)
  }

  private var headerRow: some View {
    HStack(spacing: 0) {
      ForEach(rawHeaders.indices, id: \.self) { index in
        Text(ColumnMappingPreviewLayout.displayValue(rawHeaders[index]))
          .font(.caption)
          .fontWeight(.semibold)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .helpWhenUnlocked(
            worksheetColumns == nil ? rawHeaders[index] : accessibilityLabels[index]
          )
          .fixedSize(horizontal: true, vertical: false)
          .padding(.horizontal, ColumnMappingPreviewLayout.cellHorizontalPadding)
          .padding(.vertical, ColumnMappingPreviewLayout.headerVerticalPadding)
          .frame(
            width: columnWidths[index],
            alignment: .leading)
      }
    }
  }

  // MARK: - Picker Cell

  static func pickerAccessibilityLabels(
    headers: [String], worksheetColumns: [Int]? = nil
  ) -> [String] {
    let normalizedHeaders = CSVColumnMapping.normalizedHeaders(headers)
    let counts = normalizedHeaders.reduce(into: [String: Int]()) { counts, header in
      counts[header, default: 0] += 1
    }
    return headers.enumerated().map { index, header in
      let normalized = normalizedHeaders[index]
      let column = worksheetColumns?[index] ?? (index + 1)
      if normalized.isEmpty {
        return String(localized: "Column \(column)", table: "Import")
      }
      if worksheetColumns != nil || counts[normalized, default: 0] > 1 {
        let title = header.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(localized: "Column \(column): \(title)", table: "Import")
      }
      return header
    }
  }

  @ViewBuilder
  private func pickerCell(at index: Int, duplicates: Set<CanonicalColumn>) -> some View {
    if index == platformFilterColumn {
      PlatformFilterColumnCell()
    } else {
      let isDuplicate = columnAssignments[index].map { duplicates.contains($0) } ?? false
      ColumnMappingPickerCell(
        schema: schema,
        selection: Binding(
          get: { columnAssignments[index] },
          set: { selection in
            var assignments = columnAssignments
            assignments[index] = selection
            edits.assignments = assignments
          }), isDuplicate: isDuplicate,
        accessibilityLabel: accessibilityLabels[index])
    }
  }

  // MARK: - Status Bar

  private var statusBar: some View {
    VStack(alignment: .leading, spacing: 4) {
      if hasDuplicateAssignments {
        Label {
          Text(
            String(
              localized: "Two or more columns are mapped to the same field.",
              table: "Import")
          )
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.red)
        }
        .font(.callout)
      }

      Label {
        Text(
          String(
            localized:
              "\(mappedRequiredCount) of \(schema.requiredColumns.count) required columns mapped.",
            table: "Import")
        )
      } icon: {
        Image(
          systemName: allRequiredMapped
            ? "checkmark.circle.fill"
            : "info.circle.fill"
        )
        .foregroundStyle(allRequiredMapped ? .green : .secondary)
      }
      .font(.callout)
    }
  }

  // MARK: - Actions

  private func confirmMapping() {
    guard !isAppLocked else { return }
    var columnMap: [CanonicalColumn: Int] = [:]
    for (index, assignment) in columnAssignments.enumerated() {
      if let column = assignment {
        columnMap[column] = index
      }
    }
    let mapping = CSVColumnMapping(
      schema: schema, columnMap: columnMap, rawHeaders: rawHeaders)
    onConfirm(mapping, bulkEntryOptions?.canRemember == true && rememberMapping)
  }
}

extension ColumnMappingSheet {
  private static let maxParentHeightRatio: CGFloat = 0.8
}

private struct PickerCellWidthsPreferenceKey: PreferenceKey {
  static let defaultValue: [Int: CGFloat] = [:]

  static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
    value.merge(nextValue(), uniquingKeysWith: max)
  }
}
