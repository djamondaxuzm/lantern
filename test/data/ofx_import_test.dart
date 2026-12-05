import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/data/ofx_codec.dart';
import 'package:cashflow/domain/csv_models.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/ofx_models.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _bytes(String s) => Uint8List.fromList(utf8.encode(s));
String transaction({
  String id = 't1',
  String amount = '-12.34',
  String date = '20261201',
  String name = 'Shop',
  String extra = '',
  String type = 'DEBIT',
}) =>
    '<STMTTRN><TRNTYPE>$type</TRNTYPE><DTPOSTED>$date</DTPOSTED><TRNAMT>$amount</TRNAMT><FITID>$id</FITID><NAME>$name</NAME>$extra</STMTTRN>';
String statement(
  String rows, {
  String currency = 'USD',
  String account = '12345',
  String bank = '555',
}) =>
    '<OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><CURDEF>$currency</CURDEF><BANKACCTFROM><BANKID>$bank</BANKID><ACCTID>$account</ACCTID><ACCTTYPE>CHECKING</ACCTTYPE></BANKACCTFROM><BANKTRANLIST>$rows</BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>';

void main() {
  test('OFX XML and SGML preserve exact signed cents, posted calendar date and entities', () {
    final xml = statement(
      transaction(
        name: 'A &amp; B',
        amount: '-12.3400',
        date: '20261201235959.999[-8:PST]',
      ),
    );
    final row = decodeOfx(_bytes(xml)).single.transactions.single;
    expect(row.amountMinor, -1234);
    expect(row.date, DateTime(2026, 12, 1));
    expect(row.payee, 'A & B');
    final sgml =
        'OFXHEADER:100\nDATA:OFXSGML\nVERSION:102\nENCODING:USASCII\nCHARSET:1252\n\n${xml.replaceAll(RegExp(r'</(?:TRNTYPE|DTPOSTED|TRNAMT|FITID|NAME|CURDEF|BANKID|ACCTID|ACCTTYPE)>'), '')}';
    final legacy = decodeOfx(Uint8List.fromList(latin1.encode(sgml)));
    expect(legacy.single.transactions.single.amountMinor, -1234);
    expect(
      legacy.single.sourceAccount,
      decodeOfx(_bytes(xml)).single.sourceAccount,
    );
    expect(parseOfxMoney('+0.10'), 10);
    expect(parseOfxMoney('-0.000'), 0);
    for (final money in ['1e2', '1,000', '1.001', 'NaN', '12.3.4']) {
      expect(() => parseOfxMoney(money), throwsFormatException);
    }
    for (final date in [
      '20260229',
      '20261201240000',
      '20261201235961',
      '20261201[13:BAD]',
      '20261201garbage',
    ]) {
      expect(() => parseOfxDate(date), throwsFormatException);
    }
  });
  test('OFX rejects external entities, malformed structure, unsupported currency and encodings', () {
    final xml = statement(transaction());
    for (final bad in [
      '<!DOCTYPE OFX SYSTEM "https://invalid.example/">$xml',
      xml.replaceFirst('Shop', '&unknown;'),
      xml.replaceFirst('</BANKTRANLIST>', '</WRONG>'),
      xml.replaceFirst('<TRNAMT>', '<TRNAMT x="1">'),
      xml.replaceAll('</OFX>', ''),
      statement(transaction(), currency: 'EUR'),
      '<?xml version="1.0" encoding="UTF-16"?>$xml',
    ]) {
      expect(() => decodeOfx(_bytes(bad)), throwsFormatException);
    }
    expect(() => decodeOfx(Uint8List(maxOfxBytes + 1)), throwsFormatException);
    final bad = decodeOfx(_bytes(statement(transaction(amount: '1.001'))))
        .single
        .transactions
        .single;
    expect(bad.errors, isNotEmpty);
    final corrected = decodeOfx(
      _bytes(
        statement(
          transaction(
            extra: '<CORRECTFITID>old</CORRECTFITID><CORRECTACTION>REPLACE</CORRECTACTION>',
          ),
        ),
      ),
    ).single.transactions.single;
    expect(corrected.errors.single, contains('correction'));
  });

  group('OFX repository', () {
    late Directory directory;
    late FinanceRepository repo;
    late String account;
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('lantern-ofx-fixture-');
      repo = await FinanceRepository.open(
        '${directory.path}/synthetic.sqlite',
        allowPlaintextForTesting: true,
      );
      await repo.addAccount(
        name: 'Checking',
        institution: 'Synthetic bank',
        kind: AccountKind.checking,
        openingBalanceMinor: 10000,
      );
      account = (await repo.getAccounts()).single.id;
    });
    tearDown(() async {
      await repo.close();
      await directory.delete(recursive: true);
    });
    Future<OfxImportPreview> preview(
      String rows, {
      Map<int, CsvRowClassification> classifications = const {},
    }) async {
      final doc = await repo.inspectOfx(_bytes(statement(rows)));
      return repo.previewOfxImport(
        doc,
        statementId: doc.statements.single.id,
        accountId: account,
        classifications: classifications,
      );
    }

    test(
      'FITID dedup spans overlapping files and deletion retains tombstone',
      () async {
        var p = await preview(transaction());
        final first = await repo.commitOfxImport(p.id, selectedRows: {1});
        expect(first.inserted, 1);
        p = await preview(
          transaction() +
              transaction(
                id: 't2',
                amount: '20.00',
                name: 'Wages',
                type: 'DIRECTDEP',
              ),
        );
        expect(p.rows.first.exactReplay, true);
        expect(p.rows.last.canImport, true);
        expect(
          (await repo.commitOfxImport(p.id, selectedRows: {1, 2})).inserted,
          1,
        );
        expect((await repo.getAccounts()).single.balanceMinor, 10766);
        final entries = await repo.transactions(DateRange());
        await repo.deleteEntry(
          entries.entries.firstWhere((e) => e.payee == 'Shop').id,
        );
        p = await preview(transaction());
        expect(p.rows.single.exactReplay, true);
        expect(
          (await repo.commitOfxImport(p.id, selectedRows: {1})).inserted,
          0,
        );
      },
    );
    test('changed bank IDs and duplicate FITIDs block without changing previous totals', () async {
      var p = await preview(transaction());
      await repo.commitOfxImport(p.id, selectedRows: {1});
      p = await preview(transaction(amount: '-99.00'));
      expect(p.rows.single.errors.single, contains('different details'));
      await expectLater(
        repo.commitOfxImport(p.id, selectedRows: {1}),
        throwsStateError,
      );
      p = await preview(transaction(id: 'two') + transaction(id: 'two'));
      expect(p.rows.every((r) => r.errors.isNotEmpty), true);
      await expectLater(
        repo.commitOfxImport(p.id, selectedRows: {1, 2}),
        throwsStateError,
      );
      expect((await repo.getAccounts()).single.balanceMinor, 8766);
    });
    test('ambiguous payments require classification and stale matching entries block commit', () async {
      var p = await preview(transaction(name: 'Card payment', type: 'PAYMENT'));
      expect(p.rows.single.needsReview, true);
      await expectLater(
        repo.commitOfxImport(p.id, selectedRows: {1}),
        throwsStateError,
      );
      p = await preview(
        transaction(name: 'Card payment', type: 'PAYMENT'),
        classifications: {
          1: const CsvRowClassification(kind: FlowKind.transfer),
        },
      );
      await repo.commitOfxImport(p.id, selectedRows: {1});
      final report = await repo.report(DateRange());
      expect(report.incomeMinor, 0);
      expect(report.expenseMinor, 0);
      p = await preview(transaction(id: 'next', name: 'New shop'));
      await repo.addEntry(
        accountId: account,
        occurredOn: DateTime(2026, 12, 1),
        payee: 'New shop',
        category: 'Food',
        kind: FlowKind.expense,
        amountMinor: -1234,
      );
      await expectLater(
        repo.commitOfxImport(p.id, selectedRows: {1}),
        throwsStateError,
      );
    });
    test('provenance and immutable facts survive classification', () async {
      final p = await preview(transaction());
      await repo.commitOfxImport(p.id, selectedRows: {1});
      var entry = (await repo.transactions(DateRange())).entries.single;
      expect(entry.isOfxImported, true);
      await repo.classifyOfxEntry(
        entry.id,
        kind: FlowKind.expense,
        category: 'Supplies',
        note: 'Reviewed',
      );
      entry = (await repo.transactions(DateRange())).entries.single;
      expect(entry.amountMinor, -1234);
      expect(entry.category, 'Supplies');
      expect((await preview(transaction())).rows.single.exactReplay, true);
      final output = utf8.decode(await repo.exportCsv(DateRange()));
      expect(output, contains('"ofx"'));
    });
    test('credit-card payments require explicit transfer classification; same source cannot migrate into another account', () async {
      await repo.addAccount(
        name: 'Card',
        institution: 'Synthetic bank',
        kind: AccountKind.creditCard,
        openingBalanceMinor: -10000,
      );
      final card = (await repo.getAccounts())
          .singleWhere((a) => a.kind == AccountKind.creditCard)
          .id;
      final xml =
          '<OFX><SIGNONMSGSRSV1><SONRS><FI><FID>555</FID></FI></SONRS></SIGNONMSGSRSV1><CREDITCARDMSGSRSV1><CCSTMTTRNRS><CCSTMTRS><CURDEF>USD</CURDEF><CCACCTFROM><ACCTID>98765</ACCTID></CCACCTFROM><BANKTRANLIST>${transaction(id: 'purchase', amount: '-5.00')}${transaction(id: 'payment', amount: '100.00', type: 'CREDIT', name: 'Payment received')}</BANKTRANLIST></CCSTMTRS></CCSTMTTRNRS></CREDITCARDMSGSRSV1></OFX>';
      final doc = await repo.inspectOfx(_bytes(xml));
      var p = await repo.previewOfxImport(
        doc,
        statementId: doc.statements.single.id,
        accountId: card,
      );
      expect(p.rows.first.canImport, true);
      expect(p.rows.last.needsReview, true);
      p = await repo.previewOfxImport(
        doc,
        statementId: doc.statements.single.id,
        accountId: card,
        classifications: {
          2: const CsvRowClassification(kind: FlowKind.transfer),
        },
      );
      await repo.commitOfxImport(p.id, selectedRows: {1, 2});
      expect(
        (await repo.getAccounts())
            .singleWhere((a) => a.id == card)
            .balanceMinor,
        -500,
      );
      final report = await repo.report(DateRange());
      expect(report.expenseMinor, 500);
      expect(report.incomeMinor, 0);
      await repo.addAccount(
        name: 'Wrong duplicate card',
        institution: 'Synthetic bank',
        kind: AccountKind.creditCard,
        openingBalanceMinor: 0,
      );
      final other = (await repo.getAccounts())
          .singleWhere((a) => a.name == 'Wrong duplicate card')
          .id;
      p = await repo.previewOfxImport(
        doc,
        statementId: doc.statements.single.id,
        accountId: other,
      );
      expect(p.rows.every((r) => r.errors.isNotEmpty), true);
      await expectLater(
        repo.commitOfxImport(p.id, selectedRows: {1, 2}),
        throwsStateError,
      );
    });
  });
}
