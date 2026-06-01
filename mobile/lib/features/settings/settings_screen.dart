import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/config/env.dart';
import 'goals_screen.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authStateProvider);
    final keyPreview = auth.apiKey != null && auth.apiKey!.length > 8
        ? '${auth.apiKey!.substring(0, 8)}…'
        : 'Not set';

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          ListTile(
            title: const Text('Server URL'),
            subtitle: Text(auth.baseUrl),
          ),
          ListTile(
            title: const Text('API key'),
            subtitle: Text(keyPreview),
          ),
          ListTile(
            leading: const Icon(Icons.flag_outlined),
            title: const Text('Goals'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const GoalsScreen()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.link),
            title: const Text('Reconnect server'),
            onTap: () => context.go('/onboarding'),
          ),
          ListTile(
            leading: Icon(Icons.logout, color: Theme.of(context).colorScheme.error),
            title: const Text('Disconnect'),
            onTap: () async {
              final confirm = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Disconnect?'),
                  content: const Text('This removes your API key from this device.'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Disconnect'),
                    ),
                  ],
                ),
              );
              if (confirm == true) {
                await ref.read(authStateProvider.notifier).disconnect();
                if (context.mounted) context.go('/onboarding');
              }
            },
          ),
          const Divider(),
          const ListTile(
            title: Text('About'),
            subtitle: Text('Diet Tracker · Android\nDefault dev URL: $kDefaultApiBaseUrl'),
          ),
        ],
      ),
    );
  }
}
