# frozen_string_literal: true

class PresentationsController < ApplicationController
  include RemoteControl

  before_action :set_hunt
  before_action :require_remote, except: :claim
  before_action :preload_chat_flags, only: :remote

  def remote
    @presentation = @hunt.presentation
    if @presentation.empty?
      flash[:warning] = "No submissions yet!"
      return redirect_to hunt_path(code: @hunt.code.upcase)
    end

    @slide = @presentation.current
    @presenter_mode = true
  end

  def update
    presentation = @hunt.presentation
    slide_key = if params[:direction].present?
      presentation.step_key(params[:direction])
    elsif presentation.include?(params[:slide])
      params[:slide]
    end
    return head :unprocessable_content if slide_key.nil?

    @hunt.present!(slide_key)
    head :no_content
  end

  def playback
    command = params.dig(:playback, :action)
    return head :unprocessable_content unless Hunt::PLAYBACK_COMMANDS.include?(command)

    @hunt.playback!(command)
    head :no_content
  end

  def reveal
    return head :unprocessable_content unless @hunt.reveal_results!

    head :no_content
  end

  def screen_chat
    mode = params[:screen_chat]
    return head :unprocessable_content unless Hunt.screen_chats.key?(mode)

    @hunt.screen_chat!(mode)
    head :no_content
  end

  def spotlight
    message = @hunt.messages.find_by(id: params[:message_id])
    return head :unprocessable_content unless message&.spotlightable?

    @hunt.spotlight!(message)
    head :no_content
  end

  def clear_spotlight
    @hunt.clear_spotlight!
    head :no_content
  end

  def claim
    if @hunt.owner_password_matches?(params[:password])
      @hunt.hand_remote_to!(cookies[:user_id])
      redirect_to hunt_presenter_remote_path(@hunt.code.upcase)
    else
      flash[:warning] = "Incorrect password"
      redirect_to hunt_presenter_path(@hunt.code.upcase)
    end
  end
end
