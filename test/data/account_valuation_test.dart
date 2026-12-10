import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/bank_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory directory;
  FinanceRepository? repository;
  final today = calendarDate(DateTime.now());
  final all = DateRange.forPeriod(ReportPeriod.allTime, today);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'cashflow-valuation-test-',
    );
  });
  tearDown(() async {
    await repository?.close();
    repository = null;
    await directory.delete(recursive: true);
  });
  Future<FinanceRepository> open(String filename) async =>
      repository = await FinanceRepository.open(
        '${directory.path}/$filename',
        allowPlaintextForTesting: true,
      );

  test('manual current valuations preserve transactions, cashflow, exact offsets and reopen', () async {
    var repo = await open('manual.sqlite');
    await repo.addAccount(
      name: 'Investment value',
      institution: '',
      kind: AccountKind.asset,
      openingBalanceMinor: 250000,
    );
    await repo.addAccount(
      name: 'Loan',
      institution: '',
      kind: AccountKind.liability,
      openingBalanceMinor: -100000,
    );
    final asset = (await repo.getAccounts()).singleWhere(
      (a) => a.kind == AccountKind.asset,
    );
    final loan = (await repo.getAccounts()).singleWhere(
      (a) => a.kind == AccountKind.liability,
    );
    await repo.addEntry(
      accountId: asset.id,
      occurredOn: today,
      payee: 'Fee',
      category: 'Fees',
      kind: FlowKind.expense,
      amountMinor: -1000,
    );
    await repo.addEntry(
      accountId: asset.id,
      occurredOn: today,
      payee: 'Return',
      category: 'Other',
      kind: FlowKind.income,
      amountMinor: 500,
    );
    await repo.addEntry(
      accountId: asset.id,
      occurredOn: today,
      payee: 'Pending fee',
      category: 'Fees',
      kind: FlowKind.expense,
      amountMinor: -9000,
      isPending: true,
    );
    final before = (await repo.transactions(all)).entries
        .map((entry) => (entry.id, entry.amountMinor))
        .toList();
    await repo.updateAccountBalance(asset.id, 300000);
    await repo.updateAccountBalance(loan.id, -150000);
    await repo.close();
    repo = await open('manual.sqlite');
    final values = await repo.getAccounts();
    expect(
      values.singleWhere((a) => a.id == asset.id).openingBalanceMinor,
      300500,
    );
    expect(values.singleWhere((a) => a.id == asset.id).balanceMinor, 300000);
    expect(values.singleWhere((a) => a.id == loan.id).balanceMinor, -150000);
    expect(
      (await repo.transactions(all)).entries
          .map((entry) => (entry.id, entry.amountMinor))
          .toList(),
      before,
    );
    final report = await repo.report(all);
    expect(report.incomeMinor, 500);
    expect(report.expenseMinor, 1000);
    expect(report.pendingCount, 1);
    expect(NetWorthSummary.fromAccounts(values).netMinor, 150000);
    await expectLater(
      repo.updateAccountBalance(asset.id, maxMoneyMinor + 1),
      throwsStateError,
    );
    // A valid target cannot silently overflow the opening-balance offset.
    await expectLater(
      repo.updateAccountBalance(asset.id, maxMoneyMinor),
      throwsStateError,
    );
    await expectLater(
      repo.updateAccountBalance('missing', 0),
      throwsStateError,
    );
    expect(
      (await repo.getAccounts())
          .singleWhere((a) => a.id == asset.id)
          .balanceMinor,
      300000,
    );
    await repo.updateAccountBalance(asset.id, 0);
    expect(
      (await repo.getAccounts())
          .singleWhere((a) => a.id == asset.id)
          .balanceMinor,
      0,
    );
    expect((await repo.report(all)).expenseMinor, 1000);
  });

  test('bank-reported cash, overdrafts and card overpayments drive net worth and cannot be manually revalued', () async {
    final repo = await open('linked.sqlite');
    final observed = DateTime.now().toUtc();
    BankAccountSnapshot bank(String id, AccountKind kind, int balance) =>
        BankAccountSnapshot(
          id: id,
          name: id,
          institution: 'Synthetic bank',
          currency: 'USD',
          kind: kind,
          balanceMinor: balance,
          balanceAt: observed,
          transactionsComplete: false,
          transactions: [
            BankTransactionSnapshot(
              id: '$id-row',
              occurredOn: today,
              amountMinor: -999,
              description: 'Partial history',
            ),
          ],
        );
    final snapshots = [
      bank('checking', AccountKind.checking, 200000),
      bank('overdraft', AccountKind.checking, -2500),
      bank('card-overpaid', AccountKind.creditCard, 500),
    ];
    await repo.saveBankConnectionSelection(
      'item',
      accountKeys: snapshots.map((a) => a.accountKey).toSet(),
    );
    await repo.importBankSnapshot(
      BankSyncBatch(
        connectionId: 'item',
        accounts: snapshots,
        requestedFrom: DateTime(1900),
        requestedTo: DateTime(today.year, today.month, today.day + 1),
        fetchedAt: observed,
        nextCursor: 'c1',
      ),
    );
    await repo.addAccount(
      name: 'Other asset',
      institution: '',
      kind: AccountKind.asset,
      openingBalanceMinor: 50000,
    );
    await repo.addAccount(
      name: 'Other debt',
      institution: '',
      kind: AccountKind.liability,
      openingBalanceMinor: -10000,
    );
    final accounts = await repo.getAccounts();
    final net = NetWorthSummary.fromAccounts(accounts);
    expect(net.assetsMinor, 250500);
    expect(net.debtsMinor, 12500);
    expect(net.netMinor, 238000);
    for (final account in accounts.where((a) => a.isLinked)) {
      expect(account.ledgerBalanceMinor, -999);
      await expectLater(
        repo.updateAccountBalance(account.id, 1),
        throwsStateError,
      );
      await expectLater(
        repo.setLinkedAccountKind(account.id, AccountKind.asset),
        throwsStateError,
      );
    }
    await expectLater(
      repo.saveBankConnectionSelection(
        'item',
        accountKeys: {snapshots.first.accountKey},
        accountKinds: {snapshots.first.accountKey: AccountKind.asset},
      ),
      throwsStateError,
    );
    expect(
      NetWorthSummary.fromAccounts(await repo.getAccounts()).netMinor,
      238000,
    );
    expect((await repo.getBankSyncState('item')).cursor, 'c1');
  });

  test('v2 account migration preserves bank state, ledger references, views, indexes and triggers', () async {
    final path = '${directory.path}/v2.sqlite';
    writeV2(path);
    final repo = await open('v2.sqlite');
    final balances = await repo.getAccounts();
    expect(balances.singleWhere((a) => a.id == 'manual').balanceMinor, 9900);
    expect(balances.singleWhere((a) => a.id == 'bank').balanceMinor, 9000);
    expect((await repo.transactions(all)).entries.map((e) => e.id).toSet(), {
      'old-entry',
      'bank-entry',
    });
    expect((await repo.getBankSyncState('item')).cursor, 'keep-cursor');
    final db = sqlite3.open(path);
    try {
      expect(
        db.select('PRAGMA user_version').single['user_version'],
        currentFinanceSchemaVersion,
      );
      expect(db.select('PRAGMA foreign_key_check'), isEmpty);
      expect(db.select('SELECT * FROM custom_account_view'), hasLength(2));
      expect(
        db.select(
          "SELECT name FROM sqlite_master WHERE name='custom_accounts_name'",
        ),
        hasLength(1),
      );
      db.execute(
        "UPDATE custom_account_view SET opening_minor=12000 WHERE id='manual'",
      );
      expect(
        db.select('SELECT event FROM audit').single['event'],
        'manual:12000',
      );
      db.execute(
        '''CREATE TRIGGER must_enforce_foreign_keys AFTER INSERT ON accounts WHEN NEW.name='Must fail'
        BEGIN INSERT INTO ledger VALUES('orphan','missing','2026-01-01','Bad','Bad','expense',-1,'',0,NULL); END;''',
      );
    } finally {
      db.close();
    }
    await repo.addAccount(
      name: 'New asset',
      institution: '',
      kind: AccountKind.asset,
      openingBalanceMinor: 100,
    );
    await expectLater(
      repo.addAccount(
        name: 'New asset',
        institution: '',
        kind: AccountKind.asset,
        openingBalanceMinor: 100,
      ),
      throwsStateError,
    );
    await expectLater(
      repo.addAccount(
        name: 'Forbidden',
        institution: '',
        kind: AccountKind.asset,
        openingBalanceMinor: 100,
      ),
      throwsStateError,
    );
    await expectLater(
      repo.addAccount(
        name: 'Must fail',
        institution: '',
        kind: AccountKind.liability,
        openingBalanceMinor: -100,
      ),
      throwsStateError,
    );
    expect(
      (await repo.getAccounts()).any((a) => a.name == 'Must fail'),
      isFalse,
    );
    expect(
      (await repo.getAccounts())
          .singleWhere((a) => a.id == 'manual')
          .balanceMinor,
      11900,
    );
    await repo.close();
    final reopened = await open('v2.sqlite');
    expect(
      (await reopened.getAccounts())
          .singleWhere((a) => a.name == 'New asset')
          .kind,
      AccountKind.asset,
    );
    expect((await reopened.getBankSyncState('item')).cursor, 'keep-cursor');
  });

  test('unsupported columns and interrupted table-name collisions roll back without deleting old data', () async {
    for (final extra in [false, true]) {
      final path = '${directory.path}/refused-$extra.sqlite';
      writeV2(path);
      final before = sqlite3.open(path);
      if (extra) {
        before.execute(
          "ALTER TABLE accounts ADD COLUMN custom_note TEXT DEFAULT 'Keep this'",
        );
      } else {
        before.execute(
          "CREATE TABLE accounts_v3(important TEXT); INSERT INTO accounts_v3 VALUES('Keep this')",
        );
      }
      before.close();
      await expectLater(
        FinanceRepository.open(path, allowPlaintextForTesting: true),
        throwsStateError,
      );
      final unchanged = sqlite3.open(path);
      try {
        expect(
          unchanged.select('PRAGMA user_version').single['user_version'],
          2,
        );
        expect(
          unchanged.select('SELECT * FROM custom_account_view'),
          hasLength(2),
        );
        expect(unchanged.select('SELECT * FROM ledger'), hasLength(2));
        expect(
          unchanged.select(
            "SELECT name FROM sqlite_master WHERE name='custom_view_update'",
          ),
          hasLength(1),
        );
        expect(
          unchanged
              .select(
                extra
                    ? "SELECT custom_note AS kept FROM accounts WHERE id='manual'"
                    : 'SELECT important AS kept FROM accounts_v3',
              )
              .single['kept'],
          'Keep this',
        );
      } finally {
        unchanged.close();
      }
    }
  });
}

void writeV2(String path) {
  final db = sqlite3.open(path);
  try {
    db.execute('''
      PRAGMA foreign_keys=ON;
      CREATE TABLE currencies(code TEXT PRIMARY KEY);
      INSERT INTO currencies VALUES('USD');
      CREATE TABLE accounts(id TEXT PRIMARY KEY,name TEXT NOT NULL UNIQUE CHECK(name!='Forbidden'),institution TEXT NOT NULL,kind TEXT NOT NULL CHECK(kind IN ('checking','savings','creditCard','cash')),currency TEXT NOT NULL REFERENCES currencies(code),opening_minor INTEGER NOT NULL);
      CREATE TABLE ledger(id TEXT PRIMARY KEY,account_id TEXT REFERENCES accounts(id),occurred_on TEXT,payee TEXT,category TEXT,kind TEXT,amount_minor INTEGER,note TEXT,is_pending INTEGER,transfer_group TEXT);
      CREATE INDEX ledger_date ON ledger(occurred_on DESC,id DESC);
      CREATE INDEX ledger_account_date ON ledger(account_id,occurred_on DESC,id DESC);
      CREATE TABLE bank_connections(id TEXT PRIMARY KEY,enabled INTEGER,selected_accounts TEXT,selected_kinds TEXT,last_attempt_at TEXT,last_success_at TEXT,last_error TEXT,cursor TEXT,warnings TEXT);
      CREATE TABLE bank_accounts(account_id TEXT PRIMARY KEY REFERENCES accounts(id),connection_id TEXT REFERENCES bank_connections(id),provider_connection_id TEXT,provider_account_id TEXT,account_key TEXT,reported_balance_minor INTEGER,available_balance_minor INTEGER,balance_at TEXT,last_synced_at TEXT,kind_confirmed INTEGER);
      CREATE TABLE bank_transactions(ledger_id TEXT PRIMARY KEY REFERENCES ledger(id),account_id TEXT REFERENCES bank_accounts(account_id),current_provider_id TEXT,active INTEGER,user_classified INTEGER,needs_review INTEGER,kind_hint TEXT,category_hint TEXT,last_seen_at TEXT);
      CREATE TABLE bank_transaction_ids(account_id TEXT REFERENCES bank_accounts(account_id),provider_id TEXT,ledger_id TEXT REFERENCES bank_transactions(ledger_id),PRIMARY KEY(account_id,provider_id));
      CREATE VIEW ledger_read AS SELECT l.*,CASE WHEN b.ledger_id IS NULL THEN 0 ELSE 1 END AS is_imported,COALESCE(b.needs_review,0) AS needs_review FROM ledger l LEFT JOIN bank_transactions b ON b.ledger_id=l.id WHERE COALESCE(b.active,1)=1;
      INSERT INTO accounts VALUES('manual','Manual','','checking','USD',10000),('bank','Bank','','checking','USD',0);
      INSERT INTO ledger VALUES('old-entry','manual','2026-01-01','Old','Food','expense',-100,'Keep note',0,NULL),('bank-entry','bank','2026-01-02','Bank purchase','Food','expense',-200,'Bank note',0,NULL);
      INSERT INTO bank_connections VALUES('item',1,'["[\\"\\",\\"provider-bank\\"]"]','{}',NULL,'2026-01-02T12:00:00Z',NULL,'keep-cursor','[]');
      INSERT INTO bank_accounts VALUES('bank','item','','provider-bank','["","provider-bank"]',9000,8800,'2026-01-02T12:00:00Z','2026-01-02T12:00:00Z',1);
      INSERT INTO bank_transactions VALUES('bank-entry','bank','provider-entry',1,1,0,'expense','Food','2026-01-02T12:00:00Z');
      INSERT INTO bank_transaction_ids VALUES('bank','provider-entry','bank-entry');
      CREATE TABLE audit(event TEXT);
      CREATE INDEX custom_accounts_name ON accounts(name);
      CREATE VIEW custom_account_view AS SELECT id,name,opening_minor FROM accounts;
      CREATE TRIGGER custom_account_update AFTER UPDATE ON accounts BEGIN INSERT INTO audit VALUES(NEW.id||':'||NEW.opening_minor); END;
      CREATE TRIGGER custom_view_update INSTEAD OF UPDATE ON custom_account_view BEGIN UPDATE accounts SET opening_minor=NEW.opening_minor WHERE id=OLD.id; END;
      PRAGMA application_id=1128680535;
      PRAGMA user_version=2;
    ''');
  } finally {
    db.close();
  }
}
