import Foundation

public enum CLISocket {
    public static var path: String {
        let home = NSHomeDirectory()
        return "\(home)/.infinite-scroll/socket"
    }
}

public struct CLIRequest: Codable {
    public var kind: String
    public var cell: String?
    public var row: String?
    public var text: String?
    public var keys: [String]?
    public var scrollback: Int?
    public var cellType: String?
    public var agentNodeID: String?
    public var credential: String?
    public var recipientNodeID: String?
    public var messageKind: String?
    public var command: String?

    public init(
        kind: String,
        cell: String? = nil,
        row: String? = nil,
        text: String? = nil,
        keys: [String]? = nil,
        scrollback: Int? = nil,
        cellType: String? = nil,
        agentNodeID: String? = nil,
        credential: String? = nil,
        recipientNodeID: String? = nil,
        messageKind: String? = nil,
        command: String? = nil
    ) {
        self.kind = kind
        self.cell = cell
        self.row = row
        self.text = text
        self.keys = keys
        self.scrollback = scrollback
        self.cellType = cellType
        self.agentNodeID = agentNodeID
        self.credential = credential
        self.recipientNodeID = recipientNodeID
        self.messageKind = messageKind
        self.command = command
    }
}

public struct AgentNodeInfo: Codable {
    public var id: String
    public var role: String
    public var parentNodeID: String?

    public init(id: String, role: String, parentNodeID: String?) {
        self.id = id
        self.role = role
        self.parentNodeID = parentNodeID
    }
}

public struct MailboxMessageInfo: Codable {
    public var id: String
    public var senderNodeID: String
    public var recipientNodeID: String
    public var kind: String
    public var body: String
    public var createdAt: String

    public init(id: String, senderNodeID: String, recipientNodeID: String, kind: String, body: String, createdAt: String) {
        self.id = id
        self.senderNodeID = senderNodeID
        self.recipientNodeID = recipientNodeID
        self.kind = kind
        self.body = body
        self.createdAt = createdAt
    }
}

public struct CellInfo: Codable {
    public var id: String
    public var ref: String
    public var index: Int
    public var type: String
    public var cwd: String?
    public var isRunning: Bool?
    public var focused: Bool

    public init(id: String, ref: String, index: Int, type: String, cwd: String?, isRunning: Bool?, focused: Bool) {
        self.id = id
        self.ref = ref
        self.index = index
        self.type = type
        self.cwd = cwd
        self.isRunning = isRunning
        self.focused = focused
    }
}

public struct RowInfo: Codable {
    public var id: String
    public var index: Int
    public var title: String
    public var focused: Bool
    public var cells: [CellInfo]

    public init(id: String, index: Int, title: String, focused: Bool, cells: [CellInfo]) {
        self.id = id
        self.index = index
        self.title = title
        self.focused = focused
        self.cells = cells
    }
}

public struct EventInfo: Codable {
    public var kind: String
    public var cellID: String?
    public var rowID: String?

    public init(kind: String, cellID: String? = nil, rowID: String? = nil) {
        self.kind = kind
        self.cellID = cellID
        self.rowID = rowID
    }
}

public struct CLIResponse: Codable {
    public var ok: Bool
    public var error: String?
    public var rows: [RowInfo]?
    public var text: String?
    public var cell: CellInfo?
    public var event: EventInfo?
    public var node: AgentNodeInfo?
    public var messages: [MailboxMessageInfo]?

    public init(
        ok: Bool,
        error: String? = nil,
        rows: [RowInfo]? = nil,
        text: String? = nil,
        cell: CellInfo? = nil,
        event: EventInfo? = nil,
        node: AgentNodeInfo? = nil,
        messages: [MailboxMessageInfo]? = nil
    ) {
        self.ok = ok
        self.error = error
        self.rows = rows
        self.text = text
        self.cell = cell
        self.event = event
        self.node = node
        self.messages = messages
    }

    public static func okEmpty() -> CLIResponse { CLIResponse(ok: true) }
    public static func failure(_ message: String) -> CLIResponse {
        CLIResponse(ok: false, error: message)
    }
}
