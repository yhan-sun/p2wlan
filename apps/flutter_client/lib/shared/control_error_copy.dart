import '../app/app_strings.dart';
import '../core/api/control_api.dart';

/// Safe user-facing copy for support-log upload failures.
///
/// Maps the typed transport/HTTP reason first so raw exceptions (which may
/// include an endpoint origin) never reach the settings notice. Unknown
/// failures fall back to a generic retry message.
String localizeLogUploadError(AppStrings strings, Object error) {
  if (error is ControlApiException) {
    switch (error.code) {
      case ControlApiErrorCode.networkTls:
        return strings.loginErrorTlsBody;
      case ControlApiErrorCode.networkTimeout:
        return strings.loginErrorTimeoutBody;
      case ControlApiErrorCode.networkUnreachable:
      case ControlApiErrorCode.networkDns:
        return strings.loginErrorNetworkBody;
      case ControlApiErrorCode.authentication:
        return strings.runtimeLogUploadUnauthorized;
      case ControlApiErrorCode.permissionDenied:
        return strings.runtimeLogUploadForbidden;
      case ControlApiErrorCode.rateLimited:
        return strings.loginErrorRateLimitedBody;
      case ControlApiErrorCode.payloadTooLarge:
        return strings.runtimeLogUploadTooLarge;
      case ControlApiErrorCode.serverUnsupported:
        final localized = strings.localizeRuntimeError(error.message);
        return localized == error.message
            ? strings.runtimeControlUnsupported
            : localized;
      case ControlApiErrorCode.invalidResponse:
        final localized = strings.localizeRuntimeError(error.message);
        return localized == error.message
            ? strings.runtimeControlBadResponse
            : localized;
      case ControlApiErrorCode.requestFailed:
        final localized = strings.localizeRuntimeError(error.message);
        return localized == error.message
            ? strings.logsUploadFailed
            : localized;
      case ControlApiErrorCode.validation:
      case ControlApiErrorCode.accountExists:
      case ControlApiErrorCode.registrationFailed:
      case null:
        break;
    }
  }
  return strings.logsUploadFailed;
}
