# frozen_string_literal: true

class ScoreAdjustmentsController < ApplicationController
  include RemoteControl

  before_action :set_hunt
  before_action :require_remote

  def create
    adjustment_params = params.expect(score_adjustment: %i[team_id points reason])
    team = @hunt.teams.find(adjustment_params[:team_id])
    adjustment = team.score_adjustments.new(adjustment_params.slice(:points, :reason))

    if adjustment.save
      render json: {id: adjustment.id}, status: :created
    else
      render json: {errors: adjustment.errors.full_messages}, status: :unprocessable_content
    end
  end

  def destroy
    @hunt.score_adjustments.find(params[:id]).destroy!
    head :no_content
  end
end
