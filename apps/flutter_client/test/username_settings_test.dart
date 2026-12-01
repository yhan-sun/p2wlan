import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/features/settings/username_settings.dart';

class _FakeUsernameControlApi extends ControlApi {
  final profilesByToken = <String, AccountProfile>{};
  String? nextSaveError;
  final calls = <String>[];

  @override
  Future<AccountProfile> accountProfile({
    required String controlServer,
    required String authToken,
    String? username,
  }) async {
    calls.add('$authToken:${username ?? '<load>'}');
    if (username != null) {
      final err = nextSaveError;
      if (err != null) {
        nextSaveError = null;
        throw ControlApiException(err, code: ControlApiErrorCode.validation);
      }
      final prev = profilesByToken[authToken];
      final updated = AccountProfile(
        email: prev?.email ?? '',
        username: username.trim(),
      );
      profilesByToken[authToken] = updated;
      return updated;
    }
    return profilesByToken[authToken] ??
        const AccountProfile(email: '', username: '');
  }
}

void main() {
  testWidgets(
    'UsernameSettings shows inline save error even when field is non-empty and resets cleanly on account change',
    (tester) async {
      final api = _FakeUsernameControlApi()
        ..profilesByToken['tok-a'] = const AccountProfile(
          email: 'alice@example.com',
          username: 'Alice',
        )
        ..profilesByToken['tok-b'] = const AccountProfile(
          email: 'bob@example.com',
          username: '',
        );

      Widget buildHost({
        required String token,
        required String email,
        required String username,
      }) => MaterialApp(
        home: AppStringsScope(
          strings: AppStrings.fromCode('en'),
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: UsernameSettings(
                server: 'https://control.example',
                token: token,
                email: email,
                username: username,
                controlApi: api,
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(
        buildHost(
          token: 'tok-a',
          email: 'alice@example.com',
          username: 'Alice',
        ),
      );
      await tester.pumpAndSettle();

      final field = find.byKey(const ValueKey('settings-username-field'));
      expect(tester.widget<TextField>(field).controller?.text, 'Alice');

      api.nextSaveError = 'Username already taken';
      await tester.enterText(field, 'TakenName');
      await tester.tap(find.byKey(const ValueKey('settings-username-action')));
      await tester.pumpAndSettle();

      expect(
        tester.widget<TextField>(field).decoration?.errorText,
        'Username already taken',
      );

      await tester.enterText(field, 'Alice2');
      await tester.pump();
      expect(tester.widget<TextField>(field).decoration?.errorText, isNull);

      await tester.pumpWidget(
        buildHost(token: 'tok-b', email: 'bob@example.com', username: ''),
      );
      await tester.pumpAndSettle();

      expect(tester.widget<TextField>(field).controller?.text, isEmpty);
      expect(tester.widget<TextField>(field).decoration?.errorText, isNull);
      expect(find.text('bob@example.com'), findsOneWidget);
      expect(api.calls, contains('tok-b:<load>'));
      expect(tester.takeException(), isNull);
    },
  );
}
