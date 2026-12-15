import Testing
@testable import Threshold

@Suite("Rotation plane playback")
struct PlanePlaybackTests {
    @Test("The angle slider spans one turn in reduced fractions of π")
    func angleSteps() {
        #expect(PlanePlayback.angleStep * 48 == 360)
        let ticks = [0, 1, 4, 6, 12, 24, 32, 36, 47, 48]
        let labels = ticks.map { PlanePlayback.angleFraction(Double($0) * PlanePlayback.angleStep) }
        #expect(labels == ["0", "π/24", "π/6", "π/4", "π/2", "π", "4π/3", "3π/2", "47π/24", "2π"])
    }

    @Test("Between ticks the label is approximate and motion stays continuous")
    func liveAngle() {
        var plane = PlanePlayback()
        plane.seek(44, at: 0)
        plane.setPlaying(true, at: 0)
        #expect(PlanePlayback.angleFraction(plane.angle(at: 0)) == "≈π/4")
        #expect(plane.angle(at: 0.5) == 59)
        #expect(PlanePlayback.angleFraction(plane.angle(at: 0.5)) == "≈π/3")
        #expect(PlanePlayback.angleFraction(359.5) == "≈2π")
    }

    @Test("Frames sample elapsed time and a pause excludes the stopped interval")
    func clock() {
        var plane = PlanePlayback()
        #expect(!plane.isPlaying && plane.signedFraction == "π/6" && !plane.reversed)
        plane.setPlaying(true, at: 100)
        #expect(plane.angle(at: 100.5) == 15)
        #expect(plane.angle(at: 125) == 30)
        plane.setPlaying(false, at: 126)
        #expect(plane.angle(at: 200) == 60)
        plane.setPlaying(true, at: 250)
        #expect(plane.angle(at: 251) == 90)
    }

    @Test("Speed and direction changes preserve the current angle and leave other planes alone")
    func independentMotion() throws {
        var first = PlanePlayback()
        first.setPlaying(true, at: 0)
        let second = first
        let half = try #require(PlanePlayback.speeds.firstIndex { $0.fraction == "π/2" })
        first.setSpeedStep(half, at: 2)
        #expect(first.angle(at: 2) == 60)
        first.reverse(at: 3)
        #expect(first.angle(at: 3) == 150)
        #expect(first.angle(at: 5) == 330)
        first.setPlaying(false, at: 5)
        #expect(first.angle(at: 7) == 330)
        #expect(second.isPlaying && second.angle(at: 7) == 210)
    }

    @Test("Seeking keeps playback state and reset retains the chosen rate and direction")
    func manualAdjustment() {
        var plane = PlanePlayback()
        plane.seek(360, at: 0)
        #expect(!plane.isPlaying && plane.angle(at: 1) == 360)
        plane.setSpeedStep(PlanePlayback.speeds.count - 1, at: 1)
        #expect(plane.signedFraction == "π")
        plane.reverse(at: 2)
        plane.setPlaying(true, at: 3)
        plane.seek(-30, at: 4)
        #expect(plane.isPlaying && plane.angle(at: 4.5) == 240)
        plane.reset()
        #expect(!plane.isPlaying && plane.angle(at: 10) == 0)
        #expect(plane.reversed && plane.signedFraction == "−π")
        plane.setSpeedStep(0, at: 10)
        #expect(plane.signedFraction == "−π/180")
    }

    @Test("Speed steps are ordered and preserve fractional angles")
    func speedSteps() throws {
        let speeds = PlanePlayback.speeds
        #expect(zip(speeds, speeds.dropFirst()).allSatisfy { $0.degreesPerSecond < $1.degreesPerSecond })
        let eighth = try #require(speeds.firstIndex { $0.fraction == "π/8" })
        let quarter = try #require(speeds.firstIndex { $0.fraction == "π/4" })
        var plane = PlanePlayback()
        plane.setSpeedStep(eighth, at: 0)
        plane.setPlaying(true, at: 0)
        #expect(plane.angle(at: 1) == 22.5)
        plane.setSpeedStep(quarter, at: 4)
        #expect(plane.angle(at: 4) == 90)
        #expect(plane.angle(at: 6) == 180)
        plane.reverse(at: 6)
        #expect(plane.signedFraction == "−π/4")
        #expect(plane.angle(at: 10) == 0)
    }
}
