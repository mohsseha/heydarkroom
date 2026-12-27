import CoreGraphics
import Testing
@testable import HeyDarkroomCore

@Suite struct XPanTests {
    @Test func landscapeKeepsFullWidth() {
        let r = XPan.rect(in: CGSize(width: 7008, height: 4672), position: 0.5)
        #expect(r == CGRect(x: 0, y: 1042, width: 7008, height: 2588))
        #expect(abs(r.width / r.height - 65.0 / 24.0) < 0.002)
    }
    @Test func endsStayInside() {
        let s = CGSize(width: 7008, height: 4672)
        #expect(XPan.rect(in: s, position: -3).minY == 0)
        #expect(XPan.rect(in: s, position: 9).maxY == 4672)
    }
    @Test func uprightFramesGetATallStrip() {
        #expect(XPan.rect(in: CGSize(width: 4672, height: 7008), position: 1) == CGRect(x: 2084, y: 0, width: 2588, height: 7008))
    }
    @Test func alreadyWiderThanXPan() {
        let r = XPan.rect(in: CGSize(width: 12000, height: 3000), position: 0.5)
        #expect(r.height == 3000 && abs(r.width / r.height - 65.0 / 24.0) < 0.002)
    }
    @Test func hintNeverCutsAFace() {
        let size = CGSize(width: 7008, height: 4672)
        let choice = StripFinder().hold(0.60...0.75, near: 0.12, size: size, reason: "sky")
        let r = XPan.rect(in: size, position: choice.position)
        #expect(r.minY <= 0.60 * 4672 && r.maxY >= 0.75 * 4672)
    }
}
