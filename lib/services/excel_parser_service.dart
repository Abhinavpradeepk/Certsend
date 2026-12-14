import 'dart:convert';
import 'dart:io';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:uuid/uuid.dart';

import '../models/participant.dart';

class ExcelParseResult {
  const ExcelParseResult({
    required this.headers,
    required this.participants,
    required this.totalRows,
    this.detectedEmailColumn,
  });

  final List<String> headers;
  final List<Participant> participants;
  final int totalRows;
  final String? detectedEmailColumn;

  /// Returns a copy of this parse result where each participant's `EMAIL`
  /// field is populated from [emailColumn] (while preserving the source column).
  ExcelParseResult withEmailColumn(String? emailColumn) {
    if (emailColumn == null || emailColumn.isEmpty) {
      return ExcelParseResult(
        headers: headers,
        participants: participants,
        totalRows: totalRows,
        detectedEmailColumn: null,
      );
    }

    final updatedParticipants = participants.map((participant) {
      final rawEmail = participant.values[emailColumn] ?? '';
      final cleanedEmail = ExcelParserService.cleanEmailValue(rawEmail);
      final updatedValues = Map<String, String>.from(participant.values);
      updatedValues['EMAIL'] = cleanedEmail;
      return participant.copyWith(values: updatedValues);
    }).toList();

    final updatedHeaders = headers.contains('EMAIL')
        ? headers
        : [...headers, 'EMAIL'];

    return ExcelParseResult(
      headers: updatedHeaders,
      participants: updatedParticipants,
      totalRows: updatedParticipants.length,
      detectedEmailColumn: emailColumn,
    );
  }

  int countValidEmailsInColumn(String? column) {
    if (column == null || column.isEmpty) return 0;
    return participants
        .where(
          (p) => ExcelParserService.isValidEmail(
            ExcelParserService.cleanEmailValue(p.values[column] ?? ''),
          ),
        )
        .length;
  }
}

class ExcelParserService {
  static const _uuid = Uuid();
  static final _emailRegex = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
  static final _embeddedEmailRegex = RegExp(r'[^\s@"<>]+@[^\s@"<>]+\.[^\s@"<>]+');
  static final _invisibleCharsRegex = RegExp(r'[\u200B-\u200D\uFEFF]');

  static bool isValidEmail(String value) => _emailRegex.hasMatch(value.trim());

  static String cleanEmailValue(String raw) {
    var cleaned = raw.replaceAll(_invisibleCharsRegex, '').trim();
    if (cleaned.toLowerCase().startsWith('mailto:')) {
      cleaned = cleaned.substring(7).trim();
    }
    return cleaned;
  }

  Future<ExcelParseResult> parseFile(String filePath, {List<int>? fileBytes}) async {
    List<int> bytes;
    if (fileBytes != null && fileBytes.isNotEmpty) {
      bytes = fileBytes;
    } else {
      final file = File(filePath);
      if (!await file.exists()) {
        throw const FileSystemException('Selected file does not exist or access was denied.');
      }
      bytes = await file.readAsBytes();
    }

    final extension = filePath.split('.').last.toLowerCase();

    if (extension == 'csv') {
      return _parseCsv(bytes);
    } else if (extension == 'xlsx' || extension == 'xls' || extension.isEmpty) {
      return _parseExcel(bytes);
    } else {
      try {
        return _parseExcel(bytes);
      } catch (_) {
        return _parseCsv(bytes);
      }
    }
  }

  ExcelParseResult _parseCsv(List<int> bytes) {
    String content;
    try {
      content = utf8.decode(bytes);
    } catch (_) {
      content = latin1.decode(bytes);
    }

    final rows = csv.decoder.convert(content);
    if (rows.isEmpty) {
      return const ExcelParseResult(headers: [], participants: [], totalRows: 0);
    }

    final rawHeaders = rows.first.map((e) => _cleanCellText(e.toString())).toList();
    final headers = _normalizeHeaders(rawHeaders);
    final participants = <Participant>[];

    for (var i = 1; i < rows.length; i++) {
      final row = rows[i];
      if (row.isEmpty || row.every((c) => c.toString().trim().isEmpty)) continue;

      final values = <String, String>{};
      for (var j = 0; j < headers.length; j++) {
        final val = j < row.length ? _cleanCellText(row[j].toString()) : '';
        values[headers[j]] = val;
      }

      participants.add(Participant(
        id: _uuid.v4(),
        values: values,
      ));
    }

    return _finalizeResult(headers, participants);
  }

  ExcelParseResult _parseExcel(List<int> bytes) {
    Excel excel;
    try {
      excel = Excel.decodeBytes(bytes);
    } catch (e) {
      throw const FormatException(
        'Unable to decode Excel file. Please ensure it is a valid .xlsx spreadsheet (or export legacy .xls as .xlsx / .csv).',
      );
    }

    if (excel.tables.isEmpty) {
      return const ExcelParseResult(headers: [], participants: [], totalRows: 0);
    }

    String? sheetName;
    for (final name in excel.tables.keys) {
      final t = excel.tables[name];
      if (t != null && t.rows.isNotEmpty) {
        sheetName = name;
        break;
      }
    }

    if (sheetName == null) {
      return const ExcelParseResult(headers: [], participants: [], totalRows: 0);
    }

    final sheet = excel.tables[sheetName]!;
    if (sheet.rows.isEmpty) {
      return const ExcelParseResult(headers: [], participants: [], totalRows: 0);
    }

    int headerRowIndex = 0;
    List<Data?>? rawHeaderRow;
    for (var i = 0; i < sheet.rows.length; i++) {
      final row = sheet.rows[i];
      if (row.any((cell) => _getCellValueString(cell).isNotEmpty)) {
        headerRowIndex = i;
        rawHeaderRow = row;
        break;
      }
    }

    if (rawHeaderRow == null) {
      return const ExcelParseResult(headers: [], participants: [], totalRows: 0);
    }

    final rawHeaders = rawHeaderRow.map((cell) => _getCellValueString(cell)).toList();
    final headers = _normalizeHeaders(rawHeaders);
    final participants = <Participant>[];

    for (var i = headerRowIndex + 1; i < sheet.rows.length; i++) {
      final row = sheet.rows[i];
      if (row.every((cell) => _getCellValueString(cell).isEmpty)) {
        continue;
      }

      final values = <String, String>{};
      for (var j = 0; j < headers.length; j++) {
        final cell = j < row.length ? row[j] : null;
        final val = _getCellValueString(cell);
        values[headers[j]] = val;
      }

      participants.add(Participant(
        id: _uuid.v4(),
        values: values,
      ));
    }

    return _finalizeResult(headers, participants);
  }

  ExcelParseResult _finalizeResult(
    List<String> headers,
    List<Participant> participants,
  ) {
    final detectedEmailColumn = detectEmailColumn(headers, participants);
    final normalizedParticipants = detectedEmailColumn == null
        ? participants
        : participants.map((p) {
            final currentEmail = cleanEmailValue(p.values['EMAIL'] ?? '');
            if (currentEmail.isNotEmpty) return p;

            final fetchedEmail = cleanEmailValue(
              p.values[detectedEmailColumn] ?? '',
            );
            if (fetchedEmail.isEmpty) return p;

            final updatedValues = Map<String, String>.from(p.values);
            updatedValues['EMAIL'] = fetchedEmail;
            return p.copyWith(values: updatedValues);
          }).toList();

    return ExcelParseResult(
      headers: headers,
      participants: normalizedParticipants,
      totalRows: normalizedParticipants.length,
      detectedEmailColumn: detectedEmailColumn,
    );
  }

  /// Detects which spreadsheet column holds participant email addresses.
  static String? detectEmailColumn(
    List<String> headers,
    List<Participant> participants,
  ) {
    if (headers.isEmpty) return null;

    const preferredExact = [
      'EMAIL',
      'EMAILADDRESS',
      'EMAILID',
      'MAILID',
      'MAILADDRESS',
      'PARTICIPANTEMAIL',
      'STUDENTEMAIL',
      'USEREMAIL',
      'RECIPIENTEMAIL',
      'CONTACTEMAIL',
      'EMAILS',
      'MAIL',
      'GMAIL',
    ];

    final compactToHeader = <String, String>{};
    for (final h in headers) {
      final compact = h.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
      compactToHeader.putIfAbsent(compact, () => h);
    }

    for (final target in preferredExact) {
      final match = compactToHeader[target];
      if (match != null) return match;
    }

    for (final h in headers) {
      final compact = h.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
      if (compact.contains('EMAIL')) {
        return h;
      }
    }

    // Check headers containing 'MAIL' if their values look like email addresses
    for (final h in headers) {
      final compact = h.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
      if (compact.contains('MAIL')) {
        final hasEmailValue = participants.any(
          (p) => isValidEmail(cleanEmailValue(p.values[h] ?? '')),
        );
        if (hasEmailValue) return h;
      }
    }

    // Content-based fallback when header name is generic (e.g., "Contact", "Column_4")
    String? bestHeader;
    int bestMatches = 0;
    for (final h in headers) {
      var matches = 0;
      for (final p in participants) {
        if (isValidEmail(cleanEmailValue(p.values[h] ?? ''))) {
          matches++;
        }
      }
      if (matches > bestMatches) {
        bestMatches = matches;
        bestHeader = h;
      }
    }

    return bestMatches > 0 ? bestHeader : null;
  }

  String _getCellValueString(Data? cell) {
    if (cell == null) return '';
    final val = cell.value;
    if (val == null) return '';

    if (val is TextCellValue) {
      // TextSpan.toString() concatenates both `text` and rich-text `children`.
      return _cleanCellText(val.value.toString());
    }
    if (val is IntCellValue) {
      return val.value.toString().trim();
    }
    if (val is DoubleCellValue) {
      final d = val.value;
      if (d == d.toInt()) {
        return d.toInt().toString();
      }
      return d.toString().trim();
    }
    if (val is DateCellValue) {
      return '${val.year}-${val.month.toString().padLeft(2, '0')}-${val.day.toString().padLeft(2, '0')}';
    }
    if (val is DateTimeCellValue) {
      return '${val.year}-${val.month.toString().padLeft(2, '0')}-${val.day.toString().padLeft(2, '0')}';
    }
    if (val is BoolCellValue) {
      return val.value.toString();
    }
    if (val is FormulaCellValue) {
      final formula = val.formula.trim();
      final embeddedEmail = _embeddedEmailRegex.firstMatch(formula);
      if (formula.toUpperCase().contains('HYPERLINK') && embeddedEmail != null) {
        return cleanEmailValue(embeddedEmail.group(0)!);
      }
      return _cleanCellText(formula);
    }

    final str = _cleanCellText(val.toString());
    final match = RegExp(r'TextSpan\(text:\s*(.*?)(?:,|\))').firstMatch(str);
    if (match != null && match.group(1) != null) {
      return _cleanCellText(match.group(1)!);
    }
    return str;
  }

  String _cleanCellText(String raw) {
    var cleaned = raw.replaceAll(_invisibleCharsRegex, '').trim();
    if (cleaned.toLowerCase().startsWith('mailto:')) {
      cleaned = cleaned.substring(7).trim();
    }
    return cleaned;
  }

  List<String> _normalizeHeaders(List<String> rawHeaders) {
    // Trim trailing empty columns that carry no header name
    var lastNonEmpty = rawHeaders.length - 1;
    while (lastNonEmpty >= 0 && rawHeaders[lastNonEmpty].trim().isEmpty) {
      lastNonEmpty--;
    }
    final trimmed = lastNonEmpty >= 0
        ? rawHeaders.sublist(0, lastNonEmpty + 1)
        : rawHeaders;

    final headers = <String>[];
    final seenCounts = <String, int>{};
    for (var i = 0; i < trimmed.length; i++) {
      var h = trimmed[i].trim().toUpperCase();
      if (h.isEmpty) h = 'COLUMN_${i + 1}';

      final count = (seenCounts[h] ?? 0) + 1;
      seenCounts[h] = count;
      if (count > 1) {
        h = '${h}_$count';
      }
      headers.add(h);
    }
    return headers;
  }
}
