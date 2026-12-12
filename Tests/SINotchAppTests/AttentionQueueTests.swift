import Foundation
import SINotchCore
import XCTest
@testable import SINotch

final class AttentionQueueTests: XCTestCase {
    private let id = UUID().uuidString, turn = UUID().uuidString
    private let lifetime = ProcessInfo.processInfo.systemUptime + 120

    private func question(_ key: String, secret: Bool = false) -> CodexInteraction {
        CodexInteraction(id: key, sessionID: id, turnID: turn, method: "thread-follower-steer-turn",
            requestID: nil, detail: "", questions: [.init(id: "q", title: key, options: ["A", "B"],
                optionDescriptions: [], secret: secret)], actions: [], cwd: "", expiresAt: lifetime, local: true)
    }

    private func snapshot(_ requests: [CodexInteraction]) -> [String: CodexLocalSession] {
        [id: CodexLocalSession(id: id, turn: turn, model: "gpt-6.3-astra", effort: "max", title: nil,
             path: nil, requests: requests, attention: requests.isEmpty ? nil : .waiting, attentionID: requests.first?.id)]
    }

    @MainActor
    func testRexGroupTracksEachLocalQuestionWithoutLosingItsDraftOrOtherGroups() throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        model.defaults.set(false, forKey: "autoExpand")
        let host = AgentEvent(sessionID: id, provider: "codex", kind: .working,
                              terminalBundleID: AgentHostApplication.rex.bundleID, turnID: turn)
        model.receive(try JSONEncoder().encode(host), origin: .local) { _ in }
        let first = question("first"), second = question("second")
        model.receiveLocalSessions(snapshot([first, second]), bootstrap: false)
        model.inject(["session_id": "other", "provider": "hermes", "event": "agent.waiting",
                      "attention_request_id": "other-request"])
        model.selectAttention(group: .application(.rex))
        XCTAssertEqual(model.attentionCount, 3)
        XCTAssertEqual(model.agentGroupCounts[.application(.rex)]?.waiting, 1)
        XCTAssertEqual(model.attentionItems.map(\.id.requestID), [first.id, second.id])
        XCTAssertTrue(model.handlePanelKey(19, characters: "2"))
        model.rememberDraft(["q": "draft"], for: second.presentation)
        model.receiveLocalSessions(snapshot([second]), bootstrap: false)
        XCTAssertEqual(model.selectedAttention?.requestID, second.id)
        XCTAssertEqual(model.interactionDrafts[second.id], ["q": "draft"])
        model.receiveLocalSessions(snapshot([]), bootstrap: false)
        XCTAssertFalse(model.showingAttention)
        XCTAssertNil(model.attentionGroup)
        XCTAssertTrue(model.interactionDrafts.isEmpty)
        XCTAssertEqual(model.attentionItems.map(\.session.id), ["other"])
    }

    @MainActor
    func testLiveQuestionSurvivesOtherToolsAndNewRequestsAreAudible() throws {
        let defaults = UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!
        var cues = 0
        let player = EventSoundPlayer(defaults: defaults) { data, _ in
            if data == EventSoundPlayer.wavData(for: .attention) { cues += 1 }
            return true
        }
        let model = AppModel(defaults: defaults, soundPlayer: player)
        defer { model.shutdown() }
        defaults.set(true, forKey: "sound")
        let start = AgentEvent(sessionID: id, provider: "codex", kind: .working,
                               modelName: "gpt-6.3-astra", reasoningEffort: "xhigh", turnID: turn)
        model.receive(try JSONEncoder().encode(start), suppressPresentation: true) { _ in }
        model.receiveLocalSessions(snapshot([]), bootstrap: true)
        let session = try XCTUnwrap(model.store.sessions[id])
        XCTAssertEqual(session.reasoningEffort, "xhigh")
        XCTAssertEqual(model.displayEffort(session), "max")
        model.activeFilter = "В работе"
        let first = question("one"), second = question("two")
        model.receiveLocalSessions(snapshot([first]), bootstrap: false)
        XCTAssertTrue(model.showingAttention)
        XCTAssertEqual(model.attentionCount, 1)
        XCTAssertEqual(cues, 1)
        model.receiveLocalSessions(snapshot([first]), bootstrap: false)
        model.receive(try JSONEncoder().encode(AgentEvent(sessionID: id, provider: "codex", kind: .toolStarted, turnID: turn))) { _ in }
        XCTAssertEqual(model.store.sessions[id]?.status, .waiting)
        XCTAssertEqual(cues, 1)
        model.receiveLocalSessions(snapshot([first, second]), bootstrap: false)
        XCTAssertEqual(model.attentionCount, 2)
        XCTAssertEqual(cues, 2)
        model.receiveLocalSessions(snapshot([second]), bootstrap: false)
        XCTAssertEqual(cues, 2)
        model.receiveLocalSessions(snapshot([]), bootstrap: false)
        XCTAssertTrue(model.attentionItems.isEmpty)
        XCTAssertEqual(model.workingCount, 1)
        XCTAssertEqual(model.activeFilter, "В работе")
    }

    @MainActor
    func testManualQueueDisappearsAfterLastAnswerAndRestoresPreviousFilter() throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        model.activeFilter = "В работе"
        model.search = "api"
        model.setExpanded(true)
        let first = question("one"), last = question("two")
        model.receiveLocalSessions(snapshot([first, last]), bootstrap: false)
        XCTAssertTrue(model.sessionFilters.contains("Внимание"))
        model.activeFilter = "Внимание"
        model.selectAttention(try XCTUnwrap(model.attentionItems.last?.id))
        model.receiveLocalSessions(snapshot([last]), bootstrap: false)
        XCTAssertEqual(model.selectedAttention?.requestID, last.id)
        XCTAssertTrue(model.showingAttention)
        model.receiveLocalSessions(snapshot([]), bootstrap: false)
        XCTAssertEqual(model.activeFilter, "В работе")
        XCTAssertNil(model.selectedAttention)
        XCTAssertNil(model.selectedID)
        XCTAssertFalse(model.sessionFilters.contains("Внимание"))
        XCTAssertEqual(model.search, "api")
        XCTAssertTrue(model.expanded)
        XCTAssertNil(model.revealTimer)
    }

    @MainActor
    func testAutomaticQueueClosesPromptlyUnlessAnotherRequestArrives() async throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        model.receiveLocalSessions(snapshot([question("first")]), bootstrap: false)
        XCTAssertTrue(model.expanded)
        model.receiveLocalSessions(snapshot([]), bootstrap: false)
        let firstTimer = try XCTUnwrap(model.revealTimer)
        model.receiveLocalSessions(snapshot([question("next")]), bootstrap: false)
        XCTAssertFalse(firstTimer.isValid)
        XCTAssertTrue(model.showingAttention)
        XCTAssertEqual(model.attentionCount, 1)
        let closed = expectation(description: "automatic reveal ended")
        model.onLayout = { [weak model] in
            if model?.expanded == false { closed.fulfill() }
        }
        model.receiveLocalSessions(snapshot([]), bootstrap: false)
        await fulfillment(of: [closed], timeout: 1.5)
        XCTAssertFalse(model.expanded)
        XCTAssertEqual(model.activeFilter, "Все")
    }

    @MainActor
    func testFreshWorkingSnapshotClearsPassiveWaitOnSameTurnOnly() throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        let wait = AgentEvent(sessionID: id, provider: "codex", kind: .waiting,
            id: "desktop-stream:passive", turnID: turn)
        model.receiveCodexObservation(wait, bootstrap: false)
        XCTAssertEqual(model.attentionCount, 1)
        model.receiveLocalSessions([:], bootstrap: false)
        XCTAssertEqual(model.attentionCount, 1)
        model.receiveLocalSessions(snapshot([]), bootstrap: false)
        XCTAssertEqual(model.attentionCount, 0)
        XCTAssertEqual(model.workingCount, 1)
    }

    @MainActor
    func testHookDecisionLeavesSeparateQuestionInTheSameSession() throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        model.receiveLocalSessions(snapshot([question("separate")]), bootstrap: true)
        let approval: [String: Any] = ["session_id": id, "turn_id": turn, "provider": "codex",
            "event": "approval.request", "request_id": "permission", "await_response": true, "response_timeout": 60]
        model.receive(try JSONSerialization.data(withJSONObject: approval)) { _ in }
        let token = try XCTUnwrap(model.pending[id]?.token)
        model.respond(id, expectedToken: token, decision: "deny")
        XCTAssertEqual(model.attentionItems.map(\.id.requestID), ["separate"])
        XCTAssertEqual(model.liveSessionCounts.attention, 1)
        model.receiveLocalSessions(snapshot([]), bootstrap: false)
        XCTAssertEqual(model.attentionCount, 0)
    }

    @MainActor
    func testLostLocalQuestionDoesNotSurviveReconnectOrAnotherTool() throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        model.activeFilter = "В работе"
        model.receiveLocalSessions(snapshot([question("old")]), bootstrap: false)
        XCTAssertEqual(model.attentionCount, 1)
        model.receiveLocalSessions([:], bootstrap: false)
        model.receiveLocalSessions(snapshot([]), bootstrap: false)
        model.receive(try JSONEncoder().encode(AgentEvent(sessionID: id, provider: "codex", kind: .toolStarted,
            turnID: turn))) { _ in }
        XCTAssertNil(model.attentionIdentity(id))
        XCTAssertEqual(model.attentionCount, 0)
        XCTAssertEqual(model.workingCount, 1)
        XCTAssertEqual(model.activeFilter, "В работе")
        model.receiveLocalSessions(snapshot([question("new")]), bootstrap: false)
        XCTAssertEqual(model.attentionItems.map(\.id.requestID), ["new"])
    }

    @MainActor
    func testLossOfLocalQuestionLeavesLiveApprovalAlone() throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        model.receiveLocalSessions(snapshot([question("old")]), bootstrap: true)
        var replies = 0
        let approval: [String: Any] = ["session_id": id, "turn_id": turn, "provider": "codex",
            "event": "approval.request", "request_id": "permission", "await_response": true, "response_timeout": 60]
        model.receive(try JSONSerialization.data(withJSONObject: approval)) { _ in replies += 1 }
        model.receiveLocalSessions([:], bootstrap: false)
        XCTAssertEqual(model.attentionIdentity(id), "reply:permission")
        XCTAssertEqual(model.store.sessions[id]?.status, .approval)
        XCTAssertEqual(model.attentionCount, 1)
        XCTAssertEqual(replies, 0)
    }

    @MainActor
    func testVerifiedReplyRetiresOnlyThatRequestEvenWhenSnapshotLags() {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        let first = question("first"), second = question("second"), third = question("third")
        model.receiveLocalSessions(snapshot([first, second]), bootstrap: true)
        model.codexResponder = { _, _, _, complete in complete(true) }
        model.respondToInteraction(first.presentation, answers: ["q": "A"])
        XCTAssertEqual(model.attentionItems.map(\.id.requestID), ["second"])
        model.receiveLocalSessions(snapshot([first, second, third]), bootstrap: false)
        XCTAssertEqual(model.attentionItems.map(\.id.requestID), ["second", "third"])
        model.codexResponder = { _, _, _, complete in complete(false) }
        model.respondToInteraction(second.presentation, answers: ["q": "B"])
        XCTAssertEqual(model.attentionItems.map(\.id.requestID), ["second", "third"])
    }

    @MainActor
    func testToolTurnDoesNotHideThreadSettingsOrInheritAnotherTurnsQuestion() throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        let toolTurn = UUID().uuidString
        let tool = AgentEvent(sessionID: id, provider: "codex", kind: .toolStarted,
                              id: "codex-hook-test", toolName: "Bash", turnID: toolTurn)
        model.receive(try JSONEncoder().encode(tool), suppressPresentation: true) { _ in }
        model.receiveLocalSessions(snapshot([question("elsewhere")]), bootstrap: true)
        let session = try XCTUnwrap(model.store.sessions[id])
        XCTAssertEqual(session.turnID, toolTurn)
        XCTAssertEqual(model.displayEffort(session), "max")
        XCTAssertEqual(model.selectedThreadSettings(session)?.model, "gpt-6.3-astra")
        var earlier = session
        earlier.reasoningEffort = "xhigh"
        XCTAssertEqual(model.displayEffort(earlier), "max")
        XCTAssertNil(model.configuredThread(session))
        XCTAssertTrue(model.interactions(for: id).isEmpty)
        XCTAssertEqual(model.attentionCount, 0)
        var other = session
        other.connectionID = "remote"
        XCTAssertNil(model.displayEffort(other))
        other = session
        other.status = .completed
        XCTAssertNil(model.displayEffort(other))
        model.receiveLocalSessions([:], bootstrap: false)
        XCTAssertNil(model.displayEffort(session))
        XCTAssertEqual(model.displayEffort(earlier), "xhigh")
    }

    @MainActor
    func testReopeningPrioritizesActionableRequestOverExpiredSelectionWithoutStealingDraft() throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!)
        defer { model.shutdown() }
        var expired = question("old")
        expired.expiresAt = 0
        model.receiveLocalSessions(snapshot([expired]), bootstrap: true)
        model.activeFilter = "Внимание"
        model.setExpanded(true)
        model.selectAttention(try XCTUnwrap(model.attentionItems.first?.id))
        model.setExpanded(false)
        let fresh = question("new")
        model.receiveLocalSessions(snapshot([expired, fresh]), bootstrap: false)
        XCTAssertTrue(model.expanded)
        XCTAssertEqual(model.selectedAttention?.requestID, fresh.id)
        model.rememberDraft(["q": "Still editing"], for: fresh.presentation)
        var urgent = question("urgent")
        urgent.expiresAt -= 30
        model.receiveLocalSessions(snapshot([expired, fresh, urgent]), bootstrap: false)
        XCTAssertEqual(model.selectedAttention?.requestID, fresh.id)
        XCTAssertEqual(model.interactionDrafts[fresh.id]?["q"], "Still editing")
    }

    @MainActor
    func testQueueKeepsSelectionAndOnlyLiveNonsecretDrafts() throws {
        let defaults = UserDefaults(suiteName: "si-notch.tests." + UUID().uuidString)!
        let model = AppModel(defaults: defaults)
        defer { model.shutdown() }
        let ten = (0..<10).map { question("q\($0)", secret: $0 == 9) }
        model.receiveLocalSessions(snapshot(ten), bootstrap: true)
        let items = model.attentionItems
        XCTAssertEqual(items.map(\.id.requestID), ten.map(\.id))
        guard items.count == 10 else { return }
        model.selectAttention(items[7].id)
        model.rememberDraft(["q": "B edited"], for: ten[7].presentation)
        model.rememberDraft(["q": "private"], for: ten[9].presentation)
        model.receiveLocalSessions(snapshot(Array(ten.dropFirst())), bootstrap: false)
        XCTAssertEqual(model.selectedAttention, items[7].id)
        XCTAssertEqual(model.interactionDrafts, ["q7": ["q": "B edited"]])
        model.receiveLocalSessions(snapshot([ten[9]]), bootstrap: false)
        XCTAssertTrue(model.interactionDrafts.isEmpty)
        model.receive(try JSONEncoder().encode(AgentEvent(sessionID: id, provider: "codex", kind: .completed, turnID: turn))) { _ in }
        model.codexResponder = { _, _, _, _ in XCTFail("Closed turn must not receive a reply") }
        model.respondToInteraction(ten[9].presentation, answers: ["q": "A"])
        XCTAssertTrue(model.interactions(for: id).isEmpty)
    }

    func testStructuredAnswerResolvesJustOneOfTenQuestions() throws {
        let items = (0..<10).map { ["type": "agentMessage", "id": "call\($0)", "questions": [["title": "Question \($0)"]]] as [String: Any] }
        var state = CodexInteractionState()
        func applyItems(_ messages: [[String: Any]], revision: Int) -> [CodexInteraction] {
            state.apply(["type": "snapshot", "revision": revision, "conversationState": [
                "id": id, "turns": [["turnId": turn, "status": "inProgress", "items": messages]]]])
            return state.requests(sessionID: id)
        }
        let ten = applyItems(items, revision: 1)
        XCTAssertEqual(ten.count, 10)
        let first = try XCTUnwrap(ten.first)
        let response = try XCTUnwrap(first.response(action: nil, answers: [first.questions[0].id: "accepted"]))
        let input = try XCTUnwrap(response.params["input"])
        let rest = applyItems(items + [["type": "userMessage", "content": input], ["type": "agentMessage", "text": "OK"]], revision: 2)
        XCTAssertEqual(rest.map(\.id), ten.dropFirst().map(\.id))
    }

    func testReasoningLevelsAndModelsHaveDistinctStableTints() {
        let levels = ["off", "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent"]
        XCTAssertEqual(Set(levels.map(SessionTint.effort)).count, levels.count)
        let names = ["gpt-6.3-astra", "gpt-6.2-astra", "claude-sonnet", "gemini-pro"]
        XCTAssertEqual(Set(names.map(SessionTint.model)).count, names.count)
        XCTAssertEqual(SessionTint.model("GPT-6.3-ASTRA"), SessionTint.model(names[0]))
        XCTAssertEqual(SessionTint.effort("X-High"), SessionTint.effort("xhigh"))
    }

    func testSmallEffortLabelsKeepContrastOnRaisedCards() {
        func luminance(_ channels: [Double]) -> Double {
            let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        for level in ["off", "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent"] {
            let rgb = SessionTint.effort(level)
            let text = [16, 8, 0].map { Double((rgb >> $0) & 255) / 255 }
            // Conservatively bound the background above the brightest card and 10% tint.
            let background = text.map { 0.90 * 0.16 + 0.10 * $0 }
            XCTAssertGreaterThanOrEqual((luminance(text) + 0.05) / (luminance(background) + 0.05), 4.5, level)
        }
    }
}

final class GroupedAttentionQueueTests: XCTestCase {
    @MainActor
    func testQueueKeepsActionableRequestsSeparateFromErrorsAndPassiveWaiting() {
        let model = makeModel()
        defer { model.shutdown() }

        send(model, "agent.working", session: "error-id")
        send(model, "agent.failed", session: "error-id")
        send(model, "agent.waiting", session: "question-id", request: "question-one")
        send(model, "approval.request", session: "approval-id", request: "approval-one")
        send(model, "agent.waiting", session: "passive-wait")
        send(model, "approval.request", session: "passive-permission")
        send(model, "agent.working", session: "active-work")

        let queue = model.attentionQueue
        XCTAssertEqual(Set(queue.requests.map(\.id)), ["question-id", "approval-id"])
        XCTAssertEqual(queue.errors.map(\.id), ["error-id"])
        XCTAssertTrue(queue.ssh.isEmpty)
        XCTAssertTrue(queue.requests.allSatisfy { $0.waitingSince != nil })
        XCTAssertTrue(queue.requests.allSatisfy { $0.deadline == nil })
    }

    @MainActor
    func testObservedRequestKeepsOriginalWaitAcrossRepeatsAndClearsWhenResolved() async throws {
        let model = makeModel()
        defer { model.shutdown() }

        send(model, "agent.waiting", session: "question", request: "question-one")
        let start = try XCTUnwrap(model.attentionQueue.requests.first?.waitingSince)
        try await Task.sleep(for: .milliseconds(20))
        send(model, "agent.waiting", session: "question", request: "question-one")
        XCTAssertEqual(model.attentionQueue.requests.first?.waitingSince, start)
        model.tick(at: ProcessInfo.processInfo.systemUptime + 46)
        XCTAssertEqual(model.attentionQueue.requests.first?.waitingSince, start,
                       "An observed prompt remains unresolved after its automatic reveal lease expires")

        send(model, "agent.waiting", session: "question", request: "question-two")
        XCTAssertGreaterThan(try XCTUnwrap(model.attentionQueue.requests.first?.waitingSince), start)

        send(model, "agent.working", session: "question")
        XCTAssertTrue(model.attentionQueue.requests.isEmpty)
    }

    @MainActor
    func testExpiringConfirmationTakesPriorityAndDisappearsAfterReply() throws {
        let model = makeModel()
        defer { model.shutdown() }

        send(model, "agent.waiting", session: "first-question", request: "first")
        model.inject(["event": "approval.request", "session_id": "later-approval", "provider": "custom",
                      "await_response": true, "request_id": "later", "response_timeout": 90])
        model.inject(["event": "approval.request", "session_id": "expiring-approval", "provider": "custom",
                      "await_response": true, "request_id": "soon", "response_timeout": 15])

        let items = model.attentionQueue.requests
        XCTAssertEqual(items.map(\.id), ["expiring-approval", "first-question", "later-approval"])
        let expiring = try XCTUnwrap(items.first)
        XCTAssertNotNil(expiring.deadline)
        XCTAssertEqual(expiring.waitingSince, model.pending[expiring.id]?.receivedAt)

        let approval = try XCTUnwrap(model.pending[expiring.id])
        model.respond(expiring.id, expectedToken: approval.token, decision: "deny")
        XCTAssertEqual(model.attentionQueue.requests.map(\.id), ["first-question", "later-approval"])
    }

    @MainActor
    func testCollapsedPanelOpensAttentionForRequestAndAllowsManualTabChanges() {
        let model = makeModel()
        defer { model.shutdown() }
        model.defaults.set(true, forKey: "autoExpand")

        send(model, "agent.failed", session: "failure")
        XCTAssertFalse(model.expanded)
        send(model, "agent.waiting", session: "question", request: "pending-question")
        XCTAssertTrue(model.expanded)
        XCTAssertTrue(model.showingAttention)

        model.selectAgents(true)
        XCTAssertTrue(model.showAgents)
        XCTAssertFalse(model.showingAttention)
        send(model, "approval.request", session: "approval", request: "pending-approval")
        XCTAssertTrue(model.showAgents)
        XCTAssertFalse(model.showingAttention)

        model.setExpanded(false)
        model.setExpanded(true)
        XCTAssertTrue(model.showingAttention)
        model.selectAgents(false)
        XCTAssertFalse(model.showingAttention)
    }

    @MainActor
    func testCronsKeepsItsTabWhileAttentionHasAnOpenRequest() throws {
        let model = makeModel()
        defer { model.shutdown() }

        send(model, "agent.waiting", session: "question", request: "pending-question")
        model.selectAttention()
        model.selectTab(.crons)
        XCTAssertEqual(model.tab, .crons)
        XCTAssertFalse(model.showingAttention)
        XCTAssertEqual(model.attentionQueue.waitingCount, 1)
        XCTAssertFalse(model.handlePanelKey(36, characters: nil))

        var reply = Data()
        model.receive(model.json(["command": "status", "protocol_version": 1])) { reply = $0 }
        let status = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: Any])
        XCTAssertEqual(status["tab"] as? String, "crons")
        XCTAssertEqual(status["visible_session_count"] as? Int, 0)

        model.selectAttention()
        XCTAssertTrue(model.showingAttention)
        model.selectTab(.sessions)
        XCTAssertFalse(model.showingAttention)
        XCTAssertEqual(model.activeFilter, "Все")
    }

    @MainActor
    func testFailedConnectorContributesOneRowAndDeliberateDisconnectClearsIt() throws {
        let model = makeModel()
        let directory = URL(fileURLWithPath: "/private/tmp/sn-attn-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer {
            model.shutdown()
            try? FileManager.default.removeItem(at: directory)
        }

        let disconnectedID = try XCTUnwrap(model.remoteConnections.add())
        let connectorID = try XCTUnwrap(model.remoteConnections.add())
        var connection = try XCTUnwrap(model.remoteConnections.connections.first { $0.id == connectorID })
        connection.name = "Pupsik fixture"
        connection.host = "-invalid-fixture"
        connection.remoteSocketPath = "/home/fixture/events.sock"
        connection.profiles = (0..<2).map { index in
            RemoteHermesProfile(id: "profile-\(index)", home: "/home/fixture", displayName: "Profile \(index)",
                enabled: true, showSessionText: false, pluginInstalled: true, connectionId: "remote-\(index)")
        }
        model.remoteConnections.update(connection)
        model.remoteConnections.setReconnectAtLaunch(connectorID, enabled: true)
        XCTAssertTrue(model.attentionQueue.ssh.isEmpty)

        model.remoteConnections.connect(connectorID, localSocketPath: directory.appendingPathComponent("events.sock").path)
        XCTAssertEqual(model.remoteConnections.state(disconnectedID), .disconnected)
        XCTAssertEqual(model.remoteConnections.state(connectorID), .failed(.invalidHost))
        XCTAssertEqual(model.attentionQueue.ssh.map(\.id), [connectorID])
        XCTAssertEqual(model.attentionQueue.ssh.first?.name, "Pupsik fixture")
        XCTAssertEqual(model.attentionQueue.ssh.first?.state, .failed(.invalidHost))
        XCTAssertFalse(model.expanded)

        model.remoteConnections.disconnect(connectorID)
        XCTAssertTrue(model.attentionQueue.ssh.isEmpty)
    }

    @MainActor
    func testRequestDisplaysSavedRemoteProfileAndConnectorNames() throws {
        let model = makeModel()
        defer { model.shutdown() }

        let id = try XCTUnwrap(model.remoteConnections.add())
        var connection = try XCTUnwrap(model.remoteConnections.connections.first)
        connection.name = "Pupsik fixture"
        connection.profiles = [RemoteHermesProfile(id: "research", home: "/home/fixture", displayName: "Research profile",
            enabled: true, showSessionText: false, pluginInstalled: true, connectionId: "remote-fixture")]
        model.remoteConnections.update(connection)
        let event = model.json(["event": "agent.waiting", "session_id": "remote-question", "provider": "hermes",
                               "connection_id": "remote-fixture", "connection_name": "Transient name",
                               "attention_request_id": "question", "cwd": "/home/fixture/projects/review"])

        model.receive(event, origin: .remote(id)) { _ in }

        let item = try XCTUnwrap(model.attentionQueue.requests.first)
        XCTAssertEqual(item.profileName, "Research profile")
        XCTAssertEqual(item.machineName, "Pupsik fixture")
        XCTAssertEqual(item.session.projectPath, "/home/fixture/projects/review")
    }

    @MainActor
    func testCollapsedGroupCountersAndAttentionUseTheSameMembership() throws {
        let model = makeModel()
        defer { model.shutdown() }
        model.localHermesProfiles = [LocalHermesProfile(connectionID: "local-profile", name: "Don Digidon", isDefault: true)]
        let connector = try XCTUnwrap(model.remoteConnections.add())
        var connection = try XCTUnwrap(model.remoteConnections.connections.first)
        connection.name = "Pupsik"
        connection.profiles = [RemoteHermesProfile(id: "default", home: "/home/fixture", displayName: "Don David",
            enabled: true, showSessionText: false, pluginInstalled: true, connectionId: "remote-profile")]
        model.remoteConnections.update(connection)
        model.setLocalHermesGroupExpanded(false)
        model.setConnectorExpanded(connector, false)
        model.setApplicationGroupExpanded(.rex, false)
        model.setApplicationGroupExpanded(.zed, false)

        func event(_ kind: String, _ id: String, profile: String? = nil, host: AgentHostApplication? = nil,
                   origin: AgentConnection.Origin = .local, request: Bool = false) {
            var value = ["event": kind, "provider": profile == nil ? "codex" : "hermes", "session_id": id]
            if let profile { value["connection_id"] = profile }
            if let host { value["terminal_bundle_id"] = host.bundleID }
            if request { value["attention_request_id"] = id + "-request" }
            model.receive(model.json(value), origin: origin) { _ in }
        }
        event("agent.waiting", "karabas-question", profile: "local-profile", request: true)
        event("agent.working", "karabas-working", profile: "local-profile")
        event("agent.working", "karabas-done", profile: "local-profile")
        event("agent.completed", "karabas-done", profile: "local-profile")
        event("agent.waiting", "karabas-passive", profile: "local-profile")
        event("agent.working", "karabas-error", profile: "local-profile")
        event("agent.failed", "karabas-error", profile: "local-profile")
        event("approval.request", "pupsik-question", profile: "remote-profile", host: .rex, origin: .remote(connector), request: true)
        event("agent.waiting", "rex-question", profile: "local-profile", host: .rex, request: true)
        event("agent.waiting", "zed-question", host: .zed, request: true)
        event("agent.waiting", "ungrouped", request: true)

        let groups: [AgentGroupID: String] = [.localHermes: "karabas-question", .remote(connector): "pupsik-question",
            .application(.rex): "rex-question", .application(.zed): "zed-question"]
        XCTAssertEqual(model.agentGroupCounts[.localHermes], AgentGroupCounts(waiting: 1, working: 1, completed: 1))
        model.selectAgents(true)
        for (group, request) in groups {
            XCTAssertEqual(model.agentGroupCounts[group]?.waiting, 1)
            model.selectAttention(group: group)
            XCTAssertTrue(model.showingAttention)
            XCTAssertEqual(model.attentionGroup, group)
            XCTAssertEqual(model.visibleAttentionQueue.requests.map(\.id), [request])
            XCTAssertEqual(model.visibleAttentionQueue.errors.map(\.id), group == .localHermes ? ["karabas-error"] : [])
            XCTAssertTrue(model.handlePanelKey(18, characters: "1"))
            XCTAssertEqual(model.selectedID, request)
        }
        model.selectAttention()
        XCTAssertNil(model.attentionGroup)
        XCTAssertNil(model.selectedID)
        XCTAssertEqual(Set(model.visibleAttentionQueue.requests.map(\.id)), Set(Array(groups.values) + ["ungrouped"]))
        XCTAssertFalse(model.localHermesGroupExpanded)
        XCTAssertFalse(model.connectorExpanded(connector))
        XCTAssertFalse(model.applicationGroupExpanded(.rex))
        XCTAssertFalse(model.applicationGroupExpanded(.zed))

        event("agent.working", "pupsik-question", profile: "remote-profile", origin: .remote(connector))
        model.selectAttention(group: .remote(connector))
        XCTAssertTrue(model.visibleAttentionQueue.requests.isEmpty)
        XCTAssertEqual(model.agentGroupCounts[.remote(connector)], AgentGroupCounts(working: 1))
    }

    func testScopedQueueIncludesOnlySSHFailuresThatNeedAttention() throws {
        let id = UUID()
        for state in [RemoteConnectionState.disconnected, .connecting, .retrying, .connected] {
            XCTAssertNil(AttentionSSHItem(id: id, name: "Pupsik", state: state))
        }
        let failed = try XCTUnwrap(AttentionSSHItem(id: id, name: "Pupsik", state: .failed(.authenticationFailed)))
        let other = try XCTUnwrap(AttentionSSHItem(id: UUID(), name: "Other", state: .failed(.socketRecoveryFailed)))
        let queue = AttentionQueue(requests: [], errors: [], ssh: [failed, other])
        XCTAssertEqual(queue.filtered(to: .remote(failed.id)).ssh.map(\.id), [failed.id])
        XCTAssertTrue(queue.filtered(to: .localHermes).ssh.isEmpty)
        XCTAssertTrue(queue.filtered(to: .application(.rex)).ssh.isEmpty)
    }

    @MainActor
    func testRexReportsAppearInAttentionAndClearWithTheTerminalSnapshot() throws {
        let model = makeModel()
        defer { model.shutdown() }
        let block = try XCTUnwrap(RexTerminal.Block(session: "session:11111111-1111-1111-1111-111111111111",
                                                    block: "block:22222222-2222-2222-2222-222222222222"))
        let items = RexAttentionItem.items(from: ["records": [
            ["state": "working", "app": "codex"],
            ["state": "blocked", "effective_app": "codex", "msg": "private"],
            ["state": "blocked", "app": "codex"],
            ["state": "error", "app": "codex"],
            ["state": "done"],
        ]], block: block)
        model.updateRexAttention(items)
        XCTAssertEqual(model.attentionQueue.rexWaiting.count, 1)
        XCTAssertEqual(model.attentionQueue.rexErrors.count, 1)
        XCTAssertEqual(model.attentionQueue.rexErrors.first?.provider, "codex")
        XCTAssertEqual(model.agentGroupCounts[.application(.rex)], AgentGroupCounts(waiting: 1, errors: 1))
        XCTAssertTrue(model.sessions.isEmpty)
        model.selectAttention(group: .application(.zed))
        XCTAssertTrue(model.visibleAttentionQueue.rex.isEmpty)
        model.selectAttention(group: .application(.rex))
        XCTAssertEqual(model.visibleAttentionQueue.count, 2)

        let event = AgentEvent(sessionID: "cli-session", provider: "codex", kind: .approvalRequested,
            terminalBundleID: "com.superlogical.rex", attentionRequestID: "actual-request",
            rexSessionID: block.session, rexBlockID: block.block)
        model.receive(try JSONEncoder().encode(event), origin: .local) { _ in }
        XCTAssertEqual(model.visibleAttentionQueue.requests.map(\.id), ["cli-session"])
        XCTAssertTrue(model.visibleAttentionQueue.rexWaiting.isEmpty)
        XCTAssertEqual(model.visibleAttentionQueue.rexErrors.count, 1)
        model.updateRexAttention([])
        XCTAssertEqual(model.visibleAttentionQueue.count, 1)
    }

    @MainActor
    private func makeModel() -> AppModel {
        let suite = "si-notch.attention-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(defaults: defaults)
        model.defaults.set(false, forKey: "autoExpand")
        return model
    }

    @MainActor
    private func send(_ model: AppModel, _ event: String, session: String, request: String? = nil) {
        var payload = ["event": event, "provider": "hermes", "session_id": session,
                       "event_id": UUID().uuidString]
        if let request { payload["attention_request_id"] = request }
        model.inject(payload)
    }
}
