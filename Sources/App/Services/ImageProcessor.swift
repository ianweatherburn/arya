//
//  ImageProcessor.swift
//  Arya
//
//  Prepares full-resolution downloads for saving, by shelling out to libvips
//  (the `vips` CLI, present in the runtime image):
//
//    1. Normalise format: SVG and WebP sources become PNG (transparency
//       preserved). JPEG and PNG pass through unchanged.
//    2. Optional horizontal flip, preserving format. PNG stays lossless;
//       JPEG is re-encoded at Constants.Services.Images.jpegQuality.
//
//  TMDB saves use processForDownload(_:flip:); Mediux and ThePosterDB saves,
//  whose file type is fixed, use convert(_:to:flip:). Both return the
//  bytes to write to disk plus the resolved file extension, so callers know
//  what to name the saved file (a converted SVG/WebP is a .png).
//
//  librsvg (which libvips uses to read SVG) rasterises at the file's intrinsic
//  size, which for some TMDB logos is small. SVG is therefore rendered through
//  `vips thumbnail` at a fixed target width (svgTargetWidth) rather than
//  `vips copy`, which would inherit the intrinsic size.
//

import Foundation

struct ImageProcessor: Sendable {
    /// Absolute path to the vips binary inside the container. The libvips-tools
    /// package installs it at /usr/bin/vips on the jammy runtime image.
    let vipsPath: String

    /// Width, in pixels, at which SVG logos are rasterised. TMDB logos are
    /// wide, low-height marks; 1000px width yields a crisp PNG without being
    /// wasteful. Height is scaled to preserve aspect ratio.
    let svgTargetWidth: Int

    /// JPEG quality for every saved image that is re-encoded.
    let jpegQuality: Int

    init(
        vipsPath: String = "/usr/bin/vips",
        svgTargetWidth: Int = 1000,
        jpegQuality: Int = Constants.Services.Images.jpegQuality
    ) {
        self.vipsPath = vipsPath
        self.svgTargetWidth = svgTargetWidth
        self.jpegQuality = jpegQuality
    }

    // MARK: - Errors

    enum ImageProcessorError: Error, CustomStringConvertible {
        case commandFailed(String)
        case temporaryFileFailure
        case emptyOutput

        var description: String {
            switch self {
            case .commandFailed(let detail):
                return "Image processing (vips) failed: \(detail)"
            case .temporaryFileFailure:
                return "Could not create a temporary file for image processing."
            case .emptyOutput:
                return "Image processing produced no output."
            }
        }
    }

    // MARK: - Source format

    enum SourceFormat: String {
        case jpg, png, webp, svg, gif
    }

    /// Detects the source format from the leading bytes.
    private func detectFormat(_ data: Data) -> SourceFormat {
        let bytes = [UInt8](data)

        // SVG / XML: sniff the leading text for an <svg or <?xml marker.
        let headerSize = min(bytes.count, 1024)
        if headerSize > 0,
           let header = String(bytes: bytes[0..<headerSize], encoding: .utf8),
           header.contains("<svg") || header.contains("<?xml") {
            return .svg
        }

        // WebP: "RIFF" .... "WEBP"  (bytes 0..3 == RIFF, bytes 8..11 == WEBP)
        if bytes.count >= 12 {
            let riff: [UInt8] = [0x52, 0x49, 0x46, 0x46]            // "RIFF"
            let webp: [UInt8] = [0x57, 0x45, 0x42, 0x50]            // "WEBP"
            if Array(bytes[0..<4]) == riff && Array(bytes[8..<12]) == webp {
                return .webp
            }
        }

        // GIF: "GIF8"
        if bytes.count >= 4,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return .gif
        }

        // PNG signature.
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return .png
        }

        // Default: treat as JPEG.
        return .jpg
    }

    // MARK: - Public entry point

    /// Result of processing: the bytes to write, and the file extension that
    /// matches them (so the caller names the file correctly).
    struct ProcessedImage: Sendable {
        let data: Data
        /// "png" or "jpg" — the on-disk format after processing.
        let fileExtension: String
        var isPNG: Bool { fileExtension == "png" }
    }

    /// Processing for images about to be saved:
    /// normalise SVG/WebP to PNG, then optionally flip horizontally. JPEG and
    /// PNG inputs are flipped (if requested) in place without re-containering.
    ///
    /// - Parameters:
    ///   - data: the raw bytes fetched from TMDB (original size).
    ///   - flip: whether to mirror horizontally.
    /// - Returns: processed bytes plus their file extension.
    func processForDownload(_ data: Data, flip: Bool) async throws -> ProcessedImage {
        let format = detectFormat(data)

        // Step 1: normalise to a raster format vips/Plex are happy with.
        let (normalizedData, normalizedExt): (Data, String)
        switch format {
        case .png:
            (normalizedData, normalizedExt) = (data, "png")
        case .jpg:
            (normalizedData, normalizedExt) = (data, "jpg")
        case .webp, .gif:
            let png = try await runVips(
                arguments: ["copy", "{IN}", "{OUT}"],
                input: data, inputExt: format.rawValue, outputExt: "png"
            )
            (normalizedData, normalizedExt) = (png, "png")
        case .svg:
            let png = try await convertSVGToPNG(data)
            (normalizedData, normalizedExt) = (png, "png")
        }

        // Step 2: optional horizontal flip, preserving the normalised format.
        guard flip else {
            return ProcessedImage(data: normalizedData, fileExtension: normalizedExt)
        }

        let flipped = try await flipHorizontally(
            normalizedData, inputExt: normalizedExt, outputExt: normalizedExt
        )
        return ProcessedImage(data: flipped, fileExtension: normalizedExt)
    }

    // MARK: - Fixed-format output (Mediux, ThePosterDB)

    /// Re-encodes an image into a required on-disk format, for the Mediux
    /// naming scheme where the extension is fixed (poster.jpg, logo.png, ...).
    /// Bytes already in the target format pass through untouched, so no
    /// quality is lost on the common case. JPEG output flattens any alpha
    /// channel (libvips does this when saving to a format without alpha).
    ///
    /// - Parameters:
    ///   - target: "jpg" or "png".
    ///   - flip: whether to mirror horizontally. Done together with the
    ///     conversion, so a JPEG is encoded only once.
    func convert(_ data: Data, to target: String, flip: Bool = false) async throws -> ProcessedImage {
        let format = detectFormat(data)
        let wantPNG = target == "png"

        if flip {
            // SVG is drawn at a fixed width first (see convertSVGToPNG).
            let source = format == .svg ? try await convertSVGToPNG(data) : data
            let sourceExt = format == .svg ? "png" : format.rawValue
            let outExt = wantPNG ? "png" : "jpg"
            let flipped = try await flipHorizontally(source, inputExt: sourceExt, outputExt: outExt)
            return ProcessedImage(data: flipped, fileExtension: outExt)
        }

        if (wantPNG && format == .png) || (!wantPNG && format == .jpg) {
            return ProcessedImage(data: data, fileExtension: wantPNG ? "png" : "jpg")
        }

        let output = wantPNG ? "{OUT}" : "{OUT}[Q=\(jpegQuality)]"
        let outExt = wantPNG ? "png" : "jpg"
        let converted: Data
        if format == .svg {
            converted = try await runVips(
                arguments: ["thumbnail", "{IN}", output, String(svgTargetWidth)],
                input: data, inputExt: "svg", outputExt: outExt
            )
        } else {
            converted = try await runVips(
                arguments: ["copy", "{IN}", output],
                input: data, inputExt: format.rawValue, outputExt: outExt
            )
        }
        return ProcessedImage(data: converted, fileExtension: outExt)
    }

    // MARK: - Conversions

    private func convertSVGToPNG(_ data: Data) async throws -> Data {
        // Render SVG at a fixed target width so intrinsic-size SVGs do not
        // produce tiny PNGs. `vips thumbnail in.svg out.png WIDTH` rasterises
        // via librsvg and scales to WIDTH, preserving aspect ratio and alpha.
        try await runVips(
            arguments: ["thumbnail", "{IN}", "{OUT}", String(svgTargetWidth)],
            input: data, inputExt: "svg", outputExt: "png"
        )
    }

    private func flipHorizontally(
        _ data: Data, inputExt: String, outputExt: String
    ) async throws -> Data {
        // For JPEG, append the quality suffix vips understands so the re-encode
        // uses the configured quality. PNG is lossless; no suffix.
        let outputPlaceholder = (outputExt == "jpg")
            ? "{OUT}[Q=\(jpegQuality)]"
            : "{OUT}"

        return try await runVips(
            arguments: ["flip", "{IN}", outputPlaceholder, "horizontal"],
            input: data, inputExt: inputExt, outputExt: outputExt
        )
    }

    // MARK: - Local thumbnails (Show Local)

    /// A downscaled preview of a file already on disk, read directly by vips
    /// (no temp copy of the input). PNG sources stay PNG so logo transparency
    /// survives; everything else becomes a compact JPEG. Never upscales.
    func thumbnail(ofFileAt path: String, width: Int) async throws -> (data: Data, contentType: String) {
        let isPNG = (path as NSString).pathExtension.lowercased() == "png"
        let outExt = isPNG ? "png" : "jpg"
        let outSpec = isPNG ? "{OUT}[strip]" : "{OUT}[Q=78,strip]"
        let data = try await Self.execute(
            vipsPath: vipsPath,
            arguments: ["thumbnail", path, outSpec, String(width), "--size", "down"],
            inputData: nil, inputExt: nil, outputExt: outExt
        )
        return (data, isPNG ? "image/png" : "image/jpeg")
    }

    // MARK: - vips invocation

    /// Writes `input` to a temp file, runs vips with {IN}/{OUT} placeholders
    /// substituted, returns the output bytes, and cleans up.
    private func runVips(
        arguments: [String], input: Data, inputExt: String, outputExt: String
    ) async throws -> Data {
        try await Self.execute(
            vipsPath: vipsPath, arguments: arguments,
            inputData: input, inputExt: inputExt, outputExt: outputExt
        )
    }

    /// Runs vips. When `inputData` is given it is written to a temp file that
    /// replaces {IN}; {OUT} is always a temp file whose bytes are returned.
    /// The blocking Process work is dispatched off the Swift cooperative
    /// thread pool so a slow conversion does not stall an async executor
    /// thread.
    private static func execute(
        vipsPath: String, arguments: [String],
        inputData: Data?, inputExt: String?, outputExt: String
    ) async throws -> Data {
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let tmpDir = FileManager.default.temporaryDirectory
                let inURL = tmpDir.appendingPathComponent("in_\(UUID().uuidString).\(inputExt ?? "bin")")
                let outURL = tmpDir.appendingPathComponent("out_\(UUID().uuidString).\(outputExt)")

                defer {
                    if inputData != nil { try? FileManager.default.removeItem(at: inURL) }
                    try? FileManager.default.removeItem(at: outURL)
                }

                if let inputData {
                    do {
                        try inputData.write(to: inURL)
                    } catch {
                        continuation.resume(throwing: ImageProcessorError.temporaryFileFailure)
                        return
                    }
                }

                // Substitute placeholders. {OUT} may carry a vips suffix such
                // as [Q=60]; the suffix must follow the real output path, so we
                // replace {OUT} with the path and leave any [..] suffix intact.
                let resolvedArgs = arguments.map { arg -> String in
                    arg.replacingOccurrences(of: "{IN}", with: inURL.path)
                       .replacingOccurrences(of: "{OUT}", with: outURL.path)
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: vipsPath)
                process.arguments = resolvedArgs

                let stderrPipe = Pipe()
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: ImageProcessorError.commandFailed(
                        "could not launch vips at \(vipsPath): \(error.localizedDescription)"))
                    return
                }
                process.waitUntilExit()

                guard process.terminationStatus == 0 else {
                    let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let detail = String(data: errData, encoding: .utf8) ?? "unknown error"
                    continuation.resume(throwing: ImageProcessorError.commandFailed(detail))
                    return
                }

                guard let outData = try? Data(contentsOf: outURL), !outData.isEmpty else {
                    continuation.resume(throwing: ImageProcessorError.emptyOutput)
                    return
                }

                continuation.resume(returning: outData)
            }
        }
    }
}
