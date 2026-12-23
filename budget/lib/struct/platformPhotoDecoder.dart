// Decodes the photos that the image package can't, with the decoders of Android or the browser.
export 'platformPhotoDecoder_native.dart'
    if (dart.library.js_interop) 'platformPhotoDecoder_web.dart';
