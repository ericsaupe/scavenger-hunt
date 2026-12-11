# frozen_string_literal: true

require "rails_helper"

RSpec.describe Message, :test_queue_adapter do
  include ActiveJob::TestHelper

  let(:hunt) { create(:hunt) }

  it "keeps content between 1 and 280 characters" do
    expect(build(:message, hunt:, content: "")).not_to be_valid
    expect(build(:message, hunt:, content: "a" * 280)).to be_valid
    expect(build(:message, hunt:, content: "a" * 281)).not_to be_valid
  end

  it "needs a sender name of at most 40 characters" do
    expect(build(:message, hunt:, sender_name: nil)).not_to be_valid
    expect(build(:message, hunt:, sender_name: "n" * 40)).to be_valid
    expect(build(:message, hunt:, sender_name: "n" * 41)).not_to be_valid
  end

  it "is neither from the organizer nor an announcement unless flagged, and only announcements are pushed" do
    expect { create(:message, hunt:) }.not_to have_enqueued_job(AnnouncementJob)
    expect { create(:message, hunt:, organizer: true) }.not_to have_enqueued_job(AnnouncementJob)
    expect { create(:message, hunt:, organizer: true, announcement: true) }.to have_enqueued_job(AnnouncementJob)
    expect(hunt.messages.announcements.count).to eq(1)
  end

  it "pins the latest announcement, not the latest organizer message, and drops it when removed" do
    announcement = create(:message, hunt:, organizer: true, announcement: true)
    create(:message, hunt:, organizer: true)
    expect(hunt.latest_announcement).to eq(announcement)

    announcement.remove!

    expect(announcement.reload).to be_removed
    expect(described_class.visible).not_to include(announcement)
    expect(hunt.latest_announcement).to be_nil
  end

  it "removes a message from before names and limits existed" do
    legacy = create(:message, hunt:)
    legacy.update_columns(sender_name: nil, content: "x" * 400)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

    expect { legacy.reload.remove! }.not_to raise_error

    expect(legacy.reload).to be_removed
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(hunt.chat_stream, hash_including(target: legacy)).once
  end

  it "links to a thumbs avatar seeded from the sender token, never the user id" do
    message = build(:message, hunt:, user_id: "viewer")

    expect(message.avatar_url).to eq(Avatar.for(:person, message.sender_token))
    expect(message.avatar_url).not_to include("viewer")
  end

  it "knows whose message it is" do
    message = build(:message, hunt:, user_id: "viewer")
    expect(message.own?("viewer")).to be(true)
    expect(message.own?("someone else")).to be(false)
    expect(message.own?(nil)).to be(false)
  end

  it "is valid with media and no text" do
    expect(build(:message, :with_photo, hunt:, content: nil)).to be_valid
  end

  it "needs text or media" do
    message = build(:message, hunt:, content: "")
    expect(message).not_to be_valid
    expect(message.errors[:base]).to include("Write a message or add a photo or video")
  end

  it "refuses an SVG" do
    message = build(:message, hunt:, content: nil)
    message.media.attach(io: Rails.root.join("spec/fixtures/avatar.svg").open, filename: "a.svg", content_type: "image/svg+xml")
    expect(message).not_to be_valid
  end

  it "refuses a video over the size limit" do
    message = build(:message, :with_video, hunt:)
    allow(message.media).to receive(:byte_size).and_return(PlayableMedia::MAX_VIDEO_BYTES + 1)
    expect(message).not_to be_valid
  end

  it "drops a refused video and removes a message that had no caption" do
    message = create(:message, :with_video, hunt:, content: nil)
    message.media.purge
    message.media_refused("too long")
    expect(message.reload).to be_removed
  end

  it "keeps a refused video's caption standing alone" do
    message = create(:message, :with_video, hunt:)
    message.media.purge
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

    message.media_refused("too long")

    expect(message.reload).not_to be_removed
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(hunt.chat_stream, hash_including(target: message))
  end

  it "is not media? once removed" do
    message = create(:message, :with_photo, hunt:)
    expect(message.media?).to be(true)
    message.remove!
    expect(message.media?).to be(false)
  end

  describe "#spotlightable?" do
    it "is a photo or a playable video that is still up" do
      expect(create(:message, :with_photo, hunt:)).to be_spotlightable
      expect(create(:message, hunt:)).not_to be_spotlightable
    end

    it "is not a video whose conversion failed" do
      message = create(:message, :with_video, hunt:)
      message.media.blob.update!(metadata: message.media.blob.metadata.merge(playback_failed: true))

      expect(message.reload).not_to be_processing_video
      expect(message).not_to be_spotlightable
    end
  end

  describe "#remove!" do
    def playback_for(message)
      message.playback.attach(io: Rails.root.join("spec/fixtures/video.mp4").open, filename: "playback.mp4", content_type: "video/mp4")
    end

    it "purges the video and its playable copy" do
      message = create(:message, :with_video, hunt:)
      playback_for(message)
      blobs = [message.media.blob, message.playback.blob]

      expect { message.remove! }.to have_enqueued_job(ActiveStorage::PurgeJob).with(blobs.first)
        .and have_enqueued_job(ActiveStorage::PurgeJob).with(blobs.second)

      expect(message.reload.media).not_to be_attached
      expect(message.playback).not_to be_attached
    end

    it "leaves no file behind once the purges run" do
      message = create(:message, :with_photo, hunt:)
      blob = message.media.blob

      perform_enqueued_jobs { message.remove! }

      expect(ActiveStorage::Blob.exists?(blob.id)).to be(false)
      expect(message.reload).to be_removed
    end

    it "tells the chat once that the message was removed" do
      message = create(:message, :with_video, hunt:)
      playback_for(message)
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

      message.remove!

      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(hunt.chat_stream, hash_including(target: message)).once
    end

    it "still removes a text-only message" do
      message = create(:message, hunt:)

      expect { message.remove! }.not_to have_enqueued_job(ActiveStorage::PurgeJob)

      expect(message.reload).to be_removed
    end

    it "takes the photo off the big screen" do
      message = create(:message, :with_photo, hunt:)
      hunt.update!(spotlight_message: message)

      message.remove!

      expect(hunt.reload.spotlight_message_id).to be_nil
    end
  end

  describe "#preview_text" do
    it "is the content when there is some" do
      expect(build(:message, content: "Pizza at 7").preview_text).to eq("Pizza at 7")
    end

    it "falls back to the kind of media when the content is blank" do
      expect(build(:message, :with_photo, content: nil).preview_text).to eq("Sent a photo")
      expect(build(:message, :with_video, content: nil).preview_text).to eq("Sent a video")
    end
  end
end
