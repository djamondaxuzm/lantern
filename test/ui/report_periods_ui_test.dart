import 'dart:io';
import 'dart:ui' as ui;

import 'package:cashflow/app.dart';
import 'package:cashflow/app_controller.dart';
import 'package:cashflow/domain/models.dart';
import 'package:cashflow/domain/cashflow_series.dart';
import 'package:cashflow/ui/cashflow_chart.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test_vault.dart';
import 'preview_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadPreviewFonts);
  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'overview offers three and six month filters at ${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final folder = await tester.runAsync(
          () => Directory.systemTemp.createTemp('lantern-period-ui-'),
        );
        final controller = await tester.runAsync(
          () => AppController.open(
            directory: folder!.path,
            demo: true,
            now: DateTime(2026, 12, 6),
            vault: TestVault(),
          ),
        );
        addTearDown(() async {
          await controller!.close();
          controller.dispose();
          await folder!.delete(recursive: true);
        });
        await tester.pumpWidget(CashflowApp(controller: controller!));
        await tester.pumpAndSettle();
        final dropdown = find
            .byType(DropdownButtonFormField<ReportPeriod>)
            .first;
        for (final period in [
          ReportPeriod.last3Months,
          ReportPeriod.last6Months,
        ]) {
          await tester.ensureVisible(dropdown);
          await tester.tap(dropdown);
          await tester.pumpAndSettle();
          expect(find.text(periodLabel(period)), findsWidgets);
          await tester.tap(find.text(periodLabel(period)).last);
          // Repository work uses real IO; let it complete without advancing only
          // Flutter's fake timer while a progress indicator keeps animating.
          for (
            var attempt = 0;
            attempt < 100 && controller.loading;
            attempt++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();
          expect(controller.period, period);
          expect(controller.loading, false);
          expect(controller.error, isNull);
          expect(tester.takeException(), isNull);
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    for (final period in [ReportPeriod.last3Months, ReportPeriod.last6Months]) {
      testWidgets(
        '$period chart displays bounded calendar intervals at ${width.toInt()}px',
        (tester) async {
          tester.view.physicalSize = Size(width, 600);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final capture = GlobalKey();
          final now = DateTime(2026, 12, 6);
          final range = DateRange.forPeriod(period, now);
          final daily = <DailyFlow>[];
          var day = range.start!;
          var n = 0;
          while (day.isBefore(range.endExclusive!)) {
            daily.add(
              DailyFlow(
                date: day,
                incomeMinor: n % 14 == 0 ? 175000 : 0,
                expenseMinor: n % 10 == 0 ? -1500 : 2200 + n * 31,
              ),
            );
            day = DateTime(day.year, day.month, day.day + 1);
            n++;
          }
          final report = CashflowReport(
            incomeMinor: daily.fold(0, (sum, day) => sum + day.incomeMinor),
            expenseMinor: daily.fold(0, (sum, day) => sum + day.expenseMinor),
            daily: daily,
          );
          await tester.pumpWidget(
            RepaintBoundary(
              key: capture,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                home: Scaffold(
                  body: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: CashflowChart(
                        report: report,
                        range: range,
                        now: now,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.text(
              period == ReportPeriod.last3Months
                  ? 'Weekly totals (Mon–Sun)'
                  : 'Monthly totals',
            ),
            findsOneWidget,
          );
          expect(find.textContaining(formatDate(range.start!)), findsOneWidget);
          expect(find.textContaining(formatDate(now)), findsOneWidget);
          expect(tester.takeException(), isNull);
          final series = CashflowSeries.fromDaily(daily, range, now);
          expect(
            series.buckets.length,
            period == ReportPeriod.last3Months ? 13 : 7,
          );
          await tester.runAsync(() async {
            final boundary =
                capture.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 1);
            try {
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final output = File(
                'outputs/previews/${period.name}-${width.toInt()}.png',
              );
              await output.parent.create(recursive: true);
              await output.writeAsBytes(bytes!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        },
      );
    }
  }
}
