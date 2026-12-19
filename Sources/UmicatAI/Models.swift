import Foundation

/// One line of dialogue or an event, in order. `from` is "player", "npc" or "event".
public struct UmicatMessage: Codable {
    public var from: String
    public var text: String
    public init(from: String, text: String) { self.from = from; self.text = text }
}

/// An action the game offers the character. `args` maps an arg name to its type
/// ("string", "number", "integer", "boolean").
public struct UmicatActionDef: Codable {
    public var name: String
    public var description: String?
    public var args: [String: String]?
    public init(name: String, description: String? = nil, args: [String: String]? = nil) {
        self.name = name; self.description = description; self.args = args
    }
}

public struct UmicatOptions: Codable {
    public var model: String?
    /// Caps the reply. Leave it nil and the reply may be as long as the model allows.
    public var maxTokens: Int?
    public var temperature: Double?
    /// "simple" (the default) or "complex": which of the models set in your AI
    /// service's Routing answers. The game never names a model.
    public var depth: String?
    public init(model: String? = nil, maxTokens: Int? = nil, temperature: Double? = nil, depth: String? = nil) {
        self.model = model; self.maxTokens = maxTokens; self.temperature = temperature; self.depth = depth
    }
}

public struct ActRequest: Codable {
    public var playbook: String
    public var observation: JSONValue?
    public var history: [UmicatMessage]?
    public var actions: [UmicatActionDef]?
    public var options: UmicatOptions?
    public init(playbook: String, observation: JSONValue? = nil, history: [UmicatMessage]? = nil,
                actions: [UmicatActionDef]? = nil, options: UmicatOptions? = nil) {
        self.playbook = playbook; self.observation = observation; self.history = history
        self.actions = actions; self.options = options
    }
}

/// An action the character chose. The game validates it, then carries it out — the AI proposes, the game decides.
public struct UmicatActionCall: Codable {
    public var name: String
    public var args: JSONValue?
}

public struct UmicatUsage: Codable {
    public var model: String?
}

public struct ActResponse: Codable {
    public var ok: Bool
    public var say: String?
    public var `do`: [UmicatActionCall]?
    public var usage: UmicatUsage?
    /// True when the reply stopped at maxTokens: the line may be cut off or missing (and was still charged). Raise maxTokens, or leave it unset. Absent (nil) when the reply is whole.
    public var truncated: Bool?
}

/// What `task(_:variables:)` sends: the task's name and the values it declares.
struct TaskRequest: Codable {
    var task: String
    var variables: [String: JSONValue]
}

public struct CompleteRequest: Codable {
    public var prompt: String
    public var system: String?
    public var maxTokens: Int?
    /// "simple" (the default) or "complex" — see `UmicatOptions.depth`.
    public var depth: String?
    public init(prompt: String, system: String? = nil, maxTokens: Int? = nil, depth: String? = nil) {
        self.prompt = prompt; self.system = system; self.maxTokens = maxTokens; self.depth = depth
    }
}

public struct CompleteResponse: Codable {
    public var ok: Bool
    public var text: String?
    public var usage: UmicatUsage?
    /// True when the reply stopped at maxTokens: the line may be cut off or missing (and was still charged). Raise maxTokens, or leave it unset. Absent (nil) when the reply is whole.
    public var truncated: Bool?
}
