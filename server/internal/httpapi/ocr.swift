// PocketDesk 图片 / 扫描 PDF 文字识别助手：由 Go 服务按需调用，输出纯文本。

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

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: pd-ocr <file>\n".utf8))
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
