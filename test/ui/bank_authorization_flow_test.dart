import 'dart:async';

import 'package:cashflow/domain/bank_connection_preview.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/ui/bank_connection_dialogs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final _link = Uri.parse(
  'https://secure.plaid.com:443/link/synthetic-session?token=synthetic',
);

BankConnectionPreview _preview() => BankConnectionPreview(
  connectionId: 'synthetic-bank',
  accounts: [
    BankAccountSnapshot(
      id: 'checking',
      name: 'Example checking',
      institution: 'Example bank',
      currency: 'USD',
      kind: AccountKind.checking,
      balanceMinor: 10000,
      balanceAt: DateTime(2026, 12, 6),
      transactions: const [],
    ),
  ],
);

Future<void> _show(
  WidgetTester tester,
  BankAuthorizationDialog dialog, {
  Future<void> Function(BuildContext, BankConnectionPreview?)? onResult,
}) async {
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: FilledButton(
            onPressed: () async {
              final result = await showDialog<BankConnectionPreview>(
                context: context,
                barrierDismissible: false,
                builder: (_) => dialog,
              );
              if (context.mounted) await onResult?.call(context, result);
            },
            child: const Text('Start authorization'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Start authorization'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  tearDown(() {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  testWidgets(
    'browser and network retries reuse one link and require explicit import',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final opened = <Uri>[];
      var checks = 0;
      var imports = 0;
      await _show(
        tester,
        BankAuthorizationDialog(
          authorizationLink: _link,
          openAuthorization: (uri) async {
            opened.add(uri);
            return opened.length > 1;
          },
          checkCompletion: () async {
            checks++;
            if (checks == 1) throw StateError('synthetic network failure');
            return _preview();
          },
          errorMessage: () => 'Connection unavailable. Try again.',
        ),
        onResult: (context, result) async {
          if (result == null) return;
          await showDialog<void>(
            context: context,
            builder: (_) => BankAccountPicker(
              preview: result,
              onConfirm: (keys, kinds) async {
                expect(keys, {_preview().accounts.single.accountKey});
                expect(kinds.values.single, AccountKind.checking);
                imports++;
              },
              errorMessage: () => null,
            ),
          );
        },
      );
      expect(find.text('Retry browser'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Retry browser'));
      await tester.pumpAndSettle();
      expect(opened, [_link, _link]);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('Connection unavailable. Try again.'), findsOneWidget);
      expect(imports, 0);
      await tester.tap(find.text('Check again'));
      await tester.pumpAndSettle();
      expect(checks, 2);
      expect(opened.length, 2);
      expect(find.byType(BankAccountPicker), findsOneWidget);
      expect(imports, 0);
      await tester.tap(find.byKey(const ValueKey('confirm-bank-accounts')));
      await tester.pumpAndSettle();
      expect(imports, 1);
      expect(find.byType(BankAccountPicker), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('pausing stops polls and returning checks immediately', (
    tester,
  ) async {
    var checks = 0;
    BankConnectionPreview? completed;
    await _show(
      tester,
      BankAuthorizationDialog(
        authorizationLink: _link,
        openAuthorization: (_) async => true,
        checkCompletion: () async {
          checks++;
          return _preview();
        },
        errorMessage: () => null,
      ),
      onResult: (_, result) async => completed = result,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 30));
    expect(checks, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(checks, 1);
    expect(completed?.connectionId, 'synthetic-bank');
    expect(find.byType(BankAuthorizationDialog), findsNothing);
  });

  testWidgets('in-flight completion waits for foreground without overlap', (
    tester,
  ) async {
    final pending = Completer<BankConnectionPreview?>();
    var checks = 0;
    BankConnectionPreview? completed;
    await _show(
      tester,
      BankAuthorizationDialog(
        checkCompletion: () {
          checks++;
          return pending.future;
        },
        openAuthorization: (_) async => throw StateError('not expected'),
        errorMessage: () => null,
      ),
      onResult: (_, result) async => completed = result,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    pending.complete(_preview());
    await tester.pump();
    expect(checks, 1);
    expect(completed, isNull);
    expect(find.byType(BankAuthorizationDialog), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(completed, isNotNull);
    expect(checks, 1);
  });

  testWidgets('return during browser launch checks once launch settles', (
    tester,
  ) async {
    final opened = Completer<bool>();
    var checks = 0;
    await _show(
      tester,
      BankAuthorizationDialog(
        authorizationLink: _link,
        openAuthorization: (_) => opened.future,
        checkCompletion: () async {
          checks++;
          return _preview();
        },
        errorMessage: () => null,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(checks, 0);
    opened.complete(true);
    await tester.pumpAndSettle();
    expect(checks, 1);
    expect(find.byType(BankAuthorizationDialog), findsNothing);
  });

  testWidgets('finish later ignores late replies and disposes polling', (
    tester,
  ) async {
    final pending = Completer<BankConnectionPreview?>();
    var checks = 0;
    final results = <BankConnectionPreview?>[];
    await _show(
      tester,
      BankAuthorizationDialog(
        checkCompletion: () {
          checks++;
          return pending.future;
        },
        openAuthorization: (_) async => true,
        errorMessage: () => null,
      ),
      onResult: (_, result) async => results.add(result),
    );
    await tester.tap(find.text('Finish later'));
    await tester.pumpAndSettle();
    pending.complete(_preview());
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(minutes: 5));
    expect(results, [null]);
    expect(checks, 1);
    expect(find.text('Start authorization'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('automatic checks are bounded but manual recovery still works', (
    tester,
  ) async {
    var checks = 0;
    await _show(
      tester,
      BankAuthorizationDialog(
        checkCompletion: () async {
          checks++;
          return checks > 2 ? _preview() : null;
        },
        openAuthorization: (_) async => true,
        errorMessage: () => null,
        maxAutomaticChecks: 2,
      ),
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(checks, 2);
    expect(
      find.textContaining('Automatic checks have paused.'),
      findsOneWidget,
    );
    await tester.pump(const Duration(minutes: 5));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(checks, 2);
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(checks, 3);
    expect(find.byType(BankAuthorizationDialog), findsNothing);
  });

  testWidgets('time spent away counts toward the automatic check window', (
    tester,
  ) async {
    var now = DateTime(2026, 12, 6, 12);
    var checks = 0;
    await _show(
      tester,
      BankAuthorizationDialog(
        authorizationLink: _link,
        openAuthorization: (_) async => true,
        checkCompletion: () async {
          checks++;
          return null;
        },
        errorMessage: () => null,
        now: () => now,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    now = now.add(const Duration(minutes: 4));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(checks, 0);
    expect(
      find.textContaining('Automatic checks have paused.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Finish later'));
    await tester.pumpAndSettle();
  });

  testWidgets('unsafe authorization addresses never reach the browser', (
    tester,
  ) async {
    for (final address in [
      'http://secure.plaid.com/link/example',
      'https://plaid.com.attacker.example/link/example',
      'https://user@secure.plaid.com/link/example',
      'https://secure.plaid.com:444/link/example',
      'https://secure.plaid.com/link/example%0aextra',
    ]) {
      var opens = 0;
      await _show(
        tester,
        BankAuthorizationDialog(
          authorizationLink: Uri.parse(address),
          openAuthorization: (_) async {
            opens++;
            return true;
          },
          checkCompletion: () async => null,
          errorMessage: () => null,
        ),
      );
      expect(opens, 0);
      expect(
        find.textContaining('This authorization address was rejected.'),
        findsOneWidget,
      );
      expect(find.text('Open bank sign-in'), findsNothing);
      await tester.tap(find.text('Finish later'));
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });
}
