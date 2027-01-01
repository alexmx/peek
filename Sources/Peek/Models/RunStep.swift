import CoreGraphics
import Foundation

/// What `peek run` is given: the app to drive and the steps to run in it.
///
/// Decoding is strict, so a typo anywhere fails before the first step touches the app:
/// unknown kinds and fields, missing fields and contradictory ones all throw `invalidRun` or
/// `invalidStep`.
struct RunPlan: Decodable {
    let app: String?
    let pid: Int32?
    let windowID: UInt32?
    let steps: [RunStep]

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case app, pid
        case windowID = "window_id"
        case steps
    }

    /// Decode a plan from JSON text.
    static func decode(_ data: Data) throws -> RunPlan {
        do {
            return try JSONDecoder().decode(RunPlan.self, from: data)
        } catch let error as DecodingError {
            throw PeekError.invalidRun(error.fieldMessage)
        }
    }

    init(from decoder: Decoder) throws {
        do {
            try self.init(strictlyFrom: decoder)
        } catch let error as DecodingError {
            throw PeekError.invalidRun(error.fieldMessage)
        }
    }

    private init(strictlyFrom decoder: Decoder) throws {
        try decoder.rejectUnknownFields(allowed: CodingKeys.allCases.map(\.rawValue), error: PeekError.invalidRun)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.app = try container.decodeIfPresent(String.self, forKey: .app)
        self.pid = try container.wholeNumber(Int32.self, .pid)
        self.windowID = try container.wholeNumber(UInt32.self, .windowID)
        if app?.isEmpty == true { throw PeekError.invalidRun("app is empty.") }
        // Given more than one, targeting would silently pick one of them.
        guard [app != nil, pid != nil, windowID != nil].count(where: \.self) == 1 else {
            throw PeekError.invalidRun("Say which app to use with exactly one of app, pid or window_id.")
        }

        var list = try container.nestedUnkeyedContainer(forKey: .steps)
        var steps: [RunStep] = []
        while !list.isAtEnd {
            do {
                try steps.append(list.decode(RunStep.self))
            } catch let error as DecodingError {
                throw PeekError.invalidStep(steps.count + 1, error.fieldMessage)
            } catch PeekError.invalidRun(let reason) {
                throw PeekError.invalidStep(steps.count + 1, reason)
            }
        }
        guard !steps.isEmpty else { throw PeekError.invalidRun("There are no steps to run.") }
        self.steps = steps
    }
}

/// One step of a run, checked and ready to perform.
struct RunStep: Decodable {
    enum Kind: String, LenientStringEnum {
        case expect, press, click, scroll, type, key, capture
    }

    /// An element to wait for, and for how long.
    struct Query {
        static let defaultTimeout: TimeInterval = 2

        let filter: ElementFilter
        let timeout: TimeInterval

        /// `role Button, title "Save"`
        var description: String {
            [
                filter.role.map { "role \($0)" },
                filter.title.map { "title \"\($0)\"" },
                filter.value.map { "value \"\($0)\"" },
                filter.description.map { "desc \"\($0)\"" },
                filter.focused.map { $0 ? "focused" : "not focused" }
            ].compactMap(\.self).joined(separator: ", ")
        }
    }

    /// Where a click or scroll goes: a screen point, or a matched element's centre plus an offset.
    enum Spot {
        case point(x: Int, y: Int)
        case element(Query, dx: Int, dy: Int)
    }

    struct Click {
        let button: InteractionManager.MouseButton
        let count: Int
        let flags: CGEventFlags
    }

    enum Action {
        case expect(Query, absent: Bool)
        case press(Query)
        case click(Spot, Click)
        case scroll(Spot, deltaX: Int, deltaY: Int)
        case type(String, requireFocus: Bool)
        case key(name: String, code: CGKeyCode, flags: CGEventFlags, requireFocus: Bool)
        case capture(output: String?)
    }

    let action: Action

    var kind: Kind {
        switch action {
        case .expect: .expect
        case .press: .press
        case .click: .click
        case .scroll: .scroll
        case .type: .type
        case .key: .key
        case .capture: .capture
        }
    }

    /// Whether the step can change what the app shows, so the next one must let it settle.
    var changesUI: Bool {
        switch kind {
        case .press, .click, .scroll, .type, .key: true
        case .expect, .capture: false
        }
    }

    /// The element the step waits for, if it names one.
    var query: Query? {
        switch action {
        case .expect(let query, _), .press(let query): query
        case .click(.element(let query, _, _), _), .scroll(.element(let query, _, _), _, _): query
        case .click, .scroll, .type, .key, .capture: nil
        }
    }

    // MARK: - Decoding

    /// Every field a step can have. peek_run's schema must describe each one.
    static let fieldNames = CodingKeys.allCases.map(\.rawValue)

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case `do`, role, title, value, desc, timeout, absent, focused
        case x, y, dx, dy, button, count, modifiers
        case deltaX = "delta_x", deltaY = "delta_y"
        case text, key, output
        case requireFocus = "require_focus"
    }

    private static func fields(of kind: Kind) -> [CodingKeys] {
        let query: [CodingKeys] = [.role, .title, .value, .desc, .timeout]
        let spot: [CodingKeys] = query + [.x, .y, .dx, .dy]
        return switch kind {
        case .expect: query + [.absent, .focused]
        case .press: query
        case .click: spot + [.button, .count, .modifiers]
        case .scroll: spot + [.deltaX, .deltaY]
        case .type: [.text, .requireFocus]
        case .key: [.key, .modifiers, .requireFocus]
        case .capture: [.output]
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .do)
        try decoder.rejectUnknownFields(
            allowed: ["do"] + Self.fields(of: kind).map(\.rawValue),
            error: { PeekError.invalidRun("\(kind.rawValue): \($0)") }
        )
        do {
            self.action = try Self.action(kind, from: container)
        } catch PeekError.invalidRun(let reason) {
            throw PeekError.invalidRun("\(kind.rawValue): \(reason)")
        }
    }

    private static func action(
        _ kind: Kind,
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> Action {
        switch kind {
        case .expect:
            return try .expect(
                requiredQuery(from: container, orFocused: true),
                absent: container.decodeIfPresent(Bool.self, forKey: .absent) ?? false
            )
        case .press:
            return try .press(requiredQuery(from: container))
        case .click:
            let count = try container.wholeNumber(Int.self, .count) ?? 1
            guard (1...3).contains(count) else { throw PeekError.invalidRun("count must be 1, 2 or 3.") }
            return try .click(spot(from: container), Click(
                button: container.decodeIfPresent(InteractionManager.MouseButton.self, forKey: .button) ?? .left,
                count: count,
                flags: flags(from: container)
            ))
        case .scroll:
            let deltaX = try container.wholeNumber(Int.self, .deltaX) ?? 0
            let deltaY = try container.wholeNumber(Int.self, .deltaY) ?? 0
            guard deltaX != 0 || deltaY != 0 else { throw PeekError.invalidRun("needs delta_y or delta_x.") }
            return try .scroll(spot(from: container), deltaX: deltaX, deltaY: deltaY)
        case .type:
            return try .type(text(.text, from: container), requireFocus: requireFocus(from: container))
        case .key:
            let name = try text(.key, from: container)
            guard let code = KeyMapping.keyCode(named: name) else {
                throw PeekError.invalidRun("unknown key '\(name)'. Use one character or a name like return or escape.")
            }
            return try .key(
                name: name, code: code, flags: flags(from: container), requireFocus: requireFocus(from: container)
            )
        case .capture:
            return try .capture(output: optionalText(.output, from: container))
        }
    }

    private static func query(from container: KeyedDecodingContainer<CodingKeys>) throws -> Query? {
        let filter = try ElementFilter(
            role: optionalText(.role, from: container),
            title: optionalText(.title, from: container),
            value: optionalText(.value, from: container),
            description: optionalText(.desc, from: container),
            focused: container.decodeIfPresent(Bool.self, forKey: .focused)
        )
        let timeout = try container.decodeIfPresent(Double.self, forKey: .timeout)
        if let timeout, !(timeout > 0 && timeout <= StepRunner.timeLimit) {
            throw PeekError.invalidRun("timeout must be above 0 and at most \(Int(StepRunner.timeLimit)) seconds.")
        }
        if filter.isEmpty {
            guard timeout == nil else { throw PeekError.invalidRun("timeout only applies to an element.") }
            return nil
        }
        return Query(filter: filter, timeout: timeout ?? Query.defaultTimeout)
    }

    private static func requiredQuery(
        from container: KeyedDecodingContainer<CodingKeys>, orFocused: Bool = false
    ) throws -> Query {
        guard let query = try query(from: container) else {
            throw PeekError.invalidRun("needs role, title, value\(orFocused ? ", desc or focused: true" : " or desc").")
        }
        return query
    }

    private static func spot(from container: KeyedDecodingContainer<CodingKeys>) throws -> Spot {
        let x = try container.wholeNumber(Int.self, .x)
        let y = try container.wholeNumber(Int.self, .y)
        let dx = try container.wholeNumber(Int.self, .dx)
        let dy = try container.wholeNumber(Int.self, .dy)

        if let query = try query(from: container) {
            guard x == nil, y == nil else {
                throw PeekError.invalidRun("give an element or x and y, not both. dx and dy offset from an element.")
            }
            return .element(query, dx: dx ?? 0, dy: dy ?? 0)
        }
        guard let x, let y else {
            throw PeekError.invalidRun("needs an element (role, title, value or desc), or both x and y.")
        }
        guard dx == nil, dy == nil else { throw PeekError.invalidRun("dx and dy need an element.") }
        return .point(x: x, y: y)
    }

    private static func requireFocus(from container: KeyedDecodingContainer<CodingKeys>) throws -> Bool {
        try container.decodeIfPresent(Bool.self, forKey: .requireFocus) ?? false
    }

    private static func flags(from container: KeyedDecodingContainer<CodingKeys>) throws -> CGEventFlags {
        let names = try container.decodeIfPresent([String].self, forKey: .modifiers) ?? []
        do {
            return try KeyMapping.parseModifiers(KeyMapping.modifierTokens(names))
        } catch {
            throw PeekError.invalidRun(error.localizedDescription)
        }
    }

    private static func text(_ key: CodingKeys, from container: KeyedDecodingContainer<CodingKeys>) throws -> String {
        guard let text = try optionalText(key, from: container) else {
            throw PeekError.invalidRun("needs \(key.rawValue).")
        }
        return text
    }

    /// An empty string is a mistake, not "anything": as a filter it would never match.
    private static func optionalText(
        _ key: CodingKeys,
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> String? {
        let text = try container.decodeIfPresent(String.self, forKey: key)
        if text?.isEmpty == true { throw PeekError.invalidRun("\(key.rawValue) is empty.") }
        return text
    }
}

// MARK: - Decoding helpers

private extension KeyedDecodingContainer {
    /// A whole number in `T`'s range. Decoded as a Double, since the decoder rejects 1.5 or an
    /// out-of-range number as invalid JSON without naming the field.
    func wholeNumber<T: FixedWidthInteger>(_: T.Type, _ key: Key) throws -> T? {
        guard let number = try decodeIfPresent(Double.self, forKey: key) else { return nil }
        guard number.rounded() == number else {
            throw PeekError.invalidRun("\(key.stringValue) must be a whole number.")
        }
        guard let value = T(exactly: number) else {
            throw PeekError.invalidRun("\(key.stringValue) is out of range.")
        }
        return value
    }
}

private struct AnyField: CodingKey {
    let stringValue: String
    var intValue: Int? {
        nil
    }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        nil
    }
}

private extension Decoder {
    /// Decoders ignore fields they don't know, which would hide a misspelled one.
    func rejectUnknownFields(allowed: [String], error: (String) -> PeekError) throws {
        let unknown = try container(keyedBy: AnyField.self).allKeys.map(\.stringValue)
            .filter { !allowed.contains($0) }.sorted()
        guard unknown.isEmpty else {
            let names = unknown.map { "'\($0)'" }.joined(separator: ", ")
            throw error("unknown field \(names). Known fields: \(allowed.joined(separator: ", ")).")
        }
    }
}

private extension DecodingError {
    /// The problem in terms of the JSON's own fields.
    var fieldMessage: String {
        switch self {
        case .keyNotFound(let key, _):
            return "Missing \(key.stringValue)."
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            let field = context.codingPath.last { $0.intValue == nil }?.stringValue
            return "\(field ?? "the JSON") has the wrong type. \(context.debugDescription)"
        case .dataCorrupted(let context):
            // For text that isn't JSON, the underlying error says where.
            let detail = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            return [context.debugDescription, detail].compactMap(\.self).joined(separator: " ")
        @unknown default:
            return localizedDescription
        }
    }
}
