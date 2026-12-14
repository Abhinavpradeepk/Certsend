import 'dart:convert';
import 'dart:io';

import '../models/email_settings.dart';

class EmailConfigurationException implements Exception {
  const EmailConfigurationException(this.message);
  final String message;

  @override
  String toString() => message;
}

class BrevoEmailService {
  BrevoEmailService({HttpClient Function()? httpClientFactory})
    : _httpClientFactory = httpClientFactory ?? _defaultClientFactory;

  static const _maxPdfBytes = 10 * 1024 * 1024;
  static final _emailRegex = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  final HttpClient Function() _httpClientFactory;

  static HttpClient _defaultClientFactory() =>
      HttpClient()..connectionTimeout = const Duration(seconds: 15);

  static bool isValidEmail(String value) => _emailRegex.hasMatch(value.trim());

  Future<void> sendCertificate({
    required String recipient,
    String? recipientName,
    required String subject,
    required String body,
    required String attachmentPath,
    required String attachmentName,
    EmailSettings settings = const EmailSettings(),
  }) async {
    final trimmedRecipient = recipient.trim();
    if (!isValidEmail(trimmedRecipient)) {
      throw const FormatException(
        'This participant does not have a valid email address.',
      );
    }
    if (subject.trim().isEmpty || subject.length > 200) {
      throw const FormatException(
        'Email subject must be between 1 and 200 characters.',
      );
    }

    final file = File(attachmentPath);
    if (!await file.exists()) {
      throw const FileSystemException(
        'Certificate PDF file is missing. Generate it again.',
      );
    }
    final attachment = await file.readAsBytes();
    if (attachment.isEmpty) {
      throw const FormatException('Certificate PDF file is empty.');
    }
    if (attachment.length > _maxPdfBytes) {
      throw const FormatException(
        'Certificate PDF exceeds the 10 MB email attachment limit.',
      );
    }
    if (attachment.length < 5 ||
        ascii.decode(attachment.sublist(0, 5), allowInvalid: true) != '%PDF-') {
      throw const FormatException('Attachment is not a valid PDF document.');
    }

    final safeAttachmentName = attachmentName.replaceAll(
      RegExp(r'[^A-Za-z0-9._-]'),
      '_',
    );
    final encodedPdf = base64Encode(attachment);

    switch (settings.effectiveMode) {
      case EmailDeliveryMode.gateway:
        await _sendViaGateway(
          settings: settings,
          recipient: trimmedRecipient,
          recipientName: recipientName?.trim(),
          subject: subject.trim(),
          body: body,
          attachmentName: safeAttachmentName,
          encodedPdf: encodedPdf,
        );
      case EmailDeliveryMode.directBrevo:
        await _sendDirectToBrevo(
          settings: settings,
          recipient: trimmedRecipient,
          recipientName: recipientName?.trim(),
          subject: subject.trim(),
          body: body,
          attachmentName: safeAttachmentName,
          encodedPdf: encodedPdf,
        );
    }
  }

  Future<void> _sendViaGateway({
    required EmailSettings settings,
    required String recipient,
    String? recipientName,
    required String subject,
    required String body,
    required String attachmentName,
    required String encodedPdf,
  }) async {
    final rawBaseUrl = settings.effectiveGatewayUrl;
    if (rawBaseUrl.isEmpty) {
      throw const EmailConfigurationException(
        'Email gateway URL is not configured. Open Settings to set up email delivery.',
      );
    }

    final baseUrl = rawBaseUrl.endsWith('/')
        ? rawBaseUrl.substring(0, rawBaseUrl.length - 1)
        : rawBaseUrl;
    final uri = Uri.parse('$baseUrl/api/send-certificate');
    final token = settings.effectiveGatewayToken;

    final payload = <String, dynamic>{
      'to': recipient,
      if (recipientName != null && recipientName.isNotEmpty)
        'toName': recipientName,
      'subject': subject,
      'body': body,
      'attachmentName': attachmentName,
      'attachmentContent': encodedPdf,
    };

    await _postJson(
      uri: uri,
      headers: {
        HttpHeaders.acceptHeader: 'application/json',
        if (token.isNotEmpty)
          HttpHeaders.authorizationHeader: 'Bearer $token',
      },
      body: payload,
      fallbackErrorPrefix: 'Email gateway',
    );
  }

  Future<void> _sendDirectToBrevo({
    required EmailSettings settings,
    required String recipient,
    String? recipientName,
    required String subject,
    required String body,
    required String attachmentName,
    required String encodedPdf,
  }) async {
    final apiKey = settings.brevoApiKey.trim();
    final senderEmail = settings.senderEmail.trim();
    if (apiKey.isEmpty || !isValidEmail(senderEmail)) {
      throw const EmailConfigurationException(
        'Brevo API key and verified sender email are not configured. Open Settings to set them up.',
      );
    }

    final senderName = settings.senderName.trim().isEmpty
        ? 'CertiSend'
        : settings.senderName.trim();
    final uri = Uri.parse('https://api.brevo.com/v3/smtp/email');

    final payload = <String, dynamic>{
      'sender': {'email': senderEmail, 'name': senderName},
      'to': [
        {
          'email': recipient,
          if (recipientName != null && recipientName.isNotEmpty)
            'name': recipientName,
        },
      ],
      'subject': subject,
      'textContent': body.trim().isEmpty ? 'Please find your certificate attached.' : body,
      'attachment': [
        {'name': attachmentName, 'content': encodedPdf},
      ],
    };

    await _postJson(
      uri: uri,
      headers: {
        'api-key': apiKey,
        HttpHeaders.acceptHeader: 'application/json',
      },
      body: payload,
      fallbackErrorPrefix: 'Brevo API',
    );
  }

  Future<void> _postJson({
    required Uri uri,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
    required String fallbackErrorPrefix,
  }) async {
    final client = _httpClientFactory();
    try {
      final request = await client
          .postUrl(uri)
          .timeout(const Duration(seconds: 20));
      request.headers.contentType = ContentType.json;
      headers.forEach(request.headers.set);
      request.write(jsonEncode(body));

      final response = await request.close().timeout(
        const Duration(seconds: 45),
      );
      final responseBody = await response.transform(utf8.decoder).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        var message = '$fallbackErrorPrefix returned HTTP ${response.statusCode}.';
        try {
          final decoded = jsonDecode(responseBody);
          if (decoded is Map<String, dynamic>) {
            final serverMsg = decoded['error'] ?? decoded['message'];
            if (serverMsg is String && serverMsg.trim().isNotEmpty) {
              message = serverMsg.trim();
            }
          }
        } on FormatException {
          // Keep status-based message if response body is not JSON.
        }
        throw HttpException(message, uri: uri);
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<({bool ok, bool configured, String message})> testGatewayHealth(
    String rawBaseUrl,
  ) async {
    final trimmed = rawBaseUrl.trim();
    if (trimmed.isEmpty) {
      return (ok: false, configured: false, message: 'Enter a gateway URL first.');
    }
    final baseUrl = trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
    final uri = Uri.parse('$baseUrl/health');
    final client = _httpClientFactory();
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 10));
      final response = await request.close().timeout(const Duration(seconds: 15));
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        return (
          ok: false,
          configured: false,
          message: 'Health check failed (HTTP ${response.statusCode}).',
        );
      }
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final configured = decoded['configured'] == true;
      return (
        ok: true,
        configured: configured,
        message: configured
            ? 'Gateway connected and Brevo environment is configured.'
            : 'Gateway reachable, but server environment variables are missing.',
      );
    } catch (error) {
      return (ok: false, configured: false, message: 'Connection failed: $error');
    } finally {
      client.close(force: true);
    }
  }
}
