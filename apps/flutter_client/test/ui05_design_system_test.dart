import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/app/app_typography.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/shared/widgets/console_surface.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_icon.dart';

void main() {
  test('radius hierarchy and overlay shadows are semantic tokens', () {
    expect(AppTokens.radiusControl, 8);
    expect(AppTokens.radiusPanel, 10);
    expect(AppTokens.radiusOverlay, 12);
    expect(AppTokens.radiusChip, 4);
    expect(AppTokens.shadowMenu, isNotEmpty);
    expect(AppTokens.shadowDialog, isNotEmpty);
    expect(AppTokens.shadowOverlay, isNotEmpty);
    final light = AppTheme.lightTheme;
    final dialogShape = light.dialogTheme.shape! as RoundedRectangleBorder;
    expect(
      dialogShape.borderRadius,
      BorderRadius.circular(AppTokens.radiusOverlay),
    );
    final menuShape = light.popupMenuTheme.shape! as RoundedRectangleBorder;
    expect(
      menuShape.borderRadius,
      BorderRadius.circular(AppTokens.radiusPanel),
    );
    expect(light.dialogTheme.shadowColor, AppTokens.shadowDialog.first.color);
    expect(light.popupMenuTheme.shadowColor, AppTokens.shadowMenu.first.color);
    final select = File('lib/shared/widgets/app_select.dart')
        .readAsStringSync();
    expect(select, contains('AppTokens.shadowOverlay'));
    final hardcoded = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      if (source.contains('Radius.circular(12)') ||
          source.contains('borderRadius: 12')) {
        hardcoded.add(entity.path);
      }
    }
    expect(
      hardcoded,
      isEmpty,
      reason: 'use AppTokens.radiusOverlay: $hardcoded',
    );
  });

  testWidgets('semantic typography roles resolve in both themes', (
    tester,
  ) async {
    for (final dark in [false, true]) {
      late AppTypographySnapshot snapshot;
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('typography-$dark'),
          theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
          home: Builder(
            builder: (context) {
              snapshot = AppTypographySnapshot(
                title: AppTypography.sectionTitle(context),
                row: AppTypography.rowTitle(context),
                caption: AppTypography.caption(context),
                metric: AppTypography.metric(context, fontSize: 17),
                label: AppTypography.label(context),
                subtitle: AppTypography.pageSubtitle(context),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      final colors = dark ? P2WlanColors.dark : P2WlanColors.light;
      expect(snapshot.title.fontSize, 14);
      expect(snapshot.title.fontWeight, FontWeight.w600);
      expect(snapshot.title.color, colors.textPrimary);
      expect(snapshot.row.fontSize, 14);
      expect(snapshot.row.fontWeight, FontWeight.w600);
      expect(snapshot.row.color, colors.textPrimary);
      expect(snapshot.caption.color, colors.textMuted);
      expect(snapshot.caption.fontSize, 12);
      expect(snapshot.metric.fontSize, 17);
      expect(snapshot.metric.fontFeatures, AppTokens.tabularFontFeatures);
      expect(snapshot.metric.color, colors.textPrimary);
      expect(snapshot.label.color, colors.textSecondary);
      expect(snapshot.subtitle.color, colors.textSecondary);
    }
    for (final file in [
      'lib/shared/widgets/info_card.dart',
      'lib/shared/widgets/desktop_device_row.dart',
    ]) {
      expect(File(file).readAsStringSync(), contains('AppTypography.'));
    }
  });

  testWidgets(
    'ConsoleSurface owns console colors, radius and monospace style',
    (tester) async {
      for (final dark in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: Builder(
              builder: (context) => ConsoleSurface(
                key: const Key('console'),
                minHeight: 120,
                horizontalScroll: true,
                child: Text(
                  '{"ok":true}',
                  style: ConsoleSurface.textStyle(context),
                ),
              ),
            ),
          ),
        );
        final container = tester.widget<Container>(
          find.descendant(
            of: find.byKey(const Key('console')),
            matching: find.byType(Container),
          ),
        );
        final decoration = container.decoration! as BoxDecoration;
        final colors = dark ? P2WlanColors.dark : P2WlanColors.light;
        expect(decoration.color, colors.consoleSurface);
        expect((decoration.border! as Border).top.color, colors.consoleBorder);
        expect(
          decoration.borderRadius,
          BorderRadius.circular(AppTokens.radiusControl),
        );
        expect(find.byType(SingleChildScrollView), findsOneWidget);
        final text = tester.widget<Text>(find.text('{"ok":true}'));
        expect(text.style?.color, colors.consoleText);
        expect(text.style?.fontFamily, 'monospace');
        expect(text.style?.fontFeatures, AppTokens.tabularFontFeatures);
      }
      for (final file in [
        'lib/features/diagnostics/diagnostics/raw_json.dart',
        'lib/features/nodes/nodes/peer_detail.dart',
      ]) {
        final source = File(file).readAsStringSync();
        expect(source, contains('ConsoleSurface'));
        expect(
          source,
          isNot(contains('colors.consoleSurface')),
          reason:
              '$file should use ConsoleSurface instead of local console box',
        );
      }
    },
  );

  testWidgets('DesktopIcon index covers every packaged SVG and alias', (
    tester,
  ) async {
    final files = Directory('assets/desktop_icons')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.svg'))
        .map((file) => file.uri.pathSegments.last.replaceAll('.svg', ''))
        .toSet();
    final indexed = DesktopIcons.assetNames.values.toSet();
    final aliases = {'chevron-right-muted'};
    expect(
      indexed.union(aliases),
      files,
      reason:
          'every packaged icon must be indexed and indexed values must exist',
    );
    for (final entry in DesktopIcons.assetNames.entries) {
      final asset = DesktopIcons.assetFor(entry.key);
      expect(asset, entry.value);
      expect(File('assets/desktop_icons/$asset.svg').existsSync(), isTrue);
    }
    expect(DesktopIcons.assetFor('monitor', size: 23), 'monitor-local');
    expect(
      DesktopIcons.assetFor('chevron-right', size: 14),
      'chevron-right-muted',
    );
    expect(DesktopIcons.hasAsset('path-probing'), isTrue);
    expect(DesktopIcons.hasAsset('missing-icon'), isFalse);

    // Every literal DesktopIcon('literal') call site resolves in the index.
    final missing = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      final pattern = RegExp(r"DesktopIcon\(\s*'([^']+)'");
      for (final match in pattern.allMatches(source)) {
        final name = match.group(1)!;
        if (!DesktopIcons.hasAsset(name)) missing.add('${entity.path}: $name');
      }
    }
    expect(missing, isEmpty, reason: 'unindexed DesktopIcon names: $missing');

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: const Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              DesktopIcon('monitor', size: 23),
              DesktopIcon('chevron-right', size: 14),
              DesktopIcon('path-direct', size: 14),
            ],
          ),
        ),
      ),
    );
    final pictures = tester.widgetList<SvgPicture>(find.byType(SvgPicture));
    expect(pictures.length, 3);
    for (final picture in pictures) {
      expect(picture.excludeFromSemantics, isTrue);
    }
    expect(tester.takeException(), isNull);
  });
}

class AppTypographySnapshot {
  const AppTypographySnapshot({
    required this.title,
    required this.row,
    required this.caption,
    required this.metric,
    required this.label,
    required this.subtitle,
  });

  final TextStyle title;
  final TextStyle row;
  final TextStyle caption;
  final TextStyle metric;
  final TextStyle label;
  final TextStyle subtitle;
}
