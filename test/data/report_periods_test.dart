import 'dart:io';

import 'package:cashflow/data/finance_repository.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/cashflow_series.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final period in [ReportPeriod.last3Months, ReportPeriod.last6Months]) {
    test(
      '$period reports and graph agree at boundaries, with refunds and transfers',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'lantern-period-fixture-',
        );
        final repo = await FinanceRepository.open(
          '${directory.path}/fixture.sqlite',
          allowPlaintextForTesting: true,
        );
        try {
          final now = DateTime(2024, 8, 30);
          final range = DateRange.forPeriod(period, now);
          final start = range.start!, end = range.endExclusive!;
          await repo.addAccount(
            name: 'Checking',
            institution: 'Fixture',
            kind: AccountKind.checking,
            openingBalanceMinor: 0,
          );
          await repo.addAccount(
            name: 'Savings',
            institution: 'Fixture',
            kind: AccountKind.savings,
            openingBalanceMinor: 0,
          );
          final accounts = await repo.getAccounts();
          final checking = accounts.singleWhere((a) => a.name == 'Checking').id;
          final savings = accounts.singleWhere((a) => a.name == 'Savings').id;
          Future<void> add(
            DateTime day,
            int amount,
            FlowKind kind, {
            bool pending = false,
          }) => repo.addEntry(
            accountId: checking,
            occurredOn: day,
            payee: 'Fixture',
            category: 'Fixture',
            amountMinor: amount,
            kind: kind,
            isPending: pending,
          );
          await add(
            DateTime(start.year, start.month, start.day - 1),
            -100,
            FlowKind.expense,
          );
          await add(start, 10000, FlowKind.income);
          await add(
            DateTime(start.year, start.month, start.day + 10),
            -1000,
            FlowKind.expense,
          );
          await add(now, 200, FlowKind.expense);
          await add(end, 99999, FlowKind.income);
          await add(start, -3000, FlowKind.expense, pending: true);
          await repo.addTransfer(
            fromAccountId: checking,
            toAccountId: savings,
            occurredOn: start,
            amountMinor: 1000,
          );
          final report = await repo.report(range);
          expect(report.incomeMinor, 10000);
          expect(report.expenseMinor, 800);
          expect(report.netMinor, 9200);
          expect(report.pendingCount, 1);
          expect(report.transferCount, 1);
          expect(report.daily.first.date, start);
          expect(report.daily.last.date, now);
          final series = CashflowSeries.fromDaily(report.daily, range, now);
          expect(
            series.buckets.fold<int>(0, (sum, b) => sum + b.incomeMinor),
            report.incomeMinor,
          );
          expect(
            series.buckets.fold<int>(0, (sum, b) => sum + b.expenseMinor),
            report.expenseMinor,
          );
          expect(
            series.buckets.fold<int>(0, (sum, b) => sum + b.netMinor),
            report.netMinor,
          );
          expect((await repo.report(range, accountId: savings)).netMinor, 0);
        } finally {
          await repo.close();
          await directory.delete(recursive: true);
        }
      },
    );
  }
}
