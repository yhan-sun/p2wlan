import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../core/presentation/network_overview.dart';
import '../network_overview_presentation.dart';
import 'app_motion.dart';

/// Local display scope only; selecting a scope never changes a runtime.
class NetworkScopePicker extends StatelessWidget {
  const NetworkScopePicker({
    super.key,
    required this.overview,
    required this.selectedId,
    required this.onChanged,
    this.inline = false,
  });

  final NetworkOverview overview;
  final String? selectedId;
  final ValueChanged<String?> onChanged;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final selected = overview.selected(selectedId);
    final allLabel = strings.scopeAllRoomsAndNetworks;
    final nameCounts = <String, int>{};
    for (final scope in overview.scopes) {
      if (scope.isPrimary) continue;
      final label = networkScopeLabel(strings, scope);
      nameCounts.update(label, (count) => count + 1, ifAbsent: () => 1);
    }
    String optionLabel(NetworkScopeSnapshot scope) {
      final label = networkScopeLabel(strings, scope);
      if (scope.isPrimary || (nameCounts[label] ?? 0) < 2) return label;
      final id = scope.roomId ?? scope.id;
      final suffix = id.length <= 4 ? id : id.substring(id.length - 4);
      return '$label · $suffix';
    }

    return Align(
      alignment: AlignmentDirectional.centerStart,
      widthFactor: inline ? 1 : null,
      child: PopupMenuButton<String>(
        key: const Key('network-scope-picker'),
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        popUpAnimationStyle: AppMotion.menuStyleOf(context),
        tooltip: strings.scopeViewTooltip,
        onSelected: (value) => onChanged(value.isEmpty ? null : value),
        itemBuilder: (_) => [
          CheckedPopupMenuItem(
            value: '',
            checked: selectedId == null,
            child: Text(allLabel),
          ),
          for (final scope in overview.scopes)
            CheckedPopupMenuItem(
              key: ValueKey('network-scope-option-${scope.id}'),
              value: scope.id,
              checked: selectedId == scope.id,
              child: Text(optionLabel(scope)),
            ),
        ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: AppTokens.minTouchTarget,
            minHeight: AppTokens.minTouchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.layers_outlined, size: 18),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    selectedId == null || selected.isEmpty
                        ? allLabel
                        : optionLabel(selected.first),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(Icons.expand_more_rounded, size: 18),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
