@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// iOS keeps the keyboard's process alive across apps and makes a new controller each time
/// the keyboard comes up. A controller that outlives its session keeps its views and state,
/// so memory grows with every session until the 77 MB limit kills the keyboard (device,
/// 2026-11-12: killed after 22–25 sessions). Each test uses a session and checks that the
/// controller and its views are freed once the keyboard goes away.
@MainActor
@Suite(.serialized)
struct KeyboardMemoryTests {
    /// Runs `use` on a fresh keyboard, closes it, and returns a weak reference to its controller.
    private func session(_ use: (KeyboardHarness) throws -> Void) throws -> WeakBox {
        var box = WeakBox()
        try autoreleasepool {
            let keyboard = try KeyboardHarness()
            box = WeakBox(keyboard.controller)
            box.root = keyboard.controller.inputView
            box.keys = keyboard.controller.keyboardView
            box.bar = keyboard.controller.suggestionBar
            try use(keyboard)
            keyboard.close()
            keyboard.controller.viewDidDisappear(false)
            keyboard.controller.view.removeFromSuperview()
        }
        // Let main-queue work the session scheduled run.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        return box
    }

    /// Why the controller empties its root view as it goes: UIKit never frees a `UIInputView`.
    /// If this starts failing, UIKit has changed and the emptying may no longer be needed.
    @Test func uiKitKeepsInputViews() {
        weak var view: UIView?
        autoreleasepool {
            let made = UIInputView(frame: .zero, inputViewStyle: .keyboard)
            view = made
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        #expect(view != nil)
    }

    /// What UIKit keeps of each session is an empty root view: no colour, no contents, hidden
    /// (2026-11-19: the phone's memory grew a few MB per session; the simulator doesn't show it).
    @Test func theRootViewLeftBehindDrawsNothing() throws {
        weak var root: UIInputView?
        try autoreleasepool {
            let keyboard = try KeyboardHarness()
            root = keyboard.controller.inputView
            keyboard.close()
            keyboard.controller.viewDidDisappear(false)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let left = try #require(root, "UIKit keeps it (uiKitKeepsInputViews)")
        #expect(left.subviews.allSatisfy { !($0 is KeyboardView) })
        #expect(left.isHidden && left.backgroundColor == nil)
    }

    @Test func anOpenedAndClosedKeyboardIsFreed() throws {
        let box = try session { _ in }
        #expect(box.isFreed, "still alive: \(box.survivors)")
    }

    @Test func aKeyboardUsedForTypingIsFreed() throws {
        let box = try session { keyboard in
            keyboard.type("helo ")
            keyboard.type("i")
            keyboard.pick("i")
        }
        #expect(box.isFreed, "still alive: \(box.survivors)")
    }

    /// The emoji picker and its search (user, 2026-11-19) go with the keyboard.
    @Test func aKeyboardUsedForEmojiIsFreed() throws {
        weak var picker: UIView?
        weak var search: UIView?
        let box = try session { keyboard in
            keyboard.tap(.emoji)
            keyboard.controller.emojiPicker?.onSelect?("👍🏽", "👍")
            keyboard.controller.emojiPicker?.onSearch?()
            keyboard.type("pizza")
            keyboard.controller.emojiSearchView?.onSelect?("🍕", "🍕")
            picker = keyboard.controller.emojiPicker
            search = keyboard.controller.emojiSearchView
        }
        #expect(box.isFreed, "still alive: \(box.survivors)")
        #expect(picker == nil && search == nil, "the emoji views outlived the keyboard")
    }

    @Test func aKeyboardUsedForSwipingIsFreed() throws {
        let box = try session { keyboard in
            keyboard.swipe("hello", "help")
            keyboard.pick("help")
            keyboard.swipe("world")
            keyboard.type(" ")
        }
        #expect(box.isFreed, "still alive: \(box.survivors)")
    }

    @Test func aKeyboardWithItsSettingsPanelOpenedIsFreed() throws {
        let box = try session { keyboard in
            keyboard.controller.showPanel()
        }
        #expect(box.isFreed, "still alive: \(box.survivors)")
    }

    @Test func coldStartLeavesPanelAndEmojiHistoryUnbuiltUntilOpened() throws {
        let keyboard = try KeyboardHarness()
        keyboard.controller.inputView?.frame = CGRect(x: 0, y: 0, width: 393, height: 270)
        keyboard.controller.inputView?.layoutIfNeeded()
        #expect(keyboard.controller.panelIfLoaded == nil)
        #expect(keyboard.controller.emojiHistoryLoaded == nil)
        keyboard.controller.showPanel()
        #expect(keyboard.controller.panelIfLoaded != nil)
        #expect(keyboard.controller.emojiHistoryLoaded != nil)
        keyboard.close()
    }

    @Test func lazyPanelOneHandedButtonTogglesOncePerTap() throws {
        let keyboard = try KeyboardHarness()
        let controller = keyboard.controller
        controller.inputView?.frame = CGRect(x: 0, y: 0, width: 393, height: 270)
        controller.inputView?.layoutIfNeeded()
        #expect(controller.panelIfLoaded == nil)
        #expect(controller.keyboardView.oneHandedSide == nil)

        controller.showPanel()
        controller.panel.oneHandedButton.sendActions(for: .touchUpInside)
        #expect(controller.keyboardView.oneHandedSide != nil, "one tap should turn one-handed on")
        #expect(controller.panel.isHidden)

        controller.showPanel()
        controller.panel.oneHandedButton.sendActions(for: .touchUpInside)
        #expect(controller.keyboardView.oneHandedSide == nil, "a second tap should turn it back off")
        keyboard.close()
    }
}

@MainActor
private struct WeakBox {
    weak var controller: KeyboardViewController?
    weak var root: UIView?
    weak var keys: UIView?
    weak var bar: UIView?

    /// Everything the session made is gone, except the root view, which UIKit keeps (see
    /// `uiKitKeepsInputViews`); that must be an empty shell.
    var isFreed: Bool {
        controller == nil && (root?.subviews.isEmpty ?? true) && keys == nil && bar == nil
    }

    var survivors: String {
        let root: AnyObject? = (root?.subviews.isEmpty ?? true) ? nil : root
        return [
            ("controller", controller as AnyObject?),
            ("root view's contents", root),
            ("keyboard view", keys),
            ("bar", bar),
        ]
        .filter { $0.1 != nil }.map(\.0).joined(separator: ", ")
    }

    init(_ controller: KeyboardViewController? = nil) {
        self.controller = controller
    }
}
