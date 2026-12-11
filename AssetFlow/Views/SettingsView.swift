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
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Settings View - App-wide settings configuration
///
/// Allows users to configure:
/// - Main currency for displaying portfolio values
/// - Date display format
/// - Default platform for imports
/// - Data management (backup/restore)
///
/// All settings save immediately on change.
struct SettingsView: View {
  @State private var viewModel: SettingsViewModel
  @Environment(\.modelContext) private var modelContext
  @AppLocked private var isAppLocked

  @State private var showRestoreConfirmation = false
  @State private var showResultAlert = false
  @State private var resultMessage = ""
  @State private var isError = false
  @State private var pendingRestoreURL: URL?
  @State private var backupPanel = SettingsBackupPanelPresentation()
  @State private var backupTask: Task<Void, Never>?
  @State private var isBackupOperationInProgress = false

  private let settingsService: SettingsService

  init(
    settingsService: SettingsService? = nil,
    authenticationService: AuthenticationService? = nil
  ) {
    let resolved = settingsService ?? SettingsService.shared
    self.settingsService = resolved
    _viewModel = State(
      wrappedValue: SettingsViewModel(
        settingsService: resolved,
        authenticationService: authenticationService
      ))
  }

  var body: some View {
    Form {
      currencySection
      dateFormatSection
      importDefaultsSection
      securitySection
      dataManagementSection
      aboutSection
    }
    .formStyle(.grouped)
    .navigationTitle("Settings")
    .frame(
      minWidth: 450, idealWidth: 800, maxWidth: .infinity,
      minHeight: 400, idealHeight: 650, maxHeight: .infinity
    )
    .windowResizable(initialContentSize: NSSize(width: 800, height: 650)) { [backupPanel] window in
      backupPanel.window = window
    }
    .alert(
      isError ? "Error" : "Success",
      isPresented: $showResultAlert
    ) {
      Button("OK") {}
    } message: {
      Text(resultMessage)
    }
    .confirmationDialog(
      "Restore from Backup",
      isPresented: LockedPresentationPolicy.dismiss.binding(
        for: $showRestoreConfirmation, isLocked: { isAppLocked })
    ) {
      Button("Restore", role: .destructive) {
        performRestore()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "Restoring from backup will replace ALL existing data. This cannot be undone. Continue?"
      )
    }
    .onChange(of: isAppLocked, initial: true) {
      if isAppLocked {
        backupPanel.cancel()
        showRestoreConfirmation = false
        pendingRestoreURL = nil
      }
    }
    .onDisappear { backupPanel.cancel() }
  }

  // MARK: - Currency Section

  private var currencySection: some View {
    Section {
      Picker("Main Currency", selection: $viewModel.selectedCurrency) {
        ForEach(viewModel.availableCurrencies) { currency in
          Text(currency.displayName)
            .tag(currency.code)
        }
      }
      .accessibilityIdentifier("Main Currency Picker")
    } header: {
      Text("Display Currency")
    } footer: {
      Text("The currency used to display total portfolio values across the app.")
    }
  }

  // MARK: - Date Format Section

  private var dateFormatSection: some View {
    Section {
      Picker("Date Format", selection: $viewModel.selectedDateFormat) {
        ForEach(viewModel.availableDateFormats, id: \.self) { format in
          Text(format.preview(for: Date()))
            .tag(format)
        }
      }
      .accessibilityIdentifier("Date Format Picker")
    } header: {
      Text("Date Format")
    } footer: {
      Text("How dates are displayed throughout the app.")
    }
  }

  // MARK: - Import Defaults Section

  private var importDefaultsSection: some View {
    Section {
      TextField("Default Platform", text: $viewModel.defaultPlatformString)
        .accessibilityIdentifier("Default Platform Field")
    } header: {
      Text("Import Defaults")
    } footer: {
      Text("Pre-fills the platform field when importing CSV files. Leave empty for no default.")
    }
  }

  // MARK: - Security Section

  private var securitySection: some View {
    Section {
      Toggle(
        "Require Authentication",
        isOn: Binding(
          get: { viewModel.isAppLockEnabled },
          set: { newValue in
            withAnimation(AnimationConstants.standard) {
              viewModel.isAppLockEnabled = newValue
            }
          }
        )
      )
      .accessibilityIdentifier("App Lock Toggle")

      if viewModel.isAppLockEnabled {
        Picker("When Switching Apps", selection: $viewModel.appSwitchTimeout) {
          ForEach(ReLockTimeout.allCases, id: \.self) { timeout in
            Text(timeout.localizedName).tag(timeout)
          }
        }
        .accessibilityIdentifier("App Switch Timeout Picker")
        .transition(.opacity)

        Picker("When Locked or Sleeping", selection: $viewModel.screenLockTimeout) {
          ForEach(ReLockTimeout.allCases, id: \.self) { timeout in
            Text(timeout.localizedName).tag(timeout)
          }
        }
        .accessibilityIdentifier("Screen Lock Timeout Picker")
        .transition(.opacity)
      }
    } header: {
      Text("Security")
    } footer: {
      if viewModel.isAppLockEnabled {
        Text(
          "Configure when AssetFlow requires authentication. \"When Switching Apps\" applies when you Cmd+Tab or click another window. \"When Locked or Sleeping\" applies when you lock the screen or your Mac sleeps. Set either to \"Never\" to skip locking for that trigger. Depending on your Mac and settings, macOS may offer Touch ID, Apple Watch, or your system password.",
          tableName: "Settings"
        )
      } else {
        Text(
          "When enabled, AssetFlow will require authentication after switching apps, locking the screen, or waking from sleep.",
          tableName: "Settings"
        )
      }
    }
  }

  // MARK: - Data Management Section

  private var dataManagementSection: some View {
    Section {
      Button("Export Backup...") {
        openExportPanel()
      }
      .disabled(isAppLocked || isBackupOperationInProgress)
      .helpWhenUnlocked("Export all data as a ZIP archive")
      .accessibilityIdentifier("Export Backup Button")

      Button("Restore from Backup...") {
        openRestorePanel()
      }
      .disabled(isAppLocked || isBackupOperationInProgress)
      .helpWhenUnlocked("Restore data from a previous backup")
      .accessibilityIdentifier("Restore Backup Button")
      if isBackupOperationInProgress {
        HStack {
          ProgressView()
          Text("Processing backup…")
          Spacer()
          Button("Cancel") {
            backupTask?.cancel()
          }
        }
      }
    } header: {
      Text("Data Management")
    } footer: {
      Text("Export all data as a ZIP archive or restore from a previous backup.")
    }
    .onDisappear {
      backupTask?.cancel()
    }
  }

  // MARK: - About Section

  private var aboutSection: some View {
    Section {
      AppIdentityMetadataView()
      LabeledContent("Developer", value: Constants.AppInfo.developerName)
      LabeledContent("License", value: Constants.AppInfo.license)
      LabeledContent("Privacy") {
        let privacyText: LocalizedStringKey =
          "All data is stored locally. Exchange rates are fetched from cdn.jsdelivr.net. No personal data is collected or transmitted."
        ViewThatFits(in: .horizontal) {
          Text(privacyText)
            .fixedSize(horizontal: true, vertical: false)
          Text(privacyText)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      Link("User Guide", destination: Constants.AppInfo.documentationURL)
      Link("View Source Code on GitHub", destination: Constants.AppInfo.repositoryURL)
    } header: {
      Text("About")
    }
  }

  // MARK: - Backup Actions

  private func openExportPanel() {
    guard !isAppLocked else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.zip]
    let dateFormatter = DateFormatter()
    dateFormatter.dateFormat = "yyyy-MM-dd"
    panel.nameFieldStringValue =
      "AssetFlow-Backup-\(dateFormatter.string(from: Date())).zip"
    presentBackupPanel(panel, onSelection: performExport(to:))
  }

  @MainActor
  private func performExport(to url: URL) {
    backupTask?.cancel()
    isBackupOperationInProgress = true
    backupTask = Task { @MainActor in
      defer { isBackupOperationInProgress = false }
      guard !isAppLocked else { return }
      do {
        try await BackupService.exportBackup(
          to: url, modelContext: modelContext,
          settingsService: settingsService)
        resultMessage = String(
          localized: "Backup exported successfully.", table: "Settings")
        isError = false
        showResultAlert = true
      } catch is CancellationError {
        return
      } catch {
        resultMessage = error.localizedDescription
        isError = true
        showResultAlert = true
      }
    }
  }

  private func openRestorePanel() {
    guard !isAppLocked else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.zip]
    panel.allowsMultipleSelection = false
    presentBackupPanel(panel) { url in
      pendingRestoreURL = url
      showRestoreConfirmation = true
    }
  }

  private func presentBackupPanel(_ panel: NSSavePanel, onSelection: @escaping (URL) -> Void) {
    guard let window = backupPanel.window else { return }
    backupPanel.begin(
      isLocked: { isAppLocked },
      present: { complete in
        panel.beginSheetModal(for: window) { response in
          let url = response == .OK ? panel.url : nil
          panel.orderOut(nil)
          complete(url)
        }
      },
      dismiss: { panel.cancel(panel) },
      onSelection: onSelection)
  }

  @MainActor
  private func performRestore() {
    guard !isAppLocked, let url = pendingRestoreURL else { return }
    pendingRestoreURL = nil

    backupTask?.cancel()
    isBackupOperationInProgress = true
    backupTask = Task { @MainActor in
      defer { isBackupOperationInProgress = false }
      guard !isAppLocked else { return }
      do {
        try await BackupService.restoreFromBackup(
          at: url, modelContext: modelContext,
          settingsService: settingsService)
        // Sync ViewModel with restored settings
        viewModel = SettingsViewModel(settingsService: settingsService)
        resultMessage = String(
          localized: "Backup restored successfully.", table: "Settings")
        isError = false
        showResultAlert = true

        // Fetch missing exchange rates for restored snapshots
        Task { @MainActor in
          let service = ExchangeRateService()
          do {
            let snapshots = try fetchModels(
              FetchDescriptor<Snapshot>(),
              from: ModelContextFetcher(modelContext: modelContext),
              operation: "load restored snapshots for exchange rates")
            _ = await service.fetchMissingRates(
              snapshots: snapshots,
              displayCurrency: settingsService.mainCurrency,
              modelContext: modelContext
            )
          } catch {
            resultMessage = error.localizedDescription
            isError = true
            showResultAlert = true
          }
        }
      } catch is CancellationError {
        return
      } catch {
        resultMessage = error.localizedDescription
        isError = true
        showResultAlert = true
      }
    }
  }
}

@MainActor
final class SettingsBackupPanelPresentation {
  weak var window: NSWindow?
  private var pending: (id: UUID, dismiss: () -> Void)?

  func begin(
    isLocked: @escaping () -> Bool,
    present: (@escaping (URL?) -> Void) -> Void,
    dismiss: @escaping () -> Void,
    onSelection: @escaping (URL) -> Void
  ) {
    guard !isLocked(), pending == nil else { return }
    let id = UUID()
    pending = (id, dismiss)
    present { [weak self] url in
      guard let self, pending?.id == id else { return }
      pending = nil
      guard !isLocked(), let url else { return }
      onSelection(url)
    }
  }

  func cancel() {
    let dismiss = pending?.dismiss
    pending = nil
    dismiss?()
  }
}

// MARK: - Previews

#Preview("Settings View") {
  NavigationStack {
    SettingsView(settingsService: SettingsService.createForTesting())
  }
}
