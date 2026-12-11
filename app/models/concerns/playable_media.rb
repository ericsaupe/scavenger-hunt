# frozen_string_literal: true

module PlayableMedia
  extend ActiveSupport::Concern

  MAX_VIDEO_BYTES = 150.megabytes
  MAX_VIDEO_SECONDS = 60
  POSTER_SIZES = {small: [500, 500], large: [1500, 1500]}.freeze
  PLACEHOLDER_IMAGE = "data:image/svg+xml," + ERB::Util.url_encode(<<~SVG.strip)
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 3"><rect width="4" height="3" fill="#e2e4df"/><path d="M1.1 1.1h.5l.2-.3h.4l.2.3h.5v1.1H1.1z" fill="none" stroke="#5b6470" stroke-width=".08"/><circle cx="2" cy="1.65" r=".3" fill="none" stroke="#5b6470" stroke-width=".08"/></svg>
  SVG
  LIBRARY_TYPES = %w[image/jpeg image/png image/gif image/webp image/heic image/heif image/avif video/mp4 video/quicktime video/webm video/3gpp].freeze

  included do
    class_attribute :media_attachment_name, instance_writer: false
  end

  class_methods do
    def video_transcoding?
      Flipper.enabled?(:video_transcoding)
    end

    def playable_media(name)
      self.media_attachment_name = name

      has_one_attached name do |attachable|
        attachable.variant :small, resize_to_fit: [500, 500]
        attachable.variant :large, resize_to_fit: [1500, 1500]
      end
      has_one_attached :playback

      validate :media_within_limits, if: -> { attachment_changes[name.to_s] }

      after_save { @media_changed = attachment_changes.key?(name.to_s) }
      after_commit :refresh_playback, on: [:create, :update], if: -> { @media_changed }
    end
  end

  def playable_attachment
    public_send(media_attachment_name)
  end

  def image?
    !!playable_attachment&.blob&.content_type&.include?("image")
  end

  def video?
    !!playable_attachment&.blob&.content_type&.include?("video")
  end

  def processing_video?
    self.class.video_transcoding? && video? && !playback.attached? && !playback_failed?
  end

  def playback_failed?
    video? && !playback.attached? && !!playable_attachment.blob.metadata[:playback_failed]
  end

  def large_variant_url
    variant_url(:large)
  end

  def small_variant_url
    variant_url(:small)
  end

  def variant_url(size)
    return nil unless playable_attachment.attached?
    return media_url if video?
    return PLACEHOLDER_IMAGE unless playable_attachment.variable?

    media_routes.rails_representation_path(playable_attachment.variant(size), only_path: true)
  end

  def media_aspect_ratio
    metadata = playable_attachment.attached? ? playable_attachment.blob.metadata : {}
    width, height = metadata.values_at("width", "height")
    return "#{width.to_f} / #{height.to_f}" if width.to_f.positive? && height.to_f.positive?

    video? ? "16 / 9" : "4 / 3"
  end

  def media_url
    return nil unless playable_attachment.attached?

    media_routes.rails_blob_path(playback_ready? ? playback : playable_attachment, only_path: true)
  end

  def poster(size)
    playable_attachment.preview(resize_to_limit: POSTER_SIZES.fetch(size))
  end

  def poster_url(size = :large)
    return nil unless video? && playback_ready? && playable_attachment.previewable?

    media_routes.rails_representation_path(poster(size), only_path: true)
  end

  def media_refused(message)
  end

  private

  def media_routes
    Rails.application.routes.url_helpers
  end

  def playback_ready?
    self.class.video_transcoding? && playback.attached?
  end

  def refresh_playback
    @media_changed = false
    if playback.attached?
      stale = playback.blob
      playback.detach
      stale.purge_later
    end
    TranscodeVideoJob.perform_later(self) if video? && self.class.video_transcoding?
  end

  def unusable_image_message
    "That image type can't be used. Take a photo instead"
  end

  def media_within_limits
    playable_attachment.blob.identify if playable_attachment.blob && !playable_attachment.blob.identified?
    if video?
      errors.add(media_attachment_name, "Videos must be #{MAX_VIDEO_BYTES / 1.megabyte} MB or smaller") if playable_attachment.byte_size > MAX_VIDEO_BYTES
    elsif !image?
      errors.add(media_attachment_name, "Only photos and videos can be uploaded")
    elsif !playable_attachment.variable?
      errors.add(media_attachment_name, unusable_image_message)
    end
  end
end
