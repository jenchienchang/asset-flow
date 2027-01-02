# API and Integration Design

AssetFlow is a local-first macOS app. This document defines the contracts between its Swift components and the formats crossing its CSV, backup, and exchange-rate boundaries. Portfolio records stay local; the app contacts `cdn.jsdelivr.net` for currency names and date-specific exchange rates. [`SPEC.md`](SPEC.md) defines intended behavior, [`BusinessLogic.md`](BusinessLogic.md) owns financial rules, [`DataModel.md`](DataModel.md) owns stored entities, and [`Architecture.md`](Architecture.md) owns component lifetimes and data flow.

The examples below show useful call boundaries rather than an inventory of every declaration. Source links identify the full interfaces.

## Internal Service APIs

### CSVParsingService

[`CSVParsingService.swift`](../AssetFlow/Services/CSVParsingService.swift), [`CSVParsingService+ColumnMapping.swift`](../AssetFlow/Services/CSVParsingService+ColumnMapping.swift), and [`CSVParsingTypes.swift`](../AssetFlow/Services/CSVParsingTypes.swift) define the user-import parser. It receives `Data`, not a file URL. [CSVFileReader](../AssetFlow/Services/CSVParsingService.swift) reads security-scoped URLs asynchronously; `CSVImportPreparationService` then prepares the same bytes for the Import screen and Bulk Entry.

| Boundary                                                                              | Input and result                                                                        | Failure and side effects                                                                                                                  |
| ------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `CSVParsingService.parseAssetCSV(data:importPlatform:)` and `parseCashFlowCSV(data:)` | Raw bytes → `CSVParseResult<AssetCSVRow>` or `CSVParseResult<CashFlowCSVRow>`           | Synchronous and nonthrowing. Syntax, header, and row problems are returned as `CSVError` values. No model mutation.                       |
| Mapping overloads of `parseAssetCSV` and `parseCashFlowCSV`                           | Raw bytes and a confirmed `CSVColumnMapping` → the same result types                    | The header is still read, but its names are not revalidated against canonical names. Missing required mapped fields become result errors. |
| `CSVImportPreparationService.prepare(data:schema:)` and `prepare(data:mapping:)`      | Bytes → `CSVImportPreparation.parsedAsset`, `.parsedCashFlow`, or `.needsMapping`       | Async and throwing, with cooperative cancellation. Ordinary parsing errors remain in the parsed result; cancellation throws.              |
| `CSVParsingService.resolveAssetRowsForPlatform(rows:platform:)`                       | Parsed rows and a Bulk Entry target platform → included rows and mismatched asset names | Rows for another platform are skipped; included blank or matching platforms resolve to the target.                                        |

`CSVParseResult` keeps `parsingErrors`, `duplicateErrors`, and `warnings` separate; `errors` combines the two error arrays, and `hasErrors` determines whether the result is valid. `CSVError` and `CSVWarning` carry a source row, optional column, and localized message. Parsed asset and cash-flow rows keep their source `rowNumber`, `Decimal` amount, and currency string. `CashFlowCSVRow.description` maps to the model's `cashFlowDescription` property.

[`CSVRecordReader.swift`](../AssetFlow/Services/CSVRecordReader.swift) uses TabularData for logical CSV records and quoting, including escaped quotes and embedded newlines. It reads columns as strings before the app parses monetary values as `Decimal`. The async reader checks cancellation between its TabularData passes and while materializing records; the async row parsers also check between rows and during duplicate detection.

The parser reports duplicate candidates within the raw CSV separately from structural errors. Import workflows recheck the *included, effective* rows after applying platform rules; `ImportViewModel` also checks conflicts with the target snapshot. A matching zero-valued snapshot asset can be replaced as a placeholder, while a matching nonzero asset blocks import. [`BusinessLogic.md`](BusinessLogic.md#duplicate-and-replacement-policy) owns the identity and conflict rules; the [CSV format section](#csv-import-format-specification) gives the file contract.

### CalculationService

[`CalculationService.swift`](../AssetFlow/Services/CalculationService.swift) exposes pure `Decimal` calculations. Monetary inputs and outputs are in the caller's chosen currency; return and allocation ratios have different scales.

| Call                                                            | Result contract                                                                                                                 |
| --------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| `growthRate(beginValue:endValue:)`                              | `Decimal?` fraction, so `0.10` means 10%; `nil` when the beginning value is not positive.                                       |
| `modifiedDietzReturn(beginValue:endValue:cashFlows:totalDays:)` | `Decimal?` fraction; cash-flow tuples contain an amount and whole `daysSinceStart`. Invalid period or denominator yields `nil`. |
| `cumulativeTWR(periodReturns:)`                                 | `Decimal` fraction; an empty array yields zero.                                                                                 |
| `cagr(beginValue:endValue:years:)`                              | `Decimal?` fraction; `years` is a `Decimal` duration. Undefined inputs yield `nil`.                                             |
| `categoryAllocation(categoryValue:totalValue:)`                 | `Decimal` percentage on the 0–100 scale; a nonpositive total yields zero.                                                       |

The date boundaries, cash-flow signs, assumptions, and formulas belong in [`BusinessLogic.md`](BusinessLogic.md#portfolio-performance).

### DashboardCalculator

[DashboardCalculator](../AssetFlow/Services/DashboardCalculator.swift) takes value records with a display currency, calendar, and time zone. It runs off the main actor and returns summary cards, historical series, and the results for the supported performance periods together. It uses the shared currency conversion rules and computes asset and cash-flow availability separately. The Dashboard view model owns refresh and publication. [DashboardStoreReader](../AssetFlow/Services/DashboardStoreReader.swift) provides committed inputs from its own SwiftData context. The category chart requests a series for its selected metric when it appears or the metric changes.

### RebalancingCalculator

[`RebalancingCalculator.swift`](../AssetFlow/Services/RebalancingCalculator.swift) provides `RebalancingCalculator.calculate(categories:totalValue:uncategorizedValue:) -> RebalancingPlan`. Each `CategoryGoalAllocation` carries a category UUID, name, current `Decimal` balance, optional 0–100 percentage, and optional minimum in the display currency. `totalValue` and `uncategorizedValue` use that same currency. The returned status distinguishes feasible, no-goal, invalid, and infeasible plans; only feasible plans contain actionable targets. A target retains its source allocation, target value, minimum-binding flag, difference, and current minimum shortfall.

`CategoryGoalAssessmentService` is `@MainActor` because it reads snapshot and category models. `assess(snapshot:categories:displayCurrency:)` returns optional converted totals, per-category values and minimums, independent asset and goal conversion statuses, minimum states, and an optional plan. `requiredCurrencies(categories:displayCurrency:)` includes currencies needed solely for category minimums. `convertMinimum(amount:currency:snapshot:displayCurrency:) -> Decimal?` supports historical minimum overlays without making an allocation plan; `nil` means conversion is unavailable, not a zero minimum.

`RebalancingTransferPlanner.calculate(targets:total:)` accepts feasible targets and returns typed transfers (`sourceID`, `destinationID`, `Decimal` amount), actionable category IDs, and a residual. Transfers do not mutate holdings or create cash flows. [`BusinessLogic.md`](BusinessLogic.md#rebalancing-engine) owns feasibility, funding order, precision, and residual policy.

### CurrencyConversionService

[`CurrencyConversionService.swift`](../AssetFlow/Services/CurrencyConversionService.swift) converts snapshot amounts using the selected display currency and the snapshot's exchange-rate record. Empty asset or cash-flow currency means the current display currency for conversion; it is distinct from an unavailable rate.

The Assets list and asset detail use the same portfolio-share calculation. It returns an optional percentage and only returns a finite result. See [Asset Portfolio Share](BusinessLogic.md#asset-portfolio-share).

`totalValueReport(for:displayCurrency:exchangeRate:)` and `netCashFlowReport(for:displayCurrency:exchangeRate:)` return a `CurrencyConversionReport`:

| Field                              | Meaning                                                                                                                                                |
| ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `convertedTotal: Decimal?`         | Complete display-currency aggregate; `nil` when a required rate is missing, wrong-base, wrong-date, or incomplete. A valid zero remains `0`.           |
| `nativeTotals: [String: Decimal]`  | Original amounts grouped by effective currency, available even when conversion is incomplete. Asset and cash-flow reports have separate native totals. |
| `status: CurrencyConversionStatus` | `.notNeeded`, `.applied`, or `.missingRates([String])`. The missing-code list is sorted.                                                               |

The convenience `totalValue` and `netCashFlow` methods return `Decimal?`; `categoryValues` returns `[String: Decimal]?`. `convert(value:from:to:using:forSnapshotDate:) -> Decimal?` and `canConvert(from:to:using:forSnapshotDate:) -> Bool` require the rate date to match the snapshot when currencies differ. Aggregate reports additionally require the rate's base currency to match the display currency and coverage for every required currency. Callers must not replace a missing converted aggregate with a partial mixed-currency sum. Asset and cash-flow availability is computed independently.

`assetValueConversion` returns the asset report alongside the available converted values for individual records. It keys those values by the loaded record instances, and category allocation can reuse the result when the aggregate is complete. `status(for:displayCurrency:exchangeRate:)` checks coverage from the required currency codes without calculating monetary totals.

### SnapshotSummaryService

[`SnapshotSummaryService.swift`](../AssetFlow/Services/SnapshotSummaryService.swift) is `@MainActor`. Its snapshot fetch helpers accept either `ModelContext` or an injectable `ModelFetching`. Latest and latest-prior lookups use bounded fetch descriptors. Fetches throw `PersistenceError` on a SwiftData failure; an empty array or `nil` means a successful read found no matching snapshot.

`makeSummary(for:displayCurrency:)` and `makeSummaries(for:displayCurrency:)` compute shared display aggregates. The current `SnapshotSummary` type has a nonoptional `totalValue: Decimal`, category totals, and `platformValuesByID: [UUID: Decimal]` (excluding assets without a platform), plus `conversionStatus` and `nativeCurrencyTotals`. When asset conversion is incomplete, this helper stores zero and empty converted dictionaries. Consumers **must check `conversionStatus`** before interpreting that zero as an available portfolio total; the underlying `CurrencyConversionReport.convertedTotal` is `nil` in that case.

### SettingsService

[`SettingsService.swift`](../AssetFlow/Services/SettingsService.swift) is an `@Observable @MainActor` singleton. Changes to `mainCurrency`, `dateFormat`, `defaultPlatform`, `hideStaleAssets`, and `hideGroupedAssets` persist immediately to `UserDefaults`. Their defaults are `USD`, `.abbreviated`, an empty platform, `true`, and `false`, respectively. Platform ordering is stored on Platform records. The legacy name-order key is read only for migration. `createForTesting()` creates isolated storage; `createForTesting(userDefaults:)` uses a caller-supplied store. Only currency, date format, and default-platform preferences are transferred by the [backup format](#backup-interchange-format); the others remain unchanged on restore. `CurrencyService` separately caches the downloaded currency-name list in `UserDefaults`.

### AuthenticationService

[`AuthenticationService.swift`](../AssetFlow/Services/AuthenticationService.swift) is an `@Observable @MainActor` singleton for app-lock state and timeouts. `recordBackground(trigger:at:)` snapshots the trigger's timeout and retains the earliest finite deadline; ties preserve the existing event and Never contributes no deadline. Changing a timeout affects future events. Disabling app lock cancels the pending generation, clears queued events, and unlocks immediately. `evaluateOnBecomeActive()` first drains screen events, then checks the stored deadline and cancels it. Timer callbacks carry the pending generation's UUID and cannot affect a later cycle.

`LockClock` supplies the same elapsed-time coordinate for notification receipt, deadline comparison, and scheduler startup. Production uses `ContinuousClock`, including time spent asleep, mapped to a fixed Date origin; these Date values are internal coordinates, not changing civil time. Wall-clock corrections cannot shorten or extend a pending timeout. The scheduler sleeps for the remaining interval using Swift's continuous-clock sleep. A sleeping Mac cannot repaint windows until it resumes; activation also evaluates the deadline. `createForTesting(lockScheduler:clock:)` accepts deterministic time and scheduling effects. The optional `at:` argument must use that clock's coordinate.

The service owns `LockEventInbox`. Its mutex serializes notification receipt with settings capture, disablement, and successful authentication. Notifications received while disabled or authenticating are ignored. Activation's drain orders already-received events before its deadline check; later receipts belong to subsequent processing. Success clears the inbox under the same mutex, so delayed delivery callbacks cannot resurrect earlier events. A later event remains valid even when its timestamp equals or precedes an unlock's wall-clock timestamp.

`authenticate() async -> Bool` prevents overlapping attempts, creates a fresh `LAContext`, and evaluates `.deviceOwnerAuthentication`. Success cancels the pending generation, clears the inbox, unlocks, and records a wall-clock unlock date for diagnostics only. Failure or cancellation preserves lock state and suppresses automatic retries until a new background event. `authenticateIfActive()` additionally gates automatic prompts on activation and the retry flag. macOS chooses the available Touch ID, Apple Watch, or password method; the service does not choose an order. SwiftUI continues to request automatic authentication after presenting a locked overlay or receiving activation; those requests pass through the service's guards.

### Presentation and Chart Services

`RebalancingHelpPresentation` is a main-actor adapter from `CategoryGoalAssessment` and row inputs to `RebalancingHelpContent`, whose sections contain rows, bullets, and notes. `RebalancingHelpRow` keeps optional monetary currency and numeric text, formula, result flag, and suffix metadata separate from its complete display string. Optional monetary inputs preserve unavailable values. The adapter uses the assessed plan rather than recalculating allocation. [`UserInterfaceDesign.md`](UserInterfaceDesign.md) owns popover layout, currency headings, precision shown to users, and lock-aware interactions.

[`ChartDataService.swift`](../AssetFlow/Services/ChartDataService.swift) filters chart points relative to the latest point's date, rebases filtered cumulative TWR, and abbreviates axis labels. `abbreviatedLabel(for: Double)` is a display-only axis helper; monetary storage and calculations use `Decimal`. Chart presentation belongs in [`UserInterfaceDesign.md`](UserInterfaceDesign.md).

### ViewModel and Persistence Boundaries

`ImportViewModel` and `BulkEntryViewModel` are main-actor coordinators. They prepare imports asynchronously without changing SwiftData, then apply the confirmed mapping to the pending CSV bytes or worksheet. `ImportViewModel.executeImport() -> Snapshot?` performs final validation and model changes on the main actor; it returns `nil` if import is disabled or execution fails, and reports execution errors through `importError`. Bulk Entry replaces imported draft rows only after the replacement validates; its saved snapshot changes when the draft is saved. [`SPEC.md`](SPEC.md#41-import-flow) defines the user-facing import flow.

`ModelFetching` and `ModelContextFetcher` isolate SwiftData reads. `fetchModels(_:from:operation:)` wraps failures in `PersistenceError.fetchFailed` with the operation name. ViewModels that publish `DataLoadState` distinguish `.failed` from `.loaded` with an empty portfolio. Ordinary model edits use the shared context's autosave; restore has its own transaction boundary below. [`Architecture.md`](Architecture.md#state-observation-and-refresh) owns observation, refresh, and lifetime details.

### BackupService

[`BackupService.swift`](../AssetFlow/Services/BackupService.swift) exposes three async boundaries:

| Call                                                  | Actor and result                             | Effect                                                                                                                                 |
| ----------------------------------------------------- | -------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `exportBackup(to:modelContext:settingsService:)`      | `@MainActor async throws -> Void`            | Reads models and covered settings, serializes a v7 archive, then replaces or creates the destination after the archive is complete.    |
| `validateBackup(at:)`                                 | `nonisolated async throws -> BackupManifest` | Extracts and validates a ZIP without changing app data.                                                                                |
| `restoreFromBackup(at:modelContext:settingsService:)` | `@MainActor async throws -> Void`            | Validates first, then replaces model data and the covered settings. The source also has a defaulted checkpoint hook for restore tests. |

The main-actor façade turns SwiftData data into `Sendable` transfer records. CSV writing, extraction, parsing, and `/usr/bin/ditto` work run outside that actor. The process wrapper drains stderr while `ditto` runs and retains the last 4 KiB. Once the launched process exits, the reader stops without waiting for inherited stderr handles to close. Export failure uses the last nonempty diagnostic line, capped at 240 Unicode scalars, with an omission notice when output was shortened; extraction maps ordinary process failure to `BackupError.invalidArchive`. Cancellation terminates the launched process and completes with `CancellationError` after it exits. Errors also include `BackupError` cases for archive/layout, missing files, wrong headers, unsupported versions, validation issues, and restore failure. See [Backup Interchange Format](#backup-interchange-format) for exact bytes and compatibility.

## CSV Import Format Specification

Bulk Entry also accepts `.xlsx` for both the asset and cash-flow schemas below. [`XLSXWorksheetReader.swift`](../AssetFlow/Services/XLSXWorksheetReader.swift) reads workbook parts with ZIPFoundation and Foundation’s XML parser. Cell references are validated against Excel’s row and column limits before use. Excel text escapes are decoded in each shared or inline text run and in saved formula strings. Text runs are joined in their original order. A saved empty formula string is treated as blank. A shared-string cell with no value and no formula is treated as blank. Nonempty shared-string indices must refer to a valid entry. Boolean cells become `TRUE` or `FALSE` so monetary validation rejects them. The mapping preview shows columns with a header or a data value. Preview and confirmation reuse the same decoded worksheet, preserving its original column and row numbers. Worksheet rows store only populated cells, and preview sizing visits those cells directly. Monetary fields reject typed dates and numeric cells whose active Excel format section displays a date or time, including system and era-year formats. Scientific formats remain numeric. A section is selected by comparing its conditions or sign rules against the saved cell value. The shared Decimal parser validates the complete numeric token after currency and grouping normalization. The [Bulk Entry workbook requirements](SPEC.md#41-import-flow) define how sheets and formulas are handled.

User-import CSV is distinct from the internal CSV files in a ZIP backup. It is UTF-8 with an optional UTF-8 BOM, a comma delimiter, and a header row. Quoted fields can contain commas, doubled quotes, or newlines. Empty lines are ignored. Canonical headers are matched without regard to case or surrounding whitespace; unused columns produce warnings in the automatic header path and are skipped by a confirmed mapping. `CSVRecordReader` reports malformed structure with source row and column context.

Amounts are parsed as `Decimal` after trimming whitespace, removing the supported currency-symbol characters and comma grouping separators. A value with commas must be quoted in CSV. Invalid or absent numbers are errors; zero and negative values are accepted with the warnings below. User-import files contain no snapshot date: the importing workflow selects the date.

### Asset CSV

| Canonical column | Requirement | Value                                                                                                                                                                                                         |
| ---------------- | ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Asset Name`     | Required    | Nonempty asset name.                                                                                                                                                                                          |
| `Market Value`   | Required    | `Decimal` monetary amount; zero or negative values produce warnings.                                                                                                                                          |
| `Platform`       | Optional    | Asset platform; an import-level platform and its apply mode can change the effective platform.                                                                                                                |
| `Currency`       | Optional    | Asset currency code; a blank value preserves an existing asset currency or uses the display currency for a new asset's conversion. The import workflow validates nonblank codes against supported currencies. |

`Asset Name` and `Platform` form the normalized asset identity after platform handling. See [`BusinessLogic.md`](BusinessLogic.md#duplicate-and-replacement-policy) for duplicate and zero-placeholder policy.

```csv
Asset Name,Market Value,Platform,Currency
AAPL,"15,000.25",Interactive Brokers,USD
TSMC,500000,Fubon,TWD
```

### Cash Flow CSV

| Canonical column | Requirement | Value                                                                                                                                                                                           |
| ---------------- | ----------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Description`    | Required    | Nonempty cash-flow description.                                                                                                                                                                 |
| `Amount`         | Required    | `Decimal` amount; positive is an external contribution, negative a withdrawal, and zero produces a warning.                                                                                     |
| `Currency`       | Optional    | Operation currency code; blank uses the display currency for conversion. The current cash-flow import does not reject a nonblank code solely because it is absent from the app's currency list. |

Descriptions are checked for duplicates within the CSV and against the target snapshot. [`BusinessLogic.md`](BusinessLogic.md#duplicate-and-replacement-policy) owns the conflict rule.

```csv
Description,Amount,Currency
External contribution,50000,TWD
External withdrawal,-10000,TWD
```

### Column Mapping

`CSVParsingService.autoDetectMapping(headers:schema:)` matches canonical columns case-insensitively after trimming surrounding whitespace. `CSVImportPreparationService.prepare(data:schema:)` parses immediately when all required columns are found; otherwise it returns `.needsMapping` with raw headers, every parsed data row in its `sampleRows` field, and a partial mapping. The user confirms a `CSVColumnMapping` from canonical columns to original column indices; every required field must be assigned once. The same flow is used by Import and Bulk Entry, including Bulk Entry's `.assetWithoutPlatform` schema. Confirmation applies the mapping to the same CSV bytes or decoded worksheet used for the preview.

`CSVColumnMapping.remapped(to:)` validates the saved assignments and matches the complete header set after trimming surrounding whitespace and ignoring case. Both header lists must contain only unique, nonblank names. When columns are reordered, it derives new indices by header name before use.

For mapped asset files in Bulk Entry, the parser reads the canonical `Platform` header from the current file for [platform filtering](BusinessLogic.md#bulk-entry), including when reusing a saved mapping. Direct and mapped asset imports use the same header lookup, including surrounding whitespace inside quoted headers. The platform section supplies the destination, and the source `Platform` column is reserved for filtering. Bulk Entry rejects multiple headers that match `Platform` after trimming whitespace and ignoring case.

Raw duplicate candidates and row diagnostics survive mapping. Import and Bulk Entry then validate the effective included rows using their respective platform and snapshot context. A blocking error prevents the operation; a warning alone does not.

## Platform Operations

[`PlatformService.swift`](../AssetFlow/Services/PlatformService.swift) is a main-actor utility for resolving normalized names, validating rename conflicts, deleting unreferenced platforms, and migrating legacy ordering. `reconcileDisplayOrder(_:)` accepts all platform records and assigns positions to visible records whose `displayOrder` is `Int.max` (unresolved). It preserves established positions, including hidden records, and appends each newly visible batch in normalized-name order. Hidden unresolved records remain unassigned. If appended positions would reach the sentinel, it first compacts established positions without changing their relative order. It makes no changes when there are no additions and relies on the context's normal autosave. The list ViewModel calls it after successful source reads and before publishing rows.

A valid rename first assigns distinct positions in the current display order, including hidden platforms, so changing a tie-breaking name cannot reorder the list. Rename updates the default import text when it matches the old normalized name; unrelated or new-platform text remains a valid preference. Import and Bulk Entry preload platform records before writes and use `PlatformResolutionLookup` within the synchronous save, avoiding per-row fetches. Asset edits resolve new-name input and check conflicts by platform UUID before changing model fields. `AssetResolutionLookup` keys saved assets by normalized asset name and optional platform UUID; its string overloads resolve text at the input boundary. Bulk Entry groups and targets rows using `BulkEntryPlatform` identity (persisted UUID, draft UUID, or unassigned), and resolves draft names before duplicate validation and model insertion.

## Backup Interchange Format

The current export format is **v7**. Restore accepts **v1–v7**. [`BackupTypes.swift`](../AssetFlow/Services/BackupTypes.swift) defines transfer records and ordered headers; [`BackupService+Export.swift`](../AssetFlow/Services/BackupService+Export.swift) writes them; [`BackupService+Parsing.swift`](../AssetFlow/Services/BackupService+Parsing.swift) chooses headers by manifest version.

### Archive and Manifest

The canonical ZIP places `manifest.json` and CSV files at its root. Restore also accepts one immediate enclosing directory containing the manifest. It does not recursively search deeper or choose between multiple candidate backup roots.

`manifest.json` exports `formatVersion` (integer), `exportTimestamp` (ISO 8601 timestamp with timezone), and `appVersion` (nonempty string). The exporter uses `ISO8601DateFormatter`. Restore accepts valid Internet-date-time timestamps with `Z` or a numeric timezone, including fractional seconds. Missing or mistyped required JSON keys fail decoding; additional manifest keys are ignored by the decoder. An unsupported `formatVersion` is rejected.

For example, a v7 manifest can contain:

```json
{"formatVersion":7,"exportTimestamp":"2026-10-14T10:30:00Z","appVersion":"0.7.1"}
```

The six shared portfolio and settings CSV files below are required for every supported version. V5 and later require `platforms.csv`. V7 requires `asset_groups.csv` and `asset_group_memberships.csv`, including for an empty portfolio. `exchange_rates.csv` is exported in v7, is optional on restore for v3–v7, and is not accepted for v1/v2. An absent optional rate file restores no stored rates; it does not invent rates.

### Exact Ordered CSV Headers

Headers are case-sensitive and ordered. A v7 export uses these exact header lines:

| File                          | v7 header                                                                                     |
| ----------------------------- | --------------------------------------------------------------------------------------------- |
| `categories.csv`              | `id,name,targetAllocationPercentage,displayOrder,minimumBalanceAmount,minimumBalanceCurrency` |
| `platforms.csv`               | `id,name,displayOrder,assetCSVMappingBase64`                                                  |
| `assets.csv`                  | `id,name,platformID,categoryID,currency`                                                      |
| `asset_groups.csv`            | `id,name`                                                                                     |
| `asset_group_memberships.csv` | `assetID,groupID`                                                                             |
| `snapshots.csv`               | `id,date,createdAt`                                                                           |
| `snapshot_asset_values.csv`   | `snapshotID,assetID,marketValue`                                                              |
| `cash_flow_operations.csv`    | `id,snapshotID,description,amount,currency`                                                   |
| `settings.csv`                | `key,value`                                                                                   |
| `exchange_rates.csv`          | `snapshotID,baseCurrency,fetchDate,isFallback,ratesJSON`                                      |

For v1–v4 restore, `platforms.csv` is not model input; use the v7 headers above unless the file and version appear here. These are the complete replacement header lines:

| Restore version | File                       | Header instead of v7                              |
| --------------- | -------------------------- | ------------------------------------------------- |
| v5              | `platforms.csv`            | `id,name,displayOrder`                            |
| v1              | `categories.csv`           | `id,name,targetAllocationPercentage`              |
| v2–v3           | `categories.csv`           | `id,name,targetAllocationPercentage,displayOrder` |
| v3–v4           | `assets.csv`               | `id,name,platform,categoryID,currency`            |
| v1–v2           | `assets.csv`               | `id,name,platform,categoryID`                     |
| v1–v2           | `cash_flow_operations.csv` | `id,snapshotID,description,amount`                |

`exchange_rates.csv` is not accepted in v1/v2. In v3 it may be absent; when present, its header is the v7 header above. Thus each supported version has an exact header for every accepted file without relying on model-property names.

V5 and later preserve platform UUIDs, names, and display order, including empty hidden platforms. `assets.csv.platformID` is empty for no platform and otherwise must reference `platforms.csv`. Platform names must be nonempty and unique after trimming, whitespace collapse, and lowercasing; display order must be a nonnegative integer. Legacy platform strings are resolved with the same normalization. In V6 and later the optional `assetCSVMappingBase64` field contains Base64-encoded UTF-8 JSON with a `headers` array and an `assignments` object from canonical asset field names to zero-based indices. Invalid mappings reject the backup. An empty field or a pre-V6 backup restores no mapping.

V7 stores empty and populated groups in `asset_groups.csv`. Group IDs are unique UUIDs, and group names must be nonblank and unique after normalization. Each membership references an existing asset and group, and each asset may appear at most once in the membership file. Export derives memberships from the same fetched holdings written to `assets.csv`, so a holding omitted because of a pending deletion contributes no membership. Restoring v1–v6 removes existing groups and restores the archived holdings ungrouped.

The cash-flow backup field is `description` even though the SwiftData model property is `cashFlowDescription`. Restoring v1 categories supplies `displayOrder = 0`. Restoring pre-v4 categories supplies no minimum amount or currency. Restoring v1/v2 assets and cash flows supplies an empty currency, which retains display-currency inheritance.

### Field Encoding and Settings

The writer uses UTF-8 CSV with LF record separators. Text containing a comma, quote, CR, or LF is quoted, with quotes doubled. The shared reader also accepts CRLF records and a trailing empty field. UUIDs use their standard string form. Snapshot and rate dates use ISO 8601 timestamps with timezone. Monetary values, target percentages, and rates remain `Decimal` values; the CSV writer emits decimal text without display rounding, while restore accepts strict numeric decimal text, including an exponent, without currency symbols or grouping separators. `targetAllocationPercentage` is on the 0–100 scale.

An empty field represents an absent optional `platformID`, `categoryID`, target percentage, or minimum pair. Empty asset and cash-flow currency strings are meaningful inherited-currency values. The minimum amount and currency must both be empty or form a valid pair. `isFallback` is the lowercase literal `true` or `false`. `ratesJSON` is base64-encoded JSON for a nonempty `[String: Decimal]` rate dictionary with positive finite values; a restored fallback flag does not itself establish an active stale-rate fallback.

`settings.csv` contains exactly one row for each key:

| Key               | Value                                           | Restore effect                          |
| ----------------- | ----------------------------------------------- | --------------------------------------- |
| `displayCurrency` | Nonempty currency string                        | Sets `SettingsService.mainCurrency`.    |
| `dateFormat`      | `numeric`, `abbreviated`, `long`, or `complete` | Sets `SettingsService.dateFormat`.      |
| `defaultPlatform` | String, which may be empty                      | Sets `SettingsService.defaultPlatform`. |

For example, a valid `settings.csv` for an empty default platform is:

```csv
key,value
displayCurrency,USD
dateFormat,abbreviated
defaultPlatform,
```

Unknown, missing, or duplicate settings keys are rejected. Other preferences, including stale-asset visibility, grouped-asset visibility, app-lock settings, and the cached currency list, are not exported and remain unchanged on restore. Platform order is part of the platform model data and is replaced with that graph. Other archive entries are not imported as model data. An exchange-rate file in v1/v2, wrong-version CSV headers, and invalid required fields are rejected; extra manifest keys do not extend the format.

### Validation and Restore Boundary

Restore extracts the ZIP with `/usr/bin/ditto` before parsing. It then requires each named file to be a regular, nonsymlink file, limits `manifest.json` to 1 MiB and each CSV to 128 MiB, and checks UTF-8, exact headers, record arity, scalar values, IDs, normalized identities, and cross-file references. These are **post-extraction per-file checks**; they do not impose a pre-extraction ZIP-size or total expansion limit. [`SecurityAndPrivacy.md`](SecurityAndPrivacy.md) owns archive threat analysis and limits.

Validation produces typed transfer records. Syntax, archive, file, and header failures can stop immediately; recoverable row issues are collected with file, row, and column context. `validateBackup(at:)` returns the manifest only after the whole backup validates. It never mutates app data.

`restoreFromBackup` validates before changing the live graph. It saves any already-pending `ModelContext` changes as a rollback point, suspends autosave, and replaces the graph in a main-actor transaction. A deletion, insertion, or save failure rolls the context back to that point; backed-up `UserDefaults` settings are applied only after the transaction succeeds. Thus a failed restore does not apply replacement records or backed-up settings, though the preexisting pending context changes may have been saved at the checkpoint. Export writes a temporary archive and moves or replaces the destination only after ZIP creation succeeds.

## Exchange Rate Integration

### ExchangeRateService

[`ExchangeRateService.swift`](../AssetFlow/Services/ExchangeRateService.swift) is a stateful `@unchecked Sendable` service. By default it loads data through the supplied `URLSession` (or `.shared`) and coalesces rate requests through an app-wide coordinator. Tests can inject a request loader and a separate coordinator per service without changing production coalescing. It uses these provider paths:

| Request                 | URL and response                                                                                                                                                                     |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Rates for date and base | `https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@{YYYY-MM-DD}/v1/currencies/{base}.min.json` → JSON with `date` and a base-code object mapping target codes to numeric rates. |
| Currency names          | `https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies.min.json` → JSON mapping currency codes to names.                                                       |

`fetchRates(for:baseCurrency:) async throws -> [String: Decimal]` lowercases the base, formats the requested date from Gregorian calendar components in the service's current timezone, and decodes rates directly as `Decimal`. It requires a successful HTTP response, an exact response-date match, a base-code object, and nonempty positive finite rates. A 404 yields `ExchangeRateError.ratesNotFound`; other network or response failures use the service's typed errors. There is no app-specific timeout override; the default loader uses the supplied session's request behavior.

Requests with the same date/base key share in-flight work. Each caller retains its own cancellation: cancelling one waiter does not cancel another, and cancelling the last waiter cancels the network task. A cancelled caller checks cancellation before accepting a result. An optional coordinator observer reports the waiter count after registration; tests use it to confirm that a second caller has joined before releasing a held request or cancelling the first caller. Production leaves the observer unset.

`fetchMissingRates(snapshots:displayCurrency:modelContext:) async -> [ExchangeRateFetchResult]` runs on the main actor because it reads categories and updates `ExchangeRate` models. It includes non-display asset, cash-flow, and configured goal-minimum currencies in each snapshot's requirements. A stored rate is reused only if its base currency, Gregorian snapshot date, and coverage of every required currency are valid. Otherwise snapshots are fetched sequentially and a valid record is inserted or refreshed. Each visited snapshot receives `.notNeeded`, `.cached`, `.fetched`, `.failed(message)`, or `.cancelled`. A category-fetch failure yields failed results for the input snapshots; cancellation during the loop stops it, so later snapshots have no result. The current app-shell and post-restore callers discard these result values; dependent conversions still expose missing-rate status through their own reports.

`fetchCurrencyList() async throws -> [String: String]` supplies [`CurrencyService.swift`](../AssetFlow/Services/CurrencyService.swift). That main-actor observable service starts with a cached list or built-in fallback and keeps the existing list if loading fails; success updates the `UserDefaults` cache. Snapshot rates remain separate SwiftData records. Failed or unavailable rate requests never justify substituting another date's rate. [`BusinessLogic.md`](BusinessLogic.md#currency-conversion) defines the resulting calculation availability.

## Error Handling Patterns

The boundary determines how an error is represented:

| Boundary                               | Failure contract                                                                                                                                                                      |
| -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Synchronous user CSV parsing           | `CSVParseResult.errors` and `warnings`; malformed records and rows carry localized diagnostics.                                                                                       |
| Async file read and CSV preparation    | Throws for file access or cancellation; ordinary parse problems remain in `CSVParseResult`.                                                                                           |
| Model fetch                            | Throws `PersistenceError` with operation context; no-record is a successful empty result.                                                                                             |
| Calculation and conversion             | Undefined or unavailable results use `nil` or a typed status; zero remains a valid number.                                                                                            |
| Exchange-rate fetching                 | Individual requests throw; batch results carry per-snapshot statuses for visited snapshots.                                                                                           |
| Backup export, validation, and restore | Throw on persistence, I/O, validation, or cancellation; backup-format failures use `BackupError`, whose validation issues identify the affected file, row, and column when available. |

ViewModels translate these contracts into screen state. A persistence failure must not be treated as an empty portfolio, and a missing rate must not be treated as a zero amount. [`UserInterfaceDesign.md`](UserInterfaceDesign.md) owns user-facing placement and wording; [`SecurityAndPrivacy.md`](SecurityAndPrivacy.md) owns sensitive-data logging rules.

## App Version and Build Metadata

`Constants.AppInfo` reads `CFBundleShortVersionString`, `CFBundleVersion`, and custom `AppCommit` from the built app's `Info.plist`. The backup manifest records the runtime app version as `appVersion`; its separate `formatVersion` governs archive compatibility. [`DevelopmentGuide.md`](DevelopmentGuide.md#app-version-metadata) owns version synchronization, build-phase injection, and release procedures.

## References

- [`SPEC.md`](SPEC.md) — intended product behavior and acceptance criteria
- [`Architecture.md`](Architecture.md) — service lifetimes, actor boundaries, and refresh
- [`BusinessLogic.md`](BusinessLogic.md) — calculations, import policy, and rebalancing
- [`DataModel.md`](DataModel.md) — stored entity definitions
- [`UserInterfaceDesign.md`](UserInterfaceDesign.md) — import and presentation interactions
- [`SecurityAndPrivacy.md`](SecurityAndPrivacy.md) — file and network trust boundaries
