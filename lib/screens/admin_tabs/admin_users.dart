import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:http/http.dart' as http;
import 'package:pollutracker_app/screens/tabs/notifications_screen.dart';
import '/models/tracker_info.dart';
import 'admin_theme.dart';

Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
_assignedTrackersStream(FirebaseFirestore db, String uid) {
  final controller =
      StreamController<List<QueryDocumentSnapshot<Map<String, dynamic>>>>();
  QuerySnapshot<Map<String, dynamic>>? legacySnapshot;
  QuerySnapshot<Map<String, dynamic>>? sharedSnapshot;
  late final StreamSubscription<QuerySnapshot<Map<String, dynamic>>> legacySub;
  late final StreamSubscription<QuerySnapshot<Map<String, dynamic>>> sharedSub;

  void emitCombinedSnapshot() {
    if (controller.isClosed ||
        legacySnapshot == null ||
        sharedSnapshot == null) {
      return;
    }
    final docs = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    for (final doc in legacySnapshot!.docs) {
      docs[doc.id] = doc;
    }
    for (final doc in sharedSnapshot!.docs) {
      docs[doc.id] = doc;
    }
    controller.add(docs.values.toList());
  }

  legacySub = db
      .collection('devices')
      .where('owner_id', isEqualTo: uid)
      .snapshots()
      .listen((snapshot) {
        legacySnapshot = snapshot;
        emitCombinedSnapshot();
      }, onError: controller.addError);
  sharedSub = db
      .collection('devices')
      .where('owner_ids', arrayContains: uid)
      .snapshots()
      .listen((snapshot) {
        sharedSnapshot = snapshot;
        emitCombinedSnapshot();
      }, onError: controller.addError);

  controller.onCancel = () async {
    await Future.wait([legacySub.cancel(), sharedSub.cancel()]);
  };
  return controller.stream;
}

class AdminUsersTab extends StatefulWidget {
  const AdminUsersTab({super.key});

  @override
  State<AdminUsersTab> createState() => _AdminUsersTabState();
}

class _AdminUsersTabState extends State<AdminUsersTab> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final _db = FirebaseFirestore.instance;
  final _searchController = TextEditingController();
  String _searchQuery = '';
  String _roleFilter = 'All';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // ── Firebase Web API key ──────────────────────────────────────────────────
  // Found in Firebase Console → Project Settings → General → Web API Key.
  // Safe to include in client code — protected by Firebase security rules.
  static const String _firebaseApiKey =
      'AIzaSyAKC8511MGgxkEoKVsVPxdK8NUQ8z_iM1Y';

  // ── Create Firebase Auth account via REST API ─────────────────────────────
  // Using the REST API instead of createUserWithEmailAndPassword() means
  // Firebase does NOT sign in as the new user, so the admin stays logged in.
  Future<String> _createAuthUser(String email, String password) async {
    final response = await http.post(
      Uri.parse(
        'https://identitytoolkit.googleapis.com/v1/accounts:signUp?key=$_firebaseApiKey',
      ),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'email': email.trim(),
        'password': password,
        'returnSecureToken': true,
      }),
    );

    final data = jsonDecode(response.body) as Map<String, dynamic>;

    if (response.statusCode == 200) {
      return data['localId'] as String;
    } else {
      final error = data['error'] as Map<String, dynamic>?;
      final message = error?['message'] as String? ?? 'Unknown error';
      throw Exception(_friendlyAuthError(message));
    }
  }

  String _friendlyAuthError(String code) {
    switch (code) {
      case 'EMAIL_EXISTS':
        return 'An account with this email already exists.';
      case 'WEAK_PASSWORD':
      case 'WEAK_PASSWORD : Password should be at least 6 characters':
        return 'Password must be at least 6 characters.';
      case 'INVALID_EMAIL':
        return 'Please enter a valid email address.';
      default:
        return 'Registration failed: $code';
    }
  }

  // ── Add new user ──────────────────────────────────────────────────────────
  Future<void> _addUser({
    required String username,
    required String email,
    required String password,
    required String role,
  }) async {
    // Step 1: Create Firebase Auth account (admin stays signed in)
    final uid = await _createAuthUser(email, password);

    // Step 2: Write Firestore user document using the returned UID
    await _db.collection('users').doc(uid).set({
      'username': username.trim(),
      'email': email.trim(),
      'role': role,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  // ── Update user fields ────────────────────────────────────────────────────
  Future<void> _updateUser({
    required String uid,
    required String username,
    required String email,
    required String role,
  }) async {
    await _db.collection('users').doc(uid).update({
      'username': username.trim(),
      'email': email.trim(),
      'role': role,
    });
  }

  // ── Delete user document ──────────────────────────────────────────────────
  Future<void> _deleteUser(String uid, String username) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete User'),
        content: Text(
          'Delete "$username"?\n\n'
          'This removes their Firebase Authentication account and profile, '
          'releases their trackers, and deletes advice entries they created.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      await FirebaseFunctions.instance
          .httpsCallable('deleteUserAccount')
          .call<void>({'uid': uid});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('User deleted successfully')),
        );
      }
    } catch (e) {
      if (mounted) {
        var message = e.toString();
        if (e is FirebaseFunctionsException) {
          message = e.message ?? e.code;
          final details = e.details;
          final errorCode = details is Map ? details['code'] : null;
          if (errorCode is String) message = '$message ($errorCode)';
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to delete user: $message')),
        );
      }
    }
  }

  // ── Show add user modal ───────────────────────────────────────────────────
  void _showAddUserModal() {
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (_) => _AddUserModal(
        onAdd:
            ({
              required String username,
              required String email,
              required String password,
              required String role,
            }) async {
              await _addUser(
                username: username,
                email: email,
                password: password,
                role: role,
              );
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('User "$username" created successfully'),
                  ),
                );
              }
            },
      ),
    );
  }

  // ── Show edit modal ───────────────────────────────────────────────────────
  void _showEditModal({
    required String uid,
    required String currentUsername,
    required String currentEmail,
    required String currentRole,
  }) {
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (_) => _EditUserModal(
        uid: uid,
        currentUsername: currentUsername,
        currentEmail: currentEmail,
        currentRole: currentRole,
        db: _db,
        onSave:
            ({
              required String username,
              required String email,
              required String role,
            }) async {
              try {
                await _updateUser(
                  uid: uid,
                  username: username,
                  email: email,
                  role: role,
                );
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('User updated successfully')),
                  );
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Failed to update user: $e')),
                  );
                }
              }
            },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey, // Attach key here
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      endDrawer:
          const NotificationsScreen(), // Use real-time notifications drawer
      body: SingleChildScrollView(
        child: Column(
          children: [
            _buildHeader(context),
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Add New User button ────────────────────────────────
                  GestureDetector(
                    onTap: _showAddUserModal,
                    child: Container(
                      width: double.infinity,
                      height: 52,
                      decoration: BoxDecoration(
                        color: adminCardColor(context),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: const Color(0xFF3B62F6),
                          width: 1.5,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: const [
                          Icon(
                            Icons.person_add_outlined,
                            color: Color(0xFF3B62F6),
                            size: 20,
                          ),
                          SizedBox(width: 8),
                          Text(
                            'Add New User',
                            style: TextStyle(
                              color: Color(0xFF3B62F6),
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // ── Search bar ─────────────────────────────────────────
                  TextField(
                    controller: _searchController,
                    style: TextStyle(color: adminPrimaryTextColor(context)),
                    onChanged: (v) =>
                        setState(() => _searchQuery = v.toLowerCase()),
                    decoration: InputDecoration(
                      hintText: 'Search by name, email, or UID…',
                      prefixIcon: const Icon(
                        Icons.search,
                        color: Color(0xFF64748B),
                      ),
                      filled: true,
                      fillColor: adminCardColor(context),
                      hintStyle: TextStyle(
                        color: adminSecondaryTextColor(context),
                      ),
                      contentPadding: const EdgeInsets.symmetric(vertical: 0),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: adminBorderColor(context),
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: adminBorderColor(context),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // ── Role filter chips ──────────────────────────────────
                  Row(
                    children: ['All', 'user', 'admin'].map((filter) {
                      final selected = _roleFilter == filter;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: FilterChip(
                          label: Text(
                            filter == 'All'
                                ? 'All Users'
                                : filter == 'admin'
                                ? 'Admins'
                                : 'Users',
                          ),
                          selected: selected,
                          onSelected: (_) =>
                              setState(() => _roleFilter = filter),
                          backgroundColor: adminCardColor(context),
                          selectedColor: const Color(
                            0xFF3B62F6,
                          ).withOpacity(0.1),
                          checkmarkColor: const Color(0xFF3B62F6),
                          side: BorderSide(
                            color: selected
                                ? const Color(0xFF3B62F6)
                                : adminBorderColor(context),
                          ),
                          labelStyle: TextStyle(
                            color: selected
                                ? const Color(0xFF3B62F6)
                                : adminSecondaryTextColor(context),
                            fontWeight: selected
                                ? FontWeight.bold
                                : FontWeight.normal,
                            fontSize: 12,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),

                  // ── Live user list ─────────────────────────────────────
                  StreamBuilder<QuerySnapshot>(
                    stream: _db
                        .collection('users')
                        .orderBy('username')
                        .snapshots(),
                    builder: (context, snap) {
                      if (snap.connectionState == ConnectionState.waiting) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 40),
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      if (snap.hasError) {
                        return Center(child: Text('Error: ${snap.error}'));
                      }

                      var docs = snap.data?.docs ?? [];

                      if (_roleFilter != 'All') {
                        docs = docs.where((d) {
                          final data = d.data() as Map<String, dynamic>;
                          return (data['role'] ?? 'user') == _roleFilter;
                        }).toList();
                      }

                      if (_searchQuery.isNotEmpty) {
                        docs = docs.where((d) {
                          final data = d.data() as Map<String, dynamic>;
                          final name = (data['username'] ?? '')
                              .toString()
                              .toLowerCase();
                          final email = (data['email'] ?? '')
                              .toString()
                              .toLowerCase();
                          final uid = d.id.toLowerCase();
                          return name.contains(_searchQuery) ||
                              email.contains(_searchQuery) ||
                              uid.contains(_searchQuery);
                        }).toList();
                      }

                      if (docs.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 40),
                          child: Center(
                            child: Text(
                              'No users found.',
                              style: TextStyle(color: Color(0xFF94A3B8)),
                            ),
                          ),
                        );
                      }

                      return ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: docs.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 12),
                        itemBuilder: (context, index) {
                          final doc = docs[index];
                          final uid = doc.id;
                          final data = doc.data() as Map<String, dynamic>;
                          final username =
                              (data['username'] ?? 'Unknown') as String;
                          final email = (data['email'] ?? '') as String;
                          final role = (data['role'] ?? 'user') as String;
                          final createdAt = data['createdAt'] as Timestamp?;

                          final parts = username.trim().split(' ');
                          final initials = parts.length >= 2
                              ? '${parts[0][0]}${parts[1][0]}'.toUpperCase()
                              : username.isNotEmpty
                              ? username[0].toUpperCase()
                              : '?';

                          return _UserCard(
                            uid: uid,
                            initials: initials,
                            username: username,
                            email: email,
                            role: role,
                            createdAt: createdAt,
                            db: _db,
                            onEdit: () => _showEditModal(
                              uid: uid,
                              currentUsername: username,
                              currentEmail: email,
                              currentRole: role,
                            ),
                            onDelete: () => _deleteUser(uid, username),
                          );
                        },
                      );
                    },
                  ),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final topPadding = MediaQuery.of(context).padding.top;
    return Container(
      width: double.infinity,
      color: const Color(0xFF2B52F3),
      padding: EdgeInsets.only(
        top: topPadding + 16,
        bottom: 15,
        left: 16,
        right: 16,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.asset(
                      'assets/Aether_logo_v1.png',
                      width: 52,
                      height: 52,
                      fit: BoxFit.cover,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: const [
                      Text(
                        'AETHER',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.1,
                        ),
                      ),
                      Text(
                        'Admin Portal',
                        style: TextStyle(
                          color: Color(0xFFC7D2FE),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              GestureDetector(
                onTap: () => _scaffoldKey.currentState?.openEndDrawer(),
                child: const Icon(
                  Icons.notifications,
                  color: Colors.white,
                  size: 26,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'User Management',
            style: TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 2),
          const Text(
            'Manage user accounts and roles',
            style: TextStyle(color: Color(0xFFC7D2FE), fontSize: 12),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// Add User Modal
// ═══════════════════════════════════════════════════════════════════════════════

class _AddUserModal extends StatefulWidget {
  final Future<void> Function({
    required String username,
    required String email,
    required String password,
    required String role,
  })
  onAdd;

  const _AddUserModal({required this.onAdd});

  @override
  State<_AddUserModal> createState() => _AddUserModalState();
}

class _AddUserModalState extends State<_AddUserModal> {
  final _usernameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();

  String _role = 'user';
  bool _obscurePass = true;
  bool _obscureConfirm = true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleAdd() async {
    final username = _usernameCtrl.text.trim();
    final email = _emailCtrl.text.trim();
    final pass = _passCtrl.text;
    final confirm = _confirmCtrl.text;

    // Regex patterns
    final emailRegex = RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$');
    final usernameRegex = RegExp(r'^[a-zA-Z0-9]+$'); // Strict alphanumeric
    final strongPasswordRegex = RegExp(
      r'^(?=.*[A-Z])(?=.*[a-z])(?=.*\d)(?=.*[@$!%*?&])[A-Za-z\d@$!%*?&]{8,}$',
    );

    // Username validations
    if (username.isEmpty) {
      setState(() => _error = 'Username cannot be empty.');
      return;
    }
    if (username.length < 3) {
      setState(() => _error = 'Username must be at least 3 characters.');
      return;
    }
    if (username.length > 30) {
      setState(() => _error = 'Username cannot exceed 30 characters.');
      return;
    }
    if (!usernameRegex.hasMatch(username)) {
      setState(() => _error = 'Username can only contain letters and numbers.');
      return;
    }

    // Email validations
    if (email.isEmpty) {
      setState(() => _error = 'Email cannot be empty.');
      return;
    }
    if (!emailRegex.hasMatch(email)) {
      setState(() => _error = 'Please enter a valid email address.');
      return;
    }

    // Password validations
    if (pass.isEmpty) {
      setState(() => _error = 'Password cannot be empty.');
      return;
    }
    if (pass.length < 6) {
      setState(() => _error = 'Password must be at least 6 characters.');
      return;
    }
    if (!strongPasswordRegex.hasMatch(pass)) {
      setState(
        () => _error =
            'Password must include uppercase, lowercase, number, and special character.',
      );
      return;
    }

    // Confirm Password validations
    if (confirm.isEmpty) {
      setState(() => _error = 'Please confirm your password.');
      return;
    }
    if (pass != confirm) {
      setState(() => _error = 'Passwords do not match.');
      return;
    }

    // Role validation
    if (_role != 'user' && _role != 'admin') {
      setState(() => _error = 'Invalid role selected.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      await widget.onAdd(
        username: username,
        email: email,
        password: pass,
        role: _role,
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: adminCardColor(context),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Add New User',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: adminPrimaryTextColor(context),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.close,
                      color: Color(0xFF64748B),
                      size: 20,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const SizedBox(height: 20),

              _label('Username'),
              _field(
                controller: _usernameCtrl,
                hint: 'e.g. John Santos',
                icon: Icons.person_outline,
              ),
              const SizedBox(height: 14),

              _label('Email'),
              _field(
                controller: _emailCtrl,
                hint: 'user@example.com',
                icon: Icons.email_outlined,
                keyboardType: TextInputType.emailAddress,
              ),
              const SizedBox(height: 14),

              _label('Password'),
              _field(
                controller: _passCtrl,
                hint: 'At least 6 characters',
                icon: Icons.lock_outline,
                obscure: _obscurePass,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePass
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    color: const Color(0xFF94A3B8),
                    size: 18,
                  ),
                  onPressed: () => setState(() => _obscurePass = !_obscurePass),
                ),
              ),
              const SizedBox(height: 14),

              _label('Confirm Password'),
              _field(
                controller: _confirmCtrl,
                hint: 'Repeat the password',
                icon: Icons.lock_outline,
                obscure: _obscureConfirm,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureConfirm
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    color: const Color(0xFF94A3B8),
                    size: 18,
                  ),
                  onPressed: () =>
                      setState(() => _obscureConfirm = !_obscureConfirm),
                ),
              ),
              const SizedBox(height: 16),

              _label('Role'),
              const SizedBox(height: 8),
              Row(
                children: [
                  _roleChip('user', 'User', Icons.person_outline),
                  const SizedBox(width: 10),
                  _roleChip(
                    'admin',
                    'Admin',
                    Icons.admin_panel_settings_outlined,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                _role == 'admin'
                    ? 'Admin users have full access to all admin tabs.'
                    : 'Regular users can only access their own linked trackers.',
                style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
              ),

              if (_error != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: Color(0xFFEF4444),
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _error!,
                          style: const TextStyle(
                            color: Color(0xFFEF4444),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: OutlinedButton(
                        onPressed: _saving
                            ? null
                            : () => Navigator.pop(context),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: Color(0xFFCBD5E1)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text(
                          'Cancel',
                          style: TextStyle(
                            color: Colors.black,
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: ElevatedButton(
                        onPressed: _saving ? null : _handleAdd,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF3B62F6),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text(
                                'Create User',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                      ),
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

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: Color(0xFF334155),
      ),
    ),
  );

  Widget _field({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool obscure = false,
    TextInputType keyboardType = TextInputType.text,
    Widget? suffixIcon,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboardType,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
        prefixIcon: Icon(icon, color: const Color(0xFF94A3B8), size: 18),
        suffixIcon: suffixIcon,
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(
          vertical: 10,
          horizontal: 10,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Color(0xFFCBD5E1), width: 1.1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Color(0xFF3B62F6), width: 1.6),
        ),
      ),
    );
  }

  Widget _roleChip(String value, String label, IconData icon) {
    final selected = _role == value;
    final color = value == 'admin'
        ? const Color(0xFF7C3AED)
        : const Color(0xFF2563EB);
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _role = value),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? color.withOpacity(0.1) : Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? color : const Color(0xFFE2E8F0),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? color : const Color(0xFF64748B),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                  color: selected ? color : const Color(0xFF475569),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// User Card
// ═══════════════════════════════════════════════════════════════════════════════

class _UserCard extends StatelessWidget {
  final String uid;
  final String initials;
  final String username;
  final String email;
  final String role;
  final Timestamp? createdAt;
  final FirebaseFirestore db;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _UserCard({
    required this.uid,
    required this.initials,
    required this.username,
    required this.email,
    required this.role,
    required this.createdAt,
    required this.db,
    required this.onEdit,
    required this.onDelete,
  });

  String _formatDate(Timestamp? ts) {
    if (ts == null) return 'Unknown';
    final dt = ts.toDate();
    return '${dt.day}/${dt.month}/${dt.year}';
  }

  Color _roleColor(String r, BuildContext context) => r == 'admin'
      ? (adminIsDark(context)
            ? const Color(0xFFC4B5FD)
            : const Color(0xFF7C3AED))
      : (adminIsDark(context)
            ? const Color(0xFF93C5FD)
            : const Color(0xFF2563EB));
  Color _roleBg(String r, BuildContext context) => adminIsDark(context)
      ? (r == 'admin' ? const Color(0xFF30254B) : const Color(0xFF1D3049))
      : (r == 'admin' ? const Color(0xFFF3E8FF) : const Color(0xFFEFF6FF));

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: adminCardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: const Color(0xFF3B62F6).withOpacity(0.12),
                child: Text(
                  initials,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF3B62F6),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      username,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: adminPrimaryTextColor(context),
                      ),
                    ),
                    Text(
                      email,
                      style: TextStyle(
                        fontSize: 12,
                        color: adminSecondaryTextColor(context),
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: _roleBg(role, context),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  role == 'admin' ? 'Admin' : 'User',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: _roleColor(role, context),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Divider(height: 1, color: adminBorderColor(context)),
          const SizedBox(height: 10),
          _infoRow(context, Icons.badge_outlined, 'UID: $uid'),
          const SizedBox(height: 6),
          _infoRow(
            context,
            Icons.calendar_today_outlined,
            'Joined: ${_formatDate(createdAt)}',
          ),
          const SizedBox(height: 6),

          // Tracker count
          StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
            stream: _assignedTrackersStream(FirebaseFirestore.instance, uid),
            builder: (context, snap) {
              final docs = snap.data ?? [];
              final count = docs.length;
              final names = docs
                  .map((doc) => doc.data()['device_name'] ?? doc.id)
                  .join(', ');
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _infoRow(
                    context,
                    Icons.sensors,
                    '$count tracker${count == 1 ? '' : 's'} assigned',
                  ),
                  if (names.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 20, top: 2),
                      child: Text(
                        names,
                        style: TextStyle(
                          fontSize: 11,
                          color: adminSecondaryTextColor(context),
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 14),

          Row(
            children: [
              Expanded(
                child: _btn(
                  context,
                  Icons.edit_outlined,
                  'Edit',
                  adminPrimaryTextColor(context),
                  adminBorderColor(context),
                  onEdit,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _btn(
                  context,
                  Icons.delete_outline,
                  'Delete',
                  const Color(0xFFEF4444),
                  const Color(0xFFFECACA),
                  onDelete,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _infoRow(BuildContext context, IconData icon, String text) => Row(
    children: [
      Icon(icon, size: 14, color: adminSecondaryTextColor(context)),
      const SizedBox(width: 6),
      Expanded(
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12,
            color: adminSecondaryTextColor(context),
          ),
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ],
  );

  Widget _btn(
    BuildContext context,
    IconData icon,
    String label,
    Color textColor,
    Color borderColor,
    VoidCallback onTap,
  ) {
    return Container(
      height: 38,
      decoration: BoxDecoration(
        color: adminCardColor(context),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: textColor, size: 16),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: textColor,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// Edit User Modal
// ═══════════════════════════════════════════════════════════════════════════════

class _EditUserModal extends StatefulWidget {
  final String uid;
  final String currentUsername;
  final String currentEmail;
  final String currentRole;
  final FirebaseFirestore db;
  final Future<void> Function({
    required String username,
    required String email,
    required String role,
  })
  onSave;

  const _EditUserModal({
    required this.uid,
    required this.currentUsername,
    required this.currentEmail,
    required this.currentRole,
    required this.db,
    required this.onSave,
  });

  @override
  State<_EditUserModal> createState() => _EditUserModalState();
}

class _EditUserModalState extends State<_EditUserModal> {
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _emailCtrl;
  late String _role;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _usernameCtrl = TextEditingController(text: widget.currentUsername);
    _emailCtrl = TextEditingController(text: widget.currentEmail);
    _role = widget.currentRole;
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleSave() async {
    final username = _usernameCtrl.text.trim();
    final email = _emailCtrl.text.trim();

    // Validation regexes
    final emailRegex = RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$');
    final usernameRegex = RegExp(r'^[a-zA-Z0-9]+$'); // Strict alphanumeric

    // Username validation
    if (username.isEmpty) {
      setState(() => _error = 'Username cannot be empty.');
      return;
    }
    if (username.length < 3) {
      setState(() => _error = 'Username must be at least 3 characters.');
      return;
    }
    if (username.length > 30) {
      setState(() => _error = 'Username cannot exceed 30 characters.');
      return;
    }
    if (!usernameRegex.hasMatch(username)) {
      setState(
        () => _error =
            'Username can only contain letters and numbers; no spaces.',
      );
      return;
    }

    // Email validation
    if (email.isEmpty) {
      setState(() => _error = 'Email cannot be empty.');
      return;
    }
    if (!emailRegex.hasMatch(email)) {
      setState(() => _error = 'Please enter a valid email address.');
      return;
    }

    // Role validation
    if (_role != 'user' && _role != 'admin') {
      setState(() => _error = 'Invalid role selected.');
      return;
    }

    // Check if nothing was modified
    if (username == widget.currentUsername &&
        email == widget.currentEmail &&
        _role == widget.currentRole) {
      Navigator.pop(context);
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      await widget.onSave(username: username, email: email, role: _role);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _unassignTracker(String deviceId) async {
    final ref = widget.db.collection('devices').doc(deviceId);
    await widget.db.runTransaction((transaction) async {
      final snapshot = await transaction.get(ref);
      if (!snapshot.exists) return;
      final ownerIds = TrackerInfo.ownerIdsFrom(snapshot.data()!)
        ..remove(widget.uid);
      transaction.update(ref, {
        'owner_ids': ownerIds,
        'owner_id': ownerIds.isEmpty ? '' : ownerIds.first,
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: adminCardColor(context),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Edit User',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: adminPrimaryTextColor(context),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'UID: ${widget.uid}',
                style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
              ),
              const SizedBox(height: 20),

              _label('Username'),
              _field(_usernameCtrl, 'Enter username'),
              const SizedBox(height: 14),

              _label('Email'),
              _field(
                _emailCtrl,
                'user@example.com',
                keyboardType: TextInputType.emailAddress,
              ),
              const SizedBox(height: 14),

              _label('Role'),
              const SizedBox(height: 8),
              Row(
                children: [
                  _roleChip('user', 'User', Icons.person_outline),
                  const SizedBox(width: 10),
                  _roleChip(
                    'admin',
                    'Admin',
                    Icons.admin_panel_settings_outlined,
                  ),
                ],
              ),
              const SizedBox(height: 16),

              _label('Assigned Trackers'),
              const SizedBox(height: 8),
              StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
                stream: _assignedTrackersStream(widget.db, widget.uid),
                builder: (context, snap) {
                  final docs = snap.data ?? [];
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (docs.isEmpty) {
                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: const Row(
                        children: [
                          Icon(
                            Icons.sensors_off,
                            size: 16,
                            color: Color(0xFF94A3B8),
                          ),
                          SizedBox(width: 8),
                          Text(
                            'No trackers assigned',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFF94A3B8),
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  return Column(
                    children: docs.map((doc) {
                      final data = doc.data();
                      final name = (data['device_name'] ?? doc.id) as String;
                      final loc = (data['location'] ?? '') as String;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.sensors,
                              size: 16,
                              color: Color(0xFF3B62F6),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    name,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF0F172A),
                                    ),
                                  ),
                                  if (loc.isNotEmpty)
                                    Text(
                                      loc,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        color: Color(0xFF94A3B8),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            GestureDetector(
                              onTap: () => _unassignTracker(doc.id),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFEF2F2),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Text(
                                  'Unassign',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFFEF4444),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  );
                },
              ),

              if (_error != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: Color(0xFFEF4444),
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _error!,
                          style: const TextStyle(
                            color: Color(0xFFEF4444),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: OutlinedButton(
                        onPressed: _saving
                            ? null
                            : () => Navigator.pop(context),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: Color(0xFFCBD5E1)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text(
                          'Cancel',
                          style: TextStyle(
                            color: Colors.black,
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: ElevatedButton(
                        onPressed: _saving ? null : _handleSave,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF3B62F6),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text(
                                'Save Changes',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                      ),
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

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: Color(0xFF334155),
      ),
    ),
  );

  Widget _field(
    TextEditingController ctrl,
    String hint, {
    TextInputType keyboardType = TextInputType.text,
  }) {
    return TextField(
      controller: ctrl,
      keyboardType: keyboardType,
      decoration: InputDecoration(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
        hintText: hint,
        hintStyle: const TextStyle(color: Color(0xFF94A3B8)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFF3B62F6)),
        ),
      ),
    );
  }

  Widget _roleChip(String value, String label, IconData icon) {
    final selected = _role == value;
    final color = value == 'admin'
        ? const Color(0xFF7C3AED)
        : const Color(0xFF2563EB);
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _role = value),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? color.withOpacity(0.1) : Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? color : const Color(0xFFE2E8F0),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? color : const Color(0xFF64748B),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                  color: selected ? color : const Color(0xFF475569),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
