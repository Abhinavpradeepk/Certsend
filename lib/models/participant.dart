class Participant {
  const Participant({
    required this.id,
    required this.values,
    this.issues = const [],
  });

  final String id;
  final Map<String, String> values;
  final List<String> issues;

  static const _emailKeyAliases = [
    'EMAIL',
    'E-MAIL',
    'EMAIL ADDRESS',
    'E-MAIL ADDRESS',
    'EMAIL_ADDRESS',
    'EMAIL ID',
    'EMAIL_ID',
    'MAIL ID',
    'MAIL_ID',
    'MAIL ADDRESS',
    'MAIL',
    'GMAIL',
    'PARTICIPANT EMAIL',
    'STUDENT EMAIL',
    'USER EMAIL',
    'RECIPIENT EMAIL',
    'CONTACT EMAIL',
  ];

  static const _nameKeyAliases = [
    'NAME',
    'FULL NAME',
    'FULL_NAME',
    'PARTICIPANT NAME',
    'PARTICIPANT_NAME',
    'STUDENT NAME',
    'STUDENT_NAME',
  ];

  String get name => _resolveField(_nameKeyAliases, fallbackToken: 'NAME');

  String get email => _resolveField(_emailKeyAliases, fallbackToken: 'EMAIL');

  bool get isValid => issues.isEmpty;

  String _resolveField(List<String> aliases, {required String fallbackToken}) {
    final direct = values[aliases.first]?.trim();
    if (direct != null && direct.isNotEmpty) return direct;

    final upperMap = <String, String>{};
    for (final entry in values.entries) {
      final key = entry.key.trim().toUpperCase();
      final val = entry.value.trim();
      if (key.isNotEmpty && val.isNotEmpty && !upperMap.containsKey(key)) {
        upperMap[key] = val;
      }
    }

    for (final alias in aliases) {
      final found = upperMap[alias];
      if (found != null && found.isNotEmpty) return found;
    }

    for (final entry in upperMap.entries) {
      final compact = entry.key.replaceAll(RegExp(r'[^A-Z0-9]'), '');
      if (compact.contains(fallbackToken) ||
          (fallbackToken == 'EMAIL' && compact.contains('MAIL'))) {
        return entry.value;
      }
    }
    return '';
  }

  Participant copyWith({Map<String, String>? values, List<String>? issues}) =>
      Participant(
        id: id,
        values: values ?? this.values,
        issues: issues ?? this.issues,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'values': values,
        'issues': issues,
      };

  factory Participant.fromJson(Map<String, dynamic> json) => Participant(
        id: json['id'] as String,
        values: Map<String, String>.from(json['values'] as Map? ?? {}),
        issues: List<String>.from(json['issues'] as List? ?? []),
      );
}
