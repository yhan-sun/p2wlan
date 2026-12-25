import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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

Future<void> prepareUi06bScreenshotFonts() async {
  if (Platform.environment['P2WLAN_UI06B_SCREENSHOT_DIR']?.trim().isEmpty ??
      true) {
    return;
  }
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
    ];
    for (final family in const [
      'Roboto',
      'SF Pro Text',
      'Segoe UI',
      'Noto Sans',
    ]) {
      await register(family, roboto);
    }
    await register('MaterialIcons', [
      File('$sdkRoboto/MaterialIcons-Regular.otf'),
    ]);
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

/// Opt-in synthetic screenshot capture for UI-06B acceptance evidence.
/// Writes only when P2WLAN_UI06B_SCREENSHOT_DIR is set; normal tests skip IO.
Future<void> saveUi06bScreenshot(WidgetTester tester, String name) async {
  final directory = Platform.environment['P2WLAN_UI06B_SCREENSHOT_DIR'];
  if (directory == null || directory.trim().isEmpty) return;
  await tester.pump();
  final ratio = tester.view.devicePixelRatio;
  final size = Size(
    tester.view.physicalSize.width / ratio,
    tester.view.physicalSize.height / ratio,
  );
  final layer = tester.binding.renderViews.first.debugLayer as OffsetLayer;
  final image = await tester.runAsync(() => layer.toImage(Offset.zero & size));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  await tester.runAsync(() async {
    final file = File('${directory.trim()}${Platform.pathSeparator}$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  });
}
