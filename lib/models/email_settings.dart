enum EmailDeliveryMode { gateway, directBrevo }

class EmailSettings {
  const EmailSettings({
    this.mode = EmailDeliveryMode.directBrevo,
    this.gatewayUrl = '',
    this.gatewayToken = '',
    this.brevoApiKey = '',
    this.senderEmail = '',
    this.senderName = 'CertiSend',
    this.defaultPrefix = 'CERT',
  });

  final EmailDeliveryMode mode;
  final String gatewayUrl;
  final String gatewayToken;
  final String brevoApiKey;
  final String senderEmail;
  final String senderName;
  final String defaultPrefix;

  static const _envGatewayUrl = String.fromEnvironment('EMAIL_API_BASE_URL');
  static const _envGatewayToken = String.fromEnvironment('EMAIL_GATEWAY_TOKEN');

  String get effectiveGatewayUrl =>
      gatewayUrl.trim().isNotEmpty ? gatewayUrl.trim() : _envGatewayUrl;

  String get effectiveGatewayToken =>
      gatewayToken.trim().isNotEmpty ? gatewayToken.trim() : _envGatewayToken;

  EmailDeliveryMode get effectiveMode {
    if (gatewayUrl.trim().isEmpty &&
        brevoApiKey.trim().isEmpty &&
        _envGatewayUrl.isNotEmpty) {
      return EmailDeliveryMode.gateway;
    }
    return mode;
  }

  bool get isConfigured {
    switch (effectiveMode) {
      case EmailDeliveryMode.gateway:
        return effectiveGatewayUrl.isNotEmpty;
      case EmailDeliveryMode.directBrevo:
        return brevoApiKey.trim().isNotEmpty &&
            senderEmail.trim().contains('@');
    }
  }

  String get summaryLabel {
    switch (effectiveMode) {
      case EmailDeliveryMode.gateway:
        return effectiveGatewayUrl.isNotEmpty
            ? 'Gateway: $effectiveGatewayUrl'
            : 'Gateway URL not set';
      case EmailDeliveryMode.directBrevo:
        if (brevoApiKey.trim().isEmpty || !senderEmail.trim().contains('@')) {
          return 'Direct Brevo not configured';
        }
        final name = senderName.trim().isEmpty ? 'CertiSend' : senderName.trim();
        return '$name <${senderEmail.trim()}>';
    }
  }

  EmailSettings copyWith({
    EmailDeliveryMode? mode,
    String? gatewayUrl,
    String? gatewayToken,
    String? brevoApiKey,
    String? senderEmail,
    String? senderName,
    String? defaultPrefix,
  }) => EmailSettings(
    mode: mode ?? this.mode,
    gatewayUrl: gatewayUrl ?? this.gatewayUrl,
    gatewayToken: gatewayToken ?? this.gatewayToken,
    brevoApiKey: brevoApiKey ?? this.brevoApiKey,
    senderEmail: senderEmail ?? this.senderEmail,
    senderName: senderName ?? this.senderName,
    defaultPrefix: defaultPrefix ?? this.defaultPrefix,
  );

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'gatewayUrl': gatewayUrl,
    'gatewayToken': gatewayToken,
    'brevoApiKey': brevoApiKey,
    'senderEmail': senderEmail,
    'senderName': senderName,
    'defaultPrefix': defaultPrefix,
  };

  factory EmailSettings.fromJson(Map<String, dynamic> json) => EmailSettings(
    mode: EmailDeliveryMode.values.firstWhere(
      (item) => item.name == json['mode'],
      orElse: () => EmailDeliveryMode.directBrevo,
    ),
    gatewayUrl: json['gatewayUrl'] as String? ?? '',
    gatewayToken: json['gatewayToken'] as String? ?? '',
    brevoApiKey: json['brevoApiKey'] as String? ?? '',
    senderEmail: json['senderEmail'] as String? ?? '',
    senderName: json['senderName'] as String? ?? 'CertiSend',
    defaultPrefix: json['defaultPrefix'] as String? ?? 'CERT',
  );
}
