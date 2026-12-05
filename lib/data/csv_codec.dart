import 'dart:convert';
import 'dart:typed_data';

import '../domain/csv_models.dart';
import '../domain/models.dart';

const maxCsvBytes = 10 * 1024 * 1024;
const maxCsvRows = 50000;

/// Strict quoted CSV (RFC 4180), also accepting LF files and an explicit tab or
/// semicolon delimiter. No numeric/date coercion is performed during decoding.
List<List<String>> decodeCsv(Uint8List bytes, {String delimiter = ','}) {
  if (bytes.isEmpty || bytes.length > maxCsvBytes) {
    throw const FormatException(
      'Choose a nonempty CSV file no larger than 10 MiB.',
    );
  }
  if (![',', ';', '\t'].contains(delimiter)) {
    throw const FormatException(
      'Choose comma, semicolon, or tab as the delimiter.',
    );
  }
  String input;
  try {
    input = utf8.decode(bytes, allowMalformed: false);
  } on FormatException {
    throw const FormatException(
      'This file is not UTF-8. Export it as CSV UTF-8 first.',
    );
  }
  if (input.startsWith('\uFEFF')) input = input.substring(1);
  if (input.contains('\u0000'))
    throw const FormatException('CSV cannot contain null characters.');
  final records = <List<String>>[];
  var record = <String>[];
  var field = StringBuffer();
  var quoted = false;
  var closedQuote = false;
  var started = false;
  void finishField() {
    if (field.length > 100000)
      throw const FormatException('A CSV field is too large.');
    record.add(field.toString());
    if (record.length > 100)
      throw const FormatException('CSV supports at most 100 columns.');
    field = StringBuffer();
    closedQuote = false;
    started = false;
  }

  void finishRecord() {
    finishField();
    records.add(List.unmodifiable(record));
    if (records.length > maxCsvRows + 1)
      throw const FormatException('Import at most 50,000 rows at a time.');
    record = <String>[];
  }

  for (var i = 0; i < input.length; i++) {
    final char = input[i];
    if (quoted) {
      if (char == '"') {
        if (i + 1 < input.length && input[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          quoted = false;
          closedQuote = true;
        }
      } else {
        field.write(char);
      }
      continue;
    }
    if (char == delimiter) {
      finishField();
    } else if (char == '\r' || char == '\n') {
      if (char == '\r' && i + 1 < input.length && input[i + 1] == '\n') i++;
      finishRecord();
    } else if (closedQuote) {
      throw const FormatException('Unexpected text after a quoted CSV field.');
    } else if (char == '"') {
      if (started)
        throw const FormatException(
          'Quotes inside a CSV field must be escaped.',
        );
      quoted = true;
      started = true;
    } else {
      field.write(char);
      started = true;
    }
  }
  if (quoted) throw const FormatException('A quoted CSV field was not closed.');
  if (started || closedQuote || record.isNotEmpty) finishRecord();
  if (records.length < 2 ||
      records.first.every((value) => value.trim().isEmpty)) {
    throw const FormatException(
      'The CSV needs a header and at least one data row.',
    );
  }
  return List.unmodifiable(records);
}

/// Accepts US currency notation without ever parsing a floating-point value.
int parseCsvMoney(String source) {
  var value = source.trim();
  var negative = false;
  if (value.startsWith('(') && value.endsWith(')')) {
    negative = true;
    value = value.substring(1, value.length - 1).trim();
  }
  var sign = '';
  if (value.startsWith('-') || value.startsWith('+')) {
    sign = value[0];
    value = value.substring(1);
  }
  if (negative && sign.isNotEmpty)
    throw const FormatException('Use one amount sign.');
  if (value.startsWith(r'$')) value = value.substring(1);
  if (!RegExp(r'^(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d{1,2})?$').hasMatch(value)) {
    throw const FormatException(
      'Use dollars and up to two decimal places, such as 1,234.56.',
    );
  }
  return parseMoneyMinor(
    '${negative ? '-' : sign}${value.replaceAll(',', '')}',
  );
}

DateTime parseCsvDate(String source, CsvDateFormat format) {
  final value = source.trim();
  final match =
      (format == CsvDateFormat.iso
              ? RegExp(r'^(\d{4})-(\d{2})-(\d{2})$')
              : RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$'))
          .firstMatch(value);
  if (match == null)
    throw FormatException(
      'Date does not match ${format.name.toUpperCase()} format.',
    );
  final a = int.parse(match[1]!);
  final b = int.parse(match[2]!);
  final c = int.parse(match[3]!);
  final (year, month, day) = switch (format) {
    CsvDateFormat.iso => (a, b, c),
    CsvDateFormat.us => (c, a, b),
    CsvDateFormat.eu => (c, b, a),
  };
  final date = DateTime(year, month, day);
  if (year < 1900 ||
      date.year != year ||
      date.month != month ||
      date.day != day) {
    throw const FormatException('Date is not a real calendar date after 1899.');
  }
  return date;
}

String csvMoney(int amountMinor) =>
    '${amountMinor < 0 ? '-' : ''}${amountMinor.abs() ~/ 100}.${(amountMinor.abs() % 100).toString().padLeft(2, '0')}';

bool needsCsvTextEscape(String value) =>
    value.startsWith("'") ||
    RegExp(r'^[\s\uFEFF]*[=+\-@＝＋－＠]').hasMatch(value) ||
    value.startsWith('\t') ||
    value.startsWith('\r') ||
    value.startsWith('\n');

/// Quotes all fields and neutralizes spreadsheet formula prefixes in text.
/// Amounts are generated from integer cents by the exporter, never user text.
String csvCell(String source, {bool trustedNumber = false}) {
  var value = source;
  if (!trustedNumber && needsCsvTextEscape(value)) {
    value = "'${value}";
  }
  return '"${value.replaceAll('"', '""')}"';
}
