/// The four stages of the guided cloud provider import wizard (#904).
enum CloudImportStep {
  /// Step 1: pick the cloud provider the user is migrating from.
  chooseProvider,

  /// Step 2: follow provider-specific instructions to export `.zip` archives.
  instructions,

  /// Step 3: pick destination drive/folder, queue `.zip` files, and review
  /// cleanup behavior before starting.
  upload,

  /// Step 4: watch upload and import/extraction progress, then open results.
  progress;

  /// Human-readable step labels shown in the step indicator and sidebar.
  static const List<String> labels = [
    'Choose provider',
    'Export instructions',
    'Upload & import',
    'Importing',
  ];
}
