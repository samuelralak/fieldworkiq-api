module Api
  module V1
    class MessagesController < BaseController
      include ActionController::Live

      # POST /api/v1/chats/:chat_id/messages
      # Adds a message to an existing chat and generates a follow-up.
      def create
        chat_record = Chat.find(params[:chat_id])

        stream_generation(chat_record, params.require(:content))
      end

      private

      def stream_generation(chat_record, user_content)
        response.headers["Content-Type"] = "text/event-stream"
        response.headers["Cache-Control"] = "no-cache"
        response.headers["X-Accel-Buffering"] = "no"

        generator = FormGenerator.new(chat_record)

        result = generator.call(user_content) do |chunk|
          write_sse("chunk", { content: chunk })
        end

        if result[:form_data][:error]
          # Non-JSON response — treat as conversational message
          write_sse("message", { content: result[:form_data][:raw] || result[:raw] })
        else
          write_sse("form_data", {
            survey: result[:form_data][:survey],
            choices: result[:form_data][:choices],
            settings: result[:form_data][:settings],
            summary: result[:summary]
          })
        end

        write_sse("done", {})
      rescue => e
        Rails.logger.error("Form generation error: #{e.message}\n#{e.backtrace.first(5).join("\n")}")
        write_sse("error", { message: "Generation failed: #{e.message}" })
      ensure
        response.stream.close
      end

      def write_sse(event, data)
        response.stream.write("event: #{event}\ndata: #{data.to_json}\n\n")
      end
    end
  end
end
