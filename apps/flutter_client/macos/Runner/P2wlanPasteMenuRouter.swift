import Cocoa

/// Routes only the native Edit > Paste menu action to Flutter's active text
/// input. Other Edit menu items keep their original First Responder behavior.
///
/// `FlutterTextInputPlugin` inherits `NSTextView`, so the stock `paste:`
/// selector resolves to `NSTextView`'s hidden text storage instead of
/// Flutter's active text model. Keep the MainMenu.xib selector and shortcut
/// intact, retarget only its `paste:` item, and deliver the pasteboard string
/// through Flutter's official `NSTextInputClient` insertion path
/// (`insertText:replacementRange:`), which updates Flutter's text model once.
/// Non-Flutter responders keep their native responder-chain behavior.
final class P2wlanPasteMenuRouter: NSObject, NSMenuItemValidation {
  static let pasteSelector = NSSelectorFromString("paste:")

  private let keyWindowProvider: () -> NSWindow?
  private let pasteboardProvider: () -> NSPasteboard
  private let isFlutterTextInput: (NSResponder) -> Bool

  init(
    keyWindowProvider: @escaping () -> NSWindow? = { NSApp.keyWindow },
    pasteboardProvider: @escaping () -> NSPasteboard = { .general },
    isFlutterTextInput: @escaping (NSResponder) -> Bool = P2wlanPasteMenuRouter
      .defaultFlutterTextInputMatcher
  ) {
    self.keyWindowProvider = keyWindowProvider
    self.pasteboardProvider = pasteboardProvider
    self.isFlutterTextInput = isFlutterTextInput
    super.init()
  }

  @discardableResult
  static func install(
    on mainMenu: NSMenu?,
    keyWindowProvider: @escaping () -> NSWindow? = { NSApp.keyWindow },
    pasteboardProvider: @escaping () -> NSPasteboard = { .general },
    isFlutterTextInput: @escaping (NSResponder) -> Bool = P2wlanPasteMenuRouter
      .defaultFlutterTextInputMatcher
  ) -> P2wlanPasteMenuRouter? {
    guard let mainMenu else { return nil }
    let router = P2wlanPasteMenuRouter(
      keyWindowProvider: keyWindowProvider,
      pasteboardProvider: pasteboardProvider,
      isFlutterTextInput: isFlutterTextInput
    )
    router.retargetPasteItem(in: mainMenu)
    return router
  }

  static func defaultFlutterTextInputMatcher(_ responder: NSResponder) -> Bool {
    NSStringFromClass(type(of: responder)) == "FlutterTextInputPlugin"
  }

  private func retargetPasteItem(in menu: NSMenu) {
    for item in menu.items {
      // Only nil/First Responder paste items are routed. Preserve any
      // existing explicit target on a paste item.
      if item.action == Self.pasteSelector && item.target == nil {
        item.target = self
      }
      if let submenu = item.submenu {
        retargetPasteItem(in: submenu)
      }
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard menuItem.action == Self.pasteSelector else {
      return false
    }
    guard let window = keyWindowProvider(),
      let responder = window.firstResponder
    else {
      return false
    }
    if isFlutterTextInput(responder) {
      return true
    }
    guard let target = Self.nativeTarget(for: Self.pasteSelector, responder: responder) else {
      return false
    }
    return Self.validateNativeTarget(target, action: Self.pasteSelector, menuItem: menuItem)
  }

  @objc func paste(_ sender: Any?) {
    guard let window = keyWindowProvider(),
      let responder = window.firstResponder
    else {
      return
    }
    if isFlutterTextInput(responder) {
      guard let text = pasteboardProvider().string(forType: .string), !text.isEmpty,
        let input = responder as? NSTextInputClient
      else {
        return
      }
      input.insertText(
        text,
        replacementRange: NSRange(location: NSNotFound, length: 0)
      )
      return
    }
    guard let target = Self.nativeTarget(for: Self.pasteSelector, responder: responder) else {
      return
    }
    if let menuItem = sender as? NSMenuItem,
      !Self.validateNativeTarget(target, action: Self.pasteSelector, menuItem: menuItem)
    {
      return
    }
    _ = NSApp.sendAction(Self.pasteSelector, to: target, from: sender)
  }

  private static func validateNativeTarget(
    _ target: NSResponder,
    action: Selector,
    menuItem: NSMenuItem
  ) -> Bool {
    if target.responds(to: NSSelectorFromString("validateMenuItem:")),
      let validator = target as? NSMenuItemValidation
    {
      return validator.validateMenuItem(menuItem)
    }
    if target.responds(to: NSSelectorFromString("validateUserInterfaceItem:")),
      let validator = target as? NSUserInterfaceValidations
    {
      return validator.validateUserInterfaceItem(menuItem)
    }
    return target.responds(to: action)
  }

  private static func nativeTarget(
    for action: Selector,
    responder: NSResponder
  ) -> NSResponder? {
    var current: NSResponder? = responder
    while let candidate = current {
      if candidate.responds(to: action) {
        return candidate
      }
      current = candidate.nextResponder
    }
    return nil
  }
}
