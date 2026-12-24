import Testing
import TubeCore
@testable import FeatherTube

@MainActor @Suite struct DockMenuTests {
    @Test func aLongTitleIsCutToFitAMenu() {
        #expect(DockMenu.short("A short one") == "A short one")
        let cut = DockMenu.short(String(repeating: "word ", count: 40))
        #expect(cut.count <= 60 && cut.hasSuffix("…") && !cut.hasSuffix(" …"))
    }
}
