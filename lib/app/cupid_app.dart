import 'package:flutter/material.dart';

import '../addons/addon_loader.dart';
import '../config/app_config.dart';
import '../core/auth/auth_controller.dart';
import '../features/chat/conversation_shell_screen.dart';
import '../features/setup/lost_identity_screen.dart';
import '../features/setup/waiting_for_partner_screen.dart';
import '../features/setup/welcome_screen.dart';
import '../theme/cupid_theme.dart';

/// Shared entrypoint invoked by both the public `lib/main.dart` and any local
/// gitignored `lib/private_addons/main_private.dart`.
Future<void> runCupidApp({bool skipDefaultAddonLoader = false}) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!skipDefaultAddonLoader) {
    await loadConfiguredAddons();
  }
  final auth = AuthController();
  await auth.initialize();
  runApp(CupidApp(auth: auth));
}

class CupidApp extends StatelessWidget {
  const CupidApp({super.key, required this.auth});

  final AuthController auth;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: CupidTheme.light(),
      darkTheme: CupidTheme.dark(),
      themeMode: ThemeMode.system,
      home: ListenableBuilder(
        listenable: auth,
        builder: (context, _) {
          switch (auth.bootState) {
            case AppBootState.loading:
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            case AppBootState.lostIdentity:
              return LostIdentityScreen(auth: auth);
            case AppBootState.awaitingPartner:
              final session = auth.session;
              return WaitingForPartnerScreen(
                auth: auth,
                invitationCode: session?.pendingInvitationCode ?? '',
                expiresAt: session?.pendingInvitationExpiresAt ?? DateTime.now().toUtc(),
              );
            case AppBootState.paired:
              return ConversationShellScreen(auth: auth);
            case AppBootState.unpaired:
              return WelcomeScreen(auth: auth);
          }
        },
      ),
    );
  }
}
