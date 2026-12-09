require "test_helper"

class ChatsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "signed-in users can open the chat list" do
    sign_in User.create!(email: "chats@example.com", password: "password123")

    get chats_path

    assert_response :success
    assert_select "form[action=?]", chats_path
  end

  test "new chats save their RubyLLM model" do
    user = User.create!(email: "chats@example.com", password: "password123")
    sign_in user

    assert_difference -> { user.chats.count } do
      post chats_path
    end

    chat = user.chats.last
    assert_redirected_to chat_path(chat)
    assert_equal RubyLLM.config.default_model, chat.model_id
  end
end
