enum CategoryMatchMode { exact, contains }

enum CategoryOrigin { manual, file, provider, uncategorized, rule, unlocked }

class CategoryRule {
  const CategoryRule({
    this.id = '',
    required this.name,
    required this.merchantText,
    required this.category,
    this.matchMode = CategoryMatchMode.contains,
    this.accountId,
    this.enabled = true,
    this.priority = 0,
    this.revision = 0,
  });
  final String id, name, merchantText, category;
  final CategoryMatchMode matchMode;
  final String? accountId;
  final bool enabled;
  final int priority, revision;
}

final _merchantWhitespace = RegExp(r'\s+');
String normalizeMerchant(String value) =>
    value.trim().toLowerCase().replaceAll(_merchantWhitespace, ' ');

/// Literal matching only; merchant text is never treated as SQL or a regex.
CategoryRule? matchingCategoryRule(
  Iterable<CategoryRule> orderedRules,
  String accountId,
  String merchant,
) => CategoryRuleMatcher(orderedRules).match(accountId, merchant);

class CategoryRuleMatcher {
  CategoryRuleMatcher(Iterable<CategoryRule> rules)
    : _rules = [
        for (final rule in rules)
          if (rule.enabled) (rule, normalizeMerchant(rule.merchantText)),
      ];
  final List<(CategoryRule, String)> _rules;
  CategoryRule? match(String accountId, String merchant) {
    if (_rules.isEmpty) return null;
    final normalized = normalizeMerchant(merchant);
    for (final (rule, pattern) in _rules) {
      if (!rule.enabled ||
          (rule.accountId != null && rule.accountId != accountId))
        continue;
      if (pattern.isEmpty) continue;
      if (rule.matchMode == CategoryMatchMode.exact
          ? normalized == pattern
          : normalized.contains(pattern))
        return rule;
    }
    return null;
  }
}

class CategoryRuleChange {
  const CategoryRuleChange({
    required this.entryId,
    required this.occurredOn,
    required this.payee,
    required this.amountMinor,
    required this.oldCategory,
    required this.newCategory,
    required this.ruleId,
    required this.ruleName,
  });
  final String entryId, payee, oldCategory, newCategory, ruleId, ruleName;
  final DateTime occurredOn;
  final int amountMinor;
}

class CategoryRulePreview {
  const CategoryRulePreview({
    required this.id,
    required this.changes,
    required this.protectedCount,
    required this.unchangedCount,
  });
  final String id;
  final List<CategoryRuleChange> changes;
  final int protectedCount, unchangedCount;
}

bool categoryOriginLocked(CategoryOrigin origin) =>
    origin == CategoryOrigin.manual || origin == CategoryOrigin.file;
