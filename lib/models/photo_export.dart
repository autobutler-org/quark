/// What `POST /api/v0/photos/export` answers (#4209): the new file, for one
/// photo exported in the request, or the job exporting several.
typedef PhotoExportOutcome = ({String? relPath, int? jobId});
