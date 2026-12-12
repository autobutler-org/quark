// cspell:ignore gcode toolpath
import 'package:quark/utils/file_kind.dart';

/// The extensions slicers write G-code under.
const Set<String> _gcodeExtensions = {'.gcode', '.gco', '.g'};

/// Whether the file called [name] opens in the G-code toolpath viewer
/// (#3229), by its extension.
bool opensInGcodeViewer(String name) =>
    _gcodeExtensions.contains(fileExtension(name));
