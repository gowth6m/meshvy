import Foundation
import OpenConvoyCore

/// Where a conversation stood just before one of its turns began, so the
/// person can edit an earlier message and go back to that point: the chat,
/// what the model had seen, and, for a thread with its own git worktree, the
/// files.
public struct TurnCheckpoint: Codable, Hashable, Sendable {
    /// The turn's number in its conversation, from 1.
    public var turn: Int
    public var at: Date
    /// The person's messages this turn answered. Editing one of them goes
    /// back to this checkpoint.
    public var messageIDs: [String]
    /// How much of the API runtime's transcript came before the turn.
    public var transcriptCount: Int
    /// The CLI session before the turn, if there was one.
    public var sessionID: String?
    /// The files, one snapshot per repository in the conversation's folder.
    /// Empty when the folder isn't the conversation's own git worktree.
    public var snapshots: [FileSnapshot]

    public init(
        turn: Int,
        at: Date,
        messageIDs: [String] = [],
        transcriptCount: Int = 0,
        sessionID: String? = nil,
        snapshots: [FileSnapshot] = []
    ) {
        self.turn = turn
        self.at = at
        self.messageIDs = messageIDs
        self.transcriptCount = transcriptCount
        self.sessionID = sessionID
        self.snapshots = snapshots
    }

    /// Whether going back here can also put the files back.
    public var hasFiles: Bool { !snapshots.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case turn, at, messageIDs, transcriptCount, sessionID, snapshots
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        turn = c.value(.turn, or: 0)
        at = c.value(.at, or: Date(timeIntervalSince1970: 0))
        messageIDs = c.value(.messageIDs, or: [])
        transcriptCount = c.value(.transcriptCount, or: 0)
        sessionID = c.optional(String.self, .sessionID)
        snapshots = c.value(.snapshots, or: [])
    }
}

/// One repository's working tree at a checkpoint, kept as a commit under a
/// hidden ref so git never collects it and it never shows as a branch.
public struct FileSnapshot: Codable, Hashable, Sendable {
    /// The repository's folder (the thread's worktree, or one inside it).
    public var repository: String
    /// `refs/openconvoy/checkpoints/<thread>/<turn>`
    public var ref: String
    /// A commit whose tree is every file that isn't ignored, committed or not.
    public var commit: String
    /// What HEAD pointed at then; nil in a repository with no commits yet.
    public var head: String?

    public init(repository: String, ref: String, commit: String, head: String?) {
        self.repository = repository
        self.ref = ref
        self.commit = commit
        self.head = head
    }
}
