/// HTTP actions: parameters, body encoding and the result shape.
///
/// The exchange itself is the host's ([HttpPort]).
library http_action_executor;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DslRule;

import '../../actions/action_result.dart';
import '../../host/host_parts.dart';
import '../host_action.dart';
import '../param_reader.dart';

/// Executes HTTP request client actions through the host's [HttpPort].
class HttpActionExecutor {
  static const Set<String> _methods = {
    'GET',
    'POST',
    'PUT',
    'DELETE',
    'PATCH',
    'HEAD',
    'OPTIONS',
  };

  static const Set<String> _withBody = {'POST', 'PUT', 'PATCH'};

  /// Make an HTTP request
  Future<ActionResult> request(
    Map<String, dynamic> action,
    HttpPort? http,
    HostAction host,
  ) =>
      host.through(http, 'HTTP request failed', (http, request) async {
        final url = action['url'] as String?;
        if (url == null) {
          return host.invalid('URL parameter is required');
        }
        final method = (action['method'] as String? ?? 'GET').toUpperCase();
        if (!_methods.contains(method)) {
          return host.invalid('Unsupported HTTP method: $method');
        }
        final headers = _parseHeaders(action['headers']);

        final answer = await http.send(
          request,
          HttpExchange(
            method: method,
            headers: headers,
            body: _withBody.contains(method)
                ? _encodeBody(action['body'], headers)
                : null,
            timeout: ParamReader.timeout(action['timeout'], host.scope),
            followRedirects: action['followRedirects'] as bool? ?? true,
          ),
        );

        return ActionResult.success(data: {
          'status': answer.status,
          'statusText': answer.statusText,
          'headers': answer.headers,
          'data': _parseResponse(
              answer, action['responseType'] as String?, host),
          'url': url,
          'method': method,
        });
      });

  /// Parse headers from action
  Map<String, String> _parseHeaders(dynamic headers) {
    if (headers is Map) {
      return headers
          .map((key, value) => MapEntry(key.toString(), value.toString()));
    }
    return const {};
  }

  /// The bytes of the request body. A map or a list goes as JSON; with a
  /// JSON content type so does anything that is not already text.
  Uint8List? _encodeBody(dynamic body, Map<String, String> headers) {
    if (body == null) return null;
    if (body is Uint8List) return body;
    final contentType = headers['Content-Type'] ?? headers['content-type'];
    final String text;
    if (contentType?.contains('application/json') == true) {
      text = body is String ? body : jsonEncode(body);
    } else if (body is Map || body is List) {
      text = jsonEncode(body);
    } else {
      text = body.toString();
    }
    return Uint8List.fromList(utf8.encode(text));
  }

  /// Parse response body.
  ///
  /// `responseType` (spec 04 §4.12.5): `base64` hands back the body bytes as
  /// base64, `text` the body as text, `json` the decoded body. Absent or
  /// unrecognized, a JSON content type gives `json` and any other `text`.
  /// A body that does not decode as JSON is handed over as text.
  dynamic _parseResponse(
      HttpAnswer answer, String? responseType, HostAction host) {
    String text() => _decodeText(answer);
    dynamic json() {
      final body = text();
      try {
        return jsonDecode(body);
      } catch (_) {
        return body;
      }
    }

    switch (responseType?.toLowerCase()) {
      case 'base64':
        return base64Encode(answer.body);
      case 'text':
        return text();
      case 'json':
        return json();
    }
    return _isJson(_contentType(answer), host) ? json() : text();
  }

  /// Whether [contentType] names JSON: `application/json`, `text/json` or a
  /// type with the `+json` suffix, in any case and with any parameters. A
  /// document that declares a version before 1.5 is handed the others as
  /// text, which it may be decoding itself.
  static bool _isJson(String contentType, HostAction host) {
    if (!host.holds(DslRule.jsonSuffixIsJson)) {
      return contentType.contains('application/json');
    }
    final type = contentType.split(';').first.trim().toLowerCase();
    return type == 'application/json' ||
        type == 'text/json' ||
        type.endsWith('+json');
  }

  static String _contentType(HttpAnswer answer) {
    for (final entry in answer.headers.entries) {
      if (entry.key.toLowerCase() == 'content-type') return entry.value;
    }
    return '';
  }

  /// The body as text under the charset the answer names; UTF-8 where it
  /// names none, and Latin-1 where the bytes are not valid UTF-8.
  static String _decodeText(HttpAnswer answer) {
    final match = RegExp(r'charset=([^;\s]+)', caseSensitive: false)
        .firstMatch(_contentType(answer));
    final codec = match == null
        ? null
        : Encoding.getByName(match.group(1)!.replaceAll('"', ''));
    if (codec != null && codec != utf8) return codec.decode(answer.body);
    try {
      return utf8.decode(answer.body);
    } on FormatException {
      return latin1.decode(answer.body);
    }
  }
}
