import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// The ChordChat mark: a guitar string that bends up into a chat bubble.
///
/// Drawn as a vector so it stays sharp at any size and needs no image asset.
class ChordChatLogo extends StatelessWidget {
  const ChordChatLogo({super.key, this.size = 32, this.color = AppColors.primary});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'ChordChat',
      image: true,
      child: CustomPaint(
        size: Size.square(size),
        painter: _ChordChatLogoPainter(color),
      ),
    );
  }
}

class _ChordChatLogoPainter extends CustomPainter {
  _ChordChatLogoPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // Path drawn on a 100 x 100 grid, then scaled.
    final s = size.width / 100;
    canvas.scale(s, s);
    final path = Path()
      // The string, coming in from the left...
      ..moveTo(2, 50)
      ..lineTo(21, 50)
      // ...bends up into the bubble's left side.
      ..quadraticBezierTo(27, 50, 27, 44)
      ..lineTo(27, 33)
      ..quadraticBezierTo(27, 26, 34, 26)
      ..lineTo(67, 26)
      ..quadraticBezierTo(74, 26, 74, 33)
      ..lineTo(74, 57)
      ..quadraticBezierTo(74, 64, 67, 64)
      ..lineTo(51, 64)
      // Tail
      ..quadraticBezierTo(47, 64, 45, 67)
      ..quadraticBezierTo(41, 73, 36, 74)
      ..quadraticBezierTo(39, 70, 38.5, 64)
      ..quadraticBezierTo(27, 64, 27, 55);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_ChordChatLogoPainter old) => old.color != color;
}

/// Logo mark plus the "ChordChat" word, for headers.
class ChordChatWordmark extends StatelessWidget {
  const ChordChatWordmark({super.key, this.markSize = 36, this.fontSize = 19});

  final double markSize;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ChordChatLogo(size: markSize),
        const SizedBox(width: 8),
        Text.rich(
          TextSpan(children: [
            const TextSpan(text: 'Chord'),
            TextSpan(
                text: 'Chat',
                style: const TextStyle(color: AppColors.primaryText)),
          ]),
          style: TextStyle(
            fontFamily: AppFonts.display,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: AppColors.textPrimary,
          ),
        ),
      ],
    );
  }
}
