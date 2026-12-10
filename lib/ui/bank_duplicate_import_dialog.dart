import 'package:material_ui/material_ui.dart';

import '../domain/bank_connection_review.dart';
import 'ui_components.dart';

/// This is a review of possible name matches, never an automatic account merge.
class BankDuplicateImportDialog extends StatelessWidget {
  const BankDuplicateImportDialog({
    super.key,
    required this.selectedNames,
    required this.matches,
  });
  final List<String> selectedNames;
  final List<BankStoredConnection> matches;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Are these separate bank accounts?'),
    content: SizedBox(
      width: 540,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'These names resemble accounts already saved in Lantern. '
              'Importing the same real account again would count its balance twice.',
              style: TextStyle(height: 1.5),
            ),
            const SizedBox(height: 16),
            const Text(
              'Selected for this import',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            for (final name in selectedNames)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(name),
              ),
            const SizedBox(height: 16),
            const Text(
              'Possible saved matches',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            for (var index = 0; index < matches.length; index++)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      matches[index].institution +
                          ' - saved connection ' +
                          (index + 1).toString(),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      matches[index].enabled
                          ? 'Sync enabled'
                          : 'Saved offline history',
                      style: const TextStyle(color: muted, fontSize: 12),
                    ),
                    for (final account in matches[index].accounts)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(account.name),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 16),
            const Text(
              'If this reconnects the same accounts, go back and use Manage bank '
              'connections to review a replacement. Continue only if these are '
              'different real accounts that should both remain in your totals.',
              style: TextStyle(height: 1.5),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        key: const ValueKey('bank-duplicate-back'),
        autofocus: true,
        onPressed: () => Navigator.pop(context, false),
        child: const Text('Go back'),
      ),
      FilledButton(
        key: const ValueKey('bank-duplicate-separate'),
        onPressed: () => Navigator.pop(context, true),
        child: const Text('These are separate accounts'),
      ),
    ],
  );
}
