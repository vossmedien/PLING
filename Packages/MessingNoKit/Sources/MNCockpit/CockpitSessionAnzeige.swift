import Foundation

/// Only the deliberately published display fields cross into Matrix. Never derive a name from an ID or cwd.
public struct CockpitSessionAnzeige: Equatable, Sendable {
    public let project: String
    public let session: String

    /// What a session's project is called until the Cockpit names it. A fallback, never a lasting name: the project
    /// replaces it as soon as a task or `cockpit_sessions` lists the session (#65).
    public static let unknownProject = "Projekt unbekannt"

    /// The longest label that goes into the room.
    static let maxLength = 60

    /// The session of a workflow task. `session` is its row of `cockpit_sessions`, which names the project when the
    /// task does not; `known` is what the room was told before: a name once published is not taken back.
    public init(task: CockpitTaskRow, session: CockpitSessionRow? = nil, known: CockpitConversation? = nil,
                firstSeen: Date) {
        let names = (task.projectNames ?? []).map(Self.short).filter { !$0.isEmpty }
        project = names.isEmpty ? Self.project(session, known: known) : Self.short(names.joined(separator: ", "))
        let started = task.sessionCreatedAt ?? task.goalStart ?? firstSeen
        let time = started.formatted(.dateTime.hour().minute())
        self.session = Self.label(task.objective) ?? Self.label(task.firstPrompt ?? "") ?? "\(project) · \(time)"
    }

    /// A session `cockpit_tasks` does not list: the worker of an external order, a lead, an interactive session.
    /// `row` is its row of `cockpit_sessions`, nil while nobody listed it. The label is the first line of its goal,
    /// else the label the room knows, else the question's title, else project and time; a stored fallback keeps its
    /// time when the project's name arrives later.
    public init(unlisted row: CockpitSessionRow?, known: CockpitConversation? = nil, questionTitle: String? = nil,
                at: Date) {
        let project = Self.project(row, known: known)
        self.project = project
        let time = known.flatMap(Self.fallbackTime) ?? at.formatted(.dateTime.hour().minute())
        let kept = known.flatMap { Self.fallbackTime($0) == nil ? $0.displaySubtitle.flatMap(Self.label) : nil }
        session = Self.label(row?.goal ?? "") ?? kept ?? Self.label(questionTitle ?? "") ?? "\(project) · \(time)"
    }

    /// The listed project's name, filtered like a label: a "name" that is a folder or an ID never leaves (N11).
    private static func project(_ row: CockpitSessionRow?, known: CockpitConversation?) -> String {
        label(row?.project ?? "") ?? known?.displayTitle ?? unknownProject
    }

    /// The time of a stored "project · time" label, nil for any other label.
    private static func fallbackTime(_ known: CockpitConversation) -> String? {
        guard let subtitle = known.displaySubtitle else { return nil }
        for prefix in [unknownProject, known.displayTitle].map({ "\($0) · " }) where subtitle.hasPrefix(prefix) {
            // Filtered again: a label stored before the N11 filter must not ride along as a "time".
            return label(String(subtitle.dropFirst(prefix.count)))
        }
        return nil
    }

    /// The first non-empty line, shortened; nil when it is empty or carries a path or an ID (N11: folders and IDs
    /// stay local). Briefings often start with a working folder or a delegation ID, so such a line is dropped whole.
    static func label(_ text: String) -> String? {
        let line = firstLine(text)
        guard !line.isEmpty, !revealsAddress(line) else { return nil }
        return shorten(line)
    }

    static func short(_ text: String) -> String { shorten(firstLine(text)) }

    /// The subtitle a stored conversation may announce in the room: filtered like a new label, else project + time.
    static func roomSubtitle(_ conversation: CockpitConversation) -> String? {
        guard conversation.kind == .session else { return conversation.subtitle }
        return conversation.displaySubtitle.flatMap(label)
            ?? "\(conversation.displayTitle) · \(conversation.lastAt.formatted(.dateTime.hour().minute()))"
    }

    private static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
    }

    private static func shorten(_ line: String) -> String {
        line.count > maxLength ? String(line.prefix(maxLength - 1)) + "…" : line
    }

    /// A path, a UUID or an ID (delegation, session, commit or thread IDs). Deliberately broad: a wrongly dropped
    /// line only costs the fallback "project · time", a missed one leaves the device.
    static func revealsAddress(_ line: String) -> Bool {
        let patterns = [
            // A slash that does not follow a letter or digit starts a path: `/x`, `~/x`, `./x`, `../x`, `=/x`, `„/x`,
            // also the `//` of a URL. "Ja/Nein" stays.
            #"(^|[^\p{L}\p{N}])~?\.{0,2}/[^\s/]"#,
            // Two slashes in one word: a relative folder path such as `Apps/Apple/macOS`.
            #"[^\s/]+/[^\s/]+/[^\s/]"#,
            // Windows paths, shell variables, file URLs.
            #"\\"#,
            #"\$[A-Za-z_{(]"#,
            #"(?i)\bfile:"#,
            #"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#,
            // A hex ID of six or more characters with digits and letters, or a number of six or more digits.
            #"(?<![0-9A-Za-z])(?=[0-9A-Fa-f]*[0-9])(?=[0-9A-Fa-f]*[A-Fa-f])[0-9A-Fa-f]{6,}(?![0-9A-Za-z])"#,
            #"(?<![0-9A-Za-z])[0-9]{6,}(?![0-9A-Za-z])"#,
        ]
        return patterns.contains { line.range(of: $0, options: .regularExpression) != nil }
    }
}
