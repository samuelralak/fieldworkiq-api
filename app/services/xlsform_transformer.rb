module XlsformTransformer
  # Parses raw model output (XLSForm JSON) into the shape the dashboard expects.
  #
  # Model outputs:
  #   { "survey": [{ "type": "select_one water_source", ... }], "choices": [...], "settings": [...] }
  #
  # Dashboard expects:
  #   survey:   [{ type, name, label, required (bool), constraint, relevant, choiceList }]
  #   choices:  [{ list_name, name, label }]
  #   settings: [{ key, value }]

  THINK_TAG_RE = /\A<think>.*?<\/think>\s*/m

  module_function

  def parse(raw_content)
    cleaned = strip_think_tags(raw_content).strip
    json = JSON.parse(cleaned)

    {
      survey: transform_survey(json["survey"] || []),
      choices: transform_choices(json["choices"] || []),
      settings: transform_settings(json["settings"] || [])
    }
  rescue JSON::ParserError => e
    { error: "Invalid JSON from model: #{e.message}", raw: cleaned }
  end

  def strip_think_tags(text)
    text.gsub(THINK_TAG_RE, "")
  end

  def transform_survey(rows)
    rows.map do |row|
      type_raw = row["type"] || ""
      type, choice_list = split_type(type_raw)

      {
        type: type_raw,
        name: row["name"] || "",
        label: extract_label(row),
        required: row["required"] == "yes" || row["required"] == true,
        constraint: row["constraint"],
        relevant: row["relevant"],
        calculation: row["calculation"],
        choiceList: choice_list
      }.compact
    end
  end

  def transform_choices(rows)
    rows.map do |row|
      {
        list_name: row["list_name"] || "",
        name: row["name"] || "",
        label: extract_label(row)
      }
    end
  end

  # Model sometimes outputs "label::en" or "label::English" instead of "label"
  def extract_label(row)
    return row["label"] if row["label"]

    label_key = row.keys.find { |k| k.start_with?("label") }
    label_key ? row[label_key] : ""
  end

  def split_type(type_str)
    parts = type_str.split(" ", 2)
    if parts.length == 2 && %w[select_one select_multiple].include?(parts[0])
      [parts[0], parts[1]]
    else
      [type_str, nil]
    end
  end

  def transform_settings(settings)
    return settings if settings.is_a?(Array) && settings.first.is_a?(Hash) && settings.first.key?("key")

    # Model returns [{ "form_title": "...", "form_id": "..." }] — flatten to key/value pairs
    if settings.is_a?(Array) && settings.first.is_a?(Hash)
      settings.first.map { |k, v| { key: k, value: v } }
    else
      []
    end
  end

  def summarize(form_data)
    return form_data[:error] if form_data[:error]

    survey = form_data[:survey] || []
    choices = form_data[:choices] || []
    settings = form_data[:settings] || []

    title = settings.find { |s| s[:key] == "form_title" }&.dig(:value) || "Untitled Form"
    field_count = survey.size
    choice_lists = choices.map { |c| c["list_name"] || c[:list_name] }.uniq.size

    features = []
    features << "skip logic" if survey.any? { |f| f[:relevant] }
    features << "validation rules" if survey.any? { |f| f[:constraint] }
    features << "calculations" if survey.any? { |f| f[:calculation] || f[:type]&.include?("calculate") }
    features << "#{choice_lists} choice lists" if choice_lists > 0

    groups = survey.count { |f| f[:type]&.include?("begin_group") }
    features << "#{groups} groups" if groups > 0

    repeats = survey.count { |f| f[:type]&.include?("begin_repeat") }
    features << "repeat groups" if repeats > 0

    summary = "Generated **#{title}** with **#{field_count} fields**."
    summary += "\n\nIncludes: #{features.join(', ')}." if features.any?
    summary += "\n\nThe form is ready for review. You can ask me to modify fields, add sections, or adjust validation rules."
    summary
  end
end
