import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';

const _window = Size(866, 575);
const _sidebarCrop = Rect.fromLTWH(0, 0, 181, 575);
const _frameInterval = Duration(milliseconds: 40);

String? _materialFontsDirectory() {
  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}/artifacts/material_fonts',
  ];
  for (final candidate in candidates) {
    if (Directory(candidate).existsSync()) return candidate;
  }
  return null;
}

Future<void> _loadFonts() async {
  Future<void> register(String family, List<File> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      if (file.existsSync()) {
        loader.addFont(
          file.readAsBytes().then(
            (bytes) => ByteData.sublistView(Uint8List.fromList(bytes)),
          ),
        );
      }
    }
    await loader.load();
  }

  final sdkRoboto = _materialFontsDirectory();
  if (sdkRoboto != null) {
    final roboto = [
      File('$sdkRoboto/Roboto-Regular.ttf'),
      File('$sdkRoboto/Roboto-Medium.ttf'),
      File('$sdkRoboto/Roboto-Bold.ttf'),
      File('$sdkRoboto/MaterialIcons-Regular.otf'),
    ];
    for (final family in const [
      'Roboto',
      'SF Pro Text',
      'Segoe UI',
      'Noto Sans',
    ]) {
      await register(family, roboto.take(3).toList());
    }
    await register('MaterialIcons', [roboto.last]);
  }
  final cjk = [
    File('test/fonts/NotoSansSC-Regular.ttf'),
    File('test/fonts/NotoSansSC-SemiBold.ttf'),
  ];
  for (final family in const [
    'Noto Sans SC',
    'Noto Sans TC',
    'Noto Sans JP',
    'Noto Sans KR',
    'Microsoft YaHei UI',
    'Microsoft JhengHei UI',
    'Yu Gothic UI',
    'Malgun Gothic',
    'Microsoft YaHei',
    'PingFang SC',
    'PingFang TC',
    'Hiragino Sans',
    'Apple SD Gothic Neo',
    'Noto Sans CJK SC',
    'Noto Sans CJK TC',
    'Noto Sans CJK JP',
    'Noto Sans CJK KR',
    'Source Han Sans SC',
    'Hiragino Sans GB',
    'WenQuanYi Micro Hei',
    'Arial',
    'sans-serif',
  ]) {
    await register(family, cjk);
  }
}

class _Status extends StatusStore {
  _Status(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableFreshnessTimer: false,
        enableEventPolling: false,
      );

  final _snapshot = DiagnosticsSnapshot.fromJson({
    'network_id': 'nav-evidence-network',
    'virtual_ip': '10.20.0.2',
    'health': {
      'status': 'healthy',
      'control_connected': true,
      'relay_connected': true,
    },
    'peers': [],
  });

  @override
  DateTime? get lastSuccessfulStatusAt => DateTime(2026, 12, 29, 15, 0);
  @override
  DiagnosticsSnapshot get snapshot => _snapshot;
  @override
  bool get daemonReachable => true;
  @override
  bool get healthReachable => true;
}

Future<(Directory, SettingsStore, _Status)> _fixture(
  WidgetTester tester,
) async {
  final directory = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('p2wlan-nav-evidence-'),
  ))!;
  final settings = SettingsStore(
    settingsFile: File('${directory.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await tester.runAsync(settings.load);
  await tester.runAsync(() => settings.updateLanguageCode('zh-Hans'));
  return (directory, settings, _Status(settings));
}

Future<ui.Image> _captureRoot(WidgetTester tester) async {
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  return (await tester.runAsync(() => layer.toImage(Offset.zero & view.size)))!;
}

Future<ui.Image> _cropSidebar(ui.Image source) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, _sidebarCrop);
  canvas.drawImageRect(
    source,
    _sidebarCrop,
    Offset.zero & _sidebarCrop.size,
    ui.Paint(),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(
    _sidebarCrop.width.round(),
    _sidebarCrop.height.round(),
  );
  picture.dispose();
  return image;
}

Future<void> _writePng(WidgetTester tester, ui.Image image, String path) async {
  final bytes = await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.png),
  );
  await tester.runAsync(() async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  });
}

void main() {
  final root = Platform.environment['P2WLAN_NAV_EVIDENCE_DIR']?.trim();
  if (root == null || root.isEmpty) {
    test(
      'navigation evidence capture is opt-in',
      () {},
      skip: 'set P2WLAN_NAV_EVIDENCE_DIR',
    );
    return;
  }
  setUpAll(_loadFonts);

  for (final dark in [false, true]) {
    testWidgets('capture ${dark ? 'dark' : 'light'} navigation frames', (
      tester,
    ) async {
      tester.view.physicalSize = _window;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final fixture = await _fixture(tester);
      final (directory, settings, status) = fixture;
      addTearDown(() {
        status.dispose();
        settings.dispose();
        try {
          directory.deleteSync(recursive: true);
        } catch (_) {}
      });
      final themeName = dark ? 'dark' : 'light';
      final theme = dark ? AppTheme.darkTheme : AppTheme.lightTheme;
      final frameDir = '$root/frames/$themeName';
      final screenDir = '$root/screenshots';
      await tester.runAsync(() async {
        await Directory(frameDir).create(recursive: true);
        await Directory(screenDir).create(recursive: true);
      });
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: AppStringsScope(
            strings: AppStrings.fromCode('zh-Hans'),
            child: P2WlanShell(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final homeItem = find.byKey(const ValueKey('sidebar-home'));
      final roomItem = find.byKey(const ValueKey('sidebar-interconnect'));
      final settingsItem = find.byKey(const ValueKey('sidebar-settings'));
      final timeline = <Map<String, Object?>>[];
      var frame = 0;

      Future<void> captureFull(String name) async {
        final image = await _captureRoot(tester);
        await _writePng(tester, image, '$screenDir/${themeName}_$name.png');
        image.dispose();
      }

      Future<void> captureFrame() async {
        final full = await _captureRoot(tester);
        final cropped = await _cropSidebar(full);
        full.dispose();
        await _writePng(
          tester,
          cropped,
          '$frameDir/${frame.toString().padLeft(3, '0')}.png',
        );
        cropped.dispose();
        frame++;
      }

      await captureFull('home_866x575');
      await captureFrame(); // frame 0 rest
      for (var i = 0; i < 2; i++) {
        await tester.pump(_frameInterval);
        await captureFrame(); // frames 1-2 rest
      }
      timeline.add({
        'event': 'home_selected_rest',
        'start_frame': 0,
        'end_frame': 2,
      });

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      await mouse.moveTo(tester.getCenter(homeItem));
      for (var i = 0; i < 4; i++) {
        await tester.pump(_frameInterval);
        await captureFrame(); // frames 3-6 selected hover enter
      }
      await captureFull('selected_hover_866x575');
      timeline.add({
        'event': 'selected_hover_enter',
        'start_frame': 3,
        'end_frame': 6,
      });

      await mouse.moveTo(const Offset(1, 1));
      for (var i = 0; i < 4; i++) {
        await tester.pump(_frameInterval);
        await captureFrame(); // frames 7-10 selected hover exit
      }
      await captureFull('selected_hover_out_866x575');
      timeline.add({
        'event': 'selected_hover_exit',
        'start_frame': 7,
        'end_frame': 10,
      });
      await mouse.removePointer();

      await tester.tap(roomItem);
      for (var i = 0; i < 7; i++) {
        await tester.pump(_frameInterval);
        await captureFrame(); // frames 11-17 home -> room
      }
      await captureFull('room_866x575');
      timeline.add({
        'event': 'home_to_room',
        'start_frame': 11,
        'end_frame': 17,
      });

      await tester.tap(homeItem);
      for (var i = 0; i < 3; i++) {
        await tester.pump(_frameInterval);
        await captureFrame(); // frames 18-20 room -> home in flight
      }
      await tester.tap(settingsItem);
      for (var i = 0; i < 8; i++) {
        await tester.pump(_frameInterval);
        await captureFrame(); // frames 21-28 redirect to settings
      }
      await captureFull('settings_866x575');
      timeline.add({
        'event': 'room_to_home_interrupted',
        'start_frame': 18,
        'end_frame': 20,
      });
      timeline.add({
        'event': 'redirect_to_settings',
        'start_frame': 21,
        'end_frame': 28,
      });

      final manifest = {
        'theme': themeName,
        'window_px': [866, 575],
        'sidebar_crop_px': [181, 575],
        'fps': 25,
        'frame_interval_ms': 40,
        'frame_count': frame,
        'frames': 'frames/$themeName/%03d.png',
        'screenshots': [
          '${themeName}_home_866x575.png',
          '${themeName}_selected_hover_866x575.png',
          '${themeName}_selected_hover_out_866x575.png',
          '${themeName}_room_866x575.png',
          '${themeName}_settings_866x575.png',
        ],
        'timeline': timeline,
      };
      await tester.runAsync(() async {
        await File(
          '$root/timeline_$themeName.json',
        ).writeAsString(const JsonEncoder.withIndent('  ').convert(manifest));
      });
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
      expect(frame, 29);
      expect(tester.takeException(), isNull);
    });
  }
}
