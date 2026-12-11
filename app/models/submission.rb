# frozen_string_literal: true

class Submission < ApplicationRecord
  include PlayableMedia

  MAX_VIDEO_BYTES = PlayableMedia::MAX_VIDEO_BYTES
  MAX_VIDEO_SECONDS = PlayableMedia::MAX_VIDEO_SECONDS
  POSTER_SIZES = PlayableMedia::POSTER_SIZES
  PLACEHOLDER_IMAGE = PlayableMedia::PLACEHOLDER_IMAGE
  LIBRARY_TYPES = PlayableMedia::LIBRARY_TYPES

  playable_media :photo

  belongs_to :item
  belongs_to :team, touch: true
  has_many :votes, dependent: :destroy

  delegate :hunt, to: :team
  delegate :max_downvotes_to_lose_points, to: :hunt

  after_save do
    @leaderboard_changed = @media_changed || saved_change_to_denied_points?
  end
  after_update_commit { broadcast_replace_to("submissions_#{team_id}") }
  after_update_commit :announce_lead_change, if: -> { @leaderboard_changed }

  scope :found, -> { joins(:photo_attachment) }
  scope :with_points, -> { where(denied_points: false) }

  def photo_extension
    extensions = Marcel::Magic.new(photo.content_type).extensions
    extension = photo.filename.extension_without_delimiter.downcase
    extension = extensions.first unless extensions.include?(extension)
    ".#{extension}" if extension
  end

  def media_refused(message)
    LeadChangeJob.perform_later(hunt)
    Turbo::StreamsChannel.broadcast_append_to("submissions_#{team_id}",
      target: "flash", partial: "banners/banner", locals: {message:})
  end

  def vote_for(user_id)
    votes.find { |vote| vote.user_id == user_id } || votes.build(user_id:)
  end

  def shown_flag_count
    [votes.count(&:denied?), max_downvotes_to_lose_points].min
  end

  def calculate_denied_points
    return unless max_downvotes_to_lose_points&.positive?

    denied_vote_ratio = votes.denied.count / max_downvotes_to_lose_points.to_f
    if denied_vote_ratio >= 1 && !denied_points?
      update(denied_points: true)
    elsif denied_vote_ratio < 1 && denied_points?
      update(denied_points: false)
    end
    broadcast_replace_to("submission_#{id}_flags",
      target: "submission_#{id}_flags",
      partial: "items/flag_counter",
      locals: {submission: self, disable_turbo_stream: true})
  end

  private

  def announce_lead_change
    @leaderboard_changed = false
    LeadChangeJob.perform_later(hunt)
  end
end
