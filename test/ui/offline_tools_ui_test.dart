import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cashflow/app_controller.dart';
import 'package:cashflow/app.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/local_files.dart';
import 'package:cashflow/ui/backup_dialogs.dart';
import 'package:cashflow/ui/import_export_dialogs.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test_vault.dart';
import 'preview_fonts.dart';

void _mark(String phase) {
  final directory = Directory('outputs/validation');
  directory.createSync(recursive: true);
  File('${directory.path}/offline-ui-phases.log').writeAsStringSync(
    '${DateTime.now().toIso8601String()} $phase\n',
    mode: FileMode.append,
    flush: true,
  );
}

class FakeLocalFiles extends LocalFiles {
  FakeLocalFiles(this.name, this.input);
  final String name;
  final Uint8List input;
  Uint8List? saved;
  @override
  Future<LocalFileData?> open({
    required String title,
    required List<String> extensions,
    required int maxBytes,
  }) async => LocalFileData(name, Uint8List.fromList(input));
  @override
  Future<Uri?> save({
    required String name,
    required Uint8List bytes,
    required String mimeType,
  }) async {
    saved = Uint8List.fromList(bytes);
    return Uri.file('/synthetic/$name');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    _mark('fonts:start');
    await loadPreviewFonts();
    _mark('fonts:done');
  });
  final today = DateTime(2026, 12, 4);
  final boundary = GlobalKey();
  final closedControllers = <AppController>{};

  Future<AppController> prepare(WidgetTester tester) async {
    _mark('prepare:start');
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    return (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('lantern-offline-ui-');
      final c = await AppController.open(
        directory: dir.path,
        demo: false,
        now: today,
        vault: TestVault(),
      );
      await c.addAccount(
        name: 'Checking',
        institution: '',
        kind: AccountKind.checking,
        openingBalanceMinor: 100000,
      );
      _mark('prepare:controller-ready');
      addTearDown(() async {
        _mark('teardown:close-start');
        if (!closedControllers.contains(c)) {
          await c.close();
        }
        _mark('teardown:close-done');
        c.dispose();
        await dir.delete(recursive: true);
        _mark('teardown:directory-deleted');
      });
      return c;
    }))!;
  }

  Future<void> host(
    WidgetTester tester,
    Future<void> Function(BuildContext) action,
  ) async {
    _mark('host:start');
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          theme: lanternTheme(),
          debugShowCheckedModeBanner: false,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => action(context),
                  child: const Text('Open tool'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open tool'));
    await tester.pumpAndSettle();
    _mark('host:done');
  }

  Future<void> settle(WidgetTester tester, AppController c) async {
    _mark('settle:start');
    final timer = Stopwatch()..start();
    await tester.pump();
    while (c.saving ||
        c.loading ||
        find.byType(LinearProgressIndicator).evaluate().isNotEmpty) {
      if (timer.elapsed > const Duration(seconds: 20))
        throw StateError('Local tool did not finish.');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    _mark('settle:worker-idle');
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 3),
    );
    _mark('settle:frames-idle');
    expect(tester.takeException(), isNull);
  }

  Future<void> finishWorkerFuture(
    WidgetTester tester,
    Future<void> operation,
  ) async {
    var done = false;
    Object? failure;
    operation.then(
      (_) => done = true,
      onError: (Object error) {
        failure = error;
        done = true;
      },
    );
    final timer = Stopwatch()..start();
    while (!done) {
      if (timer.elapsed > const Duration(seconds: 20))
        throw StateError('Worker operation did not finish.');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    if (failure != null) throw failure!;
    await operation;
  }

  Future<void> capture(WidgetTester tester, String name) async {
    _mark('capture:$name:start');
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory('outputs/previews').create(recursive: true);
      await File('outputs/previews/$name')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
    _mark('capture:$name:done');
  }

  testWidgets(
    'CSV column mapping, review, commit and exact replay work at 390px',
    (tester) async {
      _mark('test:csv-mapping:start');
      final c = await prepare(tester);
      final files = FakeLocalFiles(
        'statement.csv',
        Uint8List.fromList(
          utf8.encode(
            'Date,Description,Amount\n12/04/2026,Payroll,1000.00\n12/04/2026,Local store,-25.00\n',
          ),
        ),
      );
      await host(
        tester,
        (context) => showCsvImportDialog(context, c, files: files),
      );
      await tester.tap(find.text('Choose CSV file'));
      await settle(tester, c);
      expect(find.textContaining('2 records'), findsOneWidget);
      await capture(tester, 'csv-columns-390.png');
      await tester.tap(find.text('Review import'));
      await settle(tester, c);
      expect(find.textContaining('2 selected'), findsWidgets);
      await capture(tester, 'csv-review-390.png');
      await tester.tap(find.text('Import 2 selected'));
      await settle(tester, c);
      expect(find.byType(CsvImportDialog), findsNothing);
      expect(c.report.incomeMinor, 100000);
      expect(c.report.expenseMinor, 2500);
      expect(c.netWorth.netMinor, 197500);
      await tester.tap(find.text('Open tool'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose CSV file'));
      await settle(tester, c);
      await tester.tap(find.text('Review import'));
      await settle(tester, c);
      expect(find.textContaining('2 already imported'), findsOneWidget);
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Import 0 selected'),
      );
      expect(button.onPressed, isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.netWorth.netMinor, 197500);
      _mark('test:csv-mapping:done');
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets('CSV duplicate row needs explicit confirmation before saving', (
    tester,
  ) async {
    _mark('test:csv-duplicate:start');
    final c = await prepare(tester);
    await tester.runAsync(
      () => c.addEntry(
        accountId: c.accounts.single.id,
        occurredOn: today,
        payee: 'Local store',
        category: 'Food',
        kind: FlowKind.expense,
        amountMinor: -2500,
      ),
    );
    final files = FakeLocalFiles(
      'second-statement.csv',
      Uint8List.fromList(
        utf8.encode('Date,Description,Amount\n12/04/2026,Local store,-25.00\n'),
      ),
    );
    await host(
      tester,
      (context) => showCsvImportDialog(context, c, files: files),
    );
    await tester.tap(find.text('Choose CSV file'));
    await settle(tester, c);
    await tester.tap(find.text('Review import'));
    await settle(tester, c);
    expect(find.textContaining('Possible duplicate'), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('Import a similar transaction?'), findsOneWidget);
    await tester.tap(find.text('Keep excluded'));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byType(Checkbox).first).value, isFalse);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import this row'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import 1 selected'));
    await settle(tester, c);
    expect(c.report.expenseMinor, 5000);
    expect(c.accounts.single.balanceMinor, 95000);
    _mark('test:csv-duplicate:done');
  }, timeout: const Timeout(Duration(seconds: 45)));

  testWidgets(
    'backup UI rejects wrong password then restores a separate verified copy at 390px',
    (tester) async {
      _mark('test:backup:start');
      final c = await prepare(tester);
      const password = 'a long synthetic recovery passphrase';
      final backup = (await tester.runAsync(() => c.exportBackup(password)))!;
      _mark('backup:exported');
      await tester.runAsync(
        () => c.addEntry(
          accountId: c.accounts.single.id,
          occurredOn: today,
          payee: 'After backup',
          category: 'Other',
          kind: FlowKind.expense,
          amountMinor: -100,
        ),
      );
      final files = FakeLocalFiles('example.lantern-backup', backup);
      final originalPath = c.databasePath;
      await host(tester, (context) async {
        await showRestoreBackupDialog(context, controller: c, files: files);
      });
      await tester.tap(find.text('Choose backup file'));
      await settle(tester, c);
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'Backup passphrase',
      );
      await tester.enterText(field, 'incorrect long password');
      await tester.tap(find.text('Verify backup'));
      await settle(tester, c);
      _mark('backup:wrong-password-rejected');
      expect(find.textContaining('could not be unlocked'), findsOneWidget);
      expect(c.databasePath, originalPath);
      await tester.enterText(field, password);
      await tester.tap(find.text('Verify backup'));
      await settle(tester, c);
      expect(find.text('Verified personal backup'), findsOneWidget);
      _mark('backup:verified');
      await capture(tester, 'restore-backup-390.png');
      final restoreAction = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Open recovered copy'),
          )
          .onPressed!;
      restoreAction();
      restoreAction();
      _mark('backup:restore-triggered-twice');
      await settle(tester, c);
      _mark('backup:restore-settled');
      expect(find.byType(RestoreBackupDialog), findsNothing);
      expect(c.isRecoveredWorkspace, isTrue);
      expect(c.databasePath, isNot(originalPath));
      expect(c.accounts.single.balanceMinor, 100000);
      expect(await tester.runAsync(c.getRecoveredWorkspaces), hasLength(1));
      _mark('backup:recovered-list-read');
      await finishWorkerFuture(tester, c.switchDataMode(false));
      _mark('backup:returned-main');
      expect(c.databasePath, originalPath);
      expect(c.accounts.single.balanceMinor, 99900);
      // Repositories opened by the restore UI own fake-zone callbacks. Drain
      // their close response before teardown enters its real async zone.
      await finishWorkerFuture(tester, c.close());
      // Do not await this cached fake-zone future again from real-zone teardown.
      closedControllers.add(c);
      _mark('test:backup:done');
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
