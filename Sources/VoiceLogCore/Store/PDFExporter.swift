import CoreGraphics
import CoreText
import Foundation

/// Renders a transcript to PDF.
///
/// Laid out with CoreText and drawn straight into a `CGPDFContext` rather than printed through
/// AppKit. `NSPrintOperation` would paginate for us, but it wants a view, a run loop and the
/// main thread — a lot of machinery to produce a file nobody is watching being produced. A
/// framesetter gives the same pagination with none of it, and works off the main thread.
public enum PDFExporter {

    /// A4 rather than US Letter: this app's users are in Korea, where A4 is what comes out of
    /// the printer.
    private static let pageSize = CGSize(width: 595.28, height: 841.89)
    private static let margin: CGFloat = 56

    private enum Size {
        static let title: CGFloat = 22
        static let subtitle: CGFloat = 10
        static let speaker: CGFloat = 10
        static let body: CGFloat = 11.5
        static let noteHeading: CGFloat = 14
    }

    public static func export(
        _ recording: Recording,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> Data {
        let text = attributedTranscript(recording, locale: locale, timeZone: timeZone)

        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output) else { return Data() }
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }

        let textRect = CGRect(
            x: margin, y: margin,
            width: pageSize.width - margin * 2,
            height: pageSize.height - margin * 2)
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        var start = 0

        while start < text.length {
            context.beginPDFPage(nil)
            let path = CGPath(rect: textRect, transform: nil)
            let frame = CTFramesetterCreateFrame(
                framesetter, CFRange(location: start, length: 0), path, nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()

            let visible = CTFrameGetVisibleStringRange(frame)
            // A page that fits nothing would loop forever — which happens when a single line is
            // taller than the text area. Stopping loses the tail, but a hung export loses
            // everything and takes the app with it.
            guard visible.length > 0 else { break }
            start += visible.length
        }

        context.closePDF()
        return output as Data
    }

    // MARK: - Content

    static func attributedTranscript(
        _ recording: Recording, locale: Locale, timeZone: TimeZone
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()

        result.append(run(recording.title + "\n", size: Size.title, bold: true, spacingAfter: 4))
        result.append(
            run(
                subtitle(recording, locale: locale, timeZone: timeZone) + "\n",
                size: Size.subtitle, grey: 0.45, spacingAfter: 16))

        if recording.segments.isEmpty {
            result.append(run("\(L10n.tr("전사된 내용이 없습니다."))\n", size: Size.body, grey: 0.45))
        }

        for segment in recording.segments {
            let name = recording.displayName(forSpeakerID: segment.speakerID)
            result.append(
                run(
                    "\(name) · \(TranscriptExporter.clockTimecode(segment.range.start))\n",
                    size: Size.speaker, bold: true, grey: 0.35, spacingBefore: 10,
                    spacingAfter: 2))
            result.append(run(segment.text + "\n", size: Size.body, lineSpacing: 2))
        }

        for note in recording.notes ?? [] {
            result.append(
                run(
                    note.promptTitle + "\n", size: Size.noteHeading, bold: true,
                    spacingBefore: 22, spacingAfter: 4))
            result.append(run(note.text + "\n", size: Size.body, lineSpacing: 2))
        }

        return result
    }

    private static func subtitle(
        _ recording: Recording, locale: Locale, timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .long
        formatter.timeStyle = .short

        var parts = [formatter.string(from: recording.createdAt)]
        parts.append(TranscriptExporter.clockTimecode(recording.duration))
        if let filename = recording.importedFilename {
            parts.append(filename)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Styling

    private static func run(
        _ text: String,
        size: CGFloat,
        bold: Bool = false,
        grey: CGFloat = 0,
        lineSpacing: CGFloat = 0,
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 0
    ) -> NSAttributedString {
        // The system UI font, not a named family: it is the one guaranteed to carry Hangul,
        // Latin and CJK glyphs together, which a transcript routinely mixes in one line.
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)

        // The settings hold raw pointers to these values, so they must outlive the call that
        // reads them. Taking `&local` inline would hand CoreText a pointer that is already
        // dangling by the time it dereferences it — the compiler flags it, and it would be a
        // real read of freed memory, not a pedantic warning.
        let paragraph = [lineSpacing, spacingBefore, spacingAfter]
            .withUnsafeBufferPointer { values -> CTParagraphStyle in
                let base = values.baseAddress!
                let settings = [
                    CTParagraphStyleSetting(
                        spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size,
                        value: UnsafeRawPointer(base)),
                    CTParagraphStyleSetting(
                        spec: .paragraphSpacingBefore, valueSize: MemoryLayout<CGFloat>.size,
                        value: UnsafeRawPointer(base + 1)),
                    CTParagraphStyleSetting(
                        spec: .paragraphSpacing, valueSize: MemoryLayout<CGFloat>.size,
                        value: UnsafeRawPointer(base + 2)),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }

        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph
        ]
        if let font {
            attributes[NSAttributedString.Key(kCTFontAttributeName as String)] = font
        }
        if let color = CGColor(
            colorSpace: CGColorSpaceCreateDeviceGray(), components: [grey, 1])
        {
            attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = color
        }

        return NSAttributedString(string: text, attributes: attributes)
    }
}
