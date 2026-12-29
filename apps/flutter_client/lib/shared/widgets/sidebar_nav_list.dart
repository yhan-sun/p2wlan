import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/navigation_model.dart';
import 'app_motion.dart';

/// Vertically stacked navigation rows with one shared selection highlight.
///
/// The highlight is painted by [SidebarNavListRenderBox] behind the real
/// [SidebarItem] children. It uses their laid-out geometry and only repaints
/// while sliding; the item tree is not rebuilt or measured per animation frame.
class SidebarNavList extends StatefulWidget {
  const SidebarNavList({
    super.key,
    required this.groups,
    required this.selected,
    required this.itemBuilder,
    required this.padding,
    required this.itemGap,
    required this.groupGap,
    required this.highlightColor,
    required this.highlightRadius,
    this.listKey,
  });

  static const slideDuration = Duration(milliseconds: 200);

  final List<List<P2WlanSection>> groups;
  final P2WlanSection? selected;
  final Widget Function(BuildContext context, P2WlanSection section)
  itemBuilder;
  final EdgeInsetsGeometry padding;
  final double itemGap;
  final double groupGap;
  final Color highlightColor;
  final double highlightRadius;

  /// Optional key on the custom render-object widget, useful for geometry
  /// probes in widget tests; it does not affect navigation identity.
  final Key? listKey;

  @override
  State<SidebarNavList> createState() => _SidebarNavListState();
}

class _SidebarNavListState extends State<SidebarNavList>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: SidebarNavList.slideDuration,
    value: 1,
  );
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = AppMotion.prefersReducedMotion(context);
    if (reduceMotion == _reduceMotion) return;
    _reduceMotion = reduceMotion;
    _controller.duration = reduceMotion
        ? Duration.zero
        : SidebarNavList.slideDuration;
    if (reduceMotion) {
      _controller.stop();
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final flattened = <P2WlanSection>[];
    final groupIndexes = <int>[];
    for (final (groupIndex, group) in widget.groups.indexed) {
      for (final section in group) {
        flattened.add(section);
        groupIndexes.add(groupIndex);
      }
    }
    final selected = widget.selected;
    final rawSelectedIndex = selected == null
        ? -1
        : flattened.indexOf(selected);
    final selectedIndex = rawSelectedIndex >= 0 ? rawSelectedIndex : null;
    return SingleChildScrollView(
      padding: widget.padding,
      child: _SidebarNavListRenderObjectWidget(
        key: widget.listKey,
        selectedIndex: selectedIndex,
        sectionCount: flattened.length,
        highlightColor: widget.highlightColor,
        highlightRadius: widget.highlightRadius,
        itemGap: widget.itemGap,
        groupGap: widget.groupGap,
        controller: _controller,
        animationsEnabled: !_reduceMotion,
        children: [
          for (var index = 0; index < flattened.length; index++)
            _SidebarNavItemParentDataWidget(
              sectionIndex: index,
              groupIndex: groupIndexes[index],
              child: widget.itemBuilder(context, flattened[index]),
            ),
        ],
      ),
    );
  }
}

class _SidebarNavItemParentData extends ContainerBoxParentData<RenderBox> {
  int sectionIndex = 0;
  int groupIndex = 0;
}

class _SidebarNavItemParentDataWidget
    extends ParentDataWidget<_SidebarNavItemParentData> {
  const _SidebarNavItemParentDataWidget({
    required this.sectionIndex,
    required this.groupIndex,
    required super.child,
  });

  final int sectionIndex;
  final int groupIndex;

  @override
  void applyParentData(RenderObject renderObject) {
    final parentData = renderObject.parentData! as _SidebarNavItemParentData;
    if (parentData.sectionIndex == sectionIndex &&
        parentData.groupIndex == groupIndex) {
      return;
    }
    parentData.sectionIndex = sectionIndex;
    parentData.groupIndex = groupIndex;
    final parent = renderObject.parent;
    if (parent is RenderObject) parent.markNeedsLayout();
  }

  @override
  Type get debugTypicalAncestorWidgetClass => _SidebarNavListRenderObjectWidget;
}

class _SidebarNavListRenderObjectWidget extends MultiChildRenderObjectWidget {
  const _SidebarNavListRenderObjectWidget({
    super.key,
    required this.selectedIndex,
    required this.sectionCount,
    required this.highlightColor,
    required this.highlightRadius,
    required this.itemGap,
    required this.groupGap,
    required this.controller,
    required this.animationsEnabled,
    required super.children,
  });

  final int? selectedIndex;
  final int sectionCount;
  final Color highlightColor;
  final double highlightRadius;
  final double itemGap;
  final double groupGap;
  final AnimationController controller;
  final bool animationsEnabled;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      SidebarNavListRenderBox(
        selectedIndex,
        sectionCount,
        highlightColor,
        highlightRadius,
        itemGap,
        groupGap,
        controller,
        animationsEnabled,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant SidebarNavListRenderBox renderObject,
  ) {
    renderObject
      ..updateConfiguration(
        selectedIndex: selectedIndex,
        highlightColor: highlightColor,
        highlightRadius: highlightRadius,
        itemGap: itemGap,
        groupGap: groupGap,
      )
      ..updateController(controller)
      ..updateAnimationsEnabled(animationsEnabled);
  }
}

/// Lays out sidebar items in one vertical column and paints the single
/// rounded selection highlight behind them.
class SidebarNavListRenderBox extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _SidebarNavItemParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _SidebarNavItemParentData> {
  SidebarNavListRenderBox(
    this._selectedIndex,
    int sectionCount,
    this._highlightColor,
    this._highlightRadius,
    this._itemGap,
    this._groupGap,
    this._controller,
    this._animationsEnabled,
  ) : _itemRects = List<Rect?>.filled(sectionCount, null);

  int? _selectedIndex;
  final List<Rect?> _itemRects;
  Color _highlightColor;
  double _highlightRadius;
  double _itemGap;
  double _groupGap;
  AnimationController _controller;
  bool _animationsEnabled;
  bool _hasLaidOut = false;
  Rect? _fromRect;
  Rect? _toRect;

  /// Current animated highlight geometry, relative to this render box.
  @visibleForTesting
  Rect? get highlightRect => _currentHighlightRect;

  /// Laid-out geometry of a navigation row, relative to this render box.
  @visibleForTesting
  Rect? itemRect(int index) =>
      index >= 0 && index < _itemRects.length ? _itemRects[index] : null;

  @visibleForTesting
  Color get highlightColor => _highlightColor;

  @visibleForTesting
  double get highlightRadius => _highlightRadius;

  @override
  bool get isRepaintBoundary => true;

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! _SidebarNavItemParentData) {
      child.parentData = _SidebarNavItemParentData();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller.addListener(_handleAnimationTick);
  }

  @override
  void detach() {
    _controller.removeListener(_handleAnimationTick);
    super.detach();
  }

  void _handleAnimationTick() {
    if (attached) markNeedsPaint();
  }

  Rect? get _currentHighlightRect {
    final target = _toRect;
    if (target == null) return null;
    final from = _fromRect;
    if (from == null) return target;
    final progress = AppMotion.curve.transform(_controller.value);
    return Rect.lerp(from, target, progress);
  }

  void updateConfiguration({
    required int? selectedIndex,
    required Color highlightColor,
    required double highlightRadius,
    required double itemGap,
    required double groupGap,
  }) {
    var needsPaint = false;
    if (_highlightColor != highlightColor) {
      _highlightColor = highlightColor;
      needsPaint = true;
    }
    if (_highlightRadius != highlightRadius) {
      _highlightRadius = highlightRadius;
      needsPaint = true;
    }
    if (_itemGap != itemGap || _groupGap != groupGap) {
      _itemGap = itemGap;
      _groupGap = groupGap;
      markNeedsLayout();
    }
    if (_selectedIndex != selectedIndex) {
      _selectedIndex = selectedIndex;
      if (_hasLaidOut) {
        _retargetSelection();
        needsPaint = true;
      }
    }
    if (needsPaint) markNeedsPaint();
  }

  void updateController(AnimationController controller) {
    if (identical(_controller, controller)) return;
    if (attached) _controller.removeListener(_handleAnimationTick);
    _controller = controller;
    if (attached) _controller.addListener(_handleAnimationTick);
    markNeedsPaint();
  }

  void updateAnimationsEnabled(bool enabled) {
    if (_animationsEnabled == enabled) return;
    _animationsEnabled = enabled;
    if (!enabled) {
      _controller.stop();
      _controller.value = 1;
      _fromRect = _toRect;
      markNeedsPaint();
    }
  }

  Rect? _selectedRect(int? index) {
    if (index == null || index < 0 || index >= _itemRects.length) return null;
    return _itemRects[index];
  }

  void _retargetSelection() {
    final target = _selectedRect(_selectedIndex);
    if (!_animationsEnabled || target == null) {
      _controller.stop();
      _fromRect = target;
      _toRect = target;
      _controller.value = 1;
      return;
    }
    final current = _currentHighlightRect;
    _fromRect = current ?? target;
    _toRect = target;
    _controller.forward(from: 0);
  }

  @override
  void performLayout() {
    final width = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : constraints.minWidth;
    var y = 0.0;
    int? previousGroup;
    for (var index = 0; index < _itemRects.length; index++) {
      _itemRects[index] = null;
    }
    var child = firstChild;
    while (child != null) {
      final parentData = child.parentData! as _SidebarNavItemParentData;
      if (previousGroup != null && parentData.groupIndex != previousGroup) {
        y += _groupGap;
      }
      child.layout(BoxConstraints.tightFor(width: width), parentUsesSize: true);
      parentData.offset = Offset(0, y);
      if (parentData.sectionIndex >= 0 &&
          parentData.sectionIndex < _itemRects.length) {
        _itemRects[parentData.sectionIndex] = Rect.fromLTWH(
          0,
          y,
          width,
          child.size.height,
        );
      }
      y += child.size.height + _itemGap;
      previousGroup = parentData.groupIndex;
      child = parentData.nextSibling;
    }
    size = constraints.constrain(Size(width, y));

    final target = _selectedRect(_selectedIndex);
    if (!_hasLaidOut) {
      _hasLaidOut = true;
      _fromRect = target;
      _toRect = target;
      _controller.stop();
      _controller.value = 1;
    } else if (target != _toRect) {
      // Resize, text scaling or a selection change that also changed layout
      // snaps to the fresh real geometry; selection-only changes slide via
      // [_retargetSelection] without another layout pass.
      _controller.stop();
      _fromRect = target;
      _toRect = target;
      _controller.value = 1;
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) {
    final rect = _currentHighlightRect;
    if (rect != null && _highlightColor.a > 0) {
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect.shift(offset),
          Radius.circular(_highlightRadius),
        ),
        Paint()
          ..color = _highlightColor
          ..isAntiAlias = true,
      );
    }
    defaultPaint(context, offset);
  }
}
