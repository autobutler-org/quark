import 'package:quark/services/phone_calendar_ledger_store.dart';

/// Web/stub factory returning an in-memory ledger store (#5484).
PhoneCalendarLedgerStore createPlatformPhoneCalendarLedgerStore() => _instance;

final PhoneCalendarLedgerStore _instance = InMemoryPhoneCalendarLedgerStore();
