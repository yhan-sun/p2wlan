import Foundation
import Security

struct LiteTrayCodeIdentity: Equatable {
  let identifier: String
  let teamIdentifier: String
  let isAdhoc: Bool

  func matchesSigningAuthority(_ other: LiteTrayCodeIdentity) -> Bool {
    if isAdhoc != other.isAdhoc { return false }
    if isAdhoc { return true }
    return !teamIdentifier.isEmpty && teamIdentifier == other.teamIdentifier
  }
}

enum LiteTrayValidator {
  /// Validates the fixed nested helper layout and both static code
  /// signatures. The main app signature seals the nested helper; both must be
  /// valid, have fixed identifiers, and share the same signing authority.
  static func validate(
    mainAppURL: URL = Bundle.main.bundleURL,
    helperAppURL: URL? = nil
  ) -> Result<LiteTrayLayout, LiteTrayHandoffError> {
    let mainResolved = mainAppURL.standardizedFileURL.resolvingSymlinksInPath()
    guard let layout = LiteTrayLayout.fromMainApp(mainResolved) else {
      return .failure(.helperMissing)
    }
    if let helperAppURL {
      let expected = layout.helperAppURL.standardizedFileURL.resolvingSymlinksInPath()
      let actual = helperAppURL.standardizedFileURL.resolvingSymlinksInPath()
      guard actual.path == expected.path else { return .failure(.invalidLayout) }
    }
    guard let mainIdentity = staticCodeIdentity(
      at: mainResolved,
      expectedIdentifier: LiteTrayContract.mainBundleIdentifier
    ) else {
      return .failure(.invalidSignature)
    }
    guard let helperIdentity = staticCodeIdentity(
      at: layout.helperAppURL,
      expectedIdentifier: LiteTrayContract.helperBundleIdentifier
    ) else {
      return .failure(.invalidSignature)
    }
    guard mainIdentity.identifier == LiteTrayContract.mainBundleIdentifier,
          helperIdentity.identifier == LiteTrayContract.helperBundleIdentifier,
          mainIdentity.matchesSigningAuthority(helperIdentity)
    else { return .failure(.identityMismatch) }
    // A valid app signature must also seal the nested helper. This catches a
    // helper that was replaced after the outer app was signed.
    guard staticCodeIsValid(mainResolved, nested: true) else {
      return .failure(.invalidSignature)
    }
    return .success(layout)
  }

  static func staticCodeIdentity(
    at url: URL,
    expectedIdentifier: String
  ) -> LiteTrayCodeIdentity? {
    let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
    guard staticCodeIsValid(resolved, nested: false) else { return nil }
    var staticCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(resolved as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
          let code = staticCode
    else { return nil }
    var infoCF: CFDictionary?
    let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
    guard SecCodeCopySigningInformation(code, flags, &infoCF) == errSecSuccess
    else { return nil }
    return signingIdentity(
      info: infoCF,
      expectedIdentifier: expectedIdentifier
    )
  }

  static func currentProcessIdentity(
    expectedIdentifier: String
  ) -> LiteTrayCodeIdentity? {
    var code: SecCode?
    guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess,
          let code
    else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess,
          let staticCode
    else { return nil }
    var infoCF: CFDictionary?
    let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
    guard SecCodeCopySigningInformation(staticCode, flags, &infoCF) == errSecSuccess
    else { return nil }
    return signingIdentity(
      info: infoCF,
      expectedIdentifier: expectedIdentifier
    )
  }

  private static func signingIdentity(
    info infoCF: CFDictionary?,
    expectedIdentifier: String
  ) -> LiteTrayCodeIdentity? {
    guard let info = infoCF as? [String: Any],
          let identifier = info[kSecCodeInfoIdentifier as String] as? String,
          identifier == expectedIdentifier
    else { return nil }
    let team = info[kSecCodeInfoTeamIdentifier as String] as? String ?? ""
    let flagsNumber = info[kSecCodeInfoFlags as String] as? NSNumber
    let codeFlags = flagsNumber?.uint32Value ?? 0
    // CS_ADHOC is 0x2 in Security/CSCommon.h.
    let isAdhoc = (codeFlags & 0x2) != 0
    return LiteTrayCodeIdentity(
      identifier: identifier,
      teamIdentifier: team,
      isAdhoc: isAdhoc
    )
  }

  /// Validate a running/reopened main app against the fixed layout and against
  /// the signing authority of the helper that is observing it. This is used to
  /// decide whether the helper should relinquish its own menu bar item; it is
  /// never used to kill or modify another process.
  static func verifiedMainAppLayout(
    at mainAppURL: URL,
    matching helperIdentity: LiteTrayCodeIdentity
  ) -> LiteTrayLayout? {
    guard case .success(let layout) = validate(mainAppURL: mainAppURL) else {
      return nil
    }
    guard let mainIdentity = staticCodeIdentity(
            at: layout.mainAppURL,
            expectedIdentifier: LiteTrayContract.mainBundleIdentifier
          ),
          let nestedHelperIdentity = staticCodeIdentity(
            at: layout.helperAppURL,
            expectedIdentifier: LiteTrayContract.helperBundleIdentifier
          ),
          mainIdentity.matchesSigningAuthority(nestedHelperIdentity),
          nestedHelperIdentity.matchesSigningAuthority(helperIdentity)
    else { return nil }
    return layout
  }

  private static func staticCodeIsValid(_ url: URL, nested: Bool) -> Bool {
    var staticCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
          let code = staticCode
    else { return false }
    var flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
    if nested {
      flags = SecCSFlags(rawValue: flags.rawValue | kSecCSCheckNestedCode)
    }
    return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
  }
}
