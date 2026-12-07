import 'package:material_ui/material_ui.dart';

import '../domain/budget_models.dart';
import '../domain/models.dart';
import 'ui_components.dart';

/// Presentation only: callers own loading, persistence, and data refresh.
class SpendingGoalsPanel extends StatefulWidget {
  const SpendingGoalsPanel({
    super.key,
    required this.summary,
    required this.onSave,
    required this.onDelete,
    this.loading = false,
    this.disabled = false,
    this.error,
    this.onRetry,
  });

  final SpendingGoalsSummary? summary;
  final Future<void> Function(String category, int limitMinor) onSave;
  final Future<void> Function(String category) onDelete;
  final bool loading, disabled;
  final String? error;
  final VoidCallback? onRetry;

  @override
  State<SpendingGoalsPanel> createState() => _SpendingGoalsPanelState();
}

class _SpendingGoalsPanelState extends State<SpendingGoalsPanel> {
  bool _deleting = false;
  String? _error;
  bool get _disabled => widget.disabled || widget.loading || _deleting;

  Future<void> _edit([SpendingGoalProgress? goal]) async {
    final summary = widget.summary;
    if (_disabled || summary == null) return;
    setState(() => _error = null);
    final used = summary.goals.map((g) => g.category).toSet();
    final categories = summary.availableCategories
        .where(
          (category) => category == goal?.category || !used.contains(category),
        )
        .toList();
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _SpendingGoalDialog(
        categories: categories,
        goal: goal,
        onSave: widget.onSave,
      ),
    );
  }

  Future<void> _delete(SpendingGoalProgress goal) async {
    if (_disabled) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove monthly limit?'),
        content: Text(
          'Remove the limit for ${goal.category}? Your transactions and account balances stay unchanged.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove limit'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _deleting = true;
      _error = null;
    });
    try {
      await widget.onDelete(goal.category);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not remove this limit. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    final available =
        summary != null &&
        summary.availableCategories.any(
          (category) => !summary.goals.any((goal) => goal.category == category),
        );
    final error = _error ?? widget.error;
    return Surface(
      padding: 20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'Monthly spending goals',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: ink,
                ),
              ),
              OutlinedButton.icon(
                key: const ValueKey('spending-goal-add'),
                onPressed: _disabled || !available ? null : () => _edit(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add limit'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'Set optional category limits that repeat each calendar month. All accounts are included; report filters do not change these totals.',
            style: TextStyle(color: muted, height: 1.5),
          ),
          if (summary != null) ...[
            const SizedBox(height: 8),
            Text(
              '${formatDate(summary.monthStart)} - ${formatDate(DateTime(summary.monthEndExclusive.year, summary.monthEndExclusive.month, summary.monthEndExclusive.day - 1))} \u00b7 Actual spending through ${formatDate(summary.throughDate)}',
              style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
            ),
            const SizedBox(height: 4),
            const Text(
              'Posted expenses minus refunds, using your saved categories and splits. Transfers, pending transactions, and items needing review are excluded.',
              style: TextStyle(color: muted, fontSize: 12, height: 1.5),
            ),
            if (summary.pendingCount > 0 || summary.reviewCount > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Excluded this month: ${summary.pendingCount} pending expense(s), ${summary.reviewCount} expense(s) needing review. A transaction can be in both groups.',
                  style: const TextStyle(
                    color: orange,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ),
          ],
          if (widget.loading || _deleting) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
          ],
          if (error != null) ...[
            const SizedBox(height: 16),
            Text(error, style: const TextStyle(color: orange)),
            if (widget.onRetry != null)
              TextButton(
                onPressed: _disabled ? null : widget.onRetry,
                child: const Text('Try again'),
              ),
          ],
          if (summary != null && summary.goals.isEmpty) ...[
            const SizedBox(height: 20),
            const Text(
              'No limits yet. Add a category to see what you have spent and how much remains.',
              style: TextStyle(color: muted, height: 1.5),
            ),
          ],
          if (summary != null)
            for (final goal in summary.goals) ...[
              const SizedBox(height: 20),
              _GoalRow(
                goal: goal,
                onEdit: _disabled ? null : () => _edit(goal),
                onDelete: _disabled ? null : () => _delete(goal),
              ),
            ],
        ],
      ),
    );
  }
}

class _GoalRow extends StatelessWidget {
  const _GoalRow({required this.goal, this.onEdit, this.onDelete});
  final SpendingGoalProgress goal;
  final VoidCallback? onEdit, onDelete;

  @override
  Widget build(BuildContext context) {
    final over = goal.overMinor > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Text(
                goal.category,
                style: const TextStyle(fontWeight: FontWeight.w700, color: ink),
              ),
            ),
            IconButton(
              tooltip: 'Edit ${goal.category} limit',
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 20),
            ),
            IconButton(
              tooltip: 'Remove ${goal.category} limit',
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline, size: 20),
            ),
          ],
        ),
        Semantics(
          label:
              '${goal.category}: ${formatMoney(goal.spentMinor)} spent of ${formatMoney(goal.limitMinor)} monthly limit',
          child: LinearProgressIndicator(
            key: ValueKey('spending-goal-progress-${goal.category}'),
            value: goal.progress,
            color: over ? orange : teal,
            backgroundColor: line,
            minHeight: 7,
            borderRadius: BorderRadius.circular(6),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 16,
          runSpacing: 5,
          children: [
            Text(
              '${formatMoney(goal.spentMinor)} / ${formatMoney(goal.limitMinor)}',
              style: const TextStyle(fontWeight: FontWeight.w600, color: ink),
            ),
            Text(
              over
                  ? '${formatMoney(goal.overMinor)} over limit'
                  : '${formatMoney(goal.remainingMinor)} remaining',
              style: TextStyle(color: over ? orange : muted),
            ),
          ],
        ),
        if (goal.spentMinor < 0)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              'Refunds exceed expenses this month.',
              style: TextStyle(color: muted, fontSize: 12),
            ),
          ),
      ],
    );
  }
}

class _SpendingGoalDialog extends StatefulWidget {
  const _SpendingGoalDialog({
    required this.categories,
    required this.onSave,
    this.goal,
  });
  final List<String> categories;
  final SpendingGoalProgress? goal;
  final Future<void> Function(String, int) onSave;

  @override
  State<_SpendingGoalDialog> createState() => _SpendingGoalDialogState();
}

class _SpendingGoalDialogState extends State<_SpendingGoalDialog> {
  final _form = GlobalKey<FormState>();
  late final _amount = TextEditingController(
    text: widget.goal == null
        ? ''
        : '${widget.goal!.limitMinor ~/ 100}.${(widget.goal!.limitMinor % 100).toString().padLeft(2, '0')}',
  );
  late String? _category = widget.goal?.category;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  String? _validateAmount(String? value) {
    try {
      if (parseMoneyMinor(value ?? '') <= 0)
        return 'Enter an amount greater than zero.';
      return null;
    } on FormatException catch (error) {
      return error.message;
    }
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSave(_category!, parseMoneyMinor(_amount.text));
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not save this limit. Your entries are still here; please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(
        widget.goal == null ? 'Add monthly limit' : 'Edit monthly limit',
      ),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<String>(
                  key: const ValueKey('spending-goal-category'),
                  initialValue: _category,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Spending category',
                  ),
                  items: widget.categories
                      .map(
                        (category) => DropdownMenuItem(
                          value: category,
                          child: Text(
                            category,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: _busy || widget.goal != null
                      ? null
                      : (value) => setState(() => _category = value),
                  validator: (value) =>
                      value == null ? 'Choose a category.' : null,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  key: const ValueKey('spending-goal-amount'),
                  controller: _amount,
                  enabled: !_busy,
                  autofocus: widget.goal != null,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    labelText: 'Monthly limit (USD)',
                    prefixText: '\$',
                    helperText: 'Repeats each month until changed or removed.',
                    helperMaxLines: 2,
                  ),
                  validator: _validateAmount,
                  onFieldSubmitted: (_) => _save(),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  Text(_error!, style: const TextStyle(color: orange)),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Saving...' : 'Save limit'),
        ),
      ],
    ),
  );
}
