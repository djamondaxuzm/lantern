import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/category_rule_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/integrity_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'legacy_fixture.dart';

void main() {
  late Directory directory;
  late FinanceRepository repo;
  final date = DateTime(2025, 6, 15);
  final fetched = DateTime.utc(2025, 6, 16);
  final all = DateRange();
  var tick = 0;

  BankAccountSnapshot account(List<BankTransactionSnapshot> transactions) =>
      BankAccountSnapshot(
        id: 'checking',
        providerConnectionId: 'fixture-item',
        name: 'Synthetic checking',
        institution: 'Synthetic bank',
        currency: 'USD',
        kind: AccountKind.checking,
        balanceMinor: 123456,
        balanceAt: fetched.add(Duration(seconds: tick)),
        transactions: transactions,
        transactionsComplete: false,
      );

  BankTransactionSnapshot tx(
    String id,
    int amount, {
    String? category,
    FlowKind? hint,
    String? description,
  }) => BankTransactionSnapshot(
    id: id,
    occurredOn: date,
    amountMinor: amount,
    description: description ?? id,
    categoryHint: category,
    kindHint: hint,
  );

  Future<void> importTransactions(
    List<BankTransactionSnapshot> transactions,
  ) async {
    await repo.importBankSnapshot(
      BankSyncBatch(
        connectionId: 'fixture-item',
        accounts: [account(transactions)],
        requestedFrom: DateTime(2025),
        requestedTo: DateTime(2025, 6, 16),
        fetchedAt: fetched.add(Duration(seconds: tick++)),
      ),
    );
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-provider-categories-',
    );
    repo = await FinanceRepository.open(
      '${directory.path}/synthetic.sqlite',
      allowPlaintextForTesting: true,
    );
    tick = 0;
    await repo.saveBankConnectionSelection(
      'fixture-item',
      accountKeys: {account(const []).accountKey},
    );
  });

  tearDown(() async {
    await repo.close();
    await directory.delete(recursive: true);
  });

  test('trusted loan proceeds are transfers and uncertain loan proceeds require review before totals', () async {
    await importTransactions([
      tx(
        'trusted',
        1000000,
        category: 'Loan proceeds',
        hint: FlowKind.transfer,
      ),
      tx('weak-category', 1000000, category: 'Loan proceeds'),
      tx('weak-description', 1000000, description: 'Lender loan disbursement'),
      tx('legacy-category', 1000000, category: 'loan disbursements'),
      tx('salary', 100000, category: 'Salary', hint: FlowKind.income),
      tx('groceries', -1200, category: 'Groceries', hint: FlowKind.expense),
      tx('refund', 200, category: 'Groceries', hint: FlowKind.expense),
    ]);
    final entries = (await repo.transactions(all)).entries;
    expect(
      entries.singleWhere((e) => e.payee == 'trusted').kind,
      FlowKind.transfer,
    );
    expect(entries.where((e) => e.needsReview).length, 3);
    final report = await repo.report(all);
    expect(report.incomeMinor, 100000);
    expect(report.expenseMinor, 1000);
    expect(report.reviewCount, 3);
    expect(report.netMinor, 99000);
    await repo.saveSpendingGoal(category: 'Groceries', limitMinor: 10000);
    expect((await repo.loadSpendingGoals(date)).goals.single.spentMinor, 1000);
  });

  test('refreshed provider labels preserve manual and rule categories while updating unlocked provider labels', () async {
    await repo.saveCategoryRule(
      const CategoryRule(
        name: 'My merchant rule',
        merchantText: 'Rule store',
        category: 'Household',
        matchMode: CategoryMatchMode.exact,
      ),
    );
    await importTransactions([
      tx('manual', -1000, category: 'Groceries', hint: FlowKind.expense),
      tx(
        'ruled',
        -2000,
        category: 'Shopping',
        description: 'Rule store',
        hint: FlowKind.expense,
      ),
      tx('provider', -3000, category: 'Food & Drink', hint: FlowKind.expense),
    ]);
    final first = (await repo.transactions(all)).entries;
    await repo.classifyImportedEntry(
      first.singleWhere((e) => e.payee == 'manual').id,
      kind: FlowKind.expense,
      category: 'My food',
      note: 'Preserve me',
    );
    await importTransactions([
      tx('manual', -1100, category: 'Restaurants', hint: FlowKind.expense),
      tx(
        'ruled',
        -2200,
        category: 'Electronics',
        description: 'Rule store',
        hint: FlowKind.expense,
      ),
      tx('provider', -3300, category: 'Coffee', hint: FlowKind.expense),
    ]);
    final entries = (await repo.transactions(all)).entries;
    expect(entries.singleWhere((e) => e.payee == 'manual').category, 'My food');
    expect(entries.singleWhere((e) => e.payee == 'manual').note, 'Preserve me');
    expect(
      entries.singleWhere((e) => e.payee == 'Rule store').category,
      'Household',
    );
    expect(
      entries.singleWhere((e) => e.payee == 'provider').category,
      'Coffee',
    );
    expect((await repo.report(all)).expenseMinor, 6600);
    expect(entries.every((entry) => !entry.needsReview), isTrue);
  });

  test('v6 loan review repair preserves raw facts and manual, rule and split decisions', () async {
    await repo.saveCategoryRule(
      const CategoryRule(
        name: 'Confirmed lender category',
        merchantText: 'Rule lender',
        category: 'Assistance',
        matchMode: CategoryMatchMode.exact,
      ),
    );
    await importTransactions([
      tx(
        'legacy',
        1000000,
        category: 'loan disbursements',
        hint: FlowKind.income,
      ),
      tx('manual', 1000000, category: 'Loan proceeds', hint: FlowKind.income),
      tx(
        'ruled',
        1000000,
        category: 'Loan proceeds',
        description: 'Rule lender',
        hint: FlowKind.income,
      ),
      tx('split', 1000000, category: 'Loan proceeds', hint: FlowKind.income),
      tx('salary', 100000, category: 'Salary', hint: FlowKind.income),
      tx('repayment', -50000, category: 'Loan payments'),
    ]);
    final initial = (await repo.transactions(all)).entries;
    await repo.classifyImportedEntry(
      initial.singleWhere((e) => e.payee == 'manual').id,
      kind: FlowKind.income,
      category: 'Confirmed income',
      note: 'Human decision',
    );
    await repo.setTransactionSplits(
      initial.singleWhere((e) => e.payee == 'split').id,
      const [
        TransactionSplit(category: 'Confirmed first part', amountMinor: 600000),
        TransactionSplit(
          category: 'Confirmed second part',
          amountMinor: 400000,
        ),
      ],
    );
    await repo.close();
    final raw = sqlite3.open('${directory.path}/synthetic.sqlite');
    // Recreate the prior connector's records: no trusted kind or review flag.
    raw.execute('UPDATE bank_transactions SET kind_hint=NULL,needs_review=0');
    final original = raw
        .select('SELECT * FROM ledger ORDER BY id')
        .map((row) => Map<String, Object?>.from(row))
        .toList();
    makeVersion6Fixture(raw);
    raw.close();
    repo = await FinanceRepository.open(
      '${directory.path}/synthetic.sqlite',
      allowPlaintextForTesting: true,
    );
    final after = (await repo.transactions(all)).entries;
    expect(after.where((e) => e.needsReview).map((e) => e.payee), ['legacy']);
    expect(
      after.singleWhere((e) => e.payee == 'manual').category,
      'Confirmed income',
    );
    expect(
      after.singleWhere((e) => e.payee == 'Rule lender').category,
      'Assistance',
    );
    expect(after.singleWhere((e) => e.payee == 'split').splitCount, 2);
    final verified = sqlite3.open('${directory.path}/synthetic.sqlite');
    expect(
      verified
          .select('SELECT * FROM ledger ORDER BY id')
          .map((row) => Map<String, Object?>.from(row))
          .toList(),
      original,
    );
    expect(verified.userVersion, currentFinanceSchemaVersion);
    verified.close();
  });
}
