module Api
  module V1
    class ChatsController < BaseController
      include ActionController::Live

      # POST /api/v1/chats
      # Creates a new chat and generates the first form.
      # Streams SSE events: chunk (raw text), form_data (parsed), done.
      def create
        id = SecureRandom.uuid
        now = Time.current
        Chat.insert({ id: id, created_at: now, updated_at: now })
        chat_record = Chat.find(id)

        stream_generation(chat_record, params.require(:message))
      end

      # GET /api/v1/chats/:id
      def show
        chat_record = Chat.find(params[:id])

        messages = chat_record.messages.order(:created_at).map do |msg|
          { id: msg.id, role: msg.role, content: msg.content, created_at: msg.created_at }
        end

        render json: { id: chat_record.id, messages: messages }
      end

      private

      def stream_generation(chat_record, user_content)
        response.headers["Content-Type"] = "text/event-stream"
        response.headers["Cache-Control"] = "no-cache"
        response.headers["X-Accel-Buffering"] = "no"

        # Send chat ID immediately so the frontend can track it
        write_sse("chat_id", { id: chat_record.id })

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
