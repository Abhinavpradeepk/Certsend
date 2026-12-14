import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';

class CertificateExportItem {
  const CertificateExportItem({
    required this.filePath,
    required this.fileName,
  });

  final String filePath;
  final String fileName;
}

typedef SaveFileDialogHandler = Future<Uri?> Function({
  required String fileName,
  required Uint8List bytes,
  required String mimeType,
  String? dialogTitle,
});

typedef SafFolderExportHandler = Future<({int exportedCount, String folderName})?> Function(
  List<CertificateExportItem> items,
);

class PdfDownloadService {
  static const _safExportChannel = MethodChannel('com.certisend.certisend/saf_export');

  static String sanitizeFileName(String name) {
    final sanitized = name
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return sanitized.isEmpty ? 'certificate' : sanitized;
  }

  static String buildCertificateFileName({
    required String certificateId,
    required String participantName,
    String fallbackPrefix = 'CERT',
  }) {
    final safeName = participantName
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final rawBase = certificateId.trim().isNotEmpty
        ? certificateId.trim().replaceAll('-', '_')
        : fallbackPrefix.trim().isNotEmpty
            ? fallbackPrefix.trim()
            : 'CERT';
    final baseFileName = sanitizeFileName(rawBase);
    return safeName.isNotEmpty
        ? '${baseFileName}_$safeName.pdf'
        : '$baseFileName.pdf';
  }

  static String formatSavedLocation(Uri uri) {
    if (uri.scheme == 'file') {
      String rawPath;
      try {
        rawPath = uri.toFilePath();
      } catch (_) {
        rawPath = uri.path;
      }
      if (rawPath.startsWith('/document/primary:')) {
        return rawPath.replaceFirst('/document/primary:', '');
      }
      return rawPath;
    }
    return uri.toString();
  }

  /// Opens native print/share/save preview for an individual PDF file
  static Future<void> shareOrSavePdf({
    required String filePath,
    required String fileName,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw const FileSystemException('Certificate PDF file not found.');
    }
    final bytes = await file.readAsBytes();

    await Printing.sharePdf(
      bytes: bytes,
      filename: fileName,
    );
  }

  /// Print directly to printer
  static Future<void> printPdf(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw const FileSystemException('Certificate PDF file not found.');
    }
    final bytes = await file.readAsBytes();

    await Printing.layoutPdf(
      onLayout: (format) async => bytes,
    );
  }

  /// Opens native Save File dialog to save raw [bytes] directly to a file.
  static Future<String?> saveBytesToFile({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    String? dialogTitle,
    SaveFileDialogHandler? saveHandler,
  }) async {
    final safeName = sanitizeFileName(fileName);
    final handler = saveHandler ??
        ({
          required String fileName,
          required Uint8List bytes,
          required String mimeType,
          String? dialogTitle,
        }) =>
            FilePicker.saveFile(
              fileName: fileName,
              bytes: bytes,
              mimeType: mimeType,
              dialogTitle: dialogTitle,
            );

    final uri = await handler(
      fileName: safeName,
      bytes: bytes,
      mimeType: mimeType,
      dialogTitle: dialogTitle,
    );
    if (uri == null) return null;
    return formatSavedLocation(uri);
  }

  /// Save a single PDF certificate directly to a user-selected `.pdf` file.
  static Future<String?> saveSinglePdfToFile({
    required String filePath,
    required String fileName,
    SaveFileDialogHandler? saveHandler,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw const FileSystemException('Certificate PDF file not found.');
    }
    final bytes = await file.readAsBytes();
    final normalizedName = fileName.toLowerCase().endsWith('.pdf')
        ? fileName
        : '$fileName.pdf';

    return saveBytesToFile(
      bytes: bytes,
      fileName: normalizedName,
      mimeType: 'application/pdf',
      dialogTitle: 'Save Certificate PDF',
      saveHandler: saveHandler,
    );
  }

  /// Creates an in-memory `.zip` archive containing all existing PDFs in [items].
  static Future<({Uint8List bytes, int fileCount})> createZipBytes(
    List<CertificateExportItem> items,
  ) async {
    final archive = Archive();
    final usedNames = <String>{};
    var fileCount = 0;

    for (final item in items) {
      final file = File(item.filePath);
      if (!await file.exists()) continue;

      final bytes = await file.readAsBytes();
      final entryName = _uniqueEntryName(
        sanitizeFileName(item.fileName),
        usedNames,
      );
      archive.addFile(ArchiveFile(entryName, bytes.length, bytes));
      fileCount++;
    }

    if (fileCount == 0) {
      throw const FileSystemException(
        'No generated certificate PDFs were found to archive.',
      );
    }

    final encoded = ZipEncoder().encode(archive);
    if (encoded == null) {
      throw StateError('Failed to encode certificate ZIP archive.');
    }
    return (bytes: Uint8List.fromList(encoded), fileCount: fileCount);
  }

  static String _uniqueEntryName(String fileName, Set<String> usedNames) {
    var candidate = fileName.toLowerCase().endsWith('.pdf')
        ? fileName
        : '$fileName.pdf';
    if (usedNames.add(candidate.toLowerCase())) {
      return candidate;
    }

    final dotIndex = candidate.lastIndexOf('.');
    final stem = dotIndex > 0 ? candidate.substring(0, dotIndex) : candidate;
    final ext = dotIndex > 0 ? candidate.substring(dotIndex) : '';
    var suffix = 2;
    while (!usedNames.add('${stem}_$suffix$ext'.toLowerCase())) {
      suffix++;
    }
    return '${stem}_$suffix$ext';
  }

  /// Bundles all certificate PDFs into a single `.zip` file and saves it.
  static Future<({String savedLocation, int fileCount})?> saveAllAsZipFile({
    required List<CertificateExportItem> items,
    required String archiveFileName,
    SaveFileDialogHandler? saveHandler,
  }) async {
    final archive = await createZipBytes(items);
    final normalizedName = archiveFileName.toLowerCase().endsWith('.zip')
        ? archiveFileName
        : '$archiveFileName.zip';

    final savedLocation = await saveBytesToFile(
      bytes: archive.bytes,
      fileName: normalizedName,
      mimeType: 'application/zip',
      dialogTitle: 'Save All Certificates (ZIP)',
      saveHandler: saveHandler,
    );
    if (savedLocation == null) return null;
    return (savedLocation: savedLocation, fileCount: archive.fileCount);
  }

  /// Saves a combined multi-page PDF containing all certificates to a single `.pdf` file.
  static Future<String?> saveAllAsCombinedPdfFile({
    required Uint8List pdfBytes,
    required String fileName,
    SaveFileDialogHandler? saveHandler,
  }) async {
    final normalizedName = fileName.toLowerCase().endsWith('.pdf')
        ? fileName
        : '$fileName.pdf';

    return saveBytesToFile(
      bytes: pdfBytes,
      fileName: normalizedName,
      mimeType: 'application/pdf',
      dialogTitle: 'Save All Certificates (Combined PDF)',
      saveHandler: saveHandler,
    );
  }

  /// Download/Save PDF to a custom folder selected by user
  static Future<String?> savePdfToFolder({
    required String filePath,
    required String fileName,
  }) async {
    final source = File(filePath);
    if (!await source.exists()) return null;

    if (Platform.isAndroid) {
      final result = await _exportViaAndroidSaf([
        CertificateExportItem(filePath: filePath, fileName: fileName),
      ]);
      if (result == null || result.exportedCount == 0) return null;
      return result.folderName;
    }

    final selectedDirectory = await FilePicker.getDirectoryPath(
      dialogTitle: 'Select Folder to Save Certificate PDF',
    );

    if (selectedDirectory == null || selectedDirectory.isEmpty) return null;

    final destination = File(
      '$selectedDirectory${Platform.pathSeparator}${sanitizeFileName(fileName)}',
    );
    await source.copy(destination.path);
    return destination.path;
  }

  static Future<({int exportedCount, String folderName})?> _exportViaAndroidSaf(
    List<CertificateExportItem> items,
  ) async {
    final usedNames = <String>{};
    final payload = <Map<String, String>>[];

    for (final item in items) {
      final file = File(item.filePath);
      if (!await file.exists()) continue;
      final uniqueName = _uniqueEntryName(
        sanitizeFileName(item.fileName),
        usedNames,
      );
      payload.add({
        'sourcePath': item.filePath,
        'fileName': uniqueName,
        'mimeType': 'application/pdf',
      });
    }

    if (payload.isEmpty) return (exportedCount: 0, folderName: '');

    final response = await _safExportChannel.invokeMapMethod<String, dynamic>(
      'exportFilesToFolder',
      {'items': payload},
    );
    if (response == null) return null;

    return (
      exportedCount: (response['exportedCount'] as num?)?.toInt() ?? 0,
      folderName: (response['folderName'] as String?) ?? 'selected folder',
    );
  }

  /// Export / Batch Download all PDF files to a folder using descriptive file names.
  static Future<int> saveAllToFolder({
    required List<CertificateExportItem> items,
    String? folderPath,
    SafFolderExportHandler? androidSafExporter,
  }) async {
    if (folderPath == null && (Platform.isAndroid || androidSafExporter != null)) {
      final result = await (androidSafExporter ?? _exportViaAndroidSaf)(items);
      return result?.exportedCount ?? 0;
    }

    String? targetFolder = folderPath;
    if (targetFolder == null || targetFolder.isEmpty) {
      targetFolder = await FilePicker.getDirectoryPath(
        dialogTitle: 'Select Folder to Save All Certificate PDFs',
      );
    }

    if (targetFolder == null || targetFolder.isEmpty) return 0;

    final usedNames = <String>{};
    int exportedCount = 0;
    for (final item in items) {
      final file = File(item.filePath);
      if (await file.exists()) {
        final name = _uniqueEntryName(
          sanitizeFileName(item.fileName),
          usedNames,
        );
        final dest = File('$targetFolder${Platform.pathSeparator}$name');
        await file.copy(dest.path);
        exportedCount++;
      }
    }
    return exportedCount;
  }

  /// Export / Batch Download all PDF files to a folder
  static Future<int> batchExportPdfs({
    required List<String> pdfPaths,
    String? folderPath,
  }) async {
    final items = pdfPaths
        .map(
          (path) => CertificateExportItem(
            filePath: path,
            fileName: path.split(Platform.pathSeparator).last,
          ),
        )
        .toList();
    return saveAllToFolder(items: items, folderPath: folderPath);
  }
}
