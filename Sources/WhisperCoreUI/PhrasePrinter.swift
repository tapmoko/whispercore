import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Prints a recovery phrase on one page, without saving a file.
@MainActor
public enum PhrasePrinter {

  /// The words an app puts around the phrase on the printed page.
  public struct Page: Equatable, Sendable {

    // MARK: - Public static properties

    /// A page that names no app.
    public static let standard = Page(
      title: String(localized: "Recovery Phrase"),
      footnote: String(localized: "If you lose every device and this phrase, your data is gone and can’t be recovered. Keep this page somewhere safe.")
    )

    // MARK: - Public properties

    /// The heading and the print job's name, such as "Flynote Recovery Phrase".
    public let title: String

    /// Printed below the words: what losing the phrase means.
    public let footnote: String

    // MARK: - Initializers

    public init(title: String, footnote: String) {
      self.title = title
      self.footnote = footnote
    }

  }

  // MARK: - Public static methods

  public static func print(_ words: [String], page: Page = .standard) {
    let text = document(for: words, page: page, date: .now)
    #if canImport(UIKit)
    let printInfo = UIPrintInfo.printInfo()
    printInfo.jobName = page.title
    printInfo.outputType = .grayscale
    let controller = UIPrintInteractionController.shared
    controller.printInfo = printInfo
    controller.printFormatter = UISimpleTextPrintFormatter(attributedText: text)
    controller.present(animated: true)
    #elseif canImport(AppKit)
    let printInfo = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
    printInfo.horizontalPagination = .fit
    printInfo.verticalPagination = .automatic
    let size = printInfo.paperSize
    let width = size.width - printInfo.leftMargin - printInfo.rightMargin
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: size.height))
    textView.textStorage?.setAttributedString(text)
    textView.sizeToFit()
    let operation = NSPrintOperation(view: textView, printInfo: printInfo)
    operation.jobTitle = page.title
    operation.run()
    #endif
  }

  // MARK: - Internal static methods

  /// The page as text: the title, the date, the numbered words in three
  /// columns read downwards, and the footnote.
  static func document(for words: [String], page: Page, date: Date) -> NSAttributedString {
    let result = NSMutableAttributedString()
    #if canImport(UIKit)
    let titleFont = UIFont.boldSystemFont(ofSize: 20)
    let bodyFont = UIFont.systemFont(ofSize: 12)
    let wordFont = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    #elseif canImport(AppKit)
    let titleFont = NSFont.boldSystemFont(ofSize: 20)
    let bodyFont = NSFont.systemFont(ofSize: 12)
    let wordFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    #endif

    result.append(NSAttributedString(string: page.title + "\n\n", attributes: [.font: titleFont]))
    result.append(NSAttributedString(
      string: date.formatted(date: .long, time: .omitted) + "\n\n",
      attributes: [.font: bodyFont]
    ))
    result.append(NSAttributedString(string: rows(for: words).joined(separator: "\n") + "\n\n", attributes: [.font: wordFont]))
    result.append(NSAttributedString(string: page.footnote, attributes: [.font: bodyFont]))
    return result
  }

  /// The numbered words laid out in three columns, read downwards.
  static func rows(for words: [String]) -> [String] {
    let rowCount = (words.count + 2) / 3
    return (0..<rowCount).map { row in
      stride(from: row, to: words.count, by: rowCount)
        .map { index in
          "\(index + 1).".padding(toLength: 4, withPad: " ", startingAt: 0)
            + words[index].padding(toLength: 12, withPad: " ", startingAt: 0)
        }
        .joined()
    }
  }

}
