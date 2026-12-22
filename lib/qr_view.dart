import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

class QrView extends StatelessWidget {
  const QrView({super.key, required this.data, this.size = 260});

  final String data;
  final double size;

  @override
  Widget build(BuildContext context) {
    // The white border is part of what a scanner needs.
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(20),
      child: Semantics(
        label: 'Pairing QR code',
        child: CustomPaint(size: Size.square(size), painter: _QrPainter(data)),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.data);

  final String data;

  @override
  void paint(Canvas canvas, Size size) {
    final image = QrImage(QrCode(payload: QrPayload.fromString(data)));
    final cell = size.width / image.moduleCount;
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var row = 0; row < image.moduleCount; row++) {
      for (var column = 0; column < image.moduleCount; column++) {
        if (!image.isDark(row, column)) continue;
        canvas.drawRect(
          // Slight overlap avoids hairline gaps between squares.
          Rect.fromLTWH(column * cell, row * cell, cell + 0.4, cell + 0.4),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.data != data;
}
