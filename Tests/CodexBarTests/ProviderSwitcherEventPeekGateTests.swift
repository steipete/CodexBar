import AppKit
import CoreGraphics
import Testing
@testable import CodexBar

@MainActor
struct ProviderSwitcherEventPeekGateTests {
    @Test
    func `queued shortcut reaches the callback before session counters advance without polling on hover`() throws {
        var keyCount: UInt32 = 0
        let gate = ProviderSwitcherEventPeekGate(
            counterProvider: { $0 == .scrollWheel ? 0 : keyCount })
        var queued: NSEvent?
        var peeks = 0
        var dequeues = 0
        var selections: [Int] = []
        func pass() {
            gate.processEvents(
                hasQueuedKey: { queued != nil },
                nextEvent: { dequeue in
                    let event = queued
                    if dequeue {
                        dequeues += 1
                        queued = nil
                    } else {
                        peeks += 1
                    }
                    return event
                },
                callback: { event in
                    guard let index = StatusItemMenu.providerSelectionIndex(for: event) else { return false }
                    selections.append(index)
                    return true
                })
        }

        for _ in 1...120 {
            pass()
        }
        #expect(peeks == 2)
        #expect(dequeues == 0)

        queued = try Self.keyEvent(type: .keyDown, keyCode: 20, modifiers: .command, characters: "3")
        pass()
        #expect(selections == [2])
        #expect(dequeues == 1)
        queued = try Self.keyEvent(type: .keyUp, keyCode: 20, modifiers: .command, characters: "3")
        pass()
        #expect(queued?.type == .keyUp)
        queued = nil // AppKit handles the unclaimed key up.
        for _ in 123...132 {
            pass()
        }
        #expect(peeks == 6)
        keyCount = 1
        pass()
        #expect(selections == [2])
        #expect(dequeues == 1)
    }

    @Test
    func `first check always peeks`() {
        let gate = ProviderSwitcherEventPeekGate(counterProvider: { _ in 7 })
        #expect(gate.shouldPeek())
    }

    @Test
    func `unchanged counters skip the peek`() {
        let gate = ProviderSwitcherEventPeekGate(counterProvider: { _ in 7 })
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())
        #expect(!gate.shouldPeek())
    }

    @Test
    func `any advanced counter re-enables the peek`() {
        var keyDownCount: UInt32 = 1
        let gate = ProviderSwitcherEventPeekGate(
            counterProvider: { type in type == .keyDown ? keyDownCount : 3 })
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())
        keyDownCount += 1
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())
    }

    @Test
    func `counter change keeps one follow up peek for AppKit queue delivery`() {
        var keyDownCount: UInt32 = 1
        let gate = ProviderSwitcherEventPeekGate(
            counterProvider: { _ in keyDownCount })
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())

        keyDownCount += 1
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())
    }

    @Test
    func `queued unhandled event burst keeps peeking until the queue is empty`() throws {
        var eventCount: UInt32 = 1
        let gate = ProviderSwitcherEventPeekGate(
            counterProvider: { _ in eventCount })
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())

        eventCount += 3
        #expect(gate.shouldPeek())
        try gate.observe(Self.keyEvent(type: .keyUp, keyCode: 124))
        #expect(gate.shouldPeek())
        try gate.observe(Self.keyEvent(type: .keyUp, keyCode: 124))
        #expect(gate.shouldPeek())
        try gate.observe(Self.keyEvent(type: .keyUp, keyCode: 124))
        #expect(gate.shouldPeek())

        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())
    }

    @Test
    func `handled event keeps peeking for delayed sibling from same counter snapshot`() throws {
        var eventCount: UInt32 = 1
        let gate = ProviderSwitcherEventPeekGate(
            counterProvider: { _ in eventCount })
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())

        eventCount += 2
        #expect(gate.shouldPeek())
        try gate.observe(Self.keyEvent(type: .keyUp, keyCode: 124))
        gate.observeQueueEmpty(afterFindingEvent: true)

        #expect(gate.shouldPeek())
        try gate.observe(Self.keyEvent(type: .keyUp, keyCode: 124))
        gate.observeQueueEmpty(afterFindingEvent: true)

        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())
    }

    @Test
    func `held key keeps peeking for uncounted autorepeat events`() throws {
        let gate = ProviderSwitcherEventPeekGate(counterProvider: { _ in 7 })
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())

        try gate.observe(Self.keyEvent(type: .keyDown, keyCode: 124))
        #expect(gate.shouldPeek())
        #expect(gate.shouldPeek())

        try gate.observe(Self.keyEvent(type: .keyUp, keyCode: 124))
        #expect(gate.shouldPeek())
        gate.observeQueueEmpty(afterFindingEvent: false)
        #expect(!gate.shouldPeek())
    }

    private static func keyEvent(
        type: NSEvent.EventType,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        characters: String = "") throws -> NSEvent
    {
        try #require(NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode))
    }
}
