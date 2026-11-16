import Foundation

/// One thing on the shelf. Files and folders are stored as references to the original, never copied.
struct ShelfItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case file, folder, url, text, image
    }

    var id: UUID
    var kind: Kind
    var addedAt: Date
    var title: String
    /// File and folder items: a bookmark that follows the original when it is moved or renamed.
    var bookmark: Data?
    /// File and folder items: where the original was last seen. Also used to spot duplicates.
    var lastKnownPath: String?
    /// URL items.
    var urlString: String?
    /// Text items (capped at `ShelfStore.maxTextLength`).
    var text: String?
    /// Image items that have no original file: the PNG's name inside the shelf's Content folder.
    var contentFile: String?
}
