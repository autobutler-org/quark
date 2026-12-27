import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/model_viewer/quark_model_parser/inflate.dart';

void main() {
  /// `parseQuarkModel` (#2988): STL in both encodings, OBJ and PLY in all
  /// three, and every cap a file can run into.
  group('QuarkModelParser', () {
    /// A binary STL of [triangles], each nine floats, after an 80-byte [header].
    Uint8List binaryStl(List<List<double>> triangles, {String header = ''}) {
      final data = ByteData(84 + triangles.length * 50);
      final headerBytes = ascii.encode(header);
      for (var i = 0; i < headerBytes.length && i < 80; i++) {
        data.setUint8(i, headerBytes[i]);
      }
      data.setUint32(80, triangles.length, Endian.little);
      for (var t = 0; t < triangles.length; t++) {
        for (var f = 0; f < 9; f++) {
          data.setFloat32(
            84 + t * 50 + 12 + f * 4,
            triangles[t][f],
            Endian.little,
          );
        }
      }
      return data.buffer.asUint8List();
    }

    /// The unit square in the XY plane as two triangles sharing an edge.
    const List<List<double>> square = [
      [0, 0, 0, 1, 0, 0, 1, 1, 0],
      [0, 0, 0, 1, 1, 0, 0, 1, 0],
    ];

    Uint8List text(String source) => Uint8List.fromList(utf8.encode(source));

    QuarkModelParseIssue? issueOf(
      Uint8List bytes,
      QuarkModelFormat format, [
      QuarkModelLimits limits = const QuarkModelLimits(),
    ]) {
      try {
        parseQuarkModel(bytes, format, limits: limits);
        return null;
      } on QuarkModelParseException catch (e) {
        return e.issue;
      }
    }

    /// A PLY header past the format line: a quad with extra properties and an
    /// extra element to read past.
    const plyHeader =
        'element vertex 4\n'
        'property float x\n'
        'property float y\n'
        'property float z\n'
        'property uchar red\n'
        'element face 1\n'
        'property list uchar int vertex_indices\n'
        'property int flags\n'
        'element edge 1\n'
        'property int vertex1\n'
        'property int vertex2\n'
        'end_header\n';

    /// The [plyHeader] quad in binary, in [endian] byte order.
    Uint8List binaryPly(Endian endian) {
      final head = ascii.encode(
        'ply\nformat binary_${endian == Endian.little ? 'little' : 'big'}'
        '_endian 1.0\ncomment made by hand\n$plyHeader',
      );
      final body = ByteData(4 * 13 + 1 + 16 + 4 + 8);
      var at = 0;
      for (final (x, y, z) in [(0, 0, 0), (2, 0, 0), (2, 1, 0), (0, 1, 5)]) {
        body.setFloat32(at, x.toDouble(), endian);
        body.setFloat32(at + 4, y.toDouble(), endian);
        body.setFloat32(at + 8, z.toDouble(), endian);
        body.setUint8(at + 12, 255);
        at += 13;
      }
      body.setUint8(at++, 4);
      for (final index in [0, 1, 2, 3]) {
        body.setInt32(at, index, endian);
        at += 4;
      }
      body.setInt32(at, 7, endian);
      at += 4;
      body.setInt32(at, 0, endian);
      body.setInt32(at + 4, 1, endian);
      return Uint8List.fromList([...head, ...body.buffer.asUint8List()]);
    }

    group('STL', () {
      test('binary: corners shared between triangles are merged', () {
        final mesh = parseQuarkModel(binaryStl(square), QuarkModelFormat.stl);
        expect(mesh.triangleCount, 2);
        expect(mesh.vertexCount, 4);
        expect(mesh.isZUp, isTrue);
        expect(mesh.size, (x: 1.0, y: 1.0, z: 0.0));
        // Both triangles face +Z.
        expect(mesh.normals.sublist(0, 3), [0, 0, 1]);
        expect(mesh.normals.sublist(3, 6), [0, 0, 1]);
      });

      test('binary whose header starts with "solid" is still binary', () {
        final mesh = parseQuarkModel(
          binaryStl(square, header: 'solid exported by a CAD tool'),
          QuarkModelFormat.stl,
        );
        expect(mesh.triangleCount, 2);
      });

      test('ASCII, with exponents, CRLF line ends and two solids', () {
        final mesh = parseQuarkModel(
          text(
            'solid a\r\n'
            ' facet normal 0 0 1\r\n'
            '  outer loop\r\n'
            '   vertex 0 0 0\r\n'
            '   vertex 1e1 0 0\r\n'
            '   vertex 10.0 -2.5E+0 0\r\n'
            '  endloop\r\n'
            ' endfacet\r\n'
            'endsolid a\r\n'
            'solid b\n'
            'facet normal 0 0 1 outer loop vertex 0 0 1 vertex 1 0 1 '
            'vertex 0 1 1 endloop endfacet\n'
            'endsolid b\n',
          ),
          QuarkModelFormat.stl,
        );
        expect(mesh.triangleCount, 2);
        expect(mesh.vertexCount, 6);
        expect(mesh.size, (x: 10.0, y: 3.5, z: 1.0));
      });
    });

    group('OBJ', () {
      test(
        'polygons become fans; normals, textures and comments are skipped',
        () {
          final mesh = parseQuarkModel(
            text(
              '# a quad and a triangle\n'
              'mtllib quad.mtl\n'
              'o quad\n'
              'v 0 0 0\n'
              'v 2 0 0\n'
              'v 2 3 0\n'
              'v 0 3 0 1.0\n'
              'vt 0 0\n'
              'vn 0 0 1\n'
              'usemtl red\n'
              's off\n'
              'f 1/1/1 2/1/1 3/1/1 4/1/1 # trailing comment\n'
              '  v 0 0 4\n'
              'f -4//1 -3//1 -1//1\n'
              'l 1 2\n',
            ),
            QuarkModelFormat.obj,
          );
          expect(mesh.triangleCount, 3);
          expect(mesh.vertexCount, 5);
          expect(mesh.isZUp, isFalse);
          expect(mesh.size, (x: 2.0, y: 3.0, z: 4.0));
          expect(mesh.indices, [0, 1, 2, 0, 2, 3, 1, 2, 4]);
        },
      );

      test('index 0, one past the end, or garbage is malformed', () {
        for (final face in ['f 0 1 2', 'f 1 2 4', 'f 1 2 x', 'f -4 1 2']) {
          expect(
            issueOf(
              text('v 0 0 0\nv 1 0 0\nv 0 1 0\n$face\n'),
              QuarkModelFormat.obj,
            ),
            QuarkModelParseIssue.malformed,
            reason: face,
          );
        }
      });
    });

    group('PLY', () {
      void expectQuad(QuarkModelMesh mesh) {
        expect(mesh.triangleCount, 2);
        expect(mesh.vertexCount, 4);
        expect(mesh.size, (x: 2.0, y: 1.0, z: 5.0));
        expect(mesh.indices, [0, 1, 2, 0, 2, 3]);
      }

      test('ASCII, with extra properties and elements read past', () {
        expectQuad(
          parseQuarkModel(
            text(
              'ply\r\nformat ascii 1.0\r\n'
              '${plyHeader.replaceAll('\n', '\r\n')}'
              '0 0 0 255\n2 0 0 255\n2 1 0 255\n0 1 5 255\n'
              '4 0 1 2 3 7\n'
              '0 1\n',
            ),
            QuarkModelFormat.ply,
          ),
        );
      });

      for (final endian in [Endian.little, Endian.big]) {
        test('binary ${endian == Endian.little ? 'little' : 'big'}-endian', () {
          expectQuad(parseQuarkModel(binaryPly(endian), QuarkModelFormat.ply));
        });
      }

      test('no magic, no format, or an unknown type is malformed', () {
        for (final source in [
          'not a ply\n',
          'ply\nelement vertex 0\nend_header\n',
          'ply\nformat ascii 1.0\nelement vertex 1\nproperty quad x\n'
              'end_header\n',
          'ply\nformat ascii 1.0\nelement vertex 1\nproperty float y\n'
              'end_header\n1\n',
        ]) {
          expect(
            issueOf(text(source), QuarkModelFormat.ply),
            QuarkModelParseIssue.malformed,
            reason: source,
          );
        }
      });
    });

    group('bytes and limits give an issue', () {
      final stl = binaryStl(square);
      final ply = binaryPly(Endian.little);
      const facet =
          'outer loop vertex 0 0 0 vertex 1 0 0 vertex 0 1 0 endloop\n';
      for (final (description, bytes, format, limits, issue)
          in <
            (
              String,
              Uint8List,
              QuarkModelFormat,
              QuarkModelLimits,
              QuarkModelParseIssue,
            )
          >[
            (
              'STL: a binary file shorter than its triangle count is malformed',
              Uint8List.sublistView(stl, 0, stl.length - 10),
              QuarkModelFormat.stl,
              const QuarkModelLimits(),
              QuarkModelParseIssue.malformed,
            ),
            (
              'STL: text that is no solid is malformed',
              text('hello'),
              QuarkModelFormat.stl,
              const QuarkModelLimits(),
              QuarkModelParseIssue.malformed,
            ),
            (
              'STL: a vertex that is not a number is malformed',
              text('solid x\nouter loop\nvertex 0 zero 0\n endloop\n endsolid'),
              QuarkModelFormat.stl,
              const QuarkModelLimits(),
              QuarkModelParseIssue.malformed,
            ),
            (
              'STL: an empty solid has no surfaces',
              text('solid empty\n endsolid empty\n'),
              QuarkModelFormat.stl,
              const QuarkModelLimits(),
              QuarkModelParseIssue.noSurfaces,
            ),
            (
              'STL: a binary count over the cap is refused before it is read',
              stl,
              QuarkModelFormat.stl,
              const QuarkModelLimits(maxTriangles: 1),
              QuarkModelParseIssue.tooManyTriangles,
            ),
            (
              'STL: an ASCII file over the triangle cap stops there',
              text('solid x\n${facet * 3}endsolid'),
              QuarkModelFormat.stl,
              const QuarkModelLimits(maxTriangles: 2),
              QuarkModelParseIssue.tooManyTriangles,
            ),
            (
              'STL: reading past the time cap gives up',
              text('solid x\n${facet * 5000}endsolid'),
              QuarkModelFormat.stl,
              const QuarkModelLimits(maxDuration: Duration.zero),
              QuarkModelParseIssue.tooSlow,
            ),
            (
              'a file over the size cap is refused before it is parsed',
              stl,
              QuarkModelFormat.stl,
              const QuarkModelLimits(maxBytes: 100),
              QuarkModelParseIssue.tooLarge,
            ),
            (
              'OBJ: vertices without faces have no surfaces',
              text('v 0 0 0\nv 1 1 1\n'),
              QuarkModelFormat.obj,
              const QuarkModelLimits(),
              QuarkModelParseIssue.noSurfaces,
            ),
            (
              'OBJ: more vertices than the cap allows stops there',
              text('v 0 0 0\n' * 10),
              QuarkModelFormat.obj,
              const QuarkModelLimits(maxTriangles: 2),
              QuarkModelParseIssue.tooManyTriangles,
            ),
            (
              'PLY: a body shorter than the header promises is malformed',
              Uint8List.sublistView(ply, 0, ply.length - 20),
              QuarkModelFormat.ply,
              const QuarkModelLimits(),
              QuarkModelParseIssue.malformed,
            ),
            (
              'PLY: a point cloud has no surfaces',
              text(
                'ply\nformat ascii 1.0\nelement vertex 1\nproperty float x\n'
                'property float y\nproperty float z\nend_header\n1 2 3\n',
              ),
              QuarkModelFormat.ply,
              const QuarkModelLimits(),
              QuarkModelParseIssue.noSurfaces,
            ),
            (
              'PLY: a declared face count over the cap is refused up front',
              ply,
              QuarkModelFormat.ply,
              const QuarkModelLimits(maxTriangles: 0),
              QuarkModelParseIssue.tooManyTriangles,
            ),
          ]) {
        test(description, () {
          expect(issueOf(bytes, format, limits), issue);
        });
      }
    });
  });

  /// `parseQuarkModel` for 3MF (#3226): the zip and its inflater, the model
  /// XML, build and component transforms, parts named across the package,
  /// and the files and bombs it refuses.
  group('QuarkModel3mf', () {
    /// [entries] as a zip archive, each DEFLATE-compressed unless [stored].
    /// [declaredSize] replaces every entry's uncompressed size in the
    /// directory, the lie a zip bomb tells.
    Uint8List zip(
      Map<String, Uint8List> entries, {
      bool stored = false,
      int? declaredSize,
    }) {
      final out = BytesBuilder();
      final central = BytesBuilder();
      for (final MapEntry(key: name, value: content) in entries.entries) {
        final nameBytes = utf8.encode(name);
        final data = stored
            ? content
            : Uint8List.fromList(ZLibCodec(raw: true).encode(content));
        final size = declaredSize ?? content.length;
        final offset = out.length;
        final local = ByteData(30)
          ..setUint32(0, 0x04034b50, Endian.little)
          ..setUint16(4, 20, Endian.little)
          ..setUint16(8, stored ? 0 : 8, Endian.little)
          ..setUint32(18, data.length, Endian.little)
          ..setUint32(22, size, Endian.little)
          ..setUint16(26, nameBytes.length, Endian.little);
        out
          ..add(local.buffer.asUint8List())
          ..add(nameBytes)
          ..add(data);
        final record = ByteData(46)
          ..setUint32(0, 0x02014b50, Endian.little)
          ..setUint16(4, 20, Endian.little)
          ..setUint16(6, 20, Endian.little)
          ..setUint16(10, stored ? 0 : 8, Endian.little)
          ..setUint32(20, data.length, Endian.little)
          ..setUint32(24, size, Endian.little)
          ..setUint16(28, nameBytes.length, Endian.little)
          ..setUint32(42, offset, Endian.little);
        central
          ..add(record.buffer.asUint8List())
          ..add(nameBytes);
      }
      final directoryOffset = out.length;
      final directory = central.takeBytes();
      out.add(directory);
      final end = ByteData(22)
        ..setUint32(0, 0x06054b50, Endian.little)
        ..setUint16(8, entries.length, Endian.little)
        ..setUint16(10, entries.length, Endian.little)
        ..setUint32(12, directory.length, Endian.little)
        ..setUint32(16, directoryOffset, Endian.little);
      out.add(end.buffer.asUint8List());
      return out.takeBytes();
    }

    const String rels = '''<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Target="/3D/3dmodel.model" Id="rel0"
    Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
</Relationships>''';

    /// A unit square, two triangles in the XY plane, as object [id].
    String squareObject(int id) =>
        '''
    <object id="$id" type="model">
      <mesh>
        <vertices>
          <vertex x="0" y="0" z="0"/>
          <vertex x="1" y="0" z="0"/>
          <vertex x="1" y="1" z="0"/>
          <vertex x="0" y="1" z="0"/>
        </vertices>
        <triangles>
          <triangle v1="0" v2="1" v3="2"/>
          <triangle v1="0" v2="2" v3="3"/>
        </triangles>
      </mesh>
    </object>''';

    /// A model part holding [resources] and building [items].
    String model(String resources, String items) =>
        '''
<?xml version="1.0" encoding="UTF-8"?>
<!-- written by a test -->
<model unit="millimeter" xml:lang="en-US"
    xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"
    xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06">
  <metadata name="Title">Square &amp; co</metadata>
  <resources>$resources
  </resources>
  <build>$items
  </build>
</model>''';

    /// A package whose `3D/3dmodel.model` is [modelXml], with [extra] parts.
    Uint8List package(
      String modelXml, {
      Map<String, String> extra = const {},
      bool stored = false,
    }) => zip({
      '[Content_Types].xml': utf8.encode('<Types/>'),
      '_rels/.rels': utf8.encode(rels),
      '3D/3dmodel.model': utf8.encode(modelXml),
      for (final MapEntry(:key, :value) in extra.entries)
        key: utf8.encode(value),
    }, stored: stored);

    final Uint8List square = package(
      model(squareObject(1), '<item objectid="1"/>'),
    );

    bool startsWithBytes(Uint8List bytes, int at, List<int> prefix) {
      for (var i = 0; i < prefix.length; i++) {
        if (bytes[at + i] != prefix[i]) return false;
      }
      return true;
    }

    QuarkModelMesh parse(Uint8List bytes) =>
        parseQuarkModel(bytes, QuarkModelFormat.threeMf);

    QuarkModelParseIssue? issueOf(
      Uint8List bytes, {
      QuarkModelLimits limits = const QuarkModelLimits(),
    }) {
      try {
        parseQuarkModel(bytes, QuarkModelFormat.threeMf, limits: limits);
        return null;
      } on QuarkModelParseException catch (e) {
        return e.issue;
      }
    }

    test('a deflated package draws its build item, Z-up', () {
      final mesh = parse(square);
      expect(mesh.vertexCount, 4);
      expect(mesh.triangleCount, 2);
      expect(mesh.isZUp, isTrue);
      expect(mesh.indices, [0, 1, 2, 0, 2, 3]);
      expect(mesh.min, [0, 0, 0]);
      expect(mesh.max, [1, 1, 0]);
      // Counter-clockwise from above: the normal points up.
      expect(mesh.normals.sublist(0, 3), [0, 0, 1]);
    });

    test('stored entries, and no relationships, read 3D/3dmodel.model', () {
      final bytes = zip({
        '3d/3DModel.model': utf8.encode(
          model(squareObject(1), '<item objectid="1"/>'),
        ),
      }, stored: true);
      expect(parse(bytes).triangleCount, 2);
    });

    test('the relationships name the model part, never anything outside', () {
      const custom = '''
<Relationships>
  <Relationship TargetMode="External" Target="https://example.com/x.model"
    Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
  <Relationship Target="/Models/Part%20A.model"
    Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
</Relationships>''';
      final bytes = zip({
        '_rels/.rels': utf8.encode(custom),
        'Models/Part A.model': utf8.encode(
          model(squareObject(7), '<item objectid="7"/>'),
        ),
      });
      expect(parse(bytes).triangleCount, 2);
    });

    test('build and component transforms compose, item after component', () {
      // Object 2 is object 1 scaled by 2 in x; the item moves it up 10.
      final mesh = parse(
        package(
          model('''${squareObject(1)}
    <object id="2" type="model">
      <components>
        <component objectid="1" transform="2 0 0 0 1 0 0 0 1 0 0 0"/>
      </components>
    </object>''', '<item objectid="2" transform="1 0 0 0 1 0 0 0 1 5 0 10"/>'),
        ),
      );
      expect(mesh.min, [5, 0, 10]);
      expect(mesh.max, [7, 1, 10]);
    });

    test('two items draw an object twice, and a mirror keeps faces out', () {
      final mesh = parse(
        package(
          model(squareObject(1), '''
    <item objectid="1"/>
    <item objectid="1" transform="1 0 0 0 1 0 0 0 -1 0 0 -3"/>'''),
        ),
      );
      expect(mesh.triangleCount, 4);
      expect(mesh.min, [0, 0, -3]);
      // The mirrored copy's corners are swapped, so its normal is the
      // mirror image of the original's rather than a copy of it.
      expect(mesh.indices.sublist(6), [4, 6, 5, 4, 7, 6]);
      expect(mesh.normals.sublist(6, 9), [0, 0, -1]);
    });

    test('a component in another part is read from the same package', () {
      final mesh = parse(
        package(
          model('''
    <object id="1" type="model">
      <components>
        <component p:path="/3D/Objects/square.model" objectid="4"
          transform="1 0 0 0 1 0 0 0 1 0 0 2"/>
      </components>
    </object>''', '<item objectid="1"/>'),
          extra: {'3D/Objects/square.model': model(squareObject(4), '')},
        ),
      );
      expect(mesh.triangleCount, 2);
      expect(mesh.min, [0, 0, 2]);
    });

    test('a package with nothing built has no surfaces', () {
      expect(
        issueOf(package(model(squareObject(1), ''))),
        QuarkModelParseIssue.noSurfaces,
      );
    });

    test('a zip bomb stops at the size cap, whatever size it declares', () {
      final padding = ' ' * (4 << 20);
      final bomb = zip({
        '3D/3dmodel.model': utf8.encode(
          model('${squareObject(1)}$padding', '<item objectid="1"/>'),
        ),
      }, declaredSize: 100);
      expect(bomb.length, lessThan(64 << 10));
      expect(
        issueOf(bomb, limits: const QuarkModelLimits(maxBytes: 1 << 20)),
        QuarkModelParseIssue.tooLarge,
      );
      // The archive and what it inflates to share the one cap.
      expect(
        issueOf(square, limits: QuarkModelLimits(maxBytes: square.length + 10)),
        QuarkModelParseIssue.tooLarge,
      );
    });

    test('the triangle and time caps hold', () {
      expect(
        issueOf(square, limits: const QuarkModelLimits(maxTriangles: 1)),
        QuarkModelParseIssue.tooManyTriangles,
      );
      // Each object holds the next twice, 30 deep: a billion squares from a
      // file of a few kilobytes.
      final nested = StringBuffer(squareObject(0));
      for (var i = 1; i <= 30; i++) {
        nested.write('''
    <object id="$i"><components>
      <component objectid="${i - 1}"/><component objectid="${i - 1}"/>
    </components></object>''');
      }
      final bytes = package(model('$nested', '<item objectid="30"/>'));
      expect(
        issueOf(
          bytes,
          limits: const QuarkModelLimits(
            maxTriangles: 1 << 30,
            maxDuration: Duration(milliseconds: 50),
          ),
        ),
        anyOf(
          QuarkModelParseIssue.tooSlow,
          QuarkModelParseIssue.tooManyTriangles,
        ),
      );
    });

    test('broken packages are malformed, never a crash', () {
      final cases = <String, Uint8List>{
        'not a zip': utf8.encode('solid nothing'),
        'truncated': Uint8List.sublistView(square, 0, square.length ~/ 2),
        'no model part': zip({'_rels/.rels': utf8.encode(rels)}),
        'not a model': package('<scene/>'),
        'a DTD': package(
          '<!DOCTYPE model [<!ENTITY a "aaaa">]>'
          '${model(squareObject(1), '<item objectid="1"/>')}',
        ),
        'an unknown object': package(
          model(squareObject(1), '<item objectid="2"/>'),
        ),
        'a vertex past the end': package(
          model(
            squareObject(1).replaceFirst('v3="3"', 'v3="4"'),
            '<item objectid="1"/>',
          ),
        ),
        'a coordinate that is not a number': package(
          model(
            squareObject(1).replaceFirst('x="1"', 'x="1mm"'),
            '<item objectid="1"/>',
          ),
        ),
        'a short transform': package(
          model(squareObject(1), '<item objectid="1" transform="1 0 0"/>'),
        ),
        'an object that holds itself': package(
          model('''
    <object id="1"><components><component objectid="1"/></components>
    </object>''', '<item objectid="1"/>'),
        ),
        'an unclosed tag': package('<model><resources><object id="1"'),
        // Never fetched.
        'a part outside the package': package(
          model('''
    <object id="1" type="model">
      <components>
        <component p:path="https://example.com/a.model" objectid="1"/>
      </components>
    </object>''', '<item objectid="1"/>'),
        ),
        'more entries than a package could need': zip({
          for (var i = 0; i < 10001; i++) 'f$i': Uint8List(0),
        }, stored: true),
        'corrupt deflate': () {
          final bytes = Uint8List.fromList(square);
          // Overwrite the start of the model's compressed data: block type 3.
          final name = utf8.encode('3D/3dmodel.model');
          var at = 0;
          while (!startsWithBytes(bytes, at, name)) {
            at++;
          }
          bytes.fillRange(at + name.length, at + name.length + 20, 0xff);
          return bytes;
        }(),
      };
      for (final MapEntry(:key, :value) in cases.entries) {
        expect(issueOf(value), QuarkModelParseIssue.malformed, reason: key);
      }
    });

    group('inflate', () {
      Uint8List roundTrip(List<int> data, {int level = 6}) => inflate(
        Uint8List.fromList(ZLibCodec(raw: true, level: level).encode(data)),
        maxLength: data.length,
        tick: () {},
      );

      test('fixed, dynamic and stored blocks round-trip', () {
        final random = Random(3226);
        // Text-like bytes with repeats: dynamic codes and long matches.
        final words = [for (var i = 0; i < 64; i++) 'w$i '];
        final text = utf8.encode(
          List.generate(40000, (_) => words[random.nextInt(64)]).join(),
        );
        expect(roundTrip(text), text);
        expect(roundTrip(text, level: 0), text);
        // A few bytes get a fixed-code block.
        expect(
          roundTrip(utf8.encode('to be or not to be')),
          utf8.encode('to be or not to be'),
        );
        // Noise is stored rather than coded.
        final noise = List.generate(100000, (_) => random.nextInt(256));
        expect(roundTrip(noise, level: 9), noise);
        expect(roundTrip(const []), isEmpty);
      });

      test('output past the cap throws, whatever the input claims', () {
        final zeros = ZLibCodec(raw: true).encode(Uint8List(1 << 20));
        expect(
          () => inflate(
            Uint8List.fromList(zeros),
            maxLength: 1000,
            tick: () {},
            expectedLength: 10,
          ),
          throwsA(
            isA<QuarkModelParseException>().having(
              (e) => e.issue,
              'issue',
              QuarkModelParseIssue.tooLarge,
            ),
          ),
        );
      });
    });
  });

  /// `parseQuarkModel` for glTF (#3225): GLB and JSON with each kind of
  /// buffer, node transforms, every triangle mode, and the files it refuses.
  group('QuarkModelGltf', () {
    Uint8List floats(List<double> values) =>
        Float32List.fromList(values).buffer.asUint8List();

    Uint8List shorts(List<int> values) =>
        Uint16List.fromList(values).buffer.asUint8List();

    /// The unit square in the XY plane: four float corners (48 bytes), then the
    /// two triangles' six ushort indices (12 bytes).
    final Uint8List squareBin = Uint8List.fromList([
      ...floats([0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0]),
      ...shorts([0, 1, 2, 0, 2, 3]),
    ]);

    /// A glTF document drawing [squareBin] from a buffer at [uri] (the GLB's
    /// binary chunk when null), through [nodes] (node 0 is the scene's root),
    /// with [primitive] in place of the indexed triangle list.
    Map<String, Object?> squareGltf({
      String? uri,
      List<Map<String, Object?>>? nodes,
      Map<String, Object?>? primitive,
      Map<String, Object?>? extra,
    }) => {
      'asset': {'version': '2.0'},
      'buffers': [
        {'byteLength': 60, 'uri': ?uri},
      ],
      'bufferViews': [
        {'buffer': 0, 'byteLength': 48},
        {'buffer': 0, 'byteOffset': 48, 'byteLength': 12},
      ],
      'accessors': [
        {'bufferView': 0, 'componentType': 5126, 'count': 4, 'type': 'VEC3'},
        {'bufferView': 1, 'componentType': 5123, 'count': 6, 'type': 'SCALAR'},
      ],
      'meshes': [
        {
          'primitives': [
            primitive ??
                {
                  'attributes': {'POSITION': 0},
                  'indices': 1,
                },
          ],
        },
      ],
      'nodes':
          nodes ??
          [
            {'mesh': 0},
          ],
      'scenes': [
        {
          'nodes': [0],
        },
      ],
      ...?extra,
    };

    /// [document] as a GLB, with [bin] as its binary chunk.
    Uint8List glb(Map<String, Object?> document, [Uint8List? bin]) {
      final text = utf8.encode(jsonEncode(document));
      final jsonLength = (text.length + 3) & ~3;
      final binLength = bin == null ? 0 : (bin.length + 3) & ~3;
      final total = 12 + 8 + jsonLength + (bin == null ? 0 : 8 + binLength);
      final out = Uint8List(total);
      final data = ByteData.sublistView(out)
        ..setUint32(0, 0x46546C67, Endian.little)
        ..setUint32(4, 2, Endian.little)
        ..setUint32(8, total, Endian.little)
        ..setUint32(12, jsonLength, Endian.little)
        ..setUint32(16, 0x4E4F534A, Endian.little);
      out.setAll(20, text);
      out.fillRange(20 + text.length, 20 + jsonLength, 0x20);
      if (bin != null) {
        final at = 20 + jsonLength;
        data
          ..setUint32(at, binLength, Endian.little)
          ..setUint32(at + 4, 0x004E4942, Endian.little);
        out.setAll(at + 8, bin);
      }
      return out;
    }

    /// [document] as a `.gltf` file.
    Uint8List gltf(Map<String, Object?> document) =>
        utf8.encode(jsonEncode(document));

    String dataUri(Uint8List bytes) =>
        'data:application/octet-stream;base64,${base64.encode(bytes)}';

    QuarkModelParseIssue? issueOf(
      Uint8List bytes, {
      QuarkModelLimits limits = const QuarkModelLimits(),
      Map<String, Uint8List> resources = const {},
    }) {
      try {
        parseQuarkModel(
          bytes,
          QuarkModelFormat.gltf,
          limits: limits,
          resources: resources,
        );
        return null;
      } on QuarkModelParseException catch (e) {
        return e.issue;
      }
    }

    QuarkModelMesh parse(
      Uint8List bytes, [
      Map<String, Uint8List> resources = const {},
    ]) => parseQuarkModel(bytes, QuarkModelFormat.gltf, resources: resources);

    test('GLB: an indexed square from the binary chunk', () {
      final mesh = parse(glb(squareGltf(), squareBin));
      expect(mesh.triangleCount, 2);
      expect(mesh.vertexCount, 4);
      expect(mesh.isZUp, isFalse);
      expect(mesh.indices, [0, 1, 2, 0, 2, 3]);
      expect(mesh.size, (x: 1.0, y: 1.0, z: 0.0));
      expect(mesh.normals.sublist(0, 3), [0, 0, 1]);
    });

    test('JSON: a buffer embedded as a data URI', () {
      final mesh = parse(gltf(squareGltf(uri: dataUri(squareBin))));
      expect(mesh.triangleCount, 2);
    });

    test('JSON: a sibling .bin, named by its decoded file name', () {
      final bytes = gltf(squareGltf(uri: 'square%20mesh.bin'));
      expect(quarkModelResources(bytes, QuarkModelFormat.gltf), [
        'square mesh.bin',
      ]);
      final mesh = parse(bytes, {'square mesh.bin': squareBin});
      expect(mesh.triangleCount, 2);
      // Not handed the sibling, the parser has nothing to read.
      expect(issueOf(bytes), QuarkModelParseIssue.malformed);
    });

    test('a buffer outside the model\'s folder is never asked for', () {
      for (final uri in [
        'https://example.com/a.bin',
        'file:///etc/passwd',
        '/abs/a.bin',
        '../a.bin',
        'sub/a.bin',
        'sub%2Fa.bin',
        '..',
      ]) {
        final bytes = gltf(squareGltf(uri: uri));
        expect(quarkModelResources(bytes, QuarkModelFormat.gltf), isEmpty);
        expect(
          issueOf(bytes, resources: {uri: squareBin}),
          QuarkModelParseIssue.malformed,
          reason: uri,
        );
      }
    });

    test('other formats need no resources', () {
      expect(quarkModelResources(Uint8List(10), QuarkModelFormat.stl), isEmpty);
    });

    test('node transforms are flattened, parent then child', () {
      final mesh = parse(
        glb(
          squareGltf(
            nodes: [
              {
                'scale': [2, 2, 2],
                'children': [1],
              },
              {
                'mesh': 0,
                'translation': [10, 0, 0],
                // A quarter turn about X stands the square up in XZ.
                'rotation': [0.7071067811865476, 0, 0, 0.7071067811865476],
              },
            ],
          ),
          squareBin,
        ),
      );
      expect(mesh.min[0], closeTo(20, 1e-5));
      expect(mesh.max[0], closeTo(22, 1e-5));
      expect(mesh.size.y, closeTo(0, 1e-5));
      expect(mesh.size.z, closeTo(2, 1e-5));
    });

    test('a matrix places the mesh, and a mirror keeps faces outward', () {
      final mesh = parse(
        glb(
          squareGltf(
            nodes: [
              {
                'mesh': 0,
                'matrix': [-1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 0, 0, 1],
              },
            ],
          ),
          squareBin,
        ),
      );
      expect(mesh.min[0], 4);
      expect(mesh.max[0], 5);
      // Mirrored in X, the square still faces +Z.
      expect(mesh.normals.sublist(0, 3), [0, 0, 1]);
    });

    test('a mesh used by two nodes is drawn twice', () {
      final mesh = parse(
        glb(
          squareGltf(
            nodes: [
              {
                'mesh': 0,
                'children': [1],
              },
              {
                'mesh': 0,
                'translation': [0, 0, 3],
              },
            ],
          ),
          squareBin,
        ),
      );
      expect(mesh.triangleCount, 4);
      expect(mesh.size.z, 3);
    });

    test('non-indexed lists, strips and fans', () {
      for (final (mode, triangles) in [(4, 1), (5, 2), (6, 2)]) {
        final mesh = parse(
          glb(
            squareGltf(
              primitive: {
                'attributes': {'POSITION': 0},
                'mode': mode,
              },
            ),
            squareBin,
          ),
        );
        expect(mesh.triangleCount, triangles, reason: 'mode $mode');
      }
    });

    test('normalized ushort positions are scaled to 0..1', () {
      final bin = Uint8List.fromList([
        ...shorts([0, 0, 0, 65535, 0, 0, 0, 65535, 0]),
        0, 0, // padding to four bytes
      ]);
      final mesh = parse(
        glb({
          'asset': {'version': '2.0'},
          'buffers': [
            {'byteLength': bin.length},
          ],
          'bufferViews': [
            {'buffer': 0, 'byteLength': 18},
          ],
          'accessors': [
            {
              'bufferView': 0,
              'componentType': 5123,
              'normalized': true,
              'count': 3,
              'type': 'VEC3',
            },
          ],
          'meshes': [
            {
              'primitives': [
                {
                  'attributes': {'POSITION': 0},
                },
              ],
            },
          ],
        }, bin),
      );
      expect(mesh.size, (x: 1.0, y: 1.0, z: 0.0));
    });

    test('points and lines have no surfaces', () {
      expect(
        issueOf(
          glb(
            squareGltf(
              primitive: {
                'attributes': {'POSITION': 0},
                'mode': 0,
              },
            ),
            squareBin,
          ),
        ),
        QuarkModelParseIssue.noSurfaces,
      );
    });

    test('the caps hold, sibling buffers included', () {
      expect(
        issueOf(
          glb(squareGltf(), squareBin),
          limits: const QuarkModelLimits(maxTriangles: 1),
        ),
        QuarkModelParseIssue.tooManyTriangles,
      );
      final bytes = gltf(squareGltf(uri: 'a.bin'));
      expect(
        issueOf(
          bytes,
          limits: QuarkModelLimits(maxBytes: bytes.length + 59),
          resources: {'a.bin': squareBin},
        ),
        QuarkModelParseIssue.tooLarge,
      );
    });

    test('broken files are malformed, never a crash', () {
      final cases = <String, Uint8List>{
        'not JSON': utf8.encode('{"asset": '),
        'glTF 1.0': gltf({
          'asset': {'version': '1.0'},
        }),
        'truncated GLB': Uint8List.sublistView(
          glb(squareGltf(), squareBin),
          0,
          30,
        ),
        'GLB without a binary chunk': glb(squareGltf()),
        'index past the vertices': glb(
          squareGltf(),
          Uint8List.fromList([
            ...squareBin.sublist(0, 48),
            ...shorts([0, 1, 9, 0, 2, 3]),
          ]),
        ),
        'accessor past its view': glb(
          squareGltf(
            extra: {
              'accessors': [
                {
                  'bufferView': 0,
                  'componentType': 5126,
                  'count': 5,
                  'type': 'VEC3',
                },
              ],
              'meshes': [
                {
                  'primitives': [
                    {
                      'attributes': {'POSITION': 0},
                    },
                  ],
                },
              ],
            },
          ),
          squareBin,
        ),
        'a node cycle': glb(
          squareGltf(
            nodes: [
              {
                'mesh': 0,
                'children': [1],
              },
              {
                'children': [0],
              },
            ],
          ),
          squareBin,
        ),
        'Draco': glb(
          squareGltf(
            extra: {
              'extensionsRequired': ['KHR_draco_mesh_compression'],
            },
          ),
          squareBin,
        ),
        'a string where a number goes': glb(
          squareGltf(
            nodes: [
              {'mesh': '0'},
            ],
          ),
          squareBin,
        ),
      };
      for (final MapEntry(:key, :value) in cases.entries) {
        expect(issueOf(value), QuarkModelParseIssue.malformed, reason: key);
      }
    });
  });
}
