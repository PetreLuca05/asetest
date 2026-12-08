import Foundation

/// One question on the result screen, as the server sends it and History keeps it.
struct AnswerItem: Codable, Identifiable, Equatable {

    /// Where the answer comes from. `searching`: not in the material, so it is
    /// being looked up elsewhere.
    enum Label: String, Codable {
        case material, searching, general, web, failed
    }

    struct Source: Codable, Equatable {
        enum Status: String, Codable { case checking, verified, unverified, none }
        struct Link: Codable, Equatable { let title: String; let url: String }
        let status: Status
        let file: String?
        let page: Int?
        let quote: String?
        let links: [Link]?
    }

    var id: Int
    let question: String
    let answer: String
    let confidence: Int?
    var label: Label
    let source: Source

    /// Nothing more will change about this one.
    var isComplete: Bool {
        switch label {
        case .searching:           return false
        case .material:            return source.status != .checking && !answer.isEmpty
        case .general, .web, .failed: return true
        }
    }
}
