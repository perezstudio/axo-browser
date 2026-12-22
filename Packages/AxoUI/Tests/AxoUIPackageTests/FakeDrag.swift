#if os(macOS)
import AppKit

/// A stand-in for AppKit's drag: where it is, what it carries, and what a drop target does to its
/// image.
final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingLocation = NSPoint.zero
    var animatesToDestination = false
    let item = NSDraggingItem(pasteboardWriter: "drag" as NSString)
    var draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = .every
    var draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    @MainActor static func carrying(_ text: String) -> FakeDrag {
        let drag = FakeDrag()
        drag.draggingPasteboard.clearContents()
        drag.draggingPasteboard.setString(text, forType: .string)
        return drag
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop = ObjCBool(false)
        block(item, 0, &stop)
    }
}
#endif
