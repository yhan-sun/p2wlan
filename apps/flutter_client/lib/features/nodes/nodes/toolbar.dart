part of '../nodes_page.dart';

/// The desktop status segment fits next to search and sort. Mobile keeps its
/// space-saving menu, including the path and attention filters.
class _NodeToolbar extends StatelessWidget {
  const _NodeToolbar({
    required this.searchController,
    required this.searchFocusNode,
    required this.filter,
    required this.sort,
    required this.totalCount,
    required this.onlineCount,
    this.desktop = false,
    this.showWakeAction = true,
    this.scopeConnections = false,
    required this.onFilterChanged,
    required this.onSortChanged,
    required this.onQueryChanged,
    required this.onClearSearch,
    this.onOpenWakeCatalog,
  });

  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final _NodeFilter filter;
  final _NodeSort sort;
  final int totalCount;
  final int onlineCount;
  final bool desktop;
  final bool showWakeAction;
  final bool scopeConnections;
  final ValueChanged<_NodeFilter> onFilterChanged;
  final ValueChanged<_NodeSort> onSortChanged;
  final VoidCallback onQueryChanged;
  final VoidCallback onClearSearch;
  final VoidCallback? onOpenWakeCatalog;

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final wakeStrings = WakeStrings.forLanguage(strings.appLanguage);
    final wakeLabel = wakeStrings.catalogAction;
    final fullSearchHint = strings.searchDevicesPlaceholder;
    final compactSearchHint = strings.nodesSearchPlaceholder;
    final controlHeight = desktop ? 33.0 : AppTokens.minTouchTarget;

    Widget buildSearch({required bool compactHint}) {
      final hint = compactHint ? compactSearchHint : fullSearchHint;
      final search = TextField(
        key: const Key('nodes-search-field'),
        controller: searchController,
        focusNode: searchFocusNode,
        onChanged: (_) => onQueryChanged(),
        textInputAction: TextInputAction.search,
        style: TextStyle(fontSize: 13, color: colors.textPrimary, height: 1.2),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(fontSize: 13, color: colors.textMuted),
          prefixIcon: desktop
              ? Center(
                  widthFactor: 1,
                  child: DesktopIcon(
                    'search',
                    size: 17,
                    color: colors.textMuted,
                  ),
                )
              : const Icon(Icons.search_rounded, size: 18),
          prefixIconConstraints: BoxConstraints(
            minWidth: controlHeight,
            minHeight: controlHeight,
          ),
          suffixIcon: searchController.text.isEmpty
              ? null
              : IconButton(
                  key: const Key('nodes-search-clear'),
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints.tightFor(
                    width: controlHeight,
                    height: controlHeight,
                  ),
                  tooltip: strings.clearSearch,
                  onPressed: onClearSearch,
                  visualDensity: desktop
                      ? VisualDensity.compact
                      : VisualDensity.standard,
                  icon: const Icon(Icons.close_rounded, size: 17),
                ),
          suffixIconConstraints: BoxConstraints(
            minWidth: controlHeight,
            minHeight: controlHeight,
          ),
          isDense: true,
          filled: desktop ? true : null,
          fillColor: colors.surfaceMuted,
          contentPadding: EdgeInsets.symmetric(
            horizontal: desktop ? 10 : AppTokens.space12,
            vertical: desktop ? 7 : AppTokens.space12,
          ),
          border: desktop
              ? OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide.none,
                )
              : null,
          enabledBorder: desktop
              ? OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide.none,
                )
              : OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                  borderSide: BorderSide(color: colors.border),
                ),
          disabledBorder: desktop ? InputBorder.none : null,
          focusedBorder: desktop
              ? OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide.none,
                )
              : null,
        ),
      );
      return Semantics(
        label: fullSearchHint,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: controlHeight),
          child: Stack(
            alignment: Alignment.center,
            children: [
              search,
              if (desktop)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ListenableBuilder(
                      listenable: searchFocusNode,
                      builder: (context, _) => searchFocusNode.hasFocus
                          ? DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: colors.focus,
                                  width: 1.5,
                                ),
                                borderRadius: BorderRadius.circular(9),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    Widget sortButton({bool iconOnly = false}) => _MenuButton<_NodeSort>(
      iconOnly: iconOnly,
      buttonKey: const Key('nodes-sort-button'),
      icon: Icons.sort_rounded,
      tooltip: _sortLabel(strings, sort),
      desktop: desktop,
      initialValue: sort,
      label: desktop && sort == _NodeSort.recommended
          ? strings.nodesDefaultSort
          : _sortLabel(strings, sort),
      onSelected: onSortChanged,
      itemBuilder: (context) => [
        for (final item in _NodeSort.values)
          CheckedPopupMenuItem(
            key: Key('nodes-sort-${item.name}'),
            value: item,
            checked: sort == item,
            child: Text(_sortLabel(strings, item)),
          ),
      ],
    );

    final wakeAction = onOpenWakeCatalog == null || !showWakeAction
        ? null
        : TextButton.icon(
            key: const ValueKey('devices-remote-wake'),
            onPressed: onOpenWakeCatalog,
            style: TextButton.styleFrom(
              minimumSize: Size(0, controlHeight),
              padding: const EdgeInsets.symmetric(horizontal: AppTokens.space4),
              visualDensity: desktop
                  ? VisualDensity.compact
                  : VisualDensity.standard,
              tapTargetSize: desktop
                  ? MaterialTapTargetSize.shrinkWrap
                  : MaterialTapTargetSize.padded,
              foregroundColor: colors.textSecondary,
            ),
            icon: DesktopIcon('power', size: 17, color: colors.textSecondary),
            label: Text(
              wakeLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
          );

    final wakeMenu = onOpenWakeCatalog == null
        ? null
        : PopupMenuButton<String>(
            key: const Key('nodes-device-actions'),
            tooltip: strings.deviceActions,
            popUpAnimationStyle: AppMotion.menuStyleOf(context),
            padding: EdgeInsets.zero,
            icon: Icon(
              Icons.more_horiz_rounded,
              size: 18,
              color: colors.textSecondary,
            ),
            style: IconButton.styleFrom(
              minimumSize: Size.square(controlHeight),
              tapTargetSize: desktop
                  ? MaterialTapTargetSize.shrinkWrap
                  : MaterialTapTargetSize.padded,
              visualDensity: desktop
                  ? VisualDensity.compact
                  : VisualDensity.standard,
            ),
            constraints: const BoxConstraints(minWidth: 180),
            onSelected: (value) {
              if (value == 'wake') onOpenWakeCatalog?.call();
            },
            itemBuilder: (_) => [
              PopupMenuItem<String>(
                key: const ValueKey('devices-remote-wake'),
                value: 'wake',
                child: Row(
                  children: [
                    DesktopIcon('power', size: 18, color: colors.textSecondary),
                    const SizedBox(width: AppTokens.space8),
                    Expanded(child: Text(wakeLabel)),
                  ],
                ),
              ),
            ],
          );

    if (desktop) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final segment = _DeviceStatusSegment(
            filter: filter,
            onChanged: onFilterChanged,
          );
          final extraFilter = !_desktopNodeFilters.contains(filter);
          final pathFilter = PopupMenuButton<_NodeFilter>(
            key: const Key('nodes-path-filter'),
            tooltip: extraFilter
                ? _filterLabel(strings, filter)
                : strings.filter,
            initialValue: extraFilter ? filter : null,
            icon: DesktopIcon(
              'sliders',
              size: 18,
              color: extraFilter
                  ? theme.colorScheme.primary
                  : colors.textSecondary,
            ),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 160),
            style: IconButton.styleFrom(
              minimumSize: Size.square(controlHeight),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            popUpAnimationStyle: AppMotion.menuStyleOf(context),
            onSelected: onFilterChanged,
            itemBuilder: (_) => [
              for (final option in _NodeFilter.values.where(
                (item) => !_desktopNodeFilters.contains(item),
              ))
                CheckedPopupMenuItem(
                  key: Key('nodes-filter-${option.name}'),
                  value: option,
                  checked: filter == option,
                  child: Text(_filterLabel(strings, option)),
                ),
            ],
          );
          final scaledLabel = MediaQuery.textScalerOf(context).scale(13);
          final effectiveWidth =
              constraints.maxWidth / (scaledLabel / 13).clamp(1, 1.3);
          if (effectiveWidth >= 760 && scaledLabel <= 17) {
            return Row(
              children: [
                Expanded(child: buildSearch(compactHint: false)),
                const SizedBox(width: 10),
                segment,
                const SizedBox(width: 10),
                pathFilter,
                const SizedBox(width: 10),
                sortButton(),
                if (wakeAction != null) ...[
                  const SizedBox(width: 10),
                  wakeAction,
                ],
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              buildSearch(compactHint: true),
              const SizedBox(height: AppTokens.space8),
              Wrap(
                spacing: AppTokens.space12,
                runSpacing: AppTokens.space8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [segment, pathFilter, sortButton(), ?wakeMenu],
              ),
            ],
          );
        },
      );
    }
    final summary = Text(
      scopeConnections
          ? strings.nodesSummaryTotalAndOnline(totalCount, onlineCount)
          : strings.deviceCountSummary(totalCount, onlineCount),
      key: const Key('nodes-summary'),
      style: theme.textTheme.bodySmall!.copyWith(color: colors.textSecondary),
    );
    final menus = Wrap(
      spacing: AppTokens.space4,
      runSpacing: 4,
      children: [
        _MenuButton<_NodeFilter>(
          buttonKey: const Key('nodes-filter-button'),
          icon: Icons.filter_alt_outlined,
          tooltip: strings.filter,
          desktop: desktop,
          initialValue: filter,
          label: filter == _NodeFilter.all
              ? strings.filter
              : _filterLabel(strings, filter),
          onSelected: onFilterChanged,
          itemBuilder: (context) => [
            for (final item in _NodeFilter.values)
              CheckedPopupMenuItem(
                key: Key('nodes-filter-${item.name}'),
                value: item,
                checked: filter == item,
                child: Text(_filterLabel(strings, item)),
              ),
          ],
        ),
        sortButton(),
        ?wakeMenu,
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final largeText = MediaQuery.textScalerOf(context).scale(13) > 17;
        final search = buildSearch(
          compactHint: constraints.maxWidth < 520 || largeText,
        );
        if (constraints.maxWidth >= 500 && !largeText) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: search),
                  const SizedBox(width: AppTokens.space8),
                  menus,
                ],
              ),
              const SizedBox(height: AppTokens.space8),
              summary,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            search,
            const SizedBox(height: AppTokens.space8),
            if (constraints.maxWidth >= 360 && !largeText)
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppTokens.space8,
                  runSpacing: AppTokens.space4,
                  children: [summary, menus],
                ),
              )
            else ...[
              summary,
              const SizedBox(height: AppTokens.space4),
              Align(alignment: Alignment.centerLeft, child: menus),
            ],
          ],
        );
      },
    );
  }
}

class _DeviceStatusSegment extends StatelessWidget {
  const _DeviceStatusSegment({required this.filter, required this.onChanged});

  final _NodeFilter filter;
  final ValueChanged<_NodeFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    final colors = P2WlanColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final scaledLabel = MediaQuery.textScalerOf(context).scale(13);
    final compactLabel = scaledLabel <= 17;
    return Wrap(
      spacing: 4,
      runSpacing: AppTokens.space4,
      children: [
        for (final item in _desktopNodeFilters)
          Semantics(
            selected: filter == item,
            child: TextButton(
              key: Key('nodes-filter-${item.name}'),
              onPressed: () => onChanged(item),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 33),
                padding: const EdgeInsets.symmetric(horizontal: 13),
                foregroundColor: filter == item
                    ? primary
                    : colors.textSecondary,
                backgroundColor: filter == item ? colors.selectedSurface : null,
                textStyle: TextStyle(
                  fontSize: 13,
                  fontFamily: AppTokens.primaryFontFamily,
                  fontFamilyFallback: AppTokens.fontFamilyFallback,
                  fontWeight: filter == item
                      ? FontWeight.w600
                      : FontWeight.w500,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: compactLabel
                    ? VisualDensity.compact
                    : VisualDensity.standard,
              ),
              child: Text(
                _filterLabel(strings, item),
                maxLines: compactLabel ? 1 : null,
                overflow: compactLabel ? TextOverflow.ellipsis : null,
              ),
            ),
          ),
      ],
    );
  }
}

/// Quiet label button that opens a checked popup menu.
class _MenuButton<T> extends StatelessWidget {
  const _MenuButton({
    required this.buttonKey,
    this.iconOnly = false,
    required this.tooltip,
    required this.icon,
    required this.initialValue,
    required this.label,
    required this.onSelected,
    required this.itemBuilder,
    required this.desktop,
  });

  final Key buttonKey;
  final bool iconOnly;
  final String tooltip;
  final IconData icon;
  final T initialValue;
  final String label;
  final ValueChanged<T> onSelected;
  final PopupMenuItemBuilder<T> itemBuilder;
  final bool desktop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final fixedWidth =
        desktop && MediaQuery.textScalerOf(context).scale(13) <= 17;
    final radius = BorderRadius.circular(9);
    final button = PopupMenuButton<T>(
      key: buttonKey,
      borderRadius: radius,
      tooltip: tooltip,
      popUpAnimationStyle: AppMotion.menuStyleOf(context),
      initialValue: initialValue,
      onSelected: onSelected,
      itemBuilder: itemBuilder,
      color: colors.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      elevation: desktop ? 2 : 8,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        side: BorderSide(color: colors.border),
      ),
      icon: iconOnly ? Icon(icon, size: 18) : null,
      style: iconOnly
          ? IconButton.styleFrom(
              minimumSize: const Size.square(AppTokens.desktopControlHeight),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            )
          : null,
      child: iconOnly
          ? null
          : ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: desktop ? 33 : AppTokens.minTouchTarget,
                minWidth: desktop ? 0 : AppTokens.minTouchTarget,
                maxWidth: fixedWidth ? 120 : double.infinity,
              ),
              child: Builder(
                builder: (context) {
                  // Put the decoration on the same Material as the trigger's
                  // InkWell. A painted child covers its hover/press/focus ink.
                  final focused = desktop && Focus.of(context).hasPrimaryFocus;
                  return Ink(
                    decoration: focused
                        ? BoxDecoration(
                            color: colors.selectedSurface,
                            borderRadius: radius,
                          )
                        : null,
                    padding: EdgeInsets.symmetric(
                      horizontal: desktop ? 4 : AppTokens.space8,
                      vertical: desktop ? 4 : AppTokens.space12,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: desktop
                          ? MainAxisAlignment.center
                          : MainAxisAlignment.start,
                      children: [
                        if (desktop)
                          DesktopIcon(
                            'chevron-down',
                            size: 15,
                            color: colors.textSecondary,
                          )
                        else
                          Icon(
                            icon,
                            size: 16,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        const SizedBox(width: AppTokens.space6),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: fixedWidth ? 1 : null,
                            overflow: fixedWidth ? TextOverflow.ellipsis : null,
                            style: theme.textTheme.bodySmall!.copyWith(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
    );
    return desktop && !iconOnly
        ? Theme(
            // The custom Ink decoration is the single focus paint for the
            // desktop label trigger; suppress InkWell's second focus overlay.
            data: theme.copyWith(focusColor: Colors.transparent),
            child: Material(
              type: MaterialType.transparency,
              borderRadius: radius,
              clipBehavior: Clip.antiAlias,
              child: button,
            ),
          )
        : button;
  }
}

String _filterLabel(AppStrings strings, _NodeFilter filter) {
  return switch (filter) {
    _NodeFilter.all => strings.filterAll,
    _NodeFilter.online => strings.online,
    _NodeFilter.direct => strings.direct,
    _NodeFilter.relay => strings.relay,
    _NodeFilter.attention => strings.needsAttention,
    _NodeFilter.offline => strings.offline,
  };
}

String _sortLabel(AppStrings strings, _NodeSort sort) {
  return switch (sort) {
    _NodeSort.recommended => strings.sortByOnlineFirst,
    _NodeSort.name => strings.sortByName,
    _NodeSort.latency => strings.sortByLatency,
  };
}
