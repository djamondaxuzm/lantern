import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import '../domain/models.dart';

List<String> categorySuggestions(AppController controller, {FlowKind? kind}) {
  final values = <String>[
    ...controller.categoryRules.map((rule) => rule.category),
    ...controller.report.categories.map((category) => category.category),
    ...controller.entries.map((entry) => entry.category),
    if (kind == null || kind == FlowKind.expense) ...[
      'Housing',
      'Groceries',
      'Dining',
      'Transportation',
      'Shopping',
      'Utilities',
      'Health',
      'Entertainment',
      'Personal care',
      'Travel',
      'Insurance',
      'Education',
      'Fees',
      'Other',
    ],
    if (kind == null || kind == FlowKind.income) ...[
      'Income',
      'Salary',
      'Freelance',
      'Interest',
      'Other income',
    ],
    if (kind == null || kind == FlowKind.transfer) 'Transfer',
  ];
  final unique = <String, String>{};
  for (final value in values) {
    final clean = value.trim();
    if (clean.isNotEmpty) unique.putIfAbsent(clean.toLowerCase(), () => clean);
  }
  return unique.values.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// Existing labels remain discoverable while any custom label can be entered.
class CategoryField extends StatefulWidget {
  const CategoryField({
    super.key,
    required this.controller,
    required this.suggestions,
    this.enabled = true,
    this.fieldKey,
  });
  final TextEditingController controller;
  final List<String> suggestions;
  final bool enabled;
  final Key? fieldKey;
  @override
  State<CategoryField> createState() => _CategoryFieldState();
}

class _CategoryFieldState extends State<CategoryField> {
  final _focus = FocusNode();
  OptionsViewOpenDirection _direction = OptionsViewOpenDirection.up;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_chooseDirection);
  }

  void _chooseDirection() {
    if (!_focus.hasFocus) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    // Prefer the space above a dialog field so suggestions never sit over its
    // footer. A field near the top edge still needs a usable downward menu.
    final next = box.localToGlobal(Offset.zero).dy >= 100
        ? OptionsViewOpenDirection.up
        : OptionsViewOpenDirection.down;
    if (next != _direction) setState(() => _direction = next);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => RawAutocomplete<String>(
      textEditingController: widget.controller,
      focusNode: _focus,
      optionsViewOpenDirection: _direction,
      onSelected: (_) => _focus.unfocus(),
      optionsBuilder: (value) {
        if (!widget.enabled) return const Iterable<String>.empty();
        final query = value.text.trim().toLowerCase();
        // A complete known label needs no redundant suggestion; keep the
        // dialog's action buttons clear while the user saves their correction.
        if (query.isNotEmpty &&
            widget.suggestions.any((label) => label.toLowerCase() == query)) {
          return const Iterable<String>.empty();
        }
        return widget.suggestions
            .where(
              (category) =>
                  query.isEmpty || category.toLowerCase().contains(query),
            )
            .take(12);
      },
      fieldViewBuilder: (context, controller, focus, onSubmit) => TextFormField(
        key: widget.fieldKey,
        controller: controller,
        focusNode: focus,
        enabled: widget.enabled,
        maxLength: 80,
        decoration: InputDecoration(
          labelText: 'Category',
          helperText: 'Choose an existing category or type your own.',
          counterText: '',
          suffixIcon: PopupMenuButton<String>(
            enabled: widget.enabled,
            tooltip: 'Browse categories',
            icon: const Icon(Icons.expand_more),
            onSelected: (value) {
              controller.text = value;
              focus.unfocus();
            },
            itemBuilder: (_) => [
              for (final category in widget.suggestions)
                PopupMenuItem(value: category, child: Text(category)),
            ],
          ),
        ),
        validator: (value) => value == null || value.trim().isEmpty
            ? 'Please enter a category.'
            : null,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.next,
        onTapOutside: (_) => focus.unfocus(),
        onFieldSubmitted: (_) => onSubmit(),
      ),
      optionsViewBuilder: (context, select, options) => Align(
        alignment: _direction == OptionsViewOpenDirection.up
            ? Alignment.bottomLeft
            : Alignment.topLeft,
        child: Material(
          elevation: 6,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: constraints.maxWidth,
              maxHeight: 210,
            ),
            child: ListView.builder(
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              itemCount: options.length,
              itemBuilder: (context, index) {
                final option = options.elementAt(index);
                return ListTile(
                  dense: true,
                  selected: AutocompleteHighlightedOption.of(context) == index,
                  title: Text(option),
                  onTap: () => select(option),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
}
