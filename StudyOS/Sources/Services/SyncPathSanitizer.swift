import CryptoKit
import Foundation

enum SyncPathSanitizer {
    static let pathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/;?")
        return set
    }()

    static func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
    }

    static func validateRelativeSegments(_ segments: [String], rawPath: String) -> [String]? {
        guard !segments.isEmpty,
              !rawPath.isEmpty,
              !rawPath.hasPrefix("/"),
              !rawPath.hasPrefix("\\"),
              !rawPath.contains("\\"),
              !rawPath.contains(":"),
              !rawPath.contains("\0"),
              !containsControlCharacters(rawPath) else {
            return nil
        }
        for seg in segments {
            if seg.isEmpty ||
                seg == "." ||
                seg == ".." ||
                seg.contains("/") ||
                seg.contains("\\") ||
                seg.contains(":") ||
                seg.contains("\0") ||
                containsControlCharacters(seg) {
                return nil
            }
        }
        return segments
    }

    static func validateRelativePath(_ rawPath: String) -> [String]? {
        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return validateRelativeSegments(segments, rawPath: rawPath)
    }

    static func normalizedPathComponents(for url: URL) -> [String] {
        var components = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            .map { $0.precomposedStringWithCanonicalMapping }
        while components.count > 1 && components.last == "/" {
            components.removeLast()
        }
        return components
    }

    static func isStrictlyInsideRoot(_ candidateURL: URL, rootComponents: [String]) -> Bool {
        let candidateComponents = normalizedPathComponents(for: candidateURL)
        guard candidateComponents.count > rootComponents.count else {
            return false
        }
        return Array(candidateComponents.prefix(rootComponents.count)) == rootComponents
    }

    static func sanitizedUploadFilename(from rawName: String, defaultExtension: String = "pdf") -> String {
        var name = rawName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        name = String(name.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 })
        while name.contains("..") {
            name = name.replacingOccurrences(of: "..", with: "_")
        }
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if name.isEmpty {
            return "annotated.\(defaultExtension)"
        }
        if !defaultExtension.isEmpty && !name.lowercased().hasSuffix(".\(defaultExtension.lowercased())") {
            name += ".\(defaultExtension)"
        }
        return name
    }

    static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func md5Hex(of data: Data) -> String {
        let digest = Insecure.MD5.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func atomicWriteViaPartFile(data: Data, to destinationURL: URL) throws {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let partURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).part")
        do {
            try data.write(to: partURL, options: [.atomic])
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: partURL)
            } else {
                try fm.moveItem(at: partURL, to: destinationURL)
            }
        } catch {
            try? fm.removeItem(at: partURL)
            throw error
        }
    }
}
