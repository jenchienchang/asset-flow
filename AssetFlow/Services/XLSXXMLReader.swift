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

  /// Decodes SpreadsheetML text once, including escaped literal underscores.
  static func decodeSpreadsheetText(_ text: String) -> String {
    guard text.range(of: "_x", options: .literal) != nil else { return text }

    var remaining = text.utf16[...]
    var decoded: [UInt16] = []
    while let unit = remaining.first {
      if unit == 0x5F, let escaped = escapedCodeUnit(in: remaining.prefix(7)) {
        decoded.append(escaped)
        remaining = remaining.dropFirst(7)
      } else {
        decoded.append(unit)
        remaining = remaining.dropFirst()
      }
    }
    return String(decoding: decoded, as: UTF16.self)
  }

  private static func escapedCodeUnit(in escape: String.UTF16View.SubSequence) -> UInt16? {
    guard escape.count == 7, escape.dropFirst().first == 0x78, escape.last == 0x5F else {
      return nil
    }
    var value: UInt16 = 0
    for digit in escape.dropFirst(2).dropLast() {
      value <<= 4
      switch digit {
      case 0x30...0x39: value += digit - 0x30
      case 0x41...0x46: value += digit - 0x41 + 10
      case 0x61...0x66: value += digit - 0x61 + 10
      default: return nil
      }
    }
    return value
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
