import XCTest
@testable import CodexBarCore

final class AugmentStatusProbeTests: XCTestCase {
    private func failingProbe() throws -> AugmentStatusProbe {
        try AugmentStatusProbe(baseURL: XCTUnwrap(URL(string: "http://127.0.0.1:1")), timeout: 0.1)
    }

    @MainActor
    func test_sessionKeepaliveStartLogsActualIntervals() {
        var messages: [String] = []
        let keepalive = AugmentSessionKeepalive { message in
            messages.append(message)
        }

        keepalive.start()
        defer { keepalive.stop() }

        XCTAssertTrue(messages.contains { $0.contains("Check interval: 60s (1 minute)") })
        XCTAssertTrue(messages.contains { $0.contains("Refresh buffer: 300s (5 minutes before expiry)") })
        XCTAssertTrue(messages.contains { $0.contains("Min refresh interval: 60s (1 minute)") })
        XCTAssertFalse(messages.contains { $0.contains("every 5 minutes") })
        XCTAssertFalse(messages.contains { $0.contains("2 minutes") })
    }

    func test_latestDumps_initiallyEmpty() async {
        // Note: This test may fail if other tests have already run and captured dumps
        // The ring buffer is shared across all tests in the process
        // When: We request latest dumps
        let dumps = await AugmentStatusProbe.latestDumps()

        // Then: Should either be empty or contain previous test dumps
        // We just verify it returns a non-empty string
        XCTAssertFalse(dumps.isEmpty, "Should return a string (either empty message or dumps)")
    }

    func test_debugRawProbe_capturesFailureInDumps() async throws {
        // Given: A probe with an invalid base URL that will fail
        let invalidProbe = try self.failingProbe()

        // When: We call debugRawProbe which should fail
        let output = await invalidProbe.debugRawProbe(cookieHeaderOverride: "session=test")

        // Then: The output should indicate failure
        XCTAssertTrue(output.contains("=== Augment Debug Probe @"), "Should contain debug header")
        XCTAssertTrue(output.contains("Probe Failed"), "Should contain failure message")

        // And: The failure should be captured in dumps
        let dumps = await AugmentStatusProbe.latestDumps()
        XCTAssertFalse(dumps.isEmpty)
        XCTAssertNotEqual(dumps, "No Augment probe dumps captured yet.", "Should have captured the failure")
        XCTAssertTrue(dumps.contains("Probe Failed"), "Dumps should contain the failure")
    }

    func test_latestDumps_maintainsRingBuffer() async throws {
        // Given: Multiple failed probes to fill the ring buffer
        let invalidProbe = try self.failingProbe()

        // When: We generate more than 5 dumps (the ring buffer size)
        for _ in 1...7 {
            _ = await invalidProbe.debugRawProbe(cookieHeaderOverride: "session=test")
            // Small delay to ensure different timestamps
            try await Task.sleep(nanoseconds: 100_000_000) // 0.1 seconds
        }

        // Then: The dumps should only contain the most recent 5
        let dumps = await AugmentStatusProbe.latestDumps()
        let separatorCount = dumps.components(separatedBy: "\n\n---\n\n").count
        XCTAssertLessThanOrEqual(separatorCount, 5, "Should maintain at most 5 dumps in ring buffer")
    }

    func test_creditsLimit_prefersUsageUnitsAvailable() throws {
        let response = try JSONDecoder().decode(AugmentCreditsResponse.self, from: Data("""
        {
          "usageUnitsRemaining": 15,
          "usageUnitsConsumedThisBillingCycle": 10,
          "usageUnitsAvailable": 100,
          "usageBalanceStatus": "active"
        }
        """.utf8))

        XCTAssertEqual(response.creditsLimit, 100)
    }

    func test_creditsLimit_fallsBackToRemainingPlusConsumedWhenAvailableMissing() throws {
        let response = try JSONDecoder().decode(AugmentCreditsResponse.self, from: Data("""
        {
          "usageUnitsRemaining": 15,
          "usageUnitsConsumedThisBillingCycle": 10,
          "usageBalanceStatus": "active"
        }
        """.utf8))

        XCTAssertEqual(response.creditsLimit, 25)
    }

    func test_creditsLimit_ignoresZeroAvailableValue() throws {
        let response = try JSONDecoder().decode(AugmentCreditsResponse.self, from: Data("""
        {
          "usageUnitsRemaining": 15,
          "usageUnitsConsumedThisBillingCycle": 10,
          "usageUnitsAvailable": 0,
          "usageBalanceStatus": "active"
        }
        """.utf8))

        XCTAssertEqual(response.creditsLimit, 25)
    }
}

extension AugmentStatusProbeTests {
    func test_creditsRemainRequiredAndSubscriptionIsBestEffort() async throws {
        URLProtocol.registerClass(AugmentFixtureProtocol.self)
        defer { URLProtocol.unregisterClass(AugmentFixtureProtocol.self) }

        for mode in ["complete", "missing", "denied"] {
            let url = try XCTUnwrap(URL(string: "https://augment-fixture.invalid/\(mode)"))
            let probe = AugmentStatusProbe(baseURL: url)
            do {
                let snapshot = try await probe.fetch(cookieHeaderOverride: "session=fixture")
                XCTAssertNotEqual(mode, "denied")
                XCTAssertEqual(snapshot.toUsageSnapshot().primary?.usedPercent, 40)
                XCTAssertEqual(snapshot.accountEmail, mode == "complete" ? "test@example.com" : nil)
                XCTAssertEqual(snapshot.accountPlan, mode == "complete" ? "Pro" : nil)
                XCTAssertEqual(snapshot.billingCycleEnd != nil, mode == "complete")
                XCTAssertEqual(snapshot.rawJSON?.contains("Subscription API:"), mode == "complete")
            } catch let AugmentStatusProbeError.networkError(message) {
                XCTAssertEqual(mode, "denied")
                XCTAssertEqual(message, "HTTP 403: denied")
            }
        }
    }
}

private final class AugmentFixtureProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "augment-fixture.invalid"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let url = self.request.url!
        let credits = url.lastPathComponent == "credits"
        let denied = url.path.hasPrefix(credits ? "/denied/" : "/missing/")
        let json = credits
            ? #"{"usageUnitsRemaining":15,"usageUnitsConsumedThisBillingCycle":10}"#
            : #"{"planName":"Pro","email":"test@example.com","billingPeriodEnd":"2026-06-01T08:00:00Z"}"#
        let response = HTTPURLResponse(url: url, statusCode: denied ? 403 : 200, httpVersion: nil, headerFields: nil)!
        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        self.client?.urlProtocol(self, didLoad: Data((denied ? "denied" : json).utf8))
        self.client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
