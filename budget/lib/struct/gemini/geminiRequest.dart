import 'dart:typed_data';

// The kinds of Gemini use. Consent is asked once per kind on each device, before its first request.
enum GeminiPurpose {
  receipt,
  statementTemplate,
  statementRows,
  scanTemplate,
  reconcile,
}

// A file sent with a request, as it is sent: after any resizing and with its metadata removed.
class GeminiAttachment {
  const GeminiAttachment({
    required this.name,
    required this.mimeType,
    required this.bytes,
    this.width,
    this.height,
  });

  final String name;
  final String mimeType;
  final Uint8List bytes;
  // The pixel size of an image, for the Prompt Preview. Null for other files.
  final int? width;
  final int? height;

  bool get isImage => mimeType.startsWith("image/");
  int get size => bytes.length;
}

// The temperature Gemini 3 models are tuned for. Below it, they can repeat themselves until the answer
// is cut off, which a long pattern invites.
const double geminiDefaultTemperature = 1;

// Everything a Gemini call sends. The Ask Gemini sheet, the Prompt Preview page and the send path
// all take this object, so what the user reviews is what goes out. Only GeminiClient turns it into
// an HTTP body.
class GeminiRequest {
  const GeminiRequest({
    required this.purpose,
    required this.instructions,
    this.data = const [],
    this.attachments = const [],
    this.responseSchema,
    required this.model,
    this.temperature = 0,
    this.dataLabels = const [],
  });

  final GeminiPurpose purpose;
  // The system instruction.
  final String instructions;
  // The text parts, each sent as it is: sample rows, rows to pair, context lines.
  final List<String> data;
  final List<GeminiAttachment> attachments;
  // The JSON schema of the answer. Null for a plain text answer.
  final Map<String, Object?>? responseSchema;
  final String model;
  final double temperature;
  // Names of the data parts for the sheet and the preview, matched by index. Never sent.
  final List<String> dataLabels;

  String? dataLabel(int index) =>
      index < dataLabels.length ? dataLabels[index] : null;

  GeminiRequest copyWith({
    String? model,
    List<String>? data,
    List<String>? dataLabels,
    List<GeminiAttachment>? attachments,
  }) {
    return GeminiRequest(
      purpose: purpose,
      instructions: instructions,
      data: data ?? this.data,
      attachments: attachments ?? this.attachments,
      responseSchema: responseSchema,
      model: model ?? this.model,
      temperature: temperature,
      dataLabels: dataLabels ?? this.dataLabels,
    );
  }
}
