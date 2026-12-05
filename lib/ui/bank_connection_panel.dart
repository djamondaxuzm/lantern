import 'package:material_ui/material_ui.dart';

import '../domain/models.dart';
import 'ui_components.dart';

/// Displays connection state without accepting any credentials.
class BankConnectionPanel extends StatelessWidget {
  const BankConnectionPanel({
    super.key,
    required this.isDemo,
    required this.encrypted,
    required this.configured,
    required this.linked,
    required this.pendingConnection,
    required this.syncing,
    required this.now,
    required this.onConfigure,
    required this.onBegin,
    required this.onComplete,
    required this.onSync,
    required this.onDisconnect,
    required this.onCancelPending,
    required this.onUsePersonal,
    this.onReconnect,
    this.backendAddress,
    this.environment,
    this.lastSuccess,
    this.error,
    this.warnings = const [],
    this.busy = false,
  });

  final bool isDemo,
      encrypted,
      configured,
      linked,
      pendingConnection,
      syncing,
      busy;
  final DateTime now;
  final DateTime? lastSuccess;
  final String? backendAddress, error;
  final String? environment;
  final List<String> warnings;
  final VoidCallback? onReconnect;
  final VoidCallback onConfigure,
      onBegin,
      onComplete,
      onSync,
      onDisconnect,
      onCancelPending,
      onUsePersonal;

  @override
  Widget build(BuildContext context) {
    final unavailable = busy || syncing;
    final stale =
        lastSuccess != null &&
        now.difference(lastSuccess!) > const Duration(hours: 48);
    final status = isDemo
        ? 'Sample workspace · No real banks connected'
        : syncing
        ? 'Updating saved bank data…'
        : linked && lastSuccess != null
        ? 'Bank imports active${stale ? ' · Data may be out of date' : ''}'
        : linked
        ? 'Connection saved · Waiting for a complete import'
        : pendingConnection
        ? 'Authorization in progress · Finish setup'
        : configured
        ? 'Private service configured · No active bank connection'
        : 'Not configured';
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionTitle('Bank sync', subtitle: status),
          const SizedBox(height: 18),
          if (!isDemo && environment == 'sandbox') ...[
            const BankAlert(
              message: 'PLAID SANDBOX · This separate test database contains simulated bank activity. Your personal database is preserved separately.',
            ),
            const SizedBox(height: 16),
          ],
          if (isDemo) ...[
            Text(
              environment == 'sandbox'
                  ? 'Open your separate Sandbox workspace to try simulated bank imports. Sample records and personal records stay in their own databases.'
                  : 'Switch to your personal workspace to configure bank imports. Sample accounts are never connected to a real institution.',
              style: const TextStyle(color: muted, height: 1.6),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: unavailable ? null : onUsePersonal,
              icon: const Icon(Icons.person_outline),
              label: Text(
                environment == 'sandbox'
                    ? 'Open Sandbox workspace'
                    : 'Use my own data',
              ),
            ),
          ] else if (!encrypted) ...[
            const Text(
              'Bank imports require encrypted storage on this device. Finish unlocking or setting up secure storage before connecting.',
              style: TextStyle(color: muted, height: 1.6),
            ),
          ] else ...[
            if (!configured) ...[
              const Text(
                'Connect this app to your private Plaid service, then authorize a bank in Plaid’s secure browser flow. Lantern never asks for your bank password or your Plaid developer secret.',
                style: TextStyle(color: muted, height: 1.6),
              ),
              const SizedBox(height: 12),
              const Text(
                'This needs a deployed private backend. Plaid Trial access depends on eligibility and connection limits; it is not a promise of unlimited free bank access. Manual accounts work without a provider.',
                style: TextStyle(color: muted, fontSize: 12, height: 1.6),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: unavailable ? null : onConfigure,
                icon: const Icon(Icons.settings_ethernet, size: 18),
                label: const Text('Set up bank sync'),
              ),
            ] else ...[
              if (backendAddress != null) ...[
                Text(
                  'Private service: $backendAddress',
                  style: const TextStyle(
                    color: muted,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (linked) ...[
                Text(
                  lastSuccess == null
                      ? 'At least one bank connection has not completed a successful import yet.'
                      : 'Oldest bank import: ${formatSyncTime(lastSuccess!)}',
                  style: const TextStyle(
                    color: ink,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 9),
                const Text(
                  'Checks for updates when you open or return to the app and about every 15 minutes while it stays open, subject to sync limits. Bank data can be delayed; this is not a live balance feed. Each account shows when its balance was retrieved, which can differ from the bank’s own update time.',
                  style: TextStyle(color: muted, height: 1.6, fontSize: 13),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (!pendingConnection && onReconnect != null)
                      OutlinedButton(
                        onPressed: unavailable ? null : onReconnect,
                        child: const Text('Repair bank access'),
                      ),
                    FilledButton.icon(
                      onPressed: unavailable ? null : onSync,
                      icon: syncing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sync, size: 18),
                      label: Text(syncing ? 'Syncing…' : 'Refresh banks'),
                    ),
                    if (!pendingConnection)
                      OutlinedButton(
                        onPressed: unavailable ? null : onBegin,
                        child: const Text('Connect another bank'),
                      ),
                    TextButton(
                      onPressed: unavailable ? null : onDisconnect,
                      child: const Text('Disconnect all banks'),
                    ),
                  ],
                ),
              ] else if (!pendingConnection) ...[
                const Text(
                  'Your service is ready. The next step opens your browser to authorize a bank with Plaid. Come back here afterward to choose the accounts to import.',
                  style: TextStyle(color: muted, height: 1.6),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: unavailable ? null : onBegin,
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Connect a bank'),
                ),
              ],
              if (pendingConnection) ...[
                const SizedBox(height: 16),
                const Text(
                  'Finish the bank’s steps in your browser, or recover a previously authorized connection. Account selection and import still need your confirmation. Cancelling setup does not revoke bank authorization.',
                  style: TextStyle(color: muted, height: 1.6),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: unavailable ? null : onComplete,
                      child: const Text('Complete connection'),
                    ),
                    TextButton(
                      onPressed: unavailable ? null : onCancelPending,
                      child: const Text('Cancel setup'),
                    ),
                    if (!linked)
                      TextButton(
                        onPressed: unavailable ? null : onDisconnect,
                        child: const Text('Disconnect all banks'),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              TextButton(
                onPressed: unavailable ? null : onConfigure,
                child: const Text(
                  'Private service settings',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
            if (error != null) ...[
              const SizedBox(height: 16),
              BankAlert(message: error!, error: true),
            ],
            if (warnings.isNotEmpty) ...[
              const SizedBox(height: 14),
              for (final warning in warnings)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: BankAlert(message: warning),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

class BankAlert extends StatelessWidget {
  const BankAlert({super.key, required this.message, this.error = false});
  final String message;
  final bool error;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(
      color: error ? const Color(0xFFFFEDE9) : const Color(0xFFFAF3E4),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          error ? Icons.error_outline : Icons.info_outline,
          size: 18,
          color: error ? const Color(0xFF9D3028) : orange,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            message,
            style: const TextStyle(color: ink, height: 1.5, fontSize: 12),
          ),
        ),
      ],
    ),
  );
}

String formatSyncTime(DateTime value) {
  final local = value.toLocal();
  final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
  return '${formatDate(local)} at $hour:${local.minute.toString().padLeft(2, '0')} ${local.hour >= 12 ? 'PM' : 'AM'}';
}
