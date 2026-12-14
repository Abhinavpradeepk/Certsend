import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../models/certificate_field.dart';
import '../models/certificate_project.dart';
import '../models/email_settings.dart';
import '../models/generated_certificate.dart';
import '../models/participant.dart';
import '../services/brevo_email_service.dart';
import '../services/pdf_download_service.dart';
import '../services/pdf_generator_service.dart';
import '../services/storage_service.dart';

class BatchSendResult {
  const BatchSendResult({
    required this.sent,
    required this.failed,
    required this.skippedAlreadySent,
    required this.skippedMissingPdf,
  });

  final int sent;
  final int failed;
  final int skippedAlreadySent;
  final int skippedMissingPdf;

  int get attempted => sent + failed;
}

class ProjectProvider extends ChangeNotifier {
  ProjectProvider(this._storage, {BrevoEmailService? emailService})
    : _pdfGenerator = PdfGeneratorService(_storage),
      _emailService = emailService ?? BrevoEmailService();

  final StorageService _storage;
  final PdfGeneratorService _pdfGenerator;
  final BrevoEmailService _emailService;
  final _uuid = const Uuid();
  List<CertificateProject> _projects = [];
  EmailSettings _emailSettings = const EmailSettings();
  bool _isLoading = false;
  String? _error;

  List<CertificateProject> get projects => List.unmodifiable(_projects);
  EmailSettings get emailSettings => _emailSettings;
  bool get isLoading => _isLoading;
  String? get error => _error;

  Future<void> load() async {
    _isLoading = true;
    try {
      _emailSettings = await _storage.loadEmailSettings();
      _projects = await _storage.loadProjects();
      if (_projects.isEmpty) {
        final now = DateTime.now();
        _projects = [
          CertificateProject(
            id: _uuid.v4(),
            name: "DAKSHA'26",
            createdAt: now,
            updatedAt: now,
            participants: [
              Participant(
                id: _uuid.v4(),
                values: {
                  'NAME': 'Abhinav Pradeep',
                  'CLASS': 'CS-A',
                  'EMAIL': 'abhinav@example.com',
                  'EVENT': "DAKSHA'26",
                  'POSITION': '1st Place',
                },
              ),
              Participant(
                id: _uuid.v4(),
                values: {
                  'NAME': 'Rahul Kumar',
                  'CLASS': 'EC-B',
                  'EMAIL': 'rahul@example.com',
                  'EVENT': "DAKSHA'26",
                  'POSITION': 'Participant',
                },
              ),
              Participant(
                id: _uuid.v4(),
                values: {
                  'NAME': 'Anjali S',
                  'CLASS': 'EEE-A',
                  'EMAIL': 'anjali@example.com',
                  'EVENT': "DAKSHA'26",
                  'POSITION': 'Participant',
                },
              ),
            ],
          ),
        ];
        await _persist();
      }
      _error = null;
    } catch (_) {
      _error = 'Project data could not be loaded.';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> updateEmailSettings(EmailSettings settings) async {
    _emailSettings = settings;
    await _storage.saveEmailSettings(settings);
    notifyListeners();
  }

  Future<({bool ok, bool configured, String message})> testEmailGateway(
    String url,
  ) => _emailService.testGatewayHealth(url);

  Future<CertificateProject> createProject(String name) async {
    return createProjectWithTemplate(
      name: name,
      certificatePrefix: _emailSettings.defaultPrefix.trim().isEmpty
          ? 'CERT'
          : _emailSettings.defaultPrefix.trim().toUpperCase(),
    );
  }

  Future<CertificateProject> createProjectWithTemplate({
    required String name,
    String? templatePath,
    String? templateName,
    int? templateWidth,
    int? templateHeight,
    List<CertificateField> fields = const [],
    String certificatePrefix = 'CERT',
  }) async {
    final now = DateTime.now();
    String? savedPath = templatePath;

    if (templatePath != null && templatePath.isNotEmpty) {
      try {
        savedPath = await _storage.storeFile(
          templatePath,
          'templates',
          templateName ??
              'template_${DateTime.now().millisecondsSinceEpoch}.png',
        );
      } catch (_) {
        // Fallback to original path if storing fails
      }
    }

    final project = CertificateProject(
      id: _uuid.v4(),
      name: name.trim(),
      createdAt: now,
      updatedAt: now,
      templatePath: savedPath,
      templateName: templateName,
      templateWidth: templateWidth,
      templateHeight: templateHeight,
      fields: fields,
      certificatePrefix: certificatePrefix,
    );
    _projects = [project, ..._projects];
    await _persist();
    notifyListeners();
    return project;
  }

  Future<String?> saveTemplateFile(String sourcePath, String name) async {
    try {
      return await _storage.storeFile(sourcePath, 'templates', name);
    } catch (_) {
      return sourcePath;
    }
  }

  Future<void> importParticipants(
    String projectId,
    List<Participant> newParticipants,
  ) async {
    final index = _projects.indexWhere((p) => p.id == projectId);
    if (index == -1) return;

    final existing = _projects[index];
    final updatedParticipants = [...existing.participants, ...newParticipants];
    final updated = existing.copyWith(
      participants: updatedParticipants,
      updatedAt: DateTime.now(),
    );
    _projects[index] = updated;
    await _persist();
    notifyListeners();
  }

  Future<void> addParticipant(
    String projectId,
    Map<String, String> values,
  ) async {
    final index = _projects.indexWhere((p) => p.id == projectId);
    if (index == -1) return;

    final normalized = <String, String>{
      for (final entry in values.entries)
        if (entry.key.trim().isNotEmpty)
          entry.key.trim().toUpperCase(): entry.value.trim(),
    };
    final existing = _projects[index];
    final participant = Participant(id: _uuid.v4(), values: normalized);
    _projects[index] = existing.copyWith(
      participants: [...existing.participants, participant],
      updatedAt: DateTime.now(),
    );
    await _persist();
    notifyListeners();
  }

  Future<void> updateParticipant(
    String projectId,
    String participantId,
    Map<String, String> values,
  ) async {
    final index = _projects.indexWhere((p) => p.id == projectId);
    if (index == -1) return;

    final normalized = <String, String>{
      for (final entry in values.entries)
        if (entry.key.trim().isNotEmpty)
          entry.key.trim().toUpperCase(): entry.value.trim(),
    };
    final existing = _projects[index];
    final updatedParticipants = [
      for (final item in existing.participants)
        if (item.id == participantId)
          item.copyWith(values: normalized, issues: const [])
        else
          item,
    ];
    _projects[index] = existing.copyWith(
      participants: updatedParticipants,
      updatedAt: DateTime.now(),
    );
    await _persist();
    notifyListeners();
  }

  Future<void> removeParticipant(String projectId, String participantId) async {
    final index = _projects.indexWhere((p) => p.id == projectId);
    if (index == -1) return;

    final existing = _projects[index];
    _projects[index] = existing.copyWith(
      participants: existing.participants
          .where((item) => item.id != participantId)
          .toList(),
      certificates: existing.certificates
          .where((item) => item.participantId != participantId)
          .toList(),
      updatedAt: DateTime.now(),
    );
    await _persist();
    notifyListeners();
  }

  String _nextCertificateId(CertificateProject project, String participantId) {
    final existing = project.certificates
        .where((c) => c.participantId == participantId && c.certificateId.isNotEmpty)
        .firstOrNull;
    if (existing != null) return existing.certificateId;

    var maxNumber = 0;
    final numberRegex = RegExp(r'(\d+)$');
    for (final cert in project.certificates) {
      final match = numberRegex.firstMatch(cert.certificateId);
      if (match != null) {
        final parsed = int.tryParse(match.group(1)!) ?? 0;
        if (parsed > maxNumber) maxNumber = parsed;
      }
    }
    final nextNumber = (maxNumber + 1).toString().padLeft(3, '0');
    return '${project.certificatePrefix}-$nextNumber';
  }

  Future<String?> generateSingleCertificate(
    String projectId,
    Participant participant,
  ) async {
    final index = _projects.indexWhere((p) => p.id == projectId);
    if (index == -1) return null;

    final project = _projects[index];
    final certId = _nextCertificateId(project, participant.id);

    try {
      final pdfPath = await _pdfGenerator.generateCertificatePdf(
        project: project,
        participant: participant,
        certificateId: certId,
      );

      final cert = GeneratedCertificate(
        participantId: participant.id,
        certificateId: certId,
        filePath: pdfPath,
      );

      final existingCerts = project.certificates
          .where((c) => c.participantId != participant.id)
          .toList();
      final updatedCerts = [...existingCerts, cert];

      final updated = project.copyWith(
        certificates: updatedCerts,
        updatedAt: DateTime.now(),
      );
      _projects[index] = updated;
      await _persist();
      notifyListeners();
      return pdfPath;
    } catch (e) {
      final cert = GeneratedCertificate(
        participantId: participant.id,
        certificateId: certId,
        generationError: e.toString(),
      );
      final existingCerts = project.certificates
          .where((c) => c.participantId != participant.id)
          .toList();
      final updated = project.copyWith(
        certificates: [...existingCerts, cert],
        updatedAt: DateTime.now(),
      );
      _projects[index] = updated;
      await _persist();
      notifyListeners();
      return null;
    }
  }

  Future<int> generateAllCertificates(String projectId) async {
    final index = _projects.indexWhere((p) => p.id == projectId);
    if (index == -1) return 0;

    final project = _projects[index];
    int count = 0;

    for (final participant in project.participants) {
      final res = await generateSingleCertificate(projectId, participant);
      if (res != null) count++;
    }
    return count;
  }

  /// Generates a single multi-page PDF document containing all generated
  /// certificates for [projectId] in participant order.
  Future<Uint8List> generateCombinedPdfBytes(String projectId) async {
    final project = _projects.firstWhere((p) => p.id == projectId);
    final entries = <({Participant participant, String certificateId})>[];

    for (final participant in project.participants) {
      final cert = project.certificates
          .where((c) => c.participantId == participant.id)
          .firstOrNull;
      if (cert != null &&
          cert.filePath != null &&
          File(cert.filePath!).existsSync()) {
        entries.add((
          participant: participant,
          certificateId: cert.certificateId,
        ));
      }
    }

    if (entries.isEmpty) {
      throw StateError(
        'No generated certificate PDFs found. Generate certificates first.',
      );
    }

    return _pdfGenerator.generateCombinedPdfBytes(
      project: project,
      entries: entries,
    );
  }

  Future<bool> sendCertificate(String projectId, String participantId) async {
    final projectIndex = _projects.indexWhere(
      (project) => project.id == projectId,
    );
    if (projectIndex == -1) return false;

    final project = _projects[projectIndex];
    final participant = project.participants.firstWhere(
      (item) => item.id == participantId,
      orElse: () => throw StateError('Participant not found.'),
    );
    final certificate = project.certificates.firstWhere(
      (item) => item.participantId == participantId,
      orElse: () => throw StateError('Generate this certificate first.'),
    );

    final filePath = certificate.filePath;
    if (filePath == null || !File(filePath).existsSync()) {
      throw StateError(
        'The generated PDF file is missing. Generate the certificate again.',
      );
    }

    if (!_emailSettings.isConfigured) {
      throw const EmailConfigurationException(
        'Email delivery is not configured yet. Open Settings to add your Brevo API key or gateway URL.',
      );
    }

    final previousStatus = certificate.emailStatus;
    final previousReason = certificate.emailFailureReason;

    await _setEmailStatus(
      projectId,
      participantId,
      DeliveryStatus.sending,
    );
    try {
      final attachmentName = PdfDownloadService.buildCertificateFileName(
        certificateId: certificate.certificateId,
        participantName: participant.name,
        fallbackPrefix: project.certificatePrefix,
      );

      await _emailService.sendCertificate(
        recipient: participant.email,
        recipientName: participant.name,
        subject: _fillEmailTokens(
          project.emailSubject,
          participant,
          certificate,
          project,
        ),
        body: _fillEmailTokens(
          project.emailBody,
          participant,
          certificate,
          project,
        ),
        attachmentPath: filePath,
        attachmentName: attachmentName,
        settings: _emailSettings,
      );
      await _setEmailStatus(
        projectId,
        participantId,
        DeliveryStatus.sent,
      );
      return true;
    } on EmailConfigurationException {
      await _setEmailStatus(
        projectId,
        participantId,
        previousStatus,
        failureReason: previousReason,
      );
      rethrow;
    } catch (error) {
      await _setEmailStatus(
        projectId,
        participantId,
        DeliveryStatus.failed,
        failureReason: error.toString(),
      );
      return false;
    }
  }

  Future<BatchSendResult> sendAllCertificates(
    String projectId, {
    bool onlyUnsent = true,
    void Function(int current, int total, Participant participant)? onProgress,
  }) async {
    if (!_emailSettings.isConfigured) {
      throw const EmailConfigurationException(
        'Email delivery is not configured yet. Open Settings to add your Brevo API key or gateway URL.',
      );
    }

    final project = _projects.firstWhere((item) => item.id == projectId);
    final targets = <Participant>[];
    var skippedAlreadySent = 0;
    var skippedMissingPdf = 0;

    for (final participant in project.participants) {
      final certificate = project.certificates
          .where((item) => item.participantId == participant.id)
          .firstOrNull;
      if (certificate == null ||
          certificate.filePath == null ||
          !File(certificate.filePath!).existsSync()) {
        skippedMissingPdf++;
        continue;
      }
      if (onlyUnsent && certificate.emailStatus == DeliveryStatus.sent) {
        skippedAlreadySent++;
        continue;
      }
      targets.add(participant);
    }

    var sent = 0;
    var failed = 0;
    for (var i = 0; i < targets.length; i++) {
      final participant = targets[i];
      onProgress?.call(i + 1, targets.length, participant);
      if (await sendCertificate(projectId, participant.id)) {
        sent++;
      } else {
        failed++;
      }
    }

    return BatchSendResult(
      sent: sent,
      failed: failed,
      skippedAlreadySent: skippedAlreadySent,
      skippedMissingPdf: skippedMissingPdf,
    );
  }

  Future<void> _setEmailStatus(
    String projectId,
    String participantId,
    DeliveryStatus status, {
    String? failureReason,
  }) async {
    final projectIndex = _projects.indexWhere((item) => item.id == projectId);
    if (projectIndex == -1) return;

    final project = _projects[projectIndex];
    final certificateIndex = project.certificates.indexWhere(
      (item) => item.participantId == participantId,
    );
    if (certificateIndex == -1) return;

    final certificates = [...project.certificates];
    certificates[certificateIndex] = certificates[certificateIndex].copyWith(
      emailStatus: status,
      emailFailureReason: failureReason,
    );
    _projects[projectIndex] = project.copyWith(certificates: certificates);
    await _persist();
    notifyListeners();
  }

  String fillEmailTokens(
    String text,
    Participant participant,
    GeneratedCertificate certificate,
    CertificateProject project,
  ) => _fillEmailTokens(text, participant, certificate, project);

  String _fillEmailTokens(
    String text,
    Participant participant,
    GeneratedCertificate certificate,
    CertificateProject project,
  ) {
    final values = <String, String>{
      for (final entry in participant.values.entries)
        entry.key.toUpperCase(): entry.value,
      'CERTIFICATE_ID': certificate.certificateId,
      'ID': certificate.certificateId,
      'PROJECT_NAME': project.name,
    };
    return text.replaceAllMapped(
      RegExp(r'\{\{([A-Za-z0-9_-]+)\}\}'),
      (match) => values[match.group(1)!.toUpperCase()] ?? match.group(0)!,
    );
  }

  Future<void> updateProject(CertificateProject project) async {
    _projects = [
      for (final item in _projects)
        if (item.id == project.id) project else item,
    ];
    await _persist();
    notifyListeners();
  }

  Future<void> deleteProject(String id) async {
    _projects = _projects.where((project) => project.id != id).toList();
    await _persist();
    notifyListeners();
  }

  Future<void> _persist() async {
    try {
      await _storage.saveProjects(_projects);
      _error = null;
    } catch (_) {
      _error = 'Project changes could not be saved. Check available storage.';
      rethrow;
    }
  }
}
