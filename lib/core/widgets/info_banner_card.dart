import 'package:flutter/material.dart';

/// Reusable minimalist card banner shared by feature module panels.
class InfoBannerCard extends StatelessWidget {
  const InfoBannerCard({
    super.key,
    required this.text,
    required this.cardBg,
    required this.border,
    required this.textColor,
  });

  final String text;
  final Color cardBg;
  final Color border;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: const BorderRadius.all(Radius.circular(18)),
        border: Border.all(color: border),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 13.5, height: 1.5, color: textColor),
      ),
    );
  }
}
