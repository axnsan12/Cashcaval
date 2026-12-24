import 'dart:async';
import 'dart:ui' as ui;

import 'package:budget/struct/photoPixels.dart';
import 'package:budget/struct/platformPhotoDecoder.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// Shows an AVIF or HEIC photo that Flutter's own image widget can't, such as any AVIF on the web. The
// decoder of Android or the browser reads it. Shows `failed` for every other file, and when that decoder
// can't read the photo either.
class PlatformDecodedPhoto extends StatefulWidget {
  const PlatformDecodedPhoto(
      {required this.bytes, required this.failed, super.key});

  final Uint8List bytes;
  final Widget failed;

  @override
  State<PlatformDecodedPhoto> createState() => _PlatformDecodedPhotoState();
}

class _PlatformDecodedPhotoState extends State<PlatformDecodedPhoto> {
  late bool failed = !needsPlatformDecoder(widget.bytes);
  ui.Image? image;

  @override
  void initState() {
    super.initState();
    if (!failed) decode();
  }

  Future<void> decode() async {
    try {
      PhotoPixels photo = await platformPhotoDecoder(widget.bytes);
      Completer<ui.Image> decoded = Completer();
      ui.decodeImageFromPixels(photo.rgba, photo.width, photo.height,
          ui.PixelFormat.rgba8888, decoded.complete);
      ui.Image result = await decoded.future;
      if (!mounted) return result.dispose();
      setState(() => image = result);
    } catch (e) {
      print("Error decoding a photo: " + e.toString());
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  void dispose() {
    image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (failed) return widget.failed;
    if (image != null) return RawImage(image: image);
    return const Padding(
      padding: EdgeInsetsDirectional.symmetric(vertical: 40),
      child: Center(child: CircularProgressIndicator()),
    );
  }
}
