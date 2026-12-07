import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:witrack/core/config/app_env.dart';
import 'package:witrack/data/app_update/app_update_service.dart';

class UpdateRequiredScreen extends ConsumerWidget {
  const UpdateRequiredScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(appUpdateControllerProvider);
    ref.listen(appUpdateControllerProvider, (previous, next) {
      if (previous?.shouldBlock == true && !next.shouldBlock) {
        context.go('/splash');
      }
    });
    final downloadUrl = AppEnv.appDownloadUrl;
    final required = update.requiredVersion ?? 'the latest version';
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.system_update_alt_rounded,
                      size: 52,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(height: 24),
                    Text(
                      'A new version of WorkInsight Tracker is available. '
                      'Your version: ${update.installedVersion}. '
                      'Required version: $required. '
                      'Please install the latest version to continue.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 28),
                    if (downloadUrl != null)
                      FilledButton(
                        onPressed: () => launchUrl(
                          Uri.parse(downloadUrl),
                          mode: LaunchMode.externalApplication,
                        ),
                        child: const Text('Download update'),
                      ),
                    TextButton(
                      onPressed: update.isChecking
                          ? null
                          : () => ref
                                .read(appUpdateControllerProvider.notifier)
                                .checkNow(),
                      child: const Text('Check again'),
                    ),
                    TextButton(
                      onPressed: () {
                        if (Platform.isMacOS || Platform.isWindows) {
                          exit(0);
                        }
                        SystemNavigator.pop();
                      },
                      child: const Text('Quit'),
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
