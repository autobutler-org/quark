// cspell:ignore MIQAAAABJRU Jggg
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

/// A 1x1 PNG, as the picture of a household emoji in a test.
final householdPicture = MemoryImage(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGA'
    'hKmMIQAAAABJRU5ErkJggg==',
  ),
);

/// Two household emoji (#5366), by name.
final Map<String, ImageProvider> household = {
  'grandma_ann': householdPicture,
  'our-dog': householdPicture,
};
