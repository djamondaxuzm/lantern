import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../domain/category_rule_models.dart';
import '../domain/models.dart';
import 'bank_connection_panel.dart';
import 'category_field.dart';
import 'ui_components.dart';

Future<void> showCategoryRulesPage(
  BuildContext context,
  AppController controller,
) => Navigator.of(context).push<void>(
  MaterialPageRoute(builder: (_) => CategoryRulesPage(controller: controller)),
);

Future<void> showMerchantCategoryRuleDialog(
  BuildContext context,
  AppController controller, {
  required String merchant,
  required String category,
  required String accountId,
}) async {
  FocusScope.of(context).unfocus();
  final cleanMerchant = merchant.trim(), cleanCategory = category.trim();
  if (cleanMerchant.isEmpty || cleanCategory.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Enter a merchant and category first.')),
    );
    return;
  }
  final name = '$cleanMerchant: $cleanCategory';
  await showDialog<void>(
    context: context,
    builder: (_) => _RuleEditor(
      controller: controller,
      seed: CategoryRule(
        name: name.length > 120 ? name.substring(0, 120) : name,
        merchantText: cleanMerchant,
        category: cleanCategory,
        matchMode: CategoryMatchMode.exact,
        accountId: accountId,
      ),
    ),
  );
}

class CategoryRulesPage extends StatefulWidget {
  const CategoryRulesPage({super.key, required this.controller});
  final AppController controller;
  @override
  State<CategoryRulesPage> createState() => _CategoryRulesPageState();
}

class _CategoryRulesPageState extends State<CategoryRulesPage> {
  bool _busy = false;
  bool _currentFilters = false;
  String? _error;
  AppController get c => widget.controller;

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted) setState(() => _error = _ruleError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _preview() async {
    CategoryRulePreview? preview;
    await _run(() async {
      preview = await c.previewCategoryRules(currentFilters: _currentFilters);
    });
    if (!mounted || preview == null) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _RulePreviewDialog(
        controller: c,
        preview: preview!,
        scope: _currentFilters
            ? '${periodLabel(c.period)} · ${c.accountId == null ? 'All accounts' : c.accountName(c.accountId!)} · Search not used'
            : 'All dates and accounts · Search not used',
      ),
    );
  }

  Future<void> _move(int index, int offset) => _run(() async {
    final ids = c.categoryRules.map((rule) => rule.id).toList();
    final id = ids.removeAt(index);
    ids.insert(index + offset, id);
    await c.reorderCategoryRules(ids);
  });

  Future<void> _delete(CategoryRule rule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this category rule?'),
        content: Text(
          'Remove ${rule.name}? Categories already assigned to transactions stay unchanged.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete rule'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _run(() => c.deleteCategoryRule(rule.id));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final disabled = _busy || c.saving || c.syncing || c.loading;
      return Scaffold(
        backgroundColor: canvas,
        appBar: AppBar(title: const Text('Category rules')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const Text(
                  'Sort merchants into categories automatically. The first enabled matching rule wins; matching ignores letter case and extra spaces. Rules only change categories, never amounts, dates, cash-flow type, or review status.',
                  style: TextStyle(color: muted, height: 1.6),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('add-category-rule'),
                      onPressed: disabled
                          ? null
                          : () => showDialog<void>(
                              context: context,
                              builder: (_) => _RuleEditor(controller: c),
                            ),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add rule'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('preview-category-rules'),
                      onPressed: disabled || c.categoryRules.isEmpty
                          ? null
                          : _preview,
                      icon: const Icon(Icons.preview_outlined, size: 18),
                      label: const Text('Preview existing transactions'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Use current date and account filters',
                    style: TextStyle(fontSize: 13),
                  ),
                  subtitle: Text(
                    _currentFilters
                        ? '${periodLabel(c.period)} · ${c.accountId == null ? 'All accounts' : c.accountName(c.accountId!)}. Search text is not used.'
                        : 'Preview all dates and all accounts. Search text is not used.',
                    style: const TextStyle(color: muted, fontSize: 12),
                  ),
                  value: _currentFilters,
                  onChanged: disabled
                      ? null
                      : (value) => setState(() => _currentFilters = value),
                ),
                const Text(
                  'Manual and file-supplied categories are protected. Open a saved transaction and choose Allow matching rules to make its category eligible. Rule changes do not rewrite history until you review and apply a preview.',
                  style: TextStyle(color: muted, height: 1.6, fontSize: 12),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  BankAlert(message: _error!, error: true),
                ],
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: LinearProgressIndicator(),
                  ),
                const SizedBox(height: 20),
                if (c.categoryRules.isEmpty)
                  const Surface(
                    child: EmptyState(
                      title: 'Give a merchant a home',
                      message: 'For example, merchant text “coffee” can categorize eligible matching transactions as Dining.',
                      icon: Icons.rule_outlined,
                    ),
                  ),
                for (var index = 0; index < c.categoryRules.length; index++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: _ruleCard(c.categoryRules[index], index, disabled),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _ruleCard(CategoryRule rule, int index, bool disabled) => Surface(
    padding: 20,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${index + 1}. ${rule.name}',
                style: const TextStyle(
                  color: ink,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Switch.adaptive(
              value: rule.enabled,
              onChanged: disabled
                  ? null
                  : (value) => _run(
                      () => c.saveCategoryRule(
                        CategoryRule(
                          id: rule.id,
                          name: rule.name,
                          merchantText: rule.merchantText,
                          category: rule.category,
                          matchMode: rule.matchMode,
                          accountId: rule.accountId,
                          enabled: value,
                          priority: rule.priority,
                          revision: rule.revision,
                        ),
                      ),
                    ),
            ),
          ],
        ),
        Text(
          '${rule.matchMode == CategoryMatchMode.exact ? 'Exactly matches' : 'Contains'} “${rule.merchantText}”',
          style: const TextStyle(color: muted, height: 1.5, fontSize: 13),
        ),
        const SizedBox(height: 6),
        Text(
          'Category: ${rule.category} · ${rule.accountId == null ? 'All accounts' : c.accountName(rule.accountId!)}${rule.enabled ? '' : ' · Disabled'}',
          style: const TextStyle(color: ink, height: 1.5, fontSize: 13),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              onPressed: disabled
                  ? null
                  : () => showDialog<void>(
                      context: context,
                      builder: (_) => _RuleEditor(controller: c, rule: rule),
                    ),
              child: const Text('Edit rule'),
            ),
            IconButton(
              tooltip: 'Move rule up',
              onPressed: disabled || index == 0 ? null : () => _move(index, -1),
              icon: const Icon(Icons.arrow_upward, size: 18),
            ),
            IconButton(
              tooltip: 'Move rule down',
              onPressed: disabled || index == c.categoryRules.length - 1
                  ? null
                  : () => _move(index, 1),
              icon: const Icon(Icons.arrow_downward, size: 18),
            ),
            TextButton(
              onPressed: disabled ? null : () => _delete(rule),
              child: const Text('Delete rule'),
            ),
          ],
        ),
      ],
    ),
  );
}

class _RuleEditor extends StatefulWidget {
  const _RuleEditor({required this.controller, this.rule, this.seed});
  final AppController controller;
  final CategoryRule? rule, seed;
  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(
    text: (widget.rule ?? widget.seed)?.name ?? '',
  );
  late final _merchant = TextEditingController(
    text: (widget.rule ?? widget.seed)?.merchantText ?? '',
  );
  late final _category = TextEditingController(
    text: (widget.rule ?? widget.seed)?.category ?? '',
  );
  late CategoryMatchMode _mode =
      (widget.rule ?? widget.seed)?.matchMode ?? CategoryMatchMode.contains;
  late String _account = (widget.rule ?? widget.seed)?.accountId ?? '';
  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _name.dispose();
    _merchant.dispose();
    _category.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.controller.saveCategoryRule(
        CategoryRule(
          id: widget.rule?.id ?? '',
          name: _name.text.trim(),
          merchantText: _merchant.text.trim(),
          category: _category.text.trim(),
          matchMode: _mode,
          accountId: _account.isEmpty ? null : _account,
          enabled: widget.rule?.enabled ?? true,
          priority: widget.rule?.priority ?? 0,
          revision: widget.rule?.revision ?? 0,
        ),
      );
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _error = _ruleError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label,
    String key,
    int length,
  ) => TextFormField(
    key: ValueKey(key),
    controller: controller,
    enabled: !_busy,
    maxLength: length,
    decoration: InputDecoration(labelText: label, counterText: ''),
    validator: (value) =>
        value == null || value.trim().isEmpty ? 'Enter $label.' : null,
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(
        widget.rule == null ? 'Add category rule' : 'Edit category rule',
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.seed != null) ...[
                  const Text(
                    'Review this exact-merchant rule before saving. It applies to future eligible imports. Existing transactions stay unchanged until you review and apply a preview from Category rules.',
                    style: TextStyle(color: muted, fontSize: 12, height: 1.5),
                  ),
                  const SizedBox(height: 16),
                ],
                _field(_name, 'Rule name', 'rule-name', 120),
                const SizedBox(height: 16),
                _field(_merchant, 'Merchant text', 'rule-merchant', 200),
                const SizedBox(height: 16),
                DropdownButtonFormField<CategoryMatchMode>(
                  initialValue: _mode,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Match merchant',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: CategoryMatchMode.contains,
                      child: Text('Contains this text'),
                    ),
                    DropdownMenuItem(
                      value: CategoryMatchMode.exact,
                      child: Text('Exactly matches this text'),
                    ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _mode = value!),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Literal text only; not a pattern or regular expression. Letter case and extra spaces are ignored.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.5),
                ),
                const SizedBox(height: 16),
                CategoryField(
                  fieldKey: const ValueKey('rule-category'),
                  controller: _category,
                  enabled: !_busy,
                  suggestions: categorySuggestions(widget.controller),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: _account,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Apply to account',
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('All accounts'),
                    ),
                    ...widget.controller.accounts.map(
                      (account) => DropdownMenuItem(
                        value: account.id,
                        child: Text(
                          account.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _account = value!),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  BankAlert(message: _error!, error: true),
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
          key: const ValueKey('save-category-rule'),
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Saving…' : 'Save rule'),
        ),
      ],
    ),
  );
}

class _RulePreviewDialog extends StatefulWidget {
  const _RulePreviewDialog({
    required this.controller,
    required this.preview,
    required this.scope,
  });
  final AppController controller;
  final CategoryRulePreview preview;
  final String scope;
  @override
  State<_RulePreviewDialog> createState() => _RulePreviewDialogState();
}

class _RulePreviewDialogState extends State<_RulePreviewDialog> {
  final Set<String> _selected = {};
  int _page = 0;
  bool _busy = false;
  String? _error;
  Future<void> _apply() async {
    if (_busy || _selected.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final count = await widget.controller.commitCategoryRulePreview(
        widget.preview.id,
        entryIds: Set.of(_selected),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Updated $count categories. Amounts and balances were unchanged.',
            ),
          ),
        );
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted)
        setState(
          () => _error =
              '${_ruleError(error)} Close this preview and generate a fresh one before retrying.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final changes = widget.preview.changes;
    final pages = (changes.length / 25).ceil();
    final current = changes.skip(_page * 25).take(25).toList();
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text('Review category changes'),
        content: SizedBox(
          width: 650,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.scope,
                  style: const TextStyle(
                    color: muted,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '${changes.length} proposed changes · ${widget.preview.protectedCount} protected manual/file categories · ${widget.preview.unchangedCount} unchanged',
                  style: const TextStyle(color: ink, fontSize: 13, height: 1.5),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Select the rows to update. Only the category changes; transaction amounts, dates, income/expense/transfer classification, and financial-review flags stay unchanged.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.5),
                ),
                if (changes.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Text('No eligible category changes to apply.'),
                  ),
                if (current.isNotEmpty)
                  Wrap(
                    spacing: 10,
                    children: [
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(
                                () => _selected.addAll(
                                  current.map((change) => change.entryId),
                                ),
                              ),
                        child: const Text('Select page'),
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(
                                () => _selected.removeAll(
                                  current.map((change) => change.entryId),
                                ),
                              ),
                        child: const Text('Clear page'),
                      ),
                    ],
                  ),
                for (final change in current)
                  CheckboxListTile(
                    key: ValueKey('rule-change-${change.entryId}'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _selected.contains(change.entryId),
                    onChanged: _busy
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _selected.add(change.entryId);
                            } else {
                              _selected.remove(change.entryId);
                            }
                          }),
                    title: Text(
                      change.payee,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                    subtitle: Text(
                      '${formatDate(change.occurredOn)} · ${formatMoney(change.amountMinor)}\n${change.oldCategory} to ${change.newCategory}\nRule: ${change.ruleName}',
                      style: const TextStyle(
                        color: muted,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                  ),
                if (pages > 1)
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Previous preview page',
                        onPressed: _busy || _page == 0
                            ? null
                            : () => setState(() => _page--),
                        icon: const Icon(Icons.chevron_left),
                      ),
                      Expanded(
                        child: Text(
                          'Page ${_page + 1} of $pages',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Next preview page',
                        onPressed: _busy || _page == pages - 1
                            ? null
                            : () => setState(() => _page++),
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                  ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  BankAlert(message: _error!, error: true),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Close preview'),
          ),
          FilledButton(
            key: const ValueKey('apply-category-rules'),
            onPressed: _busy || _selected.isEmpty || _error != null
                ? null
                : _apply,
            child: Text(
              _busy ? 'Applying…' : 'Apply ${_selected.length} selected',
            ),
          ),
        ],
      ),
    );
  }
}

String _ruleError(Object error) => error is FormatException
    ? error.message
    : error is StateError
    ? error.message.toString()
    : 'The rule change could not be completed. Check your selection and retry.';
