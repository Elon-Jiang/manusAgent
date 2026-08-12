import AppKit
import Combine

class PanelStore: ObservableObject {
    static let defaultFontName = "Menlo-Regular"
    static let defaultRowHeight: CGFloat = 750

    static let availableMonospacedFonts: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted { $0.lowercased() < $1.lowercased() }
    }()
    static let minRowHeight: CGFloat = 200
    static let maxRowHeight: CGFloat = 4000

    @Published var panels: [PanelModel] = []
    @Published var fontSize: CGFloat = 16
    @Published var fontName: String = PanelStore.defaultFontName
    @Published var rowHeight: CGFloat = PanelStore.defaultRowHeight
    @Published var focusedCellID: UUID?
    @Published var showHelp: Bool = false
    @Published var mailboxMessages: [MailboxMessage] = []
    private var nextIndex = 1
    private var autosaveCancellables: Set<AnyCancellable> = []
    private var nestedCancellables: Set<AnyCancellable> = []
    private var terminationObserver: Any?
    private var clickMonitor: Any?
    private var cliServer: CLIServer?

    // Focus tracking: row index + cell index within that row
    var focusedRow: Int = 0
    var focusedCell: Int = 0

    init() {
        let saved = PersistenceManager.load()
        if let saved = saved, !saved.panels.isEmpty {
            nextIndex = saved.nextIndex
            fontSize = saved.fontSize ?? 16
            let candidate = saved.fontName ?? PanelStore.defaultFontName
            fontName = PanelStore.availableMonospacedFonts.contains(candidate)
                ? candidate
                : PanelStore.defaultFontName
            rowHeight = saved.rowHeight ?? PanelStore.defaultRowHeight
            for (i, state) in saved.panels.enumerated() {
                panels.append(PanelModel.from(state: state, index: i))
            }
            mailboxMessages = saved.mailboxMessages ?? []
            ensureMasterRow()
            normalizeOrganization()
            renumberRows()
            print("[InfiniteScroll] Restored \(saved.panels.count) panels, fontSize=\(fontSize), fontName=\(fontName)")
            // Clean up orphaned tmux sessions from previous runs
            let activeCellIDs = Set(panels.flatMap { $0.cells.filter { $0.type == .terminal }.map { $0.id } })
            DispatchQueue.global(qos: .utility).async {
                TmuxManager.cleanupOrphans(activeCellIDs: activeCellIDs)
            }
            // Default focus to first worker row, not the master
            focusedRow = panels.count > 1 ? 1 : 0
            focusedCell = 0
            scheduleFocus()
        } else {
            print("[InfiniteScroll] No saved state found, creating fresh panels")
            // Master row first, then one worker row
            panels.append(PanelModel(index: 0, isMaster: true))
            addPanel()
            normalizeOrganization()
        }

        $panels
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &autosaveCancellables)

        // Re-subscribe to nested changes whenever the panels array changes
        $panels
            .sink { [weak self] panels in self?.subscribeToNestedChanges(panels) }
            .store(in: &autosaveCancellables)

        $fontSize
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &autosaveCancellables)

        $fontName
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &autosaveCancellables)

        $rowHeight
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &autosaveCancellables)

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Cancel debounced saves and force immediate save
            self?.autosaveCancellables.removeAll()
            self?.nestedCancellables.removeAll()
            self?.save()
        }

        // Track mouse clicks to update focus from first responder
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self?.syncFocusFromFirstResponder()
            }
            return event
        }

        // Boot the CLI IPC server so external agents can drive the app.
        cliServer = CLIServer(store: self)
        cliServer?.start()

        // Organization metadata was added after the original workspace format.
        // Persist a normalized snapshot immediately so a restarted runtime keeps
        // the same node identities and credentials.
        DispatchQueue.main.async { [weak self] in self?.save() }
    }

    deinit {
        if let observer = terminationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    // MARK: - Sync focus from actual first responder

    func syncFocusFromFirstResponder() {
        guard let responder = NSApp.keyWindow?.firstResponder as? NSView else { return }

        for (rowIdx, panel) in panels.enumerated() {
            for (cellIdx, cell) in panel.cells.enumerated() {
                switch cell.type {
                case .terminal:
                    if let termView = TerminalViewRegistry.shared.view(for: cell.id),
                       responder === termView || responder.isDescendant(of: termView) {
                        focusedRow = rowIdx
                        focusedCell = cellIdx
                        focusedCellID = cell.id
                        return
                    }
                case .notes:
                    if responder is NotesTextView {
                        // Check if this notes view matches
                        if let notesView = NotesViewRegistry.shared.view(for: cell.id),
                           responder === notesView {
                            focusedRow = rowIdx
                            focusedCell = cellIdx
                            focusedCellID = cell.id
                            return
                        }
                    }
                }
            }
        }
    }

    // MARK: - Row operations

    /// Ensure exactly one master row exists at index 0. Demotes any extras to workers.
    private func ensureMasterRow() {
        // Demote duplicates (shouldn't happen, defensive)
        var foundMaster = false
        for panel in panels {
            if panel.isMaster {
                if foundMaster {
                    // Can't unset isMaster (it's a let). Just leave it; renumber will hide it.
                }
                foundMaster = true
            }
        }
        if panels.first?.isMaster == true { return }
        // No master at index 0 — create one
        panels.insert(PanelModel(index: 0, isMaster: true), at: 0)
    }

    /// Guarantees the fixed three-level topology used by the agent control plane.
    /// The first terminal in Row 0 is the root; the first terminal in any other
    /// row is its leader; remaining terminals are workers owned by that leader.
    func normalizeOrganization() {
        guard let master = panels.first else { return }
        let rootCell = ensureFirstTerminal(in: master)
        if rootCell.agentNode == nil || rootCell.agentNode?.role != .root {
            rootCell.agentNode = AgentNode(role: .root)
        }
        let rootID = rootCell.agentNode!.id

        for panel in panels.dropFirst() {
            let leaderCell = ensureFirstTerminal(in: panel)
            if leaderCell.agentNode == nil || leaderCell.agentNode?.role != .leader {
                leaderCell.agentNode = AgentNode(role: .leader, parentNodeID: rootID)
            } else {
                leaderCell.agentNode!.parentNodeID = rootID
            }
            let leaderID = leaderCell.agentNode!.id
            for cell in panel.cells where cell.type == .terminal && cell.id != leaderCell.id {
                if cell.agentNode == nil || cell.agentNode?.role != .worker {
                    cell.agentNode = AgentNode(role: .worker, parentNodeID: leaderID)
                } else {
                    cell.agentNode!.parentNodeID = leaderID
                }
            }
            ensureMailbox(in: panel)
        }
        ensureMailbox(in: master)
    }

    private func ensureFirstTerminal(in panel: PanelModel) -> CellModel {
        if let terminal = panel.cells.first(where: { $0.type == .terminal }) { return terminal }
        let terminal = CellModel(type: .terminal)
        panel.cells.insert(terminal, at: 0)
        return terminal
    }

    private func ensureMailbox(in panel: PanelModel) {
        if !panel.cells.contains(where: { $0.isMailbox }) {
            if let existingNotes = panel.cells.first(where: { $0.type == .notes }) {
                existingNotes.isMailbox = true
            } else {
                panel.cells.append(CellModel(type: .notes, text: "", isMailbox: true))
            }
        }
        panel.showNotes = true
    }

    func addPanel() {
        let panel = PanelModel(index: panels.count)
        nextIndex += 1
        // Never insert before the master row at index 0
        let proposed = focusedRow + 1
        let insertAt = max(1, min(proposed, panels.count))
        panels.insert(panel, at: insertAt)
        normalizeOrganization()
        renumberRows()
        focusedRow = insertAt
        focusedCell = 0
        scheduleFocus()
    }

    func removePanel(id: UUID) {
        guard let panel = panels.first(where: { $0.id == id }) else { return }
        // Master row cannot be removed.
        if panel.isMaster { return }

        for cell in panel.cells where cell.type == .terminal {
            let sessionName = TmuxManager.sessionName(for: cell.id)
            DispatchQueue.global(qos: .utility).async {
                TmuxManager.killSession(sessionName)
            }
        }
        panels.removeAll { $0.id == id }
        // Master always remains, so panels is never empty here. Don't terminate.
        focusedRow = min(focusedRow, max(panels.count - 1, 0))
        clampCell()
        renumberRows()
    }

    private func renumberRows() {
        for (i, panel) in panels.enumerated() {
            if panel.isMaster {
                panel.title = "Master · Row #0"
            } else {
                panel.title = "Row #\(i)"
            }
        }
    }

    // MARK: - Cell operations

    func duplicateCurrentCell() {
        syncFocusFromFirstResponder()
        guard focusedRow < panels.count else { return }
        let panel = panels[focusedRow]
        guard focusedCell < panel.cells.count else { return }

        let current = panel.cells[focusedCell]
        // Always duplicate as a terminal cell (notes is toggled separately)
        let sourceCwd: String
        if current.type == .terminal {
            let sessionName = TmuxManager.sessionName(for: current.id)
            sourceCwd = TmuxManager.paneCwd(session: sessionName) ?? current.cwd
        } else {
            // Cmd+D on notes: use cwd of the last terminal in this row
            sourceCwd = panel.cells.last(where: { $0.type == .terminal })?.cwd ?? NSHomeDirectory()
        }
        let parentID = panel.cells.first(where: { $0.type == .terminal })?.agentNode?.id
        let newCell = CellModel(type: .terminal, cwd: sourceCwd,
                                agentNode: AgentNode(role: .worker, parentNodeID: parentID))
        // Insert before the notes cell (if present) to keep notes rightmost
        let insertIdx: Int
        if let notesIdx = panel.cells.firstIndex(where: { $0.isMailbox || $0.type == .notes }) {
            insertIdx = notesIdx
        } else {
            insertIdx = focusedCell + 1
        }
        panel.cells.insert(newCell, at: insertIdx)
        focusedCell = insertIdx
        objectWillChange.send()
        scheduleFocus()
    }

    func closeCurrentCell() {
        syncFocusFromFirstResponder()
        guard focusedRow < panels.count else { return }
        let panel = panels[focusedRow]
        guard focusedCell < panel.cells.count else { return }

        // Master row must always retain its last terminal cell.
        if panel.isMaster && panel.cells.count <= 1 {
            NSSound.beep()
            return
        }

        let cell = panel.cells[focusedCell]
        if cell.agentNode?.role == .root || cell.agentNode?.role == .leader {
            NSSound.beep()
            return
        }
        // Kill tmux session when explicitly closing a terminal cell
        if cell.type == .terminal {
            let sessionName = TmuxManager.sessionName(for: cell.id)
            DispatchQueue.global(qos: .utility).async {
                TmuxManager.killSession(sessionName)
            }
        }

        panel.cells.remove(at: focusedCell)
        objectWillChange.send()

        if panel.cells.isEmpty {
            removePanel(id: panel.id)
            return
        }

        focusedCell = min(focusedCell, panel.cells.count - 1)
        scheduleFocus()
    }

    // MARK: - Zoom

    func zoomIn() {
        fontSize = min(fontSize + 1, 32)
    }

    func zoomOut() {
        fontSize = max(fontSize - 1, 8)
    }

    // MARK: - Focus navigation

    func focusUp() {
        guard panels.count > 1 else { return }
        focusedRow = (focusedRow - 1 + panels.count) % panels.count
        clampCell()
        applyFocus()
    }

    func focusDown() {
        guard panels.count > 1 else { return }
        focusedRow = (focusedRow + 1) % panels.count
        clampCell()
        applyFocus()
    }

    func focusLeft() {
        guard focusedRow < panels.count else { return }
        let count = panels[focusedRow].cells.count
        guard count > 1 else { return }
        focusedCell = (focusedCell - 1 + count) % count
        applyFocus()
    }

    func focusRight() {
        guard focusedRow < panels.count else { return }
        let count = panels[focusedRow].cells.count
        guard count > 1 else { return }
        focusedCell = (focusedCell + 1) % count
        applyFocus()
    }

    private func clampCell() {
        guard focusedRow < panels.count else { return }
        let count = panels[focusedRow].cells.count
        if focusedCell >= count {
            focusedCell = max(count - 1, 0)
        }
    }

    private func scheduleFocus() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.applyFocus()
        }
    }

    private func applyFocus() {
        guard focusedRow < panels.count else { return }
        let panel = panels[focusedRow]
        guard focusedCell < panel.cells.count else { return }

        let cell = panel.cells[focusedCell]
        focusedCellID = cell.id

        switch cell.type {
        case .terminal:
            TerminalViewRegistry.shared.focus(id: cell.id)
        case .notes:
            NotesViewRegistry.shared.focus(id: cell.id)
        }
    }

    // MARK: - Nested observation

    /// Subscribe to objectWillChange on each panel and its cells so that
    /// edits to notes text (or any nested property) trigger autosave.
    private func subscribeToNestedChanges(_ panels: [PanelModel]) {
        nestedCancellables.removeAll()
        for panel in panels {
            panel.objectWillChange
                .debounce(for: .seconds(2), scheduler: RunLoop.main)
                .sink { [weak self] _ in self?.save() }
                .store(in: &nestedCancellables)
            for cell in panel.cells {
                cell.objectWillChange
                    .debounce(for: .seconds(2), scheduler: RunLoop.main)
                    .sink { [weak self] _ in self?.save() }
                    .store(in: &nestedCancellables)
            }
        }
    }

    // MARK: - Persistence

    func save() {
        let state = AppState(
            panels: panels.map { $0.toState() },
            nextIndex: nextIndex,
            fontSize: fontSize,
            fontName: fontName,
            rowHeight: rowHeight,
            mailboxMessages: mailboxMessages
        )
        PersistenceManager.save(state)
    }

    // MARK: - Agent organization and mailbox

    func node(for id: UUID) -> AgentNode? {
        panels.lazy.flatMap(\.cells).first(where: { $0.agentNode?.id == id })?.agentNode
    }

    func cell(forNode id: UUID) -> CellModel? {
        panels.lazy.flatMap(\.cells).first(where: { $0.agentNode?.id == id })
    }

    func rowIndex(forNode id: UUID) -> Int? {
        panels.firstIndex { panel in panel.cells.contains { $0.agentNode?.id == id } }
    }

    func spawnRow(for root: AgentNode) -> AgentNode? {
        guard root.role == .root else { return nil }
        let panel = PanelModel(index: panels.count)
        panels.append(panel)
        normalizeOrganization()
        renumberRows()
        return panel.cells.first(where: { $0.agentNode?.role == .leader })?.agentNode
    }

    func spawnWorker(for leader: AgentNode) -> AgentNode? {
        guard leader.role == .leader, let row = rowIndex(forNode: leader.id), row > 0 else { return nil }
        let panel = panels[row]
        let cwd = panel.cells.first(where: { $0.agentNode?.id == leader.id })?.cwd ?? NSHomeDirectory()
        let worker = CellModel(type: .terminal, cwd: cwd,
                               agentNode: AgentNode(role: .worker, parentNodeID: leader.id))
        let insertAt = panel.cells.firstIndex(where: { $0.isMailbox }) ?? panel.cells.count
        panel.cells.insert(worker, at: insertAt)
        objectWillChange.send()
        return worker.agentNode
    }

    func children(of nodeID: UUID) -> [AgentNode] {
        panels.lazy.flatMap(\.cells).compactMap(\.agentNode).filter { $0.parentNodeID == nodeID }
    }

    func canCommunicate(_ sender: AgentNode, with recipient: AgentNode) -> Bool {
        sender.parentNodeID == recipient.id || recipient.parentNodeID == sender.id
    }

    func appendMessage(sender: AgentNode, recipient: AgentNode, kind: String, body: String) -> MailboxMessage? {
        guard canCommunicate(sender, with: recipient), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let message = MailboxMessage(senderNodeID: sender.id, recipientNodeID: recipient.id, kind: kind, body: body)
        mailboxMessages.append(message)
        objectWillChange.send()
        return message
    }

    func mailboxText(for mailbox: CellModel) -> String {
        guard let panel = panels.first(where: { $0.cells.contains(where: { $0.id == mailbox.id }) }),
              let leader = panel.cells.first(where: { $0.agentNode?.role == (panel.isMaster ? .root : .leader) })?.agentNode
        else { return "# Mailbox\n\nNo agent node is available." }

        let formatter = ISO8601DateFormatter()
        let visible: [MailboxMessage]
        if leader.role == .root {
            visible = mailboxMessages.filter { $0.senderNodeID == leader.id || $0.recipientNodeID == leader.id }
        } else {
            let related = Set(children(of: leader.id).map(\.id) + [leader.parentNodeID].compactMap { $0 })
            visible = mailboxMessages.filter {
                ($0.senderNodeID == leader.id && related.contains($0.recipientNodeID)) ||
                ($0.recipientNodeID == leader.id && related.contains($0.senderNodeID))
            }
        }
        let lines = visible.sorted { $0.createdAt < $1.createdAt }.map { message in
            "[\(formatter.string(from: message.createdAt))] \(shortNode(message.senderNodeID)) → \(shortNode(message.recipientNodeID)) [\(message.kind)]\n\(message.body)"
        }
        let title = "# Mailbox · \(leader.role.displayName)\nNode: \(leader.id.uuidString)"
        return lines.isEmpty ? "\(title)\n\nNo messages." : "\(title)\n\n\(lines.joined(separator: "\n\n"))"
    }

    func prompt(for node: AgentNode) -> String {
        let parent = node.parentNodeID?.uuidString ?? "none"
        let childrenText: String
        switch node.role {
        case .root: childrenText = "You may create rows and manage only their leader nodes."
        case .leader: childrenText = "You may create and manage workers only in your own row."
        case .worker: childrenText = "You may not create or manage child agents."
        }
        return """
        You are \(node.role.displayName) in Infinite Scroll.
        Your node ID is \(node.id.uuidString).
        Your direct parent node is \(parent).

        Communicate only through `infinite-scroll agent`. You may exchange messages only with your direct parent or direct children. Do not use the administration CLI to inspect, message, or control other rows.

        On activation: run `infinite-scroll agent inbox`, then perform authorized work. Use `report`, `request`, or `escalate` to communicate upward.

        \(childrenText)
        """
    }

    private func shortNode(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }
}
