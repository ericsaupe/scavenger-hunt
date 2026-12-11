# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Messages" do
  include ActiveSupport::Testing::TimeHelpers

  let(:hunt) { create(:hunt, owner_id: "organizer") }
  let(:team) { create(:team, hunt:, name: "Blue Bandits") }
  let(:turbo) { {"Accept" => "text/vnd.turbo-stream.html"} }

  before do
    Flipper.enable(:chat)
    cookies[:user_id] = "viewer"
  end

  def set_name(name)
    patch "/scavenger_hunts/#{hunt.code}/chat_name", params: {name:}, headers: turbo
  end

  def send_message(content, announcement: nil)
    post "/scavenger_hunts/#{hunt.code}/messages", params: {message: {content:, announcement:}.compact}, headers: turbo
  end

  describe "POST /messages with media" do
    def send_media(blob, content: "")
      post "/scavenger_hunts/#{hunt.code}/messages", params: {message: {content:, media: blob.signed_id}}, headers: turbo
    end

    def upload(fixture, content_type: nil)
      ActiveStorage::Blob.create_and_upload!(io: Rails.root.join("spec/fixtures", fixture).open, filename: File.basename(fixture), content_type:)
    end

    before do
      get "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"
      set_name("Eric")
    end

    context "with chat_media on" do
      before { Flipper.enable(:chat_media) }

      it "creates a photo-only message" do
        send_media(upload("test.jpg"))

        expect(response).to have_http_status(:ok)
        expect(hunt.messages.last.media).to be_attached
      end

      it "shows the composer error for an SVG" do
        send_media(upload("avatar.svg", content_type: "image/svg+xml"))

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(%(<template>That image type can't be used. Try a JPEG, PNG or HEIC photo.</template>))
        expect(response.body).not_to include("Media")
        expect(hunt.messages.count).to eq(0)
      end
    end

    it "shows the composer error for a signed id that does not resolve" do
      Flipper.enable(:chat_media)
      post "/scavenger_hunts/#{hunt.code}/messages", params: {message: {content: "", media: "garbage"}}, headers: turbo

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Your photo couldn't be uploaded. Try again.")
      expect(hunt.messages.count).to eq(0)
    end

    context "with chat_media on and a blob that cannot be used" do
      before { Flipper.enable(:chat_media) }

      it "refuses a blob already attached to another record" do
        submission = create(:team, hunt:).submissions.first
        submission.photo.attach(io: Rails.root.join("spec/fixtures/test.jpg").open, filename: "test.jpg")

        send_media(submission.photo.blob)

        expect(response).to have_http_status(:unprocessable_content)
        expect(hunt.messages.count).to eq(0)
        expect(submission.reload.photo).to be_attached
      end

      it "refuses a blob uploaded over an hour ago" do
        blob = upload("test.jpg")
        blob.update!(created_at: 2.hours.ago)

        send_media(blob)

        expect(response).to have_http_status(:unprocessable_content)
        expect(hunt.messages.count).to eq(0)
      end
    end

    it "ignores media when chat_media is off" do
      send_media(upload("test.jpg"), content: "hi")

      expect(response).to have_http_status(:ok)
      expect(hunt.messages.last.media).not_to be_attached
    end
  end

  describe "POST /messages" do
    it "asks for a name before the first message" do
      send_message("Hello")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Pick a name")
      expect(hunt.messages.count).to eq(0)
    end

    it "appends the sender's own message as a turbo stream with their name and team" do
      get "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"
      set_name("Eric")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Sending as <strong", "Eric", "Blue Bandits")

      send_message("Hello everyone")

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include(%(action="append" target="hunt_chat_#{hunt.id}"), "Hello everyone", "data-own")
      message = hunt.messages.last
      expect(message).to have_attributes(sender_name: "Eric", team:, user_id: "viewer", organizer: false)
    end

    it "signs the organizer's ordinary messages as the organizer, never with a team they peeked at" do
      cookies[:user_id] = "organizer"
      get "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"
      set_name("Host")
      expect(response.body).to include("Sending as <strong", "Host", "Organizer")
      expect(response.body).not_to include("Blue Bandits")

      send_message("Welcome!")

      expect(hunt.messages.last).to have_attributes(organizer: true, announcement: false, team: nil)
      expect(response.body).to include("Organizer", "Welcome!")
      expect(response.body).not_to include("data-announcement", "Announcement", "Blue Bandits")
    end

    it "gives whoever holds the remote the megaphone without taking it from the organizer" do
      hunt.update!(remote_holder_id: "phone")

      cookies[:user_id] = "phone"
      set_name("Host on the phone")
      send_message("Pizza at 7", announcement: "1")
      expect(response).to have_http_status(:ok)
      expect(hunt.messages.last).to have_attributes(organizer: true, announcement: true, user_id: "phone")

      cookies[:user_id] = "organizer"
      set_name("Host")
      send_message("Still me on the laptop", announcement: "1")
      expect(response).to have_http_status(:ok)
      expect(hunt.messages.last).to have_attributes(organizer: true, announcement: true, user_id: "organizer")

      cookies[:user_id] = "viewer"
      set_name("Eric")
      send_message("Me too?", announcement: "1")
      expect(response).to have_http_status(:forbidden)
    end

    it "lets the organizer mark a message as an announcement" do
      cookies[:user_id] = "organizer"
      set_name("Host")

      send_message("Pizza at 7", announcement: "1")

      expect(hunt.messages.last).to have_attributes(organizer: true, announcement: true)
      expect(response.body).to include("data-announcement", "Announcement")
    end

    it "rejects an announcement from anyone but the organizer" do
      set_name("Eric")

      send_message("Free pizza for everyone", announcement: "1")

      expect(response).to have_http_status(:forbidden)
      expect(response.body).to include("Only the organizer can send announcements")
      expect(hunt.messages.count).to eq(0)
    end

    it "rejects a message over 280 characters" do
      set_name("Eric")

      send_message("a" * 281)

      expect(response).to have_http_status(:unprocessable_content)
      expect(hunt.messages.count).to eq(0)
    end

    it "allows one message a second per viewer" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      set_name("Eric")

      send_message("One")
      send_message("Two")
      expect(response).to have_http_status(:too_many_requests)
      expect(response.body).to include("One message a second")

      cookies[:user_id] = "someone else"
      set_name("Dana")
      send_message("Three")
      expect(response).to have_http_status(:ok)

      travel 2.seconds do
        cookies[:user_id] = "viewer"
        set_name("Eric")
        send_message("Four")
        expect(response).to have_http_status(:ok)
      end

      expect(hunt.messages.order(:id).pluck(:content)).to eq(%w[One Three Four])
    end

    it "broadcasts the message and, for an announcement, the pin to the hunt's chat stream" do
      allow(Turbo::StreamsChannel).to receive(:broadcast_append_to)
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
      cookies[:user_id] = "organizer"
      set_name("Host")

      send_message("Welcome!")
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_replace_to)

      send_message("Pizza at 7", announcement: "1")

      expect(Turbo::StreamsChannel).to have_received(:broadcast_append_to)
        .with(hunt.chat_stream, hash_including(target: "hunt_chat_#{hunt.id}", partial: "messages/message")).twice
      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to)
        .with(hunt.chat_stream, hash_including(target: "chat_pinned_#{hunt.id}", partial: "messages/pinned")).once
      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to)
        .with(hunt.chat_stream, hash_including(target: "organizer_card_#{hunt.id}", partial: "messages/organizer_card")).once
    end

    it "is forbidden when the hunt turned chat off" do
      hunt.update!(chat_enabled: false)
      set_name("Eric")

      send_message("Hello")

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "PATCH /chat_name" do
    it "rejects a blank name" do
      set_name("   ")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Enter a name")
    end

    it "squishes and truncates the name" do
      set_name("  Eric   #{"x" * 60}")

      expect(response).to have_http_status(:ok)
      send_message("Hi")
      expect(hunt.messages.last.sender_name.length).to eq(40)
    end
  end

  describe "DELETE /messages/:id" do
    let!(:message) { create(:message, hunt:, content: "Oops") }

    it "is forbidden for anyone but the organizer" do
      delete "/scavenger_hunts/#{hunt.code}/messages/#{message.id}", headers: turbo

      expect(response).to have_http_status(:forbidden)
      expect(message.reload).not_to be_removed
    end

    it "lets whoever holds the remote remove a message" do
      hunt.update!(remote_holder_id: "phone")
      cookies[:user_id] = "phone"

      delete "/scavenger_hunts/#{hunt.code}/messages/#{message.id}", headers: turbo

      expect(response).to have_http_status(:ok)
      expect(message.reload).to be_removed
    end

    it "soft deletes and replaces the bubble for the organizer" do
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
      cookies[:user_id] = "organizer"

      delete "/scavenger_hunts/#{hunt.code}/messages/#{message.id}", headers: turbo

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(action="replace" target="message_#{message.id}"), "Message removed")
      expect(response.body).not_to include("Oops")
      expect(message.reload).to be_removed
      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to)
        .with(hunt.chat_stream, hash_including(target: message, partial: "messages/message")).once
    end
  end

  describe "GET /messages" do
    before { create_list(:message, 120, hunt:) }

    it "renders the whole sheet with the latest 50 and a frame that loads the earlier ones" do
      create(:message, hunt:, organizer: true, announcement: true, content: "Pinned for later")

      get "/scavenger_hunts/#{hunt.code}/messages", headers: {"Turbo-Frame" => "chat_box_#{hunt.id}"}

      expect(response).to have_http_status(:ok)
      expect(response.body).to match(/<turbo-frame[^>]*id="chat_box_#{hunt.id}"/)
      expect(response.body).to include("Everyone in the hunt", 'data-testid="chat-pinned"', "Pinned for later", "What should we call you?")
      ids = hunt.messages.order(:id).pluck(:id)
      expect(response.body.scan('data-testid="chat-message"').size).to eq(50)
      expect(response.body).to include(%(id="message_#{ids.last}"))
      expect(response.body).not_to include(%(id="message_#{ids[-51]}"))
      expect(response.body).to match(/<turbo-frame[^>]*id="chat_earlier_#{ids[-50]}"/)
      expect(response.body).to include("before=#{ids[-50]}", "Show earlier")

      get "/scavenger_hunts/#{hunt.code}/messages?before=#{ids[-50]}", headers: {"Turbo-Frame" => "chat_earlier_#{ids[-50]}"}

      expect(response.body).to match(/<turbo-frame[^>]*id="chat_earlier_#{ids[-50]}"/)
      expect(response.body.scan('data-testid="chat-message"').size).to eq(50)
      expect(response.body).to include(%(id="message_#{ids[-51]}"), %(id="message_#{ids[-100]}"))
      expect(response.body).to match(/<turbo-frame[^>]*id="chat_earlier_#{ids[-100]}"/)
      expect(response.body).to include("before=#{ids[-100]}")

      get "/scavenger_hunts/#{hunt.code}/messages?before=#{ids[-100]}"

      expect(response.body.scan('data-testid="chat-message"').size).to eq(21)
      expect(response.body).not_to include("Show earlier")
    end
  end

  describe "GET /messages with photos and videos", :test_queue_adapter do
    def queries_for(path, headers)
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get(path, headers:) }
      count
    end

    def add_media(pairs)
      pairs.times do
        create(:message, :with_photo, hunt:)
        video = create(:message, :with_video, hunt:)
        video.playback.attach(io: Rails.root.join("spec/fixtures/video.mp4").open, filename: "playback.mp4", content_type: "video/mp4")
      end
    end

    it "loads the chat with the same number of queries however many media messages there are" do
      path = "/scavenger_hunts/#{hunt.code}/messages"
      headers = {"Turbo-Frame" => "chat_box_#{hunt.id}"}
      add_media(1)
      get(path, headers:)
      few = queries_for(path, headers)

      add_media(2)
      many = queries_for(path, headers)

      expect(response.body.scan('data-testid="chat-media"').size).to eq(6)
      expect(many).to eq(few)
    end
  end

  describe "GET /teams/:id" do
    it "shows the chat with the latest announcement pinned and on the 'From the organizer' card" do
      create(:message, hunt:, organizer: true, announcement: true, content: "Old news")
      create(:message, hunt:, organizer: true, announcement: true, content: "Pizza at 7")
      create(:message, hunt:, organizer: true, content: "Just chatting")

      get "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"

      expect(response.body).to include('data-testid="chat-pill"')
      expect(response.body).to match(%r{<turbo-frame[^>]*id="chat_box_#{hunt.id}"[^>]*src="/scavenger_hunts/#{hunt.code}/messages"})
      expect(response.body.scan("Pizza at 7").size).to eq(1)
      expect(response.body).not_to include("Old news", "Just chatting", "What should we call you?")

      get "/scavenger_hunts/#{hunt.code}/messages", headers: {"Turbo-Frame" => "chat_box_#{hunt.id}"}

      expect(response.body).to include("What should we call you?")
      expect(response.body.scan("Pizza at 7").size).to eq(2)
      expect(response.body.scan("Old news").size).to eq(1)
      expect(response.body.scan("Just chatting").size).to eq(1)
    end

    it "shows the announcement megaphone to the organizer only" do
      set_name("Eric")
      get "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"
      expect(response.body).to match(/<turbo-frame[^>]*data-chat-role="guest"/)
      get "/scavenger_hunts/#{hunt.code}/messages", headers: {"Turbo-Frame" => "chat_box_#{hunt.id}"}
      expect(response.body).not_to include('data-testid="chat-announcement-toggle"')

      cookies[:user_id] = "organizer"
      get "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"
      expect(response.body).to match(/<turbo-frame[^>]*data-chat-role="organizer"/)
      expect(response.body).not_to match(/<turbo-frame[^>]*data-chat-organizer/)
      get "/scavenger_hunts/#{hunt.code}/messages", headers: {"Turbo-Frame" => "chat_box_#{hunt.id}"}
      expect(response.body).to include('data-testid="chat-announcement-toggle"', 'aria-pressed="false"')
    end

    it "shows the organizer's role on the checklist to the remote holder as well" do
      hunt.update!(remote_holder_id: "phone")
      cookies[:user_id] = "phone"

      get "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"

      expect(response.body).to match(/<turbo-frame[^>]*data-chat-role="organizer"/)
    end

    it "hides the chat when the hunt turned it off or the kill switch is down" do
      hunt.update!(chat_enabled: false)
      get "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"
      expect(response.body).not_to include('data-testid="chat-pill"')

      hunt.update!(chat_enabled: true)
      Flipper.disable(:chat)
      get "/scavenger_hunts/#{hunt.code}/teams/#{team.id}"
      expect(response.body).not_to include('data-testid="chat-pill"')
    end
  end

  describe "GET /scavenger_hunts/:code" do
    it "offers the organizer the chat above the join bar, but not a guest who has no team yet" do
      get "/scavenger_hunts/#{hunt.code}"
      expect(response.body).not_to include('data-testid="chat-pill"')

      cookies[:user_id] = "organizer"
      get "/scavenger_hunts/#{hunt.code}"
      expect(response.body).to match(/<button[^>]*bottom-24[^>]*data-testid="chat-pill"/)
      expect(response.body).to match(/<turbo-frame[^>]*data-chat-role="organizer"/)

      cookies[:user_id] = "phone"
      hunt.update!(remote_holder_id: "phone")
      get "/scavenger_hunts/#{hunt.code}"
      expect(response.body).to include('data-testid="chat-pill"')

      hunt.update!(chat_enabled: false)
      cookies[:user_id] = "organizer"
      get "/scavenger_hunts/#{hunt.code}"
      expect(response.body).not_to include('data-testid="chat-pill"')
    end
  end

  describe "GET /results" do
    it "offers everyone the chat, locked or not" do
      get "/scavenger_hunts/#{hunt.code}/results"
      expect(response.body).to include('data-testid="chat-pill"')
      expect(response.body).to match(/<turbo-frame[^>]*data-chat-role="guest"/)

      hunt.update!(lock_password: "hunter2")
      get "/scavenger_hunts/#{hunt.code}/results"
      expect(response.body).to include("Results are not yet available", 'data-testid="chat-pill"')

      hunt.update!(chat_enabled: false)
      get "/scavenger_hunts/#{hunt.code}/results"
      expect(response.body).not_to include('data-testid="chat-pill"')
    end
  end
end
