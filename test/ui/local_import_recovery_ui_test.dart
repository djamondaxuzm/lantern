import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cashflow/app.dart';
import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/local_files.dart';
import 'package:cashflow/security/automatic_backup.dart';
import 'package:cashflow/security/encrypted_database.dart';
import 'package:cashflow/security/portable_backup.dart';
import 'package:cashflow/ui/automatic_backup_dialog.dart';
import 'package:cashflow/ui/ofx_import_dialog.dart';
import 'package:cashflow/ui/import_export_dialogs.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test_vault.dart';
import 'preview_fonts.dart';

class _Files extends LocalFiles {
  @override
  Future<LocalFileData?> open({
    required String title,
    required List<String> extensions,
    required int maxBytes,
  }) async => LocalFileData(
    'synthetic.ofx',
    Uint8List.fromList(
      utf8.encode(
        '<OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><CURDEF>USD</CURDEF><BANKACCTFROM><BANKID>123</BANKID><ACCTID>45678</ACCTID></BANKACCTFROM><BANKTRANLIST><STMTTRN><TRNTYPE>DEBIT</TRNTYPE><DTPOSTED>20261201</DTPOSTED><TRNAMT>-12.34</TRNAMT><FITID>fixture1</FITID><NAME>Synthetic coffee shop</NAME></STMTTRN></BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>',
      ),
    ),
  );
}

class _CsvFiles extends LocalFiles {
  int calls = 0;
  @override
  Future<LocalFileData?> open({
    required String title,
    required List<String> extensions,
    required int maxBytes,
  }) async {
    final first = ++calls == 1;
    return LocalFileData(
      first ? 'first.csv' : 'reordered.csv',
      Uint8List.fromList(
        utf8.encode(
          first
              ? 'Date,Description,Amount\n12/01/2026,First shop,-12.34\n'
              : 'Amount,Date,Description\n-45.67,12/02/2026,Second shop\n',
        ),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);
  final boundary = GlobalKey();
  Future<void> size(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> settle(WidgetTester tester) async {
    final timer = Stopwatch()..start();
    await tester.pump();
    while (find.byType(LinearProgressIndicator).evaluate().isNotEmpty) {
      if (timer.elapsed > const Duration(seconds: 15))
        throw StateError('Tool did not finish.');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> capture(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final folder = await Directory('outputs/previews')
          .create(recursive: true);
      await File('${folder.path}/$name')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  Future<void> host(WidgetTester tester, Widget widget) => tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: lanternTheme(),
        home: Scaffold(body: widget),
      ),
    ),
  );
  testWidgets(
    'OFX phone preview requires account selection and displays exact signed money without overflow',
    (tester) async {
      await size(tester);
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('lantern-ofx-ui-'),
      ))!;
      final c = (await tester.runAsync(
        () => AppController.open(
          directory: dir.path,
          demo: false,
          now: DateTime(2026, 12, 5),
          vault: TestVault(),
        ),
      ))!;
      await tester.runAsync(
        () => c.addAccount(
          name: 'Checking',
          institution: 'Fixture',
          kind: AccountKind.checking,
          openingBalanceMinor: 0,
        ),
      );
      try {
        await host(tester, OfxImportDialog(controller: c, files: _Files()));
        await tester.tap(find.text('Choose OFX / QFX file'));
        await settle(tester);
        expect(find.text('Statement account'), findsOneWidget);
        expect(c.entries, isEmpty);
        await tester.tap(find.text('Review statement'));
        await settle(tester);
        expect(
          find.textContaining(
            'Choose a file, statement, and destination account',
          ),
          findsOneWidget,
        );
        final selector = find.ancestor(
          of: find.text('Import into manual account'),
          matching: find.byType(DropdownButtonFormField<String>),
        );
        await tester.ensureVisible(selector);
        await tester.tap(selector);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Checking (checking)').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Review statement'));
        await settle(tester);
        expect(find.textContaining('1 selected ·'), findsOneWidget);
        expect(find.text('Synthetic coffee shop'), findsOneWidget);
        expect(find.textContaining('12.34'), findsOneWidget);
        await capture(tester, 'ofx-import-phone.png');
        expect(c.entries, isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        var finished = false;
        final close = c.close()..then((_) => finished = true);
        final timer = Stopwatch()..start();
        while (!finished) {
          if (timer.elapsed > const Duration(seconds: 15))
            throw StateError('Controller did not close.');
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await close;
        c.dispose();
        await tester.runAsync(() => dir.delete(recursive: true));
      }
    },
  );
  testWidgets(
    'corrupt optional CSV profiles cannot retain old mappings for a reordered new file',
    (tester) async {
      await size(tester);
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('lantern-csv-profile-ui-'),
      ))!;
      final vault = TestVault();
      final c = (await tester.runAsync(
        () => AppController.open(
          directory: dir.path,
          demo: false,
          now: DateTime(2026, 12, 5),
          vault: vault,
        ),
      ))!;
      await tester.runAsync(
        () => c.addAccount(
          name: 'Checking',
          institution: 'Fixture',
          kind: AccountKind.checking,
          openingBalanceMinor: 0,
        ),
      );
      try {
        await host(tester, CsvImportDialog(controller: c, files: _CsvFiles()));
        await tester.tap(find.text('Choose CSV file'));
        await settle(tester);
        await tester.runAsync(() async {
          final key = base64Decode(
            vault.values['cashflow.database.v1.personal']!,
          );
          final db = openEncryptedDatabase(
            c.databasePath,
            key,
            validateLegacy: (_) {},
          );
          try {
            db.execute(
              "INSERT INTO csv_mapping_profiles(id,profile_json) VALUES('corrupt-fixture','{}')",
            );
          } finally {
            db.close();
            key.fillRange(0, key.length, 0);
          }
        });
        await tester.ensureVisible(find.text('Choose another file'));
        await tester.tap(find.text('Choose another file'));
        await settle(tester);
        expect(
          find.textContaining('Saved mappings could not be read'),
          findsOneWidget,
        );
        await tester.tap(find.text('Review import'));
        await settle(tester);
        expect(find.text('Second shop'), findsOneWidget);
        expect(find.textContaining('45.67'), findsOneWidget);
        expect(find.textContaining('1 selected ·'), findsOneWidget);
        expect(c.entries, isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        var finished = false;
        final close = c.close()..then((_) => finished = true);
        final timer = Stopwatch()..start();
        while (!finished) {
          if (timer.elapsed > const Duration(seconds: 15))
            throw StateError('Controller did not close.');
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await close;
        c.dispose();
        await tester.runAsync(() => dir.delete(recursive: true));
      }
    },
  );
  testWidgets(
    'automatic backup phone setup is opt-in and clearly explains open-app cadence',
    (tester) async {
      await size(tester);
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('lantern-backup-ui-'),
      ))!;
      Future<PortableBackupInfo> unused(String p, String s) =>
          throw StateError('No backup may run before opt-in.');
      final service = AutomaticBackupService(
        appDirectory: dir.path,
        workspaceId: 'synthetic',
        workspaceKind: 'personal',
        vault: TestVault(),
        exportBackup: unused,
        inspectBackup: unused,
      );
      try {
        await host(tester, AutomaticBackupDialog(service: service));
        await settle(tester);
        expect(find.text('Off'), findsOneWidget);
        expect(
          find.textContaining('does not run a background service'),
          findsOneWidget,
        );
        expect(find.text('Save and verify backup'), findsOneWidget);
        expect(find.text('Turn off'), findsNothing);
        await capture(tester, 'automatic-backup-phone.png');
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await service.settle();
        await tester.runAsync(() => dir.delete(recursive: true));
      }
    },
  );
}
