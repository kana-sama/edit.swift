import Foundation

struct LSPInlayHint: Equatable, Sendable {
    var offset: Int
    let label: String
    let paddingLeft: Bool
    let paddingRight: Bool
}

struct LSPInlayHintResponse: Decodable, Sendable {
    private struct LabelPart: Decodable { let value: String }

    let position: LSPPosition
    let label: String
    let paddingLeft: Bool?
    let paddingRight: Bool?

    private enum CodingKeys: String, CodingKey { case position, label, paddingLeft, paddingRight }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        position = try values.decode(LSPPosition.self, forKey: .position)
        if let text = try? values.decode(String.self, forKey: .label) {
            label = text
        } else {
            label = try values.decode([LabelPart].self, forKey: .label).map(\.value).joined()
        }
        paddingLeft = try values.decodeIfPresent(Bool.self, forKey: .paddingLeft)
        paddingRight = try values.decodeIfPresent(Bool.self, forKey: .paddingRight)
    }

    func hint(in index: LSPTextIndex) -> LSPInlayHint? {
        let label = label.components(separatedBy: .newlines).joined(separator: " ")
        guard !label.trimmingCharacters(in: .whitespaces).isEmpty,
              let offset = index.nsRange(.init(start: position, end: position), clampingColumns: false)?.location
        else { return nil }
        return .init(offset: offset, label: label, paddingLeft: paddingLeft == true, paddingRight: paddingRight == true)
    }
}
