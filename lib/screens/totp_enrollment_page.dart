import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

class TotpEnrollmentPage extends StatefulWidget {
  const TotpEnrollmentPage({super.key, required this.onEnrolled});

  final VoidCallback onEnrolled;

  @override
  State<TotpEnrollmentPage> createState() => _TotpEnrollmentPageState();
}

class _TotpEnrollmentPageState extends State<TotpEnrollmentPage> {
  final _passwordController = TextEditingController();
  final _codeController = TextEditingController();
  TotpSecret? _secret;
  bool _isPreparing = false;
  bool _isVerifying = false;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _prepareEnrollment() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.email == null) {
      setState(
        () => _error =
            'Sign in again before setting up two-factor authentication.',
      );
      return;
    }

    setState(() {
      _isPreparing = true;
      _error = null;
    });

    try {
      final credential = EmailAuthProvider.credential(
        email: user.email!,
        password: _passwordController.text,
      );
      await user.reauthenticateWithCredential(credential);
      final session = await user.multiFactor.getSession();
      final secret = await TotpMultiFactorGenerator.generateSecret(session);
      if (mounted) setState(() => _secret = secret);
    } on FirebaseAuthException catch (error) {
      if (mounted) {
        setState(() => _error = error.message ?? error.code);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _isPreparing = false);
    }
  }

  Future<void> _verifyAndEnroll() async {
    final secret = _secret;
    final user = FirebaseAuth.instance.currentUser;
    final code = _codeController.text.trim();
    if (secret == null || user == null) return;
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _error = 'Enter the current 6-digit authenticator code.');
      return;
    }

    setState(() {
      _isVerifying = true;
      _error = null;
    });

    try {
      final assertion =
          await TotpMultiFactorGenerator.getAssertionForEnrollment(
            secret,
            code,
          );
      await user.multiFactor.enroll(
        assertion,
        displayName: 'Authenticator app',
      );
      widget.onEnrolled();
    } on FirebaseAuthException catch (error) {
      if (mounted) {
        setState(() => _error = error.message ?? error.code);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _isVerifying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final secret = _secret;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: const Text('Secure your account'),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.verified_user_outlined,
                    size: 36,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Set up two-factor authentication',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'AETHER requires an authenticator app for every account. '
                    'Authenticator codes work offline and do not use SMS.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 24),
                  if (secret == null) ...[
                    Text('Signed in as ${user?.email ?? ''}'),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _passwordController,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Password',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _prepareEnrollment(),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _isPreparing ? null : _prepareEnrollment,
                        icon: _isPreparing
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.key_outlined),
                        label: Text(
                          _isPreparing ? 'Preparing...' : 'Generate setup key',
                        ),
                      ),
                    ),
                  ] else ...[
                    const Text(
                      'In your authenticator app, add an account using this setup key:',
                    ),
                    const SizedBox(height: 12),
                    SelectableText(
                      secret.secretKey,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Keep this key private. Enter the current code from the app to finish setup.',
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _codeController,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      decoration: const InputDecoration(
                        labelText: '6-digit authenticator code',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _isVerifying ? null : _verifyAndEnroll,
                        icon: _isVerifying
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.check),
                        label: Text(
                          _isVerifying ? 'Verifying...' : 'Verify and continue',
                        ),
                      ),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
