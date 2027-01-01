// cspell:ignore EFGH IJKL MNOP
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:quark/utils/household_sheet_document.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Saves [doc] and returns how many pages it came to.
Future<int> _pages(pw.Document doc) async {
  final bytes = await doc.save();
  expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  return doc.document.pdfPageList.pages.length;
}

/// The printable household sheet (#5224): pure content builder, QR link guard,
/// and single-page A4 / Letter PDF layout.
void main() {
  group('buildHouseholdSheetContent', () {
    test(
      'includes every allowed item, the steps, and the /connect?id= QR link',
      () {
        final content = buildHouseholdSheetContent(
          HouseholdSheetInput(
            quarkName: 'Miller Family Quark',
            homeAddress: 'https://miller.local',
            quarkId: 'ABCD-EFGH-IJKL-MNOP',
            pairingLink: 'https://miller.local/connect?id=ABCD-EFGH-IJKL-MNOP',
            adminUsernames: const ['pat', 'sam'],
            printedOn: DateTime(2026, 12, 23),
            fields: const HouseholdSheetFields(
              quarkLocation: 'On the top shelf in the study',
              backupDrivesLocation: 'In the fireproof box in the hall closet',
              backupKeyLocation: 'Sealed envelope in the desk drawer',
              recoveryPhraseLocation: "Pat's sealed envelope in the safe",
              internetContractHolder: 'Pat Miller (Comcast)',
              internetBoxLoginHolder: 'Pat Miller',
              customDomainHolder: 'Sam Miller (Porkbun)',
              connectionService: 'https://connect.family-example.org',
            ),
          ),
        );

        expect(
          content.qrLink,
          'https://miller.local/connect?id=ABCD-EFGH-IJKL-MNOP',
        );
        expect(content.qrLink, contains('/connect?id='));
        expect(content.qrLink, isNot(contains('quark://')));
        expect(content.qrLink, isNot(contains('add-quark')));

        final text = content.fullText;
        expect(
          text,
          contains(
            'This is our Quark. It is a small computer in our house that keeps '
            'our photos and files.',
          ),
        );
        expect(text, contains('Printed December 23, 2026'));
        expect(text, contains('Quark name: Miller Family Quark'));
        expect(text, contains('Home address: https://miller.local'));
        expect(text, contains('Quark ID: ABCD-EFGH-IJKL-MNOP'));
        expect(text, contains('Who can look after it: pat, sam'));
        expect(
          text,
          contains(
            'Connect link: https://miller.local/connect?id=ABCD-EFGH-IJKL-MNOP',
          ),
        );
        expect(
          text,
          contains('Where this Quark sits: On the top shelf in the study'),
        );
        expect(
          text,
          contains(
            'Where the backup drives are kept: In the fireproof box in the hall closet',
          ),
        );
        expect(
          text,
          contains(
            'Where the Backup Key is kept: Sealed envelope in the desk drawer',
          ),
        );
        expect(
          text,
          contains(
            "Where the sealed recovery phrase is kept, and whose it is: Pat's sealed envelope in the safe",
          ),
        );
        expect(
          text,
          contains(
            'Internet contract (whose name it is in): Pat Miller (Comcast)',
          ),
        );
        expect(
          text,
          contains('Internet box login (whose name it is in): Pat Miller'),
        );
        expect(
          text,
          contains(
            'Custom domain account (if you have one): Sam Miller (Porkbun)',
          ),
        );
        expect(
          text,
          contains(
            'Away-from-home connection service (if changed from the default): '
            'https://connect.family-example.org',
          ),
        );
        expect(
          text,
          contains(
            'Never write passwords or your recovery phrase on this sheet.',
          ),
        );
        for (var i = 0; i < HouseholdSheetContent.defaultSteps.length; i++) {
          expect(
            text,
            contains('${i + 1}. ${HouseholdSheetContent.defaultSteps[i]}'),
          );
        }
        // Never-printed guard: no one-time sign-in link appears anywhere.
        expect(text, isNot(contains('quark://app/add-quark')));
      },
    );

    test('empty optional fields stay blank for filling in by hand', () {
      final content = buildHouseholdSheetContent(
        HouseholdSheetInput(
          quarkName: 'Home Quark',
          homeAddress: 'https://quark.local',
          quarkId: 'WXYZ-1234-5678-90AB',
          adminUsernames: const ['ada'],
          printedOn: DateTime(2026, 3, 5),
        ),
      );

      expect(content.fields, hasLength(8));
      expect(content.fields.every((f) => f.value.isEmpty), isTrue);
      expect(
        content.qrLink,
        'https://quark.local/connect?id=WXYZ-1234-5678-90AB',
      );
    });

    test('deduplicates and trims admin usernames', () {
      final content = buildHouseholdSheetContent(
        HouseholdSheetInput(
          quarkName: 'Quark',
          homeAddress: 'https://quark.local',
          quarkId: 'AAAA-BBBB-CCCC-DDDD',
          adminUsernames: const ['  ada ', '', 'bob', 'ada'],
          printedOn: DateTime(2026, 1, 1),
        ),
      );

      expect(content.admins, ['ada', 'bob']);
    });
  });

  group('householdSheetQrLink', () {
    test('never uses a quark://app/add-quark one-time sign-in link', () {
      final link = householdSheetQrLink(
        homeAddress: 'https://quark.local',
        quarkId: 'ABCD-EFGH-IJKL-MNOP',
        pairingLink: 'quark://app/add-quark?code=secret-one-time-code',
      );
      expect(link, 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP');
      expect(link, isNot(contains('quark://')));
      expect(link, isNot(contains('add-quark')));
      expect(link, isNot(contains('secret-one-time-code')));
    });

    test(
      'returns empty when pairingLink is quark://app/add-quark and no home address exists',
      () {
        final link = householdSheetQrLink(
          homeAddress: 'quark://app/add-quark?code=123456',
          quarkId: 'ABCD-EFGH-IJKL-MNOP',
          pairingLink: 'quark://app/add-quark?code=123456',
        );
        expect(link, isEmpty);
      },
    );

    test(
      'strips any unexpected query parameters or credentials from pairingLink',
      () {
        final link = householdSheetQrLink(
          homeAddress: 'https://quark.local:8443',
          quarkId: 'ABCD-EFGH-IJKL-MNOP',
          pairingLink:
              'https://user:pass@quark.local:8443/connect?id=ABCD-EFGH-IJKL-MNOP&token=secret#frag',
        );
        expect(link, 'https://quark.local:8443/connect?id=ABCD-EFGH-IJKL-MNOP');
        expect(link, isNot(contains('token')));
        expect(link, isNot(contains('pass')));
        expect(link, isNot(contains('frag')));
      },
    );

    test('preserves a non-default port when deriving from homeAddress', () {
      final link = householdSheetQrLink(
        homeAddress: 'http://quark.local:8080',
        quarkId: 'ABCD-EFGH-IJKL-MNOP',
      );
      expect(link, 'http://quark.local:8080/connect?id=ABCD-EFGH-IJKL-MNOP');
    });
  });

  group('buildHouseholdSheetDocument', () {
    for (final (name, format) in [
      ('A4', PdfPageFormat.a4),
      ('Letter', PdfPageFormat.letter),
    ]) {
      test('fits one page on $name with blank optional fields', () async {
        final content = buildHouseholdSheetContent(
          HouseholdSheetInput(
            quarkName: 'Our Home Quark',
            homeAddress: 'https://quark.local',
            quarkId: 'ABCD-EFGH-IJKL-MNOP',
            pairingLink: 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP',
            adminUsernames: const ['ada', 'bob'],
            printedOn: DateTime(2026, 12, 23),
          ),
        );

        final doc = buildHouseholdSheetDocument(content, format: format);
        expect(await _pages(doc), 1);
      });

      test('fits one page on $name with very long names and filled fields', () async {
        final content = buildHouseholdSheetContent(
          HouseholdSheetInput(
            quarkName:
                'The Henderson-Montgomery Extended Family Photo and Document '
                'Server in the Upstairs Study Closet',
            homeAddress:
                'https://henderson-montgomery-family-household-quark-server.local:8443',
            quarkId: 'ABCD-EFGH-IJKL-MNOP',
            pairingLink:
                'https://henderson-montgomery-family-household-quark-server.local:8443/connect?id=ABCD-EFGH-IJKL-MNOP',
            adminUsernames: const [
              'alexander.henderson.senior.1952',
              'elizabeth.montgomery.henderson',
              'christopher.michael.henderson',
              'catherine.anne.henderson.smith',
              'jonathan.edward.henderson.jr',
              'margaret.louise.henderson.lee',
            ],
            printedOn: DateTime(2026, 9, 28),
            fields: const HouseholdSheetFields(
              quarkLocation:
                  'Top shelf of the oak bookcase in the upstairs study, right '
                  'behind the green lamp and next to the internet router box',
              backupDrivesLocation:
                  'Two labeled blue USB drives inside the fireproof document '
                  'box on the bottom shelf of the downstairs hall closet',
              backupKeyLocation:
                  'Sealed envelope in the locked desk drawer in the bedroom '
                  'apart from the backup drives',
              recoveryPhraseLocation:
                  'Elizabeth and Alexander sealed white envelopes kept inside '
                  'the home safe with the wills and house deed',
              internetContractHolder:
                  'Alexander Henderson (account paper folder in the filing '
                  'cabinet drawer labeled Utilities)',
              internetBoxLoginHolder:
                  'Alexander Henderson (router sticker on the back of the '
                  'white box in the study)',
              customDomainHolder:
                  'Christopher Henderson (domain billing account listed in '
                  'the family papers binder)',
              connectionService:
                  'https://connect.henderson-montgomery-family.example.org '
                  '(run by Christopher Henderson for the whole family)',
            ),
          ),
        );

        final doc = buildHouseholdSheetDocument(content, format: format);
        expect(await _pages(doc), 1);
      });
    }
  });
}
