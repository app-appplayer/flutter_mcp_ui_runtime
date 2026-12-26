import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' show DslRule;

import '../../assets/asset_ref.dart';
import '../../assets/asset_resolver.dart';
import '../../host/host_gate.dart';
import '../../host/host_parts.dart';
import '../../renderer/render_context.dart';
import '../widget_factory.dart';

/// Factory for `fileInput`.
///
/// Core, and the reason is a boundary rather than a feature. Reading a path
/// the *document* names reaches into the host's filesystem and belongs behind
/// a `file.read` grant. Receiving a file the *user chose in a picker* is the
/// opposite act — the choosing is the consent, and the app learns nothing it
/// was not handed. Same trust level as `signature`, which already takes
/// user-drawn input.
///
/// The selection lands in state as `[{name, size, mimeType, bytes?, path?}]`.
/// `bytes` is a `data:` URI, hence a valid `AssetRef`, so a picked image
/// renders with no upload round-trip.
class FileInputFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    final properties = extractProperties(definition);

    final binding = stringOf(properties['binding'], context);
    final enabled = context.resolve<bool?>(properties['enabled']) ?? true;
    final label = context.resolve<String?>(properties['label']);
    final multiple = context.resolve<bool?>(properties['multiple']) ?? false;
    final preview = context.resolve<bool?>(properties['preview']) ?? false;
    final maxBytes = context.resolve<num?>(properties['maxBytes'])?.toInt();
    final maxFiles = context.resolve<num?>(properties['maxFiles'])?.toInt();
    final accept =
        (listOf(properties['accept'], context) ?? const [])
            .map((e) => e.toString())
            .toList();
    final onChange = actionOf(properties['onChange'], context);
    final onError = actionOf(properties['onError'], context);

    final selected =
        binding != null && context.getState(binding) is List
            ? List<dynamic>.from(context.getState(binding) as List)
            : const <dynamic>[];

    void emit(Map<String, dynamic>? action, Map<String, dynamic> event) {
      if (action == null) return;
      context.actionHandler.execute(
        action,
        context.createChildContext(variables: {'event': event}),
      );
    }

    final crop = boolOf(properties['crop'], context) ?? false;
    final aspectRatio = numberOf(properties['aspectRatio'], context);

    HostOperation operation(String name) => HostOperation(
          name,
          scope: context.documentScope,
          userInitiated: true,
          surface: context.liveBuildContext,
          reports: true,
          handledByDocument: onError != null,
        );

    /// The image as cropped, or null where the person left it out. On a host
    /// with no crop step the image lands as it is, and the document hears.
    Future<PickedFile?> cropped(PickedFile file) async {
      try {
        return await context.hostGate.call(
          operation('fileInput.crop'),
          context.capabilities.imageCrop,
          (part, request) =>
              part.crop(request, file, aspectRatio: aspectRatio),
        );
      } on HostError catch (error) {
        emit(onError, {
          'type': 'error',
          'code': error.code,
          'name': file.name,
          'message': error.message,
        });
      } on UnnamedFailure catch (error) {
        emit(onError, {
          'type': 'error',
          'code': HostErrorCodes.failed,
          'name': file.name,
          'message': error.message,
        });
      }
      return file;
    }

    // Whether a choice the person closed leaves the value as it was.
    final keeps =
        DslRule.fileInputCancelKeeps.holds(context.documentScope.dslVersion);

    Future<void> take(List<PickedFile> chosen) async {
      if (maxFiles != null && chosen.length > maxFiles) {
        chosen = chosen.take(maxFiles).toList();
      }

      final descriptors = <Map<String, dynamic>>[];
      var leftOut = false;
      for (var f in chosen) {
        if (crop && _mimeOf(f).startsWith('image/')) {
          final kept = await cropped(f);
          if (kept == null) {
            leftOut = true;
            continue;
          }
          f = kept;
        }
        final size = f.size ?? f.bytes?.length ?? 0;
        if (maxBytes != null && size > maxBytes) {
          // Oversized files surface rather than vanishing.
          emit(onError, {
            'type': 'error',
            'code': 'maxBytes',
            'name': f.name,
            'size': size,
            'message': '${f.name} exceeds $maxBytes bytes',
          });
          continue;
        }
        final mime = _mimeOf(f);
        descriptors.add({
          'name': f.name,
          'size': size,
          'mimeType': mime,
          if (f.bytes != null)
            'bytes': 'data:$mime;base64,${base64Encode(f.bytes!)}',
          // Absent on web, and that absence is part of the contract.
          if (f.path != null) 'path': f.path,
        });
      }

      if (keeps && leftOut && descriptors.isEmpty) return;

      if (binding != null) context.setValue(binding, descriptors);
      emit(onChange, {'type': 'change', 'value': descriptors});
    }

    Future<void> drop(List<PickedFile> files) async {
      final taken = <PickedFile>[];
      for (final file in files) {
        if (_accepts(accept, file)) {
          taken.add(file);
        } else {
          emit(onError, {
            'type': 'error',
            'code': 'accept',
            'name': file.name,
            'message': '${file.name} is not a file this input takes',
          });
        }
      }
      if (taken.isEmpty) return;
      await take(multiple ? taken : [taken.first]);
    }

    Future<void> pick() async {
      // The picker is the host's window (spec 06 §6.6): the runtime hands
      // over what the document asked for and takes back what was chosen.
      try {
        final extensions = _extensionsFrom(accept);
        final picked = await context.hostGate.call(
          operation('fileInput'),
          context.capabilities.files,
          (files, request) => files.pick(
            request,
            FilePickOptions(
              multiple: multiple,
              extensions: extensions.isEmpty ? null : extensions,
              // A browser has no path; bytes are the portable answer.
              withBytes: true,
            ),
          ),
        );
        if (picked.isEmpty) {
          // Cancel is an empty selection, not an error.
          if (binding != null && !keeps) context.setValue(binding, const []);
          return;
        }

        await take(picked);
      } on HostError catch (error) {
        emit(onError, {
          'type': 'error',
          'code': error.code,
          'message': error.message,
        });
      } on UnnamedFailure catch (error) {
        // The code a document of a version that knows no `FAILED` reads.
        emit(onError, {
          'type': 'error',
          'code': 'picker',
          'message': error.message,
        });
      }
    }

    final control = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        OutlinedButton.icon(
          onPressed: enabled ? pick : null,
          icon: const Icon(Icons.attach_file),
          label: Text(context.word('fileInput.choose', property: label)),
        ),
        if (selected.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final f in selected)
            if (f is Map)
              _SelectedFile(
                name: f['name']?.toString() ?? '',
                size: (f['size'] as num?)?.toInt(),
                dataUri: preview ? f['bytes']?.toString() : null,
              ),
        ],
      ],
    );
    final target = context.capabilities.fileDrop;
    if (target == null ||
        !enabled ||
        boolOf(properties['dragDrop'], context) == false) {
      return control;
    }
    return Builder(
      builder: (at) => target.target(at, child: control, onDrop: drop),
    );
  }

  static String _mimeOf(PickedFile file) =>
      file.mimeType ?? _mimeFor(_extensionOf(file.name));

  /// Whether [file] is one of the MIME patterns or extensions of [accept].
  static bool _accepts(List<String> accept, PickedFile file) {
    if (accept.isEmpty) return true;
    final name = file.name.toLowerCase();
    final mime = _mimeOf(file).toLowerCase();
    return accept.map((entry) => entry.trim().toLowerCase()).any((entry) =>
        entry == '*/*' ||
        (entry.startsWith('.')
            ? name.endsWith(entry)
            : entry.endsWith('/*')
                ? mime.startsWith(entry.substring(0, entry.length - 1))
                : mime == entry));
  }

  /// Maps MIME patterns and dotted extensions onto the picker's extension
  /// filter. A pattern like `image/*` has no extension list, so one among
  /// them widens the whole to "any" rather than leaving its files out.
  static List<String> _extensionsFrom(List<String> accept) =>
      accept.every((entry) => entry.startsWith('.'))
          ? [for (final entry in accept) entry.substring(1)]
          : const [];

  static String? _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? null : name.substring(dot + 1);
  }

  static String _mimeFor(String? extension) {
    switch (extension?.toLowerCase()) {
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'gif':
        return 'image/gif';
      case 'webp':
        return 'image/webp';
      case 'svg':
        return 'image/svg+xml';
      case 'pdf':
        return 'application/pdf';
      case 'csv':
        return 'text/csv';
      case 'json':
        return 'application/json';
      case 'txt':
        return 'text/plain';
      default:
        return 'application/octet-stream';
    }
  }
}

class _SelectedFile extends StatelessWidget {
  const _SelectedFile({required this.name, this.size, this.dataUri});

  final String name;
  final int? size;
  final String? dataUri;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dataUri != null && dataUri!.startsWith('data:image')) ...[
            SizedBox(
              width: 40,
              height: 40,
              // Through the one asset path — a data: URI is a valid
              // AssetRef, and Image.network would not decode it on any
              // platform.
              child: Builder(builder: (_) {
                final provider = AssetResolver.builtin
                    .imageProviderFor(AssetRef.parse(dataUri)!);
                return provider == null
                    ? const SizedBox.shrink()
                    : Image(image: provider, fit: BoxFit.cover);
              }),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(child: Text(name, overflow: TextOverflow.ellipsis)),
          if (size != null) ...[
            const SizedBox(width: 8),
            Text('$size B', style: Theme.of(context).textTheme.bodySmall),
          ],
        ],
      ),
    );
  }
}
