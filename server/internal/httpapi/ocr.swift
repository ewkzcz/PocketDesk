// PocketDesk 图片 / 扫描 PDF 文字识别与精确文字坐标定位助手：由 Go 服务按需调用。

import Foundation
import AppKit
import Vision
import PDFKit

func recognize(_ image: CGImage) -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    do {
        try handler.perform([request])
    } catch {
        return ""
    }
    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    return lines.joined(separator: "\n")
}

func imageFromFile(_ url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

func emitPDFCoords(_ url: URL) {
    struct CoordPage: Encodable {
        let page: Int
        let llx: Double
        let lly: Double
        let width: Double
        let height: Double
        let rotate: Int
        let normText: String
        let glyphs: [[Double]]
    }
    guard let doc = PDFDocument(url: url) else { exit(1) }
    var outPages: [CoordPage] = []
    let maxPages = min(doc.pageCount, 300)
    for pageIdx in 0..<maxPages {
        guard let page = doc.page(at: pageIdx) else { continue }
        var box = page.bounds(for: .cropBox)
        if box.isEmpty || box.isNull {
            box = page.bounds(for: .mediaBox)
        }
        let rot = ((page.rotation % 360) + 360) % 360
        let rawStr = page.string ?? ""
        if rawStr.isEmpty {
            outPages.append(CoordPage(
                page: pageIdx + 1,
                llx: Double(box.minX),
                lly: Double(box.minY),
                width: Double(max(1, box.width)),
                height: Double(max(1, box.height)),
                rotate: rot,
                normText: "",
                glyphs: []
            ))
            continue
        }
        let ns = rawStr as NSString
        var norm = ""
        var glyphs: [[Double]] = []
        var i = 0
        while i < ns.length {
            let first = ns.character(at: i)
            if let sc = UnicodeScalar(first), CharacterSet.whitespacesAndNewlines.contains(sc) {
                i += 1
                continue
            }
            let start = i
            var scalarCount = 0
            while i < ns.length && scalarCount < 4 {
                let comp = ns.rangeOfComposedCharacterSequence(at: i)
                let sub = ns.substring(with: comp)
                if sub.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
                    break
                }
                i = comp.location + comp.length
                scalarCount += sub.unicodeScalars.count
            }
            if i == start {
                let comp = ns.rangeOfComposedCharacterSequence(at: i)
                i = max(i + 1, comp.location + comp.length)
                continue
            }
            let chunkRange = NSRange(location: start, length: i - start)
            let chunk = ns.substring(with: chunkRange)
            let scalars = chunk.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
            if scalars.isEmpty { continue }
            guard let sel = page.selection(for: chunkRange) else { continue }
            let rect = sel.bounds(for: page)
            if rect.isNull || rect.isEmpty || rect.width <= 0 || rect.height <= 0 { continue }
            let wPer = Double(rect.width) / Double(scalars.count)
            let fs = Double(rect.height) * 0.75
            let baseY = Double(rect.minY) + 0.25 * Double(rect.height)
            for (k, sc) in scalars.enumerated() {
                norm += String(sc).lowercased()
                let gx = Double(rect.minX) + Double(k) * wPer
                glyphs.append([
                    (gx * 100).rounded() / 100,
                    (baseY * 100).rounded() / 100,
                    (wPer * 100).rounded() / 100,
                    (fs * 100).rounded() / 100
                ])
            }
        }
        outPages.append(CoordPage(
            page: pageIdx + 1,
            llx: Double(box.minX),
            lly: Double(box.minY),
            width: Double(max(1, box.width)),
            height: Double(max(1, box.height)),
            rotate: rot,
            normText: norm,
            glyphs: glyphs
        ))
    }
    let encoder = JSONEncoder()
    guard let data = try? encoder.encode(["pages": outPages]) else { exit(1) }
    FileHandle.standardOutput.write(data)
}

let args = CommandLine.arguments
if args.count >= 3 && args[1] == "--coords" {
    emitPDFCoords(URL(fileURLWithPath: args[2]))
    exit(0)
}
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: pd-ocr <file> | pd-ocr --coords <pdf>\n".utf8))
    exit(2)
}
let url = URL(fileURLWithPath: args[1])
if url.pathExtension.lowercased() == "pdf" {
    guard let doc = PDFDocument(url: url) else { exit(1) }
    let maxPages = min(doc.pageCount, 80)
    for index in 0..<maxPages {
        guard let page = doc.page(at: index) else { continue }
        let box = page.bounds(for: .mediaBox)
        let width: CGFloat = 1800
        let height = max(1, width * box.height / max(1, box.width))
        let thumb = page.thumbnail(of: NSSize(width: width, height: height), for: .mediaBox)
        guard let cg = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
        let text = recognize(cg)
        if !text.isEmpty {
            print("\n--- 第 \(index + 1) 页 ---\n\(text)")
        }
    }
} else {
    guard let cg = imageFromFile(url) else { exit(1) }
    print(recognize(cg))
}
