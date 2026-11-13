import 'package:flutter/material.dart';

/// Phone numbers, emails, barcodes, SKUs and tax IDs are always written
/// left to right - in Arabic mode an RTL field reorders "+961 70 123 456"
/// into something unreadable. They still line up with the rest of the form:
/// right-aligned when the app is in Arabic, left-aligned in English.
TextAlign ltrValueAlign(BuildContext context) =>
    Directionality.of(context) == TextDirection.rtl
        ? TextAlign.right
        : TextAlign.left;

class LtrText extends StatelessWidget {
  const LtrText(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: style,
    textDirection: TextDirection.ltr,
    textAlign: ltrValueAlign(context),
  );
}
