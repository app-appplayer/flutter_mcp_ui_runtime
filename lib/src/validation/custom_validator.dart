import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show Uint8List;
import '../binding/binding_engine.dart';
import '../capabilities/runtime_capabilities.dart';
import '../host/document_scope.dart';
import '../host/host_gate.dart';
import '../host/live_runs.dart';
import '../host/host_parts.dart';
import '../renderer/render_context.dart';
import '../utils/debounce.dart';
import '../utils/mcp_logger.dart';
import 'validation_engine.dart' show ValidationResult;

/// Base validator class
abstract class Validator {
  /// Answers a word of spec 12 §12.11 by key. Where null, the words of the
  /// context the validation runs in are asked. The runtime carries no
  /// message of its own: with no word the message is the empty string and
  /// the value is still rejected.
  String Function(String key)? words;

  /// The word for [key]: from [words], else from [context], else empty.
  String wordFor(String key, RenderContext? context) =>
      words?.call(key) ?? context?.word(key) ?? '';

  /// Validate a value
  ValidationResult validate(dynamic value, RenderContext? context);

  /// Convert to JSON
  Map<String, dynamic> toJson();
}

/// Custom validator that uses expressions for validation
/// according to MCP UI DSL v1.0 specification
class CustomValidator extends Validator {
  static final MCPLogger _logger = MCPLogger('CustomValidator');
  final String expression;
  final BindingEngine bindingEngine;
  final String? message;

  CustomValidator({
    required this.expression,
    required this.bindingEngine,
    this.message,
  });

  @override
  ValidationResult validate(dynamic value, RenderContext? context) {
    if (context == null) {
      return ValidationResult.invalid(
        message ?? wordFor('validation.failed', context),
      );
    }

    try {
      // Create child context with value variable
      final validationContext = context.createChildContext(
        variables: {'value': value},
      );

      // Evaluate expression
      final result = bindingEngine.resolve(expression, validationContext);

      if (result == true) {
        return ValidationResult.valid;
      }

      // If result is a string, use it as error message
      if (result is String && result.isNotEmpty) {
        return ValidationResult.invalid(result);
      }

      return ValidationResult.invalid(
        message ?? wordFor('validation.failed', context),
      );
    } catch (e) {
      // The cause goes to the diagnostic channel, not to the field.
      _logger.error('Custom validation error', e);
      return ValidationResult.invalid(
        message ?? wordFor('validation.failed', context),
      );
    }
  }

  @override
  Map<String, dynamic> toJson() => {
        'type': 'custom',
        'expression': expression,
        if (message != null) 'message': message,
      };
}

/// Async validator base class
abstract class AsyncValidator extends Validator {
  final Debouncer _debouncer;
  final MCPLogger _logger = MCPLogger('AsyncValidator');

  AsyncValidator({int debounceMilliseconds = 500})
      : _debouncer = Debouncer(milliseconds: debounceMilliseconds);

  /// Async validation method to implement
  Future<ValidationResult> validateAsync(dynamic value, RenderContext? context);

  @override
  ValidationResult validate(dynamic value, RenderContext? context) {
    // An asynchronous rule answers pending when asked synchronously. The
    // message is the host's word for `validation.pending` (spec 12 §12.11).
    return ValidationResult.pending(wordFor('validation.pending', context));
  }

  /// Validate with debouncing
  void validateWithDebounce(
    dynamic value,
    RenderContext? context,
    void Function(ValidationResult) callback,
  ) {
    // Show pending state immediately
    callback(ValidationResult.pending(wordFor('validation.pending', context)));

    // Debounce the actual validation
    _debouncer.runAsync(() async {
      try {
        final result = await validateAsync(value, context);
        callback(result);
      } catch (e) {
        // The cause goes to the diagnostic channel; the field carries the
        // host's word for a check that could not be made.
        _logger.error('Async validation error', e);
        context?.reportFailure('Validation error: $e',
            action: 'validation.async', error: e);
        callback(ValidationResult.invalid(
            wordFor('validation.unavailable', context)));
      }
    });
  }

  /// Cancel pending validation
  void cancel() {
    _debouncer.cancel();
  }

  void dispose() {
    _debouncer.dispose();
  }
}

/// Remote validator for server-side validation
class RemoteValidator extends AsyncValidator {
  final String endpoint;
  final Map<String, String>? headers;
  final String? fieldName;
  final String? message;

  /// The host's HTTP part. Where null, the part of the context the
  /// validation runs in is used; the request is the host's to make (spec 06
  /// §6.6), and with no part the value is not validated.
  final HttpPort? http;

  RemoteValidator({
    required this.endpoint,
    this.headers,
    this.fieldName,
    this.message,
    this.http,
    super.debounceMilliseconds,
  });

  @override
  Future<ValidationResult> validateAsync(
      dynamic value, RenderContext? context) async {
    try {
      // Prepare request body
      final body = <String, dynamic>{};
      if (fieldName != null) {
        body[fieldName!] = value;
      } else {
        body['value'] = value;
      }

      // The request is made by the host.
      final uri = Uri.parse(endpoint);
      final gate = context?.hostGate ??
          HostGate(() => RuntimeCapabilities.none, LiveRuns());
      final HttpAnswer answer;
      try {
        answer = await gate.call(
          HostOperation(
            'validation.remote',
            target: HostTarget(uri: uri),
            params: {'url': endpoint, 'method': 'POST'},
            scope: context?.documentScope ?? DocumentScope.none,
            userInitiated: false,
            surface: context?.liveBuildContext,
            reports: true,
          ),
          http ?? context?.capabilities.http,
          (http, request) => http.send(
            request,
            HttpExchange(
              method: 'POST',
              headers: {
                'Content-Type': 'application/json',
                ...?headers,
              },
              body: Uint8List.fromList(utf8.encode(jsonEncode(body))),
              timeout: const Duration(seconds: 30),
            ),
          ),
        );
      } on HostError catch (_) {
        return ValidationResult.invalid(
            message ?? wordFor('validation.unavailable', context));
      }
      final response = (
        statusCode: answer.status,
        body: utf8.decode(answer.body, allowMalformed: true),
        reasonPhrase: answer.statusText,
      );

      // Handle response
      if (response.statusCode == 200) {
        try {
          final responseData = jsonDecode(response.body);

          // Check for standard validation response format
          if (responseData is Map<String, dynamic>) {
            final isValid =
                responseData['valid'] ?? responseData['isValid'] ?? true;
            final errorMessage =
                responseData['error'] ?? responseData['message'];

            if (isValid == true) {
              return const ValidationResult(isValid: true);
            } else {
              return ValidationResult.invalid(
                errorMessage?.toString() ??
                    message ??
                    wordFor('validation.failed', context),
                details: responseData['metadata'] as Map<String, dynamic>?,
              );
            }
          }

          // Fallback: treat any 200 response as valid
          return ValidationResult.valid;
        } catch (e) {
          // JSON parsing error
          _logger.error('Failed to parse validation response', e);
          context?.reportFailure('Invalid validation response: $e',
              action: 'validation.remote', error: e);
          return ValidationResult.invalid(
              message ?? wordFor('validation.unavailable', context));
        }
      } else if (response.statusCode == 400 || response.statusCode == 422) {
        // Validation failure
        try {
          final errorData = jsonDecode(response.body);
          final errorMessage = errorData['error'] ??
              errorData['message'] ??
              response.reasonPhrase;
          return ValidationResult.invalid(
            errorMessage?.toString() ??
                    message ??
                    wordFor('validation.failed', context),
          );
        } catch (e) {
          return ValidationResult.invalid(
            message ?? wordFor('validation.failed', context),
          );
        }
      } else {
        // Server error. The status goes to the diagnostic channel, where an
        // author reads that the endpoint is broken; the field carries the
        // host's word for a check that could not be made.
        context?.reportFailure(
            'Remote validation answered ${response.statusCode}',
            code: HostErrorCodes.network,
            action: 'validation.remote');
        return ValidationResult.invalid(
          message ?? wordFor('validation.unavailable', context),
        );
      }
    } catch (e) {
      _logger.error('Remote validation error', e);
      context?.reportFailure('Remote validation error: $e',
          action: 'validation.remote', error: e);

      if (e is TimeoutException) {
        return ValidationResult.invalid(
            message ?? wordFor('validation.unavailable', context));
      } else {
        return ValidationResult.invalid(
          message ?? wordFor('validation.unavailable', context),
        );
      }
    }
  }

  @override
  Map<String, dynamic> toJson() => {
        'type': 'remote',
        'endpoint': endpoint,
        if (headers != null) 'headers': headers,
        if (fieldName != null) 'fieldName': fieldName,
        if (message != null) 'message': message,
      };
}

/// Composite async validator that combines multiple validators
class CompositeAsyncValidator extends AsyncValidator {
  final List<AsyncValidator> validators;
  final bool stopOnFirstError;

  CompositeAsyncValidator({
    required this.validators,
    this.stopOnFirstError = true,
    super.debounceMilliseconds,
  });

  @override
  Future<ValidationResult> validateAsync(
      dynamic value, RenderContext? context) async {
    final errors = <String>[];

    for (final validator in validators) {
      final result = await validator.validateAsync(value, context);

      if (!result.isValid) {
        errors.add(result.message ?? wordFor('validation.failed', context));

        if (stopOnFirstError) {
          return ValidationResult.invalid(errors.first);
        }
      }
    }

    if (errors.isEmpty) {
      return ValidationResult.valid;
    }

    return ValidationResult.invalid(
        errors.where((error) => error.isNotEmpty).join(', '));
  }

  @override
  Map<String, dynamic> toJson() => {
        'type': 'composite_async',
        'validators': validators.map((v) => v.toJson()).toList(),
        'stopOnFirstError': stopOnFirstError,
      };

  @override
  void dispose() {
    super.dispose();
    for (final validator in validators) {
      validator.dispose();
    }
  }
}

/// Validation state for managing async validation
class ValidationState extends ChangeNotifier {
  final Map<String, ValidationResult> _results = {};
  final Map<String, AsyncValidator> _validators = {};

  /// Get validation result for a field
  ValidationResult? getResult(String fieldName) => _results[fieldName];

  /// Check if field is valid
  bool isFieldValid(String fieldName) => _results[fieldName]?.isValid ?? true;

  /// Check if field is pending validation
  bool isFieldPending(String fieldName) =>
      _results[fieldName]?.isPending ?? false;

  /// Get error for field
  String? getFieldError(String fieldName) => _results[fieldName]?.message;

  /// Validate a field
  void validateField(
    String fieldName,
    dynamic value,
    AsyncValidator validator,
    RenderContext? context,
  ) {
    // Store validator
    _validators[fieldName] = validator;

    // Start validation
    validator.validateWithDebounce(
      value,
      context,
      (result) {
        _results[fieldName] = result;
        notifyListeners();
      },
    );
  }

  /// Clear validation for a field
  void clearField(String fieldName) {
    _results.remove(fieldName);
    _validators[fieldName]?.cancel();
    _validators.remove(fieldName);
    notifyListeners();
  }

  /// Clear all validations
  void clear() {
    _results.clear();
    for (final validator in _validators.values) {
      validator.cancel();
    }
    _validators.clear();
    notifyListeners();
  }

  /// Check if all fields are valid
  bool get isValid {
    return _results.values
        .every((result) => result.isValid || result.isPending);
  }

  /// Check if any field is pending
  bool get hasPendingValidations {
    return _results.values.any((result) => result.isPending);
  }

  @override
  void dispose() {
    for (final validator in _validators.values) {
      validator.dispose();
    }
    super.dispose();
  }
}

/// Form validation mixin for widgets
mixin FormValidationMixin<T extends StatefulWidget> on State<T> {
  final ValidationState _validationState = ValidationState();

  ValidationState get validationState => _validationState;

  /// Validate a field
  void validateField(
    String fieldName,
    dynamic value,
    AsyncValidator validator, [
    RenderContext? context,
  ]) {
    _validationState.validateField(fieldName, value, validator, context);
  }

  /// Clear field validation
  void clearFieldValidation(String fieldName) {
    _validationState.clearField(fieldName);
  }

  /// Clear all validations
  void clearValidations() {
    _validationState.clear();
  }

  /// Check if form is valid
  bool get isFormValid => _validationState.isValid;

  /// Check if form has pending validations
  bool get hasPendingValidations => _validationState.hasPendingValidations;

  @override
  void dispose() {
    _validationState.dispose();
    super.dispose();
  }
}
