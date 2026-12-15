import Foundation

/// How hard the chosen provider thinks. The Mac maps each to a model and effort level.
enum BrainTier: String, CaseIterable, Identifiable {
    case fast, balanced, deep
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// One provider the Mac can answer with, as reported by the channel server's /brain.
struct BrainInfo: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var available: Bool
    var note: String
}

struct BrainState: Codable {
    var provider: String
    var tier: String
    var providers: [BrainInfo]
    var restarting: Bool?
}
