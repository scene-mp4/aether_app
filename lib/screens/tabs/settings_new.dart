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
            "AETHER is an innovative IoT-based air quality tracking system designed to bridge the gap between air pollutant data and senior citizen health. Developed by researchers from the College of Computer Studies at the Technological Institute of the Philippines – Quezon City, AETHER pairs a custom multi-sensor IoT monitoring unit with an Android mobile application tailored for senior healthcare facility caregivers.",
          ),
          _sectionTitle("Our Mission & Purpose"),
          _bodyText(
            "Older adults are particularly vulnerable to respiratory and cardiovascular complications caused by indoor air pollutants. AETHER provides localized, near real-time indoor environmental visibility—tracking PM1.0, PM2.5, PM10, Carbon Monoxide (CO), Carbon Dioxide (CO₂), Ozone (O₃), temperature, and humidity—to help facility staff respond proactively before air quality reaches unsafe thresholds.",
          ),
          _sectionTitle("Key Capabilities"),
          _bulletPoint(
            "Real-Time AQI & Pollutant Tracking: ",
            "Continuous monitoring calculated using the US EPA NowCast algorithm and calibrated via Power-Law Regression.",
          ),
          _bulletPoint(
            "1-Hour Predictive Analytics: ",
            "Short-term forecasting powered by Weighted Moving Average (WMA) and Ordinary Least Squares (OLS) Regression to help caregivers anticipate sudden pollutant spikes.",
          ),
          _bulletPoint(
            "Actionable Guidance & AI Assistance: ",
            "Automated pollutant-specific alerts, a built-in Health Supervising Manual, and an integrated Google Gemini AI Assistant to help staff interpret readings quickly.",
          ),
          _sectionTitle("Development Team"),
          _bodyText(
            "Alvin Ken R. Dela Cruz, Edward F. Gaspar, Clarence Joaquin M. Gatapia, Stephen Andrei M. Gonzales",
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
          _bodyText("Last Updated: November 2026"),
          _sectionTitle("1. Data We Collect"),
          _bodyText(
            "To deliver real-time environmental monitoring and account management, AETHER collects and processes the following information:",
          ),
          _bulletPoint(
            "User Profile Information: ",
            "Username, email address, and encrypted authentication credentials managed via Firebase Authentication.",
          ),
          _bulletPoint(
            "Device & Environmental Telemetry: ",
            "Real-time and historical sensor readings (PM1.0, PM2.5, PM10, CO, CO₂, O₃, temperature, and humidity), tracker names, and assigned room locations transmitted via Wi-Fi to Cloud Firestore.",
          ),
          _bulletPoint(
            "App Preferences & Logs: ",
            "Notification settings, theme preferences, and user-generated data export logs.",
          ),
          _sectionTitle("2. How We Use Your Data"),
          _bodyText("Collected information is used strictly to:"),
          _bulletPoint(
            "Account & Role Access: ",
            "Authenticate caregiver and administrator accounts and enforce role-based permissions.",
          ),
          _bulletPoint(
            "Monitoring & Forecasting: ",
            "Display real-time Air Quality Index (AQI) calculations, historical trends (1-day, 7-day, and 30-day views), and 1-hour pollutant forecasts.",
          ),
          _bulletPoint(
            "Alerts & AI Context: ",
            "Trigger live push notifications when unhealthy thresholds are detected and provide contextual environmental readings to the in-app AI Assistant when queried.",
          ),
          _sectionTitle("3. Data Security & Access Controls"),
          _bulletPoint(
            "Authentication Security: ",
            "Passwords are encrypted and handled exclusively through Firebase Authentication; system administrators cannot view user passwords.",
          ),
          _bulletPoint(
            "Role-Based Privacy: ",
            "While administrators manage system configurations, user accounts, and device assignments, they cannot view, edit, or alter private tracker environmental readings.",
          ),
          _bulletPoint(
            "Data Retention & Export: ",
            "Users can compile and download their facility's historical air quality logs (CSV, PDF, or DOCX) for internal documentation and update or delete their profile via Settings.",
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
          _bodyText("Last Updated: November 2026"),
          _sectionTitle("1. Use of Service"),
          _bodyText(
            "AETHER is provided for educational, informational, and environmental monitoring purposes within senior healthcare facilities. By registering for an account and using the AETHER mobile application and IoT hardware, you agree to use the system responsibly to support indoor air quality awareness.",
          ),
          _sectionTitle("2. Non-Medical & Advisory Disclaimer"),
          _bulletPoint(
            "Not a Medical Device: ",
            "AETHER is an environmental monitoring prototype and does not diagnose, treat, cure, or prevent any medical condition.",
          ),
          _bulletPoint(
            "Professional Judgment Required: ",
            "Health recommendations, advisories, and the Health Supervising Manual are based on established guidelines (US EPA, WHO, and ASHRAE). They are intended solely to assist caregivers in managing indoor ventilation and air quality and do not replace professional medical diagnosis or clinical protocols.",
          ),
          _sectionTitle("3. AI Chatbot Assistant Limitations"),
          _bodyText(
            "The integrated AETHER Assistant is powered by a Large Language Model (Google Gemini) injected with your tracker's current environmental context. Because AI-generated responses may occasionally contain inaccuracies or inconsistencies, caregivers must always double-check critical readings against the main dashboard and follow established facility emergency procedures.",
          ),
          _sectionTitle("4. System & Hardware Limitations"),
          _bulletPoint(
            "No Automated Air Purification: ",
            "AETHER is strictly a monitoring and alerting system; it does not physically filter, purify, or alter indoor air.",
          ),
          _bulletPoint(
            "Connectivity Dependency: ",
            "Real-time data logging, cloud synchronization, and push alerts require an active Wi-Fi connection on the ESP32 hardware unit and internet access on the user's Android mobile device.",
          ),
          _bulletPoint(
            "Forecasting Scope: ",
            "Predictive analytics are limited to estimating pollutant trends up to one (1) hour ahead based on recent sensor data and should not be relied upon for long-term forecasting.",
          ),
          _bulletPoint(
            "Sensor Calibration & Placement: ",
            "Readings depend on proper indoor placement (away from direct air conditioning vents, kitchens, and chemical storage) and standard low-cost sensor tolerances.",
          ),
          _sectionTitle("5. Account Responsibilities"),
          _bodyText(
            "Users are responsible for maintaining the confidentiality of their login credentials and ensuring that tracker locations and alerts are properly configured for their assigned facility areas.",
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

  Widget _bulletPoint(String boldPrefix, String text) => Padding(
    padding: const EdgeInsets.only(top: 4, left: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "•  ",
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        Expanded(
          child: RichText(
            text: TextSpan(
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              children: [
                TextSpan(
                  text: boldPrefix,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                TextSpan(text: text),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
