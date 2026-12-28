import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/features/rooms/room_strings.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/rooms/room_join_dialog.dart';
import 'package:p2wlan_flutter_client/features/rooms/rooms_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/peer_path_indicator.dart';
import 'package:p2wlan_flutter_client/shared/widgets/status_badge.dart';

import 'ui06b_screenshot_helper.dart';

final _token =
    'a.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'member'})))}.b';
const _roomId = 'room-11111111111111111111111111111111';
const _joinedRoomId = 'room-22222222222222222222222222222222';
const _roomCode = '12345678';

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  testWidgets(
    'UI26 embedded real shell keeps selected room and expanded state across resize and navigation',
    (tester) async {
      final backend = _RoomBackend(
        rooms: {_roomId: _roomJson(_roomId, name: '研发协作房间')},
      );
      final handles = await _pumpShell(
        tester,
        backend: backend,
        size: const Size(1280, 900),
        language: 'zh-Hans',
      );
      await _openRooms(tester);
      final pageState = tester.state<RoomsPageState>(find.byType(RoomsPage));
      final rooms = tester.widget<RoomsPage>(find.byType(RoomsPage));
      expect(rooms.embedded, isTrue);
      expect(find.byType(AppBar), findsNothing);
      expect(find.text('房间'), findsWidgets);
      final card = find.byKey(const ValueKey('room-card-$_roomId'));
      expect(card, findsOneWidget);
      final connection = find.byKey(
        const ValueKey('room-card-connection-$_roomId'),
      );
      expect(connection, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.textContaining('已加入')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('本机未连接')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: connection, matching: find.text('连接本机')),
        findsOneWidget,
      );
      expect(tester.widget(connection), isA<FilledButton>());
      await saveUi06bScreenshot(tester, 'ui26-shell-rooms-list-light-zh');

      final clipboard = _installClipboard(tester);
      final copy = find.descendant(of: card, matching: find.byTooltip('复制房间号'));
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(clipboard.value, _roomCode);

      await tester.tap(card);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('room-detail-heading-$_roomId')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('desktop-page-heading')),
          matching: find.text('研发协作房间'),
        ),
        findsOneWidget,
        reason: 'the shell header carries the selected room title',
      );
      expect(
        find.text('研发协作房间'),
        findsOneWidget,
        reason: 'the embedded room detail must not repeat the room title',
      );
      expect(find.byKey(const ValueKey('rooms-detail-back')), findsOneWidget);
      final options = find.byKey(
        const ValueKey('room-connection-options-$_roomId'),
      );
      await tester.ensureVisible(options);
      await tester.tap(
        find.descendant(of: options, matching: find.text('连接与自动连接')),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: options, matching: find.text('房间网段')),
        findsOneWidget,
      );

      for (final size in const [Size(900, 720), Size(680, 500)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(
          tester.state<RoomsPageState>(find.byType(RoomsPage)),
          same(pageState),
        );
        expect(
          find.byKey(const ValueKey('room-detail-heading-$_roomId')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: options, matching: find.text('房间网段')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
      await saveUi06bScreenshot(tester, 'ui26-shell-room-detail-narrow-zh');
      tester.view.physicalSize = const Size(1280, 900);
      await tester.pumpAndSettle();
      expect(
        tester.state<RoomsPageState>(find.byType(RoomsPage)),
        same(pageState),
      );
      expect(
        find.byKey(const ValueKey('room-detail-heading-$_roomId')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('sidebar-devices')));
      await tester.pumpAndSettle();
      expect(find.byType(RoomsPage), findsNothing);
      await tester.tap(find.byKey(const Key('sidebar-interconnect')));
      await tester.pumpAndSettle();
      expect(
        tester.state<RoomsPageState>(find.byType(RoomsPage)),
        isNot(same(pageState)),
      );
      expect(
        find.byKey(const ValueKey('room-detail-heading-$_roomId')),
        findsOneWidget,
      );
      expect(find.text('研发协作房间'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      handles.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'UI26 account join, local connect, local disconnect and account leave keep distinct scopes in embedded shell',
    (tester) async {
      final backend = _RoomBackend();
      final handles = await _pumpShell(
        tester,
        backend: backend,
        size: const Size(1280, 900),
        language: 'zh-Hans',
      );
      await _openRooms(tester);
      expect(find.byKey(const ValueKey('room-empty')), findsOneWidget);
      // B desktop titlebar owns the room overview actions; the page omits the
      // extra inline row and there is exactly one visible join entry.
      final roomJoin = find.byKey(const Key('shell-rooms-join'));
      final roomCreate = find.byKey(const Key('shell-rooms-create'));
      expect(roomJoin, findsOneWidget);
      expect(roomCreate, findsOneWidget);
      expect(find.text('加入房间'), findsOneWidget);
      expect(find.text('创建房间'), findsOneWidget);
      expect(
        tester.getTopLeft(roomJoin).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('room-empty'))).dy,
        ),
      );
      await tester.tap(roomJoin);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byKey(const Key('room-join-scope-note')), findsOneWidget);
      expect(find.text('加入房间会将此账号加入成员名单；加入后请在本机点击“连接本机”建立连接。'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('房间号')), '87654321');
      await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password123');
      await tester.tap(find.widgetWithText(FilledButton, '确认'));
      await tester.pumpAndSettle();
      expect(
        backend.requests.where(
          (r) => r.method == 'POST' && r.path.endsWith('/join'),
        ),
        hasLength(1),
      );
      expect(find.textContaining('账号已加入房间'), findsOneWidget);
      expect(find.text('新加入的房间'), findsWidgets);
      expect(
        handles.runtimes.every((runtime) => runtime.startCalls == 0),
        isTrue,
      );

      // Return to the catalog if the successful join selected the new room.
      final back = find.byKey(const ValueKey('rooms-detail-back'));
      if (back.evaluate().isNotEmpty) {
        await tester.tap(back);
        await tester.pumpAndSettle();
      }
      final card = find.byKey(const ValueKey('room-card-$_joinedRoomId'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.textContaining('已加入')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('本机未连接')),
        findsOneWidget,
      );
      final connection = find.byKey(
        const ValueKey('room-card-connection-$_joinedRoomId'),
      );
      expect(
        find.descendant(of: connection, matching: find.text('连接本机')),
        findsOneWidget,
      );

      await tester.tap(connection);
      await tester.pumpAndSettle();
      int starts() =>
          handles.runtimes.fold(0, (sum, runtime) => sum + runtime.startCalls);
      int stops() =>
          handles.runtimes.fold(0, (sum, runtime) => sum + runtime.stopCalls);
      expect(starts(), 1);
      expect(find.textContaining('已连接本机，其他设备和房间保持运行'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('room-card-connection-$_joinedRoomId')),
          matching: find.text('断开本机'),
        ),
        findsOneWidget,
      );
      expect(backend.requests.where((r) => r.path.endsWith('/leave')), isEmpty);

      await tester.tap(
        find.byKey(const ValueKey('room-card-connection-$_joinedRoomId')),
      );
      await tester.pumpAndSettle();
      expect(stops(), 1);
      expect(find.textContaining('已断开本机，其他设备和房间保持运行'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('room-card-$_joinedRoomId')),
        findsOneWidget,
      );
      expect(backend.requests.where((r) => r.path.endsWith('/leave')), isEmpty);

      // Reconnect locally, then leave the account-level room: the leave must
      // stop this device's runtime and submit the account-scoped leave.
      await tester.tap(
        find.byKey(const ValueKey('room-card-connection-$_joinedRoomId')),
      );
      await tester.pumpAndSettle();
      expect(starts(), 2);
      Focus.of(
        tester.element(
          find
              .descendant(
                of: find.byKey(const ValueKey('room-card-$_joinedRoomId')),
                matching: find.byType(AnimatedContainer),
              )
              .first,
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final roomDevice = find.byKey(const ValueKey('room-device-device-1'));
      expect(roomDevice, findsOneWidget);
      final pathIndicator = find.descendant(
        of: roomDevice,
        matching: find.byType(PeerPathIndicator),
      );
      expect(pathIndicator, findsOneWidget);
      expect(
        tester.widget<PeerPathIndicator>(pathIndicator).kind,
        PeerPathKind.direct,
      );
      final sharedDirect = AppStrings.fromCode('zh-Hans').p2pDirectLabel;
      expect(
        find.descendant(of: roomDevice, matching: find.text(sharedDirect)),
        findsOneWidget,
      );
      final semantics = tester.ensureSemantics();
      expect(
        find.descendant(
          of: roomDevice,
          matching: find.byType(PeerPathIndicator),
        ),
        findsOneWidget,
      );
      final pathNode = tester.getSemantics(pathIndicator);
      expect(
        RegExp(RegExp.escape(sharedDirect)).allMatches(pathNode.label).length,
        1,
        reason:
            'room device path must be announced once inside the row semantics',
      );
      expect(find.bySemanticsLabel(RegExp(sharedDirect)), findsOneWidget);
      semantics.dispose();
      await tester.tap(find.byKey(const ValueKey('room-tab-manage')));
      await tester.pumpAndSettle();
      final leave = find.byKey(const ValueKey('room-leave-$_joinedRoomId'));
      await tester.ensureVisible(leave);
      await tester.pumpAndSettle();
      await tester.tap(leave);
      await tester.pumpAndSettle();
      expect(find.text('退出房间'), findsWidgets);
      expect(find.textContaining('此账号的所有设备都会退出该房间'), findsOneWidget);
      expect(find.textContaining('只想让当前设备下线，请使用“断开本机”'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(backend.requests.where((r) => r.path.endsWith('/leave')), isEmpty);
      expect(backend.rooms.containsKey(_joinedRoomId), isTrue);
      expect(
        find.byKey(const ValueKey('room-detail-heading-$_joinedRoomId')),
        findsOneWidget,
      );

      await tester.ensureVisible(leave);
      await tester.pumpAndSettle();
      await tester.tap(leave);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确认'));
      await tester.pumpAndSettle();
      expect(
        backend.requests.where(
          (r) => r.method == 'POST' && r.path.endsWith('/leave'),
        ),
        hasLength(1),
      );
      expect(stops(), 2);
      expect(find.textContaining('已退出房间'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('room-card-$_joinedRoomId')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      handles.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'UI26 small-window long room names, local IP copy and keyboard return stay usable in embedded shell',
    (tester) async {
      const longRoomName = '研发协作房间-跨区域团队联合调试与长期联机测试超长名称-2026-12-26-发布网络';
      final backend = _RoomBackend(
        rooms: {_roomId: _roomJson(_roomId, name: longRoomName)},
      );
      final handles = await _pumpShell(
        tester,
        backend: backend,
        size: const Size(900, 700),
        language: 'en-US',
        dark: true,
      );
      await _openRooms(tester);
      final card = find.byKey(const ValueKey('room-card-$_roomId'));
      expect(find.text(longRoomName), findsOneWidget);
      final longName = tester.widget<Text>(find.text(longRoomName));
      expect(longName.overflow, TextOverflow.ellipsis);
      expect(longName.maxLines, 2);
      const disconnectedLabel = 'This device is disconnected';
      final status = find.descendant(
        of: card,
        matching: find.text(disconnectedLabel),
      );
      expect(status, findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(status).didExceedMaxLines,
        isFalse,
        reason: 'the English local connection status must stay complete',
      );
      final statusBadge = find.descendant(
        of: card,
        matching: find.byType(StatusBadge),
      );
      final semantics = tester.ensureSemantics();
      try {
        final statusSemantics = tester.getSemantics(statusBadge).label;
        expect(
          RegExp(RegExp.escape(disconnectedLabel))
              .allMatches(statusSemantics)
              .length,
          1,
        );
      } finally {
        semantics.dispose();
      }
      final connection = find.byKey(
        const ValueKey('room-card-connection-$_roomId'),
      );
      expect(
        find.descendant(
          of: connection,
          matching: find.text('Connect this device'),
        ),
        findsOneWidget,
      );
      expect(backend.requests.where((r) => r.method == 'POST'), isEmpty);
      expect(handles.runtimes.every((r) => r.startCalls == 0), isTrue);
      expect(tester.takeException(), isNull);
      await saveUi06bScreenshot(tester, 'ui26-shell-rooms-long-name-dark-en');

      final copy = find.descendant(
        of: card,
        matching: find.byTooltip('Copy room code'),
      );
      expect(copy, findsOneWidget);
      final clipboard = _installClipboard(tester);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(clipboard.value, _roomCode);

      Focus.of(
        tester.element(
          find
              .descendant(of: card, matching: find.byType(AnimatedContainer))
              .first,
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('room-detail-heading-$_roomId')),
        findsOneWidget,
      );
      final device = find.byKey(const ValueKey('room-device-device-1'));
      expect(device, findsOneWidget);
      final ipCopy = find.descendant(
        of: device,
        matching: find.byTooltip('Copy IP'),
      );
      await tester.tap(ipCopy);
      await tester.pumpAndSettle();
      expect(clipboard.value, '10.21.1.3');

      final back = find.byKey(const ValueKey('rooms-detail-back'));
      Focus.of(
        tester.element(find.descendant(of: back, matching: find.byType(Text))),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('room-card-$_roomId')), findsOneWidget);
      expect(find.byKey(const ValueKey('rooms-detail-back')), findsNothing);

      final state = tester.state<RoomsPageState>(find.byType(RoomsPage));
      tester.view.physicalSize = const Size(680, 500);
      await tester.pumpAndSettle();
      expect(tester.state<RoomsPageState>(find.byType(RoomsPage)), same(state));
      expect(find.byKey(const ValueKey('room-card-$_roomId')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      handles.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'UI26 room connection status stays complete across languages narrow windows and 200 percent text',
    (tester) async {
      final statusLabels = {
        'en-US': 'This device is disconnected',
        'zh-Hans': '本机未连接',
        'zh-Hant': '本機未連線',
        'ja-JP': 'このデバイスは未接続です',
        'ko-KR': '이 기기 연결 끊김',
      };
      final targets = [
        (const Size(900, 700), 1.0),
        (const Size(680, 500), 1.0),
        (const Size(900, 700), 2.0),
        (const Size(680, 500), 2.0),
      ];
      for (final entry in statusLabels.entries) {
        final language = entry.key;
        for (final (size, textScale) in targets) {
          final reason =
              '$language ${size.width.toInt()}x${size.height.toInt()} @$textScale';
          final backend = _RoomBackend(
            rooms: {
              _roomId: _roomJson(
                _roomId,
                name: '跨区域联合调试与长期联机测试超长房间名称-$language-2026-12-27',
              ),
            },
          );
          final handles = await _pumpShell(
            tester,
            backend: backend,
            size: const Size(900, 700),
            language: language,
            dark: true,
            textScale: textScale,
          );
          await _openRooms(tester);
          if (size != const Size(900, 700)) {
            tester.view.physicalSize = size;
            await tester.pumpAndSettle();
          }
          final card = find.byKey(const ValueKey('room-card-$_roomId'));
          if (card.evaluate().isEmpty) {
            await tester.scrollUntilVisible(
              card,
              200,
              scrollable: find
                  .descendant(
                    of: find.byType(RoomsPage),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            await tester.pumpAndSettle();
          }
          expect(card, findsOneWidget, reason: '$reason card');
          final status = find.descendant(
            of: card,
            matching: find.text(entry.value),
          );
          expect(status, findsOneWidget, reason: '$reason status text');
          expect(
            tester.renderObject<RenderParagraph>(status).didExceedMaxLines,
            isFalse,
            reason: '$reason status must not be ellipsized',
          );
          final badge = find.descendant(
            of: card,
            matching: find.byType(StatusBadge),
          );
          expect(badge, findsOneWidget, reason: '$reason badge');
          final semantics = tester.ensureSemantics();
          try {
            final label = tester.getSemantics(badge).label;
            expect(
              RegExp(RegExp.escape(entry.value)).allMatches(label).length,
              1,
              reason: '$reason full status semantics once',
            );
          } finally {
            semantics.dispose();
          }
          final connection = find.byKey(
            const ValueKey('room-card-connection-$_roomId'),
          );
          expect(
            find.descendant(
              of: connection,
              matching: find.text(RoomStrings.fromCode(language).text('连接本机')),
            ),
            findsOneWidget,
            reason: '$reason disconnected state keeps the connect action',
          );
          expect(
            backend.requests.where((r) => r.method == 'POST'),
            isEmpty,
            reason: '$reason render must not mutate room membership',
          );
          expect(
            handles.runtimes.every((runtime) => runtime.startCalls == 0),
            isTrue,
            reason: '$reason disconnected state must not start a runtime',
          );
          expect(tester.takeException(), isNull, reason: '$reason overflow');
          await tester.pumpWidget(const SizedBox.shrink());
          handles.dispose();
        }
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'UI26 account-join scope note remains readable at narrow 200 percent text',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final strings = RoomStrings.fromCode('en');
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => RoomJoinDialog(
                      server: 'https://control.example',
                      languageCode: 'en',
                      isCurrent: () => true,
                      onJoin: (_) async => null,
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('room-join-scope-note')), findsOneWidget);
      expect(
        find.text(strings.text('加入房间会将此账号加入成员名单；加入后请在本机点击“连接本机”建立连接。')),
        findsOneWidget,
      );
      expect(
        FocusScope.of(tester.element(find.byKey(const ValueKey('房间号'))))
            .hasFocus,
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await saveUi06bScreenshot(tester, 'ui26-join-scope-narrow-200-en');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}

Map<String, dynamic> _roomJson(
  String id, {
  required String name,
  String role = 'member',
  String code = _roomCode,
  String cidr = '10.21.1.0/24',
}) => {
  'id': id,
  'room_code': code,
  'name': name,
  'cidr': cidr,
  'owner_id': 'owner',
  'owner_username': 'Owner',
  'role': role,
  'join_locked': false,
  'member_count': 2,
  'online_member_count': 1,
};

class _Req {
  _Req(this.method, this.path, this.body);
  final String method;
  final String path;
  final String body;
}

class _RoomBackend {
  _RoomBackend({Map<String, Map<String, dynamic>>? rooms})
    : rooms = {...?rooms};
  final Map<String, Map<String, dynamic>> rooms;
  final requests = <_Req>[];

  Map<String, dynamic> response(String method, String path, String body) {
    requests.add(_Req(method, path, body));
    if (method == 'GET' && path == '/api/v1/rooms') {
      return {
        'room_protocol_version': 1,
        'user_id': 'member',
        'rooms': rooms.values.toList(),
      };
    }
    if (method == 'POST' && path == '/api/v1/rooms/join') {
      final payload = body.isEmpty
          ? const <String, dynamic>{}
          : jsonDecode(body) as Map<String, dynamic>;
      final code = payload['room_code'] as String? ?? _roomCode;
      final room = _roomJson(
        _joinedRoomId,
        name: '新加入的房间',
        code: code,
        cidr: '10.21.2.0/24',
      );
      rooms[_joinedRoomId] = room;
      return {'room': room};
    }
    final parts = path.split('/');
    final roomIndex = parts.indexOf('rooms') + 1;
    if (method == 'GET' &&
        roomIndex > 0 &&
        roomIndex < parts.length &&
        rooms.containsKey(parts[roomIndex])) {
      final id = parts[roomIndex];
      if (parts.length > roomIndex + 1 && parts.last == 'invites') {
        return {'invites': []};
      }
      final room = rooms[id]!;
      return {
        'room': room,
        'device_approval_required': false,
        'device_access': [],
        'members': [
          {'user_id': 'owner', 'role': 'owner', 'username': 'Owner'},
          {'user_id': 'member', 'role': 'member', 'username': 'Member'},
        ],
        'devices': [
          {
            'id': 'device-1',
            'user_id': 'owner',
            'device_name': '好友电脑',
            'virtual_ip': '10.21.1.3',
            'online': true,
          },
        ],
        'banned_user_ids': [],
      };
    }
    if (method == 'POST' &&
        roomIndex > 0 &&
        roomIndex + 1 < parts.length &&
        parts[roomIndex + 1] == 'leave') {
      rooms.remove(parts[roomIndex]);
      return {'success': true};
    }
    return {'error_code': 'room_invalid'};
  }
}

class _FakeRoomRequest implements HttpClientRequest {
  _FakeRoomRequest(this.method, this.path, this.backend);
  @override
  final String method;
  final String path;
  final _RoomBackend backend;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = _FakeRoomHeaders();
  String _body = '';
  @override
  void write(Object? value) => _body += '$value';
  @override
  Future<HttpClientResponse> close() async =>
      _FakeRoomResponse(backend.response(method, path, _body));
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRoomHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRoomResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeRoomResponse(this.body);
  final Map<String, dynamic> body;
  @override
  int get statusCode => HttpStatus.ok;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(jsonEncode(body))).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRoomClient implements HttpClient {
  _FakeRoomClient(this.backend);
  final _RoomBackend backend;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) async {
    if (!uri.path.startsWith('/api/v1/rooms')) {
      throw StateError('Unexpected room URL: $method $uri');
    }
    return _FakeRoomRequest(method, uri.path, backend);
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRoomOverrides extends HttpOverrides {
  _FakeRoomOverrides(this.backend);
  final _RoomBackend backend;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _FakeRoomClient(backend);
}

class _ShellDiagnostics extends DiagnosticsApi {
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => false;
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      throw const DiagnosticsApiException('fixture offline');
  @override
  void close() {}
}

class _ShellDaemon extends DaemonController {
  _ShellDaemon(DiagnosticsApi api) : super(diagnosticsApi: api);
  @override
  Future<Map<String, String>?> roomDeviceIdentity(AppSettings settings) async =>
      null;
  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async =>
      const DaemonCommandResult(ok: true, message: '', graceful: true);
}

class _ShellRuntime implements RoomRuntime {
  _ShellRuntime(this.plan)
    : _snapshot = _roomSnapshot(plan.room.id, plan.room.cidr);
  final ParallelRoomPlan plan;
  final DiagnosticsSnapshot _snapshot;
  int startCalls = 0;
  int stopCalls = 0;
  @override
  Future<bool> exists() async => false;
  @override
  Future<DaemonCommandResult> start() async {
    startCalls++;
    return const DaemonCommandResult(ok: true, message: '');
  }

  @override
  Future<DaemonCommandResult> stop() async {
    stopCalls++;
    return const DaemonCommandResult(ok: true, message: '');
  }

  @override
  Future<DiagnosticsSnapshot> status() async => _snapshot;
  @override
  void close() {}
}

DiagnosticsSnapshot _roomSnapshot(String roomId, String cidr) {
  final prefix = cidr.split('.').take(3).join('.');
  return DiagnosticsSnapshot.fromJson({
    'network_id': roomId,
    'node_id': 'local',
    'virtual_ip': '$prefix.2',
    'revision': 8,
    'captured_revision': 8,
    'peers': [
      {
        'node_id': 'device-1',
        'device_name': '好友电脑',
        'virtual_ip': '10.21.1.3',
        'online': true,
        'state': 'direct',
        'active_path': 'direct',
        'direct': {'latency_ms': 18, 'last_success_age_ms': 0},
      },
    ],
  });
}

class _ShellHandles {
  _ShellHandles(this.directory, this.settings, this.status, this.runtimes);
  final Directory directory;
  final SettingsStore settings;
  final StatusStore status;
  final List<_ShellRuntime> runtimes;
  void dispose() {
    status.dispose();
    settings.dispose();
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  }
}

Future<_ShellHandles> _pumpShell(
  WidgetTester tester, {
  required _RoomBackend backend,
  required Size size,
  required String language,
  bool dark = false,
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final handles = (await tester.runAsync(() async {
    final dir = await Directory.systemTemp.createTemp('p2wlan-ui-d-rooms-');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => language,
    );
    await settings.load();
    await settings.updateSettings(
      AppSettings(
        controlServer: 'https://control.example',
        authToken: _token,
        onboardingCompleted: true,
        deviceName: '本机电脑',
        languageCode: language,
        networkId: defaultNetworkId,
        overlayCidr: defaultOverlayCidr,
      ),
    );
    final runtimes = <_ShellRuntime>[];
    final parallel = ParallelRooms(
      readSettings: () => settings.settings,
      supported: true,
      refreshInterval: Duration.zero,
      runtimeFactory: (plan) {
        final runtime = _ShellRuntime(plan);
        runtimes.add(runtime);
        return runtime;
      },
    );
    final diagnostics = _ShellDiagnostics();
    final status = StatusStore(
      settingsStore: settings,
      diagnosticsApi: diagnostics,
      daemonController: _ShellDaemon(diagnostics),
      parallelRooms: parallel,
      enableFreshnessTimer: false,
      enableEventPolling: false,
      autoRefreshInterval: const Duration(minutes: 5),
    );
    return _ShellHandles(dir, settings, status, runtimes);
  }))!;
  final previousHttp = HttpOverrides.current;
  HttpOverrides.global = _FakeRoomOverrides(backend);
  addTearDown(() {
    HttpOverrides.global = previousHttp;
  });
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: (dark ? AppTheme.darkTheme : AppTheme.lightTheme).copyWith(
        platform: TargetPlatform.macOS,
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: true,
        ),
        child: AppStringsScope(
          strings: AppStrings.fromCode(language),
          child: child!,
        ),
      ),
      home: P2WlanShell(
        settingsStore: handles.settings,
        statusStore: handles.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return handles;
}

Future<void> _openRooms(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('sidebar-interconnect')));
  await tester.pumpAndSettle();
}

class _Clipboard {
  String? value;
}

_Clipboard _installClipboard(WidgetTester tester) {
  final clipboard = _Clipboard();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      clipboard.value = (call.arguments as Map)['text'] as String?;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return clipboard;
}
