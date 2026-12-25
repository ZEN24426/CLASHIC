package clashic_control

import std.collection.HashMap

/**
 * Lightweight FlClash-style optimistic proxy selection & delay-test generation guard.
 *
 * Responsibilities:
 * - optimisticSelect(group, proxy): immediately records UI selection while remembering
 *   the previous node in _pendingRollback for clean revert on core rejection.
 * - confirmSelection(group): drops pending rollback once core confirms change.
 * - rollbackSelection(group): reverts selected map to previous node and returns it.
 * - Delay test generation token: incremented on cancel/switch/disconnect so late probes
 *   from stale generations are safely discarded.
 */
public class ProxySelectionState {
    private var _selectedMap: HashMap<String, String> = HashMap<String, String>()
    private var _pendingRollback: HashMap<String, String> = HashMap<String, String>()
    private var _delayGeneration: Int64 = 0

    public init() {}

    public func getSelected(groupName: String): Option<String> {
        return this._selectedMap.get(groupName)
    }

    public func hasPendingRollback(groupName: String): Bool {
        return this._pendingRollback.contains(groupName)
    }

    public func optimisticSelect(groupName: String, proxyName: String): String {
        let prev = this._selectedMap.get(groupName) ?? ""
        if (!this._pendingRollback.contains(groupName)) {
            this._pendingRollback.add(groupName, prev)
        }
        this._selectedMap.add(groupName, proxyName)
        return prev
    }

    public func confirmSelection(groupName: String, proxyName!: Option<String> = None): Unit {
        let _ = this._pendingRollback.remove(groupName)
        if (let Some(p) <- proxyName) {
            this._selectedMap.add(groupName, p)
        }
    }

    public func rollbackSelection(groupName: String): Option<String> {
        if (let Some(prev) <- this._pendingRollback.remove(groupName)) {
            if (prev.isEmpty()) {
                let _ = this._selectedMap.remove(groupName)
            } else {
                this._selectedMap.add(groupName, prev)
            }
            return Some(prev)
        }
        return this._selectedMap.get(groupName)
    }

    public func selectedEntries(): HashMap<String, String> {
        let copy = HashMap<String, String>()
        for ((k, v) in this._selectedMap) {
            copy.add(k, v)
        }
        return copy
    }

    public func clearSelections(): Unit {
        this._selectedMap.clear()
        this._pendingRollback.clear()
    }

    public prop delayGeneration: Int64 {
        get() { this._delayGeneration }
    }

    public func nextDelayTestGeneration(): Int64 {
        this._delayGeneration++
        return this._delayGeneration
    }

    public func cancelDelayTests(): Int64 {
        this._delayGeneration++
        return this._delayGeneration
    }

    public func isDelayTestGenerationCurrent(gen: Int64): Bool {
        return gen == this._delayGeneration
    }
}
