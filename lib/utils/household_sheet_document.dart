import 'package:flutter/foundation.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:quark_widgets/quark_widgets.dart';

/// Allowed inputs for the printable household sheet (#5224).
///
/// Holds only what may safely be printed on paper and kept with a family's
/// documents: the Quark's name, home address, Quark ID, `/connect?id=` link,
/// active admin usernames, optional fill-in notes, and the date printed.
/// Passwords, recovery phrases, vault data, two-factor secrets, one-time
/// sign-in links (`quark://app/add-quark`), remote-access addresses/tokens,
/// and backup keys are never part of this model.
@immutable
class HouseholdSheetInput {
  /// Creates the allowed input for [buildHouseholdSheetContent].
  const HouseholdSheetInput({
    required this.quarkName,
    required this.homeAddress,
    required this.quarkId,
    required this.adminUsernames,
    required this.printedOn,
    this.pairingLink = '',
    this.fields = const HouseholdSheetFields(),
  });

  /// What this Quark is called.
  final String quarkName;

  /// The Quark's address on the local network, such as `https://quark.local`.
  final String homeAddress;

  /// The Quark's ID (short fingerprint of its server identity key).
  final String quarkId;

  /// The `/connect?id=` pairing link from `GET /api/v1/identity/connect`.
  /// Validated by [householdSheetQrLink] so non-connect or secret links can
  /// never enter the QR code.
  final String pairingLink;

  /// Usernames of the active admins who can look after this Quark.
  final List<String> adminUsernames;

  /// The device date when the sheet is printed.
  final DateTime printedOn;

  /// Optional household notes; empty entries print as blank lines to write in.
  final HouseholdSheetFields fields;
}

/// One labeled note row on the household sheet. An empty [value] prints as a
/// blank line to fill in by hand.
@immutable
class HouseholdSheetField {
  /// Creates a labeled field row.
  const HouseholdSheetField({required this.label, required this.value});

  /// Plain-language label printed above the value or blank line.
  final String label;

  /// Trimmed value entered by the admin, or empty for a handwritten line.
  final String value;
}

/// The complete text and QR link of a household sheet (#5224), produced by
/// [buildHouseholdSheetContent] and drawn onto one page by
/// [buildHouseholdSheetDocument].
@immutable
class HouseholdSheetContent {
  /// Creates the sheet content.
  const HouseholdSheetContent({
    required this.title,
    required this.intro,
    required this.printedDate,
    required this.quarkName,
    required this.homeAddress,
    required this.quarkId,
    required this.qrLink,
    required this.admins,
    required this.fields,
    required this.neverWriteNote,
    required this.steps,
  });

  /// Fixed introductory sentence from `docs/design/household-handover.md`.
  static const String fixedIntro =
      'This is our Quark. It is a small computer in our house that keeps our '
      'photos and files.';

  /// Reminder printed on the sheet so secrets are never written onto it.
  static const String defaultNeverWriteNote =
      'Never write passwords or your recovery phrase on this sheet. Write the '
      'recovery phrase by hand on separate paper in a sealed envelope, and '
      'keep it apart from this sheet.';

  /// The six plain-language steps from `docs/design/household-handover.md`.
  static const List<String> defaultSteps = [
    'Leave the Quark plugged in, and connected to the internet box. Do not '
        'reset it or erase its drives.',
    'Your own account keeps working. Your photos and files are safe while the '
        'Quark is.',
    'On the home Wi-Fi, scan the code or type the address, and sign in with '
        'your own username and password.',
    'If you are named above, you can look after the Quark under Settings.',
    'If nobody named above can sign in, open the sealed envelope. On the '
        'sign-in page tap Forgot password, then type the username and the '
        'words from the envelope, and choose a new password.',
    'Do not delete the account of the person who is gone. That erases their '
        'saved passwords for good.',
  ];

  /// Sheet heading.
  final String title;

  /// Fixed plain-language explanation of what a Quark is.
  final String intro;

  /// Formatted date the sheet was printed (for example, `December 23, 2026`).
  final String printedDate;

  /// Quark display name.
  final String quarkName;

  /// Home address on the local network.
  final String homeAddress;

  /// Quark ID (fingerprint).
  final String quarkId;

  /// Validated `/connect?id=` link encoded in the QR code, or empty when no
  /// safe home `/connect?id=` link is available. Never a
  /// `quark://app/add-quark` one-time sign-in link.
  final String qrLink;

  /// Active admin usernames, in order.
  final List<String> admins;

  /// Labeled household note rows (typed values or blank fill-in lines).
  final List<HouseholdSheetField> fields;

  /// Reminder to keep passwords and recovery phrases off the sheet.
  final String neverWriteNote;

  /// Numbered instructions for the family.
  final List<String> steps;

  /// Every line of text printed on the sheet, in reading order, for unit tests
  /// over the content builder.
  String get fullText {
    final buffer = StringBuffer()
      ..writeln(title)
      ..writeln('Printed $printedDate')
      ..writeln(intro)
      ..writeln('Quark name: $quarkName')
      ..writeln('Home address: $homeAddress')
      ..writeln('Quark ID: $quarkId')
      ..writeln(
        'Who can look after it: '
        '${admins.isEmpty ? '(write admin name here)' : admins.join(', ')}',
      );
    if (qrLink.isNotEmpty) {
      buffer.writeln('Connect link: $qrLink');
    }
    buffer.writeln('Where things are');
    for (final field in fields) {
      buffer.writeln(
        field.value.isEmpty
            ? '${field.label}:'
            : '${field.label}: ${field.value}',
      );
    }
    buffer
      ..writeln(neverWriteNote)
      ..writeln('What to do');
    for (var i = 0; i < steps.length; i++) {
      buffer.writeln('${i + 1}. ${steps[i]}');
    }
    return buffer.toString().trimRight();
  }
}

const List<String> _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// Formats [date] in plain American English, such as `December 23, 2026`.
String formatHouseholdSheetDate(DateTime date) =>
    '${_monthNames[date.month - 1]} ${date.day}, ${date.year}';

/// Returns a safe `/connect?id=` link for the household sheet QR code, or an
/// empty string when none can be formed (#5224).
///
/// Only `http` and `https` links pointing to `/connect` with a single `id`
/// query parameter are accepted. Any `quark://` URI (including one-time
/// sign-in links such as `quark://app/add-quark`), embedded credentials,
/// fragments, or extra query parameters are rejected or stripped.
String householdSheetQrLink({
  required String homeAddress,
  required String quarkId,
  String pairingLink = '',
}) {
  final parsedPairing = _sanitizeConnectUri(pairingLink);
  if (parsedPairing != null) return parsedPairing;

  final id = quarkId.trim();
  if (id.isEmpty) return '';
  final base = Uri.tryParse(homeAddress.trim());
  if (base == null || !_isHttpScheme(base.scheme) || base.host.isEmpty) {
    return '';
  }
  return Uri(
    scheme: base.scheme,
    host: base.host,
    port: base.hasPort ? base.port : null,
    path: '/connect',
    queryParameters: {'id': id},
  ).toString();
}

String? _sanitizeConnectUri(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !_isHttpScheme(uri.scheme) || uri.host.isEmpty) {
    return null;
  }
  if (uri.path != '/connect') return null;
  final id = uri.queryParameters['id']?.trim() ?? '';
  if (id.isEmpty) return null;
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: '/connect',
    queryParameters: {'id': id},
  ).toString();
}

bool _isHttpScheme(String scheme) => scheme == 'http' || scheme == 'https';

String _cleanLine(String value) => value.replaceAll(RegExp(r'\s+'), ' ').trim();

/// Pure content builder for the printable household sheet (#5224).
///
/// Maps [input] into [HouseholdSheetContent] with no Flutter, platform, or
/// network dependencies so tests can inspect every printed sentence and the
/// QR link directly.
HouseholdSheetContent buildHouseholdSheetContent(HouseholdSheetInput input) {
  final admins = <String>[];
  final seen = <String>{};
  for (final raw in input.adminUsernames) {
    final name = _cleanLine(raw);
    if (name.isNotEmpty && seen.add(name)) {
      admins.add(name);
    }
  }
  final homeAddress = _cleanLine(input.homeAddress);
  final quarkId = _cleanLine(input.quarkId);
  final qrLink = householdSheetQrLink(
    homeAddress: homeAddress,
    quarkId: quarkId,
    pairingLink: input.pairingLink,
  );
  final f = input.fields;
  return HouseholdSheetContent(
    title: 'Our Quark',
    intro: HouseholdSheetContent.fixedIntro,
    printedDate: formatHouseholdSheetDate(input.printedOn),
    quarkName: _cleanLine(input.quarkName),
    homeAddress: homeAddress,
    quarkId: quarkId,
    qrLink: qrLink,
    admins: List.unmodifiable(admins),
    fields: List.unmodifiable([
      HouseholdSheetField(
        label: 'Where this Quark sits',
        value: _cleanLine(f.quarkLocation),
      ),
      HouseholdSheetField(
        label: 'Where the backup drives are kept',
        value: _cleanLine(f.backupDrivesLocation),
      ),
      HouseholdSheetField(
        label: 'Where the Backup Key is kept',
        value: _cleanLine(f.backupKeyLocation),
      ),
      HouseholdSheetField(
        label: 'Where the sealed recovery phrase is kept, and whose it is',
        value: _cleanLine(f.recoveryPhraseLocation),
      ),
      HouseholdSheetField(
        label: 'Internet contract (whose name it is in)',
        value: _cleanLine(f.internetContractHolder),
      ),
      HouseholdSheetField(
        label: 'Internet box login (whose name it is in)',
        value: _cleanLine(f.internetBoxLoginHolder),
      ),
      HouseholdSheetField(
        label: 'Custom domain account (if you have one)',
        value: _cleanLine(f.customDomainHolder),
      ),
      HouseholdSheetField(
        label:
            'Away-from-home connection service (if changed from the default)',
        value: _cleanLine(f.connectionService),
      ),
    ]),
    neverWriteNote: HouseholdSheetContent.defaultNeverWriteNote,
    steps: HouseholdSheetContent.defaultSteps,
  );
}

/// Draws [content] as a single-page black-on-white PDF on [format] (A4 or
/// Letter) (#5224).
///
/// Uses [pw.MultiPage] with `maxPages: 1` so any overflow onto a second page
/// fails fast in tests rather than silently clipping. Long names, addresses,
/// admin lists, and typed notes are bounded and scaled so both A4 and Letter
/// always fit cleanly on one sheet.
pw.Document buildHouseholdSheetDocument(
  HouseholdSheetContent content, {
  required PdfPageFormat format,
  pw.ThemeData? theme,
}) {
  final doc = pw.Document(
    title: content.quarkName.isEmpty
        ? 'Household sheet'
        : 'Household sheet - ${content.quarkName}',
    theme: theme,
  );
  final pageFormat = PdfPageFormat(
    format.portrait.width,
    format.portrait.height,
    marginAll: 30,
  );
  final adminsText = content.admins.join(', ');
  final dense =
      content.quarkName.length > 48 ||
      content.homeAddress.length > 48 ||
      adminsText.length > 72 ||
      content.fields.where((f) => f.value.length > 56).length >= 3;
  final s = _SheetSizes(dense: dense);

  doc.addPage(
    pw.MultiPage(
      pageFormat: pageFormat,
      maxPages: 1,
      build: (context) => [
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              content.title,
              style: pw.TextStyle(
                fontSize: s.title,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
            pw.Text(
              'Printed ${content.printedDate}',
              style: pw.TextStyle(
                fontSize: s.caption,
                color: PdfColors.grey700,
              ),
            ),
          ],
        ),
        pw.SizedBox(height: s.gapSm),
        pw.Text(
          content.intro,
          style: pw.TextStyle(fontSize: s.intro, lineSpacing: 1.4),
        ),
        pw.SizedBox(height: s.gapMd),
        _detailsCard(content, adminsText, s),
        pw.SizedBox(height: s.gapMd),
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Text(
              'Where things are',
              style: pw.TextStyle(
                fontSize: s.section,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
            pw.Text(
              'Fill in any blank lines by hand',
              style: pw.TextStyle(
                fontSize: s.caption,
                color: PdfColors.grey700,
              ),
            ),
          ],
        ),
        pw.SizedBox(height: s.gapSm),
        for (final field in content.fields) _fieldRow(field, s),
        pw.Container(
          width: double.infinity,
          margin: pw.EdgeInsets.only(top: s.gapXs, bottom: s.gapMd),
          padding: pw.EdgeInsets.symmetric(horizontal: 8, vertical: s.notePad),
          decoration: pw.BoxDecoration(
            border: pw.Border.all(color: PdfColors.grey600, width: 0.7),
            borderRadius: const pw.BorderRadius.all(pw.Radius.circular(3)),
          ),
          child: pw.Text(
            content.neverWriteNote,
            style: pw.TextStyle(
              fontSize: s.caption,
              fontWeight: pw.FontWeight.bold,
              lineSpacing: 1.3,
            ),
          ),
        ),
        pw.Text(
          'What to do',
          style: pw.TextStyle(
            fontSize: s.section,
            fontWeight: pw.FontWeight.bold,
          ),
        ),
        pw.SizedBox(height: s.gapSm),
        for (var i = 0; i < content.steps.length; i++)
          _stepRow(i + 1, content.steps[i], s),
      ],
    ),
  );
  return doc;
}

class _SheetSizes {
  const _SheetSizes({required this.dense});

  final bool dense;

  double get title => dense ? 16 : 18;
  double get intro => dense ? 9.5 : 10;
  double get section => dense ? 10.5 : 11;
  double get body => dense ? 8.8 : 9.3;
  double get label => dense ? 8 : 8.5;
  double get caption => dense ? 7.8 : 8.2;
  double get qrSize => dense ? 74 : 82;
  double get blankLineHeight => dense ? 11.5 : 13.5;
  double get gapXs => dense ? 1.5 : 2.5;
  double get gapSm => dense ? 3.5 : 4.5;
  double get gapMd => dense ? 6 : 8;
  double get fieldBottom => dense ? 3.5 : 5;
  double get stepBottom => dense ? 3 : 4;
  double get cardPad => dense ? 7 : 9;
  double get notePad => dense ? 4.5 : 5.5;
}

pw.Widget _detailsCard(
  HouseholdSheetContent content,
  String adminsText,
  _SheetSizes s,
) => pw.Container(
  padding: pw.EdgeInsets.all(s.cardPad),
  decoration: pw.BoxDecoration(
    border: pw.Border.all(color: PdfColors.grey500, width: 0.8),
    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
  ),
  child: pw.Row(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Expanded(
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            _detailLine(
              'Quark name',
              content.quarkName,
              s,
              maxLines: 2,
              boldValue: true,
            ),
            pw.SizedBox(height: s.gapSm),
            _detailLine('Home address', content.homeAddress, s, maxLines: 2),
            pw.SizedBox(height: s.gapSm),
            _detailLine(
              'Quark ID',
              content.quarkId,
              s,
              maxLines: 1,
              boldValue: true,
            ),
            pw.SizedBox(height: s.gapSm),
            _detailLine(
              'Who can look after it (admins)',
              adminsText,
              s,
              maxLines: 3,
            ),
          ],
        ),
      ),
      if (content.qrLink.isNotEmpty) ...[
        pw.SizedBox(width: 12),
        pw.SizedBox(
          width: s.qrSize + 14,
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              pw.BarcodeWidget(
                data: content.qrLink,
                barcode: pw.Barcode.qrCode(),
                width: s.qrSize,
                height: s.qrSize,
                drawText: false,
              ),
              pw.SizedBox(height: 4),
              pw.Text(
                'Scan on home Wi-Fi',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  fontSize: s.caption,
                  color: PdfColors.grey700,
                ),
              ),
            ],
          ),
        ),
      ],
    ],
  ),
);

pw.Widget _detailLine(
  String label,
  String value,
  _SheetSizes s, {
  required int maxLines,
  bool boldValue = false,
}) => pw.Column(
  crossAxisAlignment: pw.CrossAxisAlignment.start,
  children: [
    pw.Text(
      label,
      style: pw.TextStyle(
        fontSize: s.label,
        color: PdfColors.grey700,
        fontWeight: pw.FontWeight.bold,
      ),
    ),
    pw.SizedBox(height: 1),
    if (value.isEmpty)
      pw.Container(
        height: s.blankLineHeight,
        decoration: const pw.BoxDecoration(
          border: pw.Border(
            bottom: pw.BorderSide(color: PdfColors.grey500, width: 0.6),
          ),
        ),
      )
    else
      pw.Text(
        value,
        maxLines: maxLines,
        overflow: pw.TextOverflow.clip,
        style: pw.TextStyle(
          fontSize: s.body,
          fontWeight: boldValue ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
  ],
);

pw.Widget _fieldRow(HouseholdSheetField field, _SheetSizes s) => pw.Padding(
  padding: pw.EdgeInsets.only(bottom: s.fieldBottom),
  child: pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Text(
        field.label,
        maxLines: 1,
        overflow: pw.TextOverflow.clip,
        style: pw.TextStyle(fontSize: s.label, fontWeight: pw.FontWeight.bold),
      ),
      pw.SizedBox(height: 1.5),
      if (field.value.isEmpty)
        pw.Container(
          height: s.blankLineHeight,
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              bottom: pw.BorderSide(color: PdfColors.grey600, width: 0.6),
            ),
          ),
        )
      else
        pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.only(bottom: 2),
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              bottom: pw.BorderSide(color: PdfColors.grey400, width: 0.5),
            ),
          ),
          child: pw.Text(
            field.value,
            maxLines: 2,
            overflow: pw.TextOverflow.clip,
            style: pw.TextStyle(fontSize: s.body, lineSpacing: 1.25),
          ),
        ),
    ],
  ),
);

pw.Widget _stepRow(int number, String text, _SheetSizes s) => pw.Padding(
  padding: pw.EdgeInsets.only(bottom: s.stepBottom),
  child: pw.Row(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.SizedBox(
        width: 16,
        child: pw.Text(
          '$number.',
          style: pw.TextStyle(fontSize: s.body, fontWeight: pw.FontWeight.bold),
        ),
      ),
      pw.Expanded(
        child: pw.Text(
          text,
          style: pw.TextStyle(fontSize: s.body, lineSpacing: 1.3),
        ),
      ),
    ],
  ),
);
