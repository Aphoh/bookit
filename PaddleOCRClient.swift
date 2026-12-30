import AppKit
import Foundation

enum PaddleOCRError: Error {
    case httpStatus(Int)
    case invalidResponse
    case invalidImage
}

actor PaddleOCRClient {
    static let shared = PaddleOCRClient()
    private let endpoint = URL(string: "http://127.0.0.1:8766/v1/chat/completions")!

    func recognize(composite: Data) async throws -> [Int: String] {
        let imageURL = "data:image/png;base64,\(composite.base64EncodedString())"
        let object: [String: Any] = [
            "model": "mlx-community/PaddleOCR-VL-1.8-8bit",
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "text", "text": "OCR:"],
                    ["type": "image_url", "image_url": ["url": imageURL]],
                ],
            ]],
            "max_tokens": 4096,
            "temperature": 0,
            "stream": false,
        ]
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: object)
        request.timeoutInterval = 300
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PaddleOCRError.invalidResponse }
        guard http.statusCode == 200 else { throw PaddleOCRError.httpStatus(http.statusCode) }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let choices = json?["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw PaddleOCRError.invalidResponse
        }
        var replacements: [Int: String] = [:]
        var current: Int?
        for raw in content.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.count >= 5, let index = Int(trimmed.prefix(4)), trimmed.dropFirst(4).first == " " {
                current = index
                replacements[index] = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            } else if let current, !trimmed.isEmpty {
                replacements[current] = (replacements[current] ?? "") + " " + trimmed
            }
        }
        return replacements
    }
}

@MainActor
func makeComposite(image: CGImage, lines: [Line]) throws -> Data {
    let width = 2048
    let rowHeight = 160
    let height = rowHeight * lines.count
    guard let representation = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { throw PaddleOCRError.invalidImage }
    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: representation) else {
        throw PaddleOCRError.invalidImage
    }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    NSColor.white.setFill()
    NSBezierPath.fill(NSRect(x: 0, y: 0, width: width, height: height))

    for (offset, line) in lines.enumerated() {
        let padX = 16.0
        let padY = 10.0
        let x = max(0, line.x - padX)
        let y = max(0, line.y - padY)
        let right = min(Double(image.width), line.x + line.width + padX)
        let bottom = min(Double(image.height), line.y + line.height + padY)
        let rectangle = CGRect(x: x, y: y, width: right - x, height: bottom - y)
        guard let crop = image.cropping(to: rectangle) else { continue }
        let resized = NSImage(cgImage: crop, size: NSSize(width: crop.width * 4, height: crop.height * 4))
        let scale = min(1792 / resized.size.width, 128 / resized.size.height)
        resized.size = NSSize(width: resized.size.width * scale, height: resized.size.height * scale)
        let rowY = CGFloat(height - (offset + 1) * rowHeight)
        let target = NSRect(
            x: 128,
            y: rowY + (CGFloat(rowHeight) - resized.size.height) / 2,
            width: resized.size.width,
            height: resized.size.height
        )
        resized.draw(in: target)
        let label = String(format: "%04d", offset + 1)
        label.draw(
            at: NSPoint(x: 16, y: rowY + 56),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 36),
                .foregroundColor: NSColor.black,
            ]
        )
        if offset > 0 {
            NSColor.lightGray.setStroke()
            NSBezierPath.strokeLine(
                from: NSPoint(x: 0, y: rowY + CGFloat(rowHeight)),
                to: NSPoint(x: CGFloat(width), y: rowY + CGFloat(rowHeight))
            )
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let data = representation.representation(using: .png, properties: [:]) else {
        throw PaddleOCRError.invalidImage
    }
    return data
}

func applyFallback(to url: URL, composite: Data) async throws {
    let replacements = try await PaddleOCRClient.shared.recognize(composite: composite)
    let decoder = JSONDecoder()
    var page = try decoder.decode(Page.self, from: Data(contentsOf: url))
    let lowIndices = page.lines.indices.filter { page.lines[$0].confidence < 1.0 }
    for (offset, index) in lowIndices.enumerated() {
        if let replacement = replacements[offset + 1], !replacement.isEmpty {
            page.lines[index].originalText = page.lines[index].text
            page.lines[index].text = replacement
            page.lines[index].ocrEngine = "paddle"
        } else {
            page.lines[index].fallbackError = "missing_label"
        }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(page).write(to: url, options: .atomic)
    print("FALLBACK_APPLIED page=\(page.index)")
}
