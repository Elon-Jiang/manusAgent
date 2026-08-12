# Infinite Scroll Agent Mailbox Architecture (V0)

**Status**: approved implementation design  
**Scope**: local macOS workspace; Row 0, strategy-row leaders, and workers  
**Objective**: make the existing terminal canvas a runtime-neutral agent organization in which communication is limited to direct parent/child relationships.

## Executive summary

Infinite Scroll already owns terminal lifecycle and tmux-backed persistence, but its current CLI is an administrator surface: a caller can send text to, capture, or change any non-master cell. This is incompatible with an organization where Row 0 manages leaders and a leader manages only its own workers.

V0 introduces a durable mailbox control plane. The rightmost memo in every row is its human-readable mailbox view. Terminal programs do not write that memo directly. They use `infinite-scroll agent` commands, authenticated with the node identity injected into that terminal at creation time. The app validates that the sender and receiver are immediate parent/child nodes before accepting a message.

The design deliberately does not depend on Codex, Claude Code, or any other terminal runtime. A runtime only needs to run the generated initialization prompt and use the agent CLI. tmux `send-keys` is used only to start or wake a child; durable delivery is the persisted mailbox.

## Organizational topology

```text
Row 0 terminal (root node)
  <-> Row n.1 terminal (leader node)
         <-> Row n.2+ terminals (worker nodes)
```

Rules:

1. The first terminal in Row 0 is the root node.
2. The first terminal in every non-zero row is that row's leader node.
3. Additional terminal cells in a non-zero row are workers whose parent is the row leader.
4. A root node can create and activate rows, which creates their leader.
5. A leader can create and activate workers in its own row.
6. Workers do not create children.
7. A node may exchange mailbox messages only with its immediate parent or immediate children. Sibling and skip-level delivery is rejected.

The product will retain an unrestricted `infinite-scroll` administration CLI for the human/operator. Agents are expected to use only `infinite-scroll agent`; this is the enforced application-level boundary. It is not a hostile-runtime sandbox: processes sharing the same macOS account are not protected from deliberate local compromise.

## Data and persistence

Every terminal cell gains a persistent `AgentNode` identity:

```text
id, role(root|leader|worker), parentNodeID, credential
```

Credentials are injected only into the terminal environment:

```text
INFINITE_SCROLL_AGENT_NODE_ID
INFINITE_SCROLL_AGENT_CREDENTIAL
```

Messages are append-only records in application state:

```text
id, senderNodeID, recipientNodeID, kind,
body, createdAt, acknowledgedAt
```

The mailbox memo is a projection of messages involving the row's leader. It is not the system of record and cannot be overwritten by an agent. Existing free-form Notes remain available only where manually created; automatic rightmost notes cells are reserved mailboxes.

## Agent CLI

The new surface is invoked inside an initialized terminal:

```sh
infinite-scroll agent prompt
infinite-scroll agent inbox
infinite-scroll agent send <direct-node-id> "..."
infinite-scroll agent report "..."
infinite-scroll agent request "..."
infinite-scroll agent escalate "..."
infinite-scroll agent spawn-row
infinite-scroll agent spawn-worker
infinite-scroll agent activate <direct-child-node-id> --command '<runtime command>'
```

`report`, `request`, and `escalate` always target the direct parent. A supplied target for `send` and `activate` must be a direct parent or child, as appropriate. The server—not the terminal runtime—checks credentials, node existence, and adjacency.

`prompt` returns a role-specific initialization prompt. For example, a new leader is told its node ID, parent, inbox command, allowed child-management commands, and explicit prohibitions against cross-row or skip-level communication. The same contract works for Codex, Claude Code, shell scripts, or future runtimes.

## Activation and delivery

```text
Root creates Row n
  -> app creates leader node + mailbox
  -> root reads the generated leader prompt
  -> root delivers initial task by mailbox
  -> root activates the leader with an arbitrary runtime command

Leader creates Row n.n
  -> app creates worker node + mailbox record
  -> leader delivers task by mailbox
  -> leader activates that worker
```

The app starts a child by sending the validated activation command to its tmux session. The child inherits its fixed node credentials from `TerminalWrapper`; the runtime command can therefore call `infinite-scroll agent prompt` and `infinite-scroll agent inbox` without runtime-specific integration.

If a terminal/runtime stops, its mailbox remains. A replacement runtime launched in the same cell receives the same identity and resumes from the same inbox.

## UI behavior

Each row has a rightmost mailbox cell. It shows an immutable, timestamped view of communication for that row's leader:

- Row 0: all messages between root and direct leaders.
- Row n: messages between that leader and Row 0 or its workers.

The cell is deliberately a view, not an editable shared text area. This avoids two agents overwriting one another's communication record. The active terminal cells remain the execution surface; the mailbox is the traceable control surface.

## Acceptance criteria

1. A fresh workspace has a root node in `0.1`, a mailbox at the right edge of every row, and a leader node at `n.1` for every non-zero row.
2. Root can create a row; the new row has one leader and a mailbox.
3. A leader can create a worker only in its own row; a worker cannot create a worker or a row.
4. Parent-to-child and child-to-parent messages are persisted and visible in the relevant row mailbox.
5. Root-to-worker, worker-to-root, and sibling/cross-row messages are rejected by the server.
6. A direct parent can activate a child using a runtime command; the child retains its identity and can read its generated prompt and inbox.
7. Workspace restart preserves node identity, parent links, credentials, and mailbox messages.
