import Foundation

/// Selects the files that a scan reads.
public enum HistoryFileMatch: Equatable, Sendable {
    /// Every file with this extension, such as `jsonl`.
    case fileExtension(String)
    /// Every file with exactly this name, such as `updates.jsonl`.
    case fileName(String)

    func matches(_ name: String) -> Bool {
        switch self {
        case .fileExtension(let suffix):
            let nameUTF8 = name.utf8
            let suffixUTF8 = suffix.utf8
            let needed = suffixUTF8.count + 1
            guard nameUTF8.count > needed else { return false }
            let dotIndex = nameUTF8.index(nameUTF8.endIndex, offsetBy: -needed)
            guard nameUTF8[dotIndex] == 0x2E else { return false }
            return nameUTF8[nameUTF8.index(after: dotIndex)...].elementsEqual(suffixUTF8)
        case .fileName(let fileName): return name == fileName
        }
    }
}
