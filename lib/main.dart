import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'backend/firebase/firebase_backend.dart';
import 'backend/memory/memory_backend.dart';
import 'backend/ports.dart';
import 'firebase_options.dart';
import 'screens/room_screen.dart';
import 'services/auth_service.dart';
import 'services/webrtc_service.dart';
import 'theme/app_theme.dart';
import 'widgets/chordchat_logo.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // In Flutter Web, we try initializing Firebase. If configurations are missing, it falls back gracefully to Mock mode.
  // Note: Standard firebase_core packages throw exceptions if project setup hasn't been done.
  // We wrap this in a try-catch to enable instant local developer testing.
  //
  // Every provider sits behind the ports in lib/backend/ports.dart. This is the
  // only place that picks the adapters: Firebase, or in-memory for mock mode.
  Backend? backend;

  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    backend = firebaseBackend(FirebaseAuth.instance, FirebaseFirestore.instance);
  } catch (e) {
    debugPrint("Firebase could not be initialized: $e. Falling back to Mock mode.");
  }

  runApp(
    MultiProvider(
      providers: [
        // Mock mode keeps the screens' own sample data; the in-memory backend
        // is only there so the screens always have one to read.
        Provider<Backend>.value(value: backend ?? memoryBackend()),
        ChangeNotifierProvider(
          create: (_) => AuthService(
            identity: backend?.identity,
            users: backend?.users,
          ),
        ),
        ChangeNotifierProvider(
          create: (_) => WebRTCService(),
        ),
      ],
      child: const MyApp(),
    ),
  );
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ChordChat',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: const MainGate(),
    );
  }
}

class MainGate extends StatelessWidget {
  const MainGate({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthService>(context);
    if (auth.isAuthenticated) {
      return const RoomScreen();
    }
    return const LoginScreen();
  }
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _nameController = TextEditingController();
  bool _isSignUp = false;
  bool _showPassword = false;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _submit(AuthService auth) async {
    if (auth.isLoading) return;
    final success = await auth.signIn(
      _emailController.text.trim(),
      _passwordController.text.trim(),
      displayName: _isSignUp ? _nameController.text.trim() : null,
    );
    if (!success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(auth.lastError ?? "Couldn't sign you in. Try again.")),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthService>(context);

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -0.6),
            radius: 1.1,
            colors: [AppColors.surface, AppColors.background],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: AutofillGroup(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Center(child: ChordChatWordmark(markSize: 56, fontSize: 26)),
                    const SizedBox(height: 12),
                    const Text(
                      "Live guitar lessons that sound like you're in the room.",
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 15, height: 1.4),
                    ),
                    const SizedBox(height: 32),
                    Container(
                      padding: const EdgeInsets.all(28),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: AppColors.outline),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.4),
                            blurRadius: 40,
                            offset: const Offset(0, 16),
                          )
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _isSignUp ? "Create your account" : "Sign in",
                                  style: const TextStyle(
                                    color: AppColors.textPrimary,
                                    fontFamily: AppFonts.display,
                                    fontSize: 22,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              // Only shown when Firebase isn't configured, so
                              // developers know accounts are local-only.
                              if (auth.isMockMode)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: AppColors.warning.withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: AppColors.warning.withOpacity(0.4)),
                                  ),
                                  child: const Text(
                                    "Offline demo",
                                    style: TextStyle(
                                      color: AppColors.warningText,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 24),
                          if (_isSignUp) ...[
                            TextField(
                              controller: _nameController,
                              autofillHints: const [AutofillHints.name],
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(
                                labelText: "Your name",
                                prefixIcon: Icon(Icons.person_outline),
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],
                          TextField(
                            controller: _emailController,
                            keyboardType: TextInputType.emailAddress,
                            autofillHints: const [AutofillHints.email],
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: "Email",
                              prefixIcon: Icon(Icons.mail_outline),
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _passwordController,
                            obscureText: !_showPassword,
                            autofillHints: [
                              _isSignUp ? AutofillHints.newPassword : AutofillHints.password
                            ],
                            onSubmitted: (_) => _submit(auth),
                            decoration: InputDecoration(
                              labelText: "Password",
                              prefixIcon: const Icon(Icons.lock_outline),
                              suffixIcon: IconButton(
                                tooltip: _showPassword ? "Hide password" : "Show password",
                                icon: Icon(_showPassword
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined),
                                onPressed: () => setState(() => _showPassword = !_showPassword),
                              ),
                            ),
                          ),
                          const SizedBox(height: 24),
                          SizedBox(
                            height: 50,
                            child: ElevatedButton(
                              onPressed: auth.isLoading ? null : () => _submit(auth),
                              child: auth.isLoading
                                  ? const SizedBox(
                                      width: 22,
                                      height: 22,
                                      child: CircularProgressIndicator(
                                          color: AppColors.onPrimary, strokeWidth: 2.5),
                                    )
                                  : Text(_isSignUp ? "Create account" : "Sign in"),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          _isSignUp ? "Already have an account?" : "New to ChordChat?",
                          style: const TextStyle(color: AppColors.textSecondary, fontSize: 14),
                        ),
                        TextButton(
                          onPressed: () => setState(() => _isSignUp = !_isSignUp),
                          child: Text(
                            _isSignUp ? "Sign in" : "Create an account",
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
