import 'package:flutter/material.dart';
import 'package:pollutracker_app/main.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

class Register extends StatefulWidget {
  @override
  _RegisterState createState() => _RegisterState();
}

class _RegisterState extends State<Register> {
  // Controllers for getting user input
  final TextEditingController usernameField = TextEditingController();
  final TextEditingController emailField = TextEditingController();
  final TextEditingController passwordField = TextEditingController();
  final TextEditingController confirmPasswordField = TextEditingController();

  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;

  // Helper method to show quick feedback messages
  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  // Firebase registration logic
  Future<void> _register() async {
final username = usernameField.text.trim();
    final email = emailField.text.trim();
    final password = passwordField.text.trim();
    final confirmPassword = confirmPasswordField.text.trim();

    // Regex patterns
    final emailRegex = RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$');
    final usernameRegex = RegExp(r'^[a-zA-Z0-9]+$');
    final strongPasswordRegex = RegExp(
        r'^(?=.*[A-Z])(?=.*[a-z])(?=.*\d)(?=.*[@$!%*?&])[A-Za-z\d@$!%*?&]{8,}$');

    // Username validations
    if (username.isEmpty) {
      _showSnackBar('Username cannot be empty.');
      return;
    }
    if (username.length < 3) {
      _showSnackBar('Username must be at least 3 characters.');
      return;
    }
    if (username.length > 30) {
      _showSnackBar('Username cannot exceed 30 characters.');
      return;
    }
    if (!usernameRegex.hasMatch(username)) {
      _showSnackBar('Username can only contain letters and numbers; no spaces.');
      return;
    }

    // Email validations
    if (email.isEmpty) {
      _showSnackBar('Email cannot be empty.');
      return;
    }
    if (!emailRegex.hasMatch(email)) {
      _showSnackBar('Please enter a valid email address.');
      return;
    }

    // Password validations
    if (password.isEmpty) {
      _showSnackBar('Password cannot be empty.');
      return;
    }
    if (password.length < 6) {
      _showSnackBar('Password must be at least 6 characters.');
      return;
    }
    if (!strongPasswordRegex.hasMatch(password)) {
      _showSnackBar(
          'Password must include uppercase, lowercase, number, and special character.');
      return;
    }

    // Confirm Password validations
    if (confirmPassword.isEmpty) {
      _showSnackBar('Please confirm your password.');
      return;
    }
    if (password != confirmPassword) {
      _showSnackBar('Passwords do not match.');
      return;
    }

    setState(() {
      _isLoading = true;
    });

try {
      // Creating authentication profile
      UserCredential userCredential =
          await FirebaseAuth.instance.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );

      // Sending verification link
      await userCredential.user!.sendEmailVerification();

      // Saving additional user info to Firestore
await FirebaseFirestore.instance
          .collection('users')
          .doc(userCredential.user!.uid)
          .set({
        'username': username,
        'email': email,
        'createdAt': FieldValue.serverTimestamp(),
        'role': 'user',
      });

      // Set the notice BEFORE signing out so AuthGate displays it on LoginScreen
      authNoticeNotifier.value =
          'Verification link sent to $email. Please verify your email before logging in.';

      // Signing out triggers AuthGate to return to LoginScreen
      await FirebaseAuth.instance.signOut();

      if (mounted && Navigator.canPop(context)) {
        Navigator.pop(context);
      }
    } on FirebaseAuthException catch (e) {
      String message;
      if (e.code == 'weak-password') {
        message = 'The password is too weak.';
      } else if (e.code == 'email-already-in-use') {
        message = 'Email already exists.';
      } else {
        message = 'Registration failed: ${e.message}';
      }
      _showSnackBar(message);
    } catch (e) {
      _showSnackBar('Error: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xFFE2EFFF),
              Color(0xFFF6FAFF),
              Color(0xFFE2EFFF),
            ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 32.0, vertical: 12.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const SizedBox(height: 16),
                  
                  // App Circle Icon / Logo
                  Image.asset(
                    'assets/Aether_logo_v1.png',
                    height: 90.0, 
                    fit: BoxFit.contain,
                  ),
                  const SizedBox(height: 12),
                  
                  
                  const Text(
                    "AETHER",
                    style: TextStyle(
                      fontSize: 24, 
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                      color: Color(0xFF1E293B),
                    ),
                  ),
                  const SizedBox(height: 3),
                  
                  // Project Description
                  const Text(
                    "Air Quality Monitoring System",
                    style: TextStyle(
                      fontSize: 11, 
                      color: Color(0xFF64748B),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Main Card Container
                  SizedBox(
                    width: 340,
                    child: Card(
                      color: Colors.white,
                      elevation: 4,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16.0),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 22.0, vertical: 24.0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Register Title Header
                            const Text(
                              "Register",
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                color: Color(0xFF1E293B),
                              ),
                            ),
                            const SizedBox(height: 16),

                            // Username Field Label
                            const Text(
                              "Username",
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF475569),
                              ),
                            ),
                            const SizedBox(height: 4),
                            // Username Input Box
                            TextField(
                              controller: usernameField,
                              style: const TextStyle(fontSize: 13),
                              decoration: InputDecoration(
                                hintText: 'Enter username',
                                hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                                prefixIcon: const Icon(Icons.person_outline, color: Color(0xFF94A3B8), size: 18),
                                filled: true,
                                fillColor: Colors.white,
                                contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0xFFCBD5E1), width: 1.1),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0xFF2B52F3), width: 1.6),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),

                            // Email Field Label
                            const Text(
                              "Email Address",
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF475569),
                              ),
                            ),
                            const SizedBox(height: 4),
                            // Email Input Box
                            TextField(
                              controller: emailField,
                              keyboardType: TextInputType.emailAddress,
                              style: const TextStyle(fontSize: 13),
                              decoration: InputDecoration(
                                hintText: 'Enter email',
                                hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                                prefixIcon: const Icon(Icons.email_outlined, color: Color(0xFF94A3B8), size: 18),
                                filled: true,
                                fillColor: Colors.white,
                                contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0xFFCBD5E1), width: 1.1),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0xFF2B52F3), width: 1.6),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),

                            // Password Field Label
                            const Text(
                              "Password",
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF475569),
                              ),
                            ),
                            const SizedBox(height: 4),
                            // Password Input Box
                            TextField(
                              controller: passwordField,
                              obscureText: _obscurePassword,
                              style: const TextStyle(fontSize: 13),
                              decoration: InputDecoration(
                                hintText: 'Enter password',
                                hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                                prefixIcon: const Icon(Icons.lock_outline, color: Color(0xFF94A3B8), size: 18),
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                    color: const Color(0xFF94A3B8),
                                    size: 18,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _obscurePassword = !_obscurePassword;
                                    });
                                  },
                                ),
                                filled: true,
                                fillColor: Colors.white,
                                contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0xFFCBD5E1), width: 1.1),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0xFF2B52F3), width: 1.6),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),

                            // Confirm Password Field Label
                            const Text(
                              "Confirm Password",
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF475569),
                              ),
                            ),
                            const SizedBox(height: 4),
                            // Confirm Password Input Box
                            TextField(
                              controller: confirmPasswordField,
                              obscureText: _obscureConfirmPassword,
                              style: const TextStyle(fontSize: 13),
                              decoration: InputDecoration(
                                hintText: 'Confirm password',
                                hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                                prefixIcon: const Icon(Icons.lock_outline, color: Color(0xFF94A3B8), size: 18),
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscureConfirmPassword ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                    color: const Color(0xFF94A3B8),
                                    size: 18,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _obscureConfirmPassword = !_obscureConfirmPassword;
                                    });
                                  },
                                ),
                                filled: true,
                                fillColor: Colors.white,
                                contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0xFFCBD5E1), width: 1.1),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0xFF2B52F3), width: 1.6),
                                ),
                              ),
                            ),
                            const SizedBox(height: 18),

                            // Register Button
                            SizedBox(
                              width: double.infinity,
                              height: 42,
                              child: ElevatedButton(
                                onPressed: _isLoading ? null : () {
                                  _register();
                                },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF2B52F3),
                                  foregroundColor: Colors.white,
                                  elevation: 1,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                ),
                                child: _isLoading
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                      )
                                    : const Text(
                                        "Register",
                                        style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 14,
                                        ),
                                      ),
                              ),
                            ),
                            const SizedBox(height: 16),

                            // Back to Login link
                            Center(
                              child: GestureDetector(
                                onTap: () {
                                  Navigator.pop(context); // Go back to Login
                                },
                                child: RichText(
                                  text: const TextSpan(
                                    text: "Already have an account? ",
                                    style: TextStyle(color: Color(0xFF64748B), fontSize: 12),
                                    children: [
                                      TextSpan(
                                        text: "Log In",
                                        style: TextStyle(
                                          color: Color(0xFF2B52F3),
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  
                  const SizedBox(height: 28),
                  
                  // Footer Project Credits
                  const Text(
                    "Home Medix Physical Therapy, Caregiving & Nursing Services",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 9,
                      color: Color(0xFF64748B),
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}