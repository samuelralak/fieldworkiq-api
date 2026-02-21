RubyLLM.configure do |config|
  # Standard providers for agentic workflows
  config.anthropic_api_key = ENV.fetch("ANTHROPIC_API_KEY", nil)
  config.openai_api_key = ENV.fetch("OPENAI_API_KEY", nil)

  config.use_new_acts_as = true
end
