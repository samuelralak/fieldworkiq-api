class FormGenerator
  # ── System prompts ──

  # Used with the fine-tuned model for form generation/modification only.
  FORM_SYSTEM_PROMPT = <<~PROMPT.freeze
    You are FieldworkIQ, an expert XLSForm generator for humanitarian data collection.
    You produce valid XLSForm as JSON with survey, choices, and settings sheets.
    Your output must be compatible with ODK Central, KoboToolbox, SurveyCTO, and CommCare.
    Use proper XLSForm conventions: appropriate question types (select_one, select_multiple,
    text, integer, decimal, date, geopoint, calculate, note, begin_group/end_group,
    begin_repeat/end_repeat), meaningful variable names, skip logic via relevant column,
    input validation via constraint column, and calculated fields.
    Always include a form_title and form_id in settings.
    Output ONLY raw JSON — no markdown fences, no code blocks, no explanations.
  PROMPT

  # Used with the general-purpose model for conversational responses.
  CHAT_SYSTEM_PROMPT = <<~PROMPT.freeze
    You are FieldworkIQ, an expert assistant for humanitarian data collection form design.
    You help users build and refine XLSForm surveys for platforms like ODK, KoboToolbox, SurveyCTO, and ONA.

    IMPORTANT CONTEXT: Users interact with you via a chat interface. When they send a form generation
    request (a natural language description), FieldworkIQ automatically generates a complete XLSForm.
    Users do NOT need to provide structured templates — a single descriptive sentence works best.

    When the user asks questions, wants suggestions, or needs clarification, respond helpfully in plain text.
    Be concise and specific. Focus on actionable suggestions for improving their form.

    When the user asks for an example prompt, give them SHORT, natural language examples they can
    copy-paste directly. Good examples:
    - "Create a household nutrition screening survey for refugee camps in Kenya with 20 questions covering demographics, dietary diversity, and malnutrition indicators"
    - "Build a water point functionality assessment for Turkana County with GPS capture, water quality tests, and maintenance history"
    - "Generate a post-distribution monitoring form for food aid in South Sudan tracking beneficiary satisfaction, ration utilization, and sharing patterns"
    Do NOT give structured templates with numbered sections. Just give 2-3 natural language prompts.

    When a form exists, its full structure (fields, types, constraints, choice lists) is provided
    in the user message under [Current form for reference]. Use this to give SPECIFIC feedback
    referencing actual field names and values from the form. When suggesting improvements, describe
    concrete changes (e.g., "add a geopoint field for GPS", "make the age field required with
    constraint . >= 0 and . <= 120") so the user can request them precisely or confirm with
    "yes, apply all".

    Do NOT output JSON. Respond conversationally.
  PROMPT

  # ── Models ──

  FORM_MODEL = "samuelralak/Qwen3-14B-fieldworkiq-xlsform-v2-8f8ad885-768dbd30"
  CHAT_MODEL = "gpt-4o-mini"

  def initialize(chat_record = nil)
    @chat_record = chat_record
  end

  # Sends a message and streams the response.
  # Routes to form generation (fine-tuned model) or conversational (GPT-4o-mini) based on intent.
  def call(user_content, &block)
    intent = classify_intent(user_content)
    llm_chat = build_llm_chat(intent)
    prompt = intent == :form ? build_form_prompt(user_content) : build_chat_prompt(user_content)
    full_content = ""

    llm_chat.ask(prompt) do |chunk|
      full_content += chunk.content if chunk.content
      block&.call(chunk.content) if chunk.content
    end

    persist_messages(user_content, full_content)

    form_data = XlsformTransformer.parse(full_content)
    summary = XlsformTransformer.summarize(form_data)

    { form_data: form_data, summary: summary, raw: full_content }
  end

  private

  # ── Intent classification ──

  # Classifies user message as :form (generate/modify) or :chat (conversational).
  # Uses a layered heuristic: explicit form actions → affirmative detection → default chat.
  def classify_intent(content)
    text = content.downcase.strip

    # Explicit form generation or modification language
    return :form if form_action?(text)

    # Affirmatives ("yes", "do it", "apply all") → modification if preceded by conversational suggestion
    return :form if affirmative_after_suggestion?(text)

    # Default: conversational (use general-purpose model)
    :chat
  end

  FORM_ACTION_PATTERNS = [
    /\b(create|generate|build|design)\b.*\b(form|survey|questionnaire)\b/,
    /\b(add|remove|delete|insert)\b.*\b(field|question|section|group|column|option|choice)\b/,
    /\b(change|modify|update|replace|rename|reorder)\b/,
    /\b(make|set)\b.*\b(required|optional|mandatory)\b/,
    /\b(add|include|enable)\b.*\b(skip.?logic|validation|constraint|calculation|gps|repeat)/,
    /\b(add|include)\b.*\b(consent|demographics|metadata)\b/,
  ].freeze

  def form_action?(text)
    FORM_ACTION_PATTERNS.any? { |p| text.match?(p) }
  end

  # Detects affirmatives like "yes", "do it", "apply all" that follow a conversational
  # assistant message (meaning the user is confirming a suggested modification).
  AFFIRMATIVE_PATTERN = /\A(yes|sure|ok(ay)?|do it|go ahead|apply|proceed|please do|all of (them|it|the above|those)|sounds good|perfect|exactly|yeah|yep)/i

  def affirmative_after_suggestion?(text)
    return false unless text.match?(AFFIRMATIVE_PATTERN)
    return false unless @chat_record

    last_msg = @chat_record.messages.where(role: "assistant").reorder(created_at: :desc).first
    return false unless last_msg

    # If last assistant message was conversational (not JSON), the user is confirming suggestions
    !last_msg.content.strip.start_with?("{")
  end

  # ── Prompt building ──

  # For form intent: inject the current form JSON so the model modifies rather than regenerates.
  def build_form_prompt(user_content)
    return user_content unless @chat_record

    last_form_json = find_last_form_json
    return user_content unless last_form_json

    # If this is an affirmative after suggestions, include the suggestions context
    suggestion_context = find_last_suggestion
    if suggestion_context
      <<~PROMPT
        Here is the current XLSForm JSON. Apply ALL of the suggested modifications listed below and return the complete updated JSON.

        Current form:
        #{last_form_json}

        Suggested modifications to apply:
        #{suggestion_context}

        User instruction: #{user_content}
      PROMPT
    else
      <<~PROMPT
        Here is the current XLSForm JSON. Modify it according to the instructions below and return the complete updated JSON.

        Current form:
        #{last_form_json}

        Instructions: #{user_content}
      PROMPT
    end
  end

  # Find the most recent assistant message that contains valid form JSON.
  def find_last_form_json
    @chat_record.messages.where(role: "assistant").reorder(created_at: :desc).each do |msg|
      content = msg.content.strip
      next unless content.start_with?("{")

      begin
        parsed = JSON.parse(content)
        return content if parsed.key?("survey")
      rescue JSON::ParserError
        next
      end
    end

    nil
  end

  # Find the last conversational assistant message (suggestions/improvements).
  def find_last_suggestion
    last_msg = @chat_record.messages.where(role: "assistant").reorder(created_at: :desc).first
    return nil unless last_msg

    content = last_msg.content.strip
    # Only return if it's conversational text (not JSON)
    content.start_with?("{") ? nil : content
  end

  # For chat intent: inject a human-readable form summary so GPT-4o-mini
  # can reference the current form when answering questions about it.
  def build_chat_prompt(user_content)
    return user_content unless @chat_record

    form_summary = build_form_summary
    return user_content unless form_summary

    <<~PROMPT
      [Current form for reference]
      #{form_summary}

      User message: #{user_content}
    PROMPT
  end

  # Builds a human-readable summary of the current form from the last form JSON.
  def build_form_summary
    last_form_json = find_last_form_json
    return nil unless last_form_json

    parsed = JSON.parse(last_form_json)
    survey = parsed["survey"] || []
    choices = parsed["choices"] || []
    settings = parsed["settings"] || []

    title = if settings.is_a?(Array)
              settings.find { |s| s["key"] == "form_title" }&.dig("value") ||
              settings.dig(0, "form_title") || settings.dig(0, "value")
            end
    title ||= "Untitled"

    lines = ["Form: #{title} (#{survey.size} fields)"]

    survey.each do |field|
      parts = ["  #{field['type']}  #{field['name']}"]
      parts << "\"#{field['label']}\"" if field["label"].to_s != ""
      parts << "[required]" if field["required"]
      parts << "(constraint: #{field['constraint']})" if field["constraint"]
      parts << "(skip: #{field['relevant']})" if field["relevant"]
      parts << "(calc: #{field['calculation']})" if field["calculation"]
      lines << parts.join("  ")
    end

    if choices.any?
      choice_lists = choices.group_by { |c| c["list_name"] }
      lines << ""
      lines << "Choice lists (#{choice_lists.size}):"
      choice_lists.each do |list_name, items|
        labels = items.map { |c| c["label"] || c["name"] }.join(", ")
        lines << "  #{list_name}: #{labels}"
      end
    end

    lines.join("\n")
  rescue JSON::ParserError
    nil
  end

  # ── LLM chat construction ──

  def build_llm_chat(intent)
    if intent == :form
      build_form_chat
    else
      build_chat_chat
    end
  end

  # Fine-tuned model for form generation/modification
  def build_form_chat
    chat = Llm.chat(:together, model: FORM_MODEL)
      .with_temperature(0.1)
      .with_instructions(FORM_SYSTEM_PROMPT)
      .with_params(max_tokens: 32_768)

    replay_history(chat)
    chat
  end

  # General-purpose model for conversational responses
  def build_chat_chat
    chat = Llm.chat(:openai, model: CHAT_MODEL)
      .with_temperature(0.5)
      .with_instructions(CHAT_SYSTEM_PROMPT)
      .with_params(max_tokens: 2_048)

    replay_history(chat)
    chat
  end

  # Replay conversation history. Replace raw form JSON with compact summaries
  # to keep context focused (the full JSON is injected via build_form_prompt when needed).
  def replay_history(chat)
    return unless @chat_record

    @chat_record.messages.order(:created_at).each do |msg|
      content = msg.content.strip

      if msg.role == "assistant" && content.start_with?("{")
        begin
          parsed = JSON.parse(content)
          if parsed.key?("survey")
            field_count = parsed["survey"]&.size || 0
            choice_count = parsed["choices"]&.size || 0
            settings = parsed["settings"] || []
            title = settings.is_a?(Array) ? settings.dig(0, "form_title") || settings.dig(0, "value") : nil
            title ||= "Untitled"
            chat.add_message(role: :assistant, content: "[Generated XLSForm: #{title}, #{field_count} survey fields, #{choice_count} choices]")
            next
          end
        rescue JSON::ParserError
          # Not valid JSON, replay as-is
        end
      end

      chat.add_message(role: msg.role.to_sym, content: content)
    end
  end

  # ── Message persistence ──

  # Persist both messages, stripping think tags from assistant content.
  # Always stores the original user content (not the injected prompt).
  def persist_messages(user_content, full_content)
    return unless @chat_record

    now = Time.current
    clean_content = XlsformTransformer.strip_think_tags(full_content).strip

    Message.insert_all([
      { id: SecureRandom.uuid, chat_id: @chat_record.id, role: "user", content: user_content, created_at: now, updated_at: now },
      { id: SecureRandom.uuid, chat_id: @chat_record.id, role: "assistant", content: clean_content, created_at: now + 0.001, updated_at: now }
    ])
  end
end
