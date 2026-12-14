import 'dart:convert';
import 'dart:io';

import 'package:certisend/models/certificate_field.dart';
import 'package:certisend/models/email_settings.dart';
import 'package:certisend/models/generated_certificate.dart';
import 'package:certisend/models/participant.dart';
import 'package:certisend/providers/project_provider.dart';
import 'package:certisend/services/brevo_email_service.dart';
import 'package:certisend/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('EmailSettings serializes and validates gateway and direct modes', () {
    const direct = EmailSettings(
      mode: EmailDeliveryMode.directBrevo,
      brevoApiKey: 'xkeysib-123',
      senderEmail: 'org@example.com',
      senderName: 'CertiSend Org',
    );
    expect(direct.isConfigured, isTrue);
    final roundTrip = EmailSettings.fromJson(direct.toJson());
    expect(roundTrip.mode, EmailDeliveryMode.directBrevo);
    expect(roundTrip.brevoApiKey, 'xkeysib-123');
    expect(roundTrip.senderEmail, 'org@example.com');

    const unconfiguredGateway = EmailSettings(mode: EmailDeliveryMode.gateway);
    expect(unconfiguredGateway.isConfigured, isFalse);
  });

  test('BrevoEmailService throws EmailConfigurationException when unconfigured', () async {
    final tempDir = await Directory.systemTemp.createTemp('certisend_email_test_');
    try {
      final pdfFile = File('${tempDir.path}${Platform.pathSeparator}test.pdf');
      await pdfFile.writeAsBytes(utf8.encode('%PDF-1.4\n%%EOF'));

      final service = BrevoEmailService();
      await expectLater(
        () => service.sendCertificate(
          recipient: 'user@example.com',
          subject: 'Your Certificate',
          body: 'Hello',
          attachmentPath: pdfFile.path,
          attachmentName: 'test.pdf',
          settings: const EmailSettings(),
        ),
        throwsA(isA<EmailConfigurationException>()),
      );
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('ProjectProvider generates and emails individual PDF certificates via gateway', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = await Directory.systemTemp.createTemp('certisend_provider_test_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final receivedRequests = <Map<String, dynamic>>[];

      final sub = server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        if (request.uri.path == '/api/send-certificate') {
          expect(request.headers.value(HttpHeaders.authorizationHeader), 'Bearer gw-token');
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
        final storage = StorageService(prefs, documentsDirectory: tempDir);
        final provider = ProjectProvider(storage);
        await provider.updateEmailSettings(
          EmailSettings(
            mode: EmailDeliveryMode.gateway,
            gatewayUrl: 'http://127.0.0.1:${server.port}',
            gatewayToken: 'gw-token',
          ),
        );

        final project = await provider.createProjectWithTemplate(
          name: 'Annual Tech Fest',
          certificatePrefix: 'ATF',
          fields: const [
            CertificateField(id: 'f1', placeholder: '{{NAME}}', x: 0.5, y: 0.5),
            CertificateField(id: 'f2', placeholder: '{{CERTIFICATE_ID}}', x: 0.5, y: 0.8),
          ],
        );

        await provider.importParticipants(project.id, const [
          Participant(
            id: 'p1',
            values: {'NAME': 'Asha Nair', 'EMAIL': 'asha@example.com'},
          ),
          Participant(
            id: 'p2',
            values: {'NAME': 'Kiran Rao', 'EMAIL': 'kiran@example.com'},
          ),
          Participant(
            id: 'p3',
            values: {'NAME': 'No Email User', 'EMAIL': ''},
          ),
        ]);

        final generated = await provider.generateAllCertificates(project.id);
        expect(generated, 3);

        // Update personalized email body
        final currentProject = provider.projects.firstWhere((p) => p.id == project.id);
        await provider.updateProject(
          currentProject.copyWith(
            emailSubject: 'Certificate {{CERTIFICATE_ID}} for {{NAME}}',
            emailBody: 'Hi {{NAME}}, your ID is {{CERTIFICATE_ID}} for {{PROJECT_NAME}}.',
          ),
        );

        final batchResult = await provider.sendAllCertificates(project.id);
        expect(batchResult.sent, 2);
        expect(batchResult.failed, 1);
        expect(receivedRequests.length, 2);

        expect(receivedRequests[0]['to'], 'asha@example.com');
        expect(receivedRequests[0]['toName'], 'Asha Nair');
        expect(receivedRequests[0]['subject'], 'Certificate ATF-001 for Asha Nair');
        expect(
          receivedRequests[0]['body'],
          'Hi Asha Nair, your ID is ATF-001 for Annual Tech Fest.',
        );
        expect(receivedRequests[0]['attachmentName'], 'ATF_001_Asha_Nair.pdf');
        final firstPdfBytes = base64Decode(receivedRequests[0]['attachmentContent'] as String);
        expect(utf8.decode(firstPdfBytes.take(5).toList()), '%PDF-');

        expect(receivedRequests[1]['to'], 'kiran@example.com');
        expect(receivedRequests[1]['attachmentName'], 'ATF_002_Kiran_Rao.pdf');

        // Re-running with onlyUnsent=true skips the 2 already sent and only retries p3
        final secondRun = await provider.sendAllCertificates(project.id);
        expect(secondRun.skippedAlreadySent, 2);
        expect(secondRun.sent, 0);
        expect(secondRun.failed, 1);
        expect(receivedRequests.length, 2);

        final updatedProject = provider.projects.firstWhere((p) => p.id == project.id);
        final p1Cert = updatedProject.certificates.firstWhere((c) => c.participantId == 'p1');
        final p3Cert = updatedProject.certificates.firstWhere((c) => c.participantId == 'p3');
        expect(p1Cert.emailStatus, DeliveryStatus.sent);
        expect(p3Cert.emailStatus, DeliveryStatus.failed);
      } finally {
        await sub.cancel();
        await server.close(force: true);
        await tempDir.delete(recursive: true);
      }
    }, _RealHttpOverrides());
  });
}
