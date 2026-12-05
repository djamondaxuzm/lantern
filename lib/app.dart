import 'package:material_ui/material_ui.dart';

import 'app_controller.dart';
import 'ui/cashflow_home.dart';

class CashflowApp extends StatelessWidget {
  const CashflowApp({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Lantern',
    debugShowCheckedModeBanner: false,
    theme: lanternTheme(),
    home: CashflowHome(controller: controller),
  );
}

ThemeData lanternTheme() => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF147D72),
    brightness: Brightness.light,
    surface: const Color(0xFFFAFBF8),
  ),
  scaffoldBackgroundColor: const Color(0xFFF3F5F1),
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    fillColor: Colors.white,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  ),
);
