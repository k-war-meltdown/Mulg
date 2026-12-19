#if os(macOS) && !targetEnvironment(macCatalyst)
import Testing
@testable import MulgGUI

@Test func savedContextRecognizesRepositoryIDLink() {
    let saved = "https://github.com/community/keymaps/blob/master/keymapping/City.playmap"
    let current = "https://api.github.com/repositories/541245403/contents/keymapping/City.playmap"
    #expect(BundledKeymaps.sameSource(saved, current))
    #expect(BundledKeymaps.sameSource(current, current))
    #expect(!BundledKeymaps.sameSource(saved, current + ".other"))
    #expect(!BundledKeymaps.sameSource(nil, current))
}
#endif
