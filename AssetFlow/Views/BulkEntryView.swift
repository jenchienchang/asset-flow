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
import SwiftUI
import UniformTypeIdentifiers

/// Tracks the section whose CSV task owns the inline loading indicator.
struct BulkEntryCSVLoadingTracker {
  private(set) var activeTarget: CSVImportTarget?
  private var activeOperationID: UUID?

  mutating func begin(_ target: CSVImportTarget) -> UUID {
    let operationID = UUID()
    activeTarget = target
    activeOperationID = operationID
    return operationID
  }

  mutating func finish(_ operationID: UUID) {
    guard activeOperationID == operationID else { return }
    activeTarget = nil
    activeOperationID = nil
  }

  func isActive(for target: CSVImportTarget) -> Bool {
    if case .asset(let activePlatform, _) = activeTarget,
      case .asset(let platform, _) = target
    {
      return activePlatform == platform
    }
    return activeTarget == target
  }
}

/// Keeps the import target until completion, after SwiftUI dismisses the file picker.
struct BulkEntryCSVFileImportPresentation {
  private(set) var target: CSVImportTarget?
  var isPresented = false

  mutating func request(_ target: CSVImportTarget) {
    self.target = target
    isPresented = true
  }

  mutating func cancel() {
    target = nil
    isPresented = false
  }

  mutating func complete() -> CSVImportTarget? {
    let completedTarget = target
    cancel()
    return completedTarget
  }
}

/// Full-screen view for bulk snapshot entry with a platform-grouped table.
///
/// Displays all assets from the most recent snapshot, grouped by platform,
/// allowing the user to enter new values for each asset. Supports per-platform
/// CSV import, inline asset creation, and keyboard navigation between rows.
struct BulkEntryView: View {
  @State private var viewModel: BulkEntryViewModel
  let onReload: () -> Void
  let onSave: (Snapshot) -> Void

  @State private var showZeroPendingConfirmation = false
  @State private var zeroPendingCount = 0
  @State private var csvFileImport = BulkEntryCSVFileImportPresentation()
  @State private var showError = false
  @State private var errorMessage = ""
  @State private var showImportResult = false
  @State private var importResultTitle = ""
  @State private var importResultMessage = ""
  @State private var csvImportTask: Task<Void, Never>?
  @State private var csvLoadingTracker = BulkEntryCSVLoadingTracker()
  #if DEBUG
    @State private var didStartCSVLoadingPreview = false
  #endif
  @State private var cachedCategoryNames: [String] = []
  @Query private var querySnapshots: [Snapshot]
  @Query private var queryAssets: [Asset]
  @Query private var queryCategories: [Category]
  @Query private var querySnapshotAssetValues: [SnapshotAssetValue]

  init(
    viewModel: BulkEntryViewModel,
    onReload: @escaping () -> Void,
    onSave: @escaping (Snapshot) -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onReload = onReload
    self.onSave = onSave
  }

  private var csvImportRequest: Binding<CSVImportTarget?> {
    Binding(
      get: { csvFileImport.target },
      set: { target in
        if let target {
          csvFileImport.request(target)
        } else {
          csvFileImport.cancel()
        }
      }
    )
  }

  var body: some View {
    GeometryReader { geometry in
      VStack(spacing: 0) {
        BulkEntryToolbar(
          viewModel: viewModel,
          onSave: { handleSave() })
        if viewModel.isSourceDataStale {
          staleSourceDataBanner
        }
        Divider()
        if case .failed(let message) = viewModel.loadState {
          DataLoadErrorView(message: message) { viewModel.retryLoad() }
        } else {
          BulkEntryContentArea(
            viewModel: viewModel,
            cachedCategoryNames: $cachedCategoryNames,
            csvImportTarget: csvImportRequest,
            csvLoadingTracker: csvLoadingTracker,
            isSourceDataStale: viewModel.isSourceDataStale,
            onCancelCSVImport: { csvImportTask?.cancel() }
          )
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onAppear {
        cachedCategoryNames = sortedCategoryNames(from: queryCategories)
        #if DEBUG
          if ProcessInfo.processInfo.arguments.contains("--preview-bulk-entry-csv-loading"),
            !didStartCSVLoadingPreview,
            let platform = viewModel.platformGroups.first?.scope
          {
            didStartCSVLoadingPreview = true
            startCSVImportTask(target: .asset(platform: platform)) { @MainActor in
              while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
              }
            }
          }
        #endif
      }
      .onChange(of: queryRevision) {
        cachedCategoryNames = sortedCategoryNames(from: queryCategories)
        viewModel.markSourceDataStale()
      }
      .fileImporter(
        isPresented: $csvFileImport.isPresented,
        allowedContentTypes: [.commaSeparatedText, .plainText],
        allowsMultipleSelection: false
      ) { result in
        let target = csvFileImport.complete()
        guard let target else { return }

        switch result {
        case .failure(let error):
          guard !isUserCancellation(error) else { return }
          viewModel.reportImportFailure(
            String(
              localized: "Could not open file. Please check the file is a valid CSV.",
              table: "Import"))
          showImportResultAlert(for: viewModel.lastImportFeedback)
          viewModel.lastImportFeedback = nil

        case .success(let urls):
          guard let url = urls.first else { return }
          startCSVImportTask(target: target) { @MainActor in
            switch target {
            case .asset(let platform, let forceMappingReview):
              await viewModel.loadCSVFileForMapping(
                from: url, forPlatform: platform, forceMappingReview: forceMappingReview)
              if !viewModel.showColumnMappingSheet {
                showImportResultAlert(for: viewModel.lastImportFeedback)
                viewModel.lastImportFeedback = nil
              }

            case .cashFlow:
              await viewModel.loadCashFlowCSVFileForMapping(from: url)
              if !viewModel.showCashFlowColumnMappingSheet {
                showImportResultAlert(for: viewModel.lastImportFeedback)
                viewModel.lastImportFeedback = nil
              }
            }
          }
        }
      } onCancellation: {
        csvFileImport.cancel()
      }
      .sheet(
        isPresented: $viewModel.showColumnMappingSheet,
        onDismiss: {
          if !viewModel.showColumnMappingSheet { viewModel.cancelColumnMapping() }
        }
      ) {
        ColumnMappingSheet(
          rawHeaders: viewModel.pendingRawHeaders,
          schema: .assetWithoutPlatform,
          sampleRows: viewModel.pendingSampleRows,
          preparedColumnWidths: viewModel.pendingPreviewColumnWidths,
          initialMapping: viewModel.pendingPartialMapping,
          parentSize: geometry.size,
          showsAlternatingRowBackgrounds: true,
          bulkEntryOptions: viewModel.pendingCSVPlatform == .unassigned
            ? nil
            : .init(
              isRemembered: viewModel.pendingRememberMapping,
              canRemember: viewModel.canRememberPendingMapping,
              replacesSavedMapping: viewModel.pendingCSVHasSavedMapping,
              replacesCSVValues: viewModel.pendingCSVReplacesValues),
          confirmTitle: viewModel.pendingCSVPlatform == .unassigned
            ? String(localized: "Confirm", table: "Import")
            : String(localized: "Import", table: "Import"),
          onConfirm: { mapping, remember in
            startCSVImportTask(target: .asset(platform: viewModel.pendingCSVPlatform)) {
              @MainActor in
              _ = await viewModel.confirmColumnMapping(mapping, remember: remember)
              showImportResultAlert(for: viewModel.lastImportFeedback)
              viewModel.lastImportFeedback = nil
            }
          },
          onCancel: viewModel.cancelColumnMapping
        )
      }
      .sheet(
        isPresented: $viewModel.showCashFlowColumnMappingSheet,
        onDismiss: {
          viewModel.pendingCashFlowSampleRows = []
          viewModel.pendingCashFlowPreviewColumnWidths = []
        }
      ) {
        ColumnMappingSheet(
          rawHeaders: viewModel.pendingCashFlowRawHeaders,
          schema: .cashFlow,
          sampleRows: viewModel.pendingCashFlowSampleRows,
          preparedColumnWidths: viewModel.pendingCashFlowPreviewColumnWidths,
          initialMapping: viewModel.pendingCashFlowPartialMapping,
          parentSize: geometry.size,
          showsAlternatingRowBackgrounds: true,
          onConfirm: { mapping, _ in
            startCSVImportTask(target: .cashFlow) { @MainActor in
              _ = await viewModel.confirmCashFlowColumnMapping(mapping)
              showImportResultAlert(for: viewModel.lastImportFeedback)
              viewModel.lastImportFeedback = nil
            }
          },
          onCancel: {
            viewModel.showCashFlowColumnMappingSheet = false
          }
        )
      }
      .alert(
        String(
          localized:
            "\(zeroPendingCount) assets will be saved with a value of 0. Continue?",
          table: "Snapshot"),
        isPresented: $showZeroPendingConfirmation
      ) {
        Button("Continue") { performSave() }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(
          String(
            localized:
              "You can update these values later in the snapshot detail view.",
            table: "Snapshot"))
      }
      .alert(
        String(localized: "Unable to Save Snapshot", table: "Snapshot"),
        isPresented: $showError
      ) {
        Button("OK") {}
      } message: {
        Text(errorMessage)
      }
      .alert(importResultTitle, isPresented: $showImportResult) {
        Button("OK") {}
      } message: {
        Text(importResultMessage)
      }
      .onDisappear {
        csvImportTask?.cancel()
      }
    }
  }

  private var staleSourceDataBanner: some View {
    HStack(spacing: 12) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
      Text(
        String(
          localized: "Source data changed. Your draft can no longer be saved.",
          table: "Snapshot")
      )
      .font(.callout)
      Spacer()
      Button(
        String(localized: "Discard Draft and Reload", table: "Snapshot"),
        action: onReload
      )
      .buttonStyle(.bordered)
      .accessibilityIdentifier("Reload Bulk Entry Button")
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .background(.yellow.opacity(0.15))
    .accessibilityIdentifier("Bulk Entry Stale Data Banner")
  }

  // MARK: - Save

  private func handleSave() {
    let pending = viewModel.toolbarStats.pendingCount
    if pending > 0 {
      zeroPendingCount = pending
      showZeroPendingConfirmation = true
    } else {
      performSave()
    }
  }

  private func startCSVImportTask(
    target: CSVImportTarget,
    _ operation: @escaping @MainActor () async -> Void
  ) {
    csvImportTask?.cancel()
    let operationID = csvLoadingTracker.begin(target)
    csvImportTask = Task { @MainActor in
      defer { csvLoadingTracker.finish(operationID) }
      await operation()
    }
  }

  private func performSave() {
    do {
      let snapshot = try viewModel.saveSnapshot()
      onSave(snapshot)
    } catch {
      errorMessage = error.localizedDescription
      showError = true
    }
  }

  private func sortedCategoryNames(from categories: [Category]) -> [String] {
    categories.sorted {
      if $0.displayOrder != $1.displayOrder {
        return $0.displayOrder < $1.displayOrder
      }
      return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
    }
    .map(\.name)
  }

  private var queryRevision: ModelQueryRevision {
    ModelQueryRevision(
      snapshots: querySnapshots,
      assets: queryAssets,
      categories: queryCategories,
      snapshotAssetValues: querySnapshotAssetValues)
  }

  private func showImportResultAlert(for feedback: CSVImportFeedback?) {
    guard let feedback else { return }
    importResultTitle = feedback.title
    importResultMessage = feedback.message
    showImportResult = true
  }

  private func isUserCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    let nsError = error as NSError
    return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
  }

}
