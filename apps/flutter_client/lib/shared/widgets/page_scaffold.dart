import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import 'page_heading.dart';

/// Owns the title of a shell-embedded subpage (for example Traffic details or
/// Subnet access) while the desktop shell renders the shared 82px header.
/// The last reporting PageScaffold wins; a disposed/old owner cannot clear a
/// newer subpage's title.
class ShellPageTitleController extends ChangeNotifier {
  String? _title;
  List<Widget> _actions = const [];
  Object? _owner;
  bool _disposed = false;

  String? get title => _title;

  /// Optional actions reported by the embedded page (for example the traffic
  /// scope picker or the subnet refresh button). The desktop shell renders
  /// these in its title bar and the page body omits them.
  List<Widget> get actions => _actions;

  static bool _sameActions(List<Widget> a, List<Widget> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  void report(Object owner, String title, {List<Widget> actions = const []}) {
    if (_disposed) return;
    final normalized = title.trim();
    if (normalized.isEmpty) {
      clear(owner);
      return;
    }
    final nextActions = List<Widget>.unmodifiable(actions);
    if (identical(_owner, owner) &&
        _title == normalized &&
        _sameActions(_actions, nextActions)) {
      return;
    }
    _owner = owner;
    _title = normalized;
    _actions = nextActions;
    notifyListeners();
  }

  void clear(Object owner) {
    if (_disposed || !identical(_owner, owner)) return;
    if (_title == null && _owner == null && _actions.isEmpty) return;
    _owner = null;
    _title = null;
    _actions = const [];
    notifyListeners();
  }

  void reset() {
    if (_disposed || (_title == null && _owner == null && _actions.isEmpty)) {
      return;
    }
    _owner = null;
    _title = null;
    _actions = const [];
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class ShellPageTitleScope extends InheritedWidget {
  const ShellPageTitleScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final ShellPageTitleController controller;

  static ShellPageTitleController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ShellPageTitleScope>()
      ?.controller;

  @override
  bool updateShouldNotify(ShellPageTitleScope oldWidget) =>
      !identical(controller, oldWidget.controller);
}

class PageScaffold extends StatefulWidget {
  const PageScaffold({
    super.key,
    required this.title,
    required this.subtitle,
    required this.children,
    this.showHeader = true,
    this.maxWidth = defaultPageMaxWidth,
    this.actions = const [],
    this.scrollController,
    this.toolbar,
    this.desktopFlushWithShell = false,
  });

  static const defaultPageMaxWidth = 980.0;

  final String title;
  final String subtitle;
  final List<Widget> children;
  final bool showHeader;
  final double maxWidth;
  final List<Widget> actions;
  final ScrollController? scrollController;
  final Widget? toolbar;

  /// C-owned desktop pages align their first row with the shell header edge
  /// (no 14px top inset) while keeping the shared scaffold's horizontal gutter,
  /// max width, bottom inset and shell title/action reporting.
  final bool desktopFlushWithShell;

  @override
  State<PageScaffold> createState() => _PageScaffoldState();
}

class _PageScaffoldState extends State<PageScaffold> {
  ShellPageTitleController? _scope;
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = ShellPageTitleScope.maybeOf(context);
    if (!identical(scope, _scope)) {
      _scope?.clear(this);
      _scope = scope;
    }
    _schedulePublish();
  }

  @override
  void didUpdateWidget(covariant PageScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title ||
        oldWidget.showHeader != widget.showHeader ||
        oldWidget.desktopFlushWithShell != widget.desktopFlushWithShell ||
        !ShellPageTitleController._sameActions(
          oldWidget.actions,
          widget.actions,
        )) {
      _schedulePublish();
    }
  }

  void _schedulePublish() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      _publish();
    });
  }

  void _publish() {
    final scope = _scope;
    if (scope == null) return;
    if (widget.showHeader || widget.title.trim().isEmpty) {
      scope.clear(this);
    } else {
      scope.report(this, widget.title, actions: widget.actions);
    }
  }

  @override
  void dispose() {
    final scope = _scope;
    if (scope != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => scope.clear(this));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final desktop = AppTokens.isDesktopPlatform(
            Theme.of(context).platform,
          );
          final isNarrow = constraints.maxWidth < 480;
          final horizontalPadding = desktop
              ? AppTokens.desktopPageGutter(constraints.maxWidth)
              : isNarrow
              ? AppTokens.space16
              : AppTokens.space24;
          final verticalPadding = desktop
              ? widget.desktopFlushWithShell
                    ? 0.0
                    : 14.0
              : isNarrow
              ? AppTokens.space16
              : AppTokens.space20;
          final shellOwnsActions =
              desktop &&
              !widget.showHeader &&
              ShellPageTitleScope.maybeOf(context) != null &&
              widget.actions.isNotEmpty;

          return ListView(
            controller: widget.scrollController,
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              verticalPadding,
              horizontalPadding,
              verticalPadding + AppTokens.space8,
            ),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: desktop
                        ? AppTokens.desktopPageMaxWidth
                        : widget.maxWidth,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.showHeader) ...[
                        PageHeading(
                          title: widget.title,
                          subtitle: widget.subtitle,
                          compact: isNarrow,
                          actions: widget.actions,
                          toolbar: widget.toolbar,
                        ),
                        const SizedBox(height: AppTokens.space12),
                      ] else if (widget.toolbar != null ||
                          (widget.actions.isNotEmpty && !shellOwnsActions)) ...[
                        Wrap(
                          spacing: AppTokens.space8,
                          runSpacing: AppTokens.space8,
                          children: [
                            ?widget.toolbar,
                            if (!shellOwnsActions) ...widget.actions,
                          ],
                        ),
                        const SizedBox(height: AppTokens.space12),
                      ],
                      ...widget.children,
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
