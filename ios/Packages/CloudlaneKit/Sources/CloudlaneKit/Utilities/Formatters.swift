import Foundation
import UniformTypeIdentifiers

public enum FileCategory: String, Sendable, CaseIterable {
    case folder
    case image
    case video
    case audio
    case pdf
    case document
    case spreadsheet
    case presentation
    case markdown
    case code
    case archive
    case other

    public static func detect(node: DriveNode) -> FileCategory {
        if node.isFolder { return .folder }
        return detect(name: node.name, mimeType: node.mimeType)
    }

    public static func detect(name: String, mimeType: String) -> FileCategory {
        let ext = (name as NSString).pathExtension.lowercased()
        let mime = mimeType.lowercased()

        if mime.hasPrefix("image/") || ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "svg", "raw", "dng", "tiff"].contains(ext) {
            return .image
        }
        if mime.hasPrefix("video/") || ["mp4", "mov", "m4v", "mkv", "avi", "webm", "flv", "ts", "m3u8"].contains(ext) {
            return .video
        }
        if mime.hasPrefix("audio/") || ["mp3", "m4a", "wav", "flac", "aac", "ogg", "opus", "aiff"].contains(ext) {
            return .audio
        }
        if mime == "application/pdf" || ext == "pdf" {
            return .pdf
        }
        if ["md", "markdown"].contains(ext) {
            return .markdown
        }
        if ["xls", "xlsx", "csv", "numbers"].contains(ext) || mime.contains("spreadsheet") {
            return .spreadsheet
        }
        if ["ppt", "pptx", "key"].contains(ext) || mime.contains("presentation") {
            return .presentation
        }
        if ["doc", "docx", "rtf", "pages", "txt", "log"].contains(ext) || mime.contains("wordprocessing") {
            return .document
        }
        if ["zip", "tar", "gz", "tgz", "7z", "rar", "bz2", "xz"].contains(ext) {
            return .archive
        }
        if ["swift", "ts", "tsx", "js", "jsx", "vue", "java", "kt", "py", "go", "rs", "c", "cpp", "h", "json", "yml", "yaml", "xml", "html", "css", "sql", "sh", "toml"].contains(ext) {
            return .code
        }
        return .other
    }

    public var systemImage: String {
        switch self {
        case .folder: return "folder.fill"
        case .image: return "photo.fill"
        case .video: return "film.fill"
        case .audio: return "music.note"
        case .pdf: return "doc.richtext.fill"
        case .document: return "doc.text.fill"
        case .spreadsheet: return "tablecells.fill"
        case .presentation: return "play.rectangle.fill"
        case .markdown: return "doc.plaintext.fill"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .archive: return "doc.zipper"
        case .other: return "doc.fill"
        }
    }

    public var tintHex: UInt {
        switch self {
        case .folder: return 0x3B82F6
        case .image: return 0x10B981
        case .video: return 0x8B5CF6
        case .audio: return 0xEC4899
        case .pdf: return 0xEF4444
        case .document: return 0x2563EB
        case .spreadsheet: return 0x16A34A
        case .presentation: return 0xF97316
        case .markdown, .code: return 0x0EA5E9
        case .archive: return 0xD97706
        case .other: return 0x64748B
        }
    }
}

public enum CloudlaneFormatters {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        f.countStyle = .file
        return f
    }()

    private static let isoWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let displayDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    public static func formatBytes(_ bytes: Int64) -> String {
        byteFormatter.string(fromByteCount: max(0, bytes))
    }

    public static func formatDate(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "--" }
        if let date = isoWithFractional.date(from: raw) ?? isoBasic.date(from: raw) {
            return displayDateFormatter.string(from: date)
        }
        return String(raw.prefix(16)).replacingOccurrences(of: "T", with: " ")
    }

    public static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public static func mimeType(for url: URL) -> String {
        if let type = UTType(filenameExtension: url.pathExtension), let mime = type.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }
}
