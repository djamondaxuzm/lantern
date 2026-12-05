import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/category_rule_models.dart';
import 'package:cashflow/domain/csv_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'legacy_fixture.dart';

void main() {
  late Directory directory;
  late String path, account;
  late FinanceRepository repository;
  final all = DateRange();
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('lantern-rules-test-');
    path = '${directory.path}${Platform.pathSeparator}synthetic.sqlite';
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    await repository.addAccount(
      name: 'Manual',
      institution: '',
      kind: AccountKind.checking,
      openingBalanceMinor: 0,
    );
    account = (await repository.getAccounts()).single.id;
  });
  tearDown(() async {
    await repository.close();
    await directory.delete(recursive: true);
  });
  CategoryRule rule({
    String id = '',
    String name = 'Stores',
    String merchant = 'Store',
    String category = 'Groceries',
    String? accountId,
    CategoryMatchMode mode = CategoryMatchMode.contains,
    bool enabled = true,
    int priority = 0,
    int revision = 0,
  }) => CategoryRule(
    id: id,
    name: name,
    merchantText: merchant,
    category: category,
    accountId: accountId,
    matchMode: mode,
    enabled: enabled,
    priority: priority,
    revision: revision,
  );
  Future<void> manual(
    String payee, {
    String category = 'Uncategorized',
    int day = 1,
  }) => repository.addEntry(
    accountId: account,
    occurredOn: DateTime(2025, 1, day),
    payee: payee,
    category: category,
    kind: FlowKind.expense,
    amountMinor: -1000,
  );
  Future<CsvImportPreview> csv(
    String content, {
    Map<int, CsvRowClassification> classifications = const {},
  }) async => repository.previewCsvImport(
    await repository.inspectCsv(Uint8List.fromList(utf8.encode(content))),
    accountId: account,
    mapping: const CsvColumnMapping(
      dateColumn: 0,
      payeeColumn: 1,
      amountColumn: 2,
      categoryColumn: 3,
      dateFormat: CsvDateFormat.iso,
    ),
    classifications: classifications,
  );
  BankAccountSnapshot bank(List<BankTransactionSnapshot> rows) =>
      BankAccountSnapshot(
        id: 'checking',
        name: 'Synthetic checking',
        institution: 'Synthetic bank',
        currency: 'USD',
        kind: AccountKind.checking,
        balanceMinor: 123456,
        balanceAt: DateTime.now(),
        transactions: rows,
        transactionsComplete: false,
      );
  BankTransactionSnapshot tx(
    String id,
    int amount, {
    String payee = 'Store',
    bool pending = false,
    String? replaces,
    FlowKind? kind,
  }) => BankTransactionSnapshot(
    id: id,
    occurredOn: DateTime(2025, 1, 2),
    amountMinor: amount,
    description: payee,
    isPending: pending,
    replacesPendingId: replaces,
    kindHint: kind,
  );
  Future<void> import(List<BankTransactionSnapshot> rows) async {
    final snapshot = bank(rows);
    await repository.saveBankConnectionSelection(
      'item',
      accountKeys: {snapshot.accountKey},
    );
    await repository.importBankSnapshot(
      BankSyncBatch(
        connectionId: 'item',
        accounts: [snapshot],
        requestedFrom: DateTime(1900),
        requestedTo: DateTime.now(),
        fetchedAt: DateTime.now(),
      ),
    );
  }

  Map<String, Object?> facts(LedgerEntry entry) => {
    'id': entry.id,
    'account': entry.accountId,
    'date': entry.occurredOn,
    'payee': entry.payee,
    'kind': entry.kind,
    'amount': entry.amountMinor,
    'pending': entry.isPending,
    'review': entry.needsReview,
    'note': entry.note,
  };

  test('literal matching respects order, account scope, whitespace and disabled rules', () async {
    final a = await repository.saveCategoryRule(
      rule(
        name: 'Literal',
        merchant: 'Shop%_.*',
        mode: CategoryMatchMode.exact,
        category: 'Literal',
      ),
    );
    final b = await repository.saveCategoryRule(
      rule(
        name: 'Scoped',
        merchant: '  STORE  ',
        accountId: account,
        category: 'Scoped',
      ),
    );
    final c = await repository.saveCategoryRule(
      rule(name: 'Global', category: 'Global'),
    );
    var rules = await repository.listCategoryRules();
    var matcher = CategoryRuleMatcher(rules);
    expect(matcher.match(account, '  sHoP%_.* ')?.id, a);
    expect(matcher.match(account, 'Shopanything'), isNull);
    expect(matcher.match(account, 'The\n Store')?.id, b);
    expect(matcher.match('other', 'The Store')?.id, c);
    await repository.reorderCategoryRules([c, b, a]);
    rules = await repository.listCategoryRules();
    matcher = CategoryRuleMatcher(rules);
    expect(matcher.match(account, 'Store')?.id, c);
    await expectLater(
      repository.reorderCategoryRules([c, c, a]),
      throwsStateError,
    );
    final current = rules.first;
    await repository.saveCategoryRule(
      rule(
        id: c,
        name: current.name,
        category: current.category,
        enabled: false,
        priority: current.priority,
        revision: current.revision,
      ),
    );
    await expectLater(
      repository.saveCategoryRule(rule(id: c, revision: current.revision)),
      throwsStateError,
    );
    expect(
      CategoryRuleMatcher(await repository.listCategoryRules())
          .match(account, 'Store')
          ?.id,
      b,
    );
  });

  test('bank rules change category only and survive pending corrections without clearing review or freezing financial classification', () async {
    final ruleId = await repository.saveCategoryRule(rule());
    await import([
      tx('pending', -100, pending: true),
      tx('refund', 50, payee: 'Store refund'),
      tx(
        'transfer',
        -200,
        payee: 'Store card payment',
        kind: FlowKind.transfer,
      ),
    ]);
    var entries = (await repository.transactions(all)).entries;
    expect(
      entries.every(
        (entry) => entry.category == 'Groceries' && !entry.categoryLocked,
      ),
      isTrue,
    );
    expect(
      entries.singleWhere((entry) => entry.payee == 'Store refund').needsReview,
      isTrue,
    );
    expect((await repository.report(all)).reviewCount, 1);
    expect((await repository.report(all)).expenseMinor, 0);
    final initialPending = entries.singleWhere((entry) => entry.isPending);
    final current = (await repository.listCategoryRules()).single;
    await repository.saveCategoryRule(
      rule(
        id: ruleId,
        category: 'Shopping',
        revision: current.revision,
        priority: current.priority,
      ),
    );
    await import([
      tx('posted', -150, replaces: 'pending'),
      tx('new', -10, payee: 'Store new'),
    ]);
    entries = (await repository.transactions(all)).entries;
    var posted = entries.singleWhere((entry) => entry.id == initialPending.id);
    expect(posted.category, 'Groceries');
    expect(posted.isPending, isFalse);
    expect(posted.amountMinor, -150);
    expect(
      entries.singleWhere((entry) => entry.payee == 'Store new').category,
      'Shopping',
    );
    expect((await repository.report(all)).expenseMinor, 160);
    await import([tx('posted', 25, payee: 'Store refund corrected')]);
    posted = (await repository.transactions(all)).entries
        .singleWhere((entry) => entry.id == initialPending.id);
    expect(posted.category, 'Groceries');
    expect(posted.kind, FlowKind.income);
    expect(posted.needsReview, isTrue);
    await repository.classifyImportedEntry(
      posted.id,
      kind: FlowKind.expense,
      category: 'Chosen',
      note: 'Keep',
    );
    await import([tx('posted', 20, payee: 'Store corrected')]);
    posted = (await repository.transactions(all)).entries
        .singleWhere((entry) => entry.id == posted.id);
    expect(posted.category, 'Chosen');
    expect(posted.categoryLocked, isTrue);
    expect(posted.kind, FlowKind.expense);
    expect(posted.amountMinor, 20);
    expect(posted.note, 'Keep');
    final linked = (await repository.getAccounts()).singleWhere(
      (a) => a.isLinked,
    );
    await repository.setLinkedAccountKind(linked.id, AccountKind.creditCard);
    expect(
      (await repository.transactions(all)).entries
          .singleWhere((e) => e.payee == 'Store new')
          .category,
      'Shopping',
    );
    expect(
      (await repository.getAccounts())
          .singleWhere((a) => a.isLinked)
          .balanceMinor,
      123456,
    );
    await repository.deleteCategoryRule(ruleId);
    expect(
      (await repository.transactions(all)).entries
          .singleWhere((e) => e.payee == 'Store new')
          .category,
      'Shopping',
    );
  });

  test('CSV previews show new rule categories, protect file/manual values and reject rule changes before commit', () async {
    final id = await repository.saveCategoryRule(rule());
    const source =
        'Date,Payee,Amount,Category\n2025-01-01,Store one,-10,\n2025-01-02,Store two,-20,File category\n2025-01-03,Store three,-30,\n2025-01-04,Store refund,5,\n';
    var preview = await csv(
      source,
      classifications: {
        4: const CsvRowClassification(
          kind: FlowKind.expense,
          category: 'Manual category',
        ),
      },
    );
    expect(preview.rows[0].category, 'Groceries');
    expect(preview.rows[1].category, 'File category');
    expect(preview.rows[2].category, 'Manual category');
    expect(preview.rows[3].needsReview, isTrue);
    final current = (await repository.listCategoryRules()).single;
    await repository.saveCategoryRule(
      rule(id: id, category: 'Changed', revision: current.revision),
    );
    await expectLater(
      repository.commitCsvImport(preview.id, selectedRows: {2, 3, 4}),
      throwsStateError,
    );
    expect((await repository.transactions(all)).entries, isEmpty);
    preview = await csv(
      source,
      classifications: {
        4: const CsvRowClassification(
          kind: FlowKind.expense,
          category: 'Manual category',
        ),
      },
    );
    await repository.commitCsvImport(preview.id, selectedRows: {2, 3, 4});
    final entries = (await repository.transactions(all)).entries;
    expect(
      entries.singleWhere((e) => e.payee == 'Store one').category,
      'Changed',
    );
    expect(
      entries.singleWhere((e) => e.payee == 'Store one').categoryLocked,
      isFalse,
    );
    expect(
      entries
          .where((e) => e.payee != 'Store one')
          .every((e) => e.categoryLocked),
      isTrue,
    );
    expect((await repository.report(all)).expenseMinor, 6000);
  });

  test('explicit unlock and preview application preserve every ledger fact, reject tampering and roll back stale manual edits', () async {
    await manual('Store older', day: 1);
    await manual('Store newer', day: 2);
    await repository.saveCategoryRule(rule());
    var preview = await repository.previewCategoryRules();
    expect(preview.protectedCount, 2);
    expect(preview.changes, isEmpty);
    var entries = (await repository.transactions(all)).entries;
    for (final entry in entries) {
      await repository.allowCategoryRules(entry.id);
    }
    final before = {for (final entry in entries) entry.id: facts(entry)};
    preview = await repository.previewCategoryRules();
    expect(preview.changes.length, 2);
    await expectLater(
      repository.commitCategoryRulePreview(
        'fake',
        entryIds: {entries.first.id},
      ),
      throwsStateError,
    );
    await expectLater(
      repository.commitCategoryRulePreview(preview.id, entryIds: {'fake'}),
      throwsStateError,
    );
    final older = entries.singleWhere((e) => e.payee == 'Store older');
    await repository.updateEntry(
      older.id,
      accountId: account,
      occurredOn: older.occurredOn,
      payee: older.payee,
      category: 'Protected edit',
      kind: older.kind,
      amountMinor: older.amountMinor,
    );
    await expectLater(
      repository.commitCategoryRulePreview(
        preview.id,
        entryIds: entries.map((e) => e.id).toSet(),
      ),
      throwsStateError,
    );
    entries = (await repository.transactions(all)).entries;
    expect(
      entries.singleWhere((e) => e.payee == 'Store newer').category,
      'Uncategorized',
    );
    expect(
      entries.singleWhere((e) => e.payee == 'Store older').category,
      'Protected edit',
    );
    preview = await repository.previewCategoryRules();
    expect(preview.protectedCount, 1);
    expect(
      await repository.commitCategoryRulePreview(
        preview.id,
        entryIds: preview.changes.map((e) => e.entryId).toSet(),
      ),
      1,
    );
    entries = (await repository.transactions(all)).entries;
    for (final entry in entries) {
      expect(facts(entry), before[entry.id]);
    }
    expect((await repository.report(all)).expenseMinor, 2000);
    expect((await repository.getAccounts()).single.balanceMinor, -2000);
  });

  test('rule edits are future-only and v4 migration conservatively protects existing manual categories', () async {
    await manual('Store old');
    await import([tx('bank', -500)]);
    await repository.close();
    final raw = sqlite3.open(path);
    makeVersion5Fixture(raw);
    raw.execute(
      'DROP TABLE ledger_category_state; DROP TABLE category_rules; PRAGMA user_version=4',
    );
    raw.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    final id = await repository.saveCategoryRule(rule());
    var entries = (await repository.transactions(all)).entries;
    expect(entries.singleWhere((e) => !e.isImported).categoryLocked, isTrue);
    expect(entries.singleWhere((e) => e.isImported).categoryLocked, isFalse);
    expect(entries.every((e) => e.category == 'Uncategorized'), isTrue);
    final preview = await repository.previewCategoryRules();
    expect(preview.changes.length, 1);
    final current = (await repository.listCategoryRules()).single;
    await repository.saveCategoryRule(
      rule(id: id, category: 'Another', revision: current.revision),
    );
    await expectLater(
      repository.commitCategoryRulePreview(
        preview.id,
        entryIds: preview.changes.map((e) => e.entryId).toSet(),
      ),
      throwsStateError,
    );
    await repository.close();
    repository = await FinanceRepository.open(
      path,
      allowPlaintextForTesting: true,
    );
    entries = (await repository.transactions(all)).entries;
    expect(entries.every((e) => e.category == 'Uncategorized'), isTrue);
    expect((await repository.listCategoryRules()).single.category, 'Another');
    final newPreview = await repository.previewCategoryRules();
    await repository.commitCategoryRulePreview(
      newPreview.id,
      entryIds: newPreview.changes.map((e) => e.entryId).toSet(),
    );
    expect((await repository.report(all)).expenseMinor, 1500);
    await repository.deleteCategoryRule(id);
    expect(
      (await repository.transactions(all)).entries
          .singleWhere((e) => e.isImported)
          .category,
      'Another',
    );
    await expectLater(
      repository.saveCategoryRule(rule(accountId: 'missing')),
      throwsStateError,
    );
  });
}
