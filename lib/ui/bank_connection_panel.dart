import 'package:material_ui/material_ui.dart';

import '../domain/models.dart';
import 'ui_components.dart';

/// A link available for individual management, without account credentials.
class BankConnectionPanelEntry {
  const BankConnectionPanelEntry({
    required this.id,
    required this.name,
    this.detail,
  });

  final String id, name;
  final String? detail;
}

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
    this.onManage,
    this.connections = const [],
    this.onDisconnectBank,
    this.backendAddress,
    this.managedLocally = false,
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
  final bool managedLocally;
  final DateTime now;
  final DateTime? lastSuccess;
  final String? backendAddress, error;
  final String? environment;
  final List<String> warnings;
  final List<BankConnectionPanelEntry> connections;
  final ValueChanged<String>? onDisconnectBank;
  final VoidCallback? onReconnect, onManage;
  final VoidCallback onConfigure,
      onBegin,
      onComplete,
      onSync,
      onDisconnect,
      onCancelPending,
      onUsePersonal;

  String _connectionLabel(BankConnectionPanelEntry connection) {
    final name = connection.name.trim().isEmpty
        ? 'Bank connection'
        : connection.name.trim();
    final matching = connections
        .where((item) => item.name.trim() == connection.name.trim())
        .toList();
    return matching.length < 2
        ? name
        : '$name · Connection ${matching.indexWhere((item) => item.id == connection.id) + 1}';
  }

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
        ? 'Connector settings saved · No bank connected'
        : 'Bank sync not set up';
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
                'There are three steps to start bank sync. Setting up Lantern’s connector comes first; signing in to your bank comes afterward.',
                style: TextStyle(color: muted, height: 1.6),
              ),
              const SizedBox(height: 16),
              const _BankSetupStep(
                number: '1',
                title: 'Set up the connector once',
                detail: 'Save your own Plaid API credentials in Lantern once. The Windows desktop package starts and configures its local connector for you.',
              ),
              const _BankSetupStep(
                number: '2',
                title: 'Sign in through Plaid and your bank',
                detail: 'Connect a bank opens your browser for authorization. Enter your bank login only in that Plaid or bank flow, never in Lantern’s setup fields.',
              ),
              const _BankSetupStep(
                number: '3',
                title: 'Return and choose your accounts',
                detail: 'Return to Lantern to review and select your accounts. Lantern checks the sign-in automatically; Complete connection is available if you finish later.',
              ),
              const Text(
                'You need your own Plaid account with approved bank access. Availability and charges depend on your provider plan. Manual entries and statement imports work without bank sync.',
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
                  managedLocally
                      ? 'Bank connector: running on this computer'
                      : 'Connector address: $backendAddress',
                  style: const TextStyle(
                    color: muted,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (connections.isNotEmpty && onDisconnectBank != null) ...[
                const Text(
                  'Your bank links',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                for (final connection in connections)
                  Padding(
                    key: ValueKey('quick-bank-${connection.id}'),
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        const Icon(Icons.account_balance_outlined, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_connectionLabel(connection)),
                              if (connection.detail?.isNotEmpty == true)
                                Text(
                                  connection.detail!,
                                  style: const TextStyle(
                                    color: muted,
                                    fontSize: 12,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton.icon(
                          key: ValueKey(
                            'quick-disconnect-bank-${connection.id}',
                          ),
                          onPressed: unavailable
                              ? null
                              : () => onDisconnectBank!(connection.id),
                          icon: const Icon(Icons.link_off, size: 16),
                          label: const Text('Disconnect'),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 8),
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
                  'Lantern checks when you open or return to the app and about every 15 minutes while it stays open, subject to sync limits. Bank data can be delayed; each account shows when its balance was retrieved, which can differ from the bank’s own update time.',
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
                        child: const Text('Repair access / add accounts'),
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
                  'Your connector settings are saved. Choose Connect a bank to open Plaid’s authorization page in your browser. Sign in and approve access there, then return to Lantern to select your accounts. Lantern checks automatically; Complete connection lets you resume later. Your bank login is not entered in Lantern.',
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
                  'Finish the Plaid and bank authorization steps in your browser, then choose Complete connection here. Lantern will retrieve the result and let you choose accounts before importing. If you already finished authorization earlier, this also resumes that setup.',
                  style: TextStyle(color: muted, height: 1.6),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Cancel setup leaves completed bank authorization in place. Disconnect all banks revokes all bank connections, including any you already use.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.5),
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
              if (onManage != null)
                OutlinedButton.icon(
                  onPressed: unavailable ? null : onManage,
                  icon: const Icon(Icons.account_balance_outlined, size: 18),
                  label: const Text('Manage bank connections'),
                ),
              TextButton(
                onPressed: unavailable ? null : onConfigure,
                child: const Text(
                  'Connector settings',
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

class _BankSetupStep extends StatelessWidget {
  const _BankSetupStep({
    required this.number,
    required this.title,
    required this.detail,
  });

  final String number, title, detail;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: canvas,
            shape: BoxShape.circle,
          ),
          child: Text(
            number,
            style: const TextStyle(color: teal, fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(color: ink, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                detail,
                style: const TextStyle(color: muted, height: 1.5, fontSize: 13),
              ),
            ],
          ),
        ),
      ],
    ),
  );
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
