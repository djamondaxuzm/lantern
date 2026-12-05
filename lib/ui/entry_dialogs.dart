import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../domain/models.dart';
import 'ui_components.dart';

Future<void> showEntryDialog(
  BuildContext context,
  AppController controller, {
  LedgerEntry? entry,
}) => showDialog<void>(
  context: context,
  builder: (_) =>
      entry != null &&
          (entry.isImported ||
              entry.isOfxImported ||
              (entry.isCsvImported && entry.kind == FlowKind.transfer))
      ? _ImportedEntryDialog(controller: controller, entry: entry)
      : _EntryDialog(controller: controller, entry: entry),
);
Future<void> showAccountDialog(
  BuildContext context,
  AppController controller,
) => showDialog<void>(
  context: context,
  builder: (_) => _AccountDialog(controller: controller),
);
Future<void> showAccountBalanceDialog(
  BuildContext context,
  AppController controller,
  Account account,
) async {
  if (account.isLinked) return;
  await showDialog<void>(
    context: context,
    builder: (_) =>
        _AccountBalanceDialog(controller: controller, account: account),
  );
}

Future<void> showTransferDialog(
  BuildContext context,
  AppController controller,
) => showDialog<void>(
  context: context,
  builder: (_) => _TransferDialog(controller: controller),
);

String? _required(String? value) =>
    value == null || value.trim().isEmpty ? 'Please fill this in.' : null;

Future<bool> _confirmRuleUnlock(
  BuildContext context,
  bool hasUnsavedChanges,
) async {
  if (hasUnsavedChanges) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Save or cancel your edits before allowing matching rules.',
        ),
      ),
    );
    return false;
  }
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Allow matching category rules?'),
          content: const Text(
            'This removes protection from this saved transaction’s category. It does not change the category yet. Review and apply proposed changes from Settings > Category rules. Amount, date, cash-flow type, and financial-review status stay unchanged.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep protected'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Allow matching rules'),
            ),
          ],
        ),
      ) ??
      false;
}

Iterable<Account> _manualAccounts(AppController controller) =>
    controller.accounts.where((account) => !account.isLinked);

String _initialManualAccount(AppController controller) {
  final accounts = _manualAccounts(controller);
  return accounts
      .firstWhere(
        (account) => account.id == controller.accountId,
        orElse: () => accounts.first,
      )
      .id;
}

String? _money(String? value, {bool positive = true}) {
  try {
    final amount = parseMoneyMinor(value ?? '');
    if (positive && amount <= 0) return 'Enter an amount greater than zero.';
    return null;
  } on FormatException catch (error) {
    return error.message;
  }
}

String _message(Object error) => error.toString().replaceFirst(
  RegExp(
    r'^(Exception|StateError|Bad state|ArgumentError|Invalid argument\(s\)):\s*',
  ),
  '',
);

Widget _error(String? error) => error == null
    ? const SizedBox.shrink()
    : Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Text(
          error,
          style: const TextStyle(color: Color(0xFFB3261E), height: 1.5),
        ),
      );

class _Dialog extends StatelessWidget {
  const _Dialog({
    required this.title,
    required this.child,
    required this.busy,
    required this.onSave,
    this.saveLabel = 'Save',
  });
  final String title;
  final Widget child;
  final bool busy;
  final VoidCallback onSave;
  final String saveLabel;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      content: SizedBox(width: 420, child: SingleChildScrollView(child: child)),
      actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: busy ? null : onSave,
          child: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(saveLabel),
        ),
      ],
    ),
  );
}

class _EntryDialog extends StatefulWidget {
  const _EntryDialog({required this.controller, this.entry});
  final AppController controller;
  final LedgerEntry? entry;
  @override
  State<_EntryDialog> createState() => _EntryDialogState();
}

class _EntryDialogState extends State<_EntryDialog> {
  final _form = GlobalKey<FormState>();
  final _payee = TextEditingController();
  final _amount = TextEditingController();
  final _category = TextEditingController(text: 'Other');
  final _note = TextEditingController();
  late String _account =
      widget.entry?.accountId ?? _initialManualAccount(widget.controller);
  late DateTime _date =
      widget.entry?.occurredOn ?? calendarDate(widget.controller.now);
  FlowKind _kind = FlowKind.expense;
  bool _refund = false;
  bool _pending = false;
  bool _busy = false;
  String? _errorText;

  bool get _hasUnsavedChanges {
    final entry = widget.entry;
    if (entry == null) return true;
    try {
      final amount = parseMoneyMinor(_amount.text);
      final signed = _kind == FlowKind.expense
          ? (_refund ? amount : -amount)
          : (_refund ? -amount : amount);
      return _payee.text != entry.payee ||
          _category.text != entry.category ||
          _note.text != entry.note ||
          _account != entry.accountId ||
          _kind != entry.kind ||
          _pending != entry.isPending ||
          calendarDate(_date) != calendarDate(entry.occurredOn) ||
          signed != entry.amountMinor;
    } on FormatException {
      return true;
    }
  }

  Future<void> _unlockRules() async {
    if (!await _confirmRuleUnlock(context, _hasUnsavedChanges) || !mounted)
      return;
    setState(() => _busy = true);
    try {
      await widget.controller.allowCategoryRules(widget.entry!.id);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _errorText = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    final entry = widget.entry;
    if (entry != null) {
      _payee.text = entry.payee;
      final amount = entry.amountMinor.abs();
      _amount.text =
          '${amount ~/ 100}.${(amount % 100).toString().padLeft(2, '0')}';
      _category.text = entry.category;
      _note.text = entry.note;
      _kind = entry.kind;
      _refund = entry.kind == FlowKind.expense
          ? entry.amountMinor > 0
          : entry.amountMinor < 0;
      _pending = entry.isPending;
    }
  }

  @override
  void dispose() {
    _payee.dispose();
    _amount.dispose();
    _category.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      final amount = parseMoneyMinor(_amount.text);
      final signedAmount = _kind == FlowKind.expense
          ? (_refund ? amount : -amount)
          : (_refund ? -amount : amount);
      if (widget.entry == null) {
        await widget.controller.addEntry(
          accountId: _account,
          occurredOn: _date,
          payee: _payee.text.trim(),
          category: _category.text.trim(),
          kind: _kind,
          amountMinor: signedAmount,
          note: _note.text.trim(),
          isPending: _pending,
        );
      } else {
        await widget.controller.updateEntry(
          widget.entry!.id,
          accountId: _account,
          occurredOn: _date,
          payee: _payee.text.trim(),
          category: _category.text.trim(),
          kind: _kind,
          amountMinor: signedAmount,
          note: _note.text.trim(),
          isPending: _pending,
        );
      }
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) setState(() => _errorText = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _Dialog(
    title: widget.entry == null ? 'Add transaction' : 'Edit transaction',
    busy: _busy,
    onSave: _save,
    saveLabel: widget.entry == null ? 'Add transaction' : 'Save changes',
    child: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SegmentedButton<FlowKind>(
            segments: const [
              ButtonSegment(
                value: FlowKind.expense,
                label: Text('Expense'),
                icon: Icon(Icons.north_east),
              ),
              ButtonSegment(
                value: FlowKind.income,
                label: Text('Income'),
                icon: Icon(Icons.south_west),
              ),
            ],
            selected: {_kind},
            onSelectionChanged: _busy
                ? null
                : (value) => setState(() {
                    _kind = value.single;
                    _refund = false;
                    _category.text = _kind == FlowKind.income
                        ? 'Income'
                        : 'Other';
                  }),
          ),
          const SizedBox(height: 22),
          DropdownButtonFormField<String>(
            initialValue: _account,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Account'),
            items: _manualAccounts(widget.controller)
                .map(
                  (account) => DropdownMenuItem(
                    value: account.id,
                    child: Text(account.name, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: _busy
                ? null
                : (value) => setState(() => _account = value!),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _payee,
            autofocus: true,
            enabled: !_busy,
            maxLength: 160,
            decoration: InputDecoration(
              labelText: _kind == FlowKind.income ? 'Received from' : 'Paid to',
              counterText: '',
            ),
            textCapitalization: TextCapitalization.words,
            validator: _required,
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _amount,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: 'Amount',
              prefixText: '\$ ',
              suffixText: 'USD',
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            validator: (value) => _money(value),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _category,
            enabled: !_busy,
            maxLength: 80,
            decoration: InputDecoration(
              labelText: 'Category',
              helperText: 'Choose a category or type your own.',
              counterText: '',
              suffixIcon: PopupMenuButton<String>(
                enabled: !_busy,
                tooltip: 'Choose category',
                icon: const Icon(Icons.expand_more),
                onSelected: (value) => setState(() => _category.text = value),
                itemBuilder: (_) =>
                    <String>{
                          ...widget.controller.report.categories.map(
                            (category) => category.category,
                          ),
                          ...(_kind == FlowKind.income
                              ? [
                                  'Salary',
                                  'Freelance',
                                  'Interest',
                                  'Other income',
                                ]
                              : [
                                  'Housing',
                                  'Groceries',
                                  'Dining',
                                  'Transportation',
                                  'Shopping',
                                  'Utilities',
                                  'Health',
                                  'Other',
                                ]),
                        }
                        .map(
                          (category) => PopupMenuItem(
                            value: category,
                            child: Text(category),
                          ),
                        )
                        .toList(),
              ),
            ),
            validator: _required,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 16),
          _DateField(
            date: _date,
            now: widget.controller.now,
            enabled: !_busy,
            onChanged: (date) => setState(() => _date = date),
          ),
          if (widget.entry?.categoryLocked == true)
            TextButton.icon(
              key: const ValueKey('allow-category-rules'),
              onPressed: _busy ? null : _unlockRules,
              icon: const Icon(Icons.lock_open_outlined, size: 17),
              label: const Text('Allow matching rules'),
            ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _note,
            enabled: !_busy,
            maxLength: 500,
            decoration: const InputDecoration(labelText: 'Note (optional)'),
            minLines: 1,
            maxLines: 3,
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(
              _kind == FlowKind.expense
                  ? 'This is a refund'
                  : 'This reverses income',
              style: const TextStyle(fontSize: 14),
            ),
            subtitle: Text(
              _kind == FlowKind.expense
                  ? 'Reduces spending in this category.'
                  : 'Reduces income instead of adding to it.',
              style: const TextStyle(fontSize: 12),
            ),
            value: _refund,
            onChanged: _busy
                ? null
                : (value) => setState(() => _refund = value!),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text(
              'Pending transaction',
              style: TextStyle(fontSize: 14),
            ),
            subtitle: const Text(
              'Excluded from posted balances and totals.',
              style: TextStyle(fontSize: 12),
            ),
            value: _pending,
            onChanged: _busy
                ? null
                : (value) => setState(() => _pending = value!),
          ),
          _error(_errorText),
        ],
      ),
    ),
  );
}

class _ImportedEntryDialog extends StatefulWidget {
  const _ImportedEntryDialog({required this.controller, required this.entry});
  final AppController controller;
  final LedgerEntry entry;
  @override
  State<_ImportedEntryDialog> createState() => _ImportedEntryDialogState();
}

class _ImportedEntryDialogState extends State<_ImportedEntryDialog> {
  final _form = GlobalKey<FormState>();
  late final _category = TextEditingController(text: widget.entry.category);
  late final _note = TextEditingController(text: widget.entry.note);
  late FlowKind _kind = widget.entry.kind;
  bool _busy = false;
  String? _errorText;

  Future<void> _unlockRules() async {
    final changed =
        _category.text != widget.entry.category ||
        _note.text != widget.entry.note ||
        _kind != widget.entry.kind;
    if (!await _confirmRuleUnlock(context, changed) || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.controller.allowCategoryRules(widget.entry.id);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _errorText = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _category.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      final classify = widget.entry.isOfxImported
          ? widget.controller.classifyOfxEntry
          : widget.entry.isCsvImported
          ? widget.controller.classifyCsvEntry
          : widget.controller.classifyImportedEntry;
      await classify(
        widget.entry.id,
        kind: _kind,
        category: _category.text.trim(),
        note: _note.text.trim(),
      );
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _errorText = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _Dialog(
    title: widget.entry.isOfxImported
        ? 'Review statement transaction'
        : widget.entry.isCsvImported
        ? 'Review CSV transaction'
        : 'Review bank transaction',
    busy: _busy,
    onSave: _save,
    saveLabel: 'Save classification',
    child: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: canvas,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.entry.isOfxImported
                      ? 'STATEMENT RECORD'
                      : widget.entry.isCsvImported
                      ? 'CSV RECORD'
                      : 'BANK RECORD',
                  style: const TextStyle(
                    color: muted,
                    fontSize: 10,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 9),
                Text(
                  widget.entry.payee,
                  style: const TextStyle(
                    color: ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '${formatMoney(widget.entry.amountMinor)} · ${formatDate(widget.entry.occurredOn)}',
                  style: const TextStyle(
                    color: ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '${widget.controller.accountName(widget.entry.accountId)} · ${widget.entry.isPending ? 'Pending' : 'Posted'}',
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(
            widget.entry.isCsvImported || widget.entry.isOfxImported
                ? 'The imported file supplies the amount, date, description, and posting status. Review its cash-flow classification here; the source facts stay unchanged.'
                : 'The bank controls the amount, date, description, and posting status. Your category and notes stay with the record when it refreshes.',
            style: const TextStyle(color: muted, fontSize: 12, height: 1.6),
          ),
          const SizedBox(height: 20),
          DropdownButtonFormField<FlowKind>(
            initialValue: _kind,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'How this affects cash flow',
            ),
            items: const [
              DropdownMenuItem(
                value: FlowKind.income,
                child: Text(
                  'Income / income reversal',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              DropdownMenuItem(
                value: FlowKind.expense,
                child: Text(
                  'Expense / refund',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              DropdownMenuItem(
                value: FlowKind.transfer,
                child: Text(
                  'Transfer / credit-card payment',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            onChanged: _busy
                ? null
                : (kind) => setState(() {
                    _kind = kind!;
                    if (_kind == FlowKind.transfer) _category.text = 'Transfer';
                  }),
          ),
          const SizedBox(height: 10),
          Text(switch (_kind) {
            FlowKind.transfer => 'Moving money between your own accounts or paying your credit card is a transfer. It is excluded from income and spending. Classify both imported sides when both accounts are present.',
            FlowKind.expense =>
              widget.entry.amountMinor > 0
                  ? 'This positive amount is a refund: it reduces spending in the selected category.'
                  : 'This outflow counts as spending. A purchase on a credit card is an expense; paying the card balance is a transfer.',
            FlowKind.income =>
              widget.entry.amountMinor < 0
                  ? 'This negative amount reverses income: it reduces income totals.'
                  : 'This inflow counts as income. A refund belongs under Expense / refund, and money moved from your other account is a transfer.',
          }, style: const TextStyle(color: muted, fontSize: 12, height: 1.6)),
          const SizedBox(height: 18),
          TextFormField(
            controller: _category,
            enabled: !_busy,
            maxLength: 80,
            decoration: const InputDecoration(
              labelText: 'Category',
              counterText: '',
            ),
            validator: _required,
            textCapitalization: TextCapitalization.words,
          ),
          if (widget.entry.categoryLocked)
            TextButton.icon(
              key: const ValueKey('allow-category-rules'),
              onPressed: _busy ? null : _unlockRules,
              icon: const Icon(Icons.lock_open_outlined, size: 17),
              label: const Text('Allow matching rules'),
            ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _note,
            enabled: !_busy,
            maxLength: 500,
            decoration: const InputDecoration(labelText: 'Note (optional)'),
            minLines: 1,
            maxLines: 3,
          ),
          _error(_errorText),
        ],
      ),
    ),
  );
}

class _DateField extends StatelessWidget {
  const _DateField({
    required this.date,
    required this.now,
    required this.onChanged,
    this.enabled = true,
  });
  final DateTime date;
  final DateTime now;
  final ValueChanged<DateTime> onChanged;
  final bool enabled;
  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    style: OutlinedButton.styleFrom(
      minimumSize: const Size(double.infinity, 52),
      alignment: Alignment.centerLeft,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    onPressed: !enabled
        ? null
        : () async {
            final selected = await showDatePicker(
              context: context,
              initialDate: date,
              firstDate: DateTime(1900),
              lastDate: calendarDate(now),
            );
            if (selected != null) onChanged(selected);
          },
    icon: const Icon(Icons.calendar_today_outlined, size: 18),
    label: Text(formatDate(date)),
  );
}

class _AccountDialog extends StatefulWidget {
  const _AccountDialog({required this.controller});
  final AppController controller;
  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _institution = TextEditingController();
  final _balance = TextEditingController(text: '0.00');
  AccountKind _kind = AccountKind.checking;
  bool _busy = false;
  String? _errorText;

  @override
  void dispose() {
    _name.dispose();
    _institution.dispose();
    _balance.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await widget.controller.addAccount(
        name: _name.text.trim(),
        institution: _institution.text.trim(),
        kind: _kind,
        openingBalanceMinor: parseMoneyMinor(_balance.text),
      );
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) setState(() => _errorText = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _Dialog(
    title: 'Add an account',
    busy: _busy,
    onSave: _save,
    saveLabel: 'Add account',
    child: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'This is a manual account. Start with the balance before the transactions you plan to enter. Connect a bank separately to import its records.',
            style: TextStyle(color: muted, height: 1.5),
          ),
          const SizedBox(height: 20),
          TextFormField(
            controller: _name,
            autofocus: true,
            enabled: !_busy,
            maxLength: 80,
            decoration: const InputDecoration(
              labelText: 'Account name',
              hintText: 'Everyday checking',
              counterText: '',
            ),
            validator: _required,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _institution,
            enabled: !_busy,
            maxLength: 80,
            decoration: const InputDecoration(
              labelText: 'Bank or institution (optional)',
              counterText: '',
            ),
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<AccountKind>(
            initialValue: _kind,
            decoration: const InputDecoration(labelText: 'Account type'),
            items: AccountKind.values
                .map(
                  (kind) => DropdownMenuItem(
                    value: kind,
                    child: Text(accountKindLabel(kind)),
                  ),
                )
                .toList(),
            onChanged: _busy ? null : (value) => setState(() => _kind = value!),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _balance,
            enabled: !_busy,
            decoration: InputDecoration(
              labelText:
                  _kind == AccountKind.asset || _kind == AccountKind.liability
                  ? 'Current signed balance'
                  : 'Opening balance',
              prefixText: '\$ ',
              suffixText: 'USD',
              helperText:
                  _kind == AccountKind.creditCard ||
                      _kind == AccountKind.liability
                  ? 'Negative means owed: enter -2500 for a \$2,500 debt. Positive means credit owed to you.'
                  : _kind == AccountKind.asset
                  ? 'Positive means value you own. Use Loan or debt with a negative balance for money owed.'
                  : 'Positive means money you have; negative means overdrawn.',
              helperMaxLines: 3,
            ),
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            validator: (value) => _money(value, positive: false),
            onFieldSubmitted: (_) => _save(),
          ),
          _error(_errorText),
        ],
      ),
    ),
  );
}

class _AccountBalanceDialog extends StatefulWidget {
  const _AccountBalanceDialog({
    required this.controller,
    required this.account,
  });
  final AppController controller;
  final Account account;
  @override
  State<_AccountBalanceDialog> createState() => _AccountBalanceDialogState();
}

class _AccountBalanceDialogState extends State<_AccountBalanceDialog> {
  final _form = GlobalKey<FormState>();
  late final _balance = TextEditingController(
    text: (widget.account.balanceMinor / 100).toStringAsFixed(2),
  );
  bool _busy = false;
  String? _errorText;
  @override
  void dispose() {
    _balance.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await widget.controller.updateAccountBalance(
        widget.account.id,
        parseMoneyMinor(_balance.text),
      );
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _errorText = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _Dialog(
    title: 'Update manual balance',
    busy: _busy,
    onSave: _save,
    saveLabel: 'Save balance',
    child: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.account.name,
            style: const TextStyle(color: ink, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          const Text(
            'Set the total balance you want this manual account to have now. Existing transactions stay unchanged. This is a balance correction, not income or spending.',
            style: TextStyle(color: muted, height: 1.5),
          ),
          const SizedBox(height: 20),
          TextFormField(
            key: const ValueKey('manual-balance-input'),
            controller: _balance,
            autofocus: true,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: 'Current signed balance',
              prefixText: '\$ ',
              suffixText: 'USD',
              helperText: 'Positive = money or value you own. Negative = money owed (for example, -2500 for a \$2,500 debt).',
              helperMaxLines: 3,
            ),
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            validator: (value) => _money(value, positive: false),
            onFieldSubmitted: (_) => _save(),
          ),
          _error(_errorText),
        ],
      ),
    ),
  );
}

class _TransferDialog extends StatefulWidget {
  const _TransferDialog({required this.controller});
  final AppController controller;
  @override
  State<_TransferDialog> createState() => _TransferDialogState();
}

class _TransferDialogState extends State<_TransferDialog> {
  final _form = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  late String _from = _initialManualAccount(widget.controller);
  late String _to = _manualAccounts(widget.controller)
      .firstWhere((account) => account.id != _from)
      .id;
  late DateTime _date = calendarDate(widget.controller.now);
  bool _busy = false;
  String? _errorText;
  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    if (_from == _to) {
      setState(() => _errorText = 'Choose two different accounts.');
      return;
    }
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await widget.controller.addTransfer(
        fromAccountId: _from,
        toAccountId: _to,
        occurredOn: _date,
        amountMinor: parseMoneyMinor(_amount.text),
        note: _note.text.trim(),
      );
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) setState(() => _errorText = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _Dialog(
    title: 'Move money',
    busy: _busy,
    onSave: _save,
    saveLabel: 'Add transfer',
    child: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Use a transfer for moving your money or paying a credit card. It changes both balances without counting as income or spending.',
            style: TextStyle(color: muted, height: 1.5),
          ),
          const SizedBox(height: 22),
          DropdownButtonFormField<String>(
            initialValue: _from,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'From account'),
            items: _manualAccounts(widget.controller)
                .map(
                  (account) => DropdownMenuItem(
                    value: account.id,
                    child: Text(account.name, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: _busy ? null : (value) => setState(() => _from = value!),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: _to,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'To account'),
            items: _manualAccounts(widget.controller)
                .map(
                  (account) => DropdownMenuItem(
                    value: account.id,
                    child: Text(account.name, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: _busy ? null : (value) => setState(() => _to = value!),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _amount,
            autofocus: true,
            enabled: !_busy,
            decoration: const InputDecoration(
              labelText: 'Amount',
              prefixText: '\$ ',
              suffixText: 'USD',
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            validator: (value) => _money(value),
          ),
          const SizedBox(height: 16),
          _DateField(
            date: _date,
            now: widget.controller.now,
            enabled: !_busy,
            onChanged: (date) => setState(() => _date = date),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _note,
            enabled: !_busy,
            maxLength: 500,
            decoration: const InputDecoration(labelText: 'Note (optional)'),
            maxLines: 2,
          ),
          _error(_errorText),
        ],
      ),
    ),
  );
}
