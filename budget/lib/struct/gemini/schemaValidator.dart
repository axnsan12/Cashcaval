// Checks a decoded Gemini answer against the response schema that the request sent
// (docs/features/external-accounts.md §7.8). Gemini follows the schema most of the time; this makes
// sure a template that does not follow it is refused instead of half read. The schema is the
// OpenAPI subset that Gemini accepts: type, properties, required, items, enum and nullable.

// Returns the problems of `value` against `schema`, each as a path and a reason such as
// "$.rows[2].date: expected a string". An empty list means the value fits.
List<String> validateAgainstSchema(Map<String, Object?> schema, Object? value) {
  List<String> problems = [];
  _check(schema, value, r"$", problems);
  return problems;
}

void _check(
  Map<String, Object?> schema,
  Object? value,
  String path,
  List<String> problems,
) {
  if (value == null) {
    if (schema["nullable"] != true) problems.add("$path: missing or null");
    return;
  }
  Object? type = schema["type"];
  switch (type) {
    case "OBJECT":
      if (value is! Map) {
        problems.add("$path: expected an object");
        return;
      }
      Map<String, Object?> properties =
          (schema["properties"] as Map?)?.cast<String, Object?>() ?? const {};
      for (Object? name in (schema["required"] as List?) ?? const []) {
        if (!value.containsKey(name)) problems.add("$path.$name: required");
      }
      for (MapEntry<String, Object?> property in properties.entries) {
        if (!value.containsKey(property.key)) continue;
        _check(
          (property.value as Map).cast<String, Object?>(),
          value[property.key],
          "$path.${property.key}",
          problems,
        );
      }
    case "ARRAY":
      if (value is! List) {
        problems.add("$path: expected a list");
        return;
      }
      Map<String, Object?>? items = (schema["items"] as Map?)
          ?.cast<String, Object?>();
      if (items != null) {
        for (int i = 0; i < value.length; i++) {
          _check(items, value[i], "$path[$i]", problems);
        }
      }
    case "STRING":
      if (value is! String) {
        problems.add("$path: expected a string");
        return;
      }
      List? allowed = schema["enum"] as List?;
      if (allowed != null && !allowed.contains(value)) {
        problems.add("$path: not one of ${allowed.join(", ")}");
      }
    case "BOOLEAN":
      if (value is! bool) problems.add("$path: expected a boolean");
    case "INTEGER":
      if (value is! int) problems.add("$path: expected an integer");
    case "NUMBER":
      if (value is! num) problems.add("$path: expected a number");
  }
}
