import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../domain/ofx_models.dart';
import '../domain/models.dart';

const maxOfxBytes = 10 * 1024 * 1024;

/// Local-only OFX banking subset. No XML engine, entity resolver, DTD, network,
/// or executable content is used. SGML permits omitted leaf closing tags only.
List<OfxStatement> decodeOfx(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length > maxOfxBytes) {
    throw const FormatException('Choose an OFX/QFX statement up to 10 MiB.');
  }
  final asciiHeader = latin1.decode(bytes.take(4096).toList());
  final sgml = RegExp(
    r'^\s*OFXHEADER\s*:\s*1\d\d',
    caseSensitive: false,
  ).hasMatch(asciiHeader);
  String text;
  if (sgml &&
      RegExp(
        r'CHARSET\s*:\s*1252\b',
        caseSensitive: false,
      ).hasMatch(asciiHeader)) {
    const cp = [
      0x20ac,
      0,
      0x201a,
      0x192,
      0x201e,
      0x2026,
      0x2020,
      0x2021,
      0x2c6,
      0x2030,
      0x160,
      0x2039,
      0x152,
      0,
      0x17d,
      0,
      0,
      0x2018,
      0x2019,
      0x201c,
      0x201d,
      0x2022,
      0x2013,
      0x2014,
      0x2dc,
      0x2122,
      0x161,
      0x203a,
      0x153,
      0,
      0x17e,
      0x178,
    ];
    text = String.fromCharCodes(
      bytes.map((b) {
        if (b < 128 || b >= 160) return b;
        final value = cp[b - 128];
        if (value == 0)
          throw const FormatException('Invalid Windows-1252 text.');
        return value;
      }),
    );
  } else {
    if (sgml &&
        RegExp(
          r'CHARSET\s*:\s*(?!NONE\b|UTF-8\b|65001\b|USASCII\b)[^\r\n]+',
          caseSensitive: false,
        ).hasMatch(asciiHeader)) {
      throw const FormatException(
        'Unsupported statement encoding. Export UTF-8 or Windows-1252 OFX.',
      );
    }
    text = utf8.decode(bytes, allowMalformed: false);
  }
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  if (RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]').hasMatch(text) ||
      RegExp(r'<!DOCTYPE|<!ENTITY', caseSensitive: false).hasMatch(text)) {
    throw const FormatException(
      'Statements cannot contain document types, external entities, or control characters.',
    );
  }
  final rootStart = text.indexOf('<OFX>');
  if (rootStart < 0 || rootStart > 4096)
    throw const FormatException(
      'This is not a supported OFX/QFX banking statement.',
    );
  final prefix = text.substring(0, rootStart);
  if (!sgml &&
      prefix
          .replaceAll(
            RegExp(r'<\?(?:xml|OFX)\s[^?]*\?>', caseSensitive: false),
            '',
          )
          .trim()
          .isNotEmpty) {
    throw const FormatException('Unsupported OFX document header.');
  }
  if (RegExp(
    r'encoding\s*=\s*["\x27](?!UTF-8["\x27]|US-ASCII["\x27])',
    caseSensitive: false,
  ).hasMatch(prefix)) {
    throw const FormatException('Export this XML statement as UTF-8.');
  }
  final root = _parse(text.substring(rootStart), sgml);
  if (root.descendants('STATUS').any((status) => status.value('CODE') != '0'))
    throw const FormatException(
      'The file reports a bank response error. Download a successful statement before importing.',
    );
  final fi = root.descendants('FI').toList();
  String institution = '';
  if (fi.length == 1) institution = fi.single.value('FID', optional: true);
  if (institution.isEmpty && fi.length == 1)
    institution = fi.single.value('ORG', optional: true);
  final statements = [
    ...root.descendants('STMTRS'),
    ...root.descendants('CCSTMTRS'),
  ];
  if (statements.isEmpty || statements.length > 30)
    throw const FormatException(
      'Import 1–30 bank or credit-card statements at a time. Investment statements are not supported.',
    );
  final output = <OfxStatement>[];
  var total = 0;
  final sources = <String>{};
  for (final statement in statements) {
    if (statement.value('CURDEF') != 'USD')
      throw const FormatException(
        'Only USD statements are supported. No currency conversion is guessed.',
      );
    final credit = statement.name == 'CCSTMTRS';
    final account = statement.one(credit ? 'CCACCTFROM' : 'BANKACCTFROM');
    final accountId = account.value('ACCTID');
    final bank = credit ? institution : account.value('BANKID');
    if (bank.isEmpty || accountId.length > 128 || bank.length > 128)
      throw const FormatException(
        'The statement needs a stable bank and account identifier.',
      );
    final source = sha256
        .convert(
          utf8.encode(
            jsonEncode([credit ? 'card' : 'bank', bank, accountId, 'USD']),
          ),
        )
        .toString();
    if (!sources.add(source))
      throw const FormatException(
        'Choose a file containing one statement per account.',
      );
    final transactions = <OfxTransaction>[];
    for (final node
        in statement
            .one('BANKTRANLIST')
            .children
            .where((n) => n.name == 'STMTTRN')) {
      if (++total > 50000)
        throw const FormatException(
          'Import at most 50,000 statement transactions.',
        );
      final errors = <String>[];
      var fitId = '', payee = '', memo = '', type = '';
      var date = DateTime(1900), amount = 0;
      try {
        fitId = node.value('FITID');
        if (fitId.length > 255)
          throw const FormatException('The bank transaction ID is too long.');
        date = parseOfxDate(node.value('DTPOSTED'));
        amount = parseOfxMoney(node.value('TRNAMT'));
        type = node.value('TRNTYPE');
        memo = node.value('MEMO', optional: true);
        payee = node.value('NAME', optional: true);
        if (payee.isEmpty) payee = memo;
        if (payee.isEmpty || payee.length > 200 || memo.length > 2000)
          throw const FormatException(
            'A description up to 200 characters and memo up to 2,000 characters are required.',
          );
        if (node.children.any(
          (n) => {
            'CORRECTFITID',
            'CORRECTACTION',
            'CURRENCY',
            'ORIGCURRENCY',
          }.contains(n.name),
        ))
          throw const FormatException(
            'This transaction is a bank correction or foreign-currency entry. Review it outside this import; no amount is guessed.',
          );
      } on FormatException catch (error) {
        errors.add(error.message.toString());
      }
      transactions.add(
        OfxTransaction(
          number: transactions.length + 1,
          fitId: fitId,
          date: date,
          amountMinor: amount,
          payee: payee,
          memo: memo,
          type: type,
          errors: List.unmodifiable(errors),
        ),
      );
    }
    if (transactions.isEmpty)
      throw const FormatException(
        'This statement contains no posted transactions.',
      );
    final tail = accountId.length > 4
        ? accountId.substring(accountId.length - 4)
        : accountId;
    output.add(
      OfxStatement(
        id: source,
        sourceAccount: source,
        label: '${credit ? 'Credit card' : 'Bank account'} ••••$tail',
        isCreditCard: credit,
        transactions: List.unmodifiable(transactions),
      ),
    );
  }
  return List.unmodifiable(output);
}

int parseOfxMoney(String value) {
  final match = RegExp(r'^([+-]?\d+)(?:\.(\d+))?$').firstMatch(value.trim());
  if (match == null || value.length > 64)
    throw const FormatException(
      'The statement amount is not an exact decimal dollar value.',
    );
  final fraction = (match[2] ?? '').replaceFirst(RegExp(r'0+$'), '');
  if (fraction.length > 2)
    throw const FormatException(
      'The statement has a fractional cent; no rounding is guessed.',
    );
  return parseMoneyMinor('${match[1]}${fraction.isEmpty ? '' : '.$fraction'}');
}

/// Keeps the bank's posting calendar date, without shifting it across timezones.
DateTime parseOfxDate(String value) {
  final m = RegExp(
    r'^(\d{4})(\d{2})(\d{2})(?:(\d{2})(\d{2})(\d{2})(?:\.\d{1,3})?)?(?:\[([+-]?\d{1,2}(?:\.\d{1,2})?)(?::[A-Za-z0-9 +_-]{1,20})?\])?$',
  ).firstMatch(value.trim());
  if (m == null) throw const FormatException('Invalid OFX posting date.');
  final year = int.parse(m[1]!),
      month = int.parse(m[2]!),
      day = int.parse(m[3]!);
  final date = DateTime(year, month, day);
  if (year < 1900 ||
      date.year != year ||
      date.month != month ||
      date.day != day ||
      (m[4] != null &&
          (int.parse(m[4]!) > 23 ||
              int.parse(m[5]!) > 59 ||
              int.parse(m[6]!) > 60)) ||
      (m[7] != null && double.parse(m[7]!).abs() > 12))
    throw const FormatException('Invalid OFX calendar date or time.');
  return date;
}

class _Node {
  _Node(this.name);
  final String name;
  String text = '';
  final children = <_Node>[];
  Iterable<_Node> descendants(String name) sync* {
    for (final child in children) {
      if (child.name == name) yield child;
      yield* child.descendants(name);
    }
  }

  _Node one(String name) {
    final matches = children.where((child) => child.name == name).toList();
    if (matches.length != 1)
      throw FormatException(
        'The statement must contain exactly one $name field.',
      );
    return matches.single;
  }

  String value(String name, {bool optional = false}) {
    if (optional && !children.any((child) => child.name == name)) return '';
    final node = one(name);
    if (node.children.isNotEmpty || node.text.trim().isEmpty)
      throw FormatException('Invalid $name field.');
    return node.text.trim();
  }
}

String _entities(String text) => text.replaceAllMapped(
  RegExp(r'&[^;\s<]{1,32};'),
  (m) {
    final value = m[0]!;
    final named = {
      '&amp;': '&',
      '&lt;': '<',
      '&gt;': '>',
      '&quot;': '"',
      '&apos;': "'",
    };
    if (named.containsKey(value)) return named[value]!;
    final match = RegExp(r'^&#(x[0-9a-fA-F]+|[0-9]+);$').firstMatch(value);
    if (match == null) throw const FormatException('Unknown statement entity.');
    final raw = match[1]!;
    final code = int.tryParse(
      raw.startsWith('x') ? raw.substring(1) : raw,
      radix: raw.startsWith('x') ? 16 : 10,
    );
    if (code == null ||
        code < 32 ||
        code > 0x10ffff ||
        (code >= 0xd800 && code <= 0xdfff))
      throw const FormatException('Invalid statement character entity.');
    return String.fromCharCode(code);
  },
);

_Node _parse(String input, bool sgml) {
  final stack = <_Node>[], roots = <_Node>[];
  var cursor = 0, nodes = 0;
  while (cursor < input.length) {
    if (input.startsWith('<!--', cursor)) {
      final end = input.indexOf('-->', cursor + 4);
      if (end < 0) throw const FormatException('Unclosed statement comment.');
      cursor = end + 3;
      continue;
    }
    if (input.startsWith('<![CDATA[', cursor)) {
      final end = input.indexOf(']]>', cursor + 9);
      if (end < 0 || stack.isEmpty)
        throw const FormatException('Invalid statement CDATA.');
      stack.last.text += input.substring(cursor + 9, end);
      cursor = end + 3;
      continue;
    }
    if (input[cursor] != '<') {
      final found = input.indexOf('<', cursor),
          end = found < 0 ? input.length : found;
      final raw = input.substring(cursor, end);
      if (raw.trim().isNotEmpty) {
        if (stack.isEmpty ||
            stack.last.children.isNotEmpty ||
            raw.length > 100000)
          throw const FormatException('Unexpected statement text.');
        if (RegExp(r'&(?!amp;|lt;|gt;|quot;|apos;|#[0-9]+;|#x[0-9a-fA-F]+;)')
            .hasMatch(raw))
          throw const FormatException('Invalid statement entity.');
        stack.last.text += _entities(raw);
      }
      cursor = end;
      continue;
    }
    final end = input.indexOf('>', cursor);
    if (end < 0 || end - cursor > 80)
      throw const FormatException('Invalid statement tag.');
    final tag = input.substring(cursor + 1, end);
    final match = RegExp(r'^(/?)([A-Z][A-Z0-9_.]*)(/?)$').firstMatch(tag);
    if (match == null)
      throw const FormatException('Unsupported statement tag or attribute.');
    final name = match[2]!, closing = match[1] == '/';
    if (sgml &&
        stack.isNotEmpty &&
        stack.last.text.trim().isNotEmpty &&
        (!closing || stack.last.name != name))
      stack.removeLast();
    if (closing) {
      if (match[3] == '/' || stack.isEmpty || stack.last.name != name)
        throw const FormatException('Statement tags are not correctly nested.');
      stack.removeLast();
    } else {
      if (++nodes > 600000 || stack.length >= 32)
        throw const FormatException(
          'The statement structure is too large or deeply nested.',
        );
      if (stack.isNotEmpty && stack.last.text.trim().isNotEmpty)
        throw const FormatException('Unexpected nested statement field.');
      final node = _Node(name);
      if (stack.isEmpty) {
        roots.add(node);
      } else {
        stack.last.children.add(node);
      }
      if (match[3] != '/') stack.add(node);
    }
    cursor = end + 1;
  }
  if (stack.isNotEmpty || roots.length != 1 || roots.single.name != 'OFX')
    throw const FormatException('The OFX document is incomplete.');
  return roots.single;
}
