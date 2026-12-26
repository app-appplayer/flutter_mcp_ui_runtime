/// Resource binding resolver for MCP UI DSL v1.1
///
/// Resolves {{resources.*}} bindings to the resources a document declares
/// (spec 03 §3.5.6).
library resource_binding_resolver;

import '../renderer/render_context.dart';
import '../utils/mcp_logger.dart';
import 'binding_source.dart';

/// Resolves resource-related binding expressions
class ResourceBindingResolver implements PathSource {
  final MCPLogger _logger = MCPLogger('ResourceBindingResolver');

  /// Cached resource data keyed by resource ID
  final Map<String, dynamic> _resourceData = {};

  /// Check if a binding expression is a resources binding
  bool isResourceBinding(String expression) =>
      BindingPath.ofBinding(expression, 'resources') != null;

  /// Extract the resource path from an expression
  String? extractPath(String expression) =>
      BindingPath.ofBinding(expression, 'resources')?.name;

  /// A resource that is loaded. Any other path under `resources` is the
  /// document's own state.
  @override
  bool owns(BindingPath path, RenderContext context) =>
      path.steps.isNotEmpty &&
      ((context.resources?.declares(path.steps.first) ?? false) ||
          hasResource(path.steps.first));

  /// A resource the document declares (03 §3.5.6) reads as its `value`,
  /// `status`, `subscribed` and `error`.
  @override
  Object? read(BindingPath path, RenderContext context) {
    final declared = context.resources;
    return declared != null && declared.declares(path.steps.first)
        ? declared.read(path.steps)
        : _valueAt(path);
  }

  /// Update cached data for a resource
  void updateResourceData(String resourceId, dynamic data) {
    _resourceData[resourceId] = data;
    _logger.debug('Resource data updated: $resourceId');
  }

  /// Remove cached data for a resource
  void removeResourceData(String resourceId) {
    _resourceData.remove(resourceId);
  }

  /// Resolve a resources binding expression
  ///
  /// Supported patterns:
  /// - `resources.{resourceId}` -> full resource data
  /// - `resources.{resourceId}.{path}` -> nested field from resource data
  ///
  /// Example: `{{resources.config.data}}`, `{{resources.settings.theme}}`
  dynamic resolve(String expression) {
    final path = BindingPath.ofBinding(expression, 'resources');
    return path == null ? null : _valueAt(path);
  }

  dynamic _valueAt(BindingPath path) =>
      BindingPath.walk(_resourceData[path.steps.first], path.steps.skip(1));

  /// Check if a resource exists
  bool hasResource(String resourceId) {
    return _resourceData.containsKey(resourceId);
  }

  /// Get all loaded resource IDs
  List<String> get loadedResources => _resourceData.keys.toList();

  /// Clear all cached data
  void clearAll() {
    _resourceData.clear();
  }
}
