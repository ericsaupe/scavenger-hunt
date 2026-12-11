# frozen_string_literal: true

class Message < ApplicationRecord
  MAX_CONTENT_LENGTH = 280
  MAX_NAME_LENGTH = 40
  PAGE_SIZE = 50

  include PlayableMedia

  belongs_to :hunt
  belongs_to :team, optional: true

  playable_media :media

  validates :content, length: {maximum: MAX_CONTENT_LENGTH}
  validate :content_or_media
  validates :sender_name, presence: true, length: {maximum: MAX_NAME_LENGTH}
  validates :user_id, presence: true

  scope :visible, -> { where(deleted_at: nil) }
  scope :announcements, -> { where(announcement: true) }

  after_create_commit :broadcast_message
  after_update_commit :broadcast_removal, if: :saved_change_to_deleted_at?
  after_update_commit :broadcast_media_update, if: -> { media.attached? && !removed? }

  def remove!
    self.deleted_at = Time.current
    save!(validate: false)
    hunt.clear_spotlight! if hunt.reload.spotlight_message_id == id
    media.purge_later if media.attached?
    playback.purge_later if playback.attached?
  end

  def removed?
    deleted_at.present?
  end

  def media?
    media.attached? && !removed?
  end

  def spotlightable?
    media? && !processing_video? && !playback_failed?
  end

  def media_refused(_message)
    if content.blank?
      remove!
    else
      broadcast_replace_to(hunt.chat_stream, partial: "messages/message", locals: {message: self})
    end
  end

  def preview_text
    return content if content.present?

    video? ? "Sent a video" : "Sent a photo"
  end

  def own?(viewer_id)
    viewer_id.present? && user_id == viewer_id
  end

  def sender_token
    hunt.viewer_token(user_id)
  end

  def avatar_url
    Avatar.for(:person, sender_token)
  end

  private

  def unusable_image_message
    "That image type can't be used. Try a JPEG, PNG or HEIC photo."
  end

  def content_or_media
    errors.add(:base, "Write a message or add a photo or video") if content.blank? && !media.attached?
  end

  def broadcast_media_update
    broadcast_replace_to(hunt.chat_stream, partial: "messages/message", locals: {message: self})
  end

  def broadcast_message
    broadcast_append_to(hunt.chat_stream, target: hunt.chat_list_id, partial: "messages/message", locals: {message: self})
    return unless announcement?

    broadcast_announcement_update
    AnnouncementJob.perform_later(self)
  end

  def broadcast_removal
    broadcast_replace_to(hunt.chat_stream, partial: "messages/message", locals: {message: self})
    broadcast_announcement_update if announcement?
  end

  def broadcast_announcement_update
    latest = hunt.latest_announcement
    broadcast_replace_to(hunt.chat_stream, target: "chat_pinned_#{hunt_id}", partial: "messages/pinned", locals: {hunt:, message: latest})
    broadcast_replace_to(hunt.chat_stream, target: "organizer_card_#{hunt_id}", partial: "messages/organizer_card", locals: {hunt:, message: latest})
  end
end
