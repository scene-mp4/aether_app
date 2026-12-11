import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../screens/totp_enrollment_page.dart';

class TotpSettingsTile extends StatefulWidget {
  const TotpSettingsTile({super.key});

  @override
  State<TotpSettingsTile> createState() => _TotpSettingsTileState();
}

class _TotpSettingsTileState extends State<TotpSettingsTile> {
  bool _enabled = false;
  bool _loading = true;
  bool _working = false;

  bool get _supported =>
      kIsWeb ||
      const {
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      }.contains(defaultTargetPlatform);

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || !_supported) {
      if (mounted) setState(() => _loading = false);
      return;
    }

    try {
      final factors = await user.multiFactor.getEnrolledFactors();
      if (mounted) {
        setState(() {
          _enabled = factors.any((factor) => factor.factorId == 'totp');
          _loading = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _loading = false);
        _showMessage('Could not load two-factor status: $error');
      }
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || _working) return;
    if (enabled) {
      await _enroll();
    } else {
      await _unenroll(user);
    }
  }

  Future<void> _enroll() async {
    setState(() => _working = true);
    try {
      final enrolled = await Navigator.push<bool>(
        context,
        MaterialPageRoute<bool>(builder: (_) => const TotpEnrollmentPage()),
      );
      if (enrolled == true && mounted) {
        setState(() => _enabled = true);
        _showMessage('Two-factor authentication enabled.');
      }
    } catch (error) {
      if (mounted) {
        _showMessage('Could not enable two-factor authentication: $error');
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _unenroll(User user) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Turn off two-factor authentication?'),
        content: const Text(
          'You will sign in with your password only until you enable it again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final password = await _promptForCurrentPassword();
    if (password == null || !mounted) return;

    setState(() => _working = true);
    try {
      if (user.email == null) {
        throw FirebaseAuthException(
          code: 'missing-email',
          message: 'This account cannot be reauthenticated with a password.',
        );
      }
      final credential = EmailAuthProvider.credential(
        email: user.email!,
        password: password,
      );
      await user.reauthenticateWithCredential(credential);
      final factors = await user.multiFactor.getEnrolledFactors();
      final totpFactor = factors
          .where((factor) => factor.factorId == 'totp')
          .firstOrNull;
      if (totpFactor != null) {
        await user.multiFactor.unenroll(multiFactorInfo: totpFactor);
      }
      if (mounted) {
        setState(() => _enabled = false);
        _showMessage('Two-factor authentication disabled.');
      }
    } on FirebaseAuthException catch (error) {
      if (mounted) {
        _showMessage(
          error.message ?? 'Could not disable two-factor authentication.',
        );
      }
    } catch (error) {
      if (mounted) {
        _showMessage('Could not disable two-factor authentication: $error');
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<String?> _promptForCurrentPassword() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm your password'),
        content: TextField(
          controller: controller,
          autofocus: true,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Current password'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('Confirm'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final supported = _supported;
    final subtitle = !supported
        ? 'Manage this setting on Android, iOS, or web'
        : _loading
        ? 'Checking authenticator status...'
        : _enabled
        ? 'Authenticator app is enabled'
        : 'Use an authenticator app at sign-in';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(
            Icons.security_outlined,
            color: Theme.of(context).colorScheme.primary,
            size: 22,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Two-factor authentication',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: _enabled,
            onChanged: !supported || _loading || _working ? null : _setEnabled,
            activeThumbColor: Colors.white,
            activeTrackColor: const Color(0xFF2563EB),
          ),
        ],
      ),
    );
  }
}
