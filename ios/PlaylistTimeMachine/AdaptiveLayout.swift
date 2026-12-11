import SwiftUI

struct ViewportSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 0 || next.height > 0 {
            value = next
        }
    }
}

struct ContainerWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Container sizes for the iPhone Duo displays and every other iPhone or iPad.
///
/// Outer display (folded): about 466 by 678 points, screenshots 1398 by 2034.
/// Inner display (unfolded): about 951 by 669 points in the default landscape
/// pose, or 669 by 951 after a rotation. Screenshots are 2007 by 2853.
/// These helpers read the container. They do not check idiom or orientation.
enum AdaptiveLayout {
    /// Cover Flow tile. Phone-width columns, including the 5.4 inch outer
    /// display, keep the existing 148 point tile. Wider columns grow.
    static func coverFlowSide(containerWidth: CGFloat) -> CGFloat {
        let width = max(0, containerWidth)
        if width >= 840 { return 188 }
        if width >= 600 { return 168 }
        return 148
    }

    /// Square song cover. The image is fitted inside the square, never cropped.
    /// Phone columns and the 5.4 inch outer display stay at the previous 320
    /// point cap. The unfolded inner display and iPad grow to 440.
    static func songCoverSide(contentWidth: CGFloat) -> CGFloat {
        let width = max(0, contentWidth)
        if width >= 520 {
            return min(width, 440)
        }
        if width >= 320 {
            return 320
        }
        return min(width, 240)
    }

    /// Hero collage height. A square collage on a short, wide inner display
    /// would otherwise be taller than the window. Tall phone layouts stay
    /// large enough that a phone-width square is not clamped.
    static func collageMaxHeight(viewportHeight: CGFloat) -> CGFloat {
        let height = max(0, viewportHeight)
        if height == 0 { return 860 }
        let fitted = min((height * 0.72).rounded(), CGFloat(860))
        return max(CGFloat(220), fitted)
    }

    /// Placeholder while the square collage is rendering.
    static func collagePlaceholderHeight(containerWidth: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let cap = collageMaxHeight(viewportHeight: viewportHeight)
        if containerWidth >= 600 {
            return min(cap, 320)
        }
        return min(cap, 220)
    }

    /// The bottom action capsule stays full width on a phone and stops stretching on a wide display.
    static func dockMaxWidth(containerWidth: CGFloat) -> CGFloat {
        min(max(0, containerWidth), 560)
    }
}

/// Lets a sheet's scroll view move before the sheet resizes. Used so the
/// save and song sheets stay readable on the short unfolded Duo window.
struct SheetScrollsInside: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationContentInteraction(.scrolls)
        } else {
            content
        }
    }
}
