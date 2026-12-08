// Builds what the app sends: page text per PDF, and quiz sheets as pictures.
// Usage: prepare <pdf folder> <questions.json> <output folder> [questions per sheet: 5, or 15 in two columns]
import AppKit
import PDFKit

let args = CommandLine.arguments
let (pdfs, questions, out) = (args[1], args[2], args[3])
let per = args.count > 4 ? Int(args[4])! : 5
let columns = per > 5 ? 2 : 1
let (width, height) = per > 5 ? (2016, 2576) : (1200, 1700)
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

var documents: [[String: Any]] = []
for file in try FileManager.default.contentsOfDirectory(atPath: pdfs).filter({ $0.lowercased().hasSuffix(".pdf") }).sorted() {
    let pdf = PDFDocument(url: URL(fileURLWithPath: pdfs + "/" + file))!
    documents.append(["file": file, "pages": (0..<pdf.pageCount).map {
        (pdf.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }])
}
try JSONSerialization.data(withJSONObject: documents).write(to: URL(fileURLWithPath: out + "/pages.json"))

let all = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: questions))) as! [[String: Any]]
for (sheet, start) in stride(from: 0, to: all.count, by: per).enumerated() {
    var text = Array(repeating: "", count: columns)
    for (i, q) in all[start..<min(start + per, all.count)].enumerated() {
        let column = i * columns / per
        text[column] += "\(q["n"]!). \(q["question"]!)\n"
        for (i, option) in (q["options"] as! [String]).enumerated() {
            text[column] += "    ○ \(["a", "b", "c", "d", "e", "f"][i]). \(option)\n"
        }
        text[column] += "\n"
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.set()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    let space = width / columns
    for (column, part) in text.enumerated() {
        (part as NSString).draw(in: NSRect(x: column * space + 50, y: 30, width: space - 100, height: height - 60),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
    }
    try rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
        .write(to: URL(fileURLWithPath: out + "/sheet\(sheet + 1).jpg"))
}
