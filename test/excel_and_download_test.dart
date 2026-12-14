import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:certisend/models/certificate_field.dart';
import 'package:certisend/models/email_settings.dart';
import 'package:certisend/providers/project_provider.dart';
import 'package:certisend/services/excel_parser_service.dart';
import 'package:certisend/services/pdf_download_service.dart';
import 'package:certisend/services/storage_service.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RealHttpOverrides extends HttpOverrides {}

List<int> _buildWorkbookBytes(List<List<xls.CellValue?>> rows) {
  final excel = xls.Excel.createExcel();
  final sheet = excel['Sheet1'];
  for (final row in rows) {
    sheet.appendRow(row);
  }
  return excel.encode()!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ExcelParserService fetches emails from variant headers, rich-text cells, and mailto links', () async {
    final bytes = _buildWorkbookBytes([
      [
        xls.TextCellValue('Full Name'),
        xls.TextCellValue('Email Address'),
        xls.TextCellValue('Class'),
      ],
      [
        xls.TextCellValue('Alice Mathew'),
        xls.TextCellValue.span(
          const xls.TextSpan(
            children: [
              xls.TextSpan(text: 'mailto:alice@example.com'),
            ],
          ),
        ),
        xls.TextCellValue('CS-A'),
      ],
      [
        xls.TextCellValue('Bob Thomas'),
        xls.TextCellValue('  bob@example.com\u200B '),
        xls.TextCellValue('EC-B'),
      ],
    ]);

    final parser = ExcelParserService();
    final result = await parser.parseFile('participants.xlsx', fileBytes: bytes);

    expect(result.detectedEmailColumn, 'EMAIL ADDRESS');
    expect(result.totalRows, 2);
    expect(result.participants[0].name, 'Alice Mathew');
    expect(result.participants[0].email, 'alice@example.com');
    expect(result.participants[1].email, 'bob@example.com');
    expect(result.countValidEmailsInColumn('EMAIL ADDRESS'), 2);
  });

  test('ExcelParserService detects email column by cell content and supports manual column mapping', () async {
    final bytes = _buildWorkbookBytes([
      [
        xls.TextCellValue('Name'),
        xls.TextCellValue('Primary Contact'),
        xls.TextCellValue('Secondary Contact'),
      ],
      [
        xls.TextCellValue('Neha'),
        xls.TextCellValue('neha.primary@example.com'),
        xls.TextCellValue('neha.alt@example.com'),
      ],
    ]);

    final parser = ExcelParserService();
    final result = await parser.parseFile('contacts.xlsx', fileBytes: bytes);

    expect(result.detectedEmailColumn, 'PRIMARY CONTACT');
    expect(result.participants.first.email, 'neha.primary@example.com');

    final remapped = result.withEmailColumn('SECONDARY CONTACT');
    expect(remapped.detectedEmailColumn, 'SECONDARY CONTACT');
    expect(remapped.participants.first.email, 'neha.alt@example.com');
    expect(remapped.participants.first.values['PRIMARY CONTACT'], 'neha.primary@example.com');
  });

  test('Emails fetched from xlsx are sent individually and all certificates save to ZIP, combined PDF, and folder', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = await Directory.systemTemp.createTemp('certisend_xlsx_dl_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final receivedRequests = <Map<String, dynamic>>[];

      final sub = server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        if (request.uri.path == '/api/send-certificate') {
          receivedRequests.add(jsonDecode(body) as Map<String, dynamic>);
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'messageId': '<id-${receivedRequests.length}>'}));
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });

      try {
        final xlsxBytes = _buildWorkbookBytes([
          [
            xls.TextCellValue('Participant Name'),
            xls.TextCellValue('Mail ID'),
          ],
          [
            xls.TextCellValue('Diya Menon'),
            xls.TextCellValue('diya@example.com'),
          ],
          [
            xls.TextCellValue('Arjun Nair'),
            xls.TextCellValue('arjun@example.com'),
          ],
        ]);

        final parsed = await ExcelParserService().parseFile(
          'batch.xlsx',
          fileBytes: xlsxBytes,
        );

        final storage = StorageService(prefs, documentsDirectory: tempDir);
        final provider = ProjectProvider(storage);
        await provider.updateEmailSettings(
          EmailSettings(
            mode: EmailDeliveryMode.gateway,
            gatewayUrl: 'http://127.0.0.1:${server.port}',
          ),
        );

        final project = await provider.createProjectWithTemplate(
          name: 'Tech Symposium',
          certificatePrefix: 'TS',
          fields: const [
            CertificateField(id: 'f1', placeholder: '{{NAME}}', x: 0.5, y: 0.5),
          ],
        );

        await provider.importParticipants(project.id, parsed.participants);
        final generatedCount = await provider.generateAllCertificates(project.id);
        expect(generatedCount, 2);

        // Individual send uses emails fetched from the xlsx Mail ID column
        final sendResult = await provider.sendAllCertificates(project.id);
        expect(sendResult.sent, 2);
        expect(sendResult.failed, 0);
        expect(receivedRequests.map((r) => r['to']).toList(), [
          'diya@example.com',
          'arjun@example.com',
        ]);

        // Combined PDF file export
        final combinedBytes = await provider.generateCombinedPdfBytes(project.id);
        expect(utf8.decode(combinedBytes.take(5).toList()), '%PDF-');

        final combinedFilePath = '${tempDir.path}${Platform.pathSeparator}all_certs.pdf';
        final savedCombined = await PdfDownloadService.saveAllAsCombinedPdfFile(
          pdfBytes: combinedBytes,
          fileName: 'Tech_Symposium_all_certificates.pdf',
          saveHandler: ({
            required fileName,
            required bytes,
            required mimeType,
            dialogTitle,
          }) async {
            expect(mimeType, 'application/pdf');
            await File(combinedFilePath).writeAsBytes(bytes);
            return Uri.file(combinedFilePath);
          },
        );
        expect(savedCombined, combinedFilePath);
        expect(await File(combinedFilePath).exists(), isTrue);

        // ZIP archive export
        final updatedProject = provider.projects.firstWhere((p) => p.id == project.id);
        final exportItems = [
          for (final p in updatedProject.participants)
            CertificateExportItem(
              filePath: updatedProject.certificates
                  .firstWhere((c) => c.participantId == p.id)
                  .filePath!,
              fileName: PdfDownloadService.buildCertificateFileName(
                certificateId: updatedProject.certificates
                    .firstWhere((c) => c.participantId == p.id)
                    .certificateId,
                participantName: p.name,
              ),
            ),
        ];

        final zipFilePath = '${tempDir.path}${Platform.pathSeparator}all_certs.zip';
        final zipResult = await PdfDownloadService.saveAllAsZipFile(
          items: exportItems,
          archiveFileName: 'Tech_Symposium_certificates.zip',
          saveHandler: ({
            required fileName,
            required bytes,
            required mimeType,
            dialogTitle,
          }) async {
            expect(mimeType, 'application/zip');
            await File(zipFilePath).writeAsBytes(bytes);
            return Uri.file(zipFilePath);
          },
        );
        expect(zipResult, isNotNull);
        expect(zipResult!.fileCount, 2);

        final decodedArchive = ZipDecoder().decodeBytes(
          await File(zipFilePath).readAsBytes(),
        );
        expect(decodedArchive.files.map((f) => f.name).toList(), [
          'TS_001_Diya_Menon.pdf',
          'TS_002_Arjun_Nair.pdf',
        ]);
        for (final entry in decodedArchive.files) {
          expect(utf8.decode((entry.content as List<int>).take(5).toList()), '%PDF-');
        }

        // Single PDF Save to File
        final singleOutPath = '${tempDir.path}${Platform.pathSeparator}single.pdf';
        final savedSingle = await PdfDownloadService.saveSinglePdfToFile(
          filePath: exportItems.first.filePath,
          fileName: exportItems.first.fileName,
          saveHandler: ({
            required fileName,
            required bytes,
            required mimeType,
            dialogTitle,
          }) async {
            expect(fileName, 'TS_001_Diya_Menon.pdf');
            await File(singleOutPath).writeAsBytes(bytes);
            return Uri.file(singleOutPath);
          },
        );
        expect(savedSingle, singleOutPath);
        expect(await File(singleOutPath).exists(), isTrue);

        // Folder export preserves participant filenames
        final folderOut = Directory('${tempDir.path}${Platform.pathSeparator}folder_out');
        await folderOut.create();
        final folderCount = await PdfDownloadService.saveAllToFolder(
          items: exportItems,
          folderPath: folderOut.path,
        );
        expect(folderCount, 2);
        expect(
          await File('${folderOut.path}${Platform.pathSeparator}TS_001_Diya_Menon.pdf').exists(),
          isTrue,
        );
        expect(
          await File('${folderOut.path}${Platform.pathSeparator}TS_002_Arjun_Nair.pdf').exists(),
          isTrue,
        );

        // Android SAF folder exporter path (avoids direct dart:io write to scoped storage)
        final safExportedCount = await PdfDownloadService.saveAllToFolder(
          items: exportItems,
          androidSafExporter: (items) async => (
            exportedCount: items.length,
            folderName: 'Download/Certificates',
          ),
        );
        expect(safExportedCount, 2);

        expect(
          PdfDownloadService.formatSavedLocation(
            Uri.file('/document/primary:Download/all.pdf', windows: false),
          ),
          'Download/all.pdf',
        );
      } finally {
        await sub.cancel();
        await server.close(force: true);
        await tempDir.delete(recursive: true);
      }
    }, _RealHttpOverrides());
  });
}
