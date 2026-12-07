// Saves every PDF page as a picture. Usage: render <pdf folder> <output folder>
import AppKit
import PDFKit

let (pdfs, out) = (CommandLine.arguments[1], CommandLine.arguments[2])
for file in try FileManager.default.contentsOfDirectory(atPath: pdfs).filter({ $0.lowercased().hasSuffix(".pdf") }).sorted() {
    let pdf = PDFDocument(url: URL(fileURLWithPath: pdfs + "/" + file))!
    let folder = out + "/" + file
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for index in 0..<pdf.pageCount {
        try autoreleasepool {
            let page = pdf.page(at: index)!
            let box = page.bounds(for: .cropBox)
            let turned = page.rotation % 180 != 0
            let (w, h) = turned ? (box.height, box.width) : (box.width, box.height)
            let scale = 1568 / max(w, h)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: w * scale, height: h * scale))
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)
            try rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])!
                .write(to: URL(fileURLWithPath: "\(folder)/\(index + 1).jpg"))
        }
    }
}
