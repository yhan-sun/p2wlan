import 'dart:convert';

import 'package:flutter/material.dart';

import '../../app/p2wlan_colors.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/rooms/room_api.dart';
import 'room_strings.dart';

class RoomJoinRequest {
  const RoomJoinRequest(this.code, {this.password, this.invitation});
  final String code;
  final String? password;
  final String? invitation;
}

/// One input supports both existing join formats, with validation before the
/// caller can make a request. Invitation credentials remain in the URI fragment.
class RoomJoinDialog extends StatefulWidget {
  const RoomJoinDialog({
    super.key,
    required this.server,
    required this.onJoin,
    required this.isCurrent,
    this.initial = '',
    this.languageCode = defaultLanguageCode,
  });
  final String server;
  final String initial;
  final String languageCode;
  // A null result means the owning account session is no longer current.
  final Future<FriendRoom?> Function(RoomJoinRequest request) onJoin;
  final bool Function() isCurrent;

  @override
  State<RoomJoinDialog> createState() => _RoomJoinDialogState();
}

class _RoomJoinDialogState extends State<RoomJoinDialog> {
  RoomStrings get _strings => RoomStrings.fromCode(widget.languageCode);
  String _s(String source, [List<Object?> values = const []]) =>
      _strings.text(source, values);
  final _formKey = GlobalKey<FormState>();
  late final _room = TextEditingController(text: widget.initial);
  final _password = TextEditingController();
  final _roomFocus = FocusNode(debugLabel: 'Join room identifier');
  final _passwordFocus = FocusNode(debugLabel: 'Join room password');
  final _errorKey = GlobalKey();

  // Shared room codes are often grouped for readability. Invitation URLs
  // stay untouched except for the outer trim in their existing parsing path.
  static final _codeSeparators = RegExp(r'\s+');
  static final _roomCode = RegExp(r'^[0-9]{8}$');
  String _normalizedCode(String input) => input.replaceAll(_codeSeparators, '');
  bool _obscurePassword = true;
  bool _submitting = false;
  String? _error;

  bool get _isInvitation => _room.text.trim().contains(':');

  @override
  void dispose() {
    _room.dispose();
    _password.dispose();
    _roomFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  String? _validateRoom(String? value) {
    final input = value?.trim() ?? '';
    if (!_isInvitation) {
      return _roomCode.hasMatch(_normalizedCode(input))
          ? null
          : _s("请输入 8 位房间号或完整的邀请链接");
    }
    try {
      RoomInvitation.parse(input, widget.server);
      return null;
    } on RoomException catch (error) {
      return _strings.error(error);
    } on FormatException {
      return _s("邀请链接格式无效");
    }
  }

  String? _validatePassword(String? value) {
    final length = utf8.encode(value ?? '').length;
    return length < 8 || length > 72 ? _s("密码需为 8–72 字节") : null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (_formKey.currentState?.validate() != true) {
      final firstInvalid = _validateRoom(_room.text) != null
          ? _roomFocus
          : _passwordFocus;
      firstInvalid.requestFocus();
      return;
    }
    if (!widget.isCurrent()) {
      _finish(null);
      return;
    }
    final input = _room.text.trim();
    final RoomJoinRequest request;
    if (_isInvitation) {
      final invite = RoomInvitation.parse(input, widget.server);
      request = RoomJoinRequest(invite.code, invitation: invite.token);
    } else {
      request = RoomJoinRequest(
        _normalizedCode(input),
        password: _password.text,
      );
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final room = await widget.onJoin(request);
      if (!mounted) return;
      _finish(widget.isCurrent() ? room : null);
    } catch (error) {
      if (!mounted) return;
      if (!widget.isCurrent()) {
        _finish(null);
        return;
      }
      final message = error is RoomException && error.code == 'room_join'
          ? _isInvitation
                ? _s("无法用此邀请加入。请联系房主确认或索取新链接。")
                : _s("无法加入。请核对房间号和密码，或联系房主。")
          : _strings.error(error);
      setState(() {
        _submitting = false;
        _error = message;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !widget.isCurrent() ||
            _error != message ||
            ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        final target = _errorKey.currentContext;
        if (target != null) {
          Scrollable.ensureVisible(
            target,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          );
        }
      });
    }
  }

  void _finish(FriendRoom? room) {
    final route = ModalRoute.of(context);
    if (route?.isCurrent == true) {
      Navigator.pop(context, room);
    } else if (route != null) {
      // A late result may only dismiss this form, never a newer route.
      Navigator.of(context).removeRoute(route, room);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stacked = MediaQuery.textScalerOf(context).scale(14) > 18;
    return PopScope<FriendRoom>(
      canPop: !_submitting,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
        contentPadding: const EdgeInsets.symmetric(horizontal: 24),
        actionsPadding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
        title: Text(_s("加入房间"), style: Theme.of(context).textTheme.titleLarge),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (stacked) ...[
                    Text(
                      _s("房间号或邀请链接"),
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    const SizedBox(height: 8),
                  ] else ...[
                    Text(
                      _s("输入房间号与密码，或粘贴好友发来的邀请链接。"),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: P2WlanColors.of(context).textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(
                    _s("加入房间会将此账号加入成员名单；加入后请在本机点击“连接本机”建立连接。"),
                    key: const Key('room-join-scope-note'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: P2WlanColors.of(context).textSecondary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    key: const ValueKey('房间号'),
                    controller: _room,
                    focusNode: _roomFocus,
                    enabled: !_submitting,
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    maxLength: 4096,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: _isInvitation
                        ? TextInputAction.go
                        : TextInputAction.next,
                    onFieldSubmitted: (_) {
                      if (_isInvitation) {
                        _submit();
                      } else {
                        _passwordFocus.requestFocus();
                      }
                    },
                    decoration: InputDecoration(
                      labelText: stacked ? null : _s("房间号或邀请链接"),
                      errorMaxLines: 8,
                      hintText: _s("8 位房间号，或 p2wlan://join…"),
                      counterText: '',
                    ),
                    validator: _validateRoom,
                    onChanged: (_) => setState(() => _error = null),
                  ),
                  const SizedBox(height: 16),
                  if (_isInvitation)
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: P2WlanColors.of(context).surfaceMuted,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.link_rounded,
                            size: 18,
                            color: P2WlanColors.of(context).textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _s("使用邀请加入，无需密码。确认后加入当前服务器上的房间。"),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    )
                  else ...[
                    if (stacked) ...[
                      Text(
                        _s("房间密码"),
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(height: 8),
                    ],
                    TextFormField(
                      key: const ValueKey('房间密码'),
                      controller: _password,
                      focusNode: _passwordFocus,
                      enabled: !_submitting,
                      obscureText: _obscurePassword,
                      autocorrect: false,
                      enableSuggestions: false,
                      maxLength: 72,
                      decoration: InputDecoration(
                        labelText: stacked ? null : _s("房间密码"),
                        helperText: _s("请向房主索取房间密码"),
                        helperMaxLines: 6,
                        errorMaxLines: 8,
                        counterText: '',
                        suffixIcon: IconButton(
                          tooltip: _obscurePassword
                              ? _s("显示房间密码")
                              : _s("隐藏房间密码"),
                          onPressed: _submitting
                              ? null
                              : () => setState(
                                  () => _obscurePassword = !_obscurePassword,
                                ),
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                      ),
                      validator: _validatePassword,
                      onChanged: (_) {
                        if (_error != null) setState(() => _error = null);
                      },
                      onFieldSubmitted: (_) => _submit(),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Semantics(
                      key: _errorKey,
                      liveRegion: true,
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: P2WlanColors.of(context).dangerSurface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: P2WlanColors.of(context).dangerBorder,
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              size: 20,
                              color: P2WlanColors.of(context).dangerText,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _error!,
                                style: TextStyle(
                                  color: P2WlanColors.of(context).dangerText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _submitting ? null : () => Navigator.pop(context),
            child: Text(_s("取消")),
          ),
          FilledButton(
            onPressed: _submitting ? null : _submit,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_submitting &&
                    !MediaQuery.disableAnimationsOf(context)) ...[
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      semanticsLabel: _s("正在加入房间"),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Flexible(child: Text(_submitting ? _s("正在加入…") : _s("确认"))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
