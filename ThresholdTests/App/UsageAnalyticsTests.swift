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

    @Test("Ratings carry over only for people who had already agreed to share both",
          arguments: [(true, true, true), (true, false, false), (false, true, false), (false, false, false)])
    @MainActor
    func migratesRatingSharing(analytics: Bool, ratings: Bool, expected: Bool) throws {
        let name = "SceneRatingMigration-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(analytics, forKey: "AnalyticsEnabled")
        defaults.set(ratings, forKey: "SceneRatingSharingEnabled")
        defaults.set(Data([1]), forKey: "PendingSceneRatings")

        #expect(UsageAnalytics.migrateRatingSharing(in: defaults) == expected)
        #expect((defaults.data(forKey: "PendingSceneRatings") != nil) == expected)
        #expect(defaults.object(forKey: "SceneRatingSharingEnabled") == nil)
        // Later launches keep the answer.
        #expect(UsageAnalytics.migrateRatingSharing(in: defaults) == expected)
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
