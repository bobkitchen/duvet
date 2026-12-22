import Foundation

/// Sound settings saved under a name, to use on any take.
public struct NamedSound: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var options: CleanOptions

    public init(id: UUID = UUID(), name: String, options: CleanOptions) {
        self.id = id
        self.name = name
        self.options = options
    }
}

/// The sounds saved on this Mac, and the one new takes start with. Saved as
/// JSON.
public struct SoundLibrary: Codable, Sendable, Equatable {
    /// How Duvet sounds out of the box. Always there, and never changed.
    public static let standard = NamedSound(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        name: "Standard", options: {
            var options = CleanOptions()
            options.style = .clean
            return options
        }()
    )

    /// The person's own, in the order they were saved.
    public private(set) var sounds: [NamedSound] = []
    private var startingID = Self.standard.id

    public init() {}

    /// For a Mac used before sounds had names, when a new take started from
    /// the last settings used: they become "My sound", so new takes go on
    /// sounding the same.
    public init(lastUsed: CleanOptions?) {
        guard let lastUsed, lastUsed != Self.standard.options else { return }
        save(lastUsed, as: suggestedName, startsNewTakes: true)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sounds = (try? c.decode([NamedSound].self, forKey: .sounds)) ?? []
        startingID = (try? c.decode(UUID.self, forKey: .startingID)) ?? Self.standard.id
    }

    public var all: [NamedSound] { [Self.standard] + sounds }

    /// What a new take starts with.
    public var starting: NamedSound { sounds.first { $0.id == startingID } ?? Self.standard }

    public mutating func setStarting(_ id: UUID) {
        startingID = id
    }

    /// The sound with exactly these settings, if there is one.
    public func sound(matching options: CleanOptions) -> NamedSound? {
        // Quality is the Mac's choice between fast and best, not part of how
        // it sounds.
        let options = options.with(style: Self.standard.options.style)
        return sounds.first { $0.options.with(style: options.style) == options } ?? (options == Self.standard.options ? Self.standard : nil)
    }

    /// The sound the settings are nearest to, for "Standard, adjusted": the
    /// one with the fewest settings changed. New recordings' sound wins a tie.
    public func closest(to options: CleanOptions) -> NamedSound {
        let start = starting
        return all.filter { $0.id != start.id }.reduce(start) { best, sound in
            sound.options.differences(from: options) < best.options.differences(from: options) ? sound : best
        }
    }

    public enum NameProblem: Sendable, Equatable {
        case empty
        /// "Standard" can't be replaced.
        case reserved
        /// Another saved sound has the name.
        case taken
    }

    /// What's wrong with calling a sound `name`, leaving out the sound
    /// that's being renamed.
    public func problem(with name: String, renaming id: UUID? = nil) -> NameProblem? {
        let name = Self.clean(name)
        if name.isEmpty { return .empty }
        if Self.same(name, Self.standard.name) { return .reserved }
        return sounds.contains { $0.id != id && Self.same($0.name, name) } ? .taken : nil
    }

    /// Saves the settings under `name`. A saved sound with that name is
    /// replaced. Does nothing if the name can't be used.
    @discardableResult
    public mutating func save(_ options: CleanOptions, as name: String, startsNewTakes: Bool = false) -> NamedSound? {
        var saved = NamedSound(name: Self.clean(name), options: options)
        switch problem(with: name) {
        case .empty, .reserved:
            return nil
        case .taken:
            guard let i = sounds.firstIndex(where: { Self.same($0.name, saved.name) }) else { return nil }
            saved.id = sounds[i].id
            sounds[i] = saved
        case nil:
            sounds.append(saved)
        }
        if startsNewTakes { startingID = saved.id }
        return saved
    }

    /// Does nothing if the name can't be used.
    public mutating func rename(_ id: UUID, to name: String) {
        guard problem(with: name, renaming: id) == nil, let i = sounds.firstIndex(where: { $0.id == id }) else { return }
        sounds[i].name = Self.clean(name)
    }

    /// New takes go back to Standard if they started with it.
    public mutating func remove(_ id: UUID) {
        sounds.removeAll { $0.id == id }
        if startingID == id { startingID = Self.standard.id }
    }

    /// "My sound", then "My sound 2", "My sound 3"…
    public var suggestedName: String {
        let base = "My sound"
        guard problem(with: base) != nil else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { problem(with: $0) == nil }!
    }

    private static func clean(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
}
