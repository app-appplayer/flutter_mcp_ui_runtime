import '../utils/mcp_logger.dart';

/// Validation result per MCP UI DSL v1.1 spec
class ValidationResult {
  final bool isValid;
  final String? message;
  final Map<String, dynamic>? details;

  const ValidationResult({
    required this.isValid,
    this.message,
    this.details,
  });

  static const ValidationResult valid = ValidationResult(isValid: true);

  factory ValidationResult.invalid(String message,
      {Map<String, dynamic>? details}) {
    return ValidationResult(
      isValid: false,
      message: message,
      details: details,
    );
  }

  /// Create a pending result for async validation in progress.
  /// Represented as invalid with details: {'isPending': true}.
  factory ValidationResult.pending([String? message]) {
    return ValidationResult(
      isValid: false,
      message: message,
      details: const {'isPending': true},
    );
  }

  /// Whether this result represents an in-progress async validation.
  bool get isPending => details?['isPending'] == true;
}

/// Validation rule types
enum ValidationRuleType {
  required,
  minLength,
  maxLength,
  pattern,
  email,
  url,
  min,
  max,
  oneOf,
  match,
  custom,
  async,
  // Published rules, absent here until 1.4.1, so a
  // document declaring them parsed to nothing and the field validated
  // against an empty rule set.
  phone,
  number,
  integer,
  date,
}

/// Validation rule
class ValidationRule {
  final ValidationRuleType type;
  final dynamic value;
  final String? message;

  const ValidationRule({
    required this.type,
    this.value,
    this.message,
  });
}

/// Validation engine for MCP UI DSL v1.0
class ValidationEngine {
  static final MCPLogger _logger = MCPLogger('ValidationEngine');

  static final RegExp _control =
      RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]');

  /// [text] as a field with this `validation` hands it over: with `sanitize`,
  /// without what its `kind` has no use for (spec 07 §7.2.1).
  static String sanitized(String text, dynamic validation) {
    if (validation is! Map || validation['sanitize'] != true) return text;
    final clean = text.replaceAll(_control, '').trim();
    return switch (validation['kind']) {
      'email' || 'url' => clean.replaceAll(RegExp(r'\s'), ''),
      'number' => clean.replaceAll(RegExp(r'[\s,]'), ''),
      'phone' => (clean.startsWith('+') ? '+' : '') +
          clean.replaceAll(RegExp('[^0-9]'), ''),
      _ => clean,
    };
  }

  /// Parses a `validation` definition into rules.
  ///
  /// A rule with no `message` takes the word [words] answers for
  /// `validation.<rule>` (spec 12 §12.11), with `{value}` replaced by the
  /// rule's limit. The runtime carries no message of its own: with no
  /// [words], or no word for the key, the message is the empty string and
  /// the rule still rejects.
  static List<ValidationRule> parseValidation(
    dynamic validation, {
    String Function(String key)? words,
  }) {
    if (validation == null) return [];

    String word(String key, [Object? limit]) {
      final found = words?.call(key) ?? '';
      return limit == null ? found : found.replaceAll('{value}', '$limit');
    }

    final rules = <ValidationRule>[];

    // Handle array format (shape B).
    if (validation is List) {
      for (final rule in validation) {
        if (rule is Map<String, dynamic>) {
          // The key is named `rule`. This engine only ever read `type`,
          // so every array written to the published spec parsed to nothing —
          // silently, because the switch has no default and an empty rule
          // set validates everything. `type` stays accepted: it is what
          // shipped, and documents using it validate today.
          final type = (rule['rule'] ?? rule['type']) as String?;
          final message = rule['message'] as String?;

          switch (type) {
            case 'required':
              rules.add(ValidationRule(
                type: ValidationRuleType.required,
                message: message ?? word('validation.required'),
              ));
              break;
            case 'email':
              rules.add(ValidationRule(
                type: ValidationRuleType.email,
                message: message ?? word('validation.email'),
              ));
              break;
            case 'minLength':
              rules.add(ValidationRule(
                type: ValidationRuleType.minLength,
                value: rule['value'] ?? rule['minLength'],
                message: message ??
                    word('validation.minLength', rule['value'] ?? rule['minLength']),
              ));
              break;
            case 'maxLength':
              rules.add(ValidationRule(
                type: ValidationRuleType.maxLength,
                value: rule['value'] ?? rule['maxLength'],
                message: message ??
                    word('validation.maxLength', rule['value'] ?? rule['maxLength']),
              ));
              break;
            case 'pattern':
              rules.add(ValidationRule(
                type: ValidationRuleType.pattern,
                value: rule['value'] ?? rule['pattern'],
                message: message ?? word('validation.pattern'),
              ));
              break;
            case 'min':
              rules.add(ValidationRule(
                type: ValidationRuleType.min,
                value: rule['value'] ?? rule['min'],
                message: message ??
                    word('validation.min', rule['value'] ?? rule['min']),
              ));
              break;
            case 'max':
              rules.add(ValidationRule(
                type: ValidationRuleType.max,
                value: rule['value'] ?? rule['max'],
                message: message ??
                    word('validation.max', rule['value'] ?? rule['max']),
              ));
              break;
            case 'url':
              rules.add(ValidationRule(
                type: ValidationRuleType.url,
                message: message ?? word('validation.url'),
              ));
              break;
            case 'oneOf':
              rules.add(ValidationRule(
                type: ValidationRuleType.oneOf,
                value: rule['value'] ?? rule['oneOf'] ?? rule['values'],
                message: message ?? word('validation.oneOf'),
              ));
              break;
            case 'match':
              rules.add(ValidationRule(
                type: ValidationRuleType.match,
                value: rule['field'],
                message: message ?? word('validation.match'),
              ));
              break;
            case 'custom':
              rules.add(ValidationRule(
                type: ValidationRuleType.custom,
                value: rule['value'] ?? rule['validator'],
                message: message ?? word('validation.failed'),
              ));
              break;
            case 'async':
              rules.add(ValidationRule(
                type: ValidationRuleType.async,
                value: rule['value'] ?? rule['validator'] ?? rule['url'],
                message: message ?? word('validation.failed'),
              ));
              break;
            case 'phone':
              rules.add(ValidationRule(
                type: ValidationRuleType.phone,
                message: message ?? word('validation.phone'),
              ));
              break;
            case 'number':
              rules.add(ValidationRule(
                type: ValidationRuleType.number,
                message: message ?? word('validation.number'),
              ));
              break;
            case 'integer':
              rules.add(ValidationRule(
                type: ValidationRuleType.integer,
                message: message ?? word('validation.integer'),
              ));
              break;
            case 'date':
              rules.add(ValidationRule(
                type: ValidationRuleType.date,
                message: message ?? word('validation.date'),
              ));
              break;
            default:
              // A rule nobody parses is a constraint the author believes is
              // being applied. Saying so is the difference between a typo
              // and a field that quietly accepts anything.
              _logger.warning(
                  'validation: unknown rule "$type" — no constraint applied.');
          }
        }
      }
      return rules;
    }

    // Shape A — the constraint object. Runtimes MUST
    // support both shapes; this branch used to log "legacy format" and return
    // nothing, so a sanitization-oriented block validated against no rules at
    // all. Each declared constraint becomes one rule, in the order the
    // section lists them.
    if (validation is! Map<String, dynamic>) return [];

    final message = validation['message'] as String?;
    final kind = validation['kind'] as String?;
    switch (kind) {
      case 'email':
        rules.add(ValidationRule(
            type: ValidationRuleType.email,
            message: message ?? word('validation.email')));
        break;
      case 'url':
        rules.add(ValidationRule(
            type: ValidationRuleType.url, message: message ?? word('validation.url')));
        break;
      case 'phone':
        rules.add(ValidationRule(
            type: ValidationRuleType.phone,
            message: message ?? word('validation.phone')));
        break;
      case 'number':
        rules.add(ValidationRule(
            type: ValidationRuleType.number,
            message: message ?? word('validation.number')));
        break;
      case 'date':
        rules.add(ValidationRule(
            type: ValidationRuleType.date,
            message: message ?? word('validation.date')));
        break;
      case 'text':
      case null:
        // `text` declares no constraint of its own; the sibling fields carry
        // it. `sanitize` is a normalization hint, not a rejection rule.
        break;
      default:
        _logger.warning(
            'validation: unknown kind "$kind" — no constraint applied.');
    }
    final maxLength = validation['maxLength'];
    if (maxLength is num) {
      rules.add(ValidationRule(
        type: ValidationRuleType.maxLength,
        value: maxLength.toInt(),
        message: message ?? word('validation.maxLength', maxLength.toInt()),
      ));
    }
    final pattern = validation['pattern'];
    if (pattern is String) {
      rules.add(ValidationRule(
        type: ValidationRuleType.pattern,
        value: pattern,
        message: message ?? word('validation.pattern'),
      ));
    }
    return rules;
  }

  /// Validate a value against rules
  static ValidationResult validate(dynamic value, List<ValidationRule> rules) {
    for (final rule in rules) {
      final result = _validateRule(value, rule);
      if (!result.isValid) {
        return result;
      }
    }
    return ValidationResult.valid;
  }

  /// Validate a single rule
  static ValidationResult _validateRule(dynamic value, ValidationRule rule) {
    switch (rule.type) {
      case ValidationRuleType.required:
        if (value == null || (value is String && value.isEmpty)) {
          return ValidationResult.invalid(rule.message!);
        }
        break;

      case ValidationRuleType.minLength:
        if (value is String && value.length < (rule.value as int)) {
          return ValidationResult.invalid(rule.message!);
        }
        break;

      case ValidationRuleType.maxLength:
        if (value is String && value.length > (rule.value as int)) {
          return ValidationResult.invalid(rule.message!);
        }
        break;

      case ValidationRuleType.pattern:
        if (value is String) {
          final regex = RegExp(rule.value as String);
          if (!regex.hasMatch(value)) {
            return ValidationResult.invalid(rule.message!);
          }
        }
        break;

      case ValidationRuleType.email:
        if (value is String) {
          final emailRegex = RegExp(
            r'^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$',
          );
          if (!emailRegex.hasMatch(value)) {
            return ValidationResult.invalid(rule.message!);
          }
        }
        break;

      case ValidationRuleType.url:
        if (value is String) {
          final urlRegex = RegExp(
            r'^https?:\/\/(www\.)?[-a-zA-Z0-9@:%._\+~#=]{1,256}\.[a-zA-Z0-9()]{1,6}\b([-a-zA-Z0-9()@:%_\+.~#?&//=]*)$',
          );
          if (!urlRegex.hasMatch(value)) {
            return ValidationResult.invalid(rule.message!);
          }
        }
        break;

      case ValidationRuleType.min:
        if (value is num && value < (rule.value as num)) {
          return ValidationResult.invalid(rule.message!);
        }
        break;

      case ValidationRuleType.max:
        if (value is num && value > (rule.value as num)) {
          return ValidationResult.invalid(rule.message!);
        }
        break;

      case ValidationRuleType.oneOf:
        if (rule.value is List && !rule.value.contains(value)) {
          return ValidationResult.invalid(rule.message!);
        }
        break;

      case ValidationRuleType.match:
        // Match validation requires form context — handled in validateForm
        break;

      case ValidationRuleType.custom:
        // Custom validation would be handled by the widget itself
        break;

      case ValidationRuleType.async:
        // Async validation is handled by validateAsync method
        break;

      // An empty field is the `required` rule's business, not these. Each
      // checks shape only, so a rule set of `[phone]` alone accepts blank —
      // which is what "optional but must look like a phone number" means.
      case ValidationRuleType.phone:
        if (value is String && value.trim().isNotEmpty) {
          // Digits, with the separators a person actually types, and an
          // optional leading `+`. Length is bounded by E.164 (15 digits)
          // with room for a country prefix.
          final digits = value.replaceAll(RegExp(r'[\s\-().]'), '');
          final phoneRegex = RegExp(r'^\+?[0-9]{4,15}$');
          if (!phoneRegex.hasMatch(digits)) {
            return ValidationResult.invalid(rule.message!);
          }
        }
        break;

      case ValidationRuleType.number:
        if (value is String && value.trim().isNotEmpty) {
          if (num.tryParse(value.trim()) == null) {
            return ValidationResult.invalid(rule.message!);
          }
        }
        break;

      case ValidationRuleType.integer:
        if (value is String && value.trim().isNotEmpty) {
          if (int.tryParse(value.trim()) == null) {
            return ValidationResult.invalid(rule.message!);
          }
        } else if (value is num && value != value.roundToDouble()) {
          return ValidationResult.invalid(rule.message!);
        }
        break;

      case ValidationRuleType.date:
        if (value is String && value.trim().isNotEmpty) {
          if (DateTime.tryParse(value.trim()) == null) {
            return ValidationResult.invalid(rule.message!);
          }
        }
        break;
    }

    return ValidationResult.valid;
  }

  /// Create a Flutter validator function from rules
  static String? Function(String?) createFlutterValidator(
      List<ValidationRule> rules) {
    return (String? value) {
      final result = validate(value, rules);
      return result.isValid ? null : result.message;
    };
  }

  /// Validate form data
  ///
  /// Handles `match` rules by comparing the field value against
  /// the referenced field's value within [formData].
  static Map<String, ValidationResult> validateForm(
    Map<String, dynamic> formData,
    Map<String, List<ValidationRule>> fieldRules,
  ) {
    final results = <String, ValidationResult>{};

    for (final entry in fieldRules.entries) {
      final fieldName = entry.key;
      final rules = entry.value;
      final value = formData[fieldName];

      // First run standard validation
      final result = validate(value, rules);
      if (!result.isValid) {
        results[fieldName] = result;
        continue;
      }

      // Then check match rules that require form context
      for (final rule in rules) {
        if (rule.type == ValidationRuleType.match) {
          final refField = rule.value as String?;
          if (refField != null && formData[refField] != value) {
            results[fieldName] = ValidationResult.invalid(rule.message!);
            break;
          }
        }
      }

      results.putIfAbsent(fieldName, () => ValidationResult.valid);
    }

    return results;
  }

  /// Check if all form fields are valid
  static bool isFormValid(Map<String, ValidationResult> results) {
    return results.values.every((result) => result.isValid);
  }

  /// Validate a value asynchronously using a custom async validator.
  ///
  /// Runs synchronous [rules] first, then invokes [asyncValidator] if
  /// sync validation passes. Supports MCP tool-based server-side validation.
  static Future<ValidationResult> validateAsync(
    dynamic value,
    List<ValidationRule> rules, {
    required Future<ValidationResult> Function(dynamic value) asyncValidator,
  }) async {
    // Run sync rules first
    final syncResult = validate(value, rules);
    if (!syncResult.isValid) return syncResult;

    // Run async validation
    return asyncValidator(value);
  }
}
