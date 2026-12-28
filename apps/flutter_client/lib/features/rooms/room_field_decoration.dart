import 'package:flutter/material.dart';

import '../../app/p2wlan_colors.dart';

/// Shared quiet form-field treatment for room dialogs.
InputDecoration softRoomFieldDecoration(
  BuildContext context, {
  String? label,
  String? helper,
  Widget? suffixIcon,
}) {
  final colors = P2WlanColors.of(context);
  final theme = Theme.of(context);
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(9),
    borderSide: BorderSide.none,
  );
  return InputDecoration(
    labelText: label,
    floatingLabelBehavior: FloatingLabelBehavior.always,
    labelStyle: TextStyle(fontSize: 12, color: colors.textSecondary),
    floatingLabelStyle: TextStyle(fontSize: 12, color: colors.textSecondary),
    helperText: helper,
    helperMaxLines: 8,
    helperStyle: TextStyle(fontSize: 12, color: colors.textSecondary),
    errorMaxLines: 8,
    suffixIcon: suffixIcon,
    counterText: '',
    filled: true,
    fillColor: colors.surfaceMuted,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    border: border,
    enabledBorder: border,
    disabledBorder: border,
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(9),
      borderSide: BorderSide(color: theme.colorScheme.primary, width: 1.5),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(9),
      borderSide: BorderSide(color: colors.dangerText, width: 1),
    ),
    focusedErrorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(9),
      borderSide: BorderSide(color: colors.dangerText, width: 1.5),
    ),
  );
}
