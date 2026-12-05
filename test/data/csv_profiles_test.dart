import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/csv_models.dart';
import 'package:cashflow/domain/csv_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const mapping = CsvColumnMapping(
    dateColumn: 0,
    payeeColumn: 1,
    amountColumn: 2,
    dateFormat: CsvDateFormat.us,
  );
  test('CSV mapping binds exact column names after reordering and refuses missing/duplicate names', () {
    final profile = CsvMappingProfile.capture(
      name: 'Bank CSV',
      delimiter: ',',
      headers: ['Date', 'Name', 'Amount'],
      mapping: mapping,
    );
    final changed = CsvMappingProfile.fromJson(profile.toJson())
        .resolve(['Amount', 'Date', 'Name', 'Other']);
    expect(changed.amountColumn, 0);
    expect(changed.dateColumn, 1);
    expect(changed.payeeColumn, 2);
    expect(
      () => profile.resolve(['Date', 'Name', 'Debit']),
      throwsFormatException,
    );
    expect(
      () => profile.resolve(['Date', 'Name', 'Amount', 'Amount']),
      throwsFormatException,
    );
    expect(
      () => CsvMappingProfile.capture(
        name: 'Bad',
        delimiter: ',',
        headers: ['Date', 'Date', 'Amount'],
        mapping: mapping,
      ),
      throwsFormatException,
    );
    expect(
      () => CsvMappingProfile.fromJson({
        ...profile.toJson(),
        'fields': {
          'date': 'Date',
          'payee': 'Name',
          'amount': 'Amount',
          'evil': 'Column',
        },
      }),
      throwsFormatException,
    );
  });
  test('saved CSV mappings persist only in selected encrypted workspace and deletion keeps records', () async {
    final dir = await Directory.systemTemp.createTemp(
      'lantern-profile-fixture-',
    );
    var repo = await FinanceRepository.open(
      '${dir.path}/one.sqlite',
      allowPlaintextForTesting: true,
    );
    final other = await FinanceRepository.open(
      '${dir.path}/two.sqlite',
      allowPlaintextForTesting: true,
    );
    try {
      final profile = CsvMappingProfile.capture(
        name: 'Bank CSV',
        delimiter: ',',
        headers: ['Date', 'Name', 'Amount'],
        mapping: mapping,
      );
      await repo.saveCsvProfile(profile);
      expect((await repo.listCsvProfiles()).single.name, 'Bank CSV');
      expect(await other.listCsvProfiles(), isEmpty);
      await expectLater(repo.saveCsvProfile(profile), throwsStateError);
      await repo.close();
      repo = await FinanceRepository.open(
        '${dir.path}/one.sqlite',
        allowPlaintextForTesting: true,
      );
      final id = (await repo.listCsvProfiles()).single.id;
      await repo.deleteCsvProfile(id);
      expect(await repo.listCsvProfiles(), isEmpty);
    } finally {
      await repo.close();
      await other.close();
      await dir.delete(recursive: true);
    }
  });
}
