import 'package:mcp_bundle/mcp_bundle.dart';

/// Writes a UI definition into the parts of a bundle (11 §11.8).
///
/// What the manifest holds of an application goes to
/// [UiWriteOutput.manifestMetadata]; the whole definition is the section, so
/// that reading the bundle gives it back. `bundle://` addresses stay as
/// written.
///
/// Single-direction adapter: [toDefinition] and [toAppInfo] throw
/// [UnsupportedError].
class BundleUiWriteAdapter implements UiPort {
  const BundleUiWriteAdapter();

  /// Names the manifest and an application share.
  static const List<String> _shared = [
    'id', 'description', 'icon', 'splash', 'category', 'publisher',
    'screenshots',
  ];

  @override
  Future<UiResult<UiWriteOutput>> fromDefinition(
      Map<String, dynamic> definitionJson) async {
    final type = definitionJson['type'];
    if (type != 'application' && type != 'page') {
      return UiResult.fail(UiError(
        code: 'INVALID_DEFINITION',
        message: 'A definition is an application or a page',
        path: 'type',
      ));
    }
    final timestamps = definitionJson['timestamps'];
    return UiResult.ok(UiWriteOutput(
      uiSection: UiSection(raw: Map<String, dynamic>.of(definitionJson)),
      manifestMetadata: {
        if (definitionJson['title'] != null) 'name': definitionJson['title'],
        // `version` of a definition is the DSL's, not the release (§11.6.2).
        for (final name in _shared)
          if (definitionJson[name] != null) name: definitionJson[name],
        if (timestamps is Map)
          for (final name in ['createdAt', 'updatedAt'])
            if (timestamps[name] != null) name: timestamps[name],
      },
    ));
  }

  @override
  Future<UiResult<Map<String, dynamic>>> toDefinition(McpBundle bundle) =>
      throw UnsupportedError('BundleUiWriteAdapter only writes');

  @override
  Future<UiResult<Map<String, dynamic>>> toAppInfo(McpBundle bundle) =>
      throw UnsupportedError('BundleUiWriteAdapter only writes');
}
