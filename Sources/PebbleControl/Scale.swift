import CoreGraphics

/// Between the window's points and the pixels pebble sees.
public struct Scale: Equatable, Sendable {
    static let longestSide = 1440.0
    let factor: Double
    let width: Int
    let height: Int

    /// One pixel is one point, unless the window is larger than `longestSide`.
    init(window: CGSize) {
        factor = min(1, Self.longestSide / max(window.width, window.height, 1))
        width = max(1, Int((window.width * factor).rounded()))
        height = max(1, Int((window.height * factor).rounded()))
    }

    /// The part of a screen rectangle that is inside the window, in pixels.
    func pixels(_ rect: CGRect, in window: CGRect) -> (x: Int, y: Int, w: Int, h: Int)? {
        let part = rect.intersection(window)
        guard !part.isNull, part.width >= 1, part.height >= 1 else { return nil }
        func px(_ value: Double) -> Int { Int((value * factor).rounded()) }
        return (
            px(part.minX - window.minX), px(part.minY - window.minY), max(1, px(part.width)), max(1, px(part.height))
        )
    }

    /// The screen point of a pixel, nil outside the window.
    func point(x: Double, y: Double, in window: CGRect) -> CGPoint? {
        guard x >= 0, y >= 0, x < Double(width), y < Double(height) else { return nil }
        return CGPoint(x: window.minX + (x + 0.5) / factor, y: window.minY + (y + 0.5) / factor)
    }
}

/// One entry of the window server's list.
public struct ScreenWindow: Equatable, Sendable {
    let id: CGWindowID
    let frame: CGRect
    /// Nil without the Screen Recording permission.
    let title: String?
    var onScreen = true
    /// An open menu.
    var isMenu = false

    /// The one that is the accessibility window with this frame and title, out
    /// of all windows of the app, hidden ones too. If two could be meant, or
    /// the title says otherwise, there is no match.
    static func match(frame: CGRect, title: String, in windows: [ScreenWindow]) -> ScreenWindow? {
        let same = windows.filter { $0.isAt(frame) }
        let named = same.filter { $0.title == title }
        if named.count == 1 { return named[0].onScreen ? named[0] : nil }
        guard same.count == 1, same[0].title ?? "" == "" else { return nil }
        return same[0].onScreen ? same[0] : nil
    }

    func isAt(_ other: CGRect) -> Bool {
        abs(frame.minX - other.minX) <= 1 && abs(frame.minY - other.minY) <= 1
            && abs(frame.width - other.width) <= 1 && abs(frame.height - other.height) <= 1
    }
}
