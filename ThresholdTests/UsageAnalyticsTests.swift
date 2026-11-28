import Foundation
import Testing
@testable import Threshold

@Suite("UsageAnalytics — CloudKit guard")
struct UsageAnalyticsTests {
    @Test("CloudKit is touched only when entitlement and iCloud identity are both present")
    func cloudKitPrerequisitesRequireEntitlementAndIdentity() {
        #expect(UsageAnalytics.canUseCloudKit(hasEntitlement: false, ubiquityIdentityToken: nil) == false)
        #expect(UsageAnalytics.canUseCloudKit(hasEntitlement: false, ubiquityIdentityToken: "token") == false)
        #expect(UsageAnalytics.canUseCloudKit(hasEntitlement: true, ubiquityIdentityToken: nil) == false)
        #expect(UsageAnalytics.canUseCloudKit(hasEntitlement: true, ubiquityIdentityToken: "token") == true)
    }

    @Test("Custom distance estimators use a generic analytics category")
    @MainActor
    func customFormulaNamesAreNotCollected() {
        #expect(UsageAnalytics.fractalCategory(for: .custom) == "Custom Formula")
        #expect(UsageAnalytics.fractalCategory(for: .mandelbulb) == "Mandelbulb")
    }
}

@Suite("Scene rating sharing")
struct SceneRatingSubmissionTests {
    @Test("Only built-in scene ratings in the supported range can be shared")
    func validatesRatingAndOrigin() {
        let id = UUID()
        for stars in 0...5 {
            let submission = SceneRatingSubmission.make(sceneID: id, rating: stars, isBundled: true)
            #expect(submission?.sceneID == id)
            #expect(submission?.rating == stars)
            #expect(SceneRatingSubmission.make(sceneID: id, rating: stars, isBundled: false) == nil)
        }
        #expect(SceneRatingSubmission.make(sceneID: id, rating: -1, isBundled: true) == nil)
        #expect(SceneRatingSubmission.make(sceneID: id, rating: 6, isBundled: true) == nil)
    }

    @Test("Queued events preserve their identity across retries")
    func queueRoundTrip() throws {
        let submission = try #require(SceneRatingSubmission.make(sceneID: UUID(), rating: 4, isBundled: true))
        let data = try JSONEncoder().encode(submission)
        let restored = try JSONDecoder().decode(SceneRatingSubmission.self, from: data)
        #expect(restored.id == submission.id)
        #expect(restored.sceneID == submission.sceneID)
        #expect(restored.rating == 4)
    }
}
