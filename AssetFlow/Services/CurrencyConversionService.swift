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

nonisolated enum CurrencyConversionStatus: Equatable, Sendable {
  case notNeeded
  case applied
  case missingRates([String])

  var missingCurrencies: [String] {
    if case .missingRates(let currencies) = self {
      return currencies
    }
    return []
  }

  var isComplete: Bool {
    switch self {
    case .notNeeded, .applied:
      return true

    case .missingRates:
      return false
    }
  }

  static func merged(_ statuses: [CurrencyConversionStatus]) -> CurrencyConversionStatus {
    let missing = Set(statuses.flatMap(\.missingCurrencies)).sorted()
    if !missing.isEmpty { return .missingRates(missing) }
    return statuses.contains(.applied) ? .applied : .notNeeded
  }

  var unavailableMessage: String? {
    guard case .missingRates(let currencies) = self else { return nil }
    let formattedCurrencies = currencies.map { $0.uppercased() }.joined(separator: ", ")
    return String(
      localized: "Not available due to missing exchange rates: \(formattedCurrencies).",
      table: "Services"
    )
  }
}

struct CurrencyConversionReport: Equatable, Sendable {
  let convertedTotal: Decimal?
  let nativeTotals: [String: Decimal]
  let status: CurrencyConversionStatus
}

/// Stateless service for currency conversion using exchange rates.
///
/// Conversion methods return an optional converted value. Callers must preserve native
/// currency totals and surface `CurrencyConversionStatus` when a required rate is absent.
enum CurrencyConversionService {

  static func totalValueReport(
    for snapshot: Snapshot,
    displayCurrency: String,
    exchangeRate: ExchangeRate?
  ) -> CurrencyConversionReport {
    assetValueConversion(
      for: snapshot.assetValues ?? [], displayCurrency: displayCurrency,
      exchangeRate: exchangeRate, snapshotDate: snapshot.date, individualValues: .discard
    ).report
  }

  struct AssetValueConversion {
    let report: CurrencyConversionReport
    let convertedValues: [ObjectIdentifier: Decimal]
  }

  nonisolated enum IndividualAssetValues {
    case discard
    case completeOnly
    case includePartial
  }

  /// Supplies the aggregate report and each available amount for snapshot detail.
  static func assetValueConversion(
    for assetValues: [SnapshotAssetValue],
    displayCurrency: String,
    exchangeRate: ExchangeRate?,
    snapshotDate: Date
  ) -> AssetValueConversion {
    assetValueConversion(
      for: assetValues, displayCurrency: displayCurrency, exchangeRate: exchangeRate,
      snapshotDate: snapshotDate, individualValues: .includePartial)
  }

  private static func assetValueConversion(
    for assetValues: [SnapshotAssetValue],
    displayCurrency: String,
    exchangeRate: ExchangeRate?,
    snapshotDate: Date,
    individualValues: IndividualAssetValues
  ) -> AssetValueConversion {
    let inputs = assetValues.map { value in
      let asset = value.asset
      return Holding(assetID: asset?.id, currency: asset?.currency, amount: value.marketValue)
    }
    let (report, values) = assetValueConversion(
      for: inputs, displayCurrency: displayCurrency, individualValues: individualValues
    ) {
      guard let exchangeRate, exchangeRate.matchesDate(snapshotDate) else { return nil }
      return exchangeRate.values
    }
    var converted: [ObjectIdentifier: Decimal] = [:]
    for (index, value) in values {
      converted[ObjectIdentifier(assetValues[index])] = value
    }
    return AssetValueConversion(report: report, convertedValues: converted)
  }

  nonisolated struct Holding: Sendable {
    let assetID: UUID?
    let currency: String?
    let amount: Decimal
  }

  nonisolated static func assetValueConversion(
    for holdings: [Holding],
    displayCurrency: String,
    individualValues: IndividualAssetValues,
    matchingRate: () -> ExchangeRateValues?
  ) -> (CurrencyConversionReport, [Int: Decimal]) {
    let display = displayCurrency.lowercased()
    // SwiftData relationship order is unspecified. Preserve deterministic total summation.
    let entries = holdings.enumerated().map { index, holding in
      (
        index: index, sortKey: holding.assetID?.uuidString ?? "",
        currency: effectiveCurrency(holding.currency, displayCurrency: display),
        amount: holding.amount
      )
    }.sorted { $0.sortKey < $1.sortKey }

    var nativeTotals: [String: Decimal] = [:]
    for entry in entries {
      nativeTotals[entry.currency, default: 0] += entry.amount
    }
    let requiredCurrencies = Set(nativeTotals.keys).subtracting([display])
    let rate = requiredCurrencies.isEmpty ? nil : matchingRate()
    let status = conversionStatus(
      requiredCurrencies: requiredCurrencies, displayCurrency: display, matchingRate: rate)

    var convertedValues: [Int: Decimal] = [:]
    var convertedTotal: Decimal?
    if status == .notNeeded && individualValues == .discard {
      convertedTotal = nativeTotals[display] ?? 0
    } else if status.isComplete || individualValues == .includePartial {
      var total: Decimal = 0
      for entry in entries {
        let converted =
          entry.currency == display
          ? entry.amount : rate?.convert(value: entry.amount, from: entry.currency, to: display)
        if let converted {
          if status.isComplete { total += converted }
          if individualValues != .discard {
            convertedValues[entry.index] = converted
          }
        }
      }
      if status.isComplete { convertedTotal = total }
    }
    return (
      CurrencyConversionReport(
        convertedTotal: convertedTotal, nativeTotals: nativeTotals, status: status),
      convertedValues
    )
  }

  nonisolated struct CashFlow: Sendable {
    let currency: String
    let amount: Decimal
  }

  static func netCashFlowReport(
    for snapshot: Snapshot,
    displayCurrency: String,
    exchangeRate: ExchangeRate?
  ) -> CurrencyConversionReport {
    let operations = (snapshot.cashFlowOperations ?? []).map {
      CashFlow(currency: $0.currency, amount: $0.amount)
    }
    return netCashFlowReport(for: operations, displayCurrency: displayCurrency) {
      guard let exchangeRate, exchangeRate.matchesDate(snapshot.date) else { return nil }
      return exchangeRate.values
    }
  }

  nonisolated static func netCashFlowReport(
    for operations: [CashFlow],
    displayCurrency: String,
    matchingRate: () -> ExchangeRateValues?
  ) -> CurrencyConversionReport {
    let display = displayCurrency.lowercased()
    let entries = operations.map {
      (currency: effectiveCurrency($0.currency, displayCurrency: display), amount: $0.amount)
    }
    var nativeTotals: [String: Decimal] = [:]
    for entry in entries {
      nativeTotals[entry.currency, default: 0] += entry.amount
    }

    let requiredCurrencies = Set(nativeTotals.keys).subtracting([display])
    let rate = requiredCurrencies.isEmpty ? nil : matchingRate()
    let status = conversionStatus(
      requiredCurrencies: requiredCurrencies, displayCurrency: display, matchingRate: rate)
    guard status.isComplete else {
      return CurrencyConversionReport(
        convertedTotal: nil, nativeTotals: nativeTotals, status: status)
    }

    let convertedTotal = entries.reduce(Decimal(0)) { total, entry in
      let converted =
        entry.currency == display
        ? entry.amount : rate?.convert(value: entry.amount, from: entry.currency, to: display)
      return total + (converted ?? 0)
    }

    return CurrencyConversionReport(
      convertedTotal: convertedTotal, nativeTotals: nativeTotals, status: status)
  }

  static func status(
    for snapshot: Snapshot,
    displayCurrency: String,
    exchangeRate: ExchangeRate?
  ) -> CurrencyConversionStatus {
    let display = displayCurrency.lowercased()
    let required = requiredCurrencies(for: snapshot, displayCurrency: display)
    let rate = matchingRate(exchangeRate, for: snapshot.date, requiredCurrencies: required)
    return conversionStatus(
      requiredCurrencies: required, displayCurrency: display, matchingRate: rate?.values)
  }

  static func requiredCurrencies(for snapshot: Snapshot, displayCurrency: String) -> Set<String> {
    let display = displayCurrency.lowercased()
    var currencies = Set<String>()
    for value in snapshot.assetValues ?? [] {
      currencies.insert(effectiveCurrency(value.asset?.currency, displayCurrency: display))
    }
    for operation in snapshot.cashFlowOperations ?? [] {
      currencies.insert(effectiveCurrency(operation.currency, displayCurrency: display))
    }
    currencies.remove(display)
    return currencies
  }

  static func nativeTotals(
    for snapshot: Snapshot,
    displayCurrency: String
  ) -> [String: Decimal] {
    totalValueReport(for: snapshot, displayCurrency: displayCurrency, exchangeRate: nil)
      .nativeTotals
  }

  private static func matchingRate(
    _ exchangeRate: ExchangeRate?, for date: Date, requiredCurrencies: Set<String>
  ) -> ExchangeRate? {
    guard !requiredCurrencies.isEmpty, let exchangeRate, exchangeRate.matchesDate(date)
    else { return nil }
    return exchangeRate
  }

  private nonisolated static func conversionStatus(
    requiredCurrencies: Set<String>,
    displayCurrency: String,
    matchingRate: ExchangeRateValues?
  ) -> CurrencyConversionStatus {
    guard !requiredCurrencies.isEmpty else { return .notNeeded }
    guard let matchingRate, matchingRate.baseCurrency.lowercased() == displayCurrency else {
      return .missingRates(requiredCurrencies.sorted())
    }
    let missing = matchingRate.missingCurrencies(requiredCurrencies)
    return missing.isEmpty ? .applied : .missingRates(missing)
  }

  private nonisolated static func effectiveCurrency(
    _ currency: String?, displayCurrency: String
  ) -> String {
    let normalized = currency?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    return normalized.isEmpty ? displayCurrency : normalized
  }

  /// Converts one recorded holding using the snapshot's display-currency rate record.
  static func convertedAssetValue(
    _ assetValue: SnapshotAssetValue, in snapshot: Snapshot, displayCurrency: String
  ) -> Decimal? {
    let display = displayCurrency.lowercased()
    let currency = effectiveCurrency(assetValue.asset?.currency, displayCurrency: display)
    let rate = snapshot.exchangeRate
    guard currency == display || rate?.baseCurrency.lowercased() == display else { return nil }
    let converted = convert(
      value: assetValue.marketValue, from: currency, to: display, using: rate,
      forSnapshotDate: snapshot.date)
    return converted.flatMap { $0.isFinite ? $0 : nil }
  }

  /// Converts a value from one currency to another.
  ///
  /// Returns nil when a required exchange rate is unavailable.
  /// The exchange rate must match the date of the snapshot being converted.
  static func convert(
    value: Decimal,
    from: String,
    to: String,
    using exchangeRate: ExchangeRate?,
    forSnapshotDate snapshotDate: Date
  ) -> Decimal? {
    let fromLower = from.lowercased()
    let toLower = to.lowercased()

    guard fromLower != toLower else { return value }
    guard let exchangeRate else { return nil }
    guard exchangeRate.matchesDate(snapshotDate) else {
      return nil
    }
    return exchangeRate.convert(value: value, from: fromLower, to: toLower)
  }

  /// Computes total portfolio value for a snapshot, converting each asset's value
  /// from its native currency to the display currency.
  static func totalValue(
    for snapshot: Snapshot,
    displayCurrency: String,
    exchangeRate: ExchangeRate?
  ) -> Decimal? {
    totalValueReport(
      for: snapshot, displayCurrency: displayCurrency, exchangeRate: exchangeRate
    ).convertedTotal
  }

  /// Calculates one recorded asset's percentage of a complete converted snapshot total.
  static func portfolioShare(
    for assetValue: SnapshotAssetValue,
    in snapshot: Snapshot,
    displayCurrency: String,
    convertedTotal: Decimal?
  ) -> Decimal? {
    guard convertedTotal != nil else { return nil }
    let currency = effectiveCurrency(assetValue.asset?.currency, displayCurrency: displayCurrency)
    return convert(
      value: assetValue.marketValue,
      from: currency,
      to: displayCurrency,
      using: snapshot.exchangeRate,
      forSnapshotDate: snapshot.date
    ).flatMap { portfolioShare(convertedValue: $0, convertedTotal: convertedTotal) }
  }

  static func portfolioShare(convertedValue: Decimal, convertedTotal: Decimal?) -> Decimal? {
    guard let convertedTotal, convertedTotal.isFinite, convertedTotal > 0 else { return nil }
    let share = convertedValue / convertedTotal * 100
    return share.isFinite ? share : nil
  }

  /// Computes net cash flow for a snapshot, converting each operation's amount
  /// from its currency to the display currency.
  static func netCashFlow(
    for snapshot: Snapshot,
    displayCurrency: String,
    exchangeRate: ExchangeRate?
  ) -> Decimal? {
    netCashFlowReport(
      for: snapshot, displayCurrency: displayCurrency, exchangeRate: exchangeRate
    ).convertedTotal
  }

  /// Groups asset values by category name, converting each to display currency.
  ///
  /// Assets without a category are grouped under an empty string key.
  static func categoryValues(
    for snapshot: Snapshot,
    displayCurrency: String,
    exchangeRate: ExchangeRate?
  ) -> [String: Decimal]? {
    let assetValues = snapshot.assetValues ?? []
    let conversion = assetValueConversion(
      for: assetValues, displayCurrency: displayCurrency, exchangeRate: exchangeRate,
      snapshotDate: snapshot.date, individualValues: .completeOnly)
    return categoryValues(for: assetValues, conversion: conversion)
  }

  static func categoryValues(
    for assetValues: [SnapshotAssetValue], conversion: AssetValueConversion
  ) -> [String: Decimal]? {
    guard conversion.report.status.isComplete else { return nil }

    var result: [String: Decimal] = [:]
    for assetValue in assetValues {
      let categoryName = assetValue.asset?.category?.name ?? ""
      let converted = conversion.convertedValues[ObjectIdentifier(assetValue)] ?? 0
      result[categoryName, default: 0] += converted
    }
    return result
  }

  /// Checks whether conversion is possible between two currencies.
  static func canConvert(
    from: String,
    to: String,
    using exchangeRate: ExchangeRate?,
    forSnapshotDate snapshotDate: Date
  ) -> Bool {
    let fromLower = from.lowercased()
    let toLower = to.lowercased()

    guard fromLower != toLower else { return true }
    guard let exchangeRate else { return false }
    guard exchangeRate.matchesDate(snapshotDate) else {
      return false
    }
    return exchangeRate.convert(value: Decimal(1), from: fromLower, to: toLower) != nil
  }
}
