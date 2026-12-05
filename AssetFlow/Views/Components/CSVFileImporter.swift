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
import SwiftUI
import UniformTypeIdentifiers

/// Keeps a request alive until the file picker delivers its callback.
struct CSVFileImportPresentation<Target> {
  private var pending: (id: UUID, target: Target)?
  private(set) var isPresented = false

  var requestID: UUID? { pending?.id }
  var target: Target? { pending?.target }

  mutating func request(_ target: Target) {
    pending = (UUID(), target)
    isPresented = true
  }

  mutating func cancel() {
    pending = nil
    isPresented = false
  }

  mutating func cancel(requestID: UUID?) {
    guard ownsRequest(requestID) else { return }
    cancel()
  }

  mutating func setPresented(_ isPresented: Bool, requestID: UUID?) {
    guard ownsRequest(requestID) else { return }
    self.isPresented = isPresented
  }

  mutating func complete(requestID: UUID?) -> Target? {
    guard ownsRequest(requestID) else { return nil }
    let completedTarget = target
    cancel()
    return completedTarget
  }

  private func ownsRequest(_ requestID: UUID?) -> Bool {
    requestID != nil && requestID == self.requestID
  }
}

struct CSVFileImporter<Target>: ViewModifier {
  @AppLocked private var isLocked
  @Binding var presentation: CSVFileImportPresentation<Target>
  var allowedContentTypes: [UTType] = [.commaSeparatedText]
  let onResult: (Target, Result<[URL], Error>) -> Void

  func body(content: Content) -> some View {
    let requestID = presentation.requestID
    let isPresented = Binding(
      get: { !isLocked && requestID == presentation.requestID && presentation.isPresented },
      set: { presentation.setPresented($0, requestID: requestID) })
    content
      .fileImporter(
        isPresented: isPresented,
        allowedContentTypes: allowedContentTypes,
        allowsMultipleSelection: false
      ) { result in
        guard !isLocked, let target = presentation.complete(requestID: requestID) else { return }
        if case .failure(let error) = result, isUserCancellation(error) { return }
        onResult(target, result)
      } onCancellation: {
        presentation.cancel(requestID: requestID)
      }
      .onChange(of: isLocked, initial: true) {
        if isLocked { presentation.cancel() }
      }
  }

  private func isUserCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    let nsError = error as NSError
    return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
  }
}
