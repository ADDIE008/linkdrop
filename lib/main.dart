import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'pc_screen.dart';
import 'phone_screen.dart';
import 'settings.dart';

void main() => runApp(const LinkDropApp());

class LinkDropApp extends StatelessWidget {
  const LinkDropApp({super.key});

  ThemeData _theme(Brightness brightness) {
    final light = brightness == Brightness.light;
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xFF2457D6),
      brightness: brightness,
      primary: light ? const Color(0xFF2457D6) : null,
      surface: light ? const Color(0xFFF6F7F9) : null,
    );
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: appDark,
      builder: (context, dark, _) => MaterialApp(
        title: 'LinkDrop',
        debugShowCheckedModeBanner: false,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: Platform.isWindows ? const PcScreen() : const PhoneScreen(),
      ),
    );
  }
}
