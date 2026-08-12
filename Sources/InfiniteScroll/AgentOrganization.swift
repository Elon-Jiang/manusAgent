import Foundation
import InfiniteScrollProtocol

enum AgentRole: String, Codable {
    case root
    case leader
    case worker

    var displayName: String {
        switch self {
        case .root: return "Row 0 Governor"
        case .leader: return "Strategy Leader"
        case .worker: return "Worker"
        }
    }
}

struct AgentNode: Codable, Equatable {
    let id: UUID
    var role: AgentRole
    var parentNodeID: UUID?
    let credential: String

    init(id: UUID = UUID(), role: AgentRole, parentNodeID: UUID? = nil, credential: String = UUID().uuidString) {
        self.id = id
        self.role = role
        self.parentNodeID = parentNodeID
        self.credential = credential
    }
}

struct MailboxMessage: Codable, Identifiable, Equatable {
    let id: UUID
    let senderNodeID: UUID
    let recipientNodeID: UUID
    let kind: String
    let body: String
    let createdAt: Date

    init(id: UUID = UUID(), senderNodeID: UUID, recipientNodeID: UUID, kind: String, body: String, createdAt: Date = Date()) {
        self.id = id
        self.senderNodeID = senderNodeID
        self.recipientNodeID = recipientNodeID
        self.kind = kind
        self.body = body
        self.createdAt = createdAt
    }
}

extension AgentNode {
    func toInfo() -> AgentNodeInfo {
        AgentNodeInfo(
            id: id.uuidString,
            role: role.rawValue,
            parentNodeID: parentNodeID?.uuidString
        )
    }
}

extension MailboxMessage {
    func toInfo() -> MailboxMessageInfo {
        MailboxMessageInfo(
            id: id.uuidString,
            senderNodeID: senderNodeID.uuidString,
            recipientNodeID: recipientNodeID.uuidString,
            kind: kind,
            body: body,
            createdAt: ISO8601DateFormatter().string(from: createdAt)
        )
    }
}
