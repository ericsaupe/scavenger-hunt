# frozen_string_literal: true

class ScoreAdjustment < ApplicationRecord
  REASON_LIMIT = 60
  POINTS_RANGE = -999..999

  belongs_to :team

  normalizes :reason, with: ->(reason) { reason.strip.presence }

  validates :points, numericality: {only_integer: true, other_than: 0, in: POINTS_RANGE}
  validates :reason, length: {maximum: REASON_LIMIT}

  after_commit :broadcast_change, on: %i[create destroy]

  def self.signed(points)
    return points.to_s if points.zero?

    "#{points.positive? ? "+" : "−"}#{points.abs}"
  end

  def signed_points
    self.class.signed(points)
  end

  private

  def broadcast_change
    team.hunt.broadcast_presentation_update
    team.broadcast_replace(partial: "teams/score")
  end
end
