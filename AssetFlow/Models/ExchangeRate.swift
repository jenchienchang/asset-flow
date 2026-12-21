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
final class ExchangeRate {
  var baseCurrency: String
  var ratesJSON: Data
  var fetchDate: Date
  var isFallback: Bool

  @Relationship
  var snapshot: Snapshot?

  @Transient
  private var _cachedRates: [String: Decimal]?

  init(
    baseCurrency: String,
    ratesJSON: Data,
    fetchDate: Date,
    isFallback: Bool = false
  ) {
    self.baseCurrency = baseCurrency
    self.ratesJSON = ratesJSON
    self.fetchDate = fetchDate
    self.isFallback = isFallback
    self.snapshot = nil
  }

  /// Decoded rates dictionary from JSON (cached after first access).
  var rates: [String: Decimal] {
    if let cached = _cachedRates {
      return cached
    }
    let normalized = ExchangeRateValues.decode(ratesJSON)
    _cachedRates = normalized
    return normalized
  }

  /// Returns currencies that cannot be converted using this rate record.
  func missingCurrencies(_ currencies: Set<String>) -> [String] {
    values.missingCurrencies(currencies)
  }

  /// Whether this record contains usable rates for every requested currency.
  func supportsAll(_ currencies: Set<String>) -> Bool {
    missingCurrencies(currencies).isEmpty
  }

  /// Whether this record was fetched for the same calendar date as the snapshot.
  ///
  /// Exchange-rate records are used for historical snapshots, so a complete rate
  /// dictionary from another date must not be treated as valid for this snapshot.
  func matchesDate(_ date: Date, timeZone: TimeZone = .current) -> Bool {
    ExchangeRateValues.matchesDate(fetchDate, date, timeZone: timeZone)
  }

  /// Updates rate data in-place and clears the decoded cache.
  func updateRates(baseCurrency: String, ratesJSON: Data, fetchDate: Date) {
    self.baseCurrency = baseCurrency
    self.ratesJSON = ratesJSON
    self.fetchDate = fetchDate
    self.isFallback = false
    self._cachedRates = nil
  }

  /// Convert a value from one currency to another using stored rates.
  ///
  /// Formula: `value / rates[from] * rates[to]`
  /// where `rates[baseCurrency]` is implicitly 1.0.
  ///
  /// - Parameters:
  ///   - value: The amount to convert
  ///   - from: Source currency code (lowercase)
  ///   - to: Target currency code (lowercase)
  /// - Returns: Converted value, or nil if rates are unavailable for either currency
  func convert(value: Decimal, from: String, to: String) -> Decimal? {
    guard from.lowercased() != to.lowercased() else { return value }
    return values.convert(value: value, from: from, to: to)
  }

  var values: ExchangeRateValues {
    ExchangeRateValues(baseCurrency: baseCurrency, rates: rates)
  }
}

/// Immutable exchange-rate data shared by persistent models and calculations.
nonisolated struct ExchangeRateValues: Sendable {
  let baseCurrency: String
  let rates: [String: Decimal]

  static func decode(_ data: Data) -> [String: Decimal] {
    let decoded = (try? JSONDecoder().decode([String: Decimal].self, from: data)) ?? [:]
    return decoded.reduce(into: [:]) { $0[$1.key.lowercased()] = $1.value }
  }

  static func matchesDate(_ fetchDate: Date, _ date: Date, timeZone: TimeZone) -> Bool {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar.dateComponents([.year, .month, .day], from: fetchDate)
      == calendar.dateComponents([.year, .month, .day], from: date)
  }

  func missingCurrencies(_ currencies: Set<String>) -> [String] {
    let base = baseCurrency.lowercased()
    return currencies.map { $0.lowercased() }.filter {
      $0 != base && !isValidRate(rates[$0])
    }.sorted()
  }

  func convert(value: Decimal, from: String, to: String) -> Decimal? {
    let fromLower = from.lowercased()
    let toLower = to.lowercased()
    guard fromLower != toLower else { return value }

    let base = baseCurrency.lowercased()
    let fromRate = fromLower == base ? 1 : rates[fromLower]
    let toRate = toLower == base ? 1 : rates[toLower]
    guard let fromRate, let toRate, isValidRate(fromRate), isValidRate(toRate) else {
      return nil
    }
    return value / fromRate * toRate
  }

  private func isValidRate(_ rate: Decimal?) -> Bool {
    guard let rate else { return false }
    return rate.isFinite && rate > 0
  }
}
