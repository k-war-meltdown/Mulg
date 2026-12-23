import MulgContracts
import Testing
@testable import MulgControls

@Suite("Play recording")
struct PlayRecordingTests {
    @Test("Nothing is recorded for any game until a debugging option is on")
    func offByDefault() {
        var settings = GameSettings()
        #expect(!ControlsModule.writesReport(settings, game: "com.HoYoverse.hkrpgoversea"))
        #expect(!ControlsModule.writesReport(settings, game: "any.other.game"))
        settings.mulg.diagnostics.debugGraphics = true
        #expect(ControlsModule.writesReport(settings, game: "any.other.game"))
    }
}
