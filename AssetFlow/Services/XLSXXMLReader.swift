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

import Foundation

/// Delivers XML elements without building an in-memory tree of the worksheet.
nonisolated final class XLSXXMLReader: NSObject, XMLParserDelegate {
  private let root: String
  private let start: ([String], [String: String]) throws -> Void
  private let end: ([String], String) throws -> Void
  private var path: [String] = []
  private var text = ""
  private var failure: Error?

  private init(
    root: String, start: @escaping ([String], [String: String]) throws -> Void,
    end: @escaping ([String], String) throws -> Void
  ) {
    self.root = root
    self.start = start
    self.end = end
  }

  static func parse(
    _ data: Data, root: String,
    start: @escaping ([String], [String: String]) throws -> Void = { _, _ in },
    end: @escaping ([String], String) throws -> Void = { _, _ in }
  ) throws {
    try Task.checkCancellation()
    let reader = XLSXXMLReader(root: root, start: start, end: end)
    let parser = XMLParser(data: data)
    parser.shouldProcessNamespaces = true
    parser.externalEntityResolvingPolicy = .never
    parser.delegate = reader
    let succeeded = parser.parse()
    if let failure = reader.failure { throw failure }
    guard succeeded else { throw XLSXWorksheetReader.ReadError.invalidWorkbook }
    try Task.checkCancellation()
  }

  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName: String?, attributes attributeDict: [String: String]
  ) {
    do {
      try Task.checkCancellation()
      guard !path.isEmpty || elementName == root else {
        throw XLSXWorksheetReader.ReadError.invalidWorkbook
      }
      path.append(elementName)
      text = ""
      try start(path, attributeDict)
    } catch {
      failure = error
      parser.abortParsing()
    }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    if path.last == "t" || path.last == "v" {
      text += string
    }
  }

  func parser(_ parser: XMLParser, foundCDATA cdataBlock: Data) {
    self.parser(parser, foundCharacters: String(decoding: cdataBlock, as: UTF8.self))
  }

  func parser(
    _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
    qualifiedName: String?
  ) {
    guard failure == nil, !path.isEmpty else { return }
    do {
      try end(path, text)
      path.removeLast()
    } catch {
      failure = error
      parser.abortParsing()
    }
  }
}
