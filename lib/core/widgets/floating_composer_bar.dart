import 'package:flutter/material.dart';
import 'arabic_menu.dart';
import '../../features/voice/presentation/voice_input_dialog.dart';

import '../theme/app_colors.dart';

/// Floating pill input bar shared by Home Chat and Agent Companion views.
class FloatingComposerBar extends StatefulWidget {
  const FloatingComposerBar({
    super.key,
    required this.hintText,
    this.onSubmitted,
    this.onAddTap,
    this.onSubmitChecked,
    this.onStop,
    this.onVoiceTap,
    this.voiceEnabled = false,
  }) : assert(onSubmitted != null || onSubmitChecked != null);

  final String hintText;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onAddTap;
  final bool Function(String)? onSubmitChecked;
  final VoidCallback? onStop;
  final VoidCallback? onVoiceTap;
  final bool voiceEnabled;

  @override
  State<FloatingComposerBar> createState() => _FloatingComposerBarState();
}

class _FloatingComposerBarState extends State<FloatingComposerBar> {
  final TextEditingController _controller = TextEditingController();
  bool _hasText = false;
  bool _voiceOpen = false;

  Future<void> _dictate() async {
    if (_voiceOpen || widget.onStop != null) return;
    _voiceOpen = true;
    try {
      final result = await openVoiceInput(context);
      if (mounted && result != null && widget.onStop == null) {
        final prior = _controller.text;
        _controller.text = prior.trim().isEmpty ? result : "$prior $result";
        _controller.selection =
            TextSelection.collapsed(offset: _controller.text.length);
      }
    } finally {
      _voiceOpen = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_handleTextChanged);
  }

  void _handleTextChanged() {
    final nextHasText = _controller.text.trim().isNotEmpty;
    if (nextHasText != _hasText) {
      setState(() {
        _hasText = nextHasText;
      });
    }
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty || widget.onStop != null) return;
    final checked = widget.onSubmitChecked;
    if (checked != null) {
      if (!checked(text)) return;
    } else {
      widget.onSubmitted!(text);
    }
    if (mounted) _controller.clear();
  }

  @override
  void dispose() {
    _controller.removeListener(_handleTextChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final shadow = isDark ? AppColors.darkShadow : AppColors.lightShadow;
    final primaryText =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
    final secondaryText =
        isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: const BorderRadius.all(Radius.circular(28)),
        border: Border.all(color: border),
        boxShadow: [
          BoxShadow(
            color: shadow,
            blurRadius: 12,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'إرفاق أو أدوات',
            onPressed: widget.onAddTap,
            icon: Icon(Icons.add_rounded, color: primaryText, size: 24),
          ),
          Expanded(
            child: TextField(
              contextMenuBuilder: arabicMenu,
              controller: _controller,
              minLines: 1,
              maxLines: 5,
              keyboardType: TextInputType.multiline,
              textAlign: TextAlign.center,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _submit(),
              style: TextStyle(color: primaryText, fontSize: 15),
              decoration: InputDecoration(
                hintText: widget.hintText,
                hintStyle: TextStyle(color: secondaryText, fontSize: 15),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
              ),
            ),
          ),
          SizedBox(
            width: 48,
            height: 48,
            child: Center(
              child: widget.onStop != null
                  ? IconButton(
                      tooltip: 'إيقاف الرد',
                      onPressed: widget.onStop,
                      icon: Icon(Icons.stop_circle_rounded,
                          size: 32, color: primaryText),
                    )
                  : _hasText
                      ? Tooltip(
                          message: 'إرسال',
                          child: Material(
                            color: primaryText,
                            shape: const CircleBorder(),
                            child: InkWell(
                              onTap: _submit,
                              customBorder: const CircleBorder(),
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 18,
                                  color: isDark
                                      ? AppColors.darkBackground
                                      : AppColors.lightBackground,
                                ),
                              ),
                            ),
                          ),
                        )
                      : IconButton(
                          tooltip: 'إدخال صوتي',
                          onPressed: widget.voiceEnabled
                              ? _dictate
                              : widget.onVoiceTap,
                          icon: Icon(
                            Icons.mic_none_rounded,
                            color: primaryText,
                            size: 22,
                          ),
                        ),
            ),
          ),
        ],
      ),
    );
  }
}
