import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import 'app_hover.dart';
import 'desktop_icon.dart';
import 'sidebar_item.dart';

/// Product back button that follows the app's selected language rather than
/// the device locale. Uses the shared original icon family (mirrored chevron),
/// continuous hover fade, rounded clipped feedback and a non-shifting focus
/// ring, while keeping the exact single-route pop behavior.
class AppBackButton extends StatelessWidget {
  const AppBackButton({super.key, this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tint = SidebarItem.hoverTint(colors, dark: dark);
    return Center(
      child: Tooltip(
        message: strings.back,
        child: Semantics(
          button: true,
          label: strings.back,
          child: SizedBox.square(
            dimension: 40,
            child: AppHoverSurface(
              onTap: onPressed ?? () => Navigator.of(context).maybePop(),
              borderRadius: BorderRadius.circular(AppTokens.designHoverRadius),
              restColor: tint.withValues(alpha: 0),
              hoverColor: tint,
              child: Center(
                child: Transform.flip(
                  flipX: true,
                  child: DesktopIcon(
                    'chevron-right',
                    size: 18,
                    color: colors.textSecondary,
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
