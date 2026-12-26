import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/shared/widgets/peer_path_indicator.dart';

PeerSnapshot _peer({
  required bool online,
  required String state,
  String? activePath,
  bool relayConfirmed = false,
  Map<String, dynamic>? selection,
}) => PeerSnapshot.fromJson({
  'node_id': 'path-peer',
  'device_name': 'Path peer',
  'virtual_ip': '10.20.0.11',
  'online': online,
  'state': state,
  'active_path': activePath,
  'direct': {'last_success_age_ms': 0, 'latency_ms': 12},
  'relay': {
    'last_success_age_ms': relayConfirmed ? 0 : null,
    'latency_ms': relayConfirmed ? 34 : null,
  },
  'current_path_selection': ?selection,
  if (relayConfirmed) 'relay_confirmed_endpoint': 'relay.example:443',
  if (relayConfirmed) 'relay_confirmed_generation': 3,
});

Widget _host({
  required Widget child,
  bool dark = false,
  String language = 'en',
  double textScale = 1,
  double width = 320,
}) => MaterialApp(
  theme: (dark ? AppTheme.darkTheme : AppTheme.lightTheme).copyWith(
    platform: TargetPlatform.macOS,
  ),
  home: AppStringsScope(
    strings: AppStrings.fromCode(language),
    child: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 400),
          textScaler: TextScaler.linear(textScale),
        ),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  ),
);

void main() {
  test('snapshot facts map to distinct path kinds without inference', () {
    expect(
      peerPathKind(_peer(online: true, state: 'direct', activePath: 'direct')),
      PeerPathKind.direct,
    );
    expect(
      peerPathKind(
        _peer(
          online: true,
          state: 'relay',
          activePath: 'relay',
          relayConfirmed: true,
        ),
      ),
      PeerPathKind.relay,
    );
    expect(
      peerPathKind(_peer(online: true, state: 'idle', activePath: null)),
      PeerPathKind.pending,
    );
    expect(
      peerPathKind(_peer(online: true, state: 'unknown', activePath: null)),
      PeerPathKind.unknown,
    );
    expect(
      peerPathKind(_peer(online: false, state: 'closed', activePath: null)),
      PeerPathKind.offline,
    );
    expect(
      peerPathKind(
        _peer(online: true, state: 'direct', activePath: 'direct'),
        current: false,
      ),
      PeerPathKind.stale,
    );
    // Explicit daemon probe states are probing.
    for (final state in [
      'probing',
      'hole_punching',
      'connecting',
      'fallback_to_relay',
    ]) {
      expect(
        peerPathKind(_peer(online: true, state: state, activePath: null)),
        PeerPathKind.probing,
        reason: state,
      );
    }
    expect(
      peerPathKind(
        _peer(
          online: true,
          state: 'idle',
          activePath: null,
          selection: {'path': 'direct', 'direct_confirmed': false},
        ),
      ),
      PeerPathKind.probing,
    );
    // Unverified selections and unconfirmed relay states are unconfirmed
    // (pending), never promoted or inferred as an active probe.
    final selected = _peer(
      online: true,
      state: 'idle',
      activePath: null,
      selection: {'path': 'direct', 'direct_confirmed': true},
    );
    expect(selected.path, 'direct');
    expect(selected.isDirectVerified, isFalse);
    expect(peerPathKind(selected), PeerPathKind.pending);
    expect(
      peerPathKind(_peer(online: true, state: 'idle', activePath: 'direct')),
      PeerPathKind.pending,
    );
    expect(
      peerPathKind(_peer(online: true, state: 'relay', activePath: 'relay')),
      PeerPathKind.pending,
    );
    expect(
      peerPathKind(_peer(online: true, state: 'direct', activePath: null)),
      PeerPathKind.pending,
    );
  });

  test('localized labels exist in all five languages', () {
    for (final language in ['en', 'zh-Hans', 'zh-Hant', 'ja', 'ko']) {
      final strings = AppStrings.fromCode(language);
      expect(
        peerPathLabel(strings, PeerPathKind.direct),
        strings.p2pDirectLabel,
      );
      expect(
        peerPathLabel(strings, PeerPathKind.relay),
        strings.relayChipLabel,
      );
      expect(
        peerPathLabel(strings, PeerPathKind.pending),
        strings.pathPendingLabel,
      );
      expect(peerPathLabel(strings, PeerPathKind.probing), strings.probing);
      expect(
        peerPathLabel(strings, PeerPathKind.unknown),
        strings.pathUnknownLabel,
      );
      expect(peerPathLabel(strings, PeerPathKind.offline), strings.offline);
      expect(peerPathLabel(strings, PeerPathKind.stale), strings.stale);
      for (final kind in PeerPathKind.values) {
        expect(
          peerPathLabel(strings, kind).trim(),
          isNotEmpty,
          reason: '$language $kind',
        );
      }
    }
  });

  for (final language in ['en', 'zh-Hans', 'zh-Hant', 'ja', 'ko']) {
    for (final kind in PeerPathKind.values) {
      testWidgets('$language $kind exposes one semantics node', (tester) async {
        final strings = AppStrings.fromCode(language);
        final expected = peerPathLabel(strings, kind);
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _host(
              language: language,
              child: Center(
                child: PeerPathIndicator(
                  key: const Key('path-indicator'),
                  kind: kind,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text(expected), findsOneWidget);
          expect(find.bySemanticsLabel(expected), findsOneWidget);
          final node = tester.getSemantics(
            find.byKey(const Key('path-indicator')),
          );
          expect(node.label, expected);
          expect(node.label.split(expected).length - 1, 1);
          expect(tester.takeException(), isNull);
        } finally {
          handle.dispose();
        }
      });
    }
  }

  testWidgets('path colors follow semantic tokens in light and dark themes', (
    tester,
  ) async {
    for (final dark in [false, true]) {
      final colors = dark ? P2WlanColors.dark : P2WlanColors.light;
      for (final kind in PeerPathKind.values) {
        await tester.pumpWidget(
          _host(
            dark: dark,
            child: PeerPathIndicator(kind: kind),
          ),
        );
        await tester.pumpAndSettle();
        final text = tester.widget<Text>(
          find.text(peerPathLabel(AppStrings.fromCode('en'), kind)),
        );
        expect(text.style?.color, switch (kind) {
          PeerPathKind.direct => colors.direct,
          PeerPathKind.relay => colors.relay,
          PeerPathKind.pending || PeerPathKind.probing => colors.probing,
          PeerPathKind.unknown => colors.textSecondary,
          PeerPathKind.offline || PeerPathKind.stale => colors.offline,
        });
      }
    }
  });

  testWidgets('fromPeer and compact variants render at 200 percent text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final compact in [false, true]) {
      await tester.pumpWidget(
        _host(
          textScale: 2,
          width: 130,
          child: PeerPathIndicator.fromPeer(
            key: const Key('from-peer'),
            peer: _peer(
              online: true,
              state: 'relay',
              activePath: 'relay',
              relayConfirmed: true,
            ),
            compact: compact,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('from-peer')), findsOneWidget);
      expect(find.text('Relay'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'pending, probing, unknown, offline and stale glyphs differ by shape alone',
    (tester) async {
      final pixels = <PeerPathKind, List<int>>{};
      for (final kind in [
        PeerPathKind.pending,
        PeerPathKind.probing,
        PeerPathKind.unknown,
        PeerPathKind.offline,
        PeerPathKind.stale,
      ]) {
        await tester.pumpWidget(
          _host(
            child: RepaintBoundary(
              key: const Key('glyph-capture'),
              child: PeerPathGlyph(
                key: ValueKey(kind),
                kind: kind,
                color: Colors.black,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(PeerPathGlyph), findsOneWidget);
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('glyph-capture')),
        );
        final bytes = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final result = data!.buffer.asUint8List();
          image.dispose();
          return result;
        });
        pixels[kind] = bytes!;
        expect(tester.takeException(), isNull);
      }
      final kinds = pixels.keys.toList();
      for (var left = 0; left < kinds.length; left++) {
        for (var right = left + 1; right < kinds.length; right++) {
          expect(
            pixels[kinds[left]]!.join(','),
            isNot(pixels[kinds[right]]!.join(',')),
            reason: '${kinds[left]} and ${kinds[right]} need distinct shapes',
          );
        }
      }
    },
  );

  testWidgets('path glyph stays decorative and excluded from semantics', (
    tester,
  ) async {
    for (final kind in PeerPathKind.values) {
      await tester.pumpWidget(_host(child: PeerPathGlyph(kind: kind)));
      await tester.pumpAndSettle();
      expect(find.byType(PeerPathGlyph), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    // Glyphs are always excluded from semantics.
    final handle = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        _host(
          child: const PeerPathGlyph(
            key: Key('glyph'),
            kind: PeerPathKind.relay,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('Relay|中继|リレー|릴레이')), findsNothing);
    } finally {
      handle.dispose();
    }
  });
}
