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
  @State private var viewModel: PlatformDetailViewModel
  @Query private var queryPlatforms: [Platform]
  @Query private var queryAssets: [Asset]
  @Query private var querySnapshots: [Snapshot]

  @State private var showSaveError = false
  @State private var saveErrorMessage = ""
  @State private var valueChartRange: ChartTimeRange = .all
  @State private var parentSize: CGSize = .zero

  init(platform: Platform, modelContext: ModelContext) {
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
          PlatformAssetCSVMappingSection(viewModel: viewModel, parentSize: parentSize)
          assetsSection
          valueHistorySection
        }
      }
    }
    .formStyle(.grouped)
    .onGeometryChange(for: CGSize.self) {
      $0.size
    } action: {
      parentSize = $0
    }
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

  private struct Editor: Identifiable {
    let id = UUID()
    let headers: [String]
    let assignments: [CanonicalColumn: Int]
    let widths: [CGFloat]
  }

  @State private var editor: Editor?
  @State private var showFileImporter = false
  @State private var preparationTask: Task<Void, Never>?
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
        Button(String(localized: "Edit Mapping…", table: "Platform")) {
          prepareEditor(savedMapping: mapping)
        }
        Button(String(localized: "Clear Mapping", table: "Platform"), role: .destructive) {
          saveMapping(nil)
        }
      } else {
        Text("No saved asset CSV mapping", tableName: "Platform")
          .foregroundStyle(.secondary)
      }
      Button(String(localized: "Choose CSV for Headers…", table: "Platform")) {
        showFileImporter = true
      }
      if preparationTask != nil {
        ProgressView {
          Text("Reading CSV headers…", tableName: "Platform")
        }
        .controlSize(.small)
      }
    } header: {
      Text("Asset CSV Mapping", tableName: "Platform")
    }
    .disabled(preparationTask != nil)
    .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.commaSeparatedText]) {
      result in
      switch result {
      case .success(let url): prepareEditor(file: url)

      case .failure(let error):
        if (error as NSError).code != NSUserCancelledError { showMappingError(error) }
      }
    }
    .sheet(item: $editor) { editor in
      ColumnMappingSheet(
        rawHeaders: editor.headers, schema: .assetWithoutPlatform, sampleRows: [],
        preparedColumnWidths: editor.widths, initialMapping: editor.assignments,
        parentSize: parentSize, confirmTitle: String(localized: "Save Mapping", table: "Platform"),
        onConfirm: { mapping, _ in saveMapping(mapping) }, onCancel: { self.editor = nil }
      )
      .alert("Save Error", isPresented: $showEditorError) {
        Button("OK") {}
      } message: {
        Text(errorMessage)
      }
    }
    .alert("Save Error", isPresented: $showError) {
      Button("OK") {}
    } message: {
      Text(errorMessage)
    }
    .onDisappear { preparationTask?.cancel() }
  }

  private func prepareEditor(savedMapping: CSVColumnMapping? = nil, file: URL? = nil) {
    preparationTask = Task { @MainActor in
      defer { preparationTask = nil }
      do {
        let headers: [String]
        if let file {
          let bytes = try await CSVFileReader.read(from: file)
          headers = try await CSVRecordReader.readCancellable(bytes, preservingRawHeaders: true)
            .headers
        } else {
          headers = savedMapping?.rawHeaders ?? []
        }
        guard CSVColumnMapping.hasUniqueNonblankHeaders(CSVColumnMapping.normalizedHeaders(headers))
        else {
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
        let widths = try await ColumnMappingPreviewLayout.prepareColumnWidths(
          headers: headers, rows: [], schema: .assetWithoutPlatform, initialMapping: assignments)
        try Task.checkCancellation()
        editor = Editor(headers: headers, assignments: assignments, widths: widths)
      } catch is CancellationError {
        return
      } catch let error as CSVRecordReaderError {
        errorMessage = CSVParsingService.csvError(from: error).message
        showError = true
      } catch {
        showMappingError(error)
      }
    }
  }

  private func saveMapping(_ mapping: CSVColumnMapping?) {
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
    PlatformDetailView(
      platform: Platform(name: "Firstrade"),
      modelContext: PreviewContainer.container.mainContext
    )
  }
}
