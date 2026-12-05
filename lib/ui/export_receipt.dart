import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

void showExportReceipt(BuildContext context, Uri destination, String message) {
  final location = destination.scheme == 'file'
      ? destination.toFilePath()
      : destination.toString();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      duration: const Duration(seconds: 12),
      content: Text(message),
      action: SnackBarAction(
        label: 'Show location',
        onPressed: () {
          if (!context.mounted) return;
          showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Your exported file'),
              content: SizedBox(
                width: 480,
                child: SingleChildScrollView(child: SelectableText(location)),
              ),
              actions: [
                TextButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: location));
                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                  },
                  child: const Text('Copy location'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Done'),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}
