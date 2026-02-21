module Llm
  # Provider context registry.
  # Each context scopes API keys and base URLs so providers don't collide.
  #
  # Usage:
  #   Llm.chat(:together, model: "samuelralak/Qwen3-14B-fieldworkiq-xlsform-v2-...")
  #   Llm.chat(:anthropic, model: "claude-sonnet-4-20250514")
  #   Llm.chat(:openai, model: "gpt-4o")
  #
  module_function

  PROVIDERS = {
    together: -> {
      RubyLLM.context do |c|
        c.openai_api_key = ENV.fetch("TOGETHER_API_KEY")
        c.openai_api_base = "https://api.together.xyz/v1"
        c.openai_use_system_role = true
      end
    },

    anthropic: -> {
      RubyLLM.context do |c|
        c.anthropic_api_key = ENV.fetch("ANTHROPIC_API_KEY")
      end
    },

    openai: -> {
      RubyLLM.context do |c|
        c.openai_api_key = ENV.fetch("OPENAI_API_KEY")
      end
    }
  }.freeze

  def context(provider)
    builder = PROVIDERS.fetch(provider) { raise ArgumentError, "Unknown provider: #{provider}. Available: #{PROVIDERS.keys.join(', ')}" }
    builder.call
  end

  def chat(provider, **opts)
    ctx = context(provider)

    # Together.AI and other OpenAI-compatible endpoints need explicit provider hint
    # and assume_model_exists since custom/fine-tuned models aren't in the registry
    if provider == :together
      opts[:provider] ||= :openai
      opts[:assume_model_exists] = true
    end

    ctx.chat(**opts)
  end
end
