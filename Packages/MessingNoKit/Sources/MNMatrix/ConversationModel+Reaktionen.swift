import MNCore

extension ConversationModel {
    /// Who set this reaction, the own account first as „Du“ (#106). A ghost of an own login is the user too.
    public func reaktionsNamen(_ reaktion: ChatMessage.Reaction) -> [String] {
        let fremde = reaktion.senders.filter { $0 != eigeneKennung && !eigeneGhosts.contains($0) }
        let eigene = reaktion.mine || fremde.count < reaktion.senders.count
        return (eigene ? ["Du"] : []) + fremde.map(name(for:))
    }
}
