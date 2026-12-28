import 'package:flutter/material.dart';

import '../../../app/app_tokens.dart';
import '../../../app/p2wlan_colors.dart';

/// Shared, unframed dialog surface for device and wake actions. It keeps the
/// AlertDialog semantics used by the existing keyboard and route tests while
/// matching the compact device design (34px-free title row, close action,
/// 20px radius and soft fields).
class DeviceModalFrame extends StatelessWidget {
  const DeviceModalFrame({
    super.key,
    required this.title,
    required this.child,
    required this.actions,
    this.onClose,
    this.closeTooltip,
    this.width = 434,
    this.contentMaxWidth = 374,
  });

  final String title;
  final Widget child;
  final List<Widget> actions;
  final VoidCallback? onClose;
  final String? closeTooltip;
  final double width;
  final double contentMaxWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      backgroundColor: colors.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      elevation: AppTokens.elevationDialog,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titlePadding: const EdgeInsets.fromLTRB(30, 24, 18, 0),
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.titleLarge?.copyWith(
                fontSize: 19,
                fontWeight: FontWeight.w600,
                height: 1.25,
                color: colors.textPrimary,
              ),
            ),
          ),
          if (onClose != null)
            IconButton(
              tooltip: closeTooltip,
              onPressed: onClose,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.close_rounded,
                size: 20,
                color: colors.textMuted,
              ),
            ),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(30, 16, 30, 0),
      content: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: contentMaxWidth),
        child: SizedBox(width: width - 60, child: child),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(30, 24, 30, 24),
      actionsOverflowDirection: VerticalDirection.down,
      actionsAlignment: MainAxisAlignment.end,
      actions: actions,
    );
  }
}

class DeviceFieldLabel extends StatelessWidget {
  const DeviceFieldLabel(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          height: 1.3,
          color: colors.textPrimary,
        ),
      ),
    );
  }
}

InputDecoration deviceInputDecoration(
  BuildContext context, {
  String? helperText,
  String? errorText,
  String? hintText,
}) {
  final colors = P2WlanColors.of(context);
  final radius = BorderRadius.circular(9);
  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: color, width: width),
      );
  return InputDecoration(
    hintText: hintText,
    hintStyle: TextStyle(fontSize: 14, color: colors.textMuted),
    helperText: helperText,
    helperStyle: TextStyle(fontSize: 13, height: 1.45, color: colors.textMuted),
    helperMaxLines: 3,
    errorText: errorText,
    errorStyle: TextStyle(fontSize: 12, color: colors.dangerText),
    filled: true,
    fillColor: colors.surfaceMuted,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
    border: border(Colors.transparent),
    enabledBorder: border(Colors.transparent),
    focusedBorder: border(colors.focus, 1.5),
    errorBorder: border(colors.dangerBorder),
    focusedErrorBorder: border(colors.dangerText, 1.5),
    disabledBorder: border(Colors.transparent),
  );
}

ButtonStyle deviceSoftButtonStyle(BuildContext context) {
  final colors = P2WlanColors.of(context);
  return TextButton.styleFrom(
    foregroundColor: colors.textPrimary,
    backgroundColor: colors.surfaceMuted,
    minimumSize: const Size(0, 36),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.compact,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    textStyle: Theme.of(context).textTheme.bodySmall
        ?.copyWith(fontSize: 13, fontWeight: FontWeight.w500),
  );
}

ButtonStyle devicePrimaryButtonStyle(BuildContext context) {
  return FilledButton.styleFrom(
    minimumSize: const Size(0, 36),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.compact,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    textStyle: Theme.of(context).textTheme.bodySmall
        ?.copyWith(fontSize: 13, fontWeight: FontWeight.w600),
  );
}

Widget deviceSoftAction({
  Key? key,
  required String label,
  required VoidCallback? onPressed,
}) => Builder(
  builder: (context) => TextButton(
    key: key,
    onPressed: onPressed,
    style: deviceSoftButtonStyle(context),
    child: Text(label),
  ),
);

Widget devicePrimaryAction({
  Key? key,
  required String label,
  required VoidCallback? onPressed,
}) => Builder(
  builder: (context) => FilledButton(
    key: key,
    onPressed: onPressed,
    style: devicePrimaryButtonStyle(context),
    child: Text(label),
  ),
);

/// Soft read-only field used to show the wake target and selected proxy.
class DeviceReadOnlyField extends StatelessWidget {
  const DeviceReadOnlyField({super.key, required this.value, this.trailing});

  final Widget value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 39),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        children: [
          Expanded(child: value),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );
  }
}
