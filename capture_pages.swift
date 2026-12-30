import AppKit
import ApplicationServices
import CoreGraphics
import CoreML
import CryptoKit
import Foundation
import ScreenCaptureKit
import Vision

struct ReaderProfile: Codable {
    var bundleID = ""
    var cropTop = 180.0 / 1844.0
    var cropBottom = 1780.0 / 1844.0
    var nextKey: CGKeyCode = 124
    var previousKey: CGKeyCode = 123
    var ocrLanguages = ["en-US"]
    var firstButtonText = ""
    var endMarkers: [String] = []
    var splitSpreads = true
    var title = "OCR Export"
}

struct Line: Codable {
    var text: String
    let confidence: Float
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    var originalText: String? = nil
    var ocrEngine: String? = nil
    var fallbackError: String? = nil
}

struct Page: Codable {
    let index: Int
    let file: String
    let width: Int
    let height: Int
    let sha256: String
    let meanConfidence: Float
    var lines: [Line]
}

enum CaptureError: Error, CustomStringConvertible {
    case appNotRunning
    case noWindow
    case screenPermission
    case accessibilityPermission
    case noAdvance
    case noText
    case noFirstButton

    var description: String {
        switch self {
        case .appNotRunning: return "The reader is not running"
        case .noWindow: return "No readable reader window exists"
        case .screenPermission: return "Screen recording permission is required"
        case .accessibilityPermission: return "Accessibility permission is required"
        case .noAdvance: return "The reader did not advance to a different page"
        case .noText: return "Vision returned no text for the captured page"
        case .noFirstButton: return "No first-page button exists on the current page"
        }
    }
}

@main
struct CapturePages {
    static func pngData(_ image: CGImage) throws -> Data {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CaptureError.noWindow
        }
        return data
    }

    static func recognize(_ image: CGImage, profile: ReaderProfile) async throws -> [Line] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = profile.ocrLanguages.map { Locale.Language(identifier: $0) }
        request.usesLanguageCorrection = true
        if let devices = request.supportedComputeStageDevices[.main],
           let gpu = devices.first(where: { if case .gpu = $0 { return true }; return false }) {
            request.setComputeDevice(gpu, for: .main)
            print("OCR_DEVICE=\(gpu)")
        }
        let observations = try await request.perform(on: image)
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let xs = [observation.topLeft.x, observation.topRight.x, observation.bottomLeft.x, observation.bottomRight.x]
            let ys = [observation.topLeft.y, observation.topRight.y, observation.bottomLeft.y, observation.bottomRight.y]
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
            return Line(
                text: candidate.string,
                confidence: candidate.confidence,
                x: minX * Double(image.width),
                y: (1 - maxY) * Double(image.height),
                width: (maxX - minX) * Double(image.width),
                height: (maxY - minY) * Double(image.height)
            )
        }.sorted {
            if abs($0.y - $1.y) > 4 { return $0.y < $1.y }
            return $0.x < $1.x
        }
    }

    static func contentBounds(_ image: CGImage, top: Double, bottom: Double) -> CGRect {
        guard let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else {
            return CGRect(x: 0, y: top, width: Double(image.width), height: bottom - top)
        }
        let channels = image.bitsPerPixel / 8
        var left = 0
        var right = image.width - 1
        let padding = 16
        func hasContent(_ x: Int) -> Bool {
            var y = max(0, Int(top))
            while y < min(image.height, Int(bottom)) {
                let offset = y * image.bytesPerRow + x * channels
                let brightness = (Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2])) / 3
                if brightness < 240 { return true }
                y += 4
            }
            return false
        }
        while left < image.width - 1 && !hasContent(left) { left += 1 }
        while right > left && !hasContent(right) { right -= 1 }
        let x = max(0, left - padding)
        let rightEdge = min(image.width, right + padding + 1)
        return CGRect(x: Double(x), y: top, width: Double(rightEdge - x), height: bottom - top)
    }

    static func capture(_ window: SCWindow, scale: Int, crop: Bool = true, profile: ReaderProfile) async throws -> (CGImage, Data, String) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width) * scale
        configuration.height = Int(window.frame.height) * scale
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.colorSpaceName = CGColorSpace.sRGB
        var image = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
        if crop {
            let top = Double(image.height) * profile.cropTop
            let bottom = Double(image.height) * profile.cropBottom
            let rectangle = CGRect(x: 0, y: top, width: Double(image.width), height: bottom - top)
            guard let content = image.cropping(to: rectangle) else { throw CaptureError.noWindow }
            image = content
        }
        let data = try pngData(image)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return (image, data, digest)
    }

    static func captureSides(_ window: SCWindow, scale: Int, profile: ReaderProfile) async throws -> [(CGImage, Data, String)] {
        let captured = try await capture(window, scale: scale, profile: profile)
        let image = captured.0
        if !profile.splitSpreads || image.width <= image.height { return [captured] }
        let midpoint = image.width / 2
        let rectangles = [
            CGRect(x: 0, y: 0, width: midpoint, height: image.height),
            CGRect(x: midpoint, y: 0, width: image.width - midpoint, height: image.height),
        ]
        var results: [(CGImage, Data, String)] = []
        for rectangle in rectangles {
            guard let side = image.cropping(to: rectangle) else { continue }
            let bounds = contentBounds(side, top: 0, bottom: Double(side.height))
            guard let content = side.cropping(to: bounds) else { continue }
            let data = try pngData(content)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            results.append((content, data, digest))
        }
        return results
    }

    static func textSimilarity(_ first: String, _ second: String) -> Double {
        let firstWords = Set(first.split { $0.isWhitespace }.map(String.init))
        let secondWords = Set(second.split { $0.isWhitespace }.map(String.init))
        let union = firstWords.union(secondWords)
        if union.isEmpty { return 1 }
        return Double(firstWords.intersection(secondWords).count) / Double(union.count)
    }

    static func turnPage(to application: NSRunningApplication, virtualKey: CGKeyCode = 124, activate: Bool = true) {
        if activate { application.activate(options: [.activateAllWindows]) }
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false)
        down?.postToPid(application.processIdentifier)
        Thread.sleep(forTimeInterval: 0.05)
        up?.postToPid(application.processIdentifier)
    }

    static func clickFirstButton(in window: SCWindow, application: NSRunningApplication, profile: ReaderProfile) async throws {
        let current = try await capture(window, scale: 2, crop: false, profile: profile)
        let lines = try await recognize(current.0, profile: profile)
        let button = profile.firstButtonText.isEmpty ? nil : lines.first(where: { $0.text == profile.firstButtonText })
        let xRatio = button.map { ($0.x + $0.width / 2) / Double(current.0.width) } ?? 0.26
        let yRatio = button.map { ($0.y + $0.height / 2) / Double(current.0.height) } ?? 0.97
        let point = CGPoint(
            x: window.frame.minX + window.frame.width * xRatio,
            y: window.frame.minY + window.frame.height * yRatio
        )
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)
        let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        application.activate(options: [.activateAllWindows])
        try await Task.sleep(for: .milliseconds(200))
        print("FIRST_BUTTON_POINT=\(point)")
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(700))
    }

    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        let arguments = CommandLine.arguments
        var profile = ReaderProfile()
        var count = 10
        var startIndex = 1
        var scale = 2
        var goHome = false
        var firstButton = false
        var useFallback = true
        var background = true
        var output = URL(fileURLWithPath: "out/reader-sample/pages", relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--profile":
                index += 1
                let profileURL = URL(fileURLWithPath: arguments[index], relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
                profile = try JSONDecoder().decode(ReaderProfile.self, from: Data(contentsOf: profileURL))
            case "--pages":
                index += 1
                count = Int(arguments[index]) ?? count
            case "--start-index":
                index += 1
                startIndex = Int(arguments[index]) ?? startIndex
            case "--scale":
                index += 1
                scale = Int(arguments[index]) ?? scale
            case "--out":
                index += 1
                output = URL(fileURLWithPath: arguments[index], relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            case "--home":
                goHome = true
            case "--first-button":
                firstButton = true
            case "--background":
                background = true
            case "--foreground":
                background = false
            case "--no-fallback":
                useFallback = false
            default:
                break
            }
            index += 1
        }

        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
            guard CGPreflightScreenCaptureAccess() else { throw CaptureError.screenPermission }
        }
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            guard AXIsProcessTrusted() else { throw CaptureError.accessibilityPermission }
        }
        guard let application = NSRunningApplication.runningApplications(withBundleIdentifier: profile.bundleID).first else {
            throw CaptureError.appNotRunning
        }
        if !background { application.activate(options: [.activateAllWindows]) }
        try await Task.sleep(for: .milliseconds(700))

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let windows = content.windows.filter {
            $0.owningApplication?.processID == application.processIdentifier &&
            $0.isOnScreen && $0.frame.width >= 400 && $0.frame.height >= 400
        }.sorted { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }
        guard let window = windows.first else { throw CaptureError.noWindow }
        if firstButton {
            try await clickFirstButton(in: window, application: application, profile: profile)
        }
        if goHome {
            for _ in 0..<64 {
                turnPage(to: application, virtualKey: profile.previousKey, activate: !background)
                try await Task.sleep(for: .milliseconds(20))
            }
            try await Task.sleep(for: .milliseconds(500))
        }

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var previousDigest = ""
        var previousOCRText = ""
        var navigationRetries = 0
        var fallbackTasks: [Task<Void, Error>] = []
        var pageIndex = startIndex
        while pageIndex <= count {
            if !background { application.activate(options: [.activateAllWindows]) }
            try await Task.sleep(for: .milliseconds(1000))
            var captured = try await captureSides(window, scale: scale, profile: profile)
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(400))
                let next = try await captureSides(window, scale: scale, profile: profile)
                if next.map({ $0.2 }).joined() == captured.map({ $0.2 }).joined() {
                    captured = next
                    break
                }
                captured = next
            }
            let digest = captured.map({ $0.2 }).joined()
            if pageIndex > 1 && digest == previousDigest {
                if navigationRetries < 2 {
                    navigationRetries += 1
                    print("RETRY_NAVIGATION page=\(pageIndex)")
                    turnPage(to: application, virtualKey: profile.nextKey, activate: !background)
                    continue
                }
                throw CaptureError.noAdvance
            }
            navigationRetries = 0
            previousDigest = digest

            for side in captured {
                if pageIndex > count { break }
                let lines = try await recognize(side.0, profile: profile)
                let ocrText = lines.map { $0.text }.joined(separator: " ")
                if profile.endMarkers.contains(where: { ocrText.contains($0) }) {
                    print("END_OF_BOOK")
                    pageIndex = count + 1
                    break
                }
                if !ocrText.isEmpty && textSimilarity(ocrText, previousOCRText) > 0.90 {
                    print("DUPLICATE_SKIPPED page=\(pageIndex)")
                    continue
                }
                previousOCRText = ocrText
                if lines.isEmpty && captured.count > 1 && pageIndex == 1 { continue }
                let mean = lines.isEmpty ? 0 : lines.reduce(Float(0)) { $0 + $1.confidence } / Float(lines.count)
                let name = String(format: "page-%04d.png", pageIndex)
                let file = output.appendingPathComponent(name)
                try side.1.write(to: file, options: .atomic)
                let page = Page(
                    index: pageIndex,
                    file: name,
                    width: side.0.width,
                    height: side.0.height,
                    sha256: side.2,
                    meanConfidence: mean,
                    lines: lines
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let json = try encoder.encode(page)
                let jsonURL = output.appendingPathComponent(String(format: "page-%04d.json", pageIndex))
                try json.write(to: jsonURL, options: .atomic)
                let lowLines = lines.filter { $0.confidence < 1.0 }
                if useFallback && !lowLines.isEmpty {
                    let composite = try makeComposite(image: side.0, lines: lowLines)
                    fallbackTasks.append(Task {
                        try await applyFallback(to: jsonURL, composite: composite)
                    })
                }
                print("CAPTURED page=\(pageIndex) lines=\(lines.count) confidence=\(String(format: "%.3f", mean))")
                pageIndex += 1
            }
            if pageIndex <= count {
                turnPage(to: application, virtualKey: profile.nextKey, activate: !background)
            }
        }
        for task in fallbackTasks {
            try await task.value
        }
    }
}
