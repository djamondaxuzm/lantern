import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// Use actual SDK fonts in responsive tests, not the test-only Ahem font.
Future<void> loadPreviewFonts() async {
  final configFile = File('.dart_tool/package_config.json').absolute;
  final config =
      jsonDecode(await configFile.readAsString()) as Map<String, dynamic>;
  final flutterPackage = (config['packages'] as List)
      .cast<Map<String, dynamic>>()
      .firstWhere((package) => package['name'] == 'flutter');
  final sdk = Directory.fromUri(
    configFile.uri.resolve(flutterPackage['rootUri'] as String),
  ).parent.parent.uri;
  Future<void> loadFont(String family, String fileName) async {
    final font = File.fromUri(
      sdk.resolve('bin/cache/artifacts/material_fonts/$fileName'),
    );
    final loader = FontLoader(family);
    loader.addFont(
      Future.value(ByteData.sublistView(await font.readAsBytes())),
    );
    await loader.load();
  }

  await loadFont('Roboto', 'Roboto-Regular.ttf');
  await loadFont('MaterialIcons', 'MaterialIcons-Regular.otf');
  await loadFont(
    'packages/material_ui/MaterialIcons',
    'MaterialIcons-Regular.otf',
  );
}
