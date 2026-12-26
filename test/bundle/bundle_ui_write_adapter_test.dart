import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mcp_bundle/mcp_bundle.dart';

class _NoAssets implements BundleAssetProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A definition written into a bundle reads back as it was (11 §11.8).
void main() {
  test('a round trip', () async {
    final definition = <String, dynamic>{
      'type': 'application',
      'title': 'A',
      'id': 'com.example.a',
      'version': '1.5',
      'description': 'd',
      'initialRoute': '/',
      'routes': {'/': 'ui://home'},
      'sync': {'onConflict': 'merge'},
    };
    final written =
        await const BundleUiWriteAdapter().fromDefinition(definition);
    final output = written.data!;
    expect(output.manifestMetadata,
        {'name': 'A', 'id': 'com.example.a', 'description': 'd'});
    final bundle = McpBundle(
      manifest: BundleManifest.fromJson(
          {...output.manifestMetadata, 'version': '3.0.0'}),
      ui: UiSection.fromJson(output.uiSection.toJson()),
    );
    final read = await BundleUiReadAdapter(assetProvider: _NoAssets())
        .toDefinition(bundle);
    expect(read.data, definition);
  });

  test('what is no definition is refused', () async {
    final written =
        await const BundleUiWriteAdapter().fromDefinition({'type': 'text'});
    expect(written.success, isFalse);
    expect(written.error!.code, 'INVALID_DEFINITION');
  });
}
