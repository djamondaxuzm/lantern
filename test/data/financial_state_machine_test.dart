import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/category_rule_models.dart';
import 'package:cashflow/domain/csv_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

class _ExpectedEntry {
  _ExpectedEntry(
    this.account,
    this.payee,
    this.date,
    this.amount,
    this.kind, {
    this.pending = false,
    this.review = false,
    this.source = 'manual',
    this.providerId,
    this.transfer,
    this.lockedCategory,
  });
  final String account, payee, source;
  final String? providerId;
  String? transfer, lockedCategory;
  DateTime date;
  int amount;
  FlowKind kind;
  bool pending, review;
  bool active = true;
  String id = '';
}

void main() {
  test('separate-process commits cannot tear category previews or partially apply stale changes', () async {
    final executable = Platform.environment['DART_EXECUTABLE'] ?? 'dart';
    final result = await Process.run(
      executable,
      ['run', '--verbosity=error', 'tool/category_snapshot_probe.dart'],
      workingDirectory: Directory.current.path,
      runInShell: Platform.isWindows && executable == 'dart',
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final output =
        jsonDecode((result.stdout as String).trim()) as Map<String, dynamic>;
    expect(output['processes'], 2);
    expect(output['consistentPreviews'], 40);
    expect(output['observedPhases'], ['A', 'B']);
    expect(output['otherProcessEditRejected'], isTrue);
    expect(output['selectedBatchRolledBack'], isTrue);
    expect(output['financialFactsUnchanged'], isTrue);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('seeded mixed-source state machine reconciles facts, reports and signed balances', () async {
    const seed = 0x51a7;
    final random = Random(seed);
    final directory = await Directory.systemTemp.createTemp(
      'lantern-financial-oracle-',
    );
    final path = '${directory.path}${Platform.pathSeparator}synthetic.sqlite';
    var repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    final today = calendarDate(DateTime.now());
    final all = DateRange();
    final expected = <_ExpectedEntry>[];
    final openings = <String, int>{};
    final reported = <String, int>{};
    var step = 'initial';
    DateTime randomDate() =>
        DateTime(today.year, today.month, today.day - random.nextInt(80));
    int randomAmount() =>
        (random.nextBool() ? 1 : -1) * (1 + random.nextInt(250000));
    String iso(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    String decimal(int amount) =>
        '${amount < 0 ? '-' : ''}${amount.abs() ~/ 100}.${(amount.abs() % 100).toString().padLeft(2, '0')}';
    Future<List<LedgerEntry>> entries() async =>
        (await repository.transactions(all, limit: 500)).entries;
    Future<void> bindIds() async {
      final actual = await entries();
      for (final row in expected.where((e) => e.active && e.id.isEmpty)) {
        row.id = actual
            .singleWhere(
              (e) => e.accountId == row.account && e.payee == row.payee,
            )
            .id;
      }
    }

    Future<void> reconcile() async {
      final active = expected.where((e) => e.active).toList();
      final actual = await entries();
      expect(
        actual.map((e) => e.id).toSet(),
        active.map((e) => e.id).toSet(),
        reason: '$seed $step visible IDs',
      );
      for (final wanted in active) {
        final row = actual.singleWhere((e) => e.id == wanted.id);
        expect(
          [
            row.accountId,
            row.payee,
            row.occurredOn,
            row.amountMinor,
            row.kind,
            row.isPending,
            row.needsReview,
          ],
          [
            wanted.account,
            wanted.payee,
            wanted.date,
            wanted.amount,
            wanted.kind,
            wanted.pending,
            wanted.review,
          ],
          reason: '$step ${wanted.payee} facts',
        );
        if (wanted.lockedCategory != null) {
          expect(
            row.category,
            wanted.lockedCategory,
            reason: '$step manual category protection',
          );
          expect(row.categoryLocked, isTrue);
        }
      }
      for (final account in [null, ...openings.keys]) {
        for (final range in [
          all,
          DateRange.forPeriod(ReportPeriod.last30Days, today),
        ]) {
          final included = active
              .where(
                (e) =>
                    (account == null || e.account == account) &&
                    (range.start == null || !e.date.isBefore(range.start!)) &&
                    (range.endExclusive == null ||
                        e.date.isBefore(range.endExclusive!)),
              )
              .toList();
          final counted = included.where(
            (e) => !e.pending && !e.review && e.kind != FlowKind.transfer,
          );
          var income = 0, expense = 0;
          final daily = <DateTime, List<int>>{};
          for (final e in counted) {
            final day = daily.putIfAbsent(e.date, () => [0, 0]);
            if (e.kind == FlowKind.income) {
              income += e.amount;
              day[0] += e.amount;
            } else {
              expense -= e.amount;
              day[1] -= e.amount;
            }
          }
          final report = await repository.report(range, accountId: account);
          expect(
            [report.incomeMinor, report.expenseMinor, report.netMinor],
            [income, expense, income - expense],
            reason: '$step report $account',
          );
          expect(report.pendingCount, included.where((e) => e.pending).length);
          expect(report.reviewCount, included.where((e) => e.review).length);
          expect(
            report.transferCount,
            included.map((e) => e.transfer).whereType<String>().toSet().length,
          );
          expect({
            for (final day in report.daily)
              day.date: [day.incomeMinor, day.expenseMinor],
          }, daily);
          expect(
            report.categories.fold<int>(0, (sum, c) => sum + c.amountMinor),
            expense,
          );
        }
      }
      var assets = 0, debts = 0;
      final accounts = await repository.getAccounts();
      for (final account in accounts) {
        final activity = active
            .where((e) => e.account == account.id && !e.pending)
            .fold<int>(0, (s, e) => s + e.amount);
        final ledger = openings[account.id]! + activity;
        final balance = reported[account.id] ?? ledger;
        expect(
          account.ledgerBalanceMinor,
          ledger,
          reason: '$step ledger balance',
        );
        expect(
          account.balanceMinor,
          balance,
          reason: '$step reported balance precedence',
        );
        if (balance >= 0) {
          assets += balance;
        } else {
          debts -= balance;
        }
      }
      final worth = NetWorthSummary.fromAccounts(accounts);
      expect(
        [worth.assetsMinor, worth.debtsMinor, worth.netMinor],
        [assets, debts, assets - debts],
      );
    }

    try {
      for (var i = 0; i < 3; i++) {
        await repository.addAccount(
          name: 'Synthetic manual $i',
          institution: '',
          kind: AccountKind.values[i],
          openingBalanceMinor: [50000, 120000, -75000][i],
        );
      }
      final accounts = await repository.getAccounts();
      for (final a in accounts) {
        openings[a.id] = a.openingBalanceMinor;
      }
      for (var i = 0; i < 36; i++) {
        final e = _ExpectedEntry(
          accounts[i % 3].id,
          'ManualStore $i',
          randomDate(),
          randomAmount(),
          i.isEven ? FlowKind.income : FlowKind.expense,
          pending: i % 7 == 0,
          lockedCategory: 'Manual protected',
        );
        await repository.addEntry(
          accountId: e.account,
          occurredOn: e.date,
          payee: e.payee,
          category: e.lockedCategory!,
          kind: e.kind,
          amountMinor: e.amount,
          isPending: e.pending,
        );
        expected.add(e);
      }
      await bindIds();
      await repository.addTransfer(
        fromAccountId: accounts[0].id,
        toAccountId: accounts[1].id,
        occurredOn: today,
        amountMinor: 9731,
      );
      for (final row in (await entries()).where(
        (e) => e.kind == FlowKind.transfer,
      )) {
        expected.add(
          _ExpectedEntry(
            row.accountId,
            row.payee,
            today,
            row.accountId == accounts[0].id ? -9731 : 9731,
            FlowKind.transfer,
            transfer: 'manual-pair',
          )..id = row.id,
        );
      }
      await repository.saveCategoryRule(
        const CategoryRule(
          name: 'Store default',
          merchantText: 'Store',
          category: 'Shopping',
        ),
      );
      await repository.saveCategoryRule(
        const CategoryRule(
          name: 'CSV specific',
          merchantText: 'CsvStore',
          category: 'Imported shopping',
        ),
      );
      final csv = StringBuffer('Date,Payee,Amount\n');
      final classifications = <int, CsvRowClassification>{};
      final csvExpected = <_ExpectedEntry>[];
      for (var i = 0; i < 24; i++) {
        final kind = FlowKind.values[i % 3];
        final e = _ExpectedEntry(
          accounts[0].id,
          'CsvStore $i',
          randomDate(),
          randomAmount(),
          kind,
          source: 'csv',
          transfer: kind == FlowKind.transfer ? 'csv-$i' : null,
        );
        csv.writeln('${iso(e.date)},${e.payee},${decimal(e.amount)}');
        classifications[i + 2] = CsvRowClassification(kind: kind);
        csvExpected.add(e);
      }
      final document = await repository.inspectCsv(
        Uint8List.fromList(utf8.encode(csv.toString())),
      );
      const mapping = CsvColumnMapping(
        dateColumn: 0,
        payeeColumn: 1,
        amountColumn: 2,
        dateFormat: CsvDateFormat.iso,
      );
      final csvPreview = await repository.previewCsvImport(
        document,
        accountId: accounts[0].id,
        mapping: mapping,
        classifications: classifications,
      );
      expect(
        (await repository.commitCsvImport(
          csvPreview.id,
          selectedRows: classifications.keys.toSet(),
        )).inserted,
        24,
      );
      expected.addAll(csvExpected);
      await bindIds();
      var tick = 0;
      String? cursor;
      var bankBalance = -12345;
      final fetched = DateTime.now().toUtc().subtract(const Duration(hours: 1));
      BankAccountSnapshot snapshot(
        List<BankTransactionSnapshot> txs, {
        List<String> removed = const [],
      }) => BankAccountSnapshot(
        id: 'synthetic-bank',
        name: 'Synthetic linked',
        institution: 'Synthetic bank',
        currency: 'USD',
        kind: AccountKind.checking,
        balanceMinor: bankBalance,
        balanceAt: fetched.add(Duration(seconds: tick)),
        transactions: txs,
        removedTransactionIds: removed,
        transactionsComplete: false,
      );
      Future<void> sync(
        List<BankTransactionSnapshot> txs, {
        List<String> removed = const [],
      }) async {
        tick++;
        final next = 'cursor-$tick';
        await repository.importBankSnapshot(
          BankSyncBatch(
            connectionId: 'synthetic-item',
            accounts: [snapshot(txs, removed: removed)],
            requestedFrom: DateTime(1900),
            requestedTo: DateTime(today.year, today.month, today.day + 1),
            fetchedAt: fetched.add(Duration(seconds: tick)),
            expectedCursor: cursor,
            nextCursor: next,
          ),
        );
        cursor = next;
      }

      await repository.saveBankConnectionSelection(
        'synthetic-item',
        accountKeys: {snapshot([]).accountKey},
      );
      final bankRows = <BankTransactionSnapshot>[];
      for (var i = 0; i < 40; i++) {
        final ambiguous = i % 10 == 0;
        final amount = randomAmount();
        bankRows.add(
          BankTransactionSnapshot(
            id: 'bank-$i',
            occurredOn: randomDate(),
            amountMinor: amount,
            description: ambiguous
                ? 'Credit card payment BankStore $i'
                : 'BankStore $i',
            isPending: i % 9 == 0,
            kindHint: ambiguous
                ? null
                : (i.isEven ? FlowKind.income : FlowKind.expense),
          ),
        );
      }
      await sync(bankRows);
      final bankAccount = (await repository.getAccounts())
          .singleWhere((a) => a.isLinked)
          .id;
      openings[bankAccount] = 0;
      reported[bankAccount] = bankBalance;
      for (final tx in bankRows) {
        expected.add(
          _ExpectedEntry(
            bankAccount,
            tx.description,
            tx.occurredOn,
            tx.amountMinor,
            tx.kindHint ??
                (tx.amountMinor < 0 ? FlowKind.expense : FlowKind.income),
            pending: tx.isPending,
            review: tx.kindHint == null,
            source: 'bank',
            providerId: tx.id,
          ),
        );
      }
      await bindIds();
      await reconcile();
      for (var operation = 0; operation < 64; operation++) {
        step = 'operation $operation';
        switch (operation % 8) {
          case 0:
            final rows = expected
                .where(
                  (e) => e.source == 'manual' && e.kind != FlowKind.transfer,
                )
                .toList();
            final e = rows[random.nextInt(rows.length)];
            e.amount = randomAmount();
            e.date = randomDate();
            e.pending = !e.pending;
            await repository.updateEntry(
              e.id,
              accountId: e.account,
              occurredOn: e.date,
              payee: e.payee,
              category: e.lockedCategory!,
              kind: e.kind,
              amountMinor: e.amount,
              isPending: e.pending,
            );
          case 1:
            final rules = await repository.listCategoryRules();
            final r = rules[random.nextInt(rules.length)];
            await repository.saveCategoryRule(
              CategoryRule(
                id: r.id,
                name: r.name,
                merchantText: r.merchantText,
                category: 'Category $operation',
                priority: r.priority,
                revision: r.revision,
              ),
            );
          case 2:
            final rules = await repository.listCategoryRules();
            await repository.reorderCategoryRules(
              rules.reversed.map((r) => r.id).toList(),
            );
          case 3:
            final p = await repository.previewCategoryRules();
            if (p.changes.isNotEmpty) {
              final selected = p.changes
                  .where((c) => c.amountMinor.isEven)
                  .map((c) => c.entryId)
                  .toSet();
              if (selected.isEmpty) selected.add(p.changes.first.entryId);
              await repository.commitCategoryRulePreview(
                p.id,
                entryIds: selected,
              );
            }
          case 4:
            final e = csvExpected[random.nextInt(csvExpected.length)];
            e.kind = FlowKind.values[random.nextInt(3)];
            e.transfer = e.kind == FlowKind.transfer ? 'csv-${e.id}' : null;
            e.lockedCategory = 'User CSV choice';
            await repository.classifyCsvEntry(
              e.id,
              kind: e.kind,
              category: e.lockedCategory!,
            );
          case 5:
            final rows = expected
                .where((e) => e.source == 'bank' && e.active)
                .toList();
            final e = rows[random.nextInt(rows.length)];
            e.amount = randomAmount();
            e.pending = false;
            if (e.lockedCategory == null) e.review = false;
            bankBalance = randomAmount();
            reported[bankAccount] = bankBalance;
            await sync([
              BankTransactionSnapshot(
                id: e.providerId!,
                occurredOn: e.date,
                amountMinor: e.amount,
                description: e.payee,
                kindHint: e.kind,
              ),
            ]);
          case 6:
            final rows = expected
                .where((e) => e.source == 'bank' && e.active)
                .toList();
            final e = rows[random.nextInt(rows.length)];
            e.active = false;
            await sync([], removed: [e.providerId!]);
          case 7:
            final rows = expected
                .where((e) => e.source == 'bank' && e.active)
                .toList();
            final e = rows[random.nextInt(rows.length)];
            e.kind = FlowKind.expense;
            e.review = false;
            e.lockedCategory = 'User bank choice';
            await repository.classifyImportedEntry(
              e.id,
              kind: e.kind,
              category: e.lockedCategory!,
            );
        }
        if (operation % 4 == 3) await reconcile();
        if (operation == 31) {
          await repository.close();
          repository = await FinanceRepository.open(
            path,
            allowPlaintextForTesting: true,
          );
          await reconcile();
        }
      }
      step = 'CSV deletion and exact replay';
      final deleted = csvExpected.first;
      await repository.deleteEntry(deleted.id);
      deleted.active = false;
      final replayDocument = await repository.inspectCsv(
        Uint8List.fromList(utf8.encode(csv.toString())),
      );
      final replay = await repository.previewCsvImport(
        replayDocument,
        accountId: accounts[0].id,
        mapping: mapping,
        classifications: classifications,
      );
      expect(
        (await repository.commitCsvImport(
          replay.id,
          selectedRows: classifications.keys.toSet(),
        )).inserted,
        0,
      );
      await reconcile();
      step = 'manual valuation without fake income';
      final target = -45678;
      final selectedAccount = accounts[0].id;
      final posted = expected
          .where((e) => e.active && e.account == selectedAccount && !e.pending)
          .fold<int>(0, (s, e) => s + e.amount);
      await repository.updateAccountBalance(selectedAccount, target);
      openings[selectedAccount] = target - posted;
      await reconcile();
    } finally {
      await repository.close();
      expect(
        directory.parent.absolute.path,
        Directory.systemTemp.absolute.path,
      );
      expect(
        directory.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .last
            .startsWith('lantern-financial-oracle-'),
        isTrue,
      );
      await directory.delete(recursive: true);
    }
  });
}
