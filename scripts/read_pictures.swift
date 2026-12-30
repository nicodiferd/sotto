import AppKit
import Vision

// Prints what can be read in pictures, as "file: text", one line per line of
// text. scripts/check_public.sh looks through it like through any other file.
//   swift scripts/read_pictures.swift one.png two.png
for path in CommandLine.arguments.dropFirst() {
    guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        FileHandle.standardError.write(Data("cannot open \(path)\n".utf8))
        exit(1)
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch {
        FileHandle.standardError.write(Data("cannot read \(path)\n".utf8))
        exit(1)
    }
    for line in request.results ?? [] {
        if let text = line.topCandidates(1).first?.string { print("\(path): \(text)") }
    }
}
