# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Presentations" do
  include ActiveSupport::Testing::TimeHelpers

  let(:hunt) { create(:hunt, owner_id: "owner", remote_holder_id: "owner") }
  let(:items) { hunt.items.order(:id).to_a }
  let(:team) { create(:team, hunt:) }
  let!(:first) { found(items.first) }
  let!(:second) { found(items.second) }
  let!(:third) { found(items.third) }

  def found(item)
    submission = team.submissions.find_by(item:)
    submission.photo.attach(io: Rails.root.join("spec/fixtures/test.jpg").open, filename: "test.jpg")
    submission
  end

  before do
    cookies[:user_id] = "owner"
    allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to)
  end

  describe "PATCH /presentation" do
    it "refuses anyone without the remote" do
      cookies[:user_id] = "viewer"

      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {slide: "submission:#{second.id}"}, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(hunt.reload.presentation_slide).to be_nil
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_to)
    end

    it "refuses the organizer until they take the remote" do
      hunt.update!(remote_holder_id: nil)

      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {slide: "submission:#{second.id}"}, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(hunt.reload.presentation_slide).to be_nil
    end

    it "jumps to a slide and broadcasts a single refresh" do
      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {slide: "submission:#{second.id}"}, as: :json

      expect(response).to have_http_status(:no_content)
      expect(hunt.reload.presentation_slide).to eq("submission:#{second.id}")
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with("hunt_presenter_#{hunt.id}").once
    end

    it "tags the refresh with the Turbo request that caused it so that page skips it" do
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to).and_call_original
      allow(ActionCable.server).to receive(:broadcast)

      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {direction: "next"}, headers: {"X-Turbo-Request-Id" => "remote-tap"}, as: :json

      expect(ActionCable.server).to have_received(:broadcast)
        .with("hunt_presenter_#{hunt.id}", a_string_including('action="refresh"', 'request-id="remote-tap"')).once
    end

    it "walks title card, photos and finale in order, wrapping around the end" do
      expected = [
        "item:#{items.first.id}", "submission:#{first.id}",
        "item:#{items.second.id}", "submission:#{second.id}",
        "item:#{items.third.id}", "submission:#{third.id}",
        "bonus", "finale"
      ]
      expect(hunt.presentation.keys).to eq(expected)

      walked = expected.drop(1).map do
        patch "/scavenger_hunts/#{hunt.code}/presentation", params: {direction: "next"}, as: :json
        hunt.reload.presentation_slide
      end
      expect(walked).to eq(expected.drop(1))

      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {direction: "next"}, as: :json
      expect(hunt.reload.presentation_slide).to eq(expected.first)
    end

    it "steps back and wraps around the start" do
      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {direction: "previous"}, as: :json

      expect(hunt.reload.presentation_slide).to eq("finale")
    end

    it "pauses playback when the slide changes" do
      hunt.update!(presentation_slide: "submission:#{first.id}", presentation_playback: "playing", playback_started_at: Time.current)

      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {direction: "next"}, as: :json

      expect(hunt.reload).to have_attributes(presentation_slide: "item:#{items.second.id}", presentation_playback: "paused", playback_started_at: nil)
    end

    it "keeps the finale in the show while the leaderboard is locked" do
      hunt.update!(lock_password: "hunter2", presentation_slide: "submission:#{third.id}")

      expect(hunt.presentation.keys.last).to eq("finale")

      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {direction: "next"}, as: :json
      expect(hunt.reload.presentation_slide).to eq("bonus")

      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {direction: "next"}, as: :json

      expect(response).to have_http_status(:no_content)
      expect(hunt.reload.presentation_slide).to eq("finale")
    end

    it "ignores a slide that is not part of the show" do
      patch "/scavenger_hunts/#{hunt.code}/presentation", params: {slide: "submission:#{third.id + 100}"}, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(hunt.reload.presentation_slide).to be_nil
    end
  end

  describe "POST /presentation/reveal" do
    before { hunt.update!(lock_password: "hunter2", presentation_slide: "submission:#{third.id}") }

    def reveal
      post "/scavenger_hunts/#{hunt.code}/presentation/reveal", as: :json
    end

    it "refuses anyone without the remote" do
      cookies[:user_id] = "viewer"

      reveal

      expect(response).to have_http_status(:forbidden)
      expect(hunt.reload).to have_attributes(password_entered: false, password_entered_for_leaderboard: false, presentation_slide: "submission:#{third.id}")
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_to)
    end

    it "refuses while the hunt is still locked by its timer" do
      hunt.update!(lock_results: true, starts_at: 1.hour.ago, ends_at: 1.hour.from_now)

      reveal

      expect(response).to have_http_status(:unprocessable_content)
      expect(hunt.reload).to have_attributes(password_entered: false, password_entered_for_leaderboard: false, presentation_slide: "submission:#{third.id}")
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_to)
    end

    it "unlocks the results and the leaderboard, shows the finale and refreshes the screen once" do
      reveal

      expect(response).to have_http_status(:no_content)
      expect(hunt.reload).to have_attributes(password_entered: true, password_entered_for_leaderboard: true, presentation_slide: "finale")
      expect(hunt).to be_leaderboard_visible
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with("hunt_presenter_#{hunt.id}").once
    end
  end

  describe "PATCH /presentation/playback" do
    def playback(action)
      patch "/scavenger_hunts/#{hunt.code}/presentation/playback", params: {playback: {action:}}, as: :json
    end

    it "refuses anyone without the remote" do
      cookies[:user_id] = "viewer"

      playback("play")

      expect(response).to have_http_status(:forbidden)
      expect(hunt.reload.presentation_playback).to eq("paused")
    end

    it "plays, pauses and replays" do
      playback("play")
      expect(response).to have_http_status(:no_content)
      expect(hunt.reload).to have_attributes(presentation_playback: "playing", playback_version: 0)
      expect(hunt.playback_started_at).to be_present

      playback("pause")
      expect(hunt.reload.presentation_playback).to eq("paused")

      playback("replay")
      expect(hunt.reload).to have_attributes(presentation_playback: "playing", playback_version: 1)
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).exactly(3).times
    end

    it "starts muted and toggles the sound" do
      expect(hunt.presentation_muted).to be(true)

      playback("unmute")
      expect(hunt.reload.presentation_muted).to be(false)

      playback("mute")
      expect(hunt.reload.presentation_muted).to be(true)
    end

    it "rejects unknown commands" do
      playback("rewind")

      expect(response).to have_http_status(:unprocessable_content)
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_to)
    end
  end

  describe "PATCH /presentation/screen_chat" do
    def screen_chat(mode)
      patch "/scavenger_hunts/#{hunt.code}/presentation/screen_chat", params: {screen_chat: mode}, as: :json
    end

    it "refuses anyone without the remote" do
      cookies[:user_id] = "viewer"

      screen_chat("all")

      expect(response).to have_http_status(:forbidden)
      expect(hunt.reload.screen_chat).to eq("off")
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_to)
    end

    it "starts off, then shows everything, only announcements, and nothing again, refreshing the screen each time" do
      expect(hunt.screen_chat).to eq("off")

      screen_chat("all")
      expect(response).to have_http_status(:no_content)
      expect(hunt.reload.screen_chat).to eq("all")

      screen_chat("announcements")
      expect(hunt.reload.screen_chat).to eq("announcements")

      screen_chat("off")
      expect(hunt.reload.screen_chat).to eq("off")
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with("hunt_presenter_#{hunt.id}").exactly(3).times
    end

    it "rejects a mode it does not know" do
      screen_chat("everyone")

      expect(response).to have_http_status(:unprocessable_content)
      expect(hunt.reload.screen_chat).to eq("off")
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_to)
    end
  end

  describe "/presentation/spotlight" do
    let(:message) { create(:message, :with_photo, hunt:, content: "Bonus: snow angel") }

    def spotlight(id)
      patch "/scavenger_hunts/#{hunt.code}/presentation/spotlight", params: {message_id: id}, as: :json
    end

    def clear_spotlight
      delete "/scavenger_hunts/#{hunt.code}/presentation/spotlight", as: :json
    end

    it "puts a chat photo on the big screen for the remote holder" do
      spotlight(message.id)

      expect(response).to have_http_status(:no_content)
      expect(hunt.reload.spotlight_message).to eq(message)
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with("hunt_presenter_#{hunt.id}").once
    end

    it "refuses anyone without the remote" do
      cookies[:user_id] = "viewer"

      spotlight(message.id)

      expect(response).to have_http_status(:forbidden)
      expect(hunt.reload.spotlight_message_id).to be_nil
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_to)
    end

    it "rejects a message without a photo or video" do
      spotlight(create(:message, hunt:).id)

      expect(response).to have_http_status(:unprocessable_content)
      expect(hunt.reload.spotlight_message_id).to be_nil
    end

    it "rejects a message from another hunt or one that does not exist" do
      spotlight(create(:message, :with_photo).id)
      expect(response).to have_http_status(:unprocessable_content)

      spotlight(0)
      expect(response).to have_http_status(:unprocessable_content)
      expect(hunt.reload.spotlight_message_id).to be_nil
    end

    it "rejects a video that is still processing", :test_queue_adapter do
      video = create(:message, :with_video, hunt:)

      spotlight(video.id)

      expect(response).to have_http_status(:unprocessable_content)
      expect(hunt.reload.spotlight_message_id).to be_nil
    end

    it "rejects a video whose conversion failed", :test_queue_adapter do
      video = create(:message, :with_video, hunt:)
      video.media.blob.update!(metadata: video.media.blob.metadata.merge(playback_failed: true))

      spotlight(video.id)

      expect(response).to have_http_status(:unprocessable_content)
      expect(hunt.reload.spotlight_message_id).to be_nil
    end

    it "takes the spotlight down" do
      hunt.update!(spotlight_message: message)

      clear_spotlight

      expect(response).to have_http_status(:no_content)
      expect(hunt.reload.spotlight_message_id).to be_nil
      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with("hunt_presenter_#{hunt.id}").once
    end

    it "refuses to take it down for anyone without the remote" do
      hunt.update!(spotlight_message: message)
      cookies[:user_id] = "viewer"

      clear_spotlight

      expect(response).to have_http_status(:forbidden)
      expect(hunt.reload.spotlight_message).to eq(message)
    end
  end

  describe "GET /presenter/remote" do
    def queries_for(path)
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get path }
      count
    end

    it "loads the up next list with the same number of queries however many photos and items it holds" do
      path = "/scavenger_hunts/#{hunt.code}/presenter/remote"
      hunt.update!(presentation_slide: "item:#{items.second.id}")
      get path
      few = queries_for(path)
      expect(response.body).not_to include(%(data-slide="submission:#{first.id}"))
      expect(response.body).to include(%(data-slide="submission:#{second.id}"), %(data-slide="item:#{items.third.id}"))

      hunt.update!(presentation_slide: "item:#{items.first.id}")
      many = queries_for(path)

      expect(response.body).to include(%(data-slide="submission:#{first.id}"), %(data-slide="item:#{items.second.id}"), %(data-slide="submission:#{third.id}"))
      expect(many).to eq(few)
    end

    it "shows the spotlight bar while a chat photo is on the big screen" do
      Flipper.enable(:chat)
      Flipper.enable(:chat_media)
      sender = create(:team, hunt:, name: "Snow Owls")
      hunt.update!(spotlight_message: create(:message, :with_photo, hunt:, team: sender, sender_name: "Ada"))

      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).to include('data-testid="spotlight-bar"', "On the big screen", "Ada&#39;s photo, Snow Owls", "Take it down", "Next or Previous also takes the photo down.")
    end

    it "says Organizer for a spotlighted organizer video" do
      Flipper.enable(:chat)
      Flipper.enable(:chat_media)
      video = create(:message, :with_video, hunt:, organizer: true, sender_name: "Host")
      hunt.update!(spotlight_message: video)

      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).to include("Host&#39;s video, Organizer", "Next or Previous also takes the video down.")
    end

    it "shows no spotlight bar when nothing is on the big screen" do
      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).not_to include('data-testid="spotlight-bar"', "also takes the")
    end

    it "sends anyone without the remote to the presentation" do
      cookies[:user_id] = "viewer"

      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response).to redirect_to("/scavenger_hunts/#{hunt.code}/presenter")
    end

    it "shows the owner the current slide and the slide controls" do
      hunt.update!(presentation_slide: "submission:#{second.id}")

      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Photo 4 of 8", ERB::Util.html_escape(items.second.name), "Previous", "Next")
      expect(response.body).not_to include("Play on the big screen")
    end

    it "describes title cards and the finale" do
      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).to include("Item 1 of 8", "Next up", ERB::Util.html_escape(items.first.name))

      hunt.update!(presentation_slide: "finale")
      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).to include("Finale 8 of 8", "First place", ERB::Util.html_escape(team.name))
    end

    it "offers to reveal the winners on the sealed finale, and only there" do
      hunt.update!(lock_password: "hunter2", presentation_slide: "submission:#{third.id}")

      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).to include("Winner reveal, sealed")
      expect(response.body).not_to include("Reveal the winners")

      hunt.update!(presentation_slide: "finale")
      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).to include("Finale 8 of 8", "Winner reveal", "Sealed", "Reveal the winners", "Reveal now", "Not yet")
      expect(response.body).to include(%(data-testid="reveal-panel"), %(data-remote-reveal-url-value="/scavenger_hunts/#{hunt.code}/presentation/reveal"), %(aria-labelledby="reveal_title"), %(id="reveal_title"))
      expect(response.body).to include("#{ERB::Util.html_escape(team.name)}, #{team.score} points")
      expect(response.body).not_to include("First place")

      hunt.update!(password_entered: true, password_entered_for_leaderboard: true)
      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).to include("First place", ERB::Util.html_escape(team.name))
      expect(response.body).not_to include("Reveal the winners", %(data-testid="reveal-panel"))
    end

    it "says when the results open instead while the hunt is still locked by its timer" do
      hunt.update!(lock_results: true, starts_at: 1.hour.ago, ends_at: Time.zone.local(2026, 10, 18, 21, 30), presentation_slide: "finale")

      travel_to Time.zone.local(2026, 10, 18, 20, 0) do
        get "/scavenger_hunts/#{hunt.code}/presenter/remote"
      end

      expect(response.body).to include("Sealed", "Results open at 9:30 PM PDT", %(data-live-refresh-in-value="5400000"))
      expect(response.body).not_to include("Reveal the winners")

      hunt.update!(lock_results: false)
      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).not_to include("data-live-refresh-in-value")
    end

    it "offers the big screen chat switches, reflecting the current mode" do
      Flipper.enable(:chat)
      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      switch_tag = ->(testid) { response.body[/<input[^>]*data-testid="#{testid}"[^>]*>/] }

      expect(response.body).to include("Big screen", "Show the chat", "Announcements only")
      expect(response.body).to include(%(data-remote-screen-chat-url-value="/scavenger_hunts/#{hunt.code}/presentation/screen_chat"))
      expect(switch_tag.call("screen-chat-switch")).not_to include("checked")
      expect(switch_tag.call("announcements-only-switch")).to include("disabled")

      hunt.update!(screen_chat: "announcements")
      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(switch_tag.call("screen-chat-switch")).to include("checked")
      expect(switch_tag.call("announcements-only-switch")).to include("checked")
      expect(switch_tag.call("announcements-only-switch")).not_to include("disabled")
    end

    it "leaves the big screen chat switches out when the hunt has no chat" do
      Flipper.enable(:chat)
      hunt.update!(chat_enabled: false)

      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).not_to include("Show the chat")
    end

    it "carries the party chat with the megaphone for whoever holds the remote" do
      Flipper.enable(:chat)
      cookies[:user_id] = "viewer"
      hunt.update!(remote_holder_id: "viewer")

      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-testid="chat-pill"', "Next")
      expect(response.body).to match(/<turbo-frame[^>]*data-chat-role="organizer"/)

      get "/scavenger_hunts/#{hunt.code}/messages", headers: {"Turbo-Frame" => "chat_box_#{hunt.id}"}

      expect(response.body).to include('data-testid="chat-announcement-toggle"')
    end

    it "leaves the party chat out when the hunt has no chat" do
      Flipper.enable(:chat)
      hunt.update!(chat_enabled: false)

      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).not_to include('data-testid="chat-pill"')
    end

    it "shows the video transport on a video slide" do
      video = create(:video_submission, item: items.first, team: create(:team, hunt:))
      hunt.update!(presentation_slide: "submission:#{video.id}")

      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).to include("Video 3 of 9", "Play on the big screen", "Replay", "Sound on")

      hunt.update!(presentation_playback: "playing", presentation_muted: false)
      get "/scavenger_hunts/#{hunt.code}/presenter/remote"

      expect(response.body).to include("Pause", "Sound off")
      expect(response.body).not_to include("Play on the big screen")
    end
  end
end
