import Defaults
import Foundation

struct CustomProviderDefinition: Codable, Hashable, Defaults.Serializable {
    let id: String
    var name: String
    var defaultBaseURL: String
    var defaultModel: String
    var supportsVision: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case defaultBaseURL
        case defaultModel
        case supportsVision
    }

    init(
        id: String = "custom_\(UUID().uuidString.lowercased())",
        name: String,
        defaultBaseURL: String,
        defaultModel: String,
        supportsVision: Bool = false
    ) {
        self.id = id
        self.name = name
        self.defaultBaseURL = defaultBaseURL
        self.defaultModel = defaultModel
        self.supportsVision = supportsVision
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.defaultBaseURL = try container.decode(String.self, forKey: .defaultBaseURL)
        self.defaultModel = try container.decode(String.self, forKey: .defaultModel)
        self.supportsVision = try container.decodeIfPresent(Bool.self, forKey: .supportsVision) ?? false
    }
}
