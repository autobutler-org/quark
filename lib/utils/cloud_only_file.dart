// cspell:ignore dataless

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Whether the file or folder at [path] is only in iCloud, or with another
/// cloud drive, so that reading it would download it (#5683). Does not read it.
/// Always false off macOS.
bool isCloudOnlyFile(String path) =>
    Platform.isMacOS && fileFlags(path) & _dataless != 0;

/// `SF_DATALESS` in `sys/stat.h`.
const _dataless = 0x40000000;

/// `st_flags` of the file at [path] on macOS, which `FileStat` leaves out. 0
/// when it is not there.
int fileFlags(String path) => using((arena) {
  // struct stat is 144 bytes, with st_flags at 116.
  final stat = arena<Uint32>(144 ~/ 4);
  return _lstat(path.toNativeUtf8(allocator: arena), stat) == 0 ? stat[29] : 0;
});

final _lstat = DynamicLibrary.process()
    .lookupFunction<
      Int32 Function(Pointer<Utf8>, Pointer<Uint32>),
      int Function(Pointer<Utf8>, Pointer<Uint32>)
    >(
      // The plain name is an older layout on an Intel Mac.
      Abi.current() == Abi.macosX64 ? r'lstat$INODE64' : 'lstat',
    );
