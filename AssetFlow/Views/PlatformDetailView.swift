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

import Charts
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Platform detail view for editing the platform name and viewing assets and value history.
///
/// Shows an editable name field, a table of assets on this platform with their
/// latest values, and a value history chart across all snapshots.
///
/// **Important:** The parent view must use the platform instance as view identity
/// to recreate the editor after selection or whole-store replacement,
/// because `@State` ViewModel initialization only runs on first view creation.
struct PlatformDetailView: View {
  private let contentPaneSize: CGSize
  @State private var viewModel: PlatformDetailViewModel
  @Query private var queryPlatforms: [Platform]
  @Query private var queryAssets: [Asset]
  @Query private var querySnapshots: [Snapshot]

  @State private var showSaveError = false
  @State private var saveErrorMessage = ""
  @State private var valueChartRange: ChartTimeRange = .all

  init(platform: Platform, modelContext: ModelContext, contentPaneSize: CGSize) {
    self.contentPaneSize = contentPaneSize
    _viewModel = State(
      wrappedValue: PlatformDetailViewModel(platform: platform, modelContext: modelContext))
  }

  var body: some View {
    Group {
      if case .failed(let message) = viewModel.loadState {
        DataLoadErrorView(message: message) { viewModel.loadData() }
      } else {
        Form {
          platformDetailsSection
          assetsSection
          valueHistorySection
          PlatformAssetCSVMappingSection(viewModel: viewModel, parentSize: contentPaneSize)
        }
      }
    }
    .formStyle(.grouped)
    .navigationTitle(viewModel.platformName)
    .refreshOnStoreChanges { viewModel.requestRefresh() }
    .onAppear {
      viewModel.loadData()
    }
    .onChange(of: ModelQueryRevision(platforms: queryPlatforms)) {
      viewModel.reloadAfterStoreChange()
    }
    .onChange(of: queryAssets) {
      viewModel.reloadAfterStoreChange()
    }
    .onChange(of: querySnapshots) {
      viewModel.requestRefresh()
    }
    .alert("Save Error", isPresented: $showSaveError) {
      Button("OK") {}
    } message: {
      Text(saveErrorMessage)
    }
  }

  // MARK: - Platform Details Section

  private var platformDetailsSection: some View {
    Section {
      TextField("Name", text: $viewModel.editedName)
        .onSubmit { saveChanges() }
        .accessibilityIdentifier("Platform Name Field")
    } header: {
      Text("Platform Details")
    }
  }

  // MARK: - Assets Section

  private var assetsSection: some View {
    Section {
      if viewModel.assets.isEmpty {
        Text("No assets on this platform")
          .foregroundStyle(.secondary)
      } else {
        AssetTableView(rows: viewModel.assets, secondColumnTitle: "Category") { row in
          if let category = row.asset.category {
            Text(category.name)
          } else {
            Text("\u{2014}")
              .foregroundStyle(.secondary)
          }
        }
      }
    } header: {
      Text("Assets on Platform")
    }
  }

  // MARK: - Value History Section

  private var filteredValueHistory: [PlatformValueHistoryEntry] {
    ChartDataService.filter(viewModel.valueHistory, range: valueChartRange)
  }

  private var valueHistorySection: some View {
    Section {
      ChartTimeRangeSelector(selection: $valueChartRange)

      let points = filteredValueHistory
      if viewModel.valueHistory.isEmpty {
        Text("No value history")
          .foregroundStyle(.secondary)
      } else if points.isEmpty {
        Text("No data for selected period")
          .foregroundStyle(.secondary)
      } else {
        SingleSeriesLineChart(
          data: points,
          dateKeyPath: \.date,
          valueOf: { $0.totalValue.doubleValue },
          color: .blue,
          height: ChartConstants.standardChartHeight,
          tooltipContent: { entry in
            ChartTooltipView {
              Text(entry.date.settingsFormatted())
                .font(.caption2)
              Text(entry.totalValue.formatted(currency: SettingsService.shared.mainCurrency))
                .font(.caption.bold())
            }
          }
        )
      }
    } header: {
      Text("Value History")
    }
    .conversionUnavailable(viewModel.conversionStatus.unavailableMessage)
  }

  // MARK: - Actions

  private func saveChanges() {
    do {
      try viewModel.save()
    } catch {
      saveErrorMessage = error.localizedDescription
      showSaveError = true
    }
  }
}

private struct PlatformAssetCSVMappingSection: View {
  let viewModel: PlatformDetailViewModel
  let parentSize: CGSize
  @AppLocked private var isAppLocked

  private struct Editor: Identifiable {
    let id = UUID()
    let headers: [String]
    let rows: [SpreadsheetFields]
    let assignments: [CanonicalColumn: Int]
    let widths: [CGFloat]
    let edits = CSVColumnMappingEdits()
  }

  private enum PreparationSource {
    case savedMapping
    case csvFile

    var progressLabel: Text {
      switch self {
      case .savedMapping: Text("Preparing mapping editor…", tableName: "Platform")
      case .csvFile: Text("Reading CSV…", tableName: "Platform")
      }
    }
  }

  @State private var editor: Editor?
  @State private var csvFileImport = CSVFileImportPresentation<Void>()
  @State private var showClearMappingConfirmation = false
  @State private var preparation: (source: PreparationSource, task: Task<Void, Never>)?
  @State private var showError = false
  @State private var showEditorError = false
  @State private var errorMessage = ""

  var body: some View {
    Section {
      if let mapping = viewModel.platform.assetCSVMapping {
        ForEach(mapping.schema.allColumns) { column in
          if let index = mapping.index(for: column) {
            LabeledContent {
              Text(mapping.rawHeaders[index])
            } label: {
              Text(LocalizedStringKey(column.rawValue))
            }
          }
        }
        mappingAction(String(localized: "Edit Mapping…", table: "Platform"), source: .savedMapping)
        {
          prepareEditor(savedMapping: mapping)
        }
        Button(String(localized: "Clear Mapping", table: "Platform"), role: .destructive) {
          showClearMappingConfirmation = true
        }
        .modifier(
          LockAwarePrompt(
            title: Text("Clear the saved CSV mapping?", tableName: "Platform"),
            isPresented: $showClearMappingConfirmation, style: .confirmationDialog,
            titleVisibility: .visible
          ) {
            Button(String(localized: "Clear Mapping", table: "Platform"), role: .destructive) {
              saveMapping(nil)
            }
            Button("Cancel", role: .cancel) {}
          } message: {
            Text(
              "You can save a new mapping during a future Bulk Entry import.", tableName: "Platform"
            )
          })
      } else {
        Text("No saved asset CSV mapping", tableName: "Platform")
          .foregroundStyle(.secondary)
      }
      mappingAction(
        String(localized: "Choose CSV for Headers…", table: "Platform"), source: .csvFile
      ) {
        csvFileImport.request(())
      }
    } header: {
      Text("Asset CSV Mapping", tableName: "Platform")
    }
    .disabled(isAppLocked || preparation != nil)
    .modifier(
      CSVFileImporter(presentation: $csvFileImport) { _, result in
        switch result {
        case .success(let urls):
          if let url = urls.first { prepareEditor(file: url) }

        case .failure(let error):
          showMappingError(error)
        }
      }
    )
    .modifier(
      CSVMappingSheetPresentation(
        isPresented: Binding(get: { editor != nil }, set: { if !$0 { editor = nil } })
      ) {
        if let editor {
          ColumnMappingSheet(
            rawHeaders: editor.headers, schema: .assetWithoutPlatform, sampleRows: editor.rows,
            preparedColumnWidths: editor.widths, initialMapping: editor.assignments,
            parentSize: parentSize, edits: editor.edits,
            confirmTitle: String(localized: "Save Mapping", table: "Platform"),
            onConfirm: { mapping, _ in saveMapping(mapping) }, onCancel: { self.editor = nil }
          )
          .modifier(mappingErrorPrompt(isPresented: $showEditorError))
        }
      }
    )
    .modifier(mappingErrorPrompt(isPresented: $showError))
    .onDisappear(perform: cancelMappingInteractions)
  }

  private func mappingErrorPrompt(isPresented: Binding<Bool>) -> some ViewModifier {
    LockAwarePrompt(
      title: Text("Save Error"), isPresented: isPresented, retainsRequestOnLock: true
    ) {
      Button("OK", role: .cancel) {
        guard !isAppLocked else { return }
        isPresented.wrappedValue = false
        errorMessage = ""
      }
    } message: {
      Text(errorMessage)
    }
  }

  private func cancelMappingInteractions() {
    csvFileImport.cancel()
    showClearMappingConfirmation = false
    showError = false
    showEditorError = false
    errorMessage = ""
    preparation?.task.cancel()
  }

  private func mappingAction(
    _ title: String, source: PreparationSource, action: @escaping () -> Void
  ) -> some View {
    HStack {
      Button(title, action: action)
      Spacer()
      Color.clear
        .frame(width: 20, height: 20)
        .overlay {
          DelayedCSVLoadingIndicator(isLoading: preparation?.source == source) {
            ProgressView()
              .controlSize(.small)
              .accessibilityLabel(source.progressLabel)
          }
        }
    }
  }

  private func prepareEditor(savedMapping: CSVColumnMapping? = nil, file: URL? = nil) {
    guard !isAppLocked, preparation == nil else { return }
    let source: PreparationSource = file == nil ? .savedMapping : .csvFile
    let task = Task { @MainActor in
      defer { preparation = nil }
      do {
        let document: CSVDocument
        if let file {
          let bytes = try await CSVFileReader.read(from: file)
          document = try await CSVRecordReader.readCancellable(bytes, preservingRawHeaders: true)
        } else {
          document = CSVDocument(headers: savedMapping?.rawHeaders ?? [], records: [])
        }
        try Task.checkCancellation()
        let headers = document.headers
        guard CSVColumnMapping.hasUniqueNonblankHeaders(CSVColumnMapping.normalizedHeaders(headers))
        else {
          try await AuthenticationService.shared.waitForCSVAccess()
          errorMessage = String(
            localized: "Use a CSV with unique, nonblank headers to save a mapping.",
            table: "Platform")
          showError = true
          return
        }
        let assignments: [CanonicalColumn: Int]
        if let mapping = (savedMapping ?? viewModel.platform.assetCSVMapping)?.remapped(to: headers)
        {
          assignments = mapping.columnMap
        } else {
          switch CSVParsingService.autoDetectMapping(
            headers: headers, schema: .assetWithoutPlatform)
          {
          case .matched(let mapping): assignments = mapping.columnMap
          case .needsUserMapping(_, let partial): assignments = partial
          }
        }
        let rows = document.records.map(\.fields)
        let widths = try await ColumnMappingPreviewLayout.prepareColumnWidths(
          headers: headers, rows: rows, schema: .assetWithoutPlatform, initialMapping: assignments)
        try await AuthenticationService.shared.waitForCSVAccess()
        editor = Editor(headers: headers, rows: rows, assignments: assignments, widths: widths)
      } catch is CancellationError {
        return
      } catch let error as CSVRecordReaderError {
        guard (try? await AuthenticationService.shared.waitForCSVAccess()) != nil else { return }
        errorMessage = CSVParsingService.csvError(from: error).message
        showError = true
      } catch {
        guard (try? await AuthenticationService.shared.waitForCSVAccess()) != nil else { return }
        showMappingError(error)
      }
    }
    preparation = (source, task)
  }

  private func saveMapping(_ mapping: CSVColumnMapping?) {
    guard !isAppLocked else { return }
    do {
      try viewModel.saveAssetCSVMapping(mapping)
      editor = nil
    } catch {
      showMappingError(error)
    }
  }

  private func showMappingError(_ error: Error) {
    errorMessage = error.localizedDescription
    if editor == nil {
      showError = true
    } else {
      showEditorError = true
    }
  }
}

// MARK: - Previews

#Preview("Platform Detail") {
  NavigationStack {
    GeometryReader { geometry in
      PlatformDetailView(
        platform: Platform(name: "Firstrade"),
        modelContext: PreviewContainer.container.mainContext,
        contentPaneSize: geometry.size
      )
    }
  }
}
