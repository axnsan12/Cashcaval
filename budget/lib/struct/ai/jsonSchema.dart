// Turns a response schema into the standard JSON Schema that providers other than Gemini take. The app
// writes its schemas as the OpenAPI subset that Gemini accepts: upper-case types, nullable and
// propertyOrdering.

// Returns `schema` in the strict form: every property is required, no other one is allowed, and a value
// that can be left out can be null instead. The longest length of a list becomes a sentence of its
// description, because some providers refuse a strict schema with maxItems.
Map<String, Object?> standardJsonSchema(Map<String, Object?> schema) {
  bool nullable = schema["nullable"] == true;
  String type = (schema["type"] as String).toLowerCase();
  List<Object?>? allowed = schema["enum"] as List<Object?>?;
  Map<String, Object?>? properties = (schema["properties"] as Map?)?.cast<String, Object?>();
  Set<Object?> required = {...?(schema["required"] as List?)};
  List<Object> description = [
    ?schema["description"],
    if (schema["maxItems"] case int most) "At most $most items.",
  ];
  return {
    "type": nullable ? [type, "null"] : type,
    if (description.isNotEmpty) "description": description.join(" "),
    if (allowed != null) "enum": [...allowed, if (nullable) null],
    if (properties != null) ...{
      "properties": {
        for (MapEntry<String, Object?> property in properties.entries)
          property.key: standardJsonSchema({
            ...(property.value as Map).cast<String, Object?>(),
            if (!required.contains(property.key)) "nullable": true,
          }),
      },
      "required": properties.keys.toList(),
      "additionalProperties": false,
    },
    if (schema["items"] case Map items)
      "items": standardJsonSchema(items.cast<String, Object?>()),
  };
}

// Returns the parameters of a function in the standard form. What the model can leave out stays optional.
Map<String, Object?> plainJsonSchema(Map<String, Object?> schema) => {
      for (MapEntry<String, Object?> e in schema.entries)
        e.key: switch ((e.key, e.value)) {
          ("type", String type) => type.toLowerCase(),
          ("properties", Map properties) => {
              for (MapEntry property in properties.entries)
                property.key: plainJsonSchema((property.value as Map).cast<String, Object?>()),
            },
          ("items", Map items) => plainJsonSchema(items.cast<String, Object?>()),
          _ => e.value,
        },
    };
