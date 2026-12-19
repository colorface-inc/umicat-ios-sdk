import Foundation

/// One line of dialogue or an event, in order. `from` is "player", "npc" or "event".
public struct UmicatMessage: Codable {
    public var from: String
    public var text: String
    public init(from: String, text: String) { self.from = from; self.text = text }
}

/// An action the game offers the character. `args` maps an arg name to its type
/// ("string", "number", "integer", "boolean").
///
/// `argLimits` adds limits to an arg (`UmicatArgSpec`); the service tells the model
/// and also checks the reply — a call that breaks one comes back in
/// `ActResponse.rejected`, not `do`. `required: true` asks for the action on every
/// turn; a turn without it lists the name in `ActResponse.missing`.
public struct UmicatActionDef: Codable {
    public var name: String
    public var description: String?
    public var args: [String: String]?
    public var required: Bool
    public var argLimits: [String: UmicatArgSpec]?
    public init(name: String, description: String? = nil, args: [String: String]? = nil,
                required: Bool = false, argLimits: [String: UmicatArgSpec]? = nil) {
        self.name = name; self.description = description; self.args = args
        self.required = required; self.argLimits = argLimits
    }

    private enum CodingKeys: String, CodingKey { case name, description, args, required }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
        guard let raw = try c.decodeIfPresent([String: JSONValue].self, forKey: .args) else { return }
        var plain: [String: String] = [:]
        var limits: [String: UmicatArgSpec] = [:]
        for (k, v) in raw {
            switch v {
            case .string(let t): plain[k] = t
            case .object(let o):
                func num(_ x: JSONValue?) -> Double? {
                    switch x { case .number(let d): return d; case .integer(let i): return Double(i); default: return nil }
                }
                var t: String? = nil
                if case .string(let s)? = o["type"] { t = s }
                var e: [JSONValue]? = nil
                if case .array(let a)? = o["enum"] { e = a }
                limits[k] = UmicatArgSpec(type: t, oneOf: e, min: num(o["min"]), max: num(o["max"]))
            default: continue
            }
        }
        args = plain.isEmpty ? nil : plain
        argLimits = limits.isEmpty ? nil : limits
    }

    /// `args` and `argLimits` go out as one object, as the service reads it: a type
    /// name, or an object with limits.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(description, forKey: .description)
        if required { try c.encode(true, forKey: .required) }
        if args != nil || argLimits != nil {
            var out: [String: JSONValue] = [:]
            for (k, v) in args ?? [:] { out[k] = .string(v) }
            for (k, spec) in argLimits ?? [:] {
                var o: [String: JSONValue] = [:]
                if let t = spec.type ?? args?[k] { o["type"] = .string(t) }
                if let e = spec.oneOf { o["enum"] = .array(e) }
                if let m = spec.min { o["min"] = .number(m) }
                if let m = spec.max { o["max"] = .number(m) }
                out[k] = .object(o)
            }
            try c.encode(out, forKey: .args)
        }
    }
}

/// Limits on one arg. `type` may be left out when `oneOf` or a range says it, or
/// when the arg's type is in `UmicatActionDef.args`.
public struct UmicatArgSpec {
    public var type: String?
    /// The allowed values (sent as `enum`).
    public var oneOf: [JSONValue]?
    public var min: Double?
    public var max: Double?
    public init(type: String? = nil, oneOf: [JSONValue]? = nil, min: Double? = nil, max: Double? = nil) {
        self.type = type; self.oneOf = oneOf; self.min = min; self.max = max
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
    /// This call's use of conversation memory (0.5.0). nil = none.
    public var memory: UmicatMemoryOption?
    public init(playbook: String, observation: JSONValue? = nil, history: [UmicatMessage]? = nil,
                actions: [UmicatActionDef]? = nil, options: UmicatOptions? = nil, memory: UmicatMemoryOption? = nil) {
        self.playbook = playbook; self.observation = observation; self.history = history
        self.actions = actions; self.options = options; self.memory = memory
    }
}

/// A call's memory use (ADR-078). The service puts this player's stored
/// conversation under `key` in front of `history` (when `readMaxChars` is set)
/// and stores this turn (when `write`) — send only the NEW lines in `history` then.
/// A player who did not sign in has none (403, reason `memory_needs_player`); a
/// released app reads only once the developer set "Memory per call" in the Dashboard.
public struct UmicatMemoryOption: Codable {
    public var key: String
    public var read: Read?
    public var write: Bool?
    /// Expire this many days after this call; 0 = never; nil keeps what the memory has.
    public var expiresInDays: Int?
    public struct Read: Codable {
        public var maxChars: Int
        public init(maxChars: Int) { self.maxChars = maxChars }
    }
    public init(key: String, readMaxChars: Int? = nil, write: Bool = false, expiresInDays: Int? = nil) {
        self.key = key
        self.read = readMaxChars.map { Read(maxChars: $0) }
        self.write = write ? true : nil
        self.expiresInDays = expiresInDays
    }
}

/// What an act call did with memory.
public struct UmicatMemoryResult: Codable {
    /// Characters of stored conversation attached to the call.
    public var attachedChars: Int
    /// True when this turn was stored.
    public var stored: Bool
}

public struct UmicatMemoryKey: Codable {
    public var key: String
    public var chars: Int
    public var entries: Int
    public var expiresAt: String?
    public var updatedAt: String?
}

/// One stored turn or fact. `content` is the stored JSON:
/// a turn is `{history, say?, do?}`, a fact is `{fact}`.
public struct UmicatMemoryEntry: Codable {
    public var kind: String
    public var content: JSONValue?
    public var at: String?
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
    /// Calls that broke a limit in `UmicatActionDef.argLimits`. Not carried out. Nil when none.
    public var rejected: [UmicatRejectedCall]?
    /// Actions marked `required` with no accepted call this turn. Your game decides what that means. Nil when none.
    public var missing: [String]?
    /// What this call did with memory; nil when the request asked for none.
    public var memory: UmicatMemoryResult?
}

/// A call that broke a declared limit. `reason` is for a developer to read, not to branch on.
public struct UmicatRejectedCall: Codable {
    public var name: String
    public var args: JSONValue?
    public var reason: String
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
