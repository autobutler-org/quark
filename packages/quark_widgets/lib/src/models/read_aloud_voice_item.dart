import 'package:flutter/foundation.dart';

/// One on-device voice shown in `QuarkBookReadAloudVoiceSheet` (#4912).
@immutable
class ReadAloudVoiceItem {
  /// Creates a voice entry for display in the voice picker.
  const ReadAloudVoiceItem({
    required this.id,
    required this.name,
    required this.locale,
    this.detail,
  });

  /// Stable device-local identifier used for selection and widget keys.
  final String id;

  /// Plain human-readable voice name, such as `Samantha (Enhanced)` or `Daniel`.
  final String name;

  /// BCP-47 locale tag, such as `en-US` or `en-GB`.
  final String locale;

  /// Optional short subtitle such as the language or quality label.
  final String? detail;

  @override
  bool operator ==(Object other) =>
      other is ReadAloudVoiceItem &&
      other.id == id &&
      other.name == name &&
      other.locale == locale &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(id, name, locale, detail);
}
