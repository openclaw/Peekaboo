import CoreGraphics
import PeekabooFoundation
import Testing

struct CoordinatePairTests {
    @Test(arguments: ["1,,2", ",1,2", "1,2,", "1,2,3", "nan,1", "inf,1", "1,", "x,2", "1,-inf"])
    func `rejects malformed and non-finite coordinates`(_ raw: String) {
        #expect(CoordinatePair.parse(raw) == nil)
    }

    @Test
    func `accepts whitespace and scientific notation`() {
        #expect(CoordinatePair.parse(" -5.5 , 20 ") == CGPoint(x: -5.5, y: 20))
        #expect(CoordinatePair.parse("1e3,2") == CGPoint(x: 1000, y: 2))
    }
}
