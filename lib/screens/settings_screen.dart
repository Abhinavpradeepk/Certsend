import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/email_settings.dart';
import '../providers/project_provider.dart';
import '../theme/app_theme.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late EmailDeliveryMode _mode;
  late TextEditingController _gatewayUrlController;
  late TextEditingController _gatewayTokenController;
  late TextEditingController _brevoApiKeyController;
  late TextEditingController _senderEmailController;
  late TextEditingController _senderNameController;
  late TextEditingController _defaultPrefixController;

  bool _obscureSecret = true;
  bool _isSaving = false;
  bool _isTesting = false;
  String? _testMessage;
  bool _testSuccess = false;

  @override
  void initState() {
    super.initState();
    final current = context.read<ProjectProvider>().emailSettings;
    _mode = current.effectiveMode;
    _gatewayUrlController = TextEditingController(
      text: current.gatewayUrl.isNotEmpty
          ? current.gatewayUrl
          : current.effectiveGatewayUrl,
    );
    _gatewayTokenController = TextEditingController(
      text: current.gatewayToken.isNotEmpty
          ? current.gatewayToken
          : current.effectiveGatewayToken,
    );
    _brevoApiKeyController = TextEditingController(text: current.brevoApiKey);
    _senderEmailController = TextEditingController(text: current.senderEmail);
    _senderNameController = TextEditingController(text: current.senderName);
    _defaultPrefixController = TextEditingController(text: current.defaultPrefix);
  }

  @override
  void dispose() {
    _gatewayUrlController.dispose();
    _gatewayTokenController.dispose();
    _brevoApiKeyController.dispose();
    _senderEmailController.dispose();
    _senderNameController.dispose();
    _defaultPrefixController.dispose();
    super.dispose();
  }

  EmailSettings _buildSettings() => EmailSettings(
    mode: _mode,
    gatewayUrl: _gatewayUrlController.text.trim(),
    gatewayToken: _gatewayTokenController.text.trim(),
    brevoApiKey: _brevoApiKeyController.text.trim(),
    senderEmail: _senderEmailController.text.trim(),
    senderName: _senderNameController.text.trim().isEmpty
        ? 'CertiSend'
        : _senderNameController.text.trim(),
    defaultPrefix: _defaultPrefixController.text.trim().isEmpty
        ? 'CERT'
        : _defaultPrefixController.text.trim().toUpperCase(),
  );

  Future<void> _saveSettings() async {
    final settings = _buildSettings();
    if (_mode == EmailDeliveryMode.directBrevo &&
        settings.senderEmail.isNotEmpty &&
        !settings.senderEmail.contains('@')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid sender email address.')),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      await context.read<ProjectProvider>().updateEmailSettings(settings);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Email & default settings saved.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not save settings: $error')),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _testGateway() async {
    setState(() {
      _isTesting = true;
      _testMessage = null;
    });
    final result = await context.read<ProjectProvider>().testEmailGateway(
      _gatewayUrlController.text.trim(),
    );
    if (!mounted) return;
    setState(() {
      _isTesting = false;
      _testSuccess = result.ok && result.configured;
      _testMessage = result.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const _SectionHeading('Individual Email Delivery'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Delivery Mode',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppTheme.ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<EmailDeliveryMode>(
                      segments: const [
                        ButtonSegment(
                          value: EmailDeliveryMode.directBrevo,
                          icon: Icon(Icons.bolt_outlined, size: 18),
                          label: Text('Direct Brevo'),
                        ),
                        ButtonSegment(
                          value: EmailDeliveryMode.gateway,
                          icon: Icon(Icons.dns_outlined, size: 18),
                          label: Text('Node Gateway'),
                        ),
                      ],
                      selected: {_mode},
                      onSelectionChanged: (selection) => setState(() {
                        _mode = selection.first;
                        _testMessage = null;
                      }),
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (_mode == EmailDeliveryMode.directBrevo) ...[
                    TextField(
                      controller: _brevoApiKeyController,
                      obscureText: _obscureSecret,
                      decoration: InputDecoration(
                        labelText: 'Brevo API Key',
                        hintText: 'xkeysib-...',
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureSecret
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () => setState(
                            () => _obscureSecret = !_obscureSecret,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _senderEmailController,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(
                        labelText: 'Verified Sender Email',
                        hintText: 'certificates@yourdomain.com',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _senderNameController,
                      decoration: const InputDecoration(
                        labelText: 'Sender Name',
                        hintText: 'CertiSend',
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Sends each participant their own PDF certificate directly via Brevo.',
                      style: TextStyle(fontSize: 12, color: AppTheme.muted),
                    ),
                  ] else ...[
                    TextField(
                      controller: _gatewayUrlController,
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(
                        labelText: 'Gateway Base URL',
                        hintText: 'http://10.0.2.2:3000 or https://mail.example.com',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _gatewayTokenController,
                      obscureText: _obscureSecret,
                      decoration: InputDecoration(
                        labelText: 'Gateway Bearer Token',
                        hintText: 'EMAIL_GATEWAY_TOKEN',
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureSecret
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () => setState(
                            () => _obscureSecret = !_obscureSecret,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: _isTesting ? null : _testGateway,
                          icon: _isTesting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.network_check_outlined),
                          label: const Text('Test Gateway'),
                        ),
                      ],
                    ),
                    if (_testMessage != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: _testSuccess
                              ? const Color(0xFFE6F2F0)
                              : const Color(0xFFFFF1EF),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _testSuccess
                                  ? Icons.check_circle_outline
                                  : Icons.error_outline,
                              size: 18,
                              color: _testSuccess
                                  ? AppTheme.teal
                                  : const Color(0xFFB5443B),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _testMessage!,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: _testSuccess
                                      ? AppTheme.ink
                                      : const Color(0xFFB5443B),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 22),
          const _SectionHeading('Defaults'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                controller: _defaultPrefixController,
                textCapitalization: TextCapitalization.characters,
                maxLength: 10,
                decoration: const InputDecoration(
                  labelText: 'Default Certificate ID Prefix',
                  hintText: 'CERT',
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: _isSaving ? null : _saveSettings,
            icon: _isSaving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.save_outlined),
            label: const Text('Save Email Settings'),
          ),
          const SizedBox(height: 26),
          const _SectionHeading('Appearance & About'),
          const Card(
            child: Column(
              children: [
                ListTile(
                  leading: Icon(
                    Icons.brightness_auto_outlined,
                    color: AppTheme.ocean,
                  ),
                  title: Text('Theme'),
                  subtitle: Text('Light theme'),
                ),
                Divider(height: 1),
                ListTile(
                  leading: Icon(
                    Icons.workspace_premium_outlined,
                    color: AppTheme.ocean,
                  ),
                  title: Text('CertiSend'),
                  subtitle: Text('Version 1.0.0'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.title);
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 2, bottom: 10),
    child: Text(
      title,
      style: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w800,
        color: AppTheme.ink,
      ),
    ),
  );
}
