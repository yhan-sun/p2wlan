import Foundation
import Security

struct LiteTrayCodeIdentity: Equatable {
  let identifier: String
  let teamIdentifier: String
  let isAdhoc: Bool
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
          mainIdentity.isAdhoc == helperIdentity.isAdhoc
    else { return .failure(.identityMismatch) }
    if !mainIdentity.isAdhoc {
      guard !mainIdentity.teamIdentifier.isEmpty,
            mainIdentity.teamIdentifier == helperIdentity.teamIdentifier
      else { return .failure(.identityMismatch) }
    }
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
    guard SecCodeCopySigningInformation(code, flags, &infoCF) == errSecSuccess,
          let info = infoCF as? [String: Any]
    else { return nil }
    guard let identifier = info[kSecCodeInfoIdentifier as String] as? String,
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
