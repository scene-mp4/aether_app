import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';
import 'manage_account_page.dart';
import 'package:pollutracker_app/stores/app_data_store.dart';
import 'notifications_screen.dart';
import '../../widgets/totp_settings_tile.dart';
import 'theme_notifier.dart';
import '../../services/notification_service.dart';

class SettingsNewPage extends StatefulWidget {
  const SettingsNewPage({Key? key}) : super(key: key);

  @override
  State<SettingsNewPage> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsNewPage> {
  // Firebase Instances
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  // App Settings State
  bool pushNotifications = false;
  bool _isUpdatingPushNotifications = false;

  bool get darkMode => themeNotifier.value == ThemeMode.dark;

  // User & Loading State (explicit non-null defaults)
  String username = "User";
  String email = "";
  bool _isSigningOut = false;
  bool _isLoadingUser = true;

  @override
  void initState() {
    super.initState();
    _loadUserData();
  }

  /// Fetch user profile data safely from Firebase Auth and Firestore
  Future<void> _loadUserData() async {
    User? user = _auth.currentUser;

    if (user != null) {
      try {
        DocumentSnapshot userDoc = await _firestore
            .collection('users')
            .doc(user.uid)
            .get();

        if (mounted) {
          setState(() {
            if (userDoc.exists && userDoc.data() != null) {
              final Map<String, dynamic> data =
                  userDoc.data() as Map<String, dynamic>;

              username = (data['username'] ?? user.displayName ?? "User")
                  .toString();
              pushNotifications = data['push_notifications'] as bool? ?? false;
            } else {
              username = (user.displayName ?? "User").toString();
            }
            email = (user.email ?? "").toString();
            _isLoadingUser = false;
          });
        }
        if (userDoc.data() is Map<String, dynamic> &&
            (userDoc.data() as Map<String, dynamic>)['push_notifications'] ==
                true) {
          await NotificationService.syncEnabledUser(user.uid);
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            username = (user.displayName ?? user.email ?? "User").toString();
            pushNotifications = false;
            email = (user.email ?? "").toString();
            _isLoadingUser = false;
          });
        }
      }
    } else {
      if (mounted) {
        setState(() {
          _isLoadingUser = false;
        });
      }
    }
  }

  Future<void> _setPushNotifications(bool enabled) async {
    if (_isUpdatingPushNotifications) return;
    final user = _auth.currentUser;
    if (user == null) return;

    setState(() => _isUpdatingPushNotifications = true);
    try {
      if (enabled) {
        final didEnable = await NotificationService.enableForUser(user.uid);
        if (!didEnable) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Notification permission was not granted.'),
              ),
            );
          }
          return;
        }
      } else {
        await NotificationService.disableForUser(user.uid);
      }

      if (mounted) setState(() => pushNotifications = enabled);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update notifications: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _isUpdatingPushNotifications = false);
    }
  }

  /// Sign Out Logic
  Future<void> _signOut() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text("Log Out"),
        content: const Text("Are you sure you want to log out of AETHER?"),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text("Cancel", style: TextStyle(color: Colors.grey)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text(
              "Log Out",
              style: TextStyle(
                color: Color(0xFFEF323B),
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirm == true) {
      setState(() => _isSigningOut = true);
      try {
        // FIX 1: await clear() — clear() is now async and awaits every
        // StreamSubscription.cancel(). Without await, signOut() runs while
        // old Firestore streams are still active, corrupting the next login.
        await context.read<AppDataStore>().clear();

        // FIX 2: just sign out — do NOT call Navigator manually.
        // AuthGate listens to FirebaseAuth.authStateChanges(). The moment
        // signOut() completes, AuthGate's StreamBuilder fires, _lastUid is
        // reset to null, and LoginScreen is shown automatically.
        // Manually pushing '/login' bypasses AuthGate entirely, which means
        // _RoleRouter never gets rebuilt with the new user's ValueKey on the
        // next login, so clear() + initialize() are never called correctly.
        await _auth.signOut();

        // No Navigator call needed — AuthGate handles routing automatically.
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Log out failed: $e')));
        }
      } finally {
        if (mounted) {
          setState(() => _isSigningOut = false);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    const primaryBlue = Color(0xFF2563EB);
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      endDrawer: const NotificationsScreen(),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.only(
              left: 16,
              right: 16,
              top: 24,
              bottom: 20,
            ),
            color: const Color(0xFF0052FF),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: const [
                    Text(
                      "App Settings",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      "Manage your account and user preferences",
                      style: TextStyle(color: Color(0xFFBFDBFE), fontSize: 13),
                    ),
                  ],
                ),
                Builder(
                  builder: (innerContext) {
                    return IconButton(
                      icon: const Icon(
                        Icons.notifications_outlined,
                        color: Colors.white,
                        size: 26,
                      ),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () {
                        Scaffold.of(innerContext).openEndDrawer();
                      },
                    );
                  },
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 30),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 16),

                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        // --- Profile Info Card ---
                        _buildProfileCard(primaryBlue),

                        const SizedBox(height: 16),

                        // --- App Settings Card ---
                        _buildCardWrapper(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  14,
                                  16,
                                  8,
                                ),
                                child: Text(
                                  'App Settings',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurface,
                                  ),
                                ),
                              ),
                              Divider(
                                height: 1,
                                color: Theme.of(
                                  context,
                                ).colorScheme.outlineVariant,
                              ),
                              _buildSwitchRow(
                                icon: Icons.notifications_none_rounded,
                                title: 'Push notifications',
                                subtitle: 'Receive air quality alerts',
                                value: pushNotifications,
                                onChanged: _setPushNotifications,
                              ),
                              Divider(
                                height: 1,
                                indent: 50,
                                color: Theme.of(
                                  context,
                                ).colorScheme.outlineVariant,
                              ),
                              const TotpSettingsTile(),
                              Divider(
                                height: 1,
                                indent: 50,
                                color: Theme.of(
                                  context,
                                ).colorScheme.outlineVariant,
                              ),
                              _buildSwitchRow(
                                icon: Icons.notifications_none_rounded,
                                title: 'Dark mode',
                                subtitle: 'Adjust theme appearance',
                                value: darkMode,
                                onChanged: setDarkMode,
                              ),
                            ],
                          ),
                        ),

                        const SizedBox(height: 16),

                        // --- More Info Card ---
                        _buildCardWrapper(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  14,
                                  16,
                                  8,
                                ),
                                child: Text(
                                  'More',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurface,
                                  ),
                                ),
                              ),
                              Divider(
                                height: 1,
                                color: Theme.of(
                                  context,
                                ).colorScheme.outlineVariant,
                              ),
                              _buildAboutUsDropdown(primaryBlue),
                              Divider(
                                height: 1,
                                indent: 50,
                                color: Theme.of(
                                  context,
                                ).colorScheme.outlineVariant,
                              ),
                              _buildPrivacyPolicyDropdown(primaryBlue),
                              Divider(
                                height: 1,
                                indent: 50,
                                color: Theme.of(
                                  context,
                                ).colorScheme.outlineVariant,
                              ),
                              _buildTermsDropdown(primaryBlue),
                            ],
                          ),
                        ),

                        const SizedBox(height: 20),

                        // --- Log Out Button ---
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: _isSigningOut ? null : _signOut,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFEF233C),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              elevation: 0,
                            ),
                            icon: _isSigningOut
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.logout_rounded, size: 20),
                            label: Text(
                              _isSigningOut ? 'Signing out...' : 'Log Out',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),

                        const SizedBox(height: 16),

                        // --- Footer Version Info ---
                        const Text(
                          'Version 1.0.0',
                          style: TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                        const Text(
                          'Home Medix Physical Therapy, Caregiving & Nursing Services',
                          style: TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Profile Card Design
  Widget _buildProfileCard(Color primaryColor) {
    // Safe string parsing for initial avatar
    final String safeUsername = username.isEmpty ? "User" : username;
    final String initial = safeUsername[0].toUpperCase();

    final String displayEmail = email.trim().isEmpty
        ? "No email provided"
        : email;

    return _buildCardWrapper(
      child: InkWell(
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (context) => const ManageAccountPage()),
          );
          // Re-fetch updated user name/data upon returning
          _loadUserData();
        },
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  CircleAvatar(
                    radius: 30,
                    backgroundColor: primaryColor,
                    child: Text(
                      initial,
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isLoadingUser ? "Loading..." : safeUsername,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          "Tap to manage account",
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFF3B82F6),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right, color: Colors.grey, size: 20),
                ],
              ),
              const SizedBox(height: 16),

              // Email Row
              Row(
                children: [
                  Icon(
                    Icons.email_outlined,
                    size: 18,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    displayEmail,
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Helper Card Container Wrapper
  Widget _buildCardWrapper({required Widget child}) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: child,
    );
  }

  /// Switch Row Item
  Widget _buildSwitchRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFF2563EB), size: 22),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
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
            value: value,
            onChanged: onChanged,
            activeColor: Colors.white,
            activeTrackColor: const Color(0xFF2563EB),
          ),
        ],
      ),
    );
  }

  /// About Us Dropdown
  Widget _buildAboutUsDropdown(Color primaryColor) {
    return _baseExpansionTile(
      title: 'About us',
      icon: Icons.shield_outlined,
      iconColor: primaryColor,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle(
            "Empowering Communities Through Real-Time Air Quality Insights",
          ),
          _bodyText(
            "AETHER is an innovative IoT-based air quality tracking system designed to bridge the gap between air pollutant data and senior citizen health.",
          ),
        ],
      ),
    );
  }

  /// Privacy Policy Dropdown
  Widget _buildPrivacyPolicyDropdown(Color primaryColor) {
    return _baseExpansionTile(
      title: 'Privacy policy',
      icon: Icons.article_outlined,
      iconColor: primaryColor,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _bodyText("Last Updated: March 2026"),
          _sectionTitle("Data We Collect"),
          _bodyText(
            "User Profile Information: Name and email stored via Firebase Authentication.",
          ),
        ],
      ),
    );
  }

  /// Terms Dropdown
  Widget _buildTermsDropdown(Color primaryColor) {
    return _baseExpansionTile(
      title: 'Terms and conditions',
      icon: Icons.article_outlined,
      iconColor: primaryColor,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _bodyText("Last Updated: March 2026"),
          _sectionTitle("Use of Service"),
          _bodyText(
            "AETHER is provided for educational and informational purposes.",
          ),
        ],
      ),
    );
  }

  /// Expansion Tile Base
  Widget _baseExpansionTile({
    required String title,
    required IconData icon,
    required Color iconColor,
    required Widget content,
  }) {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        leading: Icon(icon, color: iconColor, size: 22),
        title: Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        trailing: const Icon(Icons.chevron_right, color: Colors.grey, size: 20),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: content,
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 4),
    child: Text(
      text,
      style: TextStyle(
        fontWeight: FontWeight.bold,
        fontSize: 13,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    ),
  );

  Widget _bodyText(String text) => Text(
    text,
    style: TextStyle(
      fontSize: 12,
      height: 1.4,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
}
