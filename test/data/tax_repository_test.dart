import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/integrity_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/tax_calculator.dart';
import 'package:cashflow/domain/tax_models.dart';
import 'package:cashflow/security/encrypted_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'legacy_fixture.dart';

void main() {
  late Directory directory;
  late String path, checking, savings;
  late FinanceRepository repo;
  var sequence = 0;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'lantern-tax-repository-',
    );
    path = '${directory.path}/synthetic.sqlite';
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    for (final kind in [AccountKind.checking, AccountKind.savings]) {
      await repo.addAccount(
        name: kind.name,
        institution: '',
        kind: kind,
        openingBalanceMinor: 0,
      );
    }
    final accounts = await repo.getAccounts();
    checking = accounts.singleWhere((a) => a.kind == AccountKind.checking).id;
    savings = accounts.singleWhere((a) => a.kind == AccountKind.savings).id;
    sequence = 0;
  });

  tearDown(() async {
    await repo.close();
    await directory.delete(recursive: true);
  });

  Future<String> add(
    int amount, {
    String category = 'Wages',
    DateTime? on,
    FlowKind kind = FlowKind.income,
    bool pending = false,
  }) async {
    final payee = 'Synthetic tax entry ${sequence++}';
    await repo.addEntry(
      accountId: checking,
      occurredOn: on ?? DateTime(2025, 6, 15),
      payee: payee,
      category: category,
      kind: kind,
      amountMinor: amount,
      isPending: pending,
    );
    return (await repo.transactions(
      DateRange(),
      limit: 500,
    )).entries.singleWhere((entry) => entry.payee == payee).id;
  }

  BankAccountSnapshot bankAccount({bool removed = false}) =>
      BankAccountSnapshot(
        id: 'checking',
        name: 'Synthetic linked checking',
        institution: 'Synthetic bank',
        currency: 'USD',
        kind: AccountKind.checking,
        balanceMinor: 12000,
        balanceAt: DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
        transactionsComplete: false,
        removedTransactionIds: removed ? ['income'] : const [],
        transactions: removed
            ? const []
            : [
                BankTransactionSnapshot(
                  id: 'income',
                  occurredOn: DateTime(2025, 6, 10),
                  amountMinor: 12000,
                  description: 'Synthetic wages',
                  kindHint: FlowKind.income,
                  categoryHint: 'Wages',
                ),
              ],
      );

  BankSyncBatch bankBatch(String connection, {bool removed = false}) =>
      BankSyncBatch(
        connectionId: connection,
        accounts: [bankAccount(removed: removed)],
        requestedFrom: DateTime(2025),
        requestedTo: DateTime(2026),
        fetchedAt: DateTime.now().toUtc(),
        expectedCursor: removed ? 'cursor-1' : null,
        nextCursor: removed ? 'cursor-2' : 'cursor-1',
      );

  Future<void> seedBank(String connection) async {
    await repo.saveBankConnectionSelection(
      connection,
      accountKeys: {bankAccount().accountKey},
    );
    await repo.importBankSnapshot(bankBatch(connection));
  }

  test(
    'one profile per year round-trips without changing financial records',
    () async {
      await add(54321);
      final before = (await repo.transactions(DateRange())).entries.single;
      final beforeBalances = {
        for (final account in await repo.getAccounts())
          account.id: account.balanceMinor,
      };
      expect(await repo.getTaxProfile(2026), isNull);
      final profile = TaxProfile(
        year: 2026,
        additionalIncomeMinor: 12300,
        federalPaidMinor: 700,
      );
      await repo.saveTaxProfile(profile);
      await repo.saveTaxProfile(TaxProfile(year: 2025));
      await repo.saveTaxProfile(profile);
      await repo.close();
      repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
      expect((await repo.getTaxProfile(2026))!.toJson(), profile.toJson());
      expect((await repo.getTaxProfile(2025))!.year, 2025);
      final raw = sqlite3.open(path);
      expect(
        raw.select('SELECT COUNT(*) AS n FROM tax_profiles').single['n'],
        2,
      );
      raw.close();
      await repo.deleteTaxProfile(2026);
      await repo.deleteTaxProfile(2026);
      expect(await repo.getTaxProfile(2026), isNull);
      expect((await repo.getTaxProfile(2025))!.year, 2025);
      final after = (await repo.transactions(DateRange())).entries.single;
      expect(after.id, before.id);
      expect(after.amountMinor, before.amountMinor);
      expect({
        for (final account in await repo.getAccounts())
          account.id: account.balanceMinor,
      }, beforeBalances);
    },
  );

  test('income review uses calendar dates, signed reversals and valid split categories', () async {
    await add(500000, on: DateTime(2025, 1, 1));
    await add(-10000);
    final split = await add(10000, category: 'Parent category');
    await repo.setTransactionSplits(split, const [
      TransactionSplit(category: 'Wages', amountMinor: 6000),
      TransactionSplit(category: 'Interest', amountMinor: 4000),
    ]);
    await add(2000, category: 'Interest', on: DateTime(2025, 12, 31));
    await add(-1200, category: 'Reversed income');
    await add(99999, on: DateTime(2024, 12, 31));
    await add(88888, on: DateTime(2026, 1, 1));
    await add(3000, pending: true);
    await add(-500, pending: true);
    final review = await add(7000);
    final raw = sqlite3.open(path);
    raw.execute(
      'INSERT INTO integrity_flags(ledger_id,code,reason) VALUES(?,?,?)',
      [review, 'fixture', 'Synthetic review flag'],
    );
    raw.close();
    await add(9999, kind: FlowKind.expense, category: 'Expense refund');
    await repo.addTransfer(
      fromAccountId: checking,
      toAccountId: savings,
      occurredOn: DateTime(2025, 6, 15),
      amountMinor: 4000,
    );

    final summary = await repo.getTaxIncome(2025);
    final categories = {
      for (final row in summary.categories) row.category: row,
    };
    expect(summary.year, 2025);
    expect(summary.incomeMinor, 500800);
    expect(summary.entryCount, 5);
    expect(summary.pendingIncomeMinor, 2500);
    expect(summary.pendingCount, 2);
    expect(summary.reviewCount, 1);
    expect(
      categories.keys,
      unorderedEquals(['Wages', 'Interest', 'Reversed income']),
    );
    expect(categories['Wages']!.incomeMinor, 496000);
    expect(categories['Wages']!.entryCount, 3);
    expect(categories['Interest']!.incomeMinor, 6000);
    expect(categories['Interest']!.entryCount, 2);
    expect(categories['Reversed income']!.incomeMinor, -1200);
    expect(
      summary.categories.fold<int>(0, (total, row) => total + row.incomeMinor),
      summary.incomeMinor,
    );
    expect(
      summary.incomeMinor,
      (await repo.report(
        DateRange(start: DateTime(2025), endExclusive: DateTime(2026)),
      )).incomeMinor,
    );
  });

  test(
    'invalidated splits fall back to the parent without multiplying income',
    () async {
      final split = await add(10000, category: 'Original income');
      await repo.setTransactionSplits(split, const [
        TransactionSplit(category: 'A', amountMinor: 6000),
        TransactionSplit(category: 'B', amountMinor: 4000),
      ]);
      final raw = sqlite3.open(path);
      raw.execute('UPDATE ledger SET amount_minor=12000 WHERE id=?', [split]);
      raw.close();
      final summary = await repo.getTaxIncome(2025);
      expect(summary.incomeMinor, 12000);
      expect(summary.entryCount, 1);
      expect(summary.categories.single.category, 'Original income');
      expect(summary.categories.single.incomeMinor, 12000);
    },
  );

  test('duplicate-bank exclusions and retired bank income cannot inflate tax review', () async {
    await seedBank('keep');
    await seedBank('duplicate');
    expect((await repo.getTaxIncome(2025)).incomeMinor, 24000);
    await repo.excludeDuplicateBankConnection(
      duplicateId: 'duplicate',
      keepId: 'keep',
    );
    expect((await repo.getTaxIncome(2025)).incomeMinor, 12000);
    expect((await repo.getTaxIncome(2025)).entryCount, 1);
    await repo.importBankSnapshot(bankBatch('keep', removed: true));
    final empty = await repo.getTaxIncome(2025);
    expect(empty.incomeMinor, 0);
    expect(empty.entryCount, 0);
    expect(empty.categories, isEmpty);
  });

  test('v8 migration preserves bank selections, exclusions, ledger, custom objects and identity', () async {
    await add(4321);
    await seedBank('keep');
    await seedBank('duplicate');
    await repo.excludeDuplicateBankConnection(
      duplicateId: 'duplicate',
      keepId: 'keep',
    );
    final beforeEntries = (await repo.transactions(DateRange())).entries;
    final beforeAccounts = await repo.getAccounts();
    await repo.close();
    final raw = sqlite3.open(path);
    makeVersion8Fixture(raw);
    raw.execute(
      "CREATE TABLE custom_fixture(value TEXT); INSERT INTO custom_fixture VALUES('preserve')",
    );
    raw.close();
    repo = await FinanceRepository.open(path, allowPlaintextForTesting: true);
    expect(await repo.getTaxProfile(2026), isNull);
    expect((await repo.getBankSyncState('keep')).cursor, 'cursor-1');
    expect((await repo.getBankSyncState('duplicate')).excluded, isTrue);
    expect(
      (await repo.transactions(DateRange())).entries
          .map((entry) => (entry.id, entry.amountMinor)),
      beforeEntries.map((entry) => (entry.id, entry.amountMinor)),
    );
    expect(
      (await repo.getAccounts()).map(
        (account) => (account.id, account.balanceMinor),
      ),
      beforeAccounts.map((account) => (account.id, account.balanceMinor)),
    );
    final verified = sqlite3.open(path);
    expect(verified.userVersion, currentFinanceSchemaVersion);
    expect(
      verified.select('PRAGMA application_id').single['application_id'],
      1128680535,
    );
    expect(
      verified.select('SELECT value FROM custom_fixture').single['value'],
      'preserve',
    );
    expect(verified.select('PRAGMA foreign_key_check'), isEmpty);
    verified.close();
  });

  test('tax migration refuses a reserved object without overwriting an older database', () async {
    await add(54321);
    await repo.close();
    final raw = sqlite3.open(path);
    makeVersion8Fixture(raw);
    raw.execute(
      'CREATE VIEW tax_profiles AS SELECT amount_minor AS year FROM ledger',
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
    final verified = sqlite3.open(path);
    expect(verified.userVersion, 8);
    expect(
      verified.select('SELECT amount_minor FROM ledger').single['amount_minor'],
      54321,
    );
    expect(
      verified
          .select("SELECT type FROM sqlite_master WHERE name='tax_profiles'")
          .single['type'],
      'view',
    );
    verified.close();
  });

  test('altered tax schema is rejected without adopting it', () async {
    await repo.close();
    final raw = sqlite3.open(path);
    raw.execute(
      'DROP TABLE tax_profiles; CREATE TABLE tax_profiles(year INTEGER,profile_json TEXT)',
    );
    raw.close();
    await expectLater(
      FinanceRepository.open(path, allowPlaintextForTesting: true),
      throwsStateError,
    );
  });

  test('malformed and mismatched saved profiles fail without echoing financial inputs', () async {
    final raw = sqlite3.open(path);
    for (final payload in [
      '{"private_detail":12345678',
      '[]',
      jsonEncode(TaxProfile(year: 2025).toJson()),
      jsonEncode({...TaxProfile(year: 2026).toJson(), 'version': 999}),
    ]) {
      raw.execute(
        'INSERT INTO tax_profiles(year,profile_json) VALUES(2026,?) ON CONFLICT(year) DO UPDATE SET profile_json=excluded.profile_json',
        [payload],
      );
      await expectLater(
        repo.getTaxProfile(2026),
        throwsA(
          isA<StateError>().having(
            (e) => e.toString(),
            'safe error',
            isNot(contains('private_detail')),
          ),
        ),
      );
    }
    raw.close();
    for (final year in [1899, 9999, -1]) {
      await expectLater(repo.getTaxProfile(year), throwsStateError);
      await expectLater(repo.getTaxIncome(year), throwsStateError);
      await expectLater(repo.deleteTaxProfile(year), throwsStateError);
    }
  });

  test('encrypted portable backups preserve annual profiles under a new device key', () async {
    final sourcePath = '${directory.path}/backup-source.sqlite';
    final backupPath = '${directory.path}/tax-profiles.lantern';
    final restoredPath = '${directory.path}/backup-restored.sqlite';
    final oldKey = Uint8List.fromList(List.generate(32, (index) => index + 1));
    final newKey = Uint8List.fromList(
      List.generate(32, (index) => 255 - index),
    );
    const password = 'synthetic tax backup passphrase';
    final source = await FinanceRepository.open(
      sourcePath,
      encryptionKey: oldKey,
    );
    FinanceRepository? restored;
    try {
      final current = TaxProfile(
        year: 2026,
        additionalIncomeMinor: 12300,
        federalPaidMinor: 700,
        includeSelfEmployment: true,
        useIncomeForSelfEmployment: true,
        selfEmploymentExpensesMinor: 10000,
      );
      final previous = TaxProfile(year: 2025, additionalIncomeMinor: 45600);
      await source.saveTaxProfile(current);
      await source.saveTaxProfile(previous);
      await source.addAccount(
        name: 'Synthetic backup checking',
        institution: '',
        kind: AccountKind.checking,
        openingBalanceMinor: 0,
      );
      final account = (await source.getAccounts()).single;
      await source.addEntry(
        accountId: account.id,
        occurredOn: DateTime(2025, 6, 15),
        payee: 'Synthetic backup income',
        category: 'Wages',
        kind: FlowKind.income,
        amountMinor: 54321,
      );
      final receipt = await source.exportPortableBackup(
        backupPath,
        password,
        workspaceKind: 'personal',
      );
      expect(receipt.schemaVersion, currentFinanceSchemaVersion);
      final inspected = await FinanceRepository.inspectBackup(
        backupPath,
        password,
      );
      expect(inspected.schemaVersion, currentFinanceSchemaVersion);
      await FinanceRepository.restoreToNewDatabase(
        backupPath,
        password,
        restoredPath,
        newKey,
      );
      restored = await FinanceRepository.open(
        restoredPath,
        encryptionKey: newKey,
      );
      expect((await restored.getTaxProfile(2026))!.toJson(), current.toJson());
      expect((await restored.getTaxProfile(2025))!.toJson(), previous.toJson());
      expect((await restored.getTaxIncome(2025)).incomeMinor, 54321);
      expect((await restored.getAccounts()).single.id, account.id);
      expect((await source.getTaxProfile(2026))!.toJson(), current.toJson());
      expect((await source.getTaxIncome(2025)).incomeMinor, 54321);
      final savedAuto = (await restored.getTaxProfile(2026))!;
      final firstEstimate = calculateTaxEstimate(
        savedAuto,
        recordedIncomeMinor: (await restored.getTaxIncome(2026)).incomeMinor,
      );
      expect(firstEstimate.selfEmploymentProfitMinor, 2300);
      await restored.addEntry(
        accountId: account.id,
        occurredOn: DateTime(2026, 6, 15),
        payee: 'Synthetic newly imported business income',
        category: 'Business income',
        kind: FlowKind.income,
        amountMinor: 1000000,
      );
      final refreshedEstimate = calculateTaxEstimate(
        (await restored.getTaxProfile(2026))!,
        recordedIncomeMinor: (await restored.getTaxIncome(2026)).incomeMinor,
      );
      expect(refreshedEstimate.selfEmploymentProfitMinor, 1002300);
      expect(refreshedEstimate.incomeMinor, 1002300);
      expect(refreshedEstimate.selfEmploymentTaxMinor, greaterThan(0));
      expect((await restored.getTaxProfile(2026))!.toJson(), current.toJson());
      expect((await source.getTaxIncome(2026)).incomeMinor, 0);
      expect(
        latin1.decode(await File(backupPath).readAsBytes()),
        isNot(contains('Synthetic backup income')),
      );
    } finally {
      await source.close();
      await restored?.close();
      oldKey.fillRange(0, oldKey.length, 0);
      newKey.fillRange(0, newKey.length, 0);
    }
  });

  test('encrypted v1 profiles retain manual self-employment values through upgrade and reopen', () async {
    final encryptedPath = '${directory.path}/legacy-tax-profile.sqlite';
    final key = Uint8List.fromList(List.generate(32, (index) => index + 1));
    var encrypted = await FinanceRepository.open(
      encryptedPath,
      encryptionKey: key,
    );
    // This is the actual v1 shape, intentionally independent of current toJson.
    const legacy = <String, Object?>{
      'version': 1,
      'year': 2026,
      'stateCode': 'CA',
      'filingStatus': 'single',
      'useRecordedIncome': false,
      'annualIncomeMinor': 1000000,
      'additionalIncomeMinor': 0,
      'useFederalStandardDeduction': true,
      'useStateStandardDeduction': true,
      'federalDeductionsMinor': 0,
      'stateDeductionsMinor': 0,
      'federalPaidMinor': 1234,
      'statePaidMinor': 2345,
      'federalCreditsMinor': 0,
      'stateCreditsMinor': 0,
      'manualStateTaxMinor': null,
      'includeSelfEmployment': true,
      'selfEmploymentProfitMinor': 500000,
      'spouseSelfEmploymentProfitMinor': 0,
      'socialSecurityWagesMinor': 100000,
      'spouseSocialSecurityWagesMinor': 0,
      'medicareWagesMinor': 100000,
    };
    try {
      await encrypted.addAccount(
        name: 'Synthetic preserved account',
        institution: '',
        kind: AccountKind.checking,
        openingBalanceMinor: 8766,
      );
      final before = (await encrypted.getAccounts()).single;
      await encrypted.close();
      final raw = openEncryptedDatabase(
        encryptedPath,
        key,
        validateLegacy: (_) =>
            throw StateError('Fixture must already be encrypted.'),
      );
      try {
        raw.execute('INSERT INTO tax_profiles(year,profile_json) VALUES(?,?)', [
          2026,
          jsonEncode(legacy),
        ]);
        raw.execute('INSERT INTO tax_profiles(year,profile_json) VALUES(?,?)', [
          2025,
          jsonEncode({...legacy, 'year': 2025, 'selfEmploymentProfitMinor': 0}),
        ]);
      } finally {
        raw.close();
      }
      encrypted = await FinanceRepository.open(
        encryptedPath,
        encryptionKey: key,
      );
      final migrated = (await encrypted.getTaxProfile(2026))!;
      expect(migrated.useIncomeForSelfEmployment, isFalse);
      expect(migrated.selfEmploymentExpensesMinor, 0);
      expect(migrated.selfEmploymentProfitMinor, 500000);
      expect(migrated.socialSecurityWagesMinor, 100000);
      expect(migrated.medicareWagesMinor, 100000);
      expect(migrated.federalPaidMinor, 1234);
      expect(migrated.statePaidMinor, 2345);
      final zero = (await encrypted.getTaxProfile(2025))!;
      expect(zero.useIncomeForSelfEmployment, isFalse);
      expect(
        calculateTaxEstimate(
          zero,
          recordedIncomeMinor: 0,
        ).selfEmploymentTaxMinor,
        0,
      );
      final beforeEstimate = calculateTaxEstimate(
        migrated,
        recordedIncomeMinor: 0,
      );
      await encrypted.saveTaxProfile(migrated);
      await encrypted.close();
      encrypted = await FinanceRepository.open(
        encryptedPath,
        encryptionKey: key,
      );
      final reopened = (await encrypted.getTaxProfile(2026))!;
      expect(reopened.toJson(), migrated.toJson());
      expect(reopened.toJson()['version'], 2);
      expect(
        calculateTaxEstimate(reopened, recordedIncomeMinor: 0).totalTaxMinor,
        beforeEstimate.totalTaxMinor,
      );
      final after = (await encrypted.getAccounts()).single;
      expect((after.id, after.balanceMinor), (before.id, 8766));
      expect(hasPlaintextSqliteHeader(encryptedPath), isFalse);
    } finally {
      await encrypted.close();
      key.fillRange(0, key.length, 0);
    }
  });

  test('tax profiles remain inside encrypted storage across reopen', () async {
    final encryptedPath = '${directory.path}/encrypted.sqlite';
    final key = Uint8List.fromList(List.generate(32, (index) => index + 1));
    var encrypted = await FinanceRepository.open(
      encryptedPath,
      encryptionKey: key,
    );
    try {
      final profile = TaxProfile(year: 2026, additionalIncomeMinor: 12300);
      await encrypted.saveTaxProfile(profile);
      await encrypted.close();
      encrypted = await FinanceRepository.open(
        encryptedPath,
        encryptionKey: key,
      );
      expect((await encrypted.getTaxProfile(2026))!.toJson(), profile.toJson());
    } finally {
      await encrypted.close();
      key.fillRange(0, key.length, 0);
    }
    final header = await File(encryptedPath)
        .openRead(0, 16)
        .fold<List<int>>([], (bytes, part) => bytes..addAll(part));
    expect(
      utf8.decode(header, allowMalformed: true),
      isNot(startsWith('SQLite format 3')),
    );
  });
}
