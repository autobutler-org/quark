import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const ada = PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada');
  const bob = PrincipalItem(kind: PrincipalKind.user, id: 2, name: 'bob');

  group('GroupItem', () {
    test('compares by value, members included', () {
      const a = GroupItem(id: 2, name: 'Family', members: [ada]);
      const same = GroupItem(id: 2, name: 'Family', members: [ada]);
      const otherMembers = GroupItem(id: 2, name: 'Family', members: [bob]);

      expect(a, same);
      expect(a.hashCode, same.hashCode);
      expect(a, isNot(otherMembers));
    });
  });

  group('PrincipalItem', () {
    test('compares by value', () {
      const a = PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada');
      const same = PrincipalItem(kind: PrincipalKind.user, id: 1, name: 'ada');
      const group = PrincipalItem(
        kind: PrincipalKind.group,
        id: 1,
        name: 'ada',
      );

      expect(a, same);
      expect(a.hashCode, same.hashCode);
      expect(a, isNot(group), reason: 'ids repeat across kinds');
    });

    test('the key suffix names the kind as well as the id', () {
      const user = PrincipalItem(kind: PrincipalKind.user, id: 3, name: 'bob');
      const everyone = PrincipalItem(
        kind: PrincipalKind.group,
        id: 1,
        name: 'everyone',
        isBuiltin: true,
      );

      expect(user.keySuffix, 'user_3');
      expect(everyone.keySuffix, 'group_1');
    });
  });

  group('GrantItem', () {
    test('compares by value, the folder included', () {
      const a = GrantItem(principal: bob, level: AccessLevel.write);
      const same = GrantItem(principal: bob, level: AccessLevel.write);
      const inherited = GrantItem(
        principal: bob,
        level: AccessLevel.write,
        inheritedFrom: 'Family',
      );

      expect(a, same);
      expect(a.hashCode, same.hashCode);
      expect(a, isNot(inherited), reason: 'the same account can have both');
    });

    test('is inherited only when it names a folder', () {
      expect(
        const GrantItem(principal: bob, level: AccessLevel.read).isInherited,
        isFalse,
      );
      expect(
        const GrantItem(
          principal: bob,
          level: AccessLevel.read,
          inheritedFrom: 'Family',
        ).isInherited,
        isTrue,
      );
    });
  });
}
