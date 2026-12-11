# frozen_string_literal: true

require "rails_helper"

RSpec.describe MessagesHelper do
  describe "#media_viewer_data" do
    it "describes a photo by its large variant" do
      message = create(:message, :with_photo, content: "Look")

      expect(helper.media_viewer_data(message)).to include(
        media_viewer_kind: "image",
        media_viewer_src: message.large_variant_url,
        media_viewer_caption: "Look",
        media_viewer_message_id: message.id
      )
    end

    it "describes a transcoded video by its playback file and poster" do
      message = create(:message, :with_video)
      TranscodeVideoJob.perform_now(message)

      expect(helper.media_viewer_data(message.reload)).to include(
        media_viewer_kind: "video",
        media_viewer_src: message.media_url,
        media_viewer_poster: message.poster_url
      )
      expect(message.poster_url).to be_present
    end
  end
end
