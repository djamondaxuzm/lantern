import 'package:material_ui/material_ui.dart';

import '../domain/models.dart';

const ink = Color(0xFF192C35);
const muted = Color(0xFF68767A);
const teal = Color(0xFF147D70);
const orange = Color(0xFFB9683B);
const canvas = Color(0xFFF5F6F2);
const line = Color(0xFFE4E8E3);

class Surface extends StatelessWidget {
  const Surface({super.key, required this.child, this.padding = 24});

  final Widget child;
  final double padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.all(padding),
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: line),
      borderRadius: BorderRadius.circular(20),
    ),
    child: child,
  );
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.title, {super.key, this.subtitle, this.action});

  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: ink,
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 5),
              Text(
                subtitle!,
                style: const TextStyle(fontSize: 13, color: muted, height: 1.5),
              ),
            ],
          ],
        ),
      ),
      ?action,
    ],
  );
}

class MetricCard extends StatelessWidget {
  const MetricCard({
    super.key,
    required this.label,
    required this.amountMinor,
    required this.icon,
    required this.caption,
    this.color = teal,
    this.featured = false,
  });

  final String label;
  final int amountMinor;
  final IconData icon;
  final String caption;
  final Color color;
  final bool featured;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(22),
    decoration: BoxDecoration(
      color: featured ? ink : Colors.white,
      border: Border.all(color: featured ? ink : line),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: featured ? Colors.white.withAlpha(195) : muted,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
            Icon(
              icon,
              size: 20,
              color: featured ? const Color(0xFF8DD6C4) : color,
            ),
          ],
        ),
        const SizedBox(height: 22),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            formatMoney(amountMinor),
            style: TextStyle(
              fontSize: 32,
              height: 1.1,
              letterSpacing: -1,
              fontWeight: FontWeight.w700,
              color: featured ? Colors.white : ink,
            ),
          ),
        ),
        const SizedBox(height: 9),
        Text(
          caption,
          style: TextStyle(
            fontSize: 12,
            height: 1.4,
            color: featured ? Colors.white.withAlpha(180) : muted,
          ),
        ),
      ],
    ),
  );
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.title,
    required this.message,
    this.icon = Icons.receipt_long_outlined,
    this.action,
  });

  final String title;
  final String message;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 16),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(15),
              decoration: const BoxDecoration(
                color: canvas,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 28, color: teal),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: const TextStyle(
                fontSize: 18,
                color: ink,
                fontWeight: FontWeight.w700,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: const TextStyle(color: muted, height: 1.6),
              textAlign: TextAlign.center,
            ),
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    ),
  );
}

class EntryTile extends StatelessWidget {
  const EntryTile({
    super.key,
    required this.entry,
    required this.accountName,
    this.onDelete,
    this.onEdit,
    this.onSplit,
    this.onMatch,
    this.compact = false,
  });

  final LedgerEntry entry;
  final String accountName;
  final VoidCallback? onDelete;
  final VoidCallback? onEdit;
  final VoidCallback? onSplit;
  final VoidCallback? onMatch;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final isTransfer = entry.kind == FlowKind.transfer;
    final color = isTransfer
        ? muted
        : entry.amountMinor >= 0
        ? teal
        : ink;
    final icon = isTransfer
        ? Icons.swap_horiz_rounded
        : entry.kind == FlowKind.income
        ? Icons.south_west_rounded
        : Icons.north_east_rounded;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: compact ? 13 : 17),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: isTransfer
                  ? canvas
                  : entry.kind == FlowKind.income
                  ? const Color(0xFFEBF5F0)
                  : const Color(0xFFF7F0E9),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(
              icon,
              size: 19,
              color: isTransfer
                  ? muted
                  : entry.kind == FlowKind.income
                  ? teal
                  : orange,
            ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.payee,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  '${isTransfer
                      ? 'Transfer'
                      : entry.splitCount > 0
                      ? '${entry.splitCount} categories'
                      : entry.category} · $accountName',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
                if (entry.isImported ||
                    entry.isCsvImported ||
                    entry.isOfxImported)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      entry.isOfxImported
                          ? 'Statement import'
                          : entry.isCsvImported
                          ? 'CSV import'
                          : entry.needsReview
                          ? 'Bank import · Needs review'
                          : 'Bank import',
                      style: TextStyle(
                        color: entry.needsReview ? orange : teal,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (entry.integrityWarning != null || !entry.isSplitCurrent)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      entry.integrityWarning ??
                          'Split needs review after a transaction change',
                      style: const TextStyle(color: orange, fontSize: 11),
                    ),
                  ),
                if (entry.note.isNotEmpty && !compact)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      entry.note,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: muted, fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${entry.amountMinor > 0 ? '+' : ''}${formatMoney(entry.amountMinor)}',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                entry.isPending ? 'Pending' : formatDate(entry.occurredOn),
                style: TextStyle(
                  color: entry.isPending ? orange : muted,
                  fontSize: 11,
                ),
              ),
            ],
          ),
          if (onDelete != null ||
              onEdit != null ||
              onSplit != null ||
              onMatch != null) ...[
            const SizedBox(width: 3),
            PopupMenuButton<String>(
              tooltip: 'Transaction actions',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 150),
              onSelected: (action) {
                if (action == 'edit') {
                  onEdit?.call();
                } else if (action == 'split') {
                  onSplit?.call();
                } else if (action == 'match') {
                  onMatch?.call();
                } else {
                  onDelete?.call();
                }
              },
              itemBuilder: (_) => [
                if (onEdit != null)
                  PopupMenuItem(
                    value: 'edit',
                    child: Text(
                      entry.isImported ||
                              entry.isOfxImported ||
                              (entry.isCsvImported &&
                                  entry.kind == FlowKind.transfer)
                          ? 'Review classification'
                          : 'Edit transaction',
                    ),
                  ),
                if (onDelete != null)
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(
                      isTransfer ? 'Delete transfer' : 'Delete transaction',
                    ),
                  ),
                if (onSplit != null)
                  const PopupMenuItem(
                    value: 'split',
                    child: Text('Split categories'),
                  ),
                if (onMatch != null)
                  PopupMenuItem(
                    value: 'match',
                    child: Text(
                      entry.matchedTransferId == null
                          ? 'Match transfer'
                          : 'Review match',
                    ),
                  ),
              ],
              icon: const Icon(Icons.more_vert, color: muted, size: 20),
            ),
          ],
        ],
      ),
    );
  }
}

IconData accountKindIcon(AccountKind kind) => switch (kind) {
  AccountKind.checking => Icons.account_balance_outlined,
  AccountKind.savings => Icons.savings_outlined,
  AccountKind.creditCard => Icons.credit_card_outlined,
  AccountKind.cash => Icons.payments_outlined,
  AccountKind.asset => Icons.trending_up_outlined,
  AccountKind.liability => Icons.account_balance_outlined,
};
