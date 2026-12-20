import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:QUIK/auth/auth_wrapper.dart';
import 'package:QUIK/config/firebase_options.dart';
import 'package:QUIK/core/theme/app_theme.dart';
import 'package:QUIK/core/theme/theme_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Future.wait(<Future<void>>[
    Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform),
    QuikThemeController.instance.initialize(),
  ]);

  final useLocalEmulators =
      const bool.fromEnvironment('USE_FIREBASE_EMULATORS') ||
      (kIsWeb &&
          (Uri.base.host == 'localhost' || Uri.base.host == '127.0.0.1'));
  if (useLocalEmulators) {
    await FirebaseAuth.instance.useAuthEmulator('127.0.0.1', 9099);
    FirebaseFirestore.instance.useFirestoreEmulator('127.0.0.1', 8085);
    FirebaseFunctions.instance.useFunctionsEmulator('127.0.0.1', 5001);
    await FirebaseStorage.instance.useStorageEmulator('127.0.0.1', 9199);
  }

  runApp(const QuikApp());
}

class QuikApp extends StatelessWidget {
  const QuikApp({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: QuikThemeController.instance,
      builder: (context, _) {
        return MaterialApp(
          title:
              kIsWeb &&
                  (Uri.base.host == 'localhost' || Uri.base.host == '127.0.0.1')
              ? '$kAppName - LOCAL'
              : kAppName,
          debugShowCheckedModeBanner: false,
          theme: buildQuikLightTheme(),
          darkTheme: buildQuikDarkTheme(),
          themeMode: QuikThemeController.instance.themeMode,
          themeAnimationDuration: const Duration(milliseconds: 240),
          themeAnimationCurve: Curves.easeOutCubic,
          home: const AuthWrapper(),
        );
      },
    );
  }
}
