// Text of every PDF page, free and on this Mac. Pages that are pictures are read with
// Apple's text recognition, and on slides it adds the text that is only in pictures.
// Usage: extract <list.txt: "pdf path<TAB>output json" per line>
import AppKit
import PDFKit
import Vision

let jobs = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    .split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }

func recognise(_ page: PDFPage) -> [String] {
    let box = page.bounds(for: .cropBox), turned = page.rotation % 180 != 0
    let (w, h) = turned ? (box.height, box.width) : (box.width, box.height)
    let scale = 2200 / max(w, h)
    guard let context = CGContext(data: nil, width: Int(w * scale), height: Int(h * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
    context.setFillColor(.white)
    context.fill(CGRect(x: 0, y: 0, width: w * scale, height: h * scale))
    context.scaleBy(x: scale, y: scale)
    page.draw(with: .cropBox, to: context)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["ro-RO", "en-US"]
    request.usesLanguageCorrection = true
    try? VNImageRequestHandler(cgImage: context.makeImage()!).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence > 0.3 }.map(\.string)
}

func words(_ s: String) -> [String] {
    s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 }
}

DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
    let (input, output) = (jobs[index][0], jobs[index][1])
    if FileManager.default.fileExists(atPath: output) { return }
    guard let pdf = PDFDocument(url: URL(fileURLWithPath: input)) else { return print("UNREADABLE", input) }
    var pages: [String] = [], recognised = 0
    for number in 0..<pdf.pageCount {
        autoreleasepool {
            let page = pdf.page(at: number)!
            var text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let own = Set(words(text))
            if text.count < 1500 {
                let lines = recognise(page)
                if own.count < 8 {
                    if lines.joined().count > text.count { text = lines.joined(separator: "\n"); recognised += 1 }
                } else {
                    let extra = lines.filter { line in
                        let all = words(line)
                        return !all.isEmpty && all.filter { !own.contains($0) }.count * 2 > all.count
                    }
                    if !extra.isEmpty { text += "\n\nText din imagini:\n" + extra.joined(separator: "\n") }
                }
            }
            pages.append(text)
        }
    }
    let data = try! JSONSerialization.data(withJSONObject: ["pages": pages, "recognised": recognised])
    try! data.write(to: URL(fileURLWithPath: output), options: .atomic)
}
