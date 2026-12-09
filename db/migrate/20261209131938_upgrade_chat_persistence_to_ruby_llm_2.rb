class UpgradeChatPersistenceToRubyLlm2 < ActiveRecord::Migration[7.1]
  class LegacyChat < ActiveRecord::Base
    self.table_name = "chats"
  end

  class LegacyMessage < ActiveRecord::Base
    self.table_name = "messages"
  end

  class LegacyToolCall < ActiveRecord::Base
    self.table_name = "tool_calls"
  end

  def up
    rename_column :chats, :model_id, :legacy_model_id
    add_reference :chats, :ruby_llm_model, foreign_key: { to_table: :ruby_llm_models }
    add_column :chats, :cancelled, :boolean, default: false, null: false
    add_column :chats, :claim_token, :string
    add_column :chats, :claimed_until, :datetime
    add_index :chats, :claimed_until, where: "claim_token IS NOT NULL"

    add_column :messages, :cache_until_here, :boolean, default: false, null: false
    add_column :messages, :cache_ttl, :string
    add_column :messages, :thinking_text, :text
    add_column :messages, :thinking_signature, :text
    add_column :messages, :citations, :jsonb
    add_column :messages, :server_tool_calls, :jsonb
    add_column :messages, :raw_content, :jsonb
    add_column :messages, :raw_reasoning, :jsonb
    add_column :messages, :phase, :string
    add_column :messages, :continuation, :text
    add_column :messages, :finish_reason, :string

    backfill_chats
    backfill_usage
    backfill_tool_calls
    change_column_null :chats, :ruby_llm_model_id, false
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "RubyLLM 2 can write chat data that the old schema cannot represent"
  end

  private

  def backfill_chats
    LegacyChat.reset_column_information
    return unless LegacyChat.exists?

    RubyLLM.models.load_from_json
    RubyLLM::ActiveRecord::Model.save_to_database

    @models = {}
    LegacyChat.distinct.pluck(:legacy_model_id).each do |id|
      model_id = id.presence || RubyLLM.config.default_model
      model = @models[model_id] ||= registry_record(model_id)
      LegacyChat.where(legacy_model_id: id).update_all(ruby_llm_model_id: model.id)
    end
  end

  def registry_record(model_id)
    model = RubyLLM.models.find_configured(model_id)
    RubyLLM::ActiveRecord::Model.find_by!(model_id: model.id, provider: model.provider)
  rescue RubyLLM::ModelNotFoundError
    # OpenAI is this app's provider. Keep old IDs even if the catalog no longer lists them.
    RubyLLM::ActiveRecord::Model.from_llm(RubyLLM::Model.default(model_id, "openai")).tap(&:save!)
  end

  def backfill_usage
    LegacyMessage.where.not(input_tokens: nil).or(LegacyMessage.where.not(output_tokens: nil)).find_each do |message|
      chat = LegacyChat.find(message.chat_id)
      model = RubyLLM::ActiveRecord::Model.find(chat.ruby_llm_model_id)
      model_id = message[:model_id].presence || model.model_id

      RubyLLM::ActiveRecord::Usage.create!(
        chat_type: "Chat", chat_id: chat.id, message_type: "Message", message_id: message.id,
        operation: "chat", status: "succeeded", provider: legacy_provider(model_id, model.provider), model: model_id,
        input_tokens: message.input_tokens, output_tokens: message.output_tokens,
        created_at: message.created_at, updated_at: message.updated_at
      )
    end
  end

  def legacy_provider(model_id, fallback)
    RubyLLM.models.find_configured(model_id).provider
  rescue RubyLLM::ModelNotFoundError
    fallback
  end

  def backfill_tool_calls
    LegacyToolCall.find_each do |call|
      result_id = LegacyMessage.where(tool_call_id: call.id).pick(:id)

      RubyLLM::ActiveRecord::ToolCall.create!(
        message_type: "Message", message_id: call.message_id,
        result_type: ("Message" if result_id), result_id: result_id,
        tool_call_id: "call_legacy_#{call.id}", name: call.name.presence || "legacy_tool",
        arguments: legacy_arguments(call.arguments), created_at: call.created_at, updated_at: call.updated_at
      )
    end
  end

  def legacy_arguments(text)
    arguments = JSON.parse(text.presence || "{}", allow_duplicate_key: true)
    arguments.is_a?(Hash) ? arguments : {}
  rescue JSON::ParserError
    # Keep the result link. The original text remains in tool_calls.
    {}
  end
end
