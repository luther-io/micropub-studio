import Foundation

public struct MultipartStreamResult: Sendable {
    public let tempFileURL: URL
    public let boundary: String
    public let contentLength: Int64

    public init(tempFileURL: URL, boundary: String, contentLength: Int64) {
        self.tempFileURL = tempFileURL
        self.boundary = boundary
        self.contentLength = contentLength
    }
}

/// Streams a `multipart/form-data` upload body directly into a `0600` temporary file in 64 KB chunks
/// so large video uploads (up to 90 MB) stay well under iOS Share Extension memory limits.
public enum MultipartStreamWriter {
    private static let chunkSize = 64 * 1024

    public static func writeFileUpload(
        fileURL: URL,
        fieldName: String = "file",
        filename: String,
        contentType: String,
        destination: String? = nil,
        boundary: String = "MPCMSBoundary-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
    ) throws -> MultipartStreamResult {
        let safeBoundary = sanitizeBoundary(boundary)
        let safeFieldName = sanitizeHeaderToken(fieldName, fallback: "file")
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mpcms-upload-\(UUID().uuidString).multipart")
        FileManager.default.createFile(
            atPath: tempURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        )

        do {
            let writer = try FileHandle(forWritingTo: tempURL)
            defer { try? writer.close() }

            var totalBytes: Int64 = 0

            func write(_ data: Data) throws {
                try writer.write(contentsOf: data)
                totalBytes += Int64(data.count)
            }

            if let destination, !destination.isEmpty {
                let destPart = [
                    "--\(safeBoundary)",
                    "Content-Disposition: form-data; name=\"mp-destination\"",
                    "",
                    destination,
                    "",
                ].joined(separator: "\r\n")
                try write(Data(destPart.utf8))
            }

            let safeFilename = sanitizeQuotedFilename(filename)
            let safeContentType = sanitizeHeaderValue(contentType, fallback: "application/octet-stream")
            let fileHeader = [
                "--\(safeBoundary)",
                "Content-Disposition: form-data; name=\"\(safeFieldName)\"; filename=\"\(safeFilename)\"",
                "Content-Type: \(safeContentType)",
                "",
                "",
            ].joined(separator: "\r\n")
            try write(Data(fileHeader.utf8))

            let reader = try FileHandle(forReadingFrom: fileURL)
            defer { try? reader.close() }
            while true {
                guard let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty else {
                    break
                }
                try write(chunk)
            }

            let footer = "\r\n--\(safeBoundary)--\r\n"
            try write(Data(footer.utf8))

            return MultipartStreamResult(
                tempFileURL: tempURL,
                boundary: safeBoundary,
                contentLength: totalBytes
            )
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    public static func sanitizeQuotedFilename(_ filename: String) -> String {
        let base = URL(fileURLWithPath: filename).lastPathComponent
        let cleaned = base
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
        return cleaned.isEmpty ? "upload.bin" : cleaned
    }

    public static func sanitizeHeaderToken(_ value: String, fallback: String) -> String {
        let filtered = value.unicodeScalars.filter { scalar in
            let v = scalar.value
            return (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || (v >= 48 && v <= 57)
                || v == 45 || v == 95 // - _
        }
        let str = String(String.UnicodeScalarView(filtered))
        return str.isEmpty ? fallback : str
    }

    public static func sanitizeBoundary(_ value: String) -> String {
        let filtered = value.unicodeScalars.filter { scalar in
            let v = scalar.value
            return (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || (v >= 48 && v <= 57)
                || v == 45 || v == 95
        }
        let str = String(String.UnicodeScalarView(filtered)).prefix(68)
        return str.isEmpty ? "MPCMSBoundary-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))" : String(str)
    }

    private static func sanitizeHeaderValue(_ value: String, fallback: String) -> String {
        let cleaned = value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : cleaned
    }
}
