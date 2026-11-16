//
//  LupedRemoteChecksTests.swift
//  LupedSmartwatchKitTests
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import XCTest
import LoopKit
@testable import LupedSmartwatchKit

final class LupedRemoteChecksTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// The test fixture's limits: the checks have no defaults, so every number is
    /// stated here. These are the values the Luped plugin uses.
    private static let window: ClosedRange<TimeInterval> = -5...30
    private static let bolusLimits = LupedBolusChecks.Limits(
        requestWindow: window,
        maximumGlucoseAge: 15 * 60,
        minimumInterval: 5 * 60,
        dailyLimitInMaximumBoluses: 3,
        capsAtRecommendation: true
    )
    private static let carbLimits = LupedCarbEntryChecks.Limits(requestWindow: window, minimumInterval: 5 * 60)

    /// 0.05 U steps, built like the pumps build theirs. Dividing by 0.05 instead
    /// would turn 1.15 into 1.10 (1.15 / 0.05 is 22.999… in floating point).
    private static let supportedVolumes = (1...600).map { Double($0) / 20 }

    /// Rounds down to a supported volume, like OmniPumpManager.
    private func checks(
        limits: LupedBolusChecks.Limits = bolusLimits,
        allowed: Bool = true,
        recommended: Double? = 2.0,
        maximum: Double? = 5.0,
        glucoseAgo: TimeInterval? = 5 * 60,
        deliveries: [LupedBolusChecks.Delivery] = []
    ) -> LupedBolusChecks {
        LupedBolusChecks(
            limits: limits,
            isAllowed: allowed,
            recommendedBolus: recommended,
            maximumBolus: maximum,
            latestGlucoseDate: glucoseAgo.map { now.addingTimeInterval(-$0) },
            recentDeliveries: deliveries,
            roundToSupportedVolume: { units in Self.supportedVolumes.last { $0 <= units } ?? 0 }
        )
    }

    private func request(_ units: Double, confirmedAgo: TimeInterval = 5, forced: Bool = false) -> BolusRequest {
        (units, now.addingTimeInterval(-confirmedAgo), forced)
    }

    func testDeliversARoundedBolusWithinTheRecommendation() throws {
        let units = try checks().evaluate(request(1.53), now: now).get()
        XCTAssertEqual(units, 1.5, accuracy: 0.0001)
    }

    func testKeepsASupportedVolume() {
        XCTAssertEqual(try? checks().evaluate(request(1.15), now: now).get(), 1.15)
    }

    func testAllowsExactlyTheRecommendation() {
        XCTAssertEqual(try? checks().evaluate(request(2.0), now: now).get(), 2.0)
    }

    func testTheRequestWindowAcceptsRequestsUpToItsEdges() {
        XCTAssertNotNil(try? checks().evaluate(request(1, confirmedAgo: 30), now: now).get())
        XCTAssertEqual(checks().evaluate(request(1, confirmedAgo: 30.5), now: now), .failure(.expiredRequest))
        XCTAssertNotNil(try? checks().evaluate(request(1, confirmedAgo: -5), now: now).get())
        XCTAssertEqual(checks().evaluate(request(1, confirmedAgo: -5.5), now: now), .failure(.expiredRequest))
    }

    func testOffUnlessAllowed() {
        XCTAssertEqual(checks(allowed: false).evaluate(request(1), now: now), .failure(.notAllowed))
    }

    func testRejectsInvalidAmounts() {
        XCTAssertEqual(checks().evaluate(request(0), now: now), .failure(.invalidAmount))
        XCTAssertEqual(checks().evaluate(request(-1), now: now), .failure(.invalidAmount))
        XCTAssertEqual(checks().evaluate(request(.nan), now: now), .failure(.invalidAmount))
        XCTAssertEqual(checks().evaluate(request(0.04), now: now), .failure(.invalidAmount), "Rounds to 0 U")
    }

    func testRejectsOldAndFutureRequests() {
        XCTAssertEqual(checks().evaluate(request(1, confirmedAgo: 31), now: now), .failure(.expiredRequest))
        XCTAssertEqual(checks().evaluate(request(1, confirmedAgo: -6), now: now), .failure(.expiredRequest))
        XCTAssertNotNil(try? checks().evaluate(request(1, confirmedAgo: 30), now: now).get())
    }

    func testRefusesWithoutRecentGlucoseEvenForced() {
        XCTAssertEqual(checks(glucoseAgo: nil).evaluate(request(1), now: now), .failure(.noRecentGlucose))
        XCTAssertEqual(checks(glucoseAgo: 16 * 60).evaluate(request(1), now: now), .failure(.noRecentGlucose))
        XCTAssertEqual(checks(glucoseAgo: 16 * 60).evaluate(request(1, forced: true), now: now), .failure(.noRecentGlucose))
        XCTAssertNotNil(try? checks(glucoseAgo: 15 * 60).evaluate(request(1), now: now).get())
    }

    func testAWiderRequestWindowAcceptsOlderRequests() {
        var limits = Self.bolusLimits
        limits.requestWindow = -60...120
        XCTAssertNotNil(try? checks(limits: limits).evaluate(request(1, confirmedAgo: 90), now: now).get())
        XCTAssertEqual(checks().evaluate(request(1, confirmedAgo: 90), now: now), .failure(.expiredRequest))
    }

    func testWithoutTheRecommendationCapTheMaximumBolusStillApplies() {
        var limits = Self.bolusLimits
        limits.capsAtRecommendation = false
        let checks = checks(limits: limits, recommended: 1, maximum: 5)
        XCTAssertEqual(try? checks.evaluate(request(4), now: now).get(), 4)
        XCTAssertEqual(checks.evaluate(request(5.5), now: now), .failure(.exceedsMaximum))
    }

    func testRejectsMoreThanTheMaximumBolus() {
        let checks = checks(recommended: 8, maximum: 5)
        XCTAssertEqual(checks.evaluate(request(5.5), now: now), .failure(.exceedsMaximum))
        let noMaximum = self.checks(maximum: nil)
        XCTAssertEqual(noMaximum.evaluate(request(1), now: now), .failure(.exceedsMaximum))
    }

    func testRejectsMoreThanTheRecommendation() {
        XCTAssertEqual(checks().evaluate(request(2.1), now: now), .failure(.exceedsRecommendation))
        let noRecommendation = checks(recommended: nil)
        XCTAssertEqual(noRecommendation.evaluate(request(0.5), now: now), .failure(.exceedsRecommendation))
    }

    func testNoPositiveRecommendationCountsAsNone() {
        XCTAssertEqual(checks(recommended: 0).evaluate(request(0.1), now: now), .failure(.exceedsRecommendation))
        XCTAssertEqual(checks(recommended: -0.5).evaluate(request(0.1), now: now), .failure(.exceedsRecommendation))
        XCTAssertEqual(try? checks(recommended: -0.5).evaluate(request(0.1, forced: true), now: now).get(), 0.1)
    }

    // A forced request skips only the recommendation: the maximum bolus, the
    // permission and the rate limits still apply.
    func testForcedRequestSkipsOnlyTheRecommendation() {
        let noRecommendation = checks(recommended: nil)
        XCTAssertEqual(try? noRecommendation.evaluate(request(0.1, forced: true), now: now).get(), 0.1)
        XCTAssertEqual(noRecommendation.evaluate(request(100, forced: true), now: now), .failure(.exceedsMaximum))
        XCTAssertEqual(checks(allowed: false).evaluate(request(0.1, forced: true), now: now), .failure(.notAllowed))
        let recent = checks(recommended: nil, deliveries: [.init(date: now.addingTimeInterval(-60), units: 0.1)])
        XCTAssertEqual(recent.evaluate(request(0.1, forced: true), now: now), .failure(.rateLimited))
    }

    func testRateLimitsWatchBoluses() {
        let recent = [LupedBolusChecks.Delivery(date: now.addingTimeInterval(-4 * 60), units: 1)]
        XCTAssertEqual(checks(deliveries: recent).evaluate(request(1), now: now), .failure(.rateLimited))
        let older = [LupedBolusChecks.Delivery(date: now.addingTimeInterval(-6 * 60), units: 1)]
        XCTAssertNotNil(try? checks(deliveries: older).evaluate(request(1), now: now).get())
    }

    func testLimitsTheDailyTotal() {
        // Daily limit is 3 × the 5 U maximum bolus = 15 U.
        let earlier = [
            LupedBolusChecks.Delivery(date: now.addingTimeInterval(-20 * 60 * 60), units: 5),
            LupedBolusChecks.Delivery(date: now.addingTimeInterval(-10 * 60 * 60), units: 5),
            LupedBolusChecks.Delivery(date: now.addingTimeInterval(-2 * 60 * 60), units: 4),
        ]
        XCTAssertEqual(checks(deliveries: earlier).evaluate(request(1.5), now: now), .failure(.dailyLimitReached))
        XCTAssertNotNil(try? checks(deliveries: earlier).evaluate(request(1), now: now).get())
        let yesterday = [LupedBolusChecks.Delivery(date: now.addingTimeInterval(-25 * 60 * 60), units: 14)]
        XCTAssertNotNil(try? checks(deliveries: yesterday).evaluate(request(2), now: now).get())
    }

    func testAPluginCanTightenTheLimits() {
        var limits = Self.bolusLimits
        limits.requestWindow = -5...10
        limits.minimumInterval = 60 * 60
        let strict = LupedBolusChecks(
            limits: limits,
            isAllowed: true,
            recommendedBolus: 2,
            maximumBolus: 5,
            latestGlucoseDate: now,
            recentDeliveries: [.init(date: now.addingTimeInterval(-30 * 60), units: 0.5)],
            roundToSupportedVolume: { $0 }
        )
        XCTAssertEqual(strict.evaluate(request(1, confirmedAgo: 15), now: now), .failure(.expiredRequest))
        XCTAssertEqual(strict.evaluate(request(1), now: now), .failure(.rateLimited))
    }

    func testDeliveriesRoundTripAsJSON() throws {
        let deliveries = [LupedBolusChecks.Delivery(date: now, units: 1.25)]
        let decoded = try JSONDecoder().decode([LupedBolusChecks.Delivery].self, from: JSONEncoder().encode(deliveries))
        XCTAssertEqual(decoded, deliveries)
    }

    // MARK: - Carb entry checks

    private func carbs(_ grams: Double, confirmedAgo: TimeInterval = 5) -> CarbRequest {
        (grams, now.addingTimeInterval(-confirmedAgo))
    }

    private func carbChecks(allowed: Bool = true, lastEntry: Date? = nil) -> LupedCarbEntryChecks {
        LupedCarbEntryChecks(limits: Self.carbLimits, isAllowed: allowed, maximumGrams: 100, lastEntry: lastEntry)
    }

    func testAddsAllowedCarbs() {
        XCTAssertEqual(try? carbChecks().evaluate(carbs(30), now: now).get(), 30)
        XCTAssertEqual(try? carbChecks().evaluate(carbs(100), now: now).get(), 100)
    }

    func testRejectsCarbsThatArentAllowedOrValid() {
        XCTAssertEqual(carbChecks(allowed: false).evaluate(carbs(30), now: now), .failure(.notAllowed))
        XCTAssertEqual(carbChecks().evaluate(carbs(0), now: now), .failure(.invalidAmount))
        XCTAssertEqual(carbChecks().evaluate(carbs(.nan), now: now), .failure(.invalidAmount))
        XCTAssertEqual(carbChecks().evaluate(carbs(101), now: now), .failure(.exceedsMaximum))
    }

    func testRejectsOldAndFutureCarbRequests() {
        XCTAssertEqual(carbChecks().evaluate(carbs(30, confirmedAgo: 31), now: now), .failure(.expiredRequest))
        XCTAssertEqual(carbChecks().evaluate(carbs(30, confirmedAgo: -6), now: now), .failure(.expiredRequest))
    }

    func testRateLimitsCarbEntries() {
        XCTAssertEqual(carbChecks(lastEntry: now.addingTimeInterval(-4 * 60)).evaluate(carbs(30), now: now), .failure(.rateLimited))
        XCTAssertEqual(try? carbChecks(lastEntry: now.addingTimeInterval(-6 * 60)).evaluate(carbs(30), now: now).get(), 30)
    }

    // MARK: - Request window

    func testAStricterWindowAppliesToBothChecks() {
        let window: ClosedRange<TimeInterval> = -5...10
        var bolusLimits = Self.bolusLimits
        bolusLimits.requestWindow = window
        let bolus = LupedBolusChecks(
            limits: bolusLimits,
            isAllowed: true,
            recommendedBolus: 2,
            maximumBolus: 5,
            latestGlucoseDate: now,
            recentDeliveries: [],
            roundToSupportedVolume: { $0 }
        )
        XCTAssertEqual(bolus.evaluate(request(1, confirmedAgo: 15), now: now), .failure(.expiredRequest))
        let carbs = LupedCarbEntryChecks(limits: .init(requestWindow: window, minimumInterval: 5 * 60), isAllowed: true, maximumGrams: 100, lastEntry: nil)
        XCTAssertEqual(carbs.evaluate(self.carbs(30, confirmedAgo: 15), now: now), .failure(.expiredRequest))
    }
}

// The test's request values, passed to the checks as parameters.
private typealias BolusRequest = (units: Double, requestedAt: Date, isForced: Bool)
private typealias CarbRequest = (grams: Double, requestedAt: Date)

private extension LupedBolusChecks {
    func evaluate(_ request: BolusRequest, now: Date) -> Result<Double, SmartwatchActionError> {
        evaluate(units: request.units, requestedAt: request.requestedAt, isForced: request.isForced, now: now)
    }
}

private extension LupedCarbEntryChecks {
    func evaluate(_ request: CarbRequest, now: Date) -> Result<Double, SmartwatchActionError> {
        evaluate(grams: request.grams, requestedAt: request.requestedAt, now: now)
    }
}
