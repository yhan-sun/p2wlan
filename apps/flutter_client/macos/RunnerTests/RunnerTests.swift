import Cocoa
import FlutterMacOS
import XCTest

@testable import P2WLAN

private final class PasteInputTextView: NSTextView {
  var insertedStrings: [String] = []
  var insertedRanges: [NSRange] = []

  override func insertText(_ string: Any, replacementRange: NSRange) {
    insertedStrings.append(String(describing: string))
    insertedRanges.append(replacementRange)
  }
}

private final class NativePasteResponder: NSView {
  var pasteCount = 0

  override var acceptsFirstResponder: Bool {
    return true
  }

  @objc func paste(_ sender: Any?) {
    pasteCount += 1
  }
}

private final class ValidatingNativePasteResponder: NSView, NSMenuItemValidation {
  var pasteCount = 0
  var allowsPaste: Bool

  init(frame: NSRect, allowsPaste: Bool) {
    self.allowsPaste = allowsPaste
    super.init(frame: frame)
  }

  required init?(coder: NSCoder) {
    self.allowsPaste = false
    super.init(coder: coder)
  }

  override var acceptsFirstResponder: Bool {
    return true
  }

  @objc func paste(_ sender: Any?) {
    pasteCount += 1
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    return allowsPaste && menuItem.action == NSSelectorFromString("paste:")
  }
}

private final class UINativePasteResponder: NSView, NSUserInterfaceValidations {
  var pasteCount = 0
  var allowsPaste: Bool

  init(frame: NSRect, allowsPaste: Bool) {
    self.allowsPaste = allowsPaste
    super.init(frame: frame)
  }

  required init?(coder: NSCoder) {
    self.allowsPaste = false
    super.init(coder: coder)
  }

  override var acceptsFirstResponder: Bool {
    return true
  }

  @objc func paste(_ sender: Any?) {
    pasteCount += 1
  }

  func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
    return allowsPaste && item.action == NSSelectorFromString("paste:")
  }
}

private final class ExplicitPasteTarget: NSObject {
  var pasteCount = 0

  @objc func paste(_ sender: Any?) {
    pasteCount += 1
  }
}

class RunnerTests: XCTestCase {

  private let pasteAction = NSSelectorFromString("paste:")

  private func makeWindow(firstResponder: NSView) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    window.contentView = content
    content.addSubview(firstResponder)
    XCTAssertTrue(window.makeFirstResponder(firstResponder))
    return window
  }

  private func menuItem(_ action: String) -> NSMenuItem {
    return NSMenuItem(
      title: action,
      action: NSSelectorFromString(action),
      keyEquivalent: ""
    )
  }

  private func isolatedPasteboard(_ value: String) -> NSPasteboard {
    let name = NSPasteboard.Name("P2WLAN.RunnerTests.\(UUID().uuidString)")
    let pasteboard = NSPasteboard(name: name)
    pasteboard.clearContents()
    pasteboard.setString(value, forType: .string)
    return pasteboard
  }

  func testPasteRouterRetargetsOnlyPasteMenuItem() {
    let mainMenu = NSMenu(title: "Main")
    let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    let editMenu = NSMenu(title: "Edit")
    let pasteItem = menuItem("paste:")
    editMenu.addItem(pasteItem)
    let untouchedSelectors = [
      "pasteAsPlainText:", "cut:", "copy:", "selectAll:", "delete:", "undo:", "redo:",
      "performFindPanelAction:",
    ]
    for selector in untouchedSelectors {
      editMenu.addItem(menuItem(selector))
    }
    editItem.submenu = editMenu
    mainMenu.addItem(editItem)
    let viewItem = NSMenuItem(
      title: "Enter Full Screen",
      action: #selector(NSWindow.toggleFullScreen(_:)),
      keyEquivalent: "f"
    )
    mainMenu.addItem(viewItem)

    let explicitTarget = ExplicitPasteTarget()
    let explicitPasteItem = menuItem("paste:")
    explicitPasteItem.target = explicitTarget
    editMenu.addItem(explicitPasteItem)

    let router = P2wlanPasteMenuRouter.install(on: mainMenu)
    XCTAssertNotNil(router)
    XCTAssertTrue(pasteItem.target === router)
    XCTAssertEqual(pasteItem.action, pasteAction)
    XCTAssertTrue(explicitPasteItem.target === explicitTarget)
    XCTAssertEqual(explicitPasteItem.action, pasteAction)
    for (index, selector) in untouchedSelectors.enumerated() {
      let item = editMenu.items[index + 1]
      XCTAssertNil(item.target, selector)
      XCTAssertEqual(NSStringFromSelector(item.action!), selector)
    }
    XCTAssertNil(viewItem.target)
  }

  func testPasteRouterInsertsFlutterPasteboardOncePerAction() {
    let input = PasteInputTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    let window = makeWindow(firstResponder: input)
    let pasteboard = isolatedPasteboard("login.example:8443")
    let router = P2wlanPasteMenuRouter(
      keyWindowProvider: { window },
      pasteboardProvider: { pasteboard },
      isFlutterTextInput: { $0 === input }
    )
    let pasteItem = menuItem("paste:")

    XCTAssertTrue(router.validateMenuItem(pasteItem))
    XCTAssertFalse(router.validateMenuItem(menuItem("pasteAsPlainText:")))
    XCTAssertFalse(router.validateMenuItem(menuItem("copy:")))

    router.paste(pasteItem)
    XCTAssertEqual(input.insertedStrings, ["login.example:8443"])
    XCTAssertEqual(input.insertedRanges, [NSRange(location: NSNotFound, length: 0)])

    router.paste(pasteItem)
    XCTAssertEqual(input.insertedStrings, ["login.example:8443", "login.example:8443"])
    XCTAssertEqual(input.insertedRanges.count, 2)
  }

  func testPasteRouterPreservesNoFocusAndNativeResponderBehavior() {
    let flutterInput = PasteInputTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    let pasteboard = isolatedPasteboard("payload")
    let pasteItem = menuItem("paste:")

    let plainView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    let noFocusWindow = makeWindow(firstResponder: plainView)
    let noFocusRouter = P2wlanPasteMenuRouter(
      keyWindowProvider: { noFocusWindow },
      pasteboardProvider: { pasteboard },
      isFlutterTextInput: { _ in false }
    )
    XCTAssertFalse(noFocusRouter.validateMenuItem(pasteItem))
    noFocusRouter.paste(pasteItem)
    XCTAssertTrue(flutterInput.insertedStrings.isEmpty)

    let nativeResponder = NativePasteResponder(
      frame: NSRect(x: 0, y: 0, width: 320, height: 200)
    )
    let nativeWindow = makeWindow(firstResponder: nativeResponder)
    let nativeRouter = P2wlanPasteMenuRouter(
      keyWindowProvider: { nativeWindow },
      pasteboardProvider: { pasteboard },
      isFlutterTextInput: { _ in false }
    )
    XCTAssertTrue(nativeRouter.validateMenuItem(pasteItem))
    nativeRouter.paste(pasteItem)
    XCTAssertEqual(nativeResponder.pasteCount, 1)
  }

  func testPasteRouterHonorsNativeValidationRejections() {
    let pasteboard = isolatedPasteboard("payload")
    let pasteItem = menuItem("paste:")

    let rejectingMenu = ValidatingNativePasteResponder(
      frame: NSRect(x: 0, y: 0, width: 320, height: 200),
      allowsPaste: false
    )
    let rejectingWindow = makeWindow(firstResponder: rejectingMenu)
    let rejectingRouter = P2wlanPasteMenuRouter(
      keyWindowProvider: { rejectingWindow },
      pasteboardProvider: { pasteboard },
      isFlutterTextInput: { _ in false }
    )
    XCTAssertFalse(rejectingRouter.validateMenuItem(pasteItem))
    rejectingRouter.paste(pasteItem)
    XCTAssertEqual(rejectingMenu.pasteCount, 0)

    rejectingMenu.allowsPaste = true
    XCTAssertTrue(rejectingRouter.validateMenuItem(pasteItem))
    rejectingRouter.paste(pasteItem)
    XCTAssertEqual(rejectingMenu.pasteCount, 1)

    let rejectingUI = UINativePasteResponder(
      frame: NSRect(x: 0, y: 0, width: 320, height: 200),
      allowsPaste: false
    )
    let rejectingUIWindow = makeWindow(firstResponder: rejectingUI)
    let rejectingUIRouter = P2wlanPasteMenuRouter(
      keyWindowProvider: { rejectingUIWindow },
      pasteboardProvider: { pasteboard },
      isFlutterTextInput: { _ in false }
    )
    XCTAssertFalse(rejectingUIRouter.validateMenuItem(pasteItem))
    rejectingUIRouter.paste(pasteItem)
    XCTAssertEqual(rejectingUI.pasteCount, 0)
  }
}
