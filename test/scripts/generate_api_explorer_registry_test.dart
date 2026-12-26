import 'package:flutter_test/flutter_test.dart';

import '../../scripts/generate_api_explorer_registry.dart' as gen;

/// An OpenAPI 3.1 spec with operations: one a fixture service calls, one it
/// does not, plus a JSON requestBody and multipart form-data upload.
const _openApi = '''
{
  "openapi": "3.1.0",
  "paths": {
    "/api/v1/widgets/{id}": {
      "get": {
        "tags": ["widgets"],
        "summary": "Get a widget",
        "parameters": [
          {"name": "id", "in": "path", "required": true, "schema": {"type": "integer"}}
        ],
        "responses": {
          "200": {
            "description": "OK",
            "content": {
              "application/json": {
                "schema": {"\$ref": "#/components/schemas/Widget"}
              }
            }
          }
        }
      },
      "post": {
        "tags": ["widgets"],
        "summary": "Update a widget",
        "requestBody": {
          "description": "Widget payload",
          "required": true,
          "content": {
            "application/json": {
              "schema": {"\$ref": "#/components/schemas/Widget"}
            }
          }
        },
        "responses": {
          "200": {"description": "OK"}
        }
      },
      "delete": {"tags": ["widgets"], "summary": "Delete a widget"}
    },
    "/api/v1/widgets/upload": {
      "post": {
        "tags": ["widgets"],
        "summary": "Upload a widget file",
        "requestBody": {
          "required": true,
          "content": {
            "multipart/form-data": {
              "schema": {
                "type": "object",
                "required": ["file"],
                "properties": {
                  "file": {"type": "string", "format": "binary", "description": "Payload"}
                }
              }
            }
          }
        },
        "responses": {
          "201": {"description": "Created"}
        }
      }
    }
  },
  "components": {
    "schemas": {
      "Widget": {"type": "object", "properties": {"name": {"type": "string"}}}
    }
  }
}
''';

/// A service whose one method calls the spec's GET and an endpoint the spec
/// does not have.
const _service = r'''
class WidgetService with AuthenticatedService {
  /// Loads a widget and its parts.
  ///
  /// api: GET /api/v1/widgets/{id}
  /// api: GET /api/v1/widgets/{id}/parts
  static Future<void> load(int id) async {
    await instance.authenticatedGet(apiBaseUri.resolve('/api/v1/widgets/$id'));
    await instance.authenticatedGet(
      apiBaseUri.resolve('/api/v1/widgets/$id/parts'),
    );
  }
}
''';

void main() {
  test('the registry is the union of the spec and the service tags', () {
    final result = gen.generateRegistry(
      swaggerJson: _openApi,
      sources: const {'lib/services/widget_service.dart': _service},
    );

    expect(result.errors, isEmpty);
    final byKey = {
      for (final e in result.endpoints) '${e.method} ${e.path}': e,
    };
    expect(byKey.keys, [
      'POST /api/v1/widgets/upload',
      'GET /api/v1/widgets/{id}',
      'POST /api/v1/widgets/{id}',
      'DELETE /api/v1/widgets/{id}',
      'GET /api/v1/widgets/{id}/parts',
    ]);

    // In both: the spec's entry plus its caller.
    final both = byKey['GET /api/v1/widgets/{id}']!;
    expect(both.spec, isNotNull);
    expect(both.callers, ['WidgetService.load']);
    // Spec only: no caller.
    final specOnly = byKey['DELETE /api/v1/widgets/{id}']!;
    expect(specOnly.spec, isNotNull);
    expect(specOnly.callers, isEmpty);
    // Tag only: not in the spec.
    final tagOnly = byKey['GET /api/v1/widgets/{id}/parts']!;
    expect(tagOnly.spec, isNull);
    expect(tagOnly.callers, ['WidgetService.load']);

    // The $ref is resolved into both response and request schemas.
    expect(
      result.source,
      contains(
        r'''schema: '{"type":"object","properties":{"name":{"type":"string"}}}',''',
      ),
    );
    expect(
      result.source,
      contains(
        r'''requestSchema: '{"type":"object","properties":{"name":{"type":"string"}}}',''',
      ),
    );
    expect(result.source, contains('location: ApiParameterLocation.formData'));
    expect(result.source, contains("type: 'file'"));
    expect(result.source, contains('inSwagger: false'));
  });

  test('an untagged HTTP call or a malformed tag fails with file:line', () {
    const untagged = r'''
class WidgetService with AuthenticatedService {
  /// Deletes a widget.
  static Future<void> delete(int id) =>
      instance.authenticatedDelete(apiBaseUri.resolve('/api/v1/widgets/$id'));

  /// Builds a URI; its callers name the endpoint.
  ///
  /// api: none
  static Uri _uri(String path) => apiBaseUri.resolve('/api/v1$path');

  /// Fetches a widget.
  ///
  /// api: FETCH /widgets
  static Future<void> fetch() async {}
}
''';
    final result = gen.generateRegistry(
      swaggerJson: _openApi,
      sources: const {'lib/services/widget_service.dart': untagged},
    );

    expect(result.errors, hasLength(2));
    expect(
      result.errors[0],
      startsWith(
        'lib/services/widget_service.dart:3: WidgetService.delete calls the '
        'Quark but its doc has no api: tag.',
      ),
    );
    expect(
      result.errors[1],
      startsWith(
        'lib/services/widget_service.dart:13: malformed tag '
        '"api: FETCH /widgets" on WidgetService.fetch.',
      ),
    );
  });

  test('a member that names apiBasePath needs a tag', () {
    const untagged = r'''
class WidgetService {
  static Uri uri() => apiBaseUri.resolve('$apiBasePath/widgets');
}
''';
    final result = gen.generateRegistry(
      swaggerJson: _openApi,
      sources: const {'lib/services/widget_service.dart': untagged},
    );

    expect(result.errors, hasLength(1));
    expect(result.errors.single, contains('WidgetService.uri calls the Quark'));
  });
}
