import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import 'app_motion.dart';

class _NoticeHandle {
  _NoticeHandle(this.overlay, this.owner, this.scope, this.remove);
  final OverlayState overlay;
  final Object? owner;
  final Object? scope;
  final VoidCallback remove;
}

final _activeNotices = Expando<_NoticeHandle>();
final _activeNoticeHandles = <_NoticeHandle>{};

/// Scopes app notices to the current account/session/view owner.
///
/// Changing [owner] dismisses notices captured under the previous owner, so a
/// prompt from account A cannot remain visible to account B or survive logout.
/// Same-owner rebuilds/refreshes keep their notices.
class AppNoticeScope extends StatefulWidget {
  const AppNoticeScope({super.key, required this.owner, required this.child});

  final Object? owner;
  final Widget child;

  static Object? ownerOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_AppNoticeScopeData>()?.owner;

  @override
  State<AppNoticeScope> createState() => _AppNoticeScopeState();
}

class _AppNoticeScopeData extends InheritedWidget {
  const _AppNoticeScopeData({required this.owner, required super.child});
  final Object? owner;
  @override
  bool updateShouldNotify(_AppNoticeScopeData oldWidget) =>
      owner != oldWidget.owner;
}

class _AppNoticeScopeState extends State<AppNoticeScope> {
  @override
  void didUpdateWidget(AppNoticeScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.owner != widget.owner) {
      _dismissAppNotices((handle) => handle.scope != widget.owner);
    }
  }

  @override
  Widget build(BuildContext context) =>
      _AppNoticeScopeData(owner: widget.owner, child: widget.child);
}

void _dismissAppNotices(bool Function(_NoticeHandle handle) test) {
  for (final handle in _activeNoticeHandles.where(test).toList()) {
    handle.remove();
  }
}

/// Dismisses active notices, optionally only those tagged with [owner].
void clearAppNotices({Object? owner}) {
  if (owner == null) {
    _dismissAppNotices((_) => true);
  } else {
    _dismissAppNotices((handle) => handle.owner == owner);
  }
}

/// Displays a single non-modal notification near the upper center.
///
/// [scope] is the owner captured when an async action started; if the visible
/// scope has since changed, the stale completion is dropped. [owner] is an
/// optional finer tag (for example a room view token) used by
/// [clearAppNotices].
void showAppNotice(
  BuildContext context, {
  required Widget content,
  Duration duration = const Duration(seconds: 4),
  Object? owner,
  Object? scope,
}) {
  if (!context.mounted) return;
  final currentScope = AppNoticeScope.ownerOf(context);
  if (scope != null && currentScope != null && scope != currentScope) return;
  final noticeScope = scope ?? currentScope;
  final noticeOwner = owner ?? noticeScope;
  final overlay = Navigator.of(context, rootNavigator: true).overlay!;
  // Replacement is immediate, so rapid notices never retain outgoing trees.
  _activeNotices[overlay]?.remove();
  final noticeKey = GlobalKey<_NoticeState>();
  late final OverlayEntry entry;
  late final _NoticeHandle handle;
  var removed = false;
  remove() {
    if (removed) return;
    removed = true;
    noticeKey.currentState?._cancel();
    if (identical(_activeNotices[overlay], handle)) {
      _activeNotices[overlay] = null;
    }
    _activeNoticeHandles.remove(handle);
    entry
      ..remove()
      ..dispose();
  }

  void onDisposed() {
    if (identical(_activeNotices[overlay], handle)) {
      _activeNotices[overlay] = null;
    }
    _activeNoticeHandles.remove(handle);
  }

  entry = OverlayEntry(
    builder: (_) => _Notice(
      key: noticeKey,
      content: content,
      duration: duration,
      remove: remove,
      onDisposed: onDisposed,
    ),
  );
  handle = _NoticeHandle(overlay, noticeOwner, noticeScope, remove);
  _activeNoticeHandles.add(handle);
  _activeNotices[overlay] = handle;
  overlay.insert(entry);
}

class _Notice extends StatefulWidget {
  const _Notice({
    super.key,
    required this.content,
    required this.duration,
    required this.remove,
    required this.onDisposed,
  });
  final Widget content;
  final Duration duration;
  final VoidCallback remove;
  final VoidCallback onDisposed;
  @override
  State<_Notice> createState() => _NoticeState();
}

class _NoticeState extends State<_Notice> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this)
    ..addStatusListener(_onStatusChanged);
  Timer? _timer;
  bool _started = false;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, _dismiss);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller.duration = AppMotion.durationOf(context);
    if (_controller.duration == Duration.zero) {
      _controller.value = _closing ? 0 : 1;
      if (_closing) widget.remove();
    } else if (!_started) {
      _controller.animateTo(1, curve: AppMotion.revealCurve);
    }
    _started = true;
  }

  void _onStatusChanged(AnimationStatus status) {
    if (_closing && status == AnimationStatus.dismissed) widget.remove();
  }

  void _cancel() {
    _closing = true;
    _timer?.cancel();
    _controller.stop();
  }

  void _dismiss() {
    if (!mounted || _closing) return;
    _timer?.cancel();
    setState(() => _closing = true);
    final duration = AppMotion.feedbackDurationOf(context);
    if (duration == Duration.zero || _controller.value == 0) {
      widget.remove();
    } else {
      _controller.animateBack(
        0,
        duration: duration,
        curve: AppMotion.collapseCurve,
      );
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    widget.onDisposed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final topInset = (MediaQuery.sizeOf(context).height * .12).clamp(
      24.0,
      96.0,
    );
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, topInset, 20, 0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) => Opacity(
                opacity: _controller.value,
                child: Transform.translate(
                  offset: Offset(0, -8 * (1 - _controller.value)),
                  child: child,
                ),
              ),
              child: IgnorePointer(
                ignoring: _closing,
                child: ExcludeSemantics(
                  excluding: _closing,
                  child: Stack(
                    children: [
                      IgnorePointer(
                        child: Material(
                          color: colors.surfaceContainerHigh,
                          elevation: AppTokens.elevationMenu,
                          shadowColor: colors.shadow.withValues(alpha: .16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              AppTokens.radiusLg,
                            ),
                            side: BorderSide(color: colors.outlineVariant),
                          ),
                          child: Semantics(
                            liveRegion: true,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                18,
                                12,
                                52,
                                12,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.info_outline_rounded,
                                    color: colors.primary,
                                    size: AppTokens.iconMd,
                                  ),
                                  const SizedBox(width: 12),
                                  Flexible(
                                    child: IntrinsicHeight(
                                      child: DefaultTextStyle(
                                        style: theme.textTheme.bodyMedium!
                                            .copyWith(color: colors.onSurface),
                                        child: widget.content,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 0,
                        right: 0,
                        child: IconButton(
                          tooltip: MaterialLocalizations.of(context)
                              .closeButtonTooltip,
                          onPressed: _dismiss,
                          icon: const Icon(Icons.close_rounded, size: 18),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
