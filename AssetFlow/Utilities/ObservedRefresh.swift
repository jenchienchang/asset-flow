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
import Observation

/// Tracks source reads, then publishes derived state outside observation tracking.
/// Explicit refreshes supersede queued callbacks without losing subsequent changes.
@MainActor
final class ObservedRefresh {
  /// Queues work for later execution and returns a cancellation callback.
  typealias Scheduler = @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void

  private let schedule: Scheduler
  private(set) var isComputing = false
  private var generation: UInt64 = 0
  private var cancelPending: (@MainActor () -> Void)?
  private var publications: [() -> Void] = []

  init(
    schedule: @escaping Scheduler = { work in
      let task = Task { @MainActor in
        guard !Task.isCancelled else { return }
        work()
      }
      return { task.cancel() }
    }
  ) {
    self.schedule = schedule
  }

  @discardableResult
  func perform<Result>(
    _ compute: () -> Result, reload: @escaping @MainActor () -> Void
  ) -> Result {
    cancelPending?()
    cancelPending = nil
    generation &+= 1
    let current = generation
    publications = []
    isComputing = true
    let result = withObservationTracking {
      compute()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.generation == current else { return }
        self.request(reload: reload)
      }
    }
    isComputing = false
    let updates = publications
    publications = []
    for update in updates { update() }
    return result
  }

  func request(reload: @escaping @MainActor () -> Void) {
    guard cancelPending == nil else { return }
    let current = generation
    cancelPending = schedule { [weak self] in
      guard let self, self.generation == current else { return }
      self.cancelPending = nil
      reload()
    }
  }

  /// Values passed to this closure must be calculated before calling publish.
  func publish(_ update: @escaping () -> Void) {
    publications.append(update)
  }
}
