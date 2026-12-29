/// A value a formula can produce: a number, string, boolean, or error.
sealed class FormulaValue {
  const FormulaValue();

  bool get isError => this is ErrorValue;

  /// The text this value shows in a cell, and becomes where a function such as
  /// `CONCAT` wants text.
  ///
  /// A whole number has no decimal point. Any other is rounded to
  /// [_displayPrecision] significant digits, so binary rounding error
  /// (`650 - 512.40` = `137.60000000000002`) reads as `137.6`; with [precise],
  /// it keeps every digit for a number format to round instead. The value
  /// itself is untouched.
  String toText({bool precise = false}) => switch (this) {
    NumberValue(value: 0) => '0',
    NumberValue(:final value) when value == value.truncateToDouble() =>
      value.toStringAsFixed(0),
    NumberValue(:final value) when precise || !value.isFinite =>
      value.toString(),
    NumberValue(:final value) => NumberValue(
      double.parse(value.toStringAsPrecision(_displayPrecision)),
    ).toText(precise: true),
    StringValue(:final value) => value,
    BoolValue(:final value) => value ? 'TRUE' : 'FALSE',
    ErrorValue(:final code) => code,
  };

  /// How many significant digits a number that is not whole shows under the
  /// general format.
  static const int _displayPrecision = 10;
}

final class NumberValue extends FormulaValue {
  final double value;

  const NumberValue(this.value);

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is NumberValue && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'NumberValue($value)';
}

final class StringValue extends FormulaValue {
  final String value;

  const StringValue(this.value);

  bool get isBlank => value.isEmpty;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is StringValue && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'StringValue($value)';
}

final class BoolValue extends FormulaValue {
  final bool value;

  const BoolValue(this.value);

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is BoolValue && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'BoolValue($value)';
}

final class ErrorValue extends FormulaValue {
  final String code;
  final String message;

  const ErrorValue(this.code, this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ErrorValue && other.code == code && other.message == message;

  @override
  int get hashCode => Object.hash(code, message);

  @override
  String toString() => 'ErrorValue($code, $message)';
}

const StringValue blankValue = StringValue('');

ErrorValue div0Error([String message = 'Division by zero']) =>
    ErrorValue('#DIV/0!', message);

ErrorValue nameError([String message = 'Unknown function']) =>
    ErrorValue('#NAME?', message);

ErrorValue refError([String message = 'Invalid reference']) =>
    ErrorValue('#REF!', message);

ErrorValue valueError([String message = 'Type mismatch']) =>
    ErrorValue('#VALUE!', message);
