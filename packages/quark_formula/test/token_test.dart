import 'package:quark_formula/evaluation/token.dart';
import 'package:test/test.dart';

void main() {
  group('Token', () {
    test('asNumber parses numeric formats and returns null for others', () {
      expect(Token(kind: TokenKind.ident, value: 'abc').asNumber(), isNull);
      expect(Token(kind: TokenKind.number, value: '-42.5').asNumber(), -42.5);
      expect(Token(kind: TokenKind.number, value: '1E3').asNumber(), 1000);
      final parsed = Token(
        kind: TokenKind.number,
        value: '6.022e23',
      ).asNumber();
      expect(parsed, isNotNull);
      expect(parsed! > 1e23, isTrue);
    });

    test('equality and hashCode for equal tokens', () {
      final a = Token(kind: TokenKind.ident, value: 'foo');
      final b = Token(kind: TokenKind.ident, value: 'foo');

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    test('inequality for different tokens', () {
      final a = Token(kind: TokenKind.ident, value: 'foo');
      final b = Token(kind: TokenKind.ident, value: 'bar');
      final c = Token(kind: TokenKind.number, value: 'foo');

      expect(a == b, isFalse);
      expect(a == c, isFalse);
    });

    test('JSON round-trip preserves Token', () {
      for (final token in [
        Token(kind: TokenKind.number, value: '123.45', offset: 7),
        Token(kind: TokenKind.number, value: '1.2345e308', offset: 12),
      ]) {
        final roundTrip = Token.fromJson(token.toJson());
        expect(roundTrip, equals(token));
        expect(roundTrip.asNumber(), isNotNull);
      }
    });

    test('fromJson defaults missing, null, or unknown fields', () {
      final cases = <(Map<String, dynamic>, TokenKind, String, int)>[
        ({'value': 'x'}, TokenKind.eof, 'x', 0),
        ({'kind': null, 'value': 'x'}, TokenKind.eof, 'x', 0),
        ({'kind': 'UnknownKind', 'value': 'v'}, TokenKind.eof, 'v', 0),
        ({'kind': 'string', 'offset': '9'}, TokenKind.string, '', 9),
      ];
      for (final (json, kind, value, offset) in cases) {
        final token = Token.fromJson(json);
        expect(token.kind, equals(kind));
        expect(token.value, equals(value));
        expect(token.offset, equals(offset));
      }
    });
  });
}
