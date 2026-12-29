// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Concurrent HEADs for an entry: one shown, others forming a conflict.
public struct EntryHeads: Equatable {
    /// Head shown by default: max (hlc, session_id) among PUT heads.
    public var head: Id
    /// Other concurrent PUT heads; non-empty means a conflict.
    public var others: [Id]

    public init(head: Id, others: [Id]) {
        self.head = head
        self.others = others
    }
}

/// Vault state as a pure function of its operation set (CRDT, format-spec.md §7).
public struct VaultState: Equatable {
    public var entries: [Id: EntryHeads] = [:]
    public var dead: Set<Id> = []
    public var maxHlc: UInt64 = 0
    private var heads: [Id: [Id]] = [:]

    public init() {}

    public static func compute(ops: [Id: Op]) -> VaultState {
        var byEntry: [Id: [Op]] = [:]
        var maxH: UInt64 = 0
        for op in ops.values {
            byEntry[op.entryId, default: []].append(op)
            if op.hlc > maxH { maxH = op.hlc }
        }

        var state = VaultState()
        state.maxHlc = maxH

        for (entryId, list) in byEntry {
            var superseded: Set<Id> = []
            for o in list {
                for s in o.supersedes {
                    superseded.insert(s)
                }
            }
            let liveHeads = list.filter { !superseded.contains($0.opId) }

            for o in list {
                if case .put = o, superseded.contains(o.opId) {
                    state.dead.insert(o.opId)
                }
            }

            var putHeads: [(hlc: UInt64, sessionId: Id, opId: Id)] = []
            for o in liveHeads {
                if case .put(let p) = o {
                    putHeads.append((p.hlc, p.sessionId, p.opId))
                }
            }
            putHeads.sort { a, b in
                if a.hlc != b.hlc {
                    return a.hlc > b.hlc
                }
                return idLess(b.sessionId, a.sessionId)
            }

            if let first = putHeads.first {
                state.entries[entryId] = EntryHeads(
                    head: first.opId,
                    others: putHeads.dropFirst().map { $0.opId }
                )
            }
            state.heads[entryId] = liveHeads.map { $0.opId }
        }
        return state
    }

    /// `supersedes` set for a new operation replacing every current head of `entryId`.
    public func supersedesFor(entryId: Id, ops: [Id: Op]) -> [Id] {
        var out: Set<Id> = []
        if let list = heads[entryId] {
            for h in list {
                if let op = ops[h] {
                    for s in op.supersedes {
                        out.insert(s)
                    }
                    out.insert(h)
                }
            }
        }
        return out.sorted(by: idLess)
    }
}
