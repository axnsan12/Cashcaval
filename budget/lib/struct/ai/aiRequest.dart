import 'dart:typed_data';

// The kinds of Gemini use. Consent is asked once per kind on each device, before its first request.
enum AiPurpose {
  receipt,
  statementTemplate,
  statementRows,
  scanTemplate,
  // A conversation about unmatched rows, with their dates and amounts.
  reconcileRows,
  // Which of the user's categories fits a new title. It runs by itself once the user turned it on.
  categorySuggestion,
}

// A file sent with a request, as it is sent: after any resizing and with its metadata removed.
class AiAttachment {
  const AiAttachment({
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

// The two kinds of model. A text model writes an answer. A decision model answers yes/no questions, or picks one of the
// given answers, with a probability, and writes nothing.
enum AiModelKind { text, decision }

// A question for a decision model: a yes/no question, or one that picks from `options`. The model sees everything but
// the ID.
class AiQuestion {
  const AiQuestion({
    required this.id,
    required this.text,
    required this.yes,
    required this.no,
  }) : options = null;

  const AiQuestion.choice({
    required this.id,
    required this.text,
    required Map<String, String> this.options,
  })  : yes = "",
        no = "";

  // Names the answer. Letters, digits, "_" and "-".
  final String id;
  final String text;
  // What a yes and a no mean. Empty for a choice.
  final String yes;
  final String no;
  // What each answer of a choice means, by its key: 2 to 255 of them. Null for a yes/no question.
  final Map<String, String>? options;
}

// A function that a text model can call in a conversation. The app runs it and sends the result back.
class AiFunction {
  const AiFunction({required this.name, required this.description, required this.parameters});

  final String name;
  final String description;
  // The JSON schema of the arguments.
  final Map<String, Object?> parameters;
}

// An answer of a text model, and what the app says to it in the same conversation.
class AiFollowUp {
  const AiFollowUp({required this.answer, required this.message});

  // The answer's text, as the model wrote it.
  final String answer;
  final String message;
}

// Everything an AI request sends. The Ask AI sheet, the Prompt Preview page and the send path
// all take this object, so what the user reviews is what goes out. Only GeminiClient turns it into
// an HTTP body.
class AiRequest {
  const AiRequest({
    required this.purpose,
    required this.instructions,
    this.data = const [],
    this.attachments = const [],
    this.responseSchema,
    required this.model,
    this.temperature = 0,
    this.dataLabels = const [],
    this.dataNotes = const [],
    this.functions = const [],
    this.questions,
    this.first,
    this.followUps = const [],
  });

  final AiPurpose purpose;
  // The system instruction. For a decision model, what the questions are about.
  final String instructions;
  // The text parts, each sent as it is: sample rows, rows to pair, context lines.
  final List<String> data;
  final List<AiAttachment> attachments;
  // The JSON schema of the answer. Null for a plain text answer.
  final Map<String, Object?>? responseSchema;
  final String model;
  final double temperature;
  // Names of the data parts for the sheet and the preview, matched by index. Never sent.
  final List<String> dataLabels;
  // What the sheet says about each data part in place of its first line, matched by index. Never sent.
  final List<String> dataNotes;
  // What the model can call. With functions, the request opens a conversation.
  final List<AiFunction> functions;
  // The questions for a decision model, which gets them and the instructions alone. Null for a text
  // model.
  final List<AiQuestion>? questions;
  // Another request that goes out before this one, such as the questions that a decision model answers before a
  // conversation. The sheet and the preview show it with this one.
  final AiRequest? first;
  // What was said after the first message, oldest first. The model answers the last one. Only for a text model.
  final List<AiFollowUp> followUps;

  AiModelKind get modelKind =>
      questions == null ? AiModelKind.text : AiModelKind.decision;

  String? dataLabel(int index) =>
      index < dataLabels.length ? dataLabels[index] : null;

  String? dataNote(int index) => index < dataNotes.length ? dataNotes[index] : null;

  AiRequest copyWith({
    String? model,
    List<String>? data,
    List<String>? dataLabels,
    List<AiAttachment>? attachments,
    List<AiFollowUp>? followUps,
  }) {
    return AiRequest(
      purpose: purpose,
      instructions: instructions,
      data: data ?? this.data,
      attachments: attachments ?? this.attachments,
      responseSchema: responseSchema,
      model: model ?? this.model,
      temperature: temperature,
      dataLabels: dataLabels ?? this.dataLabels,
      dataNotes: dataNotes,
      functions: functions,
      questions: questions,
      first: first,
      followUps: followUps ?? this.followUps,
    );
  }
}
