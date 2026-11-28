import CoreGraphics
import Foundation
import Testing
@testable import MulgControls
import MulgContracts

/// Holds every touch's begin back until the test lets it reach the "game".
@MainActor
private final class GatedInjector: TouchInjecting {
    struct Event: Equatable { let id: Int; let phase: TouchPhase }
    var screenBounds = CGRect(x: 0, y: 0, width: 1000, height: 500)
    private(set) var events: [Event] = []
    private var undelivered: Set<Int> = []
    private var gating = true
    private var nextID = 0

    func touch(_ id: inout Int?, at point: CGPoint, phase: TouchPhase) {
        switch phase {
        case .began:
            guard id == nil else { return }
            id = nextID
            if gating { undelivered.insert(nextID) }
            nextID += 1
        case .moved, .ended:
            guard id != nil else { return }
        }
        events.append(Event(id: id!, phase: phase))
        if phase == .ended { id = nil }
    }
    func hasDeliveredBegin(_ id: Int) -> Bool { !undelivered.contains(id) }
    /// Lets every waiting begin through; later touches reach the game at once.
    func deliverAll() { undelivered.removeAll(); gating = false }
}

@Suite("Mashed keys keep mouse look") @MainActor
struct MashedKeysMouseLookTests {
    private func setUp(tapMilliseconds: Double?) -> (GatedInjector, ActionDispatcher, CameraAction, ButtonAction) {
        let injector = GatedInjector(), dispatcher = ActionDispatcher()
        let metrics = ScreenMetrics(bounds: injector.screenBounds)
        let camera = CameraAction(element: MouseAreaElement(keyName: KeymapNames.mouseMove,
            transform: KeyModelTransform(size: 25, xCoord: 0.5, yCoord: 0.5)), metrics: metrics,
            injector: injector, dispatcher: dispatcher, liveMetrics: { metrics })
        dispatcher.add(camera)
        var element = ButtonElement(keyCode: 8, keyName: "E", transform: KeyModelTransform(size: 8, xCoord: 0.9, yCoord: 0.8))
        element.tapDurationMilliseconds = tapMilliseconds
        let skill = ButtonAction(element: element, metrics: metrics, injector: injector, dispatcher: dispatcher)
        dispatcher.add(skill)
        return (injector, dispatcher, camera, skill)
    }

    @Test("A key pressed as the view finger starts touches only after that finger reached the game")
    func keyWaitsForNewViewFinger() async throws {
        let (injector, dispatcher, camera, _) = setUp(tapMilliseconds: nil)
        camera.moved(dx: 3, dy: 0)
        let view = try #require(injector.events.first?.id)
        #expect(dispatcher.dispatch(key: "E", pressed: true))
        #expect(injector.events.allSatisfy { $0.id == view }, "No key touch in the same event as the new view finger")
        injector.deliverAll()
        try await Task.sleep(for: .milliseconds(150))
        let key = try #require(injector.events.last { $0.id != view })
        #expect(key.phase == .began)
        #expect(dispatcher.dispatch(key: "E", pressed: false))
        #expect(injector.events.last == .init(id: key.id, phase: .ended))
        #expect(injector.events.filter { $0.id == view }.map(\.phase) == [.began, .moved], "Mouse look is untouched")
    }

    @Test("A press let go while waiting still reaches the game, and taps wait too")
    func shortPressesAreNotLost() async throws {
        let (injector, dispatcher, camera, _) = setUp(tapMilliseconds: 60)
        camera.moved(dx: 3, dy: 0)
        let view = try #require(injector.events.first?.id)
        #expect(dispatcher.dispatch(key: "E", pressed: true))
        #expect(dispatcher.dispatch(key: "E", pressed: false))
        injector.deliverAll()
        try await Task.sleep(for: .milliseconds(300))
        #expect(injector.events.filter { $0.id != view }.map(\.phase) == [.began, .ended])
    }

    @Test("Once the view finger is established, keys touch at once")
    func establishedViewFingerDoesNotDelayKeys() async throws {
        let (injector, dispatcher, camera, _) = setUp(tapMilliseconds: nil)
        camera.moved(dx: 3, dy: 0)
        injector.deliverAll()
        try await Task.sleep(for: .milliseconds(100))
        #expect(dispatcher.dispatch(key: "E", pressed: true))
        #expect(injector.events.last?.phase == .began && injector.events.last?.id != injector.events.first?.id)
        #expect(dispatcher.dispatch(key: "E", pressed: false))
    }
}
