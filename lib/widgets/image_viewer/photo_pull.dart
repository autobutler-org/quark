/// How far a swipe down has taken the photo viewer, for whatever fades with
/// it (#5723).
///
/// [down] runs from 0, at rest, to 1, pulled
/// `ImageViewerConfig.dismissFadeDistance`. [leaving] runs from 0 to 1 once
/// the viewer has been asked to close and the photo is on its way out.
typedef PhotoPull = ({double down, double leaving});

/// A photo at rest.
const PhotoPull photoAtRest = (down: 0, leaving: 0);
