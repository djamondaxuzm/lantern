import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_controller.dart';
import '../domain/models.dart';
import '../domain/tax_models.dart';
import '../domain/tax_calculator.dart';
import 'ui_components.dart';

class TaxEstimatePage extends StatefulWidget {
  const TaxEstimatePage({super.key, required this.controller});
  final AppController controller;
  @override
  State<TaxEstimatePage> createState() => _TaxEstimatePageState();
}

class _TaxEstimatePageState extends State<TaxEstimatePage> {
  AppController get c => widget.controller;
  final _form = GlobalKey<FormState>();
  final _scroll = ScrollController();
  final _money = <String, TextEditingController>{
    for (final name in [
      'annual',
      'additional',
      'federal-deductions',
      'state-deductions',
      'federal-paid',
      'state-paid',
      'federal-credits',
      'state-credits',
      'manual-state',
      'profit',
      'business-expenses',
      'spouse-profit',
      'ss-wages',
      'spouse-ss-wages',
      'medicare-wages',
    ])
      name: TextEditingController(text: '0'),
  };
  late int _year;
  late String _workspace;
  late TaxProfile _profile;
  Object? _observedReport;
  TaxIncomeSummary? _income;
  int _loadId = 0, _incomeId = 0, _yearSelectorRevision = 0;
  bool _loading = true, _incomeLoading = false, _saving = false, _dirty = false;
  bool _controllerWasBusy = false;
  String? _loadError, _incomeError, _saveError;
  bool get _busy => _loading || _saving || c.loading || c.saving || c.syncing;
  bool get _joint => _profile.filingStatus == TaxFilingStatus.marriedJoint;
  bool get _manualSelfEmployment =>
      _profile.includeSelfEmployment && !_profile.useIncomeForSelfEmployment;
  bool get _manualState => !calculateTaxEstimate(
    TaxProfile(year: _year, stateCode: _profile.stateCode),
    recordedIncomeMinor: 0,
  ).stateAutomatic;

  @override
  void initState() {
    super.initState();
    _year = supportedTaxYears.firstWhere(
      (year) => year <= c.now.year,
      orElse: () => supportedTaxYears.last,
    );
    _workspace = c.databasePath;
    _observedReport = c.report;
    _profile = TaxProfile(year: _year);
    c.addListener(_controllerChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    c.removeListener(_controllerChanged);
    _loadId++;
    _incomeId++;
    _scroll.dispose();
    for (final value in _money.values) {
      value.dispose();
    }
    super.dispose();
  }

  void _controllerChanged() {
    if (!mounted) return;
    if (_workspace != c.databasePath) {
      _workspace = c.databasePath;
      _observedReport = c.report;
      unawaited(_load());
      return;
    }
    final busy = c.loading || c.saving || c.syncing;
    final changed = !identical(_observedReport, c.report);
    _observedReport = c.report;
    if (!_loading && !busy && (changed || _controllerWasBusy)) {
      unawaited(_refreshIncome());
    }
    _controllerWasBusy = busy;
    setState(() {});
  }

  Future<void> _load() async {
    final id = ++_loadId, year = _year;
    final workspace = _workspace;
    _incomeId++;
    setState(() {
      _loading = true;
      _income = null;
      _loadError = _incomeError = _saveError = null;
      _dirty = false;
      _saving = false;
    });
    try {
      final saved = await c.getTaxProfile(year);
      if (!mounted ||
          id != _loadId ||
          workspace != c.databasePath ||
          year != _year)
        return;
      _apply(saved ?? TaxProfile(year: year));
      await _refreshIncome();
    } catch (_) {
      if (mounted && id == _loadId && workspace == c.databasePath) {
        setState(
          () => _loadError =
              'Saved tax inputs could not load. Retry before making changes.',
        );
      }
    } finally {
      if (mounted && id == _loadId && workspace == c.databasePath) {
        setState(() => _loading = false);
      }
    }
  }

  void _apply(TaxProfile value) {
    _profile = value;
    final values = <String, int?>{
      'annual': value.annualIncomeMinor,
      'additional': value.additionalIncomeMinor,
      'federal-deductions': value.federalDeductionsMinor,
      'state-deductions': value.stateDeductionsMinor,
      'federal-paid': value.federalPaidMinor,
      'state-paid': value.statePaidMinor,
      'federal-credits': value.federalCreditsMinor,
      'state-credits': value.stateCreditsMinor,
      'manual-state': value.manualStateTaxMinor,
      'profit': value.selfEmploymentProfitMinor,
      'business-expenses': value.selfEmploymentExpensesMinor,
      'spouse-profit': value.spouseSelfEmploymentProfitMinor,
      'ss-wages': value.socialSecurityWagesMinor,
      'spouse-ss-wages': value.spouseSocialSecurityWagesMinor,
      'medicare-wages': value.medicareWagesMinor,
    };
    for (final entry in values.entries) {
      _money[entry.key]!.text = entry.value == null
          ? ''
          : _moneyInput(entry.value!);
    }
  }

  Future<void> _refreshIncome() async {
    final id = ++_incomeId, year = _year;
    final workspace = _workspace;
    setState(() {
      _incomeLoading = true;
      _incomeError = null;
    });
    try {
      final income = await c.getTaxIncome(year);
      if (!mounted ||
          id != _incomeId ||
          workspace != c.databasePath ||
          year != _year)
        return;
      setState(() => _income = income);
    } catch (_) {
      if (mounted && id == _incomeId && workspace == c.databasePath) {
        setState(() {
          _income = null;
          _incomeError = 'Recorded income could not refresh. Retry, or enter annual income manually.';
        });
      }
    } finally {
      if (mounted && id == _incomeId && workspace == c.databasePath) {
        setState(() => _incomeLoading = false);
      }
    }
  }

  int _amount(String name) {
    final value = _money[name]!.text.trim();
    return value.isEmpty ? 0 : parseMoneyMinor(value);
  }

  // Retain valid overrides across mode changes without letting inactive text
  // prevent calculation or saving the currently selected mode.
  int _retainedAmount(String name, int saved) {
    try {
      final value = _amount(name);
      return value >= 0 && value <= maxTaxInputMinor ? value : saved;
    } on FormatException {
      return saved;
    }
  }

  TaxProfile _read() => TaxProfile(
    year: _year,
    stateCode: _profile.stateCode,
    filingStatus: _profile.filingStatus,
    useRecordedIncome: _profile.useRecordedIncome,
    annualIncomeMinor: _profile.useRecordedIncome
        ? _profile.annualIncomeMinor
        : _amount('annual'),
    additionalIncomeMinor: _profile.useRecordedIncome
        ? _amount('additional')
        : _profile.additionalIncomeMinor,
    useFederalStandardDeduction: _profile.useFederalStandardDeduction,
    useStateStandardDeduction: _profile.useStateStandardDeduction,
    federalDeductionsMinor: _profile.useFederalStandardDeduction
        ? _profile.federalDeductionsMinor
        : _amount('federal-deductions'),
    stateDeductionsMinor:
        _profile.stateCode != 'CA' || _profile.useStateStandardDeduction
        ? _profile.stateDeductionsMinor
        : _amount('state-deductions'),
    federalPaidMinor: _amount('federal-paid'),
    statePaidMinor: _amount('state-paid'),
    federalCreditsMinor: _amount('federal-credits'),
    stateCreditsMinor: _profile.stateCode == 'CA'
        ? _amount('state-credits')
        : 0,
    manualStateTaxMinor:
        !_manualState || _money['manual-state']!.text.trim().isEmpty
        ? null
        : _amount('manual-state'),
    includeSelfEmployment: _profile.includeSelfEmployment,
    useIncomeForSelfEmployment: _profile.useIncomeForSelfEmployment,
    selfEmploymentExpensesMinor:
        _profile.includeSelfEmployment && _profile.useIncomeForSelfEmployment
        ? _amount('business-expenses')
        : _retainedAmount(
            'business-expenses',
            _profile.selfEmploymentExpensesMinor,
          ),
    selfEmploymentProfitMinor: _manualSelfEmployment
        ? _amount('profit')
        : _retainedAmount('profit', _profile.selfEmploymentProfitMinor),
    spouseSelfEmploymentProfitMinor: _manualSelfEmployment && _joint
        ? _amount('spouse-profit')
        : _joint
        ? _retainedAmount(
            'spouse-profit',
            _profile.spouseSelfEmploymentProfitMinor,
          )
        : 0,
    socialSecurityWagesMinor: _manualSelfEmployment
        ? _amount('ss-wages')
        : _retainedAmount('ss-wages', _profile.socialSecurityWagesMinor),
    spouseSocialSecurityWagesMinor: _manualSelfEmployment && _joint
        ? _amount('spouse-ss-wages')
        : _joint
        ? _retainedAmount(
            'spouse-ss-wages',
            _profile.spouseSocialSecurityWagesMinor,
          )
        : 0,
    medicareWagesMinor: _manualSelfEmployment
        ? _amount('medicare-wages')
        : _retainedAmount('medicare-wages', _profile.medicareWagesMinor),
  );

  void _edit(TaxProfile value) => setState(() {
    _profile = value;
    _dirty = true;
    _saveError = null;
  });

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Discard unsaved tax inputs?'),
            content: const Text(
              'Your last saved inputs will remain available. These edits have not been saved.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Keep editing'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Discard edits'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _changeYear(int year) async {
    if (year == _year || _busy) return;
    final workspace = _workspace, id = _loadId;
    final confirmed = await _confirmDiscard();
    if (!confirmed ||
        !mounted ||
        workspace != c.databasePath ||
        id != _loadId ||
        _busy) {
      if (mounted) setState(() => _yearSelectorRevision++);
      return;
    }
    setState(() => _year = year);
    await _load();
    if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _save() async {
    if (_busy || !(_form.currentState?.validate() ?? false)) return;
    final workspace = _workspace, id = _loadId;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final profile = _read();
      validateTaxProfile(profile);
      if (profile.useRecordedIncome && (_income == null || _incomeLoading)) {
        throw const FormatException('Refresh recorded income before saving.');
      }
      calculateTaxEstimate(
        profile,
        recordedIncomeMinor: _income?.incomeMinor ?? 0,
      );
      if (workspace != c.databasePath) {
        throw const FormatException(
          'The workspace changed. Reopen this estimate.',
        );
      }
      await c.saveTaxProfile(profile);
      if (!mounted || id != _loadId || workspace != c.databasePath) return;
      setState(() {
        _profile = profile;
        _dirty = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Tax inputs saved in this encrypted workspace.'),
        ),
      );
    } catch (error) {
      if (mounted && id == _loadId && workspace == c.databasePath) {
        setState(
          () => _saveError = error is FormatException ? error.message : 'Tax inputs could not be saved. Your previous inputs are unchanged.',
        );
      }
    } finally {
      if (mounted && id == _loadId) setState(() => _saving = false);
    }
  }

  Future<void> _reset() async {
    if (_busy) return;
    final workspace = _workspace, year = _year, id = _loadId;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Reset ' + year.toString() + ' tax inputs?'),
        content: const Text(
          'Remove this year\'s saved assumptions and payments from the calculator. '
          'Transactions, bank connections, and other years stay unchanged.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reset this year'),
          ),
        ],
      ),
    );
    if (!mounted || yes != true || workspace != c.databasePath || id != _loadId)
      return;
    setState(() => _saving = true);
    try {
      await c.deleteTaxProfile(year);
      if (mounted && workspace == c.databasePath && id == _loadId)
        await _load();
    } catch (_) {
      if (mounted && id == _loadId)
        setState(
          () => _saveError = 'This year could not be reset. Please retry.',
        );
    } finally {
      if (mounted && id == _loadId) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    TaxEstimate? result;
    String? calculationError;
    if (!_loading && _loadError == null) {
      if (_profile.useRecordedIncome && (_income == null || _incomeLoading)) {
        calculationError = _incomeError ?? 'Refreshing recorded income...';
      } else {
        try {
          result = calculateTaxEstimate(
            _read(),
            recordedIncomeMinor: _income?.incomeMinor ?? 0,
          );
        } on FormatException catch (error) {
          calculationError = error.message;
        }
      }
    }
    return PopScope(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _saving) return;
        if (await _confirmDiscard() && context.mounted) {
          setState(() => _dirty = false);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) Navigator.pop(context);
          });
        }
      },
      child: Scaffold(
        backgroundColor: canvas,
        appBar: AppBar(
          title: const Text('Tax estimate'),
          actions: [
            IconButton(
              key: const ValueKey('tax-refresh'),
              tooltip: 'Refresh recorded income',
              onPressed: _busy || _incomeLoading ? null : _refreshIncome,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1080),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Plan for your taxes',
                    style: TextStyle(
                      fontSize: 28,
                      color: ink,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'An offline estimate of annual income tax and what remains after payments. '
                    'Tax inputs stay in your encrypted workspace.',
                    style: TextStyle(color: muted, height: 1.5),
                  ),
                  const SizedBox(height: 20),
                  if (!supportedTaxYears.contains(c.now.year)) ...[
                    const Text(
                      'Current-year rules are not available. The latest available tax year is selected; '
                      'it is not a current-year estimate.',
                      style: TextStyle(color: orange, height: 1.5),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(40),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_loadError != null)
                    _TaxSurface(
                      child: EmptyState(
                        title: 'Tax inputs could not load',
                        message: _loadError!,
                        action: OutlinedButton(
                          onPressed: _load,
                          child: const Text('Retry'),
                        ),
                      ),
                    )
                  else
                    Form(
                      key: _form,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _location(),
                          const SizedBox(height: 20),
                          if (result != null)
                            _result(result)
                          else
                            _TaxSurface(
                              child: Text(
                                calculationError ??
                                    'Complete the inputs below.',
                                key: const ValueKey('tax-calculation-error'),
                                style: const TextStyle(
                                  color: orange,
                                  height: 1.5,
                                ),
                              ),
                            ),
                          const SizedBox(height: 20),
                          _incomeCard(),
                          const SizedBox(height: 20),
                          _selfEmployment(result),
                          const SizedBox(height: 20),
                          _deductions(result),
                          const SizedBox(height: 20),
                          _assumptions(result),
                          const SizedBox(height: 20),
                          if (_saveError != null) ...[
                            Text(
                              _saveError!,
                              style: const TextStyle(
                                color: orange,
                                height: 1.5,
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilledButton.icon(
                                key: const ValueKey('tax-save'),
                                onPressed: _busy ? null : _save,
                                icon: const Icon(Icons.save_outlined, size: 18),
                                label: Text(
                                  _saving ? 'Saving...' : 'Save tax inputs',
                                ),
                              ),
                              TextButton(
                                key: const ValueKey('tax-reset'),
                                onPressed: _busy ? null : _reset,
                                child: const Text('Reset this year'),
                              ),
                              Text(
                                _dirty
                                    ? 'Unsaved changes'
                                    : 'No unsaved changes',
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _location() => _TaxSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle(
          'Year and location',
          subtitle: 'U.S. personal tax years run January 1 through December 31. Select your full-year residence.',
        ),
        const SizedBox(height: 20),
        _fields([
          DropdownButtonFormField<int>(
            key: ValueKey(
              'tax-year-' +
                  _year.toString() +
                  '-' +
                  _yearSelectorRevision.toString(),
            ),
            initialValue: _year,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Tax year'),
            items: [
              for (final year in supportedTaxYears)
                DropdownMenuItem(value: year, child: Text(year.toString())),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value != null) unawaited(_changeYear(value));
                  },
          ),
          DropdownButtonFormField<String>(
            key: ValueKey('tax-state-' + _profile.stateCode),
            initialValue: _profile.stateCode,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'State of residence'),
            items: [
              for (final entry in taxStates.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text(entry.value, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value == null) return;
                    _money['manual-state']!.clear();
                    for (final name in [
                      'state-paid',
                      'state-credits',
                      'state-deductions',
                    ]) {
                      _money[name]!.text = '0';
                    }
                    _edit(
                      _profile.copyWith(
                        stateCode: value,
                        manualStateTaxMinor: null,
                      ),
                    );
                  },
          ),
          DropdownButtonFormField<TaxFilingStatus>(
            key: ValueKey('tax-status-' + _profile.filingStatus.name),
            initialValue: _profile.filingStatus,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Filing status'),
            items: [
              for (final value in TaxFilingStatus.values)
                DropdownMenuItem(
                  value: value,
                  child: Text(
                    taxFilingStatusLabel(value),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value != null)
                      _edit(_profile.copyWith(filingStatus: value));
                  },
          ),
        ]),
      ],
    ),
  );

  Widget _incomeCard() => _TaxSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('Income used by this estimate'),
        const SizedBox(height: 16),
        DropdownButtonFormField<bool>(
          key: ValueKey(
            'tax-income-mode-' + _profile.useRecordedIncome.toString(),
          ),
          initialValue: _profile.useRecordedIncome,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Income source'),
          items: const [
            DropdownMenuItem(
              value: true,
              child: Text('Recorded income + additional'),
            ),
            DropdownMenuItem(
              value: false,
              child: Text('Enter annual income manually'),
            ),
          ],
          onChanged: _busy
              ? null
              : (value) {
                  if (value != null)
                    _edit(_profile.copyWith(useRecordedIncome: value));
                },
        ),
        const SizedBox(height: 16),
        if (_profile.useRecordedIncome) ...[
          Text(
            _income == null
                ? 'Recorded income unavailable'
                : formatMoney(_income!.incomeMinor) +
                      ' recorded in ' +
                      _year.toString(),
            key: const ValueKey('tax-recorded-income'),
            style: const TextStyle(
              color: ink,
              fontSize: 22,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'All posted entries classified as income are treated as taxable, after reversals. '
            'Recognized transfers, pending entries, excluded duplicates, and entries needing review are excluded. '
            'No automatic annualization is applied.',
            style: TextStyle(color: muted, fontSize: 12, height: 1.6),
          ),
          if (_income != null &&
              (_income!.pendingCount > 0 || _income!.reviewCount > 0))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _income!.pendingCount.toString() +
                    ' pending income entries and ' +
                    _income!.reviewCount.toString() +
                    ' entries needing review are excluded.',
                style: const TextStyle(
                  color: orange,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
            ),
          if (_incomeError != null)
            Text(
              _incomeError!,
              style: const TextStyle(color: orange, height: 1.5),
            ),
          const SizedBox(height: 16),
          _field(
            'additional',
            'Additional annual taxable income',
            help:
                'Income not recorded here, including the rest of the year. '
                'Use gross taxable wages; net paychecks can understate income.',
          ),
          if (_income != null)
            ExpansionTile(
              key: const ValueKey('tax-income-breakdown'),
              tilePadding: EdgeInsets.zero,
              title: const Text(
                'Review included income',
                style: TextStyle(fontSize: 14),
              ),
              subtitle: Text(
                _income!.entryCount.toString() + ' included entries',
                style: const TextStyle(color: muted, fontSize: 12),
              ),
              children: [
                if (_income!.categories.isEmpty)
                  const Text(
                    'No posted income is recorded for this year.',
                    style: TextStyle(color: muted),
                  ),
                for (final value in _income!.categories)
                  _line(value.category, value.incomeMinor),
              ],
            ),
        ] else
          _field(
            'annual',
            'Annual income before deductions',
            help: 'Full-year taxable income, including business profit. Replaces recorded and additional income.',
          ),
      ],
    ),
  );

  Widget _deductions(TaxEstimate? result) {
    // Coverage is determined by the calculator, even while another field is invalid.
    final coverage =
        result ??
        calculateTaxEstimate(
          TaxProfile(year: _year, stateCode: _profile.stateCode),
          recordedIncomeMinor: 0,
        );
    return _TaxSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionTitle(
            'Deductions and payments',
            subtitle: 'Custom deduction totals replace the standard deduction. Federal and state totals are separate.',
          ),
          const SizedBox(height: 16),
          CheckboxListTile(
            key: const ValueKey('tax-standard-federal'),
            contentPadding: EdgeInsets.zero,
            value: _profile.useFederalStandardDeduction,
            onChanged: _busy
                ? null
                : (value) => _edit(
                    _profile.copyWith(useFederalStandardDeduction: value!),
                  ),
            title: const Text('Use basic federal standard deduction'),
            subtitle: Text(
              formatMoney(
                federalStandardDeductionMinor(_year, _profile.filingStatus),
              ),
            ),
            controlAffinity: ListTileControlAffinity.leading,
          ),
          if (!_profile.useFederalStandardDeduction) ...[
            const SizedBox(height: 12),
            _field(
              'federal-deductions',
              'Total federal deductions',
              help: 'Exclude business expenses entered above and the automatic half-self-employment-tax deduction.',
            ),
          ],
          if (_profile.stateCode == 'CA') ...[
            const SizedBox(height: 12),
            CheckboxListTile(
              key: const ValueKey('tax-standard-state'),
              contentPadding: EdgeInsets.zero,
              value: _profile.useStateStandardDeduction,
              onChanged: _busy
                  ? null
                  : (value) => _edit(
                      _profile.copyWith(useStateStandardDeduction: value!),
                    ),
              title: const Text('Use basic California standard deduction'),
              subtitle: Text(
                formatMoney(
                  californiaStandardDeductionMinor(
                    _year,
                    _profile.filingStatus,
                  ),
                ),
              ),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            if (!_profile.useStateStandardDeduction) ...[
              const SizedBox(height: 12),
              _field(
                'state-deductions',
                'Total California deductions',
                help: 'Exclude business expenses entered above and the automatic half-self-employment-tax deduction.',
              ),
            ],
          ] else if (!coverage.stateAutomatic) ...[
            const SizedBox(height: 16),
            const Text(
              'Lantern calculates federal and enabled self-employment taxes automatically. '
              'Automatic income-tax rules for this state are not yet available. The manual state '
              'amount below is an optional fallback; until provided, the combined total is incomplete.',
              key: ValueKey('tax-state-unavailable'),
              style: TextStyle(color: orange, height: 1.5, fontSize: 13),
            ),
            const SizedBox(height: 14),
            _field(
              'manual-state',
              'Annual state tax (manual)',
              help: 'After deductions and credits, before payments. Enter 0 only if verified.',
              allowEmpty: true,
            ),
          ],
          const SizedBox(height: 20),
          _fields([
            _field(
              'federal-paid',
              'Federal withholding + payments',
              help: 'Income-tax withholding and estimated payments. Exclude regular payroll Social Security/Medicare.',
            ),
            _field(
              'state-paid',
              'State withholding + payments',
              help: 'For this state and year only.',
            ),
          ]),
          ExpansionTile(
            key: const ValueKey('tax-credits'),
            tilePadding: EdgeInsets.zero,
            title: const Text(
              'Optional tax credits',
              style: TextStyle(fontSize: 14),
            ),
            subtitle: const Text(
              'Nonrefundable income-tax credits only',
              style: TextStyle(color: muted, fontSize: 12),
            ),
            children: [
              const Padding(
                padding: EdgeInsets.only(bottom: 16),
                child: Text(
                  'Enter verified eligible credits. These reduce income tax to zero; '
                  'they do not create a refund or reduce self-employment tax. Refundable credits are excluded.',
                  style: TextStyle(color: muted, height: 1.5, fontSize: 12),
                ),
              ),
              _fields([
                _field('federal-credits', 'Federal nonrefundable credits'),
                if (_profile.stateCode == 'CA')
                  _field(
                    'state-credits',
                    'California nonrefundable credits',
                    help: 'Include eligible exemption credits here; eligibility and phaseouts are not automatic.',
                  ),
              ]),
            ],
          ),
        ],
      ),
    );
  }

  Widget _selfEmployment(TaxEstimate? result) => _TaxSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('tax-self-employment'),
          contentPadding: EdgeInsets.zero,
          value: _profile.includeSelfEmployment,
          onChanged: _busy
              ? null
              : (value) =>
                    _edit(_profile.copyWith(includeSelfEmployment: value)),
          title: const Text('Include self-employment tax'),
          subtitle: const Text(
            'Lantern calculates this tax from your income. You do not enter the tax amount.',
            style: TextStyle(color: muted, height: 1.5),
          ),
        ),
        if (_profile.includeSelfEmployment) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<bool>(
            key: ValueKey(
              'tax-se-mode-' + _profile.useIncomeForSelfEmployment.toString(),
            ),
            initialValue: _profile.useIncomeForSelfEmployment,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Business income source',
            ),
            items: const [
              DropdownMenuItem(
                value: true,
                child: Text(
                  'Use my income automatically',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              DropdownMenuItem(
                value: false,
                child: Text(
                  'Enter business portion / mixed income',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value != null)
                      _edit(
                        _profile.copyWith(useIncomeForSelfEmployment: value),
                      );
                  },
          ),
          const SizedBox(height: 16),
          if (_profile.useIncomeForSelfEmployment) ...[
            const Text(
              'Treats all income above as your business income and updates when income changes. '
              'Choose mixed income if it includes wages, interest, or your spouse’s earnings.',
              key: ValueKey('tax-se-auto-assumption'),
              style: TextStyle(color: muted, fontSize: 12, height: 1.6),
            ),
            const SizedBox(height: 16),
            _field(
              'business-expenses',
              'Business expenses to subtract (optional)',
              help: 'Only expenses not already deducted from the selected income. Personal spending and the standard deduction are not business expenses.',
            ),
            const SizedBox(height: 12),
            const Text(
              'These expenses reduce both business profit and federal/California income. '
              'Do not enter them again under personal deductions. The standard deduction '
              'does not reduce self-employment profit.',
              style: TextStyle(color: muted, fontSize: 12, height: 1.6),
            ),
          ] else ...[
            if (result != null &&
                result.incomeMinor > 0 &&
                result.selfEmploymentProfitMinor == 0) ...[
              const Text(
                r'Self-employment tax is $0 because the manual business-profit amount is $0. '
                'If all income above is your business income, switch to automatic income below.',
                key: ValueKey('tax-se-manual-zero'),
                style: TextStyle(color: orange, fontSize: 13, height: 1.5),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('tax-se-use-income'),
                  onPressed: _busy
                      ? null
                      : () => _edit(
                          _profile.copyWith(useIncomeForSelfEmployment: true),
                        ),
                  child: const Text('Use my income automatically'),
                ),
              ),
              const SizedBox(height: 12),
            ],
            const Text(
              'Use this mode for wages plus business income, separate spouse profits, or a '
              'specific net-profit override. Existing saved manual inputs stay in this mode '
              'until you choose automatic income. Profit below must already be in the income '
              'total above; it is not added again. Enter net profit after business expenses, '
              'before personal deductions. If the income total still contains gross receipts, '
              'adjust it separately to reflect net profit.',
              style: TextStyle(color: muted, fontSize: 12, height: 1.6),
            ),
            const SizedBox(height: 16),
            _fields([
              _field('profit', 'Your annual net business profit'),
              _field(
                'ss-wages',
                'Your Social Security wages',
                help: 'W-2 box 3 total, used against the wage cap.',
              ),
              if (_joint) ...[
                _field('spouse-profit', 'Spouse annual net business profit'),
                _field('spouse-ss-wages', 'Spouse Social Security wages'),
              ],
              _field(
                'medicare-wages',
                'Combined Medicare wages',
                help: 'W-2 box 5, including spouse if filing jointly. Used for Additional Medicare tax.',
              ),
            ]),
          ],
          if (result != null) ...[
            const SizedBox(height: 20),
            _fields([
              _number(
                'Business profit used',
                result.selfEmploymentProfitMinor,
                'tax-se-profit',
              ),
              _number(
                'Calculated self-employment tax',
                result.selfEmploymentTaxMinor,
                'tax-se-tax',
              ),
            ]),
            const SizedBox(height: 12),
            const Text(
              'This tax is included in the federal estimate above. Half of regular '
              'self-employment tax is deducted automatically from federal and California income.',
              style: TextStyle(color: muted, fontSize: 12, height: 1.6),
            ),
          ],
        ] else
          const Text(
            'Self-employment tax is excluded while this option is off.',
            style: TextStyle(color: muted, fontSize: 12, height: 1.5),
          ),
      ],
    ),
  );

  Widget _result(TaxEstimate value) {
    final state = value.stateBalanceMinor, total = value.totalTaxMinor;
    final int? owed = state == null
        ? null
        : math.max<int>(0, value.federalBalanceMinor) + math.max<int>(0, state);
    final int? overpaid = state == null
        ? null
        : math.max<int>(0, -value.federalBalanceMinor) +
              math.max<int>(0, -state);
    return _TaxSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(
            total == null
                ? 'Federal estimate - state amount needed'
                : 'Your ' + _year.toString() + ' tax estimate',
            subtitle:
                'Based on ' +
                formatMoney(value.incomeMinor) +
                (value.selfEmploymentExpensesMinor > 0
                    ? ' of income after the business expenses entered below.'
                    : _profile.useRecordedIncome
                    ? ' of recorded income and additions.'
                    : ' of entered annual income.'),
          ),
          const SizedBox(height: 22),
          _fields([
            _number(
              total == null ? 'Federal tax subtotal' : 'Estimated annual tax',
              total ?? value.federalTaxMinor,
              'tax-total',
            ),
            if (owed != null)
              _number('Still to pay', owed, 'tax-owed', color: orange),
            if (overpaid != null && overpaid > 0)
              _number(
                'Possible overpayment',
                overpaid,
                'tax-overpayment',
                color: teal,
              ),
          ]),
          const SizedBox(height: 20),
          _authority(
            'Federal',
            value.federalTaxMinor,
            value.federalBalanceMinor,
            'federal',
          ),
          const SizedBox(height: 14),
          if (state != null)
            _authority(
              taxStates[_profile.stateCode]!,
              value.stateTaxMinor!,
              state,
              'state',
            )
          else
            const Text(
              'State tax is not included yet. The federal subtotal is not your total tax bill.',
              style: TextStyle(color: orange, fontSize: 13, height: 1.5),
            ),
          const SizedBox(height: 14),
          const Text(
            'A possible federal refund does not pay a state bill, or vice versa. '
            'Amounts still owed stay separate. Lantern does not send payments.',
            style: TextStyle(color: muted, fontSize: 12, height: 1.5),
          ),
          ExpansionTile(
            key: const ValueKey('tax-breakdown'),
            tilePadding: EdgeInsets.zero,
            title: const Text(
              'See the calculation',
              style: TextStyle(fontSize: 14),
            ),
            children: [
              _line('Annual income', value.incomeMinor),
              if (_profile.includeSelfEmployment) ...[
                if (value.selfEmploymentExpensesMinor > 0)
                  _line(
                    'Business expenses already subtracted',
                    value.selfEmploymentExpensesMinor,
                  ),
                _line(
                  'Business profit used for self-employment',
                  value.selfEmploymentProfitMinor,
                ),
              ],
              _line('Federal deductions', value.federalDeductionMinor),
              if (_profile.includeSelfEmployment)
                _line(
                  'Automatic half-SE-tax deduction',
                  value.selfEmploymentDeductionMinor,
                ),
              _line('Federal taxable income', value.federalTaxableMinor),
              _line(
                'Federal income tax after entered credits',
                value.federalIncomeTaxMinor,
              ),
              if (_profile.includeSelfEmployment) ...[
                _line('Self-employment tax', value.selfEmploymentTaxMinor),
                _line(
                  'Additional Medicare tax',
                  value.additionalMedicareTaxMinor,
                ),
              ],
              if (_profile.stateCode == 'CA') ...[
                _line('State deductions', value.stateDeductionMinor),
                _line('State taxable income', value.stateTaxableMinor),
                _line(
                  'State income tax after entered credits',
                  value.stateIncomeTaxMinor!,
                ),
                if (value.stateTaxMinor! > value.stateIncomeTaxMinor!)
                  _line(
                    'California high-income surcharge',
                    value.stateTaxMinor! - value.stateIncomeTaxMinor!,
                  ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _authority(String label, int tax, int balance, String id) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: canvas,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: const TextStyle(fontWeight: FontWeight.w700, color: ink),
        ),
        const SizedBox(height: 6),
        Text(
          'Annual estimate: ' + formatMoney(tax),
          style: const TextStyle(color: muted, height: 1.5),
        ),
        const SizedBox(height: 5),
        Text(
          balance > 0
              ? 'Estimated still owed: ' + formatMoney(balance)
              : balance < 0
              ? 'Possible overpayment: ' + formatMoney(-balance)
              : 'Estimated remaining: ' + formatMoney(0),
          key: ValueKey('tax-' + id + '-balance'),
          style: TextStyle(
            color: balance > 0 ? orange : teal,
            fontWeight: FontWeight.w600,
            height: 1.5,
          ),
        ),
      ],
    ),
  );

  Widget _assumptions(TaxEstimate? result) => _TaxSurface(
    child: ExpansionTile(
      key: const ValueKey('tax-assumptions'),
      tilePadding: EdgeInsets.zero,
      title: const Text(
        'Assumptions, coverage and sources',
        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      subtitle: const Text(
        'Planning estimate, not a prepared tax return',
        style: TextStyle(color: muted, fontSize: 12),
      ),
      children: [
        const Text(
          'Published rate schedules estimate ordinary income tax. All recorded income is assumed '
          'taxable at ordinary rates. Bank data does not establish gross wages, withholding, tax basis or '
          'deductibility. Review misclassified transfers, gifts and loan proceeds in Transactions. '
          'Incomplete history means an incomplete income total.',
          style: TextStyle(color: muted, fontSize: 12, height: 1.6),
        ),
        const SizedBox(height: 12),
        const Text(
          'Full-year U.S. residents only. Multi-state allocation, local taxes, capital-gains rates, '
          'AMT, refundable credits, QBI, dependent rules, age/blindness additions and penalties are not '
          'automatically calculated. Tax-table rounding may differ from this bracket-based estimate.',
          style: TextStyle(color: muted, fontSize: 12, height: 1.6),
        ),
        if (result != null)
          for (final note in result.notes)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                note,
                style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
              ),
            ),
        const SizedBox(height: 12),
        for (final source in taxRuleSources.entries)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => _source(source.value),
              child: Text(source.key),
            ),
          ),
      ],
    ),
  );

  Future<void> _source(String value) async {
    try {
      if (await launchUrl(
        Uri.parse(value),
        mode: LaunchMode.externalApplication,
      ))
        return;
    } catch (_) {}
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open this source: ' + value)),
      );
  }

  Widget _field(
    String id,
    String label, {
    String? help,
    bool allowEmpty = false,
  }) => TextFormField(
    key: ValueKey('tax-' + id),
    controller: _money[id],
    enabled: !_busy,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    decoration: InputDecoration(
      labelText: label,
      prefixText: '\$ ',
      suffixText: 'USD',
      helperText: help,
      helperMaxLines: 6,
      errorMaxLines: 3,
    ),
    validator: (value) {
      if (allowEmpty && (value == null || value.trim().isEmpty)) return null;
      try {
        final amount = parseMoneyMinor(
          value == null || value.trim().isEmpty ? '0' : value,
        );
        if (amount < 0) return 'Enter zero or a positive amount.';
      } on FormatException catch (error) {
        return error.message;
      }
      return null;
    },
    onChanged: (_) => setState(() {
      _dirty = true;
      _saveError = null;
    }),
  );

  Widget _fields(List<Widget> fields) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth >= 690
          ? (constraints.maxWidth - 20) / 2
          : constraints.maxWidth;
      return Wrap(
        spacing: 20,
        runSpacing: 20,
        children: [
          for (final field in fields) SizedBox(width: width, child: field),
        ],
      );
    },
  );

  Widget _number(String label, int amount, String id, {Color color = ink}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: muted, fontSize: 13)),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              formatMoney(amount),
              key: ValueKey(id),
              style: TextStyle(
                color: color,
                fontSize: 30,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      );

  Widget _line(String label, int amount) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            formatMoney(amount),
            textAlign: TextAlign.right,
            style: const TextStyle(color: ink, fontSize: 12, height: 1.5),
          ),
        ),
      ],
    ),
  );
}

String _moneyInput(int value) =>
    (value ~/ 100).toString() +
    '.' +
    (value.abs() % 100).toString().padLeft(2, '0');

// ListTile ink needs a Material surface inside the opaque card decoration.
class _TaxSurface extends StatelessWidget {
  const _TaxSurface({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Surface(
    child: Material(type: MaterialType.transparency, child: child),
  );
}
