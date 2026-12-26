import 'dart:convert';

import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Calls `/api/v1/photos/markup/signature`: the signature an account draws
/// once and places on photos with the markup editor's Signature tool
/// (#4642).
///
/// The Quark keeps it in one hidden file in the account's home, so every
/// client signed in to the account places the same one.
class PhotoSignatureService with AuthenticatedService {
  static final PhotoSignatureService _instance = PhotoSignatureService._();
  PhotoSignatureService._();

  /// The one service.
  static PhotoSignatureService get instance => _instance;

  /// api: none
  static Uri get _uri =>
      apiBaseUri.replace(path: '$apiBasePath/photos/markup/signature');

  /// The account's saved signature, or null when it has none.
  ///
  /// api: GET /api/v1/photos/markup/signature
  static Future<PhotoMarkupSignature?> loadSignature() async {
    final response = await instance.authenticatedGet(_uri);
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to load the signature');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final signature = body['signature'] as Map<String, dynamic>?;
    return signature == null ? null : PhotoMarkupSignature.fromJson(signature);
  }

  /// Saves [signature] as the account's, in place of any it had.
  ///
  /// api: PUT /api/v1/photos/markup/signature
  static Future<void> saveSignature(PhotoMarkupSignature signature) async {
    final response = await instance.authenticatedPut(
      _uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(signature.toJson()),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to save the signature');
    }
  }
}
