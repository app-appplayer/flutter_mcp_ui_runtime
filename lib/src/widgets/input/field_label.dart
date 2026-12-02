import 'package:flutter/material.dart';

/// Places an input's field label (spec §2.6 `label`: "Field label shown
/// beside or above the control") above [control], the way the group inputs
/// draw theirs. A missing or empty label returns the control unchanged.
Widget withFieldLabel(Widget control, String? label) {
  if (label == null || label.isEmpty) return control;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        label,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
      const SizedBox(height: 8),
      control,
    ],
  );
}
